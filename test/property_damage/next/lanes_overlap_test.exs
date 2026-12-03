defmodule PropertyDamage.Next.LanesOverlapTest do
  # Two leaves of the two lanes overlap when one started before the other
  # finished: here a write of lane 1 yields, and the other lane's writes run
  # inside it. PD then considers every order of the lane leaves that keeps
  # each lane's own order and the real order of the leaves that did not
  # overlap, drops after each leaf the orders that do not explain the real
  # events so far, and fails at the leaf where no order is left.
  #
  # The register service makes a write's value take effect at a chosen
  # point of its call: at the call itself, at a later point, or at its
  # answer. A correct service passes whichever of those orders it took. A
  # service whose read answers a value no write wrote fails at the read.
  # Each test scripts the same lanes and schedule on every seed of a saved
  # list (the seed draws the written values), prints its counts and asserts
  # its floor.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.{LanePredictions, RegisterLanes}

  alias PropertyDamage.Next.Test.RegisterLanes.{
    Adapter,
    Count,
    Counted,
    CountingModel,
    Model,
    Read,
    ReadBack,
    Write,
    Written
  }

  @moduletag timeout: 600_000

  # Lane 2's points sit at 0 to 2 for its slot 1, 3 to 5 for its slot 2 and
  # 6 to 8 for its slot 3: each step has three points.
  @opts [lanes: 2, lane_steps: 3, yields: 2, max_steps: 0]
  @seeds Enum.to_list(1..10)
  @yielding %{Write => 2}

  # Lane 1 writes, then reads; so does lane 2. Lane 1's write starts first
  # and resumes only once lane 2's write has answered, then lane 1 reads
  # before lane 2 does.
  defp one_write_each(seed) do
    RegisterLanes.script(
      Model,
      seed,
      @opts,
      %{1 => [Write, Read], 2 => [Write, Read]},
      %{1 => [0, 3, 3], 2 => [3, 3, 3]}
    )
  end

  # Lane 1 writes, then reads; lane 2 writes twice, then reads. Lane 1's
  # write starts first, resumes between lane 2's two writes, and answers
  # after both.
  defp one_write_over_two(seed) do
    RegisterLanes.script(
      Model,
      seed,
      @opts,
      %{1 => [Write, Read], 2 => [Write, Write, Read]},
      %{1 => [0, 3, 6], 2 => [6, 6, 6]}
    )
  end

  # Lane 1 writes, counts the writes, then reads; lane 2 writes once, inside
  # lane 1's write.
  defp write_count_read(seed) do
    RegisterLanes.script(
      Model,
      seed,
      @opts,
      %{1 => [Write, Count, Read], 2 => [Write]},
      %{1 => [0, 3, 3], 2 => [9, 9, 9], 3 => [9, 9, 9]}
    )
  end

  defp replay(plan, config) do
    config = Map.merge(%{yields: @yielding, log: self()}, config)
    result = Next.replay(plan.journal, model: Model, adapter: Adapter, config: config)
    [log] = RegisterLanes.executions()
    {result, log}
  end

  defp lane_commands(plan, lane),
    do: Enum.map(LanePredictions.lane_leaves(plan, lane), & &1.command)

  # The value each read answered, in the order the reads answered.
  defp reads(log), do: for([%ReadBack{value: value}] <- RegisterLanes.answers(log), do: value)

  defp written(%Write{value: value}), do: value

  # Runs `build` on every seed against the correct service once per
  # effect, and answers per effect the seeds that failed, the seeds whose
  # lanes overlapped, and the values the reads answered per seed.
  defp correct_runs(build, effects) do
    for effect <- effects, into: %{} do
      rows =
        for seed <- @seeds do
          plan = build.(seed)
          {result, log} = replay(plan, %{effect: effect})
          {seed, plan, result, RegisterLanes.overlaps(log) != [], reads(log)}
        end

      failed = for {seed, _plan, {:error, _}, _overlap, _reads} <- rows, do: seed
      overlapped = for {seed, _plan, _result, true, _reads} <- rows, do: seed
      {effect, %{rows: rows, failed: failed, overlapped: overlapped}}
    end
  end

  defp impossible_reads(build, read_key, orders) do
    for seed <- @seeds do
      plan = build.(seed)
      {result, _log} = replay(plan, %{effect: :answer, fault: :impossible_read})

      case result do
        {:error,
         %Failure{step: ^read_key, reason: {:events_differ, ^read_key, _, real}} = failure} ->
          real == [%ReadBack{value: -1}] and Failure.format(failure) =~ "#{orders} orders"

        _other ->
          false
      end
    end
  end

  describe "a write of lane 1 that overlaps a write of lane 2" do
    test "a correct service passes whether the writes took effect in start order or in answer order" do
      runs = correct_runs(&one_write_each/1, [1, :answer])

      for {effect, run} <- runs do
        IO.puts(
          "two overlapping writes, effect at #{inspect(effect)}: failed #{length(run.failed)} " <>
            "of #{length(@seeds)}; plans whose writes overlapped #{length(run.overlapped)} of " <>
            "#{length(@seeds)}"
        )
      end

      # The reads tell which write took effect last: lane 2's when the
      # writes act at their start, lane 1's when they act at their answer.
      for {effect, last_lane} <- [{1, 2}, {:answer, 1}],
          {seed, plan, _result, _overlap, reads} <- runs[effect].rows do
        [write | _] = lane_commands(plan, last_lane)
        assert {seed, effect, reads} == {seed, effect, [written(write), written(write)]}
      end

      for {_effect, run} <- runs do
        assert run.overlapped == @seeds
        assert run.failed == []
      end
    end

    test "control: a read that answers a value neither write wrote fails at the read, after two orders" do
      found = impossible_reads(&one_write_each/1, {1, 2}, 2)

      IO.puts(
        "two overlapping writes, impossible read: failed at the read naming 2 orders " <>
          "#{Enum.count(found, & &1)} of #{length(@seeds)}"
      )

      assert Enum.all?(found)
    end
  end

  describe "a write of lane 1 that overlaps two writes of lane 2" do
    test "a correct service passes when lane 1's write took effect before both, between them, or after both" do
      runs = correct_runs(&one_write_over_two/1, [1, 2, 3])

      for {effect, run} <- runs do
        IO.puts(
          "one write over two, effect at point #{effect}: failed #{length(run.failed)} of " <>
            "#{length(@seeds)}; plans whose writes overlapped #{length(run.overlapped)} of " <>
            "#{length(@seeds)}"
        )
      end

      # Lane 2's second write is last unless lane 1's write acts at its
      # answer, after both.
      for {effect, last} <- [{1, {2, 1}}, {2, {2, 1}}, {3, {1, 0}}],
          {seed, plan, _result, _overlap, reads} <- runs[effect].rows do
        {lane, index} = last
        value = plan |> lane_commands(lane) |> Enum.at(index) |> written()
        assert {seed, effect, reads} == {seed, effect, [value, value]}
      end

      for {_effect, run} <- runs do
        assert run.overlapped == @seeds
        assert run.failed == []
      end
    end

    test "control: a read that answers a value no write wrote fails at the read, after three orders" do
      found = impossible_reads(&one_write_over_two/1, {1, 2}, 3)

      IO.puts(
        "one write over two, impossible read: failed at the read naming 3 orders " <>
          "#{Enum.count(found, & &1)} of #{length(@seeds)}"
      )

      assert Enum.all?(found)
    end
  end

  describe "an order that explains a leaf and is contradicted later" do
    # Both orders of the two writes explain the writes' own events and the
    # count after them, so after the count two orders still stand. Only the
    # read tells them apart, and the two effects make each order the true
    # one in turn. Keeping only the first order that explains the count
    # keeps the same order for both effects, so one of the two runs then
    # fails at the read.
    test "a correct service passes, whichever of the two orders the read confirms" do
      runs = correct_runs(&write_count_read/1, [1, :answer])

      for {effect, run} <- runs do
        IO.puts(
          "write, count, read: effect at #{inspect(effect)}: failed #{length(run.failed)} of " <>
            "#{length(@seeds)}; plans whose writes overlapped #{length(run.overlapped)} of " <>
            "#{length(@seeds)}"
        )
      end

      for {effect, last_lane} <- [{1, 2}, {:answer, 1}],
          {seed, plan, _result, _overlap, reads} <- runs[effect].rows do
        [write | _] = lane_commands(plan, last_lane)
        assert {seed, effect, reads} == {seed, effect, [written(write)]}
      end

      for seed <- @seeds do
        {_result, log} = replay(write_count_read(seed), %{effect: :answer})
        assert [%Counted{writes: 2}] in RegisterLanes.answers(log)
        assert Enum.count(RegisterLanes.answers(log), &match?([%Written{}], &1)) == 2
      end

      for {_effect, run} <- runs do
        assert run.overlapped == @seeds
        assert run.failed == []
      end
    end
  end

  describe "a plan with two lanes and no overlap" do
    test "makes no simulator call while it runs, and at most one more per lane leaf while it is built" do
      opts = [lanes: 2, lane_steps: 3, yields: 1, max_steps: 2]
      seeds = Enum.to_list(1..30)

      rows =
        for seed <- seeds do
          plan = Next.plan(CountingModel, seed, opts)
          RegisterLanes.simulated()

          rebuilt = Next.plan(CountingModel, plan.journal)
          built = RegisterLanes.simulated()

          result =
            Next.replay(plan.journal,
              model: CountingModel,
              adapter: Adapter,
              config: %{log: self()}
            )

          replayed = RegisterLanes.simulated()
          [log] = RegisterLanes.executions()

          leaves =
            Enum.sum(for lane <- [0, 1, 2], do: length(LanePredictions.lane_leaves(plan, lane)))

          lane_leaves =
            Enum.sum(for lane <- [1, 2], do: length(LanePredictions.lane_leaves(plan, lane)))

          alone = LanePredictions.lane_alone(Model, rebuilt)

          moved =
            Enum.count(alone, fn {key, events} -> Map.fetch!(rebuilt.predicted, key) != events end)

          %{
            seed: seed,
            result: result,
            overlaps: RegisterLanes.overlaps(log),
            built: built,
            running: replayed - built,
            leaves: leaves,
            lane_leaves: lane_leaves,
            moved: moved
          }
        end

      calls = Enum.map(rows, & &1.built)

      IO.puts(
        "no overlap: simulator calls per plan while built #{inspect(calls, charlists: :as_lists)}; " <>
          "while running #{inspect(Enum.map(rows, & &1.running), charlists: :as_lists)}; leaves per plan " <>
          "#{inspect(Enum.map(rows, & &1.leaves), charlists: :as_lists)}; plans with a lane leaf predicted otherwise " <>
          "than its lane alone #{Enum.count(rows, &(&1.moved > 0))} of #{length(seeds)}"
      )

      for row <- rows do
        assert {row.seed, row.overlaps} == {row.seed, []}
        assert {row.seed, match?({:ok, _}, row.result)} == {row.seed, true}
        assert {row.seed, row.running} == {row.seed, 0}
        assert row.built <= row.leaves + row.lane_leaves
      end

      assert Enum.any?(rows, &(&1.lane_leaves > 0))
      assert Enum.any?(rows, &(&1.moved > 0))
    end
  end
end
