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
  # A leaf is a command PD sends (see `PropertyDamage.Next.Step`). A step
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
  # counts flat, so both kinds run here. A leaf's events fold, and the
  # checks run with the leaf's command, when it completes, so leaves of two
  # lanes fold in the order they complete.
  #
  # A completed leaf's real events are first compared with the events the
  # simulator predicted for it: the count, then the module at each
  # position, then every field. A field whose prediction holds a
  # placeholder equals only the value the placeholder resolves to from the
  # real events stored so far, this leaf's included; one that does not
  # resolve differs, and so does one that resolves to `nil` unless the
  # placeholder accepts a real `nil` (see `accepts_nil?/2`). A stamped mint
  # marker equals only the value sent for it; one without a stamp differs.
  # A difference fails the leaf before its checks run. `compared/3` decides
  # which leaves are compared: no leaf of a lane step is yet, since each
  # lane was predicted as if the other did not run, so nothing inside the
  # lanes is compared. A leaf whose call fails is not compared.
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
  # leaves already sent, with the same keys and commands, and predict the
  # taken outcome for the leaf; anything else raises. The real events
  # already stored stay, so a placeholder of a leaf already run resolves as
  # before. Only a plan with one lane can hold listed outcomes, since
  # generation refuses them in a plan with two. When the real events match
  # no listed outcome, the leaf fails with the assumed outcome as its
  # prediction. `as_run/5` answers the plan as run, and one row per
  # compared leaf with listed outcomes naming the outcome it matched.
  #
  # Before a leaf reaches the adapter, its command and assigns are made
  # concrete. A placeholder becomes the value the system minted: the field at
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
  # failure names the leaf's step. A step the other lane left open is
  # dropped then, and its continuation is never called.

  require Logger

  alias PropertyDamage.Mint

  alias PropertyDamage.Next.{
    AcknowledgedIgnoredAssignError,
    AcknowledgedUnsetAssignError,
    AssignCounts,
    Checks,
    Placeholder,
    Plan,
    Runtime,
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
  from 1, or `nil` when they matched none.
  """
  @type ran :: %{
          plan: Plan.t(),
          outcomes: [%{command: module(), listed: [[module()]], index: pos_integer() | nil}]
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
  and commands, and predict the matched outcome for the leaf; anything
  else raises, as a fault of the engine.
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
      {:error, nil, reason} -> {:error, nil, reason, nil, %{plan: plan, outcomes: []}}
    end
  end

  defp ran(run), do: %{plan: run.plan, outcomes: Enum.reverse(run.taken)}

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
            {:error, reason} -> {:error, :teardown, reason, nil, run}
          end
        end

      {:error, reason} ->
        {:error, :startup, reason, nil, %{plan: plan, taken: []}}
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
      rebuilt: nil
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
      %Plan{steps: steps, schedule: schedule, journal: journal} = run.plan
      {_prefix, lane_one, lane_two} = split(steps)
      yields = if journal.lanes, do: journal.lanes.yields, else: 0
      ctx = %{positions: positions(schedule, yields), yields: yields}
      lanes = %{1 => {lane_leaves(lane_one), nil}, 2 => {lane_leaves(lane_two), nil}}
      interleave(lanes, run, ctx)
    end
  end

  defp split(steps) do
    lane = fn n -> Enum.filter(steps, &match?(%Step{key: {^n, _slot}}, &1)) end
    {lane.(0), lane.(1), lane.(2)}
  end

  # The leaves of the prefix steps in run order, each with its step's key.
  defp prefix_leaves(steps),
    do: for(%Step{key: key} = step <- steps, leaf <- leaves(step), do: {leaf, key})

  # Prefix leaves run one after another, each driven to completion, and the
  # first that fails stops the execution. After a leaf that took another
  # listed outcome, the leaves still to run are those of the rebuilt plan.
  defp prefix([], run), do: {:ok, run}

  defp prefix([{leaf, step} | rest], run) do
    case drive(start(leaf, step, run), run) do
      {:ok, %{rebuilt: nil} = run} -> prefix(rest, run)
      {:ok, %{rebuilt: left} = run} -> prefix(left, %{run | rebuilt: nil})
      {:error, key, reason} -> {:error, key, reason, nil, run}
      {:error, _step, _reason, _sent, _run} = failed -> failed
    end
  end

  # The commands a step sends: its leaves, or for a step without leaves
  # its own command and assigns under its key.
  defp leaves(%Step{leaves: nil, key: key, command: command, assigns: assigns}),
    do: [%{key: key, command: command, assigns: assigns}]

  defp leaves(%Step{leaves: leaves}), do: leaves

  defp drive({:open, open}, run), do: drive(continue(open, run), run)
  defp drive({:done, open, events}, run), do: complete(open, events, run)
  defp drive({:error, _key, _reason} = failed, _run), do: failed

  # The leaves of a lane's steps in run order, each with its step's key and
  # its index `k` among that step's leaves, from 0.
  defp lane_leaves(steps) do
    for %Step{key: key} = step <- steps,
        {leaf, k} <- Enum.with_index(leaves(step)),
        do: %{leaf: leaf, step: key, k: k}
  end

  # The schedule as positions `{i, o}`, one per point of each lane-1 step's
  # leaves. A schedule of whole steps holds one integer per point instead,
  # which names the same position counted flat: `v` is
  # `{div(v, yields + 1), rem(v, yields + 1)}`, since such a step is one
  # leaf of `yields + 1` points.
  defp positions(schedule, yields) do
    Map.new(schedule, fn {key, values} ->
      {key, Enum.map(values, &position(&1, yields))}
    end)
  end

  defp position({_i, _o} = position, _yields), do: position
  defp position(value, yields), do: {div(value, yields + 1), rem(value, yields + 1)}

  # Each lane is `{leaves not yet started, open leaf or nil}`, an open leaf
  # being `{leaf, open}`. Lane 1's next point runs once lane 2's next point
  # sits at or after the position the schedule gives that lane-1 point.
  defp interleave(lanes, run, ctx) do
    case {next_point(lanes[1]), next_point(lanes[2])} do
      {nil, nil} -> {:ok, run}
      {nil, _point} -> turn(2, lanes, run, ctx)
      {_point, nil} -> turn(1, lanes, run, ctx)
      {one, two} -> turn(if(runs_first?(one, two, ctx), do: 1, else: 2), lanes, run, ctx)
    end
  end

  defp next_point({_leaves, {leaf, %{point: point}}}), do: {leaf, point}
  defp next_point({[leaf | _rest], nil}), do: {leaf, 1}
  defp next_point({[], nil}), do: nil

  # A lane-2 point's position is its step's slot, less one, and its offset
  # among the points of that step's leaves.
  defp runs_first?({leaf, point}, {%{step: {2, slot}} = other, other_point}, ctx) do
    position = {slot - 1, offset(other, other_point, ctx)}
    position >= ctx.positions |> Map.fetch!(leaf.step) |> Enum.at(offset(leaf, point, ctx))
  end

  # Where point `point` of a leaf sits among the points of its step's
  # leaves, from 0: each leaf has `yields + 1` points.
  defp offset(%{k: k}, point, ctx), do: k * (ctx.yields + 1) + point - 1

  # Runs a lane's next point: the first point of its next leaf, or the next
  # point of its open leaf. A leaf may yield at most `yields` times.
  defp turn(lane, lanes, run, ctx) do
    {leaf, rest, answer} =
      case lanes[lane] do
        {[leaf | rest], nil} -> {leaf, rest, start(leaf.leaf, leaf.step, run)}
        {rest, {leaf, open}} -> {leaf, rest, continue(open, run)}
      end

    case answer do
      {:open, %{step: step, point: point}} when point > ctx.yields + 1 ->
        {:error, step, {:raise, too_many_yields(run.adapter, ctx.yields)}, nil, run}

      {:open, open} ->
        interleave(Map.put(lanes, lane, {rest, {leaf, open}}), run, ctx)

      {:done, open, events} ->
        with {:ok, run} <- complete(open, events, run) do
          interleave(Map.put(lanes, lane, {rest, nil}), run, ctx)
        end

      {:error, key, reason} ->
        {:error, key, reason, nil, run}
    end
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
    exception in [AcknowledgedUnsetAssignError, AcknowledgedIgnoredAssignError] ->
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
    result =
      case compare(run, step, key, events) do
        {:ok, run} -> fold(run, step, command, events)
        {:error, reason, run} -> {:error, step, reason, run}
      end

    case result do
      {:ok, run} -> {:ok, run}
      {:error, step, reason, run} -> {:error, step, reason, assigns, run}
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

  # Whether leaf `key` of step `step` is compared with its prediction, and
  # the reason a difference fails it with. Every leaf is compared except a
  # leaf of a lane step, which is not compared yet, since each lane was
  # predicted as if the other did not run. A plan holds a prediction for
  # every leaf it sends, so a leaf without one breaks an invariant of the
  # engine: it raises.
  defp compared(_run, {lane, _slot}, _key) when lane in [1, 2], do: :skip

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
      :skip ->
        {:ok, run}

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
  # left nil; one marked `external()` must be minted, so a real nil differs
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

  # The raise below is reached only from a leaf that is not compared: a
  # compared leaf whose events lack a placeholder's value already failed
  # with a difference at the leaf that should have minted it. A lane leaf
  # is not compared, so a later leaf of the lanes that names a value it
  # did not return reaches this raise.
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
