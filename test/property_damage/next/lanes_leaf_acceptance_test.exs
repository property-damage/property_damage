defmodule PropertyDamage.Next.LanesLeafAcceptanceTest do
  # The card payment model run in two lanes, where every leaf of a lane step
  # is a point of the schedule. Each test runs a fixed list of seeds, prints
  # its counts and asserts its floor.
  #
  # Which lane a call belongs to is read from the calls the adapter
  # received, matched against each lane's leaves in order, never from the
  # schedule. A plan whose calls more than one interleaving explains counts
  # as interleaved only when every such interleaving is, and the tests
  # print how many there were. An interleaving is kept only when each
  # placeholder of a call holds the value its leaf's call answered.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal}
  alias PropertyDamage.Next.Test.CardLanes
  alias PropertyDamage.Next.Test.CardPayments
  alias PropertyDamage.Next.Test.CardPayments.{Authorize, Capture, Model}

  @moduletag timeout: 1_800_000

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]
  @correct_seeds Enum.to_list(1..60)
  @fault_seeds Enum.to_list(1..20)

  # A payment service that refuses a capture unless its authorization is
  # the one it minted last.
  @stale [
           model: Model,
           adapter: CardLanes.Adapter,
           config: %{fault: :stale_capture},
           max_plans: 200,
           max_shrink_runs: 1_000
         ] ++ @lanes

  defp spread(runs) do
    sorted = Enum.sort(runs)
    "#{List.first(sorted)}/#{Enum.at(sorted, div(length(sorted), 2))}/#{List.last(sorted)}"
  end

  defp recorded_calls(acc \\ []) do
    receive do
      {:card_call, command, _assigns, answer} -> recorded_calls([{command, answer} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # How each plan's calls were attributed: interleaved inside an expanded
  # step, not interleaved, or explained by more than one interleaving, each
  # of them interleaved (`{:ambiguous, :inside}`) or not all of them
  # (`{:ambiguous, :outside}`).
  defp interleaving(plan, calls) do
    case CardLanes.attribute(plan, calls) do
      {:ok, attribution} ->
        if CardLanes.inside?(attribution), do: :inside, else: :outside

      :ambiguous ->
        case CardLanes.attributions(plan, calls) do
          {:ok, all} ->
            if Enum.all?(all, &CardLanes.inside?/1),
              do: {:ambiguous, :inside},
              else: {:ambiguous, :outside}

          :too_many ->
            {:ambiguous, :outside}
        end

      :none ->
        flunk("no interleaving of the lanes explains the calls: #{inspect(calls)}")
    end
  end

  defp inside?(verdict), do: verdict in [:inside, {:ambiguous, :inside}]

  defp class({:adapter_error, {tag, _detail}}), do: {:adapter_error, tag}
  defp class(reason), do: reason

  defp leaf_modules(step), do: Enum.map(CardLanes.leaves(step), & &1.command.__struct__)

  # No prefix step, one step in each lane, each run as an authorization and
  # a capture.
  defp one_step_per_lane?(%Failure{plan: plan}) do
    case {CardLanes.lane(plan, 0), CardLanes.lane(plan, 1), CardLanes.lane(plan, 2)} do
      {[], [one], [two]} ->
        leaf_modules(one) == [Authorize, Capture] and leaf_modules(two) == [Authorize, Capture]

      _other ->
        false
    end
  end

  defp stale_failures do
    for seed <- @fault_seeds do
      assert {:error, %Failure{} = failure} = Next.run(Keyword.put(@stale, :seed, seed))
      {seed, failure}
    end
  end

  # The journal with every point of each lane-1 step at its first point's
  # lane-2 slot, offset 0: each lane-1 step runs whole between two lane-2
  # steps.
  defp whole_steps(plan, journal) do
    positions =
      Map.new(CardLanes.lane(plan, 1), fn step ->
        points = CardLanes.points(plan, step.key)
        {i, _o} = CardLanes.position(journal, hd(points))
        {step.key, List.duplicate({i, 0}, length(points))}
      end)

    CardLanes.with_positions(journal, plan, positions)
  end

  describe "a correct payment service" do
    test "fails no plan, and lanes interleave inside expanded steps in most plans" do
      rows =
        for seed <- @correct_seeds do
          plan = Next.plan(Model, seed, @lanes)
          recorded_calls()

          result =
            Next.replay(plan.journal,
              model: Model,
              adapter: CardPayments.Adapter,
              config: %{recorder: self()}
            )

          {seed, result, interleaving(plan, recorded_calls())}
        end

      failed = for {seed, {:error, _}, _} <- rows, do: seed
      strict = for {seed, _, :inside} <- rows, do: seed
      inside = for {seed, _, verdict} <- rows, inside?(verdict), do: seed
      ambiguous = for {seed, _, {:ambiguous, _}} <- rows, do: seed

      compared_failed =
        for seed <- @correct_seeds,
            plan = Next.plan(Model, seed, @lanes),
            match?(
              {:error, _},
              Next.replay(plan.journal,
                model: Model,
                adapter: CardPayments.Adapter,
                compare_events: true
              )
            ),
            do: seed

      IO.puts(
        "correct service, two lanes: failed #{length(failed)} of #{length(@correct_seeds)}; " <>
          "plans with a leaf of the other lane inside an expanded step " <>
          "#{length(inside)} of #{length(@correct_seeds)} (every interleaving agrees), " <>
          "#{length(strict)} of #{length(@correct_seeds)} (one interleaving only); " <>
          "ambiguous #{length(ambiguous)}; " <>
          "with compare_events failed #{length(compared_failed)} of #{length(@correct_seeds)}"
      )

      assert failed == []
      assert length(inside) >= 31
      assert compared_failed == []
    end
  end

  describe "a payment service that refuses a capture unless its authorization is the latest" do
    test "is found on every seed and shrunk to one step per lane" do
      failures = stale_failures()

      for {seed, failure} <- failures do
        assert {seed, class(failure.reason)} == {seed, {:adapter_error, :stale_capture}}
      end

      exercised =
        for {seed, failure} <- failures,
            plan = failure.original.plan,
            {:error, _again} =
              Next.replay(failure.original.journal,
                model: Model,
                adapter: CardLanes.Adapter,
                config: %{fault: :stale_capture, log: self()}
              ),
            [log] = CardLanes.executions(),
            inside?(interleaving(plan, CardLanes.calls(log))),
            do: seed

      reached = for {seed, failure} <- failures, one_step_per_lane?(failure), do: seed
      runs = for {_seed, failure} <- failures, do: failure.shrink_runs
      capped = for {seed, %Failure{shrink_ended: :cap}} <- failures, do: seed

      correct_failed =
        for seed <- @fault_seeds,
            match?(
              {:error, _},
              Next.run(Keyword.merge(@stale, seed: seed, config: %{}, shrink: false))
            ),
            do: seed

      whole_failed =
        for {seed, failure} <- failures,
            plan = failure.original.plan,
            not match?(
              {:ok, _},
              Next.replay(whole_steps(plan, failure.original.journal),
                model: Model,
                adapter: CardLanes.Adapter,
                config: %{fault: :stale_capture}
              )
            ),
            do: seed

      for {seed, failure} <- failures do
        IO.puts(
          "stale capture, seed #{seed}: plan #{failure.plan_number}, " <>
            "#{failure.shrink_runs} shrink runs, ended #{failure.shrink_ended}, " <>
            "one step per lane #{seed in reached}"
        )
      end

      IO.puts(
        "stale capture: found #{length(failures)} of #{length(@fault_seeds)}; " <>
          "one step per lane #{length(reached)} of #{length(@fault_seeds)}; " <>
          "first failing plans with a leaf of the other lane inside an expanded step " <>
          "#{length(exercised)}; shrink runs min/median/max #{spread(runs)}; " <>
          "ended by the run budget #{length(capped)}; " <>
          "correct service failed #{length(correct_failed)} of #{length(@fault_seeds)}; " <>
          "first failing plans run with whole lane-1 steps that failed " <>
          "#{length(whole_failed)} of #{length(failures)}"
      )

      assert length(failures) == 20
      assert length(reached) == 20
      assert exercised != []
      assert correct_failed == []
      assert whole_failed == []
    end

    test "every shrunk journal replays to the same step with the same reason class" do
      replay_opts = Keyword.take(@stale, [:model, :adapter, :config | Keyword.keys(@lanes)])

      same =
        for {seed, failure} <- stale_failures(),
            {:error, %Failure{} = again} <-
              [Next.replay(Journal.to_binary(failure.journal), replay_opts)],
            again.step == failure.step,
            class(again.reason) == class(failure.reason),
            do: seed

      IO.puts(
        "stale capture: shrunk journals that replay to the same step and reason class " <>
          "#{length(same)} of #{length(@fault_seeds)}; seeds that did not " <>
          "#{inspect(@fault_seeds -- same)}"
      )

      assert length(same) == 20
    end
  end

  describe "a two-lane failure with leaves" do
    test "renders the failing step's leaves in its text" do
      assert {:error, %Failure{} = failure} = Next.run(Keyword.put(@stale, :seed, 1))
      text = Failure.format(failure)
      failing = CardLanes.step(failure.plan, failure.step)

      assert [_, _ | _] = failing.leaves

      for leaf <- failing.leaves do
        assert text =~ "    #{inspect(leaf.key)} #{inspect(leaf.command)}\n"
      end
    end

    test "the same run gives the same final journal and the same shrink runs" do
      for seed <- [1, 2, 3] do
        assert {:error, %Failure{} = first} = Next.run(Keyword.put(@stale, :seed, seed))
        assert {:error, %Failure{} = again} = Next.run(Keyword.put(@stale, :seed, seed))

        assert Journal.to_binary(again.journal) == Journal.to_binary(first.journal)
        assert again.shrink_runs == first.shrink_runs
      end
    end

    test "the run budget bounds the shrink runs, and a shrink it ends says so" do
      for seed <- [1, 2, 3] do
        assert {:error, %Failure{} = unbounded} = Next.run(Keyword.put(@stale, :seed, seed))

        for max <- [10, 25] do
          assert {:error, %Failure{} = failure} =
                   Next.run(Keyword.merge(@stale, seed: seed, max_shrink_runs: max))

          assert class(failure.reason) == {:adapter_error, :stale_capture}
          assert failure.shrink_runs <= max

          # The bounded shrink follows the unbounded one until its budget
          # is spent, so the budget ends it exactly when the unbounded one
          # needed more runs.
          if unbounded.shrink_runs > max do
            assert {seed, max, failure.shrink_ended} == {seed, max, :cap}
          else
            assert {seed, max, failure.shrink_ended} == {seed, max, :done}
          end
        end
      end
    end
  end
end
