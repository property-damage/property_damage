defmodule PropertyDamage.Next.Failure do
  @moduledoc """
  A failed run: which plan failed, at which step, and why.

  `plan_number` counts the run's plans from 1 and `seed` is the seed of the
  plan that failed first. `plan` and `journal` are the final plan as run
  and its journal: when a leaf took an outcome its simulator listed with
  `PropertyDamage.Next.outcomes/1` other than the one assumed, the plan
  rebuilt from the journal that records it (see `PropertyDamage.Next.run/1`),
  so the journal replays to the same plan; `withdrawn` lists the slots withdrawn while
  building it, `step` is the key of its failing step, and `reason` is
  `{:check, name, message}`, `{:adapter_error, term}`, `{:raise, exception}`
  or `{:events_differ, leaf_key, predicted, real}`. A step fails at its
  first failing leaf (see `PropertyDamage.Next.Step`), and `step` names the
  step either way.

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
  is the number of orders PD tried at the failing leaf, and `keys` the
  lane leaves, in order, of the order whose prediction `reason` holds: the
  first order PD tried there, which explains every other lane leaf that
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
  `max_shrink_runs`, so the plan may shrink further, `:done` when the
  shrink found no smaller plan to try, and `nil` when nothing was shrunk.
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

  `kept` lists every site where PD's engine drew a dependent StreamData
  generator it cannot fit, across every plan the call built, shrink
  candidates included (see `PropertyDamage.Next.Plan`).

  `format/1` renders a failure as text.
  """

  defstruct [
    :plan_number,
    :seed,
    :plan,
    :journal,
    :step,
    :reason,
    :original,
    :report,
    :shrink_ended,
    :sent_assigns,
    :orders,
    withdrawn: [],
    shrink_runs: 0,
    shrink_dropped: 0,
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
          reason: reason(),
          shrink_runs: non_neg_integer(),
          shrink_dropped: non_neg_integer(),
          shrink_ended: :cap | :done | nil,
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
  Renders `failure` as text: the same lines for the same failure.

  The first line names the failing step and the reason. For a failure at
  startup it is `Failed at startup, before the first step: ` and the reason,
  and for a failure at teardown `Failed at teardown, after the last step: `
  and the reason; any other failure starts `Failed at step `, the step and
  the reason. For a difference
  of events, the next line says: "Either the system under test or the
  simulator is wrong; PD cannot tell which." When PD sent the failing leaf
  assigns, that line is followed by "PD sent the leaf these assigns:", one
  indented line per assign with its key and the value the adapter
  received, and then "If a correct system hides this data, the system is
  wrong; if not, the data belongs in the command." No other reason prints
  these lines. For a leaf whose simulator listed more than one outcome
  with `PropertyDamage.Next.outcomes/1`, the next line says: "The
  simulator listed N outcomes for this leaf and the real events match none
  of them; the predicted events above are the outcome PD assumed." When
  `orders` is set, two lines follow: one saying that commands of the two
  parallel lanes ran at the same time, that PropertyDamage tried each of
  the `n` orders in which they could have taken effect and that none
  explains the real events, and naming the order the predicted events
  come from; then that order's leaf keys. Then
  comes one line per step of the final plan, its key and
  its drawn command. Below a step with
  leaves, one line per leaf in the order they run, indented further, gives
  the leaf's key and its command as generation drew it, placeholders
  included. Then come the shrink runs.
  When the run budget ended the shrink, a last line says so and names the
  option that sets the budget, `max_shrink_runs`. A failure with no plan
  to blame renders its reason alone.
  """
  @spec format(t()) :: String.t()
  def format(%__MODULE__{plan: nil} = failure), do: "Failed: #{inspect(failure.reason)}\n"

  def format(%__MODULE__{} = failure) do
    steps =
      Enum.flat_map(failure.plan.steps, fn step ->
        leaves = Enum.map(step.leaves || [], &"    #{inspect(&1.key)} #{inspect(&1.command)}")
        ["  #{inspect(step.key)} #{inspect(step.command)}" | leaves]
      end)

    ([first_line(failure)] ++
       difference(failure) ++
       orders(failure.orders) ++
       ["Steps"] ++ steps ++ ["Shrink runs: #{failure.shrink_runs}"] ++ notice(failure))
    |> Enum.map_join(&(&1 <> "\n"))
  end

  defp first_line(%__MODULE__{step: :startup, reason: reason}),
    do: "Failed at startup, before the first step: #{inspect(reason)}"

  defp first_line(%__MODULE__{step: :teardown, reason: reason}),
    do: "Failed at teardown, after the last step: #{inspect(reason)}"

  defp first_line(%__MODULE__{step: step, reason: reason}),
    do: "Failed at step #{inspect(step)}: #{inspect(reason)}"

  # A difference of events says that PD cannot tell which side is wrong,
  # and lists the assigns the leaf was sent, since data that reaches the
  # system only as an assign may explain the real events.
  defp difference(%__MODULE__{reason: {:events_differ, key, _predicted, _real}} = failure) do
    ["Either the system under test or the simulator is wrong; PD cannot tell which."] ++
      sent(failure.sent_assigns) ++ listed(failure.plan, key)
  end

  defp difference(_failure), do: []

  defp sent(assigns) when is_map(assigns) and map_size(assigns) > 0 do
    lines =
      assigns
      |> Enum.sort()
      |> Enum.map(fn {key, value} -> "  #{key}: #{inspect(value)}" end)

    ["PD sent the leaf these assigns:"] ++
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
            "match none of them; the predicted events above are the outcome PD assumed."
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

  defp notice(%__MODULE__{shrink_ended: :cap, shrink_runs: runs}),
    do: ["Shrinking stopped at #{runs} runs (max_shrink_runs). The plan may shrink further."]

  defp notice(_failure), do: []
end
