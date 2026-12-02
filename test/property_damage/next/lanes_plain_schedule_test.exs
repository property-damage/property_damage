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
    {PlainModel, 1, "df2440d80939c007e464a45d978ec4c223802f5d3668b5a15c0a3dbddb718fdd"},
    {PlainModel, 2, "6a9641c66af37e46056e21a1ad44a8039fa549a8acb8eda9a12956ab02f33bc0"},
    {Lanes.Model, 1, "efa5d286282f74c2f554a13386ddecb561481576bfce2d871b1a65fc7b0e6e8f"},
    {Lanes.Model, 2, "ec632af0635155f34421208408778bd10fa7eb55f3c5f5835336966b3e558a38"}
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
