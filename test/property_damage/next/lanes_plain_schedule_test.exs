defmodule PropertyDamage.Next.LanesPlainScheduleTest do
  # A model whose steps have no alternatives keeps the schedule of whole
  # lane steps: one integer per point of each lane-1 step, under the step's
  # key, and the same journal bytes. The digests below were computed in a
  # fresh OS process (`mix run`) from two-lane plans of two such models.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Journal
  alias PropertyDamage.Next.Test.CardPayments.PlainModel
  alias PropertyDamage.Next.Test.Lanes

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]

  @digests [
    {PlainModel, 1, "c688999bc1af864331130e9181ad754de4de373f7865b442a09b45c7321fc05b"},
    {PlainModel, 2, "60ff9e216f604988df08911867d9ca7be282e3c5921164b0cbba1949b34650e0"},
    {Lanes.Model, 1, "de138c4057ac1bd85db94aa55a1406d033ec797292f0f21e3973cbcdc8de82ba"},
    {Lanes.Model, 2, "5074b89aceddd396155485a20ffb14d63d27f7c548d0ba71010ed6a2ef9f4663"}
  ]

  defp digest(journal) do
    journal
    |> Journal.to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  for {model, seed, expected} <- @digests do
    test "#{inspect(model)} in two lanes on seed #{seed} saves the pinned bytes" do
      journal = Next.plan(unquote(model), unquote(seed), @lanes).journal
      assert digest(journal) == unquote(expected)
    end
  end

  for model <- [PlainModel, Lanes.Model] do
    test "#{inspect(model)} keeps one integer per point of each lane-1 step, under the step's key" do
      for seed <- 1..10 do
        plan = Next.plan(unquote(model), seed, @lanes)
        lane_one = for %{key: {1, _slot} = key} <- plan.steps, do: key

        schedule_keys =
          plan.journal.entries
          |> Map.keys()
          |> Enum.filter(&match?({_owner, :schedule, _point}, &1))
          |> Enum.sort()

        assert schedule_keys ==
                 for(key <- Enum.sort(lane_one), point <- 1..2, do: {key, :schedule, point})

        for key <- lane_one do
          values = for point <- 1..2, do: plan.journal.entries[{key, :schedule, point}]

          for value <- values do
            assert {:integer, drawn, range} = value
            assert range == 0..6 and drawn in range
          end

          assert Map.fetch!(plan.schedule, key) == Enum.map(values, &elem(&1, 1))
        end
      end
    end
  end
end
