defmodule PropertyDamage.Next.Failure do
  @moduledoc """
  A failed run: which plan failed, at which step and command, and why.
  `PropertyDamage.Next.run/1` and `PropertyDamage.Next.replay/2` return it
  as `{:error, failure}`, so that a test can print it, keep its journal
  and replay the failing plan.

      case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1) do
        {:ok, _report} -> :ok
        {:error, failure} -> IO.puts(PropertyDamage.Next.Failure.format(failure))
      end

  [Failures and replay](next_failures_and_replay.md) reads a printed
  failure line by line and lists every field.

  `plan_number` counts the run's plans from 1 and `seed` is the seed of
  the plan that failed first. `plan` and `journal` are the final plan as
  run and its journal: when a leaf took an outcome its simulator listed
  with `PropertyDamage.Next.outcomes/1` other than the one assumed, the
  plan rebuilt from the journal that records it (see
  `PropertyDamage.Next.run/1`), so the journal replays to the same plan;
  `withdrawn` lists the slots withdrawn while building it, `step` is the
  key of its failing step, and `reason` is
  `{:check, name, message}`, `{:adapter_error, term}`, `{:raise, exception}`
  or `{:events_differ, leaf_key, predicted, real}`. A step fails at its
  first failing leaf (see `PropertyDamage.Next.Step`), and `step` names the
  step either way.

  `leaf` is the key of the command that was sent when the run failed, so a
  step with several commands says which one. For a step with leaves it is
  the failing leaf's key, `{{0, 5}, 1}` for the second command of step
  `{0, 5}`. For a step without leaves, and for a step whose one leaf is its
  own command (a node that picked `parent()`), it is the step's key. For a
  failure at `:startup` or `:teardown` it is that atom, like `step`. It is
  `nil` for a failing setup and for a failure with no plan. A leaf inside a
  lane has the key of the lane leaf. `original` keeps its shape and holds no
  leaf. After a shrink, `leaf` is the failing command of the shrunk plan.

  `step` is `:startup` when a `@check at: :startup` check failed, after the
  adapter's setup and before the first step ran, and `:teardown` when a
  `@check at: :teardown` check failed, after every step passed. Their
  reason is `{:check, name, message}`, and `sent_assigns` is `nil`. A failing
  setup has no step: `step` is `nil`.

  `{:events_differ, leaf_key, predicted, real}` comes from the comparison
  every run makes (see `PropertyDamage.Next.run/1`): the leaf under
  `leaf_key` answered events that differ from the ones the simulator
  predicted for it, a real `nil` for a field marked
  `PropertyDamage.external()` included. `predicted` holds the events as
  `PropertyDamage.Next.Plan` records them, placeholders and mint markers
  included, and `real` the events the adapter answered. For a step without
  leaves, `leaf_key` is the step's key. A leaf inside a lane is compared
  with the events predicted in the order the lane leaves run.

  `orders` is `nil` unless leaves of the two lanes overlapped and no order
  in which they could have taken effect explains the failing leaf (see
  `PropertyDamage.Next.run/1`). Then it is `%{count: n, order: keys}`: `n`
  is the number of orders PropertyDamage tried at the failing leaf, and `keys` the
  lane leaves, in order, of the order whose prediction `reason` holds: the
  first order PropertyDamage tried there, which explains every other lane leaf that
  had completed. It may hold the other lane's leaf still open, where that
  leaf took effect in the order.

  `sent_assigns` is the assigns map the adapter received for the failing
  leaf, placeholders and mint markers made concrete, when that leaf
  completed and then failed: its events differed from the prediction or a
  check failed. It is `nil` for any other failure.

  After a shrink the final plan is the shrunk one: its journal holds
  exactly its plan's draws and replays to it. `shrink_runs` counts the
  executions after the plan that failed first, 0 when nothing was shrunk.
  `shrink_dropped` counts the shrink candidates dropped without a run
  because the model raised while rebuilding their plan; they are not in
  `shrink_runs`.
  `shrink_ended` is `:cap` when the shrink stopped because it reached
  `max_shrink_runs`, `:time` when it stopped because it reached
  `max_shrink_time`, so in both cases the plan may shrink further, `:done`
  when the shrink found no smaller plan to try, and `nil` when nothing was
  shrunk. When both limits are spent at one check, it is `:cap`.
  `shrink_time` is the milliseconds the shrink took by its clock, from its
  start to its end, a non-negative integer; it is 0 when nothing was
  shrunk, when no plan failed and for a failure from `replay/2`.
  `original` holds the `plan`, `journal`, `step`, `reason` and `withdrawn`
  of the plan that failed first, its plan and journal as run; without a
  shrink they equal the final ones.

  A run can also fail with no plan failing. After the search,
  `reason` is `{:unacknowledged_assigns, rows}` when an assign some step set
  was acknowledged by no port, or `{:never_drawn, rows}` when the run asked
  for `never_drawn: :fail` and a spec was never drawn (the rows are those of
  `PropertyDamage.Next.Report`). Then `plan`, `journal`, `step`, `seed`,
  `plan_number` and `original` are `nil`, because no plan is to blame.

  `report` is the `PropertyDamage.Next.Report` of the run, with the counts
  of its search plans; it is `nil` for a failure `replay/2` returns.

  `kept` lists every site where PropertyDamage's engine drew a dependent StreamData
  generator it cannot fit, across every plan the call built, shrink
  candidates included (see `PropertyDamage.Next.Plan`).

  `format/1` renders a failure as text.
  """

  alias PropertyDamage.Next.{Schedule, Skip, Step}

  defstruct [
    :plan_number,
    :seed,
    :plan,
    :journal,
    :step,
    :leaf,
    :reason,
    :original,
    :report,
    :shrink_ended,
    :sent_assigns,
    :orders,
    withdrawn: [],
    shrink_runs: 0,
    shrink_dropped: 0,
    shrink_time: 0,
    kept: []
  ]

  @type reason ::
          {:check, atom(), String.t()}
          | {:adapter_error, term()}
          | {:raise, Exception.t()}
          | {:events_differ, term(), [struct()], [struct()]}
          | {:unacknowledged_assigns, [PropertyDamage.Next.Report.assign_row()]}
          | {:never_drawn, [PropertyDamage.Next.Report.never_drawn()]}

  @type t :: %__MODULE__{
          plan_number: pos_integer() | nil,
          seed: integer() | nil,
          plan: PropertyDamage.Next.Plan.t() | nil,
          journal: PropertyDamage.Next.Journal.t() | nil,
          report: PropertyDamage.Next.Report.t() | nil,
          withdrawn: [map()],
          step: term(),
          leaf: term(),
          reason: reason(),
          shrink_runs: non_neg_integer(),
          shrink_dropped: non_neg_integer(),
          shrink_ended: :cap | :time | :done | nil,
          shrink_time: non_neg_integer(),
          sent_assigns: map() | nil,
          orders: %{count: pos_integer(), order: [term()]} | nil,
          kept: [PropertyDamage.Next.Engine.Dependent.site()],
          original: %{
            plan: PropertyDamage.Next.Plan.t(),
            journal: PropertyDamage.Next.Journal.t(),
            step: term(),
            reason: reason(),
            withdrawn: [map()]
          }
        }

  @doc """
  Renders `failure` as text, the same lines for the same failure, so that
  a reader sees the failing command, the reason and the shrunk plan.

      IO.puts(PropertyDamage.Next.Failure.format(failure))

  A difference of events on a plan without alternatives prints:

      Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
      Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
      Steps
        {0, 9} %Wallet.TopUp{amount: 10}
        {0, 10} %Wallet.Withdraw{amount: 10}
      Shrink runs: 29

  The first line names the failing command and the reason. For a failure
  at startup it is `Failed at startup, before the first step: ` and the
  reason, and for a failure at teardown
  `Failed at teardown, after the last step: ` and the reason. For a
  failing command of a plan step it names the command by the last
  segment of its module name: `Failed at step <step> (<Command>): ` and
  the reason when the command is the step's own, and
  `Failed at leaf <leaf> of step <step> (<Command>): ` and the reason when
  the step has several commands and another one failed. A failing setup,
  which has no step, keeps `Failed at step nil: ` and the reason. The
  reason is the inspected term, except that a raise prints by its message
  on one line (each line of the message trimmed, empty lines dropped, the
  rest joined by a space): `raised KeyError: key :id not found in: %{}`.
  `reason` keeps the exception.

  For a difference of events, the next line says: "Either the system
  under test or the simulator is wrong; PropertyDamage cannot tell
  which." When PropertyDamage sent the failing leaf assigns, that line is
  followed by "PropertyDamage sent the leaf these assigns:", one indented
  line per assign with its key and the value the adapter received, and
  then "If a correct system hides this data, the system is wrong; if not,
  the data belongs in the command." No other reason prints these lines.
  For a leaf whose simulator listed more than one outcome with
  `PropertyDamage.Next.outcomes/1`, the next line says: "The simulator
  listed N outcomes for this leaf and the real events match none of them;
  the predicted events above are the outcome PropertyDamage assumed."
  When `orders` is set, two lines follow: one saying that commands of the
  two parallel lanes ran at the same time, that PropertyDamage tried each
  of the `n` orders in which they could have taken effect and that none
  explains the real events, and naming the order the predicted events
  come from; then that order's leaf keys.

  Then comes the block of lane commands described below, for a plan with
  two lanes. Then comes a line `Steps`, and one line per step of the
  final plan, its key and its drawn command. Below a step with leaves,
  one line per leaf in the order they run, indented further, gives the
  leaf's key and its command as generation drew it, placeholders
  included. Then comes the line `Shrink runs: <n>`.
  When the run budget ended the shrink, a last line says so and names the
  option that sets the budget, `max_shrink_runs`. When the time limit ended
  it, the last line is `Shrinking stopped after <shrink_time> ms
  (max_shrink_time). The plan may shrink further; raise max_shrink_time or
  remove it.` A failure with no plan
  to blame renders its reason alone.

  A plan whose two lanes both hold a step gets a block that lists the lane
  commands in the order PropertyDamage sent them, since the step list hides
  how the lanes interleaved: `Commands of the two lanes (the two sequences
  of commands PropertyDamage runs in parallel), in the order PropertyDamage
  sent them:`, then one line per command, `  lane <n> <key> <Command>`.
  The block comes from the plan's schedule alone, in the order the schedule
  gives, and stops at the failing command, whose line ends with `  <- failed
  here`. A command skipped because it uses a value an earlier command of its
  lane did not create keeps its place and ends with `  (not sent: it uses a
  value that an earlier command of its lane did not create)`. A failure at
  teardown lists every lane command and marks none. A failure at startup, at
  setup or at a command of the prefix prints no block. When more than 50
  lines would print, the block prints `  ... <n> earlier commands left
  out`, then the 20 lines before the failing command and its own line. When
  `orders` is set, a line after the header says the commands overlapped,
  how many orders could have explained the real events, and that the list
  shows the order PropertyDamage sent them in.

  The block has two weak spots, and the failure holds nothing more to
  repair them. With yields, a command of the other lane whose call began
  while the failing command was open is not listed, because the list stops
  at the failing command and the failure does not record which later
  commands had already begun. A command skipped from the real
  events after an overlap, not from the prediction, is not marked.
  """
  @spec format(t()) :: String.t()
  def format(%__MODULE__{plan: nil} = failure), do: "Failed: #{reason_text(failure.reason)}\n"

  def format(%__MODULE__{} = failure) do
    steps =
      Enum.flat_map(failure.plan.steps, fn step ->
        leaves = Enum.map(step.leaves || [], &"    #{inspect(&1.key)} #{inspect(&1.command)}")
        ["  #{inspect(step.key)} #{inspect(step.command)}" | leaves]
      end)

    ([first_line(failure)] ++
       difference(failure) ++
       orders(failure.orders) ++
       run_order(failure) ++
       ["Steps"] ++ steps ++ ["Shrink runs: #{failure.shrink_runs}"] ++ notice(failure))
    |> Enum.map_join(&(&1 <> "\n"))
  end

  defp first_line(%__MODULE__{step: :startup, reason: reason}),
    do: "Failed at startup, before the first step: #{reason_text(reason)}"

  defp first_line(%__MODULE__{step: :teardown, reason: reason}),
    do: "Failed at teardown, after the last step: #{reason_text(reason)}"

  defp first_line(%__MODULE__{step: step, leaf: leaf, reason: reason} = failure) do
    case short(failure.plan, leaf) do
      nil ->
        "Failed at step #{inspect(step)}: #{reason_text(reason)}"

      short when leaf == step ->
        "Failed at step #{inspect(step)} (#{short}): #{reason_text(reason)}"

      short ->
        "Failed at leaf #{inspect(leaf)} of step #{inspect(step)} (#{short}): " <>
          reason_text(reason)
    end
  end

  # A raise prints by its message, since the exception struct is unreadable
  # in a line; every other reason prints as the term.
  defp reason_text({:raise, exception}) when is_exception(exception),
    do: "raised #{inspect(exception.__struct__)}: #{one_line(Exception.message(exception))}"

  defp reason_text(reason), do: inspect(reason)

  # A message that spans lines (a `KeyError` on Elixir 1.20 does) prints on
  # one line: each line trimmed, empty lines dropped, the rest joined by a
  # space.
  defp one_line(message) do
    message
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  # The last segment of the module of the command sent under `key`: a leaf
  # of a step, or a step without leaves as its own leaf. `nil` when the plan
  # sent none under that key.
  defp short(_plan, nil), do: nil

  defp short(plan, key) do
    Enum.find_value(plan.steps, fn step ->
      Enum.find_value(Schedule.leaves(step), &(&1.key == key and short_name(&1.command)))
    end)
  end

  defp short_name(command),
    do: command.__struct__ |> Module.split() |> List.last()

  # A difference of events says that PropertyDamage cannot tell which side is wrong,
  # and lists the assigns the leaf was sent, since data that reaches the
  # system only as an assign may explain the real events.
  defp difference(%__MODULE__{reason: {:events_differ, key, _predicted, _real}} = failure) do
    [
      "Either the system under test or the simulator is wrong; PropertyDamage cannot tell which."
    ] ++
      sent(failure.sent_assigns) ++ listed(failure.plan, key)
  end

  defp difference(_failure), do: []

  defp sent(assigns) when is_map(assigns) and map_size(assigns) > 0 do
    lines =
      assigns
      |> Enum.sort()
      |> Enum.map(fn {key, value} -> "  #{key}: #{inspect(value)}" end)

    ["PropertyDamage sent the leaf these assigns:"] ++
      lines ++
      [
        "If a correct system hides this data, the system is wrong; if not, the data belongs in the command."
      ]
  end

  defp sent(_assigns), do: []

  # A leaf whose simulator listed more than one outcome failed because its
  # real events match none of them.
  defp listed(plan, key) do
    case Map.get(plan.outcomes, key, []) do
      [_, _ | _] = listed ->
        [
          "The simulator listed #{length(listed)} outcomes for this leaf and the real events " <>
            "match none of them; the predicted events above are the outcome " <>
            "PropertyDamage assumed."
        ]

      _one_or_none ->
        []
    end
  end

  # Leaves of the two lanes overlapped, and no order in which they could
  # have taken effect explains the real events.
  defp orders(%{count: count, order: order}) do
    [
      "Commands of the two lanes, the two sequences of commands PropertyDamage runs in " <>
        "parallel, ran at the same time: one started before another finished. So " <>
        "PropertyDamage tried each order in which they could have taken effect, " <>
        "#{count_text(count)} at this command, and none of them explains the real events " <>
        "the system returned. The predicted events above come from the first of those " <>
        "orders, which explains every other command that had answered:",
      "  " <> Enum.map_join(order, ", ", &inspect/1)
    ]
  end

  defp orders(nil), do: []

  defp count_text(1), do: "1 order"
  defp count_text(count), do: "#{count} orders"

  @block_header "Commands of the two lanes (the two sequences of commands PropertyDamage " <>
                  "runs in parallel), in the order PropertyDamage sent them:"

  @not_sent "  (not sent: it uses a value that an earlier command of its lane did not create)"

  # The lane commands in the order the plan's schedule gives, up to the
  # failing one. The step list shows the lanes one after the other, so this
  # block is where a reader sees how they interleaved.
  defp run_order(%__MODULE__{plan: %{schedule: schedule}} = failure) when schedule != %{} do
    plan = failure.plan
    yields = if plan.journal.lanes, do: plan.journal.lanes.yields, else: 0
    lane = fn n -> Enum.filter(plan.steps, &match?(%Step{key: {^n, _slot}}, &1)) end
    order = Schedule.order(lane.(1), lane.(2), schedule, yields)

    lines =
      Enum.map(order, fn %{leaf: leaf} ->
        text = "  lane #{Skip.lane(leaf.key)} #{inspect(leaf.key)} #{short_name(leaf.command)}"
        {leaf.key, if(Map.has_key?(plan.predicted, leaf.key), do: text, else: text <> @not_sent)}
      end)

    case listed(lines, failure.leaf, failure.step) do
      nil -> []
      shown -> [@block_header] ++ overlap(failure.orders) ++ bounded(shown)
    end
  end

  defp run_order(_failure), do: []

  # The lines up to the failing one, which ends with the marker; every line
  # for a failure at teardown; `nil` for a failure outside the lanes.
  defp listed(lines, _leaf, :teardown), do: Enum.map(lines, &elem(&1, 1))

  defp listed(lines, leaf, _step) do
    case Enum.find_index(lines, &(elem(&1, 0) == leaf)) do
      nil ->
        nil

      index ->
        {before, [{_key, failing}]} = lines |> Enum.take(index + 1) |> Enum.split(index)
        Enum.map(before, &elem(&1, 1)) ++ [failing <> "  <- failed here"]
    end
  end

  defp bounded(lines) when length(lines) > 50 do
    left_out = length(lines) - 21
    ["  ... #{left_out} earlier commands left out" | Enum.drop(lines, left_out)]
  end

  defp bounded(lines), do: lines

  defp overlap(nil), do: []

  defp overlap(%{count: count}) do
    [
      "These commands overlapped, so #{count_text(count)} of them could have explained the " <>
        "real events; the list shows the order PropertyDamage sent them in. A command whose " <>
        "call began while the failing command was still running may be missing from the list."
    ]
  end

  defp notice(%__MODULE__{shrink_ended: :cap, shrink_runs: runs}),
    do: ["Shrinking stopped at #{runs} runs (max_shrink_runs). The plan may shrink further."]

  defp notice(%__MODULE__{shrink_ended: :time, shrink_time: time}) do
    [
      "Shrinking stopped after #{time} ms (max_shrink_time). " <>
        "The plan may shrink further; raise max_shrink_time or remove it."
    ]
  end

  defp notice(_failure), do: []
end
