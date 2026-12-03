# What a test computes on its own about the predictions of a plan with two
# lanes, from the plan's commands and the model's simulator and projection.
#
# `lane_alone/2` predicts each lane as if the other did not run: from the
# predicted state after the prefix, it folds the lane's own leaves only.
# `in_order/3` predicts the lane leaves in a given order, from the same
# state, so a leaf reads the state the leaves before it in that order left.
# `first_points/1` gives the order of the lane leaves when no leaf yields:
# each leaf completes at its first point, so the leaves run in the order
# the schedule gives their first points.
#
# A predicted event holds a placeholder where the simulator's event holds
# `external()` or `maybe_external()`, named by the leaf, the event's index
# and the field's path, as the plan's own predictions hold it. A leaf whose
# simulator lists outcomes assumes the one the plan's journal records for
# it, the first when it records none.

defmodule PropertyDamage.Next.Test.LanePredictions do
  @moduledoc false

  alias PropertyDamage.External
  alias PropertyDamage.Next.{Outcomes, Placeholder, Step}

  @doc "The leaves of `step` in run order; a step without leaves is its own one leaf."
  def leaves(%Step{leaves: nil} = step),
    do: [%{key: step.key, command: step.command, assigns: step.assigns}]

  def leaves(%Step{leaves: leaves}), do: leaves

  @doc "The steps of `plan` in lane `lane` (0 for the prefix), in slot order."
  def steps(plan, lane),
    do:
      plan.steps |> Enum.filter(&match?(%Step{key: {^lane, _slot}}, &1)) |> Enum.sort_by(& &1.key)

  @doc "The leaves of lane `lane` of `plan` in run order, each with its step's key."
  def lane_leaves(plan, lane),
    do: for(step <- steps(plan, lane), leaf <- leaves(step), do: Map.put(leaf, :step, step.key))

  @doc "The leaf of `plan` under `key`, with its step's key."
  def leaf(plan, key),
    do: Enum.find(Enum.flat_map([0, 1, 2], &lane_leaves(plan, &1)), &(&1.key == key))

  @doc """
  The predicted state after the prefix: the prefix leaves' events as the
  plan predicts them, folded in run order from the projection's initial
  state.
  """
  def after_prefix(model, plan) do
    projection = model.command_sequence_projection()

    plan
    |> lane_leaves(0)
    |> Enum.flat_map(&Map.fetch!(plan.predicted, &1.key))
    |> Enum.reduce(projection.init(), &projection.apply(&2, &1))
  end

  @doc """
  Each lane leaf's events as the model predicts them with each lane alone,
  as a map from leaf key to events.
  """
  def lane_alone(model, plan) do
    start = after_prefix(model, plan)

    for lane <- [1, 2], reduce: %{} do
      predicted ->
        {more, _state} = fold(model, plan, lane_leaves(plan, lane), start)
        Map.merge(predicted, more)
    end
  end

  @doc """
  The state each lane alone predicts right before each of its leaves, as a
  map from leaf key to state.
  """
  def lane_alone_states(model, plan) do
    start = after_prefix(model, plan)

    for lane <- [1, 2], reduce: %{} do
      states -> Map.merge(states, states_before(model, plan, lane_leaves(plan, lane), start))
    end
  end

  @doc """
  The lane leaves' events predicted in `order`, a list of lane leaf keys,
  from the state after the prefix, as a map from leaf key to events.
  """
  def in_order(model, plan, order) do
    leaves = Enum.map(order, &leaf(plan, &1))
    {predicted, _state} = fold(model, plan, leaves, after_prefix(model, plan))
    predicted
  end

  @doc """
  The state predicted in `order` right before each lane leaf, as a map from
  leaf key to state.
  """
  def in_order_states(model, plan, order) do
    leaves = Enum.map(order, &leaf(plan, &1))
    states_before(model, plan, leaves, after_prefix(model, plan))
  end

  @doc """
  The state predicted in `order` after the lane leaves up to and including
  `key`.
  """
  def in_order_state_after(model, plan, order, key) do
    {before, [_ | _] = rest} = Enum.split_while(order, &(&1 != key))
    leaves = Enum.map(before ++ [hd(rest)], &leaf(plan, &1))
    {_predicted, state} = fold(model, plan, leaves, after_prefix(model, plan))
    state
  end

  defp fold(model, plan, leaves, start) do
    projection = model.command_sequence_projection()

    Enum.reduce(leaves, {%{}, start}, fn leaf, {predicted, state} ->
      events = predict(model, plan, leaf, state)

      {Map.put(predicted, leaf.key, events),
       Enum.reduce(events, state, &projection.apply(&2, &1))}
    end)
  end

  defp states_before(model, plan, leaves, start) do
    projection = model.command_sequence_projection()

    {states, _state} =
      Enum.reduce(leaves, {%{}, start}, fn leaf, {states, state} ->
        events = predict(model, plan, leaf, state)

        {Map.put(states, leaf.key, state), Enum.reduce(events, state, &projection.apply(&2, &1))}
      end)

    states
  end

  @doc "The events the model predicts for `leaf` from `state`, marked as a plan marks them."
  def predict(model, plan, leaf, state) do
    events =
      case model.simulator().simulate(leaf.command, state) do
        %Outcomes{listed: listed} ->
          Enum.at(listed, Map.get(plan.journal.entries, {leaf.key, :outcome}, 1) - 1)

        events ->
          events
      end

    events
    |> Enum.with_index()
    |> Enum.map(fn {event, index} -> mark(event, leaf.key, index, []) end)
  end

  defp mark(value, key, index, path) do
    cond do
      External.external?(value) ->
        %Placeholder{step: key, event_index: index, path: Enum.reverse(path)}

      is_struct(value) ->
        value
        |> Map.from_struct()
        |> Enum.reduce(value, fn {field, inner}, acc ->
          Map.put(acc, field, mark(inner, key, index, [field | path]))
        end)

      is_map(value) ->
        Map.new(value, fn {k, inner} -> {k, mark(inner, key, index, [k | path])} end)

      is_list(value) ->
        value
        |> Enum.with_index()
        |> Enum.map(fn {inner, position} -> mark(inner, key, index, [position | path]) end)

      true ->
        value
    end
  end

  @doc """
  The lane leaf keys of `plan` in the order they complete when no leaf
  yields: lane 1's next leaf runs once lane 2's next leaf sits at or after
  the position the schedule gives that lane-1 leaf's first point.
  """
  def first_points(plan) do
    yields = if plan.journal.lanes, do: plan.journal.lanes.yields, else: 0
    one = indexed(plan, 1)
    two = indexed(plan, 2)
    interleave(one, two, plan.schedule, yields, [])
  end

  defp indexed(plan, lane) do
    for step <- steps(plan, lane),
        {leaf, k} <- Enum.with_index(leaves(step)),
        do: %{key: leaf.key, step: step.key, k: k}
  end

  defp interleave([], two, _schedule, _yields, acc),
    do: Enum.reverse(acc, Enum.map(two, & &1.key))

  defp interleave(one, [], _schedule, _yields, acc),
    do: Enum.reverse(acc, Enum.map(one, & &1.key))

  defp interleave([first | rest] = one, [other | more] = two, schedule, yields, acc) do
    {2, slot} = other.step
    lane_two = {slot - 1, other.k * (yields + 1)}

    lane_one =
      schedule
      |> Map.fetch!(first.step)
      |> Enum.at(first.k * (yields + 1))
      |> position(yields)

    if lane_two >= lane_one,
      do: interleave(rest, two, schedule, yields, [first.key | acc]),
      else: interleave(one, more, schedule, yields, [other.key | acc])
  end

  defp position({_i, _o} = position, _yields), do: position
  defp position(value, yields), do: {div(value, yields + 1), rem(value, yields + 1)}
end
