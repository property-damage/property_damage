defmodule PropertyDamage.Next do
  @moduledoc """
  The new engine's entry points: build plans from a model, run them
  against the system under test, and replay a failing plan from its
  journal. The new engine is not released yet; today's engine is
  `PropertyDamage.run/1`.

      case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1) do
        {:ok, report} -> IO.puts(PropertyDamage.Next.Report.format(report))
        {:error, failure} -> IO.puts(PropertyDamage.Next.Failure.format(failure))
      end

  [Getting started with the new engine](next_getting_started.md) builds a
  first model, runs it and reads its failure.

  A journal records every draw of a plan, one entry per draw, keyed by
  where generation made it, so a journal rebuilds its plan. `plan/3`
  builds a plan from a seed, or rebuilds it from a journal, without
  executing anything. `run/1` builds and executes plans until one fails
  or the plan budget is spent, and `replay/2` rebuilds the plan of a
  saved journal, or of its saved binary, and executes it once.

  ## The parts of a run

  A run needs a model and an adapter, and the model brings the rest:

    * the model (`PropertyDamage.Next.Model`) lists step specs, and names
      a simulator, a command-sequence projection and, if it wants more
      checks, further check projections;
    * each spec names a command module (`PropertyDamage.Next.Command`),
      which defines the command's struct and the generator of its fields;
    * the simulator (`PropertyDamage.Model.Simulator`) predicts the events
      of each drawn command from the predicted state, and the
      command-sequence projection (`PropertyDamage.Model.Projection`) folds
      those events into the state that the next draw reads;
    * the adapter (`PropertyDamage.Next.Adapter`) sends each command to
      the system under test and answers with the events it observed.
      PropertyDamage folds those real events into the same projections,
      and the `@check` functions of the projections decide whether the run
      fails.

  A spec may also carry alternatives: several ways to run one drawn step,
  such as the command as drawn, or a sequence of other commands. See
  `PropertyDamage.Next.StepSpec` for `rewrite/2` and the shape of the
  alternatives, and `PropertyDamage.Next.Step` for the leaves that a step
  with alternatives sends. Every function a spec gives to `when:`,
  `fields:` or `shared:` receives one `PropertyDamage.Next.Scope`.

  More guides: [Failures and replay](next_failures_and_replay.md),
  [Run report](next_run_report.md), [Running in ExUnit](next_exunit.md)
  and [Steps with alternatives](expansions.md).
  """

  require Logger

  alias PropertyDamage.Next.Engine.Native

  alias PropertyDamage.Next.{
    AssignCounts,
    Checks,
    DependentStreamDataError,
    Execution,
    Failure,
    Generation,
    Journal,
    Model,
    ModelChangedError,
    Plan,
    Report,
    Shrinker
  }

  @plan_opts [
    max_steps: 20,
    engine: Native,
    dependent_stream_data: :warn,
    lanes: 1,
    lane_steps: nil,
    yields: nil
  ]
  @run_opts [
    :model,
    :adapter,
    :seed,
    config: %{},
    ignored_assigns: [],
    never_drawn: :report,
    max_steps: 20,
    max_plans: 100,
    engine: Native,
    shrink: true,
    max_shrink_runs: 500,
    max_shrink_time: nil,
    dependent_stream_data: :warn,
    lanes: 1,
    lane_steps: nil,
    yields: nil
  ]
  @replay_opts [
    :model,
    :adapter,
    config: %{},
    ignored_assigns: [],
    max_steps: 20,
    engine: Native,
    dependent_stream_data: :warn,
    lanes: 1,
    lane_steps: nil,
    yields: nil
  ]

  @doc """
  Lists several outcomes a correct system may lead to for one command, so
  that a simulator can predict a command whose result the system decides,
  such as an authorization a bank may decline. It returns a struct that
  only generation reads; a simulator returns it as the whole result of
  `simulate/2`.

  A simulator's `simulate/2` returns the predicted events of a command as
  a list. When a correct system may answer one command in more than one
  way, the simulator returns `outcomes([events_a, events_b, ...])`
  instead, each element one outcome: a list of events. A plain list stays
  one outcome.

      import PropertyDamage.Next, only: [outcomes: 1]

      def simulate(%Authorize{amount: amount}, _state),
        do: outcomes([[%Authorized{amount: amount}], [%Declined{amount: amount}]])

  Generation assumes one outcome per leaf: the one the journal records
  for the leaf, or the first listed when it records none. The predicted
  state, the `predicted` of a later entry's `PropertyDamage.Next.Scope`,
  the `when:` gates and the later draws all follow the assumed outcome.
  When the real events of a leaf differ from the assumed outcome and match
  another listed one, the first such in the listed order, PropertyDamage
  records that outcome in the journal under `{leaf_key, :outcome}`, its
  index counted from 1, rebuilds the rest of the plan from that journal
  and goes on with the next leaf; no leaf is sent twice (see `run/1`).

  A journal that records, for a leaf outside the lanes, an index outside
  the outcomes the simulator now lists for that leaf (a plain list being
  one outcome) was written on another model: `plan/3` and `replay/2`
  raise `PropertyDamage.Next.ModelChangedError` for it, naming the leaf,
  the recorded index and the number listed. A rebuild during a run or a
  shrink reads such an index as the first outcome instead and drops it
  from the journal, since an earlier leaf's outcome or the shrinker's edit
  of another value can leave a leaf fewer outcomes. A lane leaf's index
  counts the outcomes listed in the order of the lane leaves that
  explained the real events, which the plan does not hold, so it is read
  as the first outcome when it is out of range.

  Generation raises `ArgumentError`, naming the command module, for an
  empty list, for an element that is not a list, for two outcomes equal as
  predictions, and for an `outcomes/1` value inside the returned list
  rather than returned as the whole result. The same rule holds for the
  leaves inside the lanes of a plan with two lanes (see `run/1`).
  [Steps with alternatives](expansions.md#several-correct-answers-outcomes-1)
  teaches listed outcomes.
  """
  @spec outcomes([[struct()]]) :: struct()
  def outcomes(listed), do: %PropertyDamage.Next.Outcomes{listed: listed}

  @doc """
  Builds the plan of `model` from a seed, or rebuilds it from a journal,
  without executing anything, so that a test can read what a seed or a
  journal would send before anything runs.

      plan = PropertyDamage.Next.plan(Wallet.Model, 1)
      length(plan.steps)
      #=> 20

      journal = PropertyDamage.Next.Journal.from_binary(binary, model: Wallet.Model)
      plan = PropertyDamage.Next.plan(Wallet.Model, journal)

  From a seed, every draw is fresh and the plan's journal records each one.
  From a journal, generation runs again against its entries: a stored value
  that still fits is kept, and a stored pick that is no longer offered
  withdraws its slot. A journal recorded on a different spec list raises
  `PropertyDamage.Next.ModelChangedError`, and so does a journal that
  records, for a leaf outside the lanes, an outcome index outside the
  outcomes the simulator now lists for it (see `outcomes/1`).

  A journal records the number of slots its plan had, and a plan rebuilt
  from it has that many slots.

  A plan may have two lanes. After the `:max_steps` slots of the prefix,
  lane 1 and lane 2 hold `:lane_steps` slots each, and their steps
  interleave on a schedule that PropertyDamage draws into the journal and
  simulates in one process (see `PropertyDamage.Next.Plan` for
  `schedule`, and `PropertyDamage.Next.Adapter` for the places a step
  lets the other lane in). Each lane is generated from the predicted
  state after the prefix, and folds only its own steps: a `when:` in a
  lane holds when that lane runs alone after the prefix, so a step can
  name a value of the prefix or of an earlier step of its own lane, never
  one of the other lane. Every leaf of a lane step is a point of the
  schedule, a step without leaves being its one leaf, and so is each
  yield of a leaf; the kind of schedule depends on the model (see
  `PropertyDamage.Next.Plan`). Once the schedule is drawn, PropertyDamage
  predicts the lane leaves again in the order they complete when no leaf
  yields, starting from the predicted state after the prefix, so a leaf's
  prediction reads the state the other lane's earlier leaves left. This
  draws nothing and asks no `when:` again: the commands, the entries sent
  and the schedule stay as each lane drew them, and only the plan's
  `predicted` events of the lane leaves change.

  A lane leaf whose command or assigns name a value (a placeholder of an
  `external()` field) that the earlier leaf of its lane that creates it does
  not create in that order is skipped: it has no predicted events, and a later
  leaf that names a value of a skipped leaf is skipped too. For example, a
  lane may draw a refund id for a later leaf while it predicts its own refund
  booked. If the other lane's refund runs first and leaves too little, this
  lane's refund is predicted refused and creates no id, so the later leaf that
  names the id is skipped. Rebuilding a plan of a model with alternatives from
  a two-lane journal that holds a schedule entry of a whole step, as
  PropertyDamage wrote before each leaf had its own points, raises
  `ArgumentError`. [Steps with alternatives](expansions.md#two-lanes) teaches
  the two lanes.

  Options:

    * `:max_steps` - the number of slots, or with two lanes the number of
      prefix slots (default 20). Given with a journal, it must equal the
      journal's number of slots, or `ArgumentError` is raised
    * `:lanes` - `1` (default): every step runs one after another; `2`:
      after the prefix, two lanes run on a simulated schedule
    * `:lane_steps` - the number of slots in each lane, a non-negative
      integer (default 3 with `lanes: 2`)
    * `:yields` - the most times one leaf of a lane step may yield, a
      non-negative integer (default 1 with `lanes: 2`); a step without
      alternatives is one leaf, so for it the bound is per step.
      PropertyDamage draws a schedule position for each point a lane-1 leaf
      may have, so the bound lets the whole schedule be drawn before anything
      runs

    * `:engine` - the module that draws each value (default
      `PropertyDamage.Next.Engine.Native`)
    * `:dependent_stream_data` - `:warn` (default) or `:raise`: what to do
      when a `from/2` function, a `fields:` function or a dependent assign
      returns a StreamData generator the engine cannot fit. `:warn` draws
      it, logs one warning per site and lists the site in the plan's
      `kept`; `:raise` raises
      `PropertyDamage.Next.DependentStreamDataError` at its first draw. See
      `PropertyDamage.Next.Engine`.

  `:lane_steps` or `:yields` given without `lanes: 2` raises
  `ArgumentError`. A journal records its lanes: one lane when it holds no
  lanes, as every journal saved before lanes existed does. A plan rebuilt
  from it has the lanes it recorded, and each of `:lanes`, `:lane_steps`
  and `:yields` the caller gives must equal the journal's, or
  `ArgumentError` is raised.
  """
  @spec plan(module(), integer() | Journal.t(), keyword()) :: Plan.t()
  def plan(model, seed_or_journal, opts \\ []) when is_atom(model) do
    plan_opts =
      opts
      |> Keyword.validate!(@plan_opts)
      |> slots!(seed_or_journal, opts)
      |> lanes!(seed_or_journal, opts)

    mode!(plan_opts[:dependent_stream_data])
    specs = Model.specs!(model)
    plan = build(model, specs, seed_or_journal, plan_opts)
    warn(plan.kept, [])
    plan
  end

  @doc """
  Builds plans of `model` and executes each against the adapter, until a
  plan fails or `:max_plans` plans have passed, so that a test finds a
  plan on which the system and the model disagree, shrunk to a small one.

      case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1) do
        {:ok, report} ->
          IO.puts(PropertyDamage.Next.Report.format(report))

        {:error, failure} ->
          File.write!("withdraw.journal", PropertyDamage.Next.Journal.to_binary(failure.journal))
          IO.puts(PropertyDamage.Next.Failure.format(failure))
      end

  [Getting started with the new engine](next_getting_started.md#8-run-it)
  runs a first model, and [Running in ExUnit](next_exunit.md) calls this
  function from a test.

  Plan 1 is built from `:seed`; every later plan from a seed derived from
  `:seed` and the plan's number alone, so the same options build the same
  plans. Each plan gets its own execution: the adapter's `setup/2`, one
  `execute/3` per leaf, then `teardown/1` if the adapter defines it. A leaf
  is a command PropertyDamage sends: a step whose spec has alternatives (see
  `PropertyDamage.Next.StepSpec`) sends each of its leaves in order, with
  the leaf's command and merged assigns (see `PropertyDamage.Next.Step`),
  and a step without alternatives sends its own command and assigns. A
  value the system created for an earlier leaf, of the same step or of an
  earlier one, reaches a later leaf as the real value. After each leaf the
  model's check projections and its command-sequence projection fold the
  events the adapter returned, and their checks run with the leaf's
  command; a projection named in both roles folds and checks once. A
  failing leaf fails the run at its step, and the failure names the
  command that was sent: its `leaf` key and, in the printed text, the
  command's module (see `PropertyDamage.Next.Failure`).

  Two checks bound each execution: `@check at: :startup` checks run once
  after the adapter's setup and before the first leaf, on the projections'
  initial states, and `@check at: :teardown` checks run once after the last
  leaf of both lanes, on the final states, and before the adapter's
  teardown. A lifecycle check receives its projection's state and the phase
  atom. A failing startup check fails the run with the step `:startup` and
  no leaf sent; a teardown check runs only when every leaf passed, and its
  failure has the step `:teardown`. Neither runs again for a plan rebuilt
  while it runs (see `PropertyDamage.Next.outcomes/1`). This engine has no
  pollers, so its teardown point is the return of the last leaf, not the
  moment pollers settle, and it runs one target, so no teardown check runs
  after a failure.

  PropertyDamage always compares each leaf's real events with the events the
  model's simulator predicted for it, after the leaf completes and before the
  checks run: the count, the module at each position, then every field with
  `==`, recursively through structs, maps, lists and tuples. A field whose
  prediction holds a placeholder (a value marked `PropertyDamage.external()`
  or `PropertyDamage.maybe_external()`) equals only the real value that
  placeholder stands for, so a system that answers with a value created for
  another command differs. A real `nil` for a field marked `external()`
  differs too, at the leaf that should have created it; a real `nil` for a
  field marked `maybe_external()` passes, and a later command that picks the
  value is sent `nil`. A stamped mint marker equals only the value
  PropertyDamage sent for it. A difference fails the run at the leaf's step
  with `{:events_differ, leaf_key, predicted, real}` (see
  `PropertyDamage.Next.Failure`). This finds a fault the model holds no check
  for, as long as the simulator predicts the events that show it; when the
  predicted and the real events differ, either the system or the simulator is
  wrong. A leaf whose call fails is not compared.

  A simulator may list several outcomes for a command with `outcomes/1`. The
  plan predicts the outcome the leaf assumes, the first listed unless the
  journal records another. When the real events differ from it and match
  another listed outcome, the first such in the listed order, PropertyDamage
  records that outcome in the plan's journal under `{leaf_key, :outcome}`,
  rebuilds the plan from that journal, as `plan/3` would, and goes on with the
  rebuilt plan's next leaf: the leaves already sent stay as they were, no leaf
  is sent twice, and the steps after the leaf follow the outcome taken (a
  `when:` evaluated again, a stored pick no longer offered withdrawing its
  slot). The rebuilt plan is the same plan as run: it counts once against
  `:max_plans` and has the same `:max_steps` slots. When the real events match
  no listed outcome, the leaf fails with
  `{:events_differ, leaf_key, predicted, real}`, `predicted` being the outcome
  PropertyDamage assumed. A leaf whose call fails takes no other outcome. The
  same holds inside the lanes: the rebuilt plan keeps the schedule as run and,
  in both lanes, the leaves already sent, so a replay of the journal as run
  runs the same order.

  With `lanes: 2`, the prefix steps run first, each to completion, and
  then the two lanes' steps run interleaved as the plan's schedule says,
  one point at a time. Each lane runs its leaves in order, and the other
  lane may run between two leaves of one step and between a yield of a
  leaf and the point that resumes it; each leaf may yield at most
  `:yields` times. A leaf's events fold, and the checks run, when it
  completes, so leaves of the two lanes fold in the order they complete.
  The comparison covers every leaf, those inside the lanes included: a
  lane leaf is compared with the events predicted for it in the order the
  lane leaves complete when no leaf yields, from the predicted state after
  the prefix (see `plan/3`). So the simulator must predict every command
  of a lane in every state the other lane's leaves can leave: a simulator
  that predicts a refund booked without looking at what the other lane
  refunded fails a correct system.

  Two lane leaves overlap when one started before the other finished: a leaf
  yields and the other lane runs inside it. PropertyDamage then considers
  every sequential order of the lane leaves that keeps each lane's own order
  and the real order of the leaves that did not overlap. After each lane leaf
  completes, PropertyDamage drops the orders whose predictions do not explain
  the real events so far, by the comparison above, an order explaining a leaf
  whose simulator listed outcomes when one of them matches; later leaves are
  predicted once per order still standing, each from that order's state. A
  leaf of the other lane that is still open when a leaf completes may have
  taken effect first, so the orders place it there too, and its real events
  are checked when it completes. The run fails at the leaf where no order is
  left, with `{:events_differ, leaf_key, predicted, real}`: `predicted` comes
  from the first order PropertyDamage tried at the leaf, which explains every
  other lane leaf that had completed, and
  `PropertyDamage.Next.Failure.format/1` says how many orders PropertyDamage
  tried at the leaf and which one the prediction comes from. A plan without
  overlap has one order, the one `plan/3` predicted, and calls no simulator
  while it runs.

  A lane leaf that names a value its lane did not create is skipped, as
  `plan/3` describes: it is not sent, not compared and predicts nothing,
  and the run report counts it. After an overlap, when more than one order
  may stand, it is sent if the real events of the leaf that creates the
  value hold it, and skipped otherwise.

  Returns `{:ok, report}` when every plan passed, or
  `{:error, %PropertyDamage.Next.Failure{}}` for the first plan that failed,
  shrunk unless `shrink: false`; its journal replays the final plan with
  `replay/2`. The failure's plan and journal are the plan as run and its
  journal, with the outcomes its leaves took recorded, both with and without a
  shrink. Both carry a `PropertyDamage.Next.Report`: for a failure, in its
  `report` field. The report holds the plan count, the withdrawn slots, the
  `kept` sites where PropertyDamage's engine drew a dependent StreamData
  generator it cannot fit (see `PropertyDamage.Next.Engine`; a warning names
  each site once per run), the specs each layer changed, the specs the search
  never drew, per target, how many leaves set each assign and how often the
  adapter acknowledged it, per listed outcome how many compared leaves matched
  it, and per command how many lane leaves were skipped.
  `PropertyDamage.Next.Report.format/1` renders it as text.

  A run whose plans all passed still fails in two cases, each a
  `%Failure{}` with `plan`, `journal` and `step` set to `nil`:

    * an assign some step set was acknowledged by no port, and the target
      does not list it in `:ignored_assigns`. The reason is
      `{:unacknowledged_assigns, rows}`, the rows being those of the
      report for each such key. This catches a fault the model draws and
      the adapter silently ignores. A plan that failed first wins; its
      report still carries the counts
    * `never_drawn: :fail` is given and the search never drew some spec.
      The reason is `{:never_drawn, rows}`

  The shrink edits the failing plan's journal as run and rebuilds each
  candidate plan from the edited journal by generation, so every candidate is
  a plan the model can build; each is executed. It removes steps in blocks,
  lowers values (an integer to its lower bound first, then by bisection; a
  member toward the first of its list; a StreamData value down its shrink
  tree), and lets generation withdraw a step whose pick is no longer offered.
  The pick of an alternative is a member, so it lowers toward the first
  alternative offered. The leaves of a step go with it: no edit removes one
  leaf alone, and a step goes together with the later steps that hold a value
  it or one of its leaves created. When no other edit is kept, the shrink
  lifts a child: it replaces the step, or an entry below it, by one of the
  entries of the alternative it picked, moving that entry's draws one level
  up, and tries the result only when the rebuilt plan counts fewer steps,
  leaves and entries above leaves. In a plan with two lanes of a model with
  alternatives, before the lift, the shrink may also remove a lane-1 step and
  give its latest schedule position to the first point of the next lane-1
  step, so that step runs where it ran; a lift leaves the schedule entries as
  they are. A candidate is kept when it fails the same way: the same failed
  check, the same adapter error (its tag, for a tagged tuple), the same
  exception module, or for a difference of events the same kind of difference
  (the count of events, the module of an event, or its fields), at the same
  step or an earlier one; a difference at another leaf of the same step is at
  the same step. A failure at `:startup` or at `:teardown` is kept only by a
  candidate that fails at the same place: a step failure and a teardown
  failure never replace each other, and a startup failure shrinks to the
  smallest plan generation allows, since no step affects it. The shrink's
  executions compare events, and take other listed outcomes, as the run does;
  a candidate that fails is held as its plan as run, so the recorded outcomes
  stay in every later candidate. Within one shrink a plan is kept at most
  once, so a candidate whose plan as run was kept before is not kept again,
  and every shrink ends. The same run gives the same final plan and the
  same number of shrink runs.

  Options:

    * `:model` - the model module (required)
    * `:adapter` - the adapter module (required)
    * `:seed` - an integer (required)
    * `:config` - passed to the adapter's `setup/2` (default `%{}`)
    * `:ignored_assigns` - the assign keys the target's adapter never acts
      on (default `[]`). `:adapter`, `:config` and `:ignored_assigns`
      describe the run's one target. A key that no spec of the model sets
      raises `ArgumentError` before the first plan. The check reads the keys
      of `assigns:` maps only: it cannot see the keys an `assigns:` function
      returns, since the function runs at a draw, so while any spec of the
      model holds such a function it refuses no key. An adapter that
      acknowledges an ignored key raises
      `PropertyDamage.Next.AcknowledgedIgnoredAssignError` (see
      `PropertyDamage.Next.Runtime.ack/2`)
    * `:never_drawn` - `:report` (default) lists the specs the search never
      drew in the report; `:fail` also fails a run that passed, as above
    * `:max_steps` - the number of slots per plan, or with two lanes the
      number of prefix slots (default 20)
    * `:lanes`, `:lane_steps`, `:yields` - as for `plan/3`: `lanes: 2`
      adds two lanes of `:lane_steps` slots (default 3) after the prefix,
      whose leaves may each yield at most `:yields` times (default 1), a
      step without alternatives being one leaf
    * `:max_plans` - the most plans to build (default 100)
    * `:engine` - the module that draws each value (default
      `PropertyDamage.Next.Engine.Native`)
    * `:shrink` - whether to shrink the failing plan (default `true`)
    * `:max_shrink_runs` - the most plans executed while shrinking, the
      final execution of the shrunk plan included (default 500). When the
      budget ends the search, the failure's `shrink_ended` is `:cap` and
      `PropertyDamage.Next.Failure.format/1` says the plan may shrink
      further
    * `:max_shrink_time` - a positive integer of milliseconds, or `nil`
      (default) for no limit. The shrink reads its clock when it starts,
      before each execution of a candidate (where `:max_shrink_runs` is
      checked) and when it ends, and stops at the first check where the
      time since the start is at least the limit; the failure's
      `shrink_ended` is then `:time`, its `shrink_time` is the milliseconds
      the shrink took, and `PropertyDamage.Next.Failure.format/1` says the
      plan may shrink further. When both limits are spent at one check,
      `shrink_ended` is `:cap`. A check never interrupts an execution, so
      no command is cut short, and a shrink passes the limit by at most one
      plan execution: the closing execution of the kept plan starts only
      while the limit has not passed, and once it has, the kept plan is the
      last failing plan already executed. With a time limit, the kept plan
      can differ between two runs of one seed, since where the clock stops
      the shrink depends on the machine; replaying a kept plan's journal is
      not affected
    * `:dependent_stream_data` - `:warn` (default) or `:raise`, as for
      `plan/3`

  Three misuses of `PropertyDamage.Next.Runtime.ack/2` raise out of this
  function, and none is a failure or shrunk:
  `PropertyDamage.Next.AcknowledgedUnsetAssignError` for an assign the
  step did not set, `PropertyDamage.Next.AcknowledgedIgnoredAssignError`
  for an assign the target ignores, and
  `PropertyDamage.Next.AcknowledgedWithoutRuntimeError` for a first
  argument that is not the runtime `setup/2` received.

  Raises `ArgumentError`, before the first plan, when the model's check
  projections or its command-sequence projection declare a check form this
  engine does not run; it runs `@check every: N`, `@check every: CommandModule`,
  `@check every: [CommandModule, ...]`, `@check at: :startup` and
  `@check at: :teardown`. An `every: []` raises, since it would never run.
  An `@eventually` check raises: its poller needs events that arrive between
  steps, and this engine's state changes only when a leaf returns. Any
  `@compare` raises as well: a run has one target, so there is nothing to
  compare across targets.
  """
  @spec run(keyword()) :: {:ok, Report.t()} | {:error, Failure.t()}
  def run(opts), do: run(opts, clock: fn -> System.monotonic_time(:millisecond) end)

  # `seams` exists for tests: `clock` is a zero-arity function that answers
  # integer milliseconds, read by the shrink instead of the system clock.
  @doc false
  @spec run(keyword(), keyword()) :: {:ok, Report.t()} | {:error, Failure.t()}
  def run(opts, seams) do
    clock = seams |> Keyword.validate!([:clock]) |> Keyword.fetch!(:clock)
    opts = Keyword.validate!(opts, @run_opts)
    model = module!(opts, :model)
    adapter = module!(opts, :adapter)
    seed = seed!(opts[:seed])
    max_steps!(opts[:max_steps])
    plan_opts = opts |> Keyword.take(Keyword.keys(@plan_opts)) |> lanes!(seed, opts)
    max_plans = max_plans!(opts[:max_plans])
    shrink = shrink!(opts[:shrink])
    max_shrink_runs = max_shrink_runs!(opts[:max_shrink_runs])
    max_shrink_time = max_shrink_time!(opts[:max_shrink_time])
    mode!(opts[:dependent_stream_data])
    never_drawn!(opts[:never_drawn])
    specs = Model.specs!(model)
    ignored = ignored!(opts[:ignored_assigns], specs)
    projections = Checks.load!(model)
    table = AssignCounts.new()
    execution_opts = execution_opts(model, specs, ignored, plan_opts)

    try do
      searched =
        search(model, specs, seed, max_plans, plan_opts, table, fn plan, counts ->
          Execution.as_run(
            plan,
            adapter,
            opts[:config],
            projections,
            [counts: counts] ++ execution_opts
          )
        end)

      counts = AssignCounts.rows(table)

      ctx = %{
        model: model,
        specs: specs,
        plan_opts: plan_opts,
        shrink: shrink,
        max_shrink_runs: max_shrink_runs,
        max_shrink_time: max_shrink_time,
        clock: clock,
        never_drawn: opts[:never_drawn],
        ignored: ignored,
        adapter: adapter,
        counts: counts,
        execute: &Execution.as_run(&1, adapter, opts[:config], projections, execution_opts)
      }

      finish(searched, ctx)
    after
      AssignCounts.delete(table)
    end
  end

  # Each plan is executed once; a plan rebuilt during its execution, after
  # a leaf took another listed outcome, is that same plan as run, so it
  # counts once. What the search has seen comes from the plan as run.
  defp search(model, specs, seed, max_plans, plan_opts, table, execute) do
    seen = %{
      plans: 0,
      warned: [],
      drawn: MapSet.new(),
      eligible: MapSet.new(),
      withdrawn: [],
      outcomes: %{},
      skipped: %{}
    }

    Enum.reduce_while(1..max_plans, seen, fn number, before ->
      {plan, drawn} = trace(model, specs, plan_seed(seed, number), plan_opts)
      seen = observe(before, plan, number)

      case execute.(plan, table) do
        {:ok, ran} ->
          {:cont, observe_run(seen, before, plan, ran, number)}

        {:error, step, reason, sent, ran} ->
          seen = observe_run(seen, before, plan, ran, number)

          drawn =
            if ran.plan == plan,
              do: drawn,
              else: model |> trace(specs, ran.plan.journal, plan_opts) |> elem(1)

          found = %{
            plan: ran.plan,
            drawn: drawn,
            step: step,
            reason: reason,
            sent: sent,
            orders: ran.orders,
            leaf: ran.leaf
          }

          {:halt, {found, seen}}
      end
    end)
  end

  # What the search has seen once plan `number` ran: a plan rebuilt during
  # its execution replaces the plan it was built as in the withdrawn slots,
  # and adds its own kept sites and specs; the outcome rows of its compared
  # leaves are counted.
  defp observe_run(seen, before, plan, ran, number) do
    seen =
      if ran.plan == plan,
        do: seen,
        else: observe(%{seen | withdrawn: before.withdrawn}, ran.plan, number)

    %{
      seen
      | outcomes: Enum.reduce(ran.outcomes, seen.outcomes, &count_outcomes/2),
        skipped: Enum.reduce(ran.skipped, seen.skipped, &Map.update(&2, &1, 1, fn n -> n + 1 end))
    }
  end

  # One compared leaf whose simulator listed outcomes: a row for each
  # outcome it listed, and one more count for the outcome it matched.
  defp count_outcomes(%{command: command, listed: listed, index: index}, counted) do
    listed
    |> Enum.with_index(1)
    |> Enum.reduce(counted, fn {events, outcome}, counted ->
      add = if outcome == index, do: 1, else: 0

      Map.update(
        counted,
        {command, outcome},
        %{events: events, count: add},
        &%{&1 | count: &1.count + add}
      )
    end)
  end

  # What the search has seen after plan `number`: the plan count, the kept
  # sites warned about, the specs drawn or offered at some slot, and the
  # slots withdrawn.
  defp observe(seen, plan, number) do
    %{
      seen
      | plans: number,
        warned: warn(plan.kept, seen.warned),
        drawn: Enum.reduce(plan.steps, seen.drawn, &MapSet.put(&2, &1.spec_id)),
        eligible: Enum.reduce(plan.eligible, seen.eligible, &MapSet.put(&2, &1)),
        withdrawn: seen.withdrawn ++ plan.withdrawn
    }
  end

  defp finish({found, seen}, ctx) when is_map(found) do
    base = report(seen, ctx)
    # A candidate's edit can leave a leaf fewer listed outcomes than the
    # journal records for it: the rebuild assumes the first and drops the
    # entry rather than raise (see `plan/3`).
    build = &trace(ctx.model, ctx.specs, &1, rebuild_opts(ctx.plan_opts))

    {final, runs, ended, time, dropped, warned} =
      if ctx.shrink do
        shrink(found, build, ctx, seen.warned)
      else
        {found, 0, nil, 0, 0, seen.warned}
      end

    failure = %{
      failure(final, seen.plans, found, runs, dropped)
      | kept: warned,
        shrink_ended: ended,
        shrink_time: time
    }

    report = %{base | kept: warned, withdrawn: failure.withdrawn}
    {:error, %{failure | report: report}}
  end

  defp finish(seen, ctx) do
    report = report(seen, ctx)
    rows = Map.fetch!(report.assigns, ctx.adapter)

    case {unacknowledged(rows, ctx.ignored), report.never_drawn, ctx.never_drawn} do
      {[_ | _] = unacknowledged, _never_drawn, _mode} ->
        {:error, no_plan(report, {:unacknowledged_assigns, unacknowledged})}

      {[], [_ | _] = never_drawn, :fail} ->
        {:error, no_plan(report, {:never_drawn, never_drawn})}

      _passed ->
        {:ok, report}
    end
  end

  # The report of the search, before a shrink changes `kept` and `withdrawn`.
  defp report(seen, ctx) do
    never_drawn =
      for spec <- ctx.specs, spec.id not in seen.drawn do
        reason = if spec.id in seen.eligible, do: :never_chosen, else: :never_eligible
        %{spec: spec.id, command: spec.command, reason: reason}
      end

    %Report{
      plans: seen.plans,
      withdrawn: seen.withdrawn,
      kept: seen.warned,
      layers: Report.layers(ctx.specs),
      never_drawn: never_drawn,
      assigns: Map.put_new(ctx.counts, ctx.adapter, []),
      outcomes:
        seen.outcomes
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map(fn {{command, outcome}, %{events: events, count: count}} ->
          %{command: command, outcome: outcome, events: events, count: count}
        end),
      skipped:
        seen.skipped
        |> Enum.sort()
        |> Enum.map(fn {command, count} -> %{command: command, count: count} end)
    }
  end

  # The rows of each key that some step set and no port acknowledged, on
  # any command, and that the target does not ignore.
  defp unacknowledged(rows, ignored) do
    silent =
      rows
      |> Enum.group_by(& &1.key)
      |> Enum.filter(fn {key, key_rows} ->
        key not in ignored and Enum.sum(Enum.map(key_rows, & &1.set)) > 0 and
          Enum.sum(Enum.map(key_rows, & &1.acknowledged)) == 0
      end)
      |> Enum.map(&elem(&1, 0))

    Enum.filter(rows, &(&1.key in silent))
  end

  # A failure of a run whose plans all passed: no plan is to blame.
  defp no_plan(report, reason),
    do: %Failure{reason: reason, report: report, kept: report.kept}

  # Shrinks `found`, warning about each kept site of a candidate plan that
  # no earlier plan of the run named, and counting the candidates whose
  # rebuild raised: the shrinker skips those without a run. It calls `build`
  # once per candidate, so the sites warned about so far and the raises
  # counted so far live in the process dictionary for the length of the
  # shrink. The shrinker reads an execution as `:ok` or
  # `{:error, step, reason, plan_as_run}`, so the assigns each failing
  # candidate's leaf was sent live there too, by the plan as run, which is
  # the plan the shrinker adopts, and the final plan's go to its failure.
  defp shrink(found, build, ctx, warned) do
    execute = ctx.execute
    slot = {__MODULE__, :warned, make_ref()}
    sent_slot = {__MODULE__, :sent, make_ref()}
    Process.put(slot, {warned, 0})
    Process.put(sent_slot, %{plan_id(found.plan) => {found.sent, found.orders, found.leaf}})

    build = fn journal ->
      {plan, drawn} = build_counting(build, journal, slot)
      {warned, dropped} = Process.get(slot)
      Process.put(slot, {warn(plan.kept, warned), dropped})
      {plan, drawn}
    end

    execute = fn plan ->
      case execute.(plan) do
        {:error, step, reason, sent, ran} ->
          sent_slot
          |> Process.get()
          |> Map.put(plan_id(ran.plan), {sent, ran.orders, ran.leaf})
          |> then(&Process.put(sent_slot, &1))

          {:error, step, reason, ran.plan}

        {:ok, _ran} ->
          :ok
      end
    end

    try do
      {final, runs, ended, time} =
        Shrinker.search(
          found,
          build,
          execute,
          ctx.max_shrink_runs,
          ctx.max_shrink_time,
          ctx.clock
        )

      {sent, orders, leaf} =
        Map.get(Process.get(sent_slot), plan_id(final.plan), {nil, nil, nil})

      final = Map.merge(final, %{sent: sent, orders: orders, leaf: leaf})
      {warned, dropped} = Process.get(slot)
      {final, runs, ended, time, dropped, warned}
    after
      Process.delete(slot)
      Process.delete(sent_slot)
    end
  end

  # A plan as the shrinker tells plans apart.
  defp plan_id(plan), do: {plan.steps, plan.schedule}

  defp build_counting(build, journal, slot) do
    build.(journal)
  rescue
    exception ->
      {warned, dropped} = Process.get(slot)
      Process.put(slot, {warned, dropped + 1})
      reraise exception, __STACKTRACE__
  end

  # Logs one warning for each site of `kept` not in `warned`; returns the
  # sites warned about, in the order first seen.
  defp warn(kept, warned) do
    Enum.reduce(kept, warned, fn site, warned ->
      if site in warned do
        warned
      else
        Logger.warning(DependentStreamDataError.warning(site))
        warned ++ [site]
      end
    end)
  end

  @doc """
  Rebuilds the plan of `journal` and executes it once, so that a saved
  failure can be run again, for example after a fix or as a regression
  test.

      binary = File.read!("withdraw.journal")

      case PropertyDamage.Next.replay(binary, model: Wallet.Model, adapter: Wallet.Adapter) do
        {:ok, %{plans: 1}} -> IO.puts("the saved plan passes")
        {:error, failure} -> IO.puts(PropertyDamage.Next.Failure.format(failure))
      end

  [Failures and replay](next_failures_and_replay.md#replay-it) replays a
  saved journal, and [Running in ExUnit](next_exunit.md#3-keep-a-failure-as-a-regression-test)
  keeps one as a test.

  `journal` is a `%PropertyDamage.Next.Journal{}` or a binary saved by
  `PropertyDamage.Next.Journal.to_binary/1`. A binary is loaded with
  `PropertyDamage.Next.Journal.from_binary/2` given the `:model` option, so
  a journal saved in another VM replays without loading the model's modules
  first.

  The plan is built as `plan/3` rebuilds it, so a journal saved from a
  failure gives back the failing plan. A journal recorded on a different
  spec list, or one that records an outcome index the simulator no longer
  lists (see `outcomes/1`), raises `PropertyDamage.Next.ModelChangedError`
  before the adapter is called. Returns `{:ok, %{plans: 1, kept: kept, journal:
  journal}}` or `{:error, %PropertyDamage.Next.Failure{}}` with
  `plan_number` 1. `kept` in either lists the plan's kept sites, as for
  `run/1`.

  The plan starts from the outcomes the journal records (see `outcomes/1`),
  and a leaf whose real events match another listed outcome takes it as in
  `run/1`: the plan is rebuilt and the replay goes on. `journal` is the
  journal as run, with the outcomes taken recorded, and a failure's
  `journal` and `plan` are the journal and plan as run.

  Options, as for `run/1`:

    * `:model` and `:adapter` (required)
    * `:config` and `:ignored_assigns`
    * `:engine` and `:dependent_stream_data`
    * `:max_steps`, `:lanes`, `:lane_steps` and `:yields`

  `replay/2` takes no `:seed`, `:max_plans`, `:shrink`, `:max_shrink_runs`,
  `:max_shrink_time` or `:never_drawn`: it builds one plan and neither shrinks
  nor searches, and any of them raises `ArgumentError`. The journal records
  the number of slots, so `:max_steps` is not needed; if given, it must equal
  the journal's number of slots, or `ArgumentError` is raised. The journal
  also records its lanes, so `:lanes`, `:lane_steps` and `:yields` are not
  needed either; each one given must equal what the journal recorded, or
  `ArgumentError` is raised. The replay runs the journal's schedule, so a
  deterministic adapter replays a two-lane plan in the same interleaving. A
  two-lane journal of a model with alternatives that holds a schedule entry of
  a whole step raises `ArgumentError`, as for `plan/3`.

  The replay compares each leaf's events with the prediction as `run/1`
  does, overlapping lane leaves judged against every order they could
  have taken effect in, and it skips the same lane leaves the run skipped,
  writing nothing new in the journal. So a journal saved from a failure with
  `{:events_differ, leaf_key, predicted, real}` replays to that failure
  against a system that answers the same way. A failure `replay/2` returns
  holds the `leaf` that failed, as `run/1`'s does, and the three misuses of
  `PropertyDamage.Next.Runtime.ack/2` that raise out of `run/1` raise out
  of `replay/2` too.
  """
  @spec replay(Journal.t() | binary(), keyword()) ::
          {:ok, %{plans: 1, kept: [map()], journal: Journal.t()}} | {:error, Failure.t()}
  def replay(binary, opts) when is_binary(binary) do
    model = opts |> Keyword.validate!(@replay_opts) |> module!(:model)
    binary |> Journal.from_binary(model: model) |> replay(opts)
  end

  def replay(%Journal{} = journal, opts) do
    validated = Keyword.validate!(opts, @replay_opts)
    model = module!(validated, :model)
    adapter = module!(validated, :adapter)

    plan_opts =
      validated
      |> Keyword.take(Keyword.keys(@plan_opts))
      |> slots!(journal, opts)
      |> lanes!(journal, opts)

    mode!(plan_opts[:dependent_stream_data])
    specs = Model.specs!(model)
    ignored = ignored!(validated[:ignored_assigns], specs)
    plan = build(model, specs, journal, plan_opts)
    kept = warn(plan.kept, [])
    projections = Checks.load!(model)
    execution_opts = execution_opts(model, specs, ignored, plan_opts)

    case Execution.as_run(plan, adapter, validated[:config], projections, execution_opts) do
      {:ok, ran} ->
        {:ok, %{plans: 1, kept: warn(ran.plan.kept, kept), journal: ran.plan.journal}}

      {:error, step, reason, sent, ran} ->
        found = %{
          plan: ran.plan,
          step: step,
          reason: reason,
          sent: sent,
          orders: ran.orders,
          leaf: ran.leaf
        }

        {:error, %{failure(found, 1, found, 0, 0) | kept: warn(ran.plan.kept, kept)}}
    end
  end

  # What an execution needs from generation: a function that rebuilds a
  # plan from a journal, after a leaf took another listed outcome, and one
  # that predicts a lane leaf in an order of the lane leaves that is not the
  # plan's, after leaves of the two lanes overlapped.
  defp execution_opts(model, specs, ignored, plan_opts) do
    [
      ignored: ignored,
      rebuild: &build(model, specs, &1, rebuild_opts(plan_opts)),
      predict: &Generation.predict_leaf(model, &1, &2, &3)
    ]
  end

  # The options of a rebuild from a journal the engine wrote: a shrink
  # candidate, or the journal as run after a leaf took another outcome.
  defp rebuild_opts(plan_opts), do: Keyword.put(plan_opts, :stale_outcomes, :first)

  # The `:ignored_assigns` option: a list of keys, each set by some spec.
  defp ignored!(keys, specs) do
    unless is_list(keys) and Enum.all?(keys, &is_atom/1) do
      raise ArgumentError,
            "the :ignored_assigns option is a list of assign keys, got: #{inspect(keys)}"
    end

    set = specs |> Enum.flat_map(&Map.keys(&1.assigns)) |> MapSet.new()

    # The keys an assigns: function returns are known only at a draw, so with
    # such a function in the model an unlisted key cannot be called unknown.
    unseen = Enum.any?(specs, &(&1.assign_funs != []))

    case Enum.reject(keys, &(&1 in set)) do
      _unknown when unseen ->
        keys

      [] ->
        keys

      unknown ->
        raise ArgumentError,
              "the :ignored_assigns option names #{inspect(unknown)}, " <>
                "but no spec of the model sets #{if match?([_], unknown), do: "that key", else: "those keys"}"
    end
  end

  # The seed of plan `number` of a run started from `seed`: the run's seed
  # for plan 1, and for every later plan a value that depends on the two
  # numbers alone.
  defp plan_seed(seed, 1), do: seed
  defp plan_seed(seed, number), do: :erlang.phash2({:plan, seed, number}, 4_294_967_296)

  defp build(model, specs, seed_or_journal, opts),
    do: model |> trace(specs, seed_or_journal, opts) |> elem(0)

  defp trace(model, specs, seed_or_journal, opts) do
    journal = journal!(seed_or_journal, Journal.fingerprint(specs), model)
    Generation.trace(model, specs, journal, opts)
  end

  # The failure of `final`, a plan and the step and reason of its
  # execution, found as plan `number` of the run, whose first failing plan
  # was `found`. `runs` and `dropped` are the shrink's executions and the
  # candidates it dropped.
  defp failure(final, number, found, runs, dropped) do
    %Failure{
      plan_number: number,
      seed: found.plan.journal.seed,
      plan: final.plan,
      journal: final.plan.journal,
      withdrawn: final.plan.withdrawn,
      step: final.step,
      leaf: final.leaf,
      reason: final.reason,
      sent_assigns: final.sent,
      orders: final.orders,
      shrink_runs: runs,
      shrink_dropped: dropped,
      original: %{
        plan: found.plan,
        journal: found.plan.journal,
        step: found.step,
        reason: found.reason,
        withdrawn: found.plan.withdrawn
      }
    }
  end

  defp journal!(seed, fingerprint, _model) when is_integer(seed),
    do: %Journal{seed: seed, entries: %{}, fingerprint: fingerprint}

  defp journal!(%Journal{fingerprint: fingerprint} = journal, fingerprint, _model), do: journal

  defp journal!(%Journal{fingerprint: recorded}, fingerprint, model),
    do: raise(ModelChangedError, model: model, expected: recorded, actual: fingerprint)

  defp journal!(other, _fingerprint, _model) do
    raise ArgumentError,
          "a plan is built from an integer seed or a journal, got: #{inspect(other)}"
  end

  defp module!(opts, key) do
    case opts[key] do
      module when is_atom(module) and module not in [nil, true, false] ->
        module

      other ->
        raise ArgumentError, "the #{inspect(key)} option is a module, got: #{inspect(other)}"
    end
  end

  defp seed!(seed) when is_integer(seed), do: seed

  defp seed!(other),
    do: raise(ArgumentError, "the :seed option is an integer, got: #{inspect(other)}")

  # The plan options with the number of slots settled: a journal's own when
  # it records one, else the :max_steps option. A :max_steps option the
  # caller gave must then match the journal's.
  defp slots!(plan_opts, %Journal{max_steps: recorded}, given) when is_integer(recorded) do
    case Keyword.fetch(given, :max_steps) do
      {:ok, ^recorded} ->
        :ok

      {:ok, other} ->
        raise ArgumentError,
              "the journal was recorded with max_steps #{recorded}, " <>
                "but the :max_steps option is #{inspect(other)}"

      :error ->
        :ok
    end

    Keyword.put(plan_opts, :max_steps, recorded)
  end

  defp slots!(plan_opts, _seed_or_journal, _given) do
    max_steps!(plan_opts[:max_steps])
    plan_opts
  end

  # The plan options with the lanes settled: `:lanes` is 1 or 2, and with
  # two lanes `:lane_steps` and `:yields` are integers, the defaults filled
  # in. A journal fixes all three, so a lane option the caller gave must
  # match what the journal recorded; one lane is what a journal without
  # lanes recorded.
  defp lanes!(plan_opts, seed_or_journal, given) do
    lanes = lane_count!(plan_opts[:lanes])
    lane_steps = count!(plan_opts[:lane_steps], "lane_steps")
    yields = count!(plan_opts[:yields], "yields")

    settled =
      case seed_or_journal do
        %Journal{lanes: recorded} ->
          recorded!(recorded, lanes, lane_steps, yields, given)

        _seed ->
          {lanes, lane_steps, yields}
      end

    case settled do
      {1, steps, _count} when steps != nil ->
        raise ArgumentError, "the :lane_steps option needs lanes: 2"

      {1, nil, count} when count != nil ->
        raise ArgumentError, "the :yields option needs lanes: 2"

      {1, nil, nil} ->
        Keyword.merge(plan_opts, lanes: 1, lane_steps: nil, yields: nil)

      {2, steps, count} ->
        Keyword.merge(plan_opts, lanes: 2, lane_steps: steps || 3, yields: count || 1)
    end
  end

  defp recorded!(recorded, lanes, lane_steps, yields, given) do
    {count, steps, max_yields} =
      case recorded do
        nil -> {1, nil, nil}
        %{count: count, steps: steps, yields: max_yields} -> {count, steps, max_yields}
      end

    if Keyword.has_key?(given, :lanes), do: same!(:lanes, count, lanes)

    if count == 1 do
      {1, lane_steps, yields}
    else
      if lane_steps != nil, do: same!(:lane_steps, steps, lane_steps)
      if yields != nil, do: same!(:yields, max_yields, yields)
      {count, steps, max_yields}
    end
  end

  defp same!(_key, recorded, recorded), do: :ok

  defp same!(key, recorded, given) do
    raise ArgumentError,
          "the journal was recorded with #{key} #{recorded}, " <>
            "but the #{inspect(key)} option is #{inspect(given)}"
  end

  defp lane_count!(lanes) when lanes in [1, 2], do: lanes

  defp lane_count!(other),
    do: raise(ArgumentError, "the :lanes option is 1 or 2, got: #{inspect(other)}")

  defp count!(nil, _name), do: nil
  defp count!(n, _name) when is_integer(n) and n >= 0, do: n

  defp count!(other, name),
    do: raise(ArgumentError, "#{name} is a non-negative integer, got: #{inspect(other)}")

  defp max_steps!(n) when is_integer(n) and n >= 0, do: n

  defp max_steps!(other),
    do: raise(ArgumentError, "max_steps is a non-negative integer, got: #{inspect(other)}")

  defp max_plans!(n) when is_integer(n) and n > 0, do: n

  defp max_plans!(other),
    do: raise(ArgumentError, "max_plans is a positive integer, got: #{inspect(other)}")

  defp shrink!(flag) when is_boolean(flag), do: flag

  defp shrink!(other),
    do: raise(ArgumentError, "the :shrink option is a boolean, got: #{inspect(other)}")

  defp never_drawn!(mode) when mode in [:report, :fail], do: mode

  defp never_drawn!(other) do
    raise ArgumentError, "the :never_drawn option is :report or :fail, got: #{inspect(other)}"
  end

  defp mode!(mode) when mode in [:warn, :raise], do: mode

  defp mode!(other) do
    raise ArgumentError,
          "the :dependent_stream_data option is :warn or :raise, got: #{inspect(other)}"
  end

  defp max_shrink_runs!(n) when is_integer(n) and n > 0, do: n

  defp max_shrink_runs!(other),
    do: raise(ArgumentError, "max_shrink_runs is a positive integer, got: #{inspect(other)}")

  defp max_shrink_time!(nil), do: nil
  defp max_shrink_time!(n) when is_integer(n) and n > 0, do: n

  defp max_shrink_time!(other) do
    raise ArgumentError,
          "max_shrink_time is a positive integer of milliseconds, got: #{inspect(other)}"
  end
end
