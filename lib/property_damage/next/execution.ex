defmodule PropertyDamage.Next.Execution do
  @moduledoc false
  # Executes one plan against the system under test: the adapter's setup,
  # one `execute/3` per leaf in slot order, the checks after each leaf, and
  # the adapter's teardown.
  #
  # Two checks bound the execution (see `PropertyDamage.Next.Checks`). The
  # startup checks run once after setup succeeded and before the first leaf
  # reaches the adapter; a failure ends the execution with the step key
  # `:startup`, no leaf sent, and the adapter's teardown still runs. The
  # teardown checks run once after the last leaf of both lanes completed and
  # before the adapter's teardown, only when every leaf passed; a failure
  # has the step key `:teardown` and the plan as run. A failing setup runs
  # neither, and neither runs again for a plan rebuilt while the execution
  # runs. This engine has no pollers, so the teardown point is the return of
  # the last leaf, not a settled state, and it runs one target, so no
  # teardown check follows a failure.
  #
  # A leaf is a command PropertyDamage sends (see `PropertyDamage.Next.Step`). A step
  # with leaves sends each of its leaves in order, each with its own command
  # and merged assigns, and its drawn command only when a leaf is that
  # command. A step without leaves sends its own command and assigns under
  # its step key, as its one leaf. A leaf's real events are stored under its
  # key, the key its predicted events have in `Plan.predicted`.
  #
  # A leaf is one or more points. Its first point is its call to
  # `execute/3`; each `{:yield, continuation}` it answers adds one, the next
  # point being the call to that continuation, and the leaf completes at
  # the point that answers `{:ok, events}`. In a plan with one lane, and in
  # the prefix of a plan with two, each continuation is called at once.
  # The two lanes run after the prefix, in one process, one point at a
  # time: at each turn the plan's schedule picks the lane whose next point
  # runs (see `PropertyDamage.Next.Plan`). Each lane runs the leaves of its
  # steps in order, a step without leaves being its own one leaf, so the
  # other lane may run between two leaves of one step and between a yield
  # and the point that resumes it. Each leaf may yield at most `yields`
  # times. A schedule of whole steps, the one a model without alternatives
  # draws, holds one integer per point; it is read as the position it
  # counts flat, so both kinds run here. The rule that picks the lane is
  # the one of `PropertyDamage.Next.Schedule`, shared with generation. A
  # leaf's events fold, and the checks run with the leaf's command, when it
  # completes, so leaves of two lanes fold in the order they complete.
  #
  # A completed leaf's real events are first compared with the events the
  # simulator predicted for it: the count, then the module at each
  # position, then every field. A field whose prediction holds a
  # placeholder equals only the value the placeholder resolves to from the
  # real events stored so far, this leaf's included; one that does not
  # resolve differs, and so does one that resolves to `nil` unless the
  # placeholder accepts a real `nil` (see `accepts_nil?/2`). A stamped mint
  # marker equals only the value sent for it; one without a stamp differs.
  # A difference fails the leaf before its checks run. Every completed leaf
  # is compared. A leaf whose call fails is not compared.
  #
  # A lane leaf is judged against the orders of the lane leaves: the
  # sequential orders of the completed lane leaves that keep each lane's
  # own order and the real order of the leaves that did not overlap, two
  # leaves overlapping when one started before the other finished (see
  # `judge_lane/3`). After each lane leaf completes, the orders whose
  # predictions do not explain the real events so far are dropped, and the
  # run fails at the leaf where no order is left. Without an overlap there
  # is one order, the one generation predicted the lane leaves in (the
  # order they complete when no leaf yields), and its predictions come from
  # the plan, so such a run calls no simulator. Any other order predicts
  # its leaves from its own state, through the `:predict` function the
  # caller gives.
  #
  # A leaf whose simulator listed outcomes (`Plan.outcomes`) is predicted
  # with the outcome it assumed. When its real events differ from that
  # outcome, they are compared by the same rule with each other listed
  # outcome in the listed order, and the first that matches is taken: the
  # plan's journal records it under `{leaf, :outcome}` (an index counted
  # from 1; the first listed outcome is recorded by having no entry), the
  # plan is rebuilt from that journal by the `:rebuild` function the caller
  # gives, and the execution goes on with the rebuilt plan's first leaf not
  # yet sent. No leaf is sent twice. The rebuilt plan must start with the
  # leaves already sent, with the same keys and commands, in the prefix and
  # in each lane, and a prefix leaf's rebuilt plan must predict the taken
  # outcome for it; anything else raises. Inside the lanes, an order stands
  # when some listed outcome explains each of its leaves, and the first
  # standing order decides the outcome a leaf took; the rebuilt plan's
  # schedule keeps the positions it had (see `PropertyDamage.Next.Plan`), so
  # the lanes go on as they ran. The real events already stored stay, so a
  # placeholder of a leaf already run resolves as before. When the real
  # events match no listed outcome, the leaf fails with the assumed outcome
  # as its prediction. `as_run/5` answers the plan as run, one row per
  # compared leaf with listed outcomes naming the outcome it matched, the
  # lane leaves skipped, and the orders tried.
  #
  # A lane leaf whose command or assigns name a value its lane did not create
  # is skipped (`PropertyDamage.Next.Skip`): it takes its turn in the
  # schedule without a call, and is not compared or folded. While one order
  # stands and it is the plan's, the plan's predictions decide, as they did
  # for generation; otherwise the real events of the creating leaf do.
  #
  # Before a leaf reaches the adapter, its command and assigns are made
  # concrete. A placeholder becomes the value the system created: the field at
  # the placeholder's path in the real event at its index, among the events
  # its leaf returned. A mint marker becomes a value derived from a nonce
  # drawn once per execution and from the marker's stamp, the leaf and
  # field generation drew it for, so every leaf that holds one marker sends
  # one value, and every execution, a replay of the same journal included,
  # sends values no earlier execution sent. A marker without a stamp is
  # given one from where it sits in the leaf. The adapter receives neither
  # kind of marker, nor a step, a slot or a journal key.
  #
  # The execution stops at the first leaf that fails: the adapter answers
  # `{:error, reason}`, raises, exits or throws, its events differ from the
  # prediction, a check fails, or a value cannot be made concrete. The
  # failure names the leaf's step, and the execution's answer names the leaf
  # (see `ran`). A step the other lane left open is
  # dropped then, and its continuation is never called.

  require Logger

  alias PropertyDamage.Mint

  alias PropertyDamage.Next.{
    AcknowledgedIgnoredAssignError,
    AcknowledgedUnsetAssignError,
    AcknowledgedWithoutRuntimeError,
    AssignCounts,
    Checks,
    Placeholder,
    Plan,
    Runtime,
    Schedule,
    Skip,
    Step
  }

  @type reason ::
          {:check, atom(), String.t()}
          | {:adapter_error, term()}
          | {:raise, Exception.t()}
          | {:events_differ, term(), [struct()], [struct()]}

  @doc """
  Executes `plan`. Returns `:ok`, or `{:error, step_key, reason, sent}` for
  the step of the first failing leaf, `:startup` for a failing startup
  check and `:teardown` for a failing teardown check. `sent` is the assigns
  map the adapter received for that leaf when the leaf completed and then failed, its
  events differing from the prediction or a check failing; it is `nil` for
  any other failure. A failing setup has `nil` as its step key.

  Options: `:ignored` lists the assign keys the adapter's target ignores
  (default `[]`), and `:counts` is an `AssignCounts` table that receives the
  assigns the leaves set and the adapter acknowledges (default `nil`: none
  counted). The adapter's acknowledgments are checked, and the two errors
  they can raise leave this function as raises. A failing setup has `nil`
  as its step key, and the context set up is torn down.
  """
  @spec run(Plan.t(), module(), term(), [module()], keyword()) ::
          :ok | {:error, term(), reason(), map() | nil}
  def run(%Plan{} = plan, adapter, config, projections, opts \\ []) do
    case as_run(plan, adapter, config, projections, opts) do
      {:ok, _ran} -> :ok
      {:error, step, reason, sent, _ran} -> {:error, step, reason, sent}
    end
  end

  @typedoc """
  What an execution ran: the plan as run, and one row per compared leaf
  whose simulator listed outcomes, in the order the leaves ran. A row
  names the leaf's command module, the event modules of each listed
  outcome, and the index of the outcome the real events matched, counted
  from 1, or `nil` when they matched none. `skipped` lists the command
  module of each lane leaf skipped, in run order. `orders` is `nil` unless
  lane leaves overlapped and no order explained a leaf: then the number of
  orders tried at that leaf and the order its prediction came from. `leaf`
  is the key of the command that was sent when the execution failed: the
  failing leaf's key (a step without leaves is its own leaf, so the step's
  key), `:startup` or `:teardown` for a failing lifecycle check, and `nil`
  for a passing execution and for a failing setup.
  `cost` gives, per compared lane leaf in run order, the orders tried and
  the orders left standing, and the calls made to the `:predict` function.
  """
  @type ran :: %{
          plan: Plan.t(),
          outcomes: [%{command: module(), listed: [[module()]], index: pos_integer() | nil}],
          skipped: [module()],
          orders: %{count: pos_integer(), order: [term()]} | nil,
          leaf: term(),
          cost: %{
            standing: [non_neg_integer()],
            considered: [pos_integer()],
            simulated: non_neg_integer()
          }
        }

  @doc """
  As `run/5`, but answers what the execution ran with the result:
  `{:ok, ran}` or `{:error, step_key, reason, sent, ran}`. `ran.plan` is
  the plan as run: `plan` itself, or the plan rebuilt from the journal
  after a leaf took another listed outcome, whose journal records that
  outcome.

  A leaf whose simulator listed outcomes (see `PropertyDamage.Next.Plan`)
  and whose real events differ from the outcome it assumed is compared with
  the other listed outcomes, in the listed order. On the first that
  matches, the outcome is recorded in the plan's journal, the plan is
  rebuilt with the `:rebuild` option, a function from a journal to its
  plan, and the execution goes on with the rebuilt plan's next leaf. The
  rebuilt plan must start with the leaves already sent, with the same keys
  and commands, and predict the matched outcome for a prefix leaf; anything
  else raises, as a fault of the engine.

  The `:predict` option is a function of the predicted events before a
  lane leaf in some order, its command and its key, answering what
  `PropertyDamage.Next.Generation.predict_leaf/4` answers. It is called
  only after lane leaves overlapped; without it, an overlap raises.
  """
  @spec as_run(Plan.t(), module(), term(), [module()], keyword()) ::
          {:ok, ran()} | {:error, term(), reason(), map() | nil, ran()}
  def as_run(%Plan{} = plan, adapter, config, projections, opts \\ []) do
    checks = Checks.init(projections)

    result =
      with_context(adapter, config, fn context ->
        lifecycle(plan, adapter, context, checks, opts)
      end)

    case result do
      {:ok, run} -> {:ok, ran(run)}
      {:error, step, reason, sent, run} -> {:error, step, reason, sent, ran(run)}
      {:error, nil, reason} -> {:error, nil, reason, nil, ran(%{plan: plan})}
    end
  end

  defp ran(run) do
    cost = Map.get(run, :cost, %{standing: [], considered: [], simulated: 0})

    %{
      plan: run.plan,
      outcomes: run |> Map.get(:taken, []) |> Enum.reverse(),
      skipped: run |> Map.get(:skipped, []) |> Enum.reverse(),
      orders: Map.get(run, :orders),
      leaf: Map.get(run, :leaf),
      cost: %{
        standing: Enum.reverse(cost.standing),
        considered: Enum.reverse(cost.considered),
        simulated: cost.simulated
      }
    }
  end

  # The execution between the adapter's setup and teardown: the startup
  # checks on the initial states, the leaves, and, only when every leaf
  # passed, the teardown checks on the final states. Both belong to the
  # execution, so a plan rebuilt while it runs does not run them again.
  defp lifecycle(plan, adapter, context, checks, opts) do
    case Checks.phase(checks, :startup) do
      {:ok, checks} ->
        with {:ok, run} <- execute(open(plan, adapter, context, checks, opts)) do
          case Checks.phase(run.checks, :teardown) do
            {:ok, _checks} -> {:ok, run}
            {:error, reason} -> {:error, :teardown, reason, nil, %{run | leaf: :teardown}}
          end
        end

      {:error, reason} ->
        {:error, :startup, reason, nil, %{plan: plan, leaf: :startup}}
    end
  end

  # Calls `fun` with a context the adapter set up, and tears it down after.
  defp with_context(adapter, config, fun) do
    case setup(adapter, config) do
      {:ok, context} ->
        try do
          fun.(context)
        after
          teardown(adapter, context)
        end

      {:error, reason} ->
        {:error, nil, reason}
    end
  end

  # One execution: its own context, checks, nonce, the events its leaves
  # returned, the plan as run with its predictions and the placeholders
  # that accept a real nil, the leaves sent so far (newest first), the
  # outcome rows of the compared leaves (newest first), the function that
  # rebuilds a plan from a journal, and, right after a rebuild, the prefix
  # leaves of the rebuilt plan still to run.
  defp open(plan, adapter, context, checks, opts) do
    %{
      adapter: adapter,
      context: context,
      nonce: nonce(),
      events: %{},
      checks: checks,
      ignored: Keyword.get(opts, :ignored, []),
      counts: Keyword.get(opts, :counts),
      plan: plan,
      predicted: plan.predicted,
      nullable: plan.nullable,
      done: [],
      taken: [],
      rebuild: Keyword.get(opts, :rebuild),
      rebuilt: nil,
      predict: Keyword.get(opts, :predict),
      lanes: nil,
      skipped: [],
      orders: nil,
      leaf: nil,
      cost: %{standing: [], considered: [], simulated: 0}
    }
  end

  defp nonce, do: 8 |> :crypto.strong_rand_bytes() |> :binary.decode_unsigned()

  # --- The adapter's lifecycle

  defp setup(adapter, config) do
    case adapter.setup(config, %Runtime{}) do
      {:ok, context} -> {:ok, context}
      {:error, reason} -> {:error, {:adapter_error, reason}}
      other -> {:error, {:raise, bad_return(adapter, "setup/2", "{:ok, context}", other)}}
    end
  rescue
    exception -> {:error, {:raise, exception}}
  catch
    kind, reason -> {:error, {:raise, caught(kind, reason)}}
  end

  # Teardown is best effort: a teardown that fails is logged and never
  # changes the result of the execution.
  defp teardown(adapter, context) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :teardown, 1),
      do: adapter.teardown(context)

    :ok
  rescue
    exception -> log_teardown(adapter, Exception.message(exception))
  catch
    kind, reason -> log_teardown(adapter, Exception.message(caught(kind, reason)))
  end

  defp log_teardown(adapter, message) do
    Logger.warning("#{inspect(adapter)}.teardown/1 failed: #{message}")
    :ok
  end

  # --- The steps

  # Runs the prefix, then the lanes of the plan as run. Answers
  # `{:ok, run}` or `{:error, step, reason, sent, run}`.
  defp execute(run) do
    {prefix, _lane_one, _lane_two} = split(run.plan.steps)

    with {:ok, run} <- prefix(prefix_leaves(prefix), run) do
      run |> open_lanes() |> interleave()
    end
  end

  defp split(steps) do
    lane = fn n -> Enum.filter(steps, &match?(%Step{key: {^n, _slot}}, &1)) end
    {lane.(0), lane.(1), lane.(2)}
  end

  # The leaves of the prefix steps in run order, each with its step's key.
  defp prefix_leaves(steps),
    do: for(%Step{key: key} = step <- steps, leaf <- Schedule.leaves(step), do: {leaf, key})

  # Prefix leaves run one after another, each driven to completion, and the
  # first that fails stops the execution. After a leaf that took another
  # listed outcome, the leaves still to run are those of the rebuilt plan.
  defp prefix([], run), do: {:ok, run}

  defp prefix([{leaf, step} | rest], run) do
    case drive(start(leaf, step, run), run) do
      {:ok, %{rebuilt: nil} = run} -> prefix(rest, run)
      {:ok, %{rebuilt: left} = run} -> prefix(left, %{run | rebuilt: nil})
      {:error, key, reason} -> {:error, key, reason, nil, %{run | leaf: leaf.key}}
      {:error, _step, _reason, _sent, _run} = failed -> failed
    end
  end

  defp drive({:open, open}, run), do: drive(continue(open, run), run)
  defp drive({:done, open, events}, run), do: complete(open, events, run)
  defp drive({:error, _key, _reason} = failed, _run), do: failed

  # The lanes of the plan as run, after its prefix. `run.lanes` holds, per
  # lane, the leaves not yet started (`pending`), the open leaf or nil
  # (`open`, as `{leaf, open}`) and the leaves started or skipped so far,
  # newest first (`consumed`, as `{key, command}`); a leaf being one of
  # `Schedule.lane_leaves/1`. `tick` counts the points run in the lanes,
  # and `started` and `ended` give each lane leaf the tick of its first and
  # of its last point. `before` holds the prefix's predicted events, `base`
  # the prefix's placeholders that accept nil, and `orders` the orders of
  # the completed lane leaves that still explain their real events (see
  # `judge_lane/3`). `inorder` lists the lane leaves the plan predicts, in
  # the order it predicts them.
  defp open_lanes(run) do
    {prefix, _one, _two} = split(run.plan.steps)
    keys = for {leaf, _step} <- prefix_leaves(prefix), do: leaf.key

    lanes = %{
      consumed: %{1 => [], 2 => []},
      open: %{1 => nil, 2 => nil},
      tick: 0,
      started: %{},
      ended: %{},
      commands: %{},
      before: Enum.flat_map(keys, &Map.fetch!(run.predicted, &1)),
      base: MapSet.filter(run.nullable, &(Skip.lane(&1.step) == 0)),
      orders: [%{seq: [], entries: %{}}],
      overlapped: false
    }

    refresh(%{run | lanes: lanes})
  end

  # The lanes read again from the plan as run, after the lanes opened or a
  # rebuild: the leaves not yet started, the rule's context and the order
  # the plan predicts. The plan must hold the leaves started or skipped so
  # far first in each lane, with the same keys and commands; anything else
  # raises, as a fault of the engine.
  defp refresh(%{plan: plan, lanes: lanes} = run) do
    {_prefix, one, two} = split(plan.steps)
    yields = if plan.journal.lanes, do: plan.journal.lanes.yields, else: 0

    pending =
      Map.new([{1, one}, {2, two}], fn {lane, steps} ->
        consumed = Enum.reverse(lanes.consumed[lane])
        {kept, rest} = steps |> Schedule.lane_leaves() |> Enum.split(length(consumed))

        unless Enum.map(kept, &{&1.leaf.key, &1.leaf.command}) == consumed do
          raise "the plan rebuilt in lane #{lane} does not start with the leaves already " <>
                  "started there"
        end

        {lane, rest}
      end)

    inorder =
      for %{leaf: leaf} <- Schedule.order(one, two, plan.schedule, yields),
          not Skip.skipped?(leaf, &Skip.predicted?(plan.predicted, &1)),
          do: leaf.key

    %{
      run
      | lanes:
          Map.merge(lanes, %{
            pending: pending,
            ctx: Schedule.ctx(plan.schedule, yields),
            inorder: inorder
          })
    }
  end

  # Which lane's next point runs is the rule of `Schedule.runs_first?/3`,
  # the one generation predicts the lane leaves in the order of.
  defp interleave(%{lanes: lanes} = run) do
    case {next_point(lanes, 1), next_point(lanes, 2)} do
      {nil, nil} -> {:ok, run}
      {nil, _point} -> turn(2, run)
      {_point, nil} -> turn(1, run)
      {one, two} -> turn(if(Schedule.runs_first?(one, two, lanes.ctx), do: 1, else: 2), run)
    end
  end

  defp next_point(lanes, lane) do
    case {lanes.open[lane], lanes.pending[lane]} do
      {{leaf, %{point: point}}, _pending} -> {leaf, point}
      {nil, [leaf | _rest]} -> {leaf, 1}
      {nil, []} -> nil
    end
  end

  # Runs a lane's next point: the first point of its next leaf, or the next
  # point of its open leaf. A leaf skipped by `Skip.skipped?/2` takes its
  # turn without a call: it is not sent, compared or folded. A leaf may
  # yield at most `yields` times.
  defp turn(lane, %{lanes: lanes} = run) do
    case lanes.open[lane] do
      {leaf, open} ->
        point(lane, leaf, continue(open, run), run)

      nil ->
        [leaf | rest] = lanes.pending[lane]
        consumed = [{leaf.leaf.key, leaf.leaf.command} | lanes.consumed[lane]]

        run = %{
          run
          | lanes: %{
              lanes
              | pending: Map.put(lanes.pending, lane, rest),
                consumed: Map.put(lanes.consumed, lane, consumed)
            }
        }

        if skip?(leaf.leaf, run) do
          interleave(%{run | skipped: [leaf.leaf.command.__struct__ | run.skipped]})
        else
          run = put_in(run.lanes.started[leaf.leaf.key], lanes.tick)
          run = put_in(run.lanes.commands[leaf.leaf.key], leaf.leaf.command)
          point(lane, leaf, start(leaf.leaf, leaf.step, run), run)
        end
    end
  end

  defp point(lane, leaf, answer, run) do
    tick = run.lanes.tick
    run = put_in(run.lanes.tick, tick + 1)
    yields = run.lanes.ctx.yields

    case answer do
      {:open, %{step: step, point: point}} when point > yields + 1 ->
        {:error, step, {:raise, too_many_yields(run.adapter, yields)}, nil,
         %{run | leaf: leaf.leaf.key}}

      {:open, open} ->
        interleave(put_in(run.lanes.open[lane], {leaf, open}))

      {:done, open, events} ->
        run = put_in(run.lanes.open[lane], nil)
        run = put_in(run.lanes.ended[leaf.leaf.key], tick)

        with {:ok, run} <- complete(open, events, run), do: interleave(run)

      {:error, key, reason} ->
        {:error, key, reason, nil, %{run | leaf: leaf.leaf.key}}
    end
  end

  # Whether a lane leaf is skipped. While the run follows the order the
  # plan predicts, one order standing and it the plan's, a value is held
  # when the plan predicts it created, as generation decided; otherwise,
  # after leaves overlapped, when the real events of its creating leaf hold
  # it.
  defp skip?(leaf, run) do
    held? =
      if planned?(run),
        do: &Skip.predicted?(run.plan.predicted, &1),
        else: &match?({:ok, _value}, minted(&1, run.events))

    Skip.skipped?(leaf, held?)
  end

  defp planned?(%{lanes: %{orders: [order]}} = run), do: aligned?(order, run)
  defp planned?(_run), do: false

  # Whether an order is the start of the order the plan predicts, every
  # leaf in it completed, with the plan's predicted events for each.
  defp aligned?(order, run) do
    order.seq == Enum.take(run.lanes.inorder, length(order.seq)) and
      Enum.all?(order.seq, fn key ->
        entry = Map.fetch!(order.entries, key)
        entry.real? and Map.get(run.predicted, key) == entry.events
      end)
  end

  defp too_many_yields(adapter, yields) do
    %ArgumentError{
      message:
        "#{inspect(adapter)}.execute/3 yielded more than #{yields} times in one step " <>
          "of a lane; raise the :yields option"
    }
  end

  # The first point of a leaf of step `step`, or of a step without leaves:
  # its command and assigns made concrete, the running step built, and
  # `execute/3` called with it running.
  defp start(%{key: key, command: leaf_command, assigns: assigns}, step, run) do
    point(step, fn ->
      command = concrete(leaf_command, key, [:command], run)
      assigns = concrete(assigns, key, [:assigns], run)
      running = running(run, command, assigns)

      open = %{
        key: key,
        step: step,
        planned: leaf_command,
        command: command,
        assigns: assigns,
        running: running,
        point: 1,
        continuation: nil
      }

      answer = Runtime.with_step(running, fn -> call(run, command, assigns) end)
      {open, answer}
    end)
  end

  # A later point: the open leaf's continuation, called with its running
  # step.
  defp continue(%{step: step, running: running, continuation: continuation} = open, run) do
    point(step, fn ->
      answer = Runtime.with_step(running, fn -> answer(run.adapter, continuation.()) end)
      {open, answer}
    end)
  end

  # Runs point `open.point` of a leaf of step `key`. Answers `{:open, open}`
  # for a leaf that yielded, with `point` now the number of the point to
  # come, `{:done, open, events}` for a leaf that completed, or
  # `{:error, key, reason}`.
  defp point(key, fun) do
    case fun.() do
      {open, {:yield, continuation}} ->
        {:open, %{open | continuation: continuation, point: open.point + 1}}

      {open, {:ok, events}} ->
        {:done, open, events}

      {_open, {:error, reason}} ->
        {:error, key, reason}
    end
  rescue
    # Misuse of an acknowledgment is not a failure of the system under test.
    exception in [
      AcknowledgedUnsetAssignError,
      AcknowledgedIgnoredAssignError,
      AcknowledgedWithoutRuntimeError
    ] ->
      reraise exception, __STACKTRACE__

    exception ->
      {:error, key, {:raise, exception}}
  catch
    kind, reason -> {:error, key, {:raise, caught(kind, reason)}}
  end

  # A completed leaf: its events stored for the placeholders that name
  # them, compared with its prediction, then folded and checked with the
  # leaf's command. A failure names the leaf's step and the assigns the
  # adapter received for the leaf, and carries the execution so far.
  defp complete(%{key: key, step: step, command: command, assigns: assigns} = open, events, run) do
    run = %{
      run
      | events: Map.put(run.events, key, events),
        done: [{key, open.planned} | run.done]
    }

    # The comparison sits outside the rescue below: a plan without a
    # prediction for the leaf, or a rebuild that changes what already ran,
    # is a fault of the engine, not of the system.
    judged =
      if Skip.lane(key) == 0,
        do: compare(run, step, key, events),
        else: judge_lane(run, key, events)

    result =
      case judged do
        {:ok, run} -> fold(run, step, command, events)
        {:error, reason, run} -> {:error, step, reason, run}
      end

    case result do
      {:ok, run} -> {:ok, run}
      {:error, step, reason, run} -> {:error, step, reason, assigns, %{run | leaf: key}}
    end
  end

  defp fold(run, step, command, events) do
    case Checks.step(run.checks, command, events) do
      {:ok, checks} -> {:ok, %{run | checks: checks}}
      {:error, reason} -> {:error, step, reason, run}
    end
  rescue
    exception -> {:error, step, {:raise, exception}, run}
  catch
    kind, reason -> {:error, step, {:raise, caught(kind, reason)}, run}
  end

  # --- The comparison

  # The prediction leaf `key` is compared with, and the reason a difference
  # fails it with. Every completed leaf is compared, a lane leaf with the
  # prediction generation made in the order the lane leaves run. A plan
  # holds a prediction for every leaf it sends, so a leaf without one
  # breaks an invariant of the engine: it raises.
  defp compared(run, _step, key) do
    case Map.fetch(run.predicted, key) do
      {:ok, predicted} ->
        {:compare, predicted, &{:events_differ, key, predicted, &1}}

      :error ->
        raise "the plan holds no prediction for leaf #{inspect(key)}, so its events " <>
                "cannot be compared"
    end
  end

  # Answers `{:ok, run}` or `{:error, reason, run}`. A leaf whose simulator
  # listed outcomes and whose real events differ from the assumed one takes
  # the first other listed outcome they match, and fails only when they
  # match none.
  defp compare(run, step, key, real) do
    case compared(run, step, key) do
      {:compare, predicted, reason} ->
        listed = Map.get(run.plan.outcomes, key)

        cond do
          same?(predicted, real, run) ->
            {:ok, taken(run, key, listed, assumed(listed, predicted))}

          listed == nil ->
            {:error, reason.(real), run}

          index = other(listed, key, predicted, real, run) ->
            {:ok, run |> taken(key, listed, index) |> take(key, index)}

          true ->
            {:error, reason.(real), taken(run, key, listed, nil)}
        end
    end
  end

  # The index, from 1, of the outcome a leaf assumed: the listed outcome
  # equal to its prediction.
  defp assumed(nil, _predicted), do: nil
  defp assumed(listed, predicted), do: Enum.find_index(listed, &(&1.events == predicted)) + 1

  # The index of the first other listed outcome the real events match, each
  # compared by the same rule, with its own placeholders that accept nil in
  # place of the assumed outcome's.
  defp other(listed, key, predicted, real, run) do
    others = MapSet.reject(run.nullable, &(&1.step == key))

    listed
    |> Enum.with_index(1)
    |> Enum.find_value(fn {%{events: events, nullable: nullable}, index} ->
      run = %{run | nullable: MapSet.union(others, nullable)}
      if events != predicted and same?(events, real, run), do: index
    end)
  end

  # The row of a compared leaf whose simulator listed outcomes.
  defp taken(run, _key, nil, _index), do: run

  defp taken(run, key, listed, index) do
    {_key, command} = List.keyfind(run.done, key, 0)

    row = %{
      command: command.__struct__,
      listed: Enum.map(listed, fn %{events: events} -> Enum.map(events, &module_of/1) end),
      index: index
    }

    %{run | taken: [row | run.taken]}
  end

  defp module_of(%module{}), do: module
  defp module_of(other), do: other

  # Leaf `key` took listed outcome `index`: the journal records it (no entry
  # for the first), the plan is rebuilt from that journal, and the prefix
  # leaves of the rebuilt plan after the leaves already sent are the ones
  # still to run. The rebuilt plan must hold the leaves already sent, with
  # the same keys and commands, and predict the outcome taken.
  defp take(run, key, index) do
    journal = run.plan.journal

    entries =
      if index == 1,
        do: Map.delete(journal.entries, {key, :outcome}),
        else: Map.put(journal.entries, {key, :outcome}, index)

    rebuilt = rebuild!(run, %{journal | entries: entries})
    sent = Enum.reverse(run.done)

    leaves =
      rebuilt.steps
      |> split()
      |> elem(0)
      |> prefix_leaves()

    {kept, left} = Enum.split(leaves, length(sent))

    taken = rebuilt.outcomes |> Map.get(key, []) |> Enum.at(index - 1)

    unless Enum.map(kept, fn {leaf, _step} -> {leaf.key, leaf.command} end) == sent and
             taken != nil and Map.get(rebuilt.predicted, key) == taken.events do
      raise "the plan rebuilt after leaf #{inspect(key)} took outcome #{index} does not " <>
              "start with the leaves already sent, or does not predict that outcome"
    end

    %{
      run
      | plan: rebuilt,
        predicted: rebuilt.predicted,
        nullable: rebuilt.nullable,
        rebuilt: left
    }
  end

  # --- Orders of the lane leaves

  # A completed lane leaf, judged against every order of the lane leaves
  # it could have taken effect in. An order is a sequence of lane leaves,
  # `%{seq: keys, entries: %{key => entry}}`, each entry holding the
  # outcome taken in that order (`events`, `nullable`, and `taken`, its
  # index with the listing when the simulator listed outcomes) and whether
  # the leaf has completed (`real?`). A leaf still open is in an order only
  # when the order lets it take effect before a completed leaf; its real
  # events are checked when it completes.
  #
  # The completing leaf joins each standing order at every place after the
  # leaves that finished before it started: the last place only, unless it
  # overlapped one of them. The other lane's open leaf, which overlaps it,
  # may also join before it, once per outcome it lists. A leaf an order
  # already holds is checked against the outcome the order took for it.
  # The leaves after a place are predicted again from the state the leaves
  # before them leave. An order stands when every completed leaf in it
  # matches one of its listed outcomes, the assumed one first (see
  # `walk/5`). The orders keep the sequence they were made in: each
  # standing order in turn, its places from the last, those that move the
  # open leaf in after.
  #
  # When no order is left, the leaf fails with the prediction of the first
  # order made at this leaf, which explains every other completed leaf;
  # after an overlap, the failure also names how many orders were tried at
  # this leaf and that order. When some order stands, the first standing
  # order decides the outcome the leaf took: another than the assumed one is
  # recorded in the journal and the plan rebuilt, as for a prefix leaf.
  defp judge_lane(run, key, real) do
    lanes = run.lanes
    other = open_other(lanes, key)

    candidates =
      for order <- lanes.orders,
          candidate <- candidates(order, key, other, lanes),
          do: {order, candidate}

    {results, calls} =
      Enum.flat_map_reduce(candidates, 0, fn {order, candidate}, calls ->
        evaluate(run, order, candidate, key, real, calls)
      end)

    standing = for({:ok, order} <- results, do: order) |> Enum.uniq()
    tried = candidates |> Enum.map(fn {_order, {spec, _from}} -> keys(spec) end) |> Enum.uniq()
    overlapped = lanes.overlapped or length(tried) > 1

    run = %{
      run
      | lanes: %{lanes | overlapped: overlapped},
        cost: %{
          standing: [length(standing) | run.cost.standing],
          considered: [length(tried) | run.cost.considered],
          simulated: run.cost.simulated + calls
        }
    }

    case standing do
      [] ->
        [{:error, predicted, listed} | _] = results
        [{_order, {spec, _from}} | _] = candidates
        orders = if overlapped, do: %{count: length(tried), order: keys(spec)}

        {:error, {:events_differ, key, predicted, real},
         %{taken(run, key, listed, nil) | orders: orders}}

      [first | _] ->
        {index, listed} = Map.fetch!(first.entries, key).taken
        run = run |> taken(key, listed, index) |> put_in([:lanes, :orders], standing)

        if listed != nil and index != assumed_index(run.plan, key, length(listed)),
          do: take_lane(run, key, index),
          else: {:ok, run}
    end
  end

  defp keys(spec), do: Enum.map(spec, &elem(&1, 0))

  # The key of the other lane's open leaf, if any: it started before the
  # completing leaf finished, so the two overlap.
  defp open_other(lanes, key) do
    case lanes.open[3 - Skip.lane(key)] do
      {leaf, _open} -> leaf.leaf.key
      nil -> nil
    end
  end

  # The orders to try for leaf `key` made from `order`, each as the new
  # sequence, every leaf `{key, :real}` or `{key, :pending}`, and the
  # place from which it is predicted again, or `:check` for a leaf the
  # order holds open.
  defp candidates(order, key, other, lanes) do
    kinds = Enum.map(order.seq, &{&1, kind(order, &1)})

    case Enum.find_index(order.seq, &(&1 == key)) do
      nil ->
        places = places(order, key, lanes)
        placed = for at <- places, do: {List.insert_at(kinds, at, {key, :real}), at}

        moved =
          if other != nil and other not in order.seq do
            for at <- places,
                before <- places(order, other, lanes),
                before <= at,
                do: {moved(kinds, {key, at}, {other, before}), before}
          else
            []
          end

        placed ++ moved

      at ->
        [{List.replace_at(kinds, at, {key, :real}), :check}]
    end
  end

  defp moved(kinds, {key, at}, {other, before}),
    do: kinds |> List.insert_at(at, {key, :real}) |> List.insert_at(before, {other, :pending})

  defp kind(order, key), do: if(Map.fetch!(order.entries, key).real?, do: :real, else: :pending)

  # The places, from the last, at which a leaf joins an order: after every
  # leaf of the order that finished before the leaf started.
  defp places(order, key, lanes) do
    started = Map.fetch!(lanes.started, key)

    low =
      order.seq
      |> Enum.with_index(1)
      |> Enum.filter(fn {done, _place} ->
        ended = Map.get(lanes.ended, done)
        ended != nil and ended < started
      end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.max(fn -> 0 end)

    Enum.to_list(length(order.seq)..low//-1)
  end

  # The orders a candidate makes: `{:ok, order}` for each that explains
  # every completed leaf in it, or `{:error, predicted, listed}` for the
  # first leaf that one does not explain, `predicted` its assumed outcome.
  # A candidate that checks an open leaf compares its real events with the
  # outcome the order took for it, and keeps the leaves after it.
  defp evaluate(run, order, {spec, :check}, key, real, calls) do
    entry = Map.fetch!(order.entries, key)
    {_index, shown} = entry.taken

    if same?(entry.events, real, %{run | nullable: nullable(order, run)}) do
      entries = Map.put(order.entries, key, %{entry | real?: true})
      {[{:ok, %{seq: keys(spec), entries: entries}}], calls}
    else
      {[{:error, entry.events, shown}], calls}
    end
  end

  defp evaluate(run, order, {spec, from}, key, _real, calls) do
    {kept, later} = Enum.split(spec, from)
    kept = keys(kept)
    start = %{seq: kept, entries: Map.take(order.entries, kept)}

    planned? =
      later == [{key, :real}] and Enum.at(run.lanes.inorder, from) == key and
        aligned?(order, run)

    walk(later, start, planned?, run, calls)
  end

  # The placeholders that accept a real nil in an order: the prefix's and
  # those of the outcome each leaf of the order took.
  defp nullable(order, run) do
    order.entries
    |> Map.values()
    |> Enum.map(& &1.nullable)
    |> Enum.reduce(run.lanes.base, &MapSet.union/2)
  end

  defp walk([], order, _planned?, _run, calls), do: {[{:ok, order}], calls}

  defp walk([{key, kind} | rest], order, planned?, run, calls) do
    {listed, shown, calls} = listing(run, order, key, planned?, calls)

    case kind do
      :real ->
        assumed = assumed_index(run.plan, key, length(listed))

        case matched(listed, assumed, Map.fetch!(run.events, key), run, nullable(order, run)) do
          nil -> {[{:error, Enum.at(listed, assumed - 1).events, shown}], calls}
          index -> walk(rest, add(order, key, listed, index, shown, true), false, run, calls)
        end

      :pending ->
        listed
        |> Enum.with_index(1)
        |> Enum.flat_map_reduce(calls, fn {_outcome, index}, calls ->
          walk(rest, add(order, key, listed, index, shown, false), false, run, calls)
        end)
    end
  end

  defp add(order, key, listed, index, shown, real?) do
    %{events: events, nullable: nullable} = Enum.at(listed, index - 1)
    entry = %{events: events, nullable: nullable, taken: {index, shown}, real?: real?}
    %{seq: order.seq ++ [key], entries: Map.put(order.entries, key, entry)}
  end

  # The outcomes predicted for leaf `key` after the leaves of `order`, and
  # the same list again when the simulator listed them with `outcomes/1`
  # (nil for a plain list).
  defp listing(run, _order, key, true, calls) do
    case Map.fetch(run.plan.outcomes, key) do
      {:ok, listed} ->
        {listed, listed, calls}

      :error ->
        {:compare, predicted, _reason} = compared(run, nil, key)
        nullable = MapSet.filter(run.nullable, &(&1.step == key))
        {[%{events: predicted, nullable: nullable}], nil, calls}
    end
  end

  defp listing(run, order, key, false, calls) do
    before =
      run.lanes.before ++ Enum.flat_map(order.seq, &Map.fetch!(order.entries, &1).events)

    command = Map.fetch!(run.lanes.commands, key)

    case predict!(run).(before, command, key) do
      {:outcomes, listed} -> {listed, listed, calls + 1}
      {:plain, outcome} -> {[outcome], nil, calls + 1}
    end
  end

  defp predict!(%{predict: predict}) when is_function(predict, 3), do: predict

  defp predict!(_run) do
    raise "leaves of the two lanes overlapped, but the execution was given no :predict " <>
            "function to predict them in another order"
  end

  # The index of the first listed outcome the real events match, the
  # assumed one tried first, then the others in the listed order, each with
  # its own placeholders that accept nil beside `base`.
  defp matched(listed, assumed, real, run, base) do
    [assumed | Enum.to_list(1..length(listed)) -- [assumed]]
    |> Enum.find(fn index ->
      %{events: events, nullable: nullable} = Enum.at(listed, index - 1)
      same?(events, real, %{run | nullable: MapSet.union(base, nullable)})
    end)
  end

  # The outcome a leaf assumes: the index its journal records, the first
  # when it records none or one outside the listing.
  defp assumed_index(plan, key, count) do
    case Map.get(plan.journal.entries, {key, :outcome}) do
      index when is_integer(index) and index >= 1 and index <= count -> index
      _none -> 1
    end
  end

  # Lane leaf `key` took listed outcome `index`: the journal records it, the
  # plan is rebuilt from that journal, and the lanes go on with the rebuilt
  # plan's leaves not yet started and its schedule. The rebuilt plan must
  # keep the prefix and, in each lane, the leaves started or skipped so far,
  # with the same keys and commands (`refresh/1`).
  defp take_lane(run, key, index) do
    journal = run.plan.journal

    entries =
      if index == 1,
        do: Map.delete(journal.entries, {key, :outcome}),
        else: Map.put(journal.entries, {key, :outcome}, index)

    rebuilt = rebuild!(run, %{journal | entries: entries})

    unless prefix_sent(rebuilt) == prefix_sent(run.plan) do
      raise "the plan rebuilt after lane leaf #{inspect(key)} took outcome #{index} does " <>
              "not keep the prefix"
    end

    {:ok,
     refresh(%{run | plan: rebuilt, predicted: rebuilt.predicted, nullable: rebuilt.nullable})}
  end

  defp prefix_sent(plan) do
    for {leaf, _step} <- plan.steps |> split() |> elem(0) |> prefix_leaves(),
        do: {leaf.key, leaf.command}
  end

  defp rebuild!(%{rebuild: rebuild}, journal) when is_function(rebuild, 1), do: rebuild.(journal)

  defp rebuild!(_run, _journal) do
    raise "a leaf took another listed outcome, but the execution was given no :rebuild function"
  end

  # Whether a predicted term equals a real one: a struct only a struct of
  # its module, field by field; a map by its keys and values; a list by its
  # length and elements; a tuple element by element; anything else by `==`.
  # A placeholder equals only the value it resolves to from the real events
  # stored so far, and a stamped mint marker only the value sent for it. A
  # placeholder that resolves to nil differs unless it accepts a real nil.
  defp same?(%Placeholder{} = placeholder, real, run) do
    case minted(placeholder, run.events) do
      {:ok, nil} -> accepts_nil?(placeholder, run) and real == nil
      {:ok, value} -> value == real
      :error -> false
    end
  end

  defp same?(%Mint{position: nil}, _real, _run), do: false
  defp same?(%Mint{} = marker, real, run), do: Mint.resolve(marker, run.nonce, 0) == real

  defp same?(%module{} = predicted, %module{} = real, run),
    do: same?(Map.from_struct(predicted), Map.from_struct(real), run)

  defp same?(%_{}, _real, _run), do: false
  defp same?(_predicted, %_{}, _run), do: false

  defp same?(%{} = predicted, %{} = real, run) do
    map_size(predicted) == map_size(real) and
      Enum.all?(predicted, fn {field, value} ->
        case Map.fetch(real, field) do
          {:ok, other} -> same?(value, other, run)
          :error -> false
        end
      end)
  end

  defp same?([predicted | more], [real | rest], run),
    do: same?(predicted, real, run) and same?(more, rest, run)

  defp same?(predicted, real, run)
       when is_tuple(predicted) and is_tuple(real) and tuple_size(predicted) == tuple_size(real),
       do: same?(Tuple.to_list(predicted), Tuple.to_list(real), run)

  defp same?(predicted, real, _run), do: predicted == real

  # The nil rule, in one place: whether the system may answer `nil` for the
  # value a placeholder stands for. A field marked `maybe_external()` may be
  # left nil; one marked `external()` must be created, so a real nil differs
  # from its prediction.
  defp accepts_nil?(%Placeholder{} = placeholder, run),
    do: MapSet.member?(run.nullable, placeholder)

  # The running step as `Runtime.ack/2` sees it, with the step's set
  # assigns counted: an assign is set when its drawn value is truthy.
  defp running(run, command, assigns) do
    module = command.__struct__
    set = for {key, value} <- assigns, value, do: key

    if run.counts,
      do: Enum.each(set, &AssignCounts.record_set(run.counts, run.adapter, module, &1))

    %{
      target: run.adapter,
      command: module,
      set: set,
      ignored: run.ignored,
      counts: run.counts
    }
  end

  defp call(%{adapter: adapter, context: context}, command, assigns) do
    case adapter.execute(command, assigns, context) do
      {:ok, events} when is_list(events) -> {:ok, events}
      {:yield, continuation} when is_function(continuation, 0) -> {:yield, continuation}
      {:error, reason} -> {:error, {:adapter_error, reason}}
      other -> raise bad_answer("#{inspect(adapter)}.execute/3", other)
    end
  end

  # What a continuation answered, read as an answer of `execute/3`.
  defp answer(adapter, answer) do
    case answer do
      {:ok, events} when is_list(events) -> {:ok, events}
      {:yield, continuation} when is_function(continuation, 0) -> {:yield, continuation}
      {:error, reason} -> {:error, {:adapter_error, reason}}
      other -> raise bad_answer("a continuation of #{inspect(adapter)}.execute/3", other)
    end
  end

  defp bad_answer(function, got) do
    %ArgumentError{
      message:
        "#{function} must return {:ok, events}, {:yield, continuation} or {:error, reason}, " <>
          "got: #{inspect(got)}"
    }
  end

  defp bad_return(adapter, function, expected, got) do
    %ArgumentError{
      message:
        "#{inspect(adapter)}.#{function} must return #{expected} or {:error, reason}, " <>
          "got: #{inspect(got)}"
    }
  end

  # An exit or a throw out of user code, as an exception.
  defp caught(kind, reason), do: %ErlangError{original: {kind, reason}}

  # --- Concrete values

  # `path` is where the term sits in the step, innermost first.
  defp concrete(%Placeholder{} = placeholder, _key, _path, run),
    do: resolve(placeholder, run.events)

  defp concrete(%Mint{position: nil} = marker, key, path, run),
    do: marker |> Mint.reify(key, Enum.reverse(path)) |> Mint.resolve(run.nonce, 0)

  defp concrete(%Mint{} = marker, _key, _path, run), do: Mint.resolve(marker, run.nonce, 0)

  defp concrete(%_{} = struct, key, path, run) do
    struct
    |> Map.from_struct()
    |> Enum.reduce(struct, fn {field, value}, acc ->
      Map.put(acc, field, concrete(value, key, [field | path], run))
    end)
  end

  defp concrete(%{} = map, key, path, run) do
    Map.new(map, fn {k, v} ->
      {concrete(k, key, [{:key, k} | path], run), concrete(v, key, [k | path], run)}
    end)
  end

  defp concrete(list, key, path, run) when is_list(list),
    do: concrete_list(list, 0, key, path, run)

  defp concrete(tuple, key, path, run) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> concrete_list(0, key, path, run)
    |> List.to_tuple()
  end

  defp concrete(other, _key, _path, _run), do: other

  defp concrete_list([head | tail], position, key, path, run) do
    [
      concrete(head, key, [position | path], run)
      | concrete_list(tail, position + 1, key, path, run)
    ]
  end

  defp concrete_list(tail, _position, _key, _path, _run), do: tail

  # A compared leaf whose events lack a placeholder's value that its own
  # prediction holds fails with a difference before a later leaf needs the
  # value, and a lane leaf that names a value its lane did not create is
  # skipped before it is sent. So a plan generation built never reaches the
  # raise below: it guards the engine, as the missing prediction does, for
  # a plan whose leaves name a value no earlier leaf is predicted to create.
  defp resolve(%Placeholder{step: step, event_index: index, path: path} = placeholder, events) do
    case minted(placeholder, events) do
      {:ok, value} ->
        value

      :error ->
        raise ArgumentError,
              "a value the system under test was predicted to mint is missing from its " <>
                "answer: step #{inspect(step)}, event #{index}, field path #{inspect(path)}"
    end
  end

  # The value a placeholder stands for in the real events stored so far, or
  # `:error` when they hold none at its place.
  defp minted(%Placeholder{step: step, event_index: index, path: path}, events) do
    with {:ok, step_events} <- Map.fetch(events, step),
         {:ok, event} <- at(step_events, index),
         do: dig(event, path)
  end

  defp dig(value, []), do: {:ok, value}

  defp dig(%{} = map, [field | rest]) do
    with {:ok, inner} <- Map.fetch(map, field), do: dig(inner, rest)
  end

  defp dig(list, [position | rest]) when is_list(list) and is_integer(position) do
    with {:ok, inner} <- at(list, position), do: dig(inner, rest)
  end

  defp dig(_value, _path), do: :error

  defp at(list, index) when is_list(list) and index >= 0 and index < length(list),
    do: {:ok, Enum.at(list, index)}

  defp at(_list, _index), do: :error
end
