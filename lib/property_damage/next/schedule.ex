defmodule PropertyDamage.Next.Schedule do
  @moduledoc false
  # The rule that decides which lane runs next in a plan with two lanes, and
  # the order of the lane leaves it gives when no leaf yields. Execution
  # interleaves the lanes point by point with `runs_first?/3`; generation
  # predicts the lane leaves in the order `order/4` gives. Both read the one
  # rule here, so the leaves are predicted in the order they run. A lane
  # leaf that is skipped (`PropertyDamage.Next.Skip`) keeps its place in
  # that order: execution moves past it at its first point without a call.
  # When leaves overlap, execution judges them against the other orders
  # they could have taken effect in, not against this one alone.
  #
  # A lane leaf is `%{leaf: leaf, step: step_key, k: k}`, `k` being its
  # index among its step's leaves, from 0. Each leaf has `yields + 1`
  # points; a lane-1 point runs once lane 2's next point sits at or after
  # the position the schedule gives it (see `PropertyDamage.Next.Plan`).

  alias PropertyDamage.Next.Step

  @typedoc "The schedule as positions, and the most yields of one leaf."
  @type ctx :: %{
          positions: %{term() => [{non_neg_integer(), non_neg_integer()}]},
          yields: non_neg_integer()
        }

  @doc "The commands a step sends: its leaves, or a step without leaves as its one leaf."
  @spec leaves(Step.t()) :: [map()]
  def leaves(%Step{leaves: nil, key: key, command: command, assigns: assigns}),
    do: [%{key: key, command: command, assigns: assigns}]

  def leaves(%Step{leaves: leaves}), do: leaves

  @doc "The leaves of a lane's steps in run order, each with its step's key and index `k`."
  @spec lane_leaves([Step.t()]) :: [%{leaf: map(), step: term(), k: non_neg_integer()}]
  def lane_leaves(steps) do
    for %Step{key: key} = step <- steps,
        {leaf, k} <- Enum.with_index(leaves(step)),
        do: %{leaf: leaf, step: key, k: k}
  end

  @doc """
  The rule's context for `schedule`: its positions as `{i, o}`, and
  `yields`. A schedule of whole steps holds one integer per point, which
  names the same position counted flat: `v` is
  `{div(v, yields + 1), rem(v, yields + 1)}`, since such a step is one leaf
  of `yields + 1` points.
  """
  @spec ctx(map(), non_neg_integer()) :: ctx()
  def ctx(schedule, yields) do
    positions =
      Map.new(schedule, fn {key, values} -> {key, Enum.map(values, &position(&1, yields))} end)

    %{positions: positions, yields: yields}
  end

  defp position({_i, _o} = position, _yields), do: position
  defp position(value, yields), do: {div(value, yields + 1), rem(value, yields + 1)}

  @doc """
  Whether point `point` of lane-1 leaf `leaf` runs before point
  `other_point` of lane-2 leaf `other`: it does once the lane-2 point sits
  at or after the lane-1 point's position. A lane-2 point's position is
  its step's slot, less one, and its offset among the points of that
  step's leaves.
  """
  @spec runs_first?({map(), pos_integer()}, {map(), pos_integer()}, ctx()) :: boolean()
  def runs_first?({leaf, point}, {%{step: {2, slot}} = other, other_point}, ctx) do
    position = {slot - 1, offset(other, other_point, ctx)}
    position >= ctx.positions |> Map.fetch!(leaf.step) |> Enum.at(offset(leaf, point, ctx))
  end

  # Where point `point` of a leaf sits among the points of its step's
  # leaves, from 0: each leaf has `yields + 1` points.
  defp offset(%{k: k}, point, ctx), do: k * (ctx.yields + 1) + point - 1

  @doc """
  The lane leaves of both lanes in the order they complete when no leaf
  yields: each leaf completes at its first point, so the order is the one
  `runs_first?/3` gives the first points.
  """
  @spec order([Step.t()], [Step.t()], map(), non_neg_integer()) :: [map()]
  def order(lane_one, lane_two, schedule, yields),
    do: merge(lane_leaves(lane_one), lane_leaves(lane_two), ctx(schedule, yields), [])

  defp merge([], two, _ctx, acc), do: Enum.reverse(acc, two)
  defp merge(one, [], _ctx, acc), do: Enum.reverse(acc, one)

  defp merge([first | rest] = one, [other | more] = two, ctx, acc) do
    if runs_first?({first, 1}, {other, 1}, ctx),
      do: merge(rest, two, ctx, [first | acc]),
      else: merge(one, more, ctx, [other | acc])
  end
end
