defmodule PropertyDamage.Next.LanesSkippedLeafTest do
  # Two lanes that refund the same payments, and a reversal that names a
  # refund by the id the refund mints. Each lane draws its commands from its
  # own predicted state, so a lane can reverse a refund it predicted booked
  # while the other lane's refund, run first, leaves too little: in the
  # order the leaves run, the refund is refused and mints no id. PD does not
  # send a lane leaf that names such a value: the leaf is skipped, predicts
  # nothing, and is counted in the run report.
  #
  # The leaves never yield, so the lane leaves run in the order of their
  # first points. Which leaves are skipped, and what the others predict, is
  # computed here by folding the model's simulator and projection in that
  # order (`ReverseRefunds.Expected`). Each probe runs a saved list of
  # seeds, prints its counts and asserts its floor.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal, Placeholder, Report}
  alias PropertyDamage.Next.Test.LanePredictions

  alias PropertyDamage.Next.Test.ReverseRefunds.{
    Adapter,
    Confirm,
    Expected,
    Model,
    Refund,
    Refunded,
    Reverse
  }

  @moduletag timeout: 900_000

  @lanes [lanes: 2, lane_steps: 4, yields: 1, max_steps: 3]
  @own [lanes: 2, lane_steps: 4, yields: 1, max_steps: 0]
  @seeds Enum.to_list(1..60)
  @chain_seeds Enum.to_list(1..200)

  @missing "predicted to mint is missing"

  # Replays `plan`'s journal against the service with `config`, and answers
  # the result with the calls the service received, in order.
  defp replay(journal, config) do
    result =
      Next.replay(journal,
        model: Model,
        adapter: Adapter,
        config: Map.put(config, :recorder, self())
      )

    {result, calls()}
  end

  defp calls(acc \\ []) do
    receive do
      {:reverse_call, command, assigns} -> calls([{command, assigns} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # The command modules the service should receive, in order: the prefix
  # leaves, then the lane leaves in run order without the skipped ones.
  defp expected_modules(plan, expected) do
    prefix = for leaf <- LanePredictions.lane_leaves(plan, 0), do: leaf.command.__struct__

    lanes =
      for key <- expected.order,
          key not in expected.skipped,
          do: LanePredictions.leaf(plan, key).command.__struct__

    prefix ++ lanes
  end

  defp module_of({command, _assigns}), do: command.__struct__

  defp raised_missing?({:error, %Failure{reason: {:raise, exception}}}),
    do: Exception.message(exception) =~ @missing

  defp raised_missing?(_result), do: false

  defp rows(opts, seeds) do
    for seed <- seeds do
      plan = Next.plan(Model, seed, opts)
      expected = Expected.lanes(Model, plan)
      {result, calls} = replay(plan.journal, %{})
      %{seed: seed, plan: plan, expected: expected, result: result, calls: calls}
    end
  end

  # Whether a lane leaf of `plan` names a value minted by an earlier leaf of
  # its own lane.
  defp dependent?(plan, key) do
    {lane, _slot} = LanePredictions.leaf(plan, key).step

    plan
    |> LanePredictions.leaf(key)
    |> then(&Expected.placeholders([&1.command, &1.assigns]))
    |> Enum.any?(&match?(%Placeholder{step: {^lane, _}}, &1))
  end

  # The chains of `plan`: a skipped confirmation that names the reversal of
  # a skipped reversal, which names a refund of its lane that is not
  # skipped and mints no id in run order. Each as `{reverse_key, confirm_key}`.
  defp chains(plan, expected) do
    for confirm_key <- expected.skipped,
        %{command: %Confirm{reversal: %Placeholder{step: reverse_key}}} <- [
          LanePredictions.leaf(plan, confirm_key)
        ],
        reverse_key in expected.skipped,
        %{command: %Reverse{refund: %Placeholder{step: refund_key}}} <- [
          LanePredictions.leaf(plan, reverse_key)
        ],
        refund_key not in expected.skipped,
        match?(%{command: %Refund{}}, LanePredictions.leaf(plan, refund_key)),
        do: {reverse_key, confirm_key}
  end

  describe "a correct service, with lanes that refund the same payments" do
    test "fails no plan, and does not send a lane leaf that names a value its lane did not mint" do
      rows = rows(@lanes, @seeds)

      failed = for %{seed: seed, result: {:error, _}} <- rows, do: seed
      leaves = rows |> Enum.map(&length(&1.expected.order)) |> Enum.sum()
      skipped = rows |> Enum.map(&length(&1.expected.skipped)) |> Enum.sum()
      skipping = for %{seed: seed, expected: %{skipped: [_ | _]}} <- rows, do: seed

      sent_as_expected =
        for %{seed: seed, plan: plan, expected: expected, calls: calls} <- rows,
            Enum.map(calls, &module_of/1) == expected_modules(plan, expected),
            do: seed

      IO.puts(
        "lane leaves without their value, correct service: failed #{length(failed)} of " <>
          "#{length(@seeds)}; skipped #{skipped} of #{leaves} lane leaves; plans with a " <>
          "skipped leaf #{length(skipping)} of #{length(@seeds)}; calls as expected " <>
          "#{length(sent_as_expected)} of #{length(@seeds)}; failing seeds #{inspect(failed)}"
      )

      assert skipped > 0
      assert failed == []
      assert length(sent_as_expected) == length(@seeds)
    end

    test "control: lanes that refund only their own payments skip nothing and send every dependent leaf" do
      rows = rows(@own, @seeds)

      failed = for %{seed: seed, result: {:error, _}} <- rows, do: seed
      skipped = rows |> Enum.map(&length(&1.expected.skipped)) |> Enum.sum()

      dependents =
        for %{plan: plan, expected: expected} <- rows,
            key <- expected.order,
            dependent?(plan, key),
            do: key

      sent_as_expected =
        for %{seed: seed, plan: plan, expected: expected, calls: calls} <- rows,
            Enum.map(calls, &module_of/1) == expected_modules(plan, expected),
            do: seed

      IO.puts(
        "lane leaves without their value, own payments only: failed #{length(failed)} of " <>
          "#{length(@seeds)}; skipped #{skipped}; lane leaves naming a value of their lane " <>
          "#{length(dependents)}; calls as expected #{length(sent_as_expected)} of " <>
          "#{length(@seeds)}"
      )

      assert failed == []
      assert skipped == 0
      assert dependents != []
      assert length(sent_as_expected) == length(@seeds)
    end

    test "sends no leaf with a value it cannot make concrete" do
      rows = rows(@lanes, @seeds)
      calls = Enum.flat_map(rows, & &1.calls)

      unresolved =
        for {command, assigns} <- calls,
            Expected.placeholders([command, assigns]) != [],
            do: command

      missing = for %{seed: seed, result: result} <- rows, raised_missing?(result), do: seed

      IO.puts(
        "unresolved values: adapter calls #{length(calls)}; calls holding a placeholder " <>
          "#{length(unresolved)}; plans raising on a missing value #{length(missing)} of " <>
          "#{length(@seeds)} #{inspect(missing)}"
      )

      assert calls != []
      assert unresolved == []
      assert missing == []
    end

    test "a skipped leaf predicts nothing, and the lane leaves after it are predicted without it" do
      rows = rows(@lanes, @seeds)

      skipped =
        for %{plan: plan, expected: expected} <- rows,
            key <- expected.skipped,
            do: {key, Map.get(plan.predicted, key, [])}

      kept =
        for %{plan: plan, expected: expected} <- rows,
            key <- expected.order,
            key not in expected.skipped,
            do: Map.fetch!(plan.predicted, key) == Map.fetch!(expected.predicted, key)

      predicting = for {key, [_ | _]} <- skipped, do: key

      IO.puts(
        "skipped leaves in the plan: skipped #{length(skipped)}, predicting events " <>
          "#{length(predicting)}; other lane leaves predicted without them " <>
          "#{Enum.count(kept, & &1)} of #{length(kept)}"
      )

      assert skipped != []
      assert predicting == []
      assert Enum.all?(kept)
    end
  end

  describe "a dependent of a skipped leaf" do
    test "is skipped too: a confirmation of the reversal of a refund the lane did not mint" do
      found =
        for seed <- @chain_seeds,
            plan = Next.plan(Model, seed, @lanes),
            expected = Expected.lanes(Model, plan),
            chains = chains(plan, expected),
            chains != [],
            do: {seed, plan, expected, chains}

      rows =
        for {seed, plan, expected, chains} <- found do
          {result, calls} = replay(plan.journal, %{})
          sent = Enum.map(calls, &module_of/1)
          {seed, result, sent == expected_modules(plan, expected), length(chains)}
        end

      failed = for {seed, {:error, _}, _, _} <- rows, do: seed
      as_expected = for {seed, {:ok, _}, true, _} <- rows, do: seed
      chain_count = rows |> Enum.map(&elem(&1, 3)) |> Enum.sum()

      IO.puts(
        "chains of two skipped leaves: plans #{length(found)} of #{length(@chain_seeds)}, " <>
          "chains #{chain_count}; failed #{length(failed)}; calls without both leaves " <>
          "#{length(as_expected)} of #{length(found)}; seeds #{inspect(Enum.map(found, &elem(&1, 0)))}"
      )

      assert found != []
      assert failed == []
      assert length(as_expected) == length(found)
    end
  end

  describe "a service that books a refund without its id" do
    # Plans in which a lane leaf names a refund its lane books in run order:
    # the value is predicted minted, so a service that leaves it out fails
    # at the refund, as outside the lanes.
    defp booked_and_named(seeds) do
      for seed <- seeds,
          plan = Next.plan(Model, seed, @lanes),
          expected = Expected.lanes(Model, plan),
          Enum.any?(expected.order, fn key ->
            key not in expected.skipped and dependent?(plan, key) and
              match?(%{command: %Reverse{}}, LanePredictions.leaf(plan, key))
          end),
          do: {seed, plan, expected}
    end

    # The first refund in run order whose events are predicted booked.
    defp first_booked(plan, expected) do
      prefix = Enum.map(LanePredictions.lane_leaves(plan, 0), & &1.key)
      lanes = Enum.reject(expected.order, &(&1 in expected.skipped))

      Enum.find(prefix ++ lanes, fn key ->
        match?([%Refunded{}], Map.fetch!(plan.predicted, key))
      end)
    end

    test "fails at the refund the run order predicts booked" do
      plans = booked_and_named(@seeds)

      found =
        for {seed, plan, expected} <- plans,
            key = first_booked(plan, expected),
            {{:error, %Failure{reason: reason}}, _calls} <- [
              replay(plan.journal, %{fault: :omit_refund_id})
            ],
            match?(
              {:events_differ, ^key, [%Refunded{refund: %Placeholder{}}],
               [%Refunded{refund: nil}]},
              reason
            ),
            do: seed

      IO.puts(
        "refund booked without its id: found at the refund #{length(found)} of " <>
          "#{length(plans)}; seeds not found #{inspect(Enum.map(plans, &elem(&1, 0)) -- found)}"
      )

      assert plans != []
      assert length(found) == length(plans)
    end

    test "control: the correct service fails none of the same plans" do
      plans = booked_and_named(@seeds)

      failed =
        for {seed, plan, _expected} <- plans,
            match?({{:error, _}, _calls}, replay(plan.journal, %{})),
            do: seed

      IO.puts(
        "refund booked without its id, control: failed #{length(failed)} of #{length(plans)}"
      )

      assert plans != []
      assert failed == []
    end
  end

  describe "the run report and a replay" do
    defp skipping(seeds) do
      for seed <- seeds,
          plan = Next.plan(Model, seed, @lanes),
          expected = Expected.lanes(Model, plan),
          expected.skipped != [],
          do: {seed, plan, expected}
    end

    defp per_command(plan, expected),
      do:
        expected.skipped
        |> Enum.map(&LanePredictions.leaf(plan, &1).command.__struct__)
        |> Enum.frequencies()

    # Whether a line of `text` names `module` and holds `count` as a number
    # of its own.
    defp counted?(text, module, count) do
      text
      |> String.split("\n")
      |> Enum.any?(&(&1 =~ inspect(module) and &1 =~ ~r/(^|[^0-9])#{count}([^0-9]|$)/))
    end

    test "the report counts the skipped lane leaves per command, as counted here" do
      rows =
        for {seed, plan, expected} <- skipping(@seeds) do
          counts = per_command(plan, expected)

          result =
            Next.run(
              [model: Model, adapter: Adapter, seed: seed, max_plans: 1, shrink: false] ++ @lanes
            )

          shown =
            case result do
              {:ok, %Report{plans: 1} = report} ->
                text = Report.format(report)
                Enum.all?(counts, fn {module, count} -> counted?(text, module, count) end)

              _failed ->
                false
            end

          {seed, counts, match?({:ok, _}, result), shown}
        end

      total = rows |> Enum.flat_map(fn {_, counts, _, _} -> Map.values(counts) end) |> Enum.sum()
      failed = for {seed, _, false, _} <- rows, do: seed
      shown = for {seed, _, _, true} <- rows, do: seed

      IO.puts(
        "report of skipped lane leaves: plans #{length(rows)}, skipped #{total}; failed " <>
          "#{length(failed)}; counts shown #{length(shown)} of #{length(rows)}"
      )

      assert rows != []
      assert failed == []
      assert length(shown) == length(rows)
    end

    test "a replay of the journal skips the same leaves and leaves the journal as it was" do
      rows =
        for {seed, plan, expected} <- skipping(@seeds) do
          saved = Journal.to_binary(plan.journal)

          {run, run_calls} =
            {Next.run(
               [
                 model: Model,
                 adapter: Adapter,
                 config: %{recorder: self()},
                 seed: seed,
                 max_plans: 1,
                 shrink: false
               ] ++ @lanes
             ), calls()}

          {first, first_calls} = replay(saved, %{})

          {second, second_calls} =
            case first do
              {:ok, %{journal: journal}} -> replay(Journal.to_binary(journal), %{})
              failed -> {failed, []}
            end

          kept =
            for {:ok, %{journal: journal}} <- [first, second],
                do: Journal.to_binary(journal) == saved

          same =
            match?({:ok, _}, run) and run_calls == first_calls and first_calls == second_calls and
              Enum.map(first_calls, &module_of/1) == expected_modules(plan, expected)

          {seed, same, kept == [true, true]}
        end

      same = for {seed, true, _} <- rows, do: seed
      kept = for {seed, _, true} <- rows, do: seed

      versions =
        for {_seed, plan, _expected} <- skipping(@seeds),
            do: elem(:erlang.binary_to_term(Journal.to_binary(plan.journal)), 1)

      IO.puts(
        "replay of a plan with skipped leaves: same calls as the run #{length(same)} of " <>
          "#{length(rows)}; journal unchanged after two replays #{length(kept)} of " <>
          "#{length(rows)}; format versions #{inspect(Enum.uniq(versions))}"
      )

      assert rows != []
      assert length(same) == length(rows)
      assert length(kept) == length(rows)
      assert Enum.uniq(versions) == [4]
    end
  end
end
