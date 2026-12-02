defmodule PropertyDamage.Next.LanesLeafScheduleOrderTest do
  # In a plan with two lanes of a model whose steps have alternatives, the
  # first point of each later leaf of a lane-1 step draws its position at
  # or after the first point of the leaf before it. A point positioned
  # earlier would run right after the points before it anyway, so drawing
  # from that point on keeps every reachable interleaving and makes the ones
  # inside a lane-2 step more likely.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Test.CardLanes
  alias PropertyDamage.Next.Test.CardPayments.Model

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]

  test "the first point of each later leaf of a lane-1 step sits at or after the first point of the leaf before it" do
    for seed <- 1..20 do
      plan = Next.plan(Model, seed, @lanes)
      assert {seed, CardLanes.lane(plan, 1) != []} == {seed, true}

      for step <- CardLanes.lane(plan, 1) do
        starts = plan.schedule |> Map.fetch!(step.key) |> Enum.take_every(2)
        pairs = Enum.chunk_every(starts, 2, 1, :discard)
        earlier = for [before, later] <- pairs, later < before, do: {before, later}

        assert {seed, step.key, earlier} == {seed, step.key, []}
      end
    end
  end
end
