defmodule PropertyDamage.Next.FailureRunOrderTest do
  # A failed run of a plan with two lanes lists the commands of both lanes
  # in the order PropertyDamage sent them, after the lines that follow the
  # first line and before `Steps`. The list stops at the failing command,
  # which it marks. A command the run skipped, because it uses a value its
  # lane did not create, keeps its place and says it was not sent. A plan
  # with one lane, or with a lane that holds no step, and a failure that no
  # lane command caused, print no list.
  #
  # The order each probe expects comes from what the adapter received (the
  # card service logs its calls; the refund service records them), never
  # from the failure. Each probe runs a saved list of seeds and prints its
  # counts. The services never yield, except in the probe of the line about
  # overlapping commands.
  use ExUnit.Case, async: false

  Code.require_file("check_forms_fixtures.exs", __DIR__)
  Code.require_file("failure_names_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.{CardLanes, LanePredictions, RegisterLanes}
  alias PropertyDamage.Next.Test.CardPayments.{Capture, Model}
  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Fixtures, as: F
  alias PropertyDamage.Next.Test.FailureNames.{FaultAdapter, PayModel, Refunds, SkipAdapter, Text}
  alias PropertyDamage.Next.Test.RegisterLanes.{Read, Write}
  alias PropertyDamage.Next.Test.ReverseRefunds.Expected
  alias PropertyDamage.Next.Test.ReverseRefunds.Model, as: RefundModel

  @moduletag timeout: 900_000

  @seeds Enum.to_list(1..20)
  @refund_seeds Enum.to_list(1..60)
  @refund_opts [lanes: 2, lane_steps: 4, yields: 1, max_steps: 3]
  @big_opts [lanes: 2, lane_steps: 40, yields: 1, max_steps: 3]
  @wallet_opts [max_steps: 2, lanes: 2, lane_steps: 3]

  # A payment service that refuses a capture unless its authorization is
  # the one it minted last, run in two lanes.
  @stale [
    model: Model,
    adapter: CardLanes.Adapter,
    config: %{fault: :stale_capture, log: nil},
    max_plans: 200,
    max_shrink_runs: 1_000,
    lanes: 2,
    lane_steps: 3,
    yields: 1,
    max_steps: 4
  ]

  @not_sent "  (not sent: it uses a value that an earlier command of its lane did not create)"

  defp leaf(%Failure{} = failure), do: Text.leaf(failure)

  defp stale(seed, opts) do
    config = %{fault: :stale_capture, log: self()}
    Next.run(Keyword.merge(@stale, [seed: seed, config: config] ++ opts))
  end

  defp lane_of({lane, _slot}) when is_integer(lane), do: lane
  defp lane_of({node, _position}), do: lane_of(node)

  # --- The card service's log against the list

  # What the list says about the execution `log` of `failure`'s plan, as
  # facts. `calls` are the service's calls in order.
  defp card_facts(%Failure{plan: plan} = failure, log) do
    calls = CardLanes.calls(log)

    steps = CardLanes.lane(plan, 1) ++ CardLanes.lane(plan, 2)

    index =
      for step <- steps, leaf <- CardLanes.leaves(step), into: %{} do
        {inspect(leaf.key), {lane_of(step.key), step.key}}
      end

    prefix =
      for step <- CardLanes.lane(plan, 0), _leaf <- CardLanes.leaves(step), do: {0, step.key}

    case Text.block(Failure.format(failure)) do
      nil ->
        %{block: false}

      block ->
        entries = Text.entries(block)
        known = Enum.all?(entries, fn {_lane, key, _short, _tail} -> Map.has_key?(index, key) end)

        derived =
          if known,
            do: for({_lane, key, _short, _tail} <- entries, do: Map.fetch!(index, key)),
            else: []

        lanes_ok =
          known and
            Enum.all?(entries, fn {lane, key, _short, _tail} ->
              lane == elem(Map.fetch!(index, key), 0)
            end)

        {:ok, kept} = CardLanes.attributions(plan, calls)
        sent = Enum.drop(calls, length(prefix))
        {last_lane, last_key, _short, last_tail} = List.last(entries) || {nil, nil, nil, nil}

        %{
          block: true,
          known: known,
          # The list is one of the interleavings the received calls fit
          # (module and every plain field of each command match).
          in_order: lanes_ok and (prefix ++ derived) in kept,
          shorts:
            length(sent) == length(entries) and
              Enum.all?(Enum.zip(sent, entries), fn {{command, _answer}, {_, _, short, _}} ->
                Text.short(command) == short
              end),
          marked:
            last_tail == Text.marker() and last_lane in [1, 2] and
              last_key == inspect(leaf(failure)) and
              Enum.all?(Enum.drop(entries, -1), fn {_, _, _, tail} -> tail == "" end),
          failing_capture:
            match?({%Capture{}, {:error, _}}, List.last(calls)) and
              match?({%Capture{}, _}, Enum.at(sent, length(entries) - 1)),
          inside: derived != [] and CardLanes.inside?(prefix ++ derived)
        }
    end
  end

  defp tally(rows, key), do: Enum.count(rows, &(Map.get(&1, key) == true))

  describe "a two-lane plan that fails at a lane command" do
    test "lists the lane commands in the order the service received them, 20 of 20" do
      rows =
        for seed <- @seeds do
          CardLanes.executions()
          assert {:error, %Failure{} = failure} = stale(seed, shrink: false)
          log = List.last(CardLanes.executions())
          card_facts(failure, log)
        end

      IO.puts(
        "run order, stale capture: list printed #{tally(rows, :block)} of #{length(rows)}; " <>
          "in the order received #{tally(rows, :in_order)} of #{length(rows)}; " <>
          "short names as received #{tally(rows, :shorts)} of #{length(rows)}; " <>
          "a command of one lane between two commands of one step of the other " <>
          "#{tally(rows, :inside)} of #{length(rows)}"
      )

      assert tally(rows, :block) == length(rows)
      assert tally(rows, :in_order) == length(rows)
      assert tally(rows, :shorts) == length(rows)
      assert tally(rows, :inside) > 0
    end

    test "marks the failing command, the one the service answered with the error, 20 of 20" do
      rows =
        for seed <- @seeds do
          CardLanes.executions()
          assert {:error, %Failure{} = failure} = stale(seed, shrink: false)
          log = List.last(CardLanes.executions())
          card_facts(failure, log)
        end

      IO.puts(
        "run order, marked line: marked the failing command #{tally(rows, :marked)} of " <>
          "#{length(rows)}; the last call a capture #{tally(rows, :failing_capture)} of " <>
          "#{length(rows)}"
      )

      assert tally(rows, :marked) == length(rows)
      assert tally(rows, :failing_capture) == length(rows)
    end

    test "after the shrink, the list is the order a replay of the shrunk journal sends them" do
      rows =
        for seed <- @seeds do
          CardLanes.executions()
          assert {:error, %Failure{} = failure} = stale(seed, [])

          CardLanes.executions()

          assert {:error, %Failure{}} =
                   Next.replay(failure.journal,
                     model: Model,
                     adapter: CardLanes.Adapter,
                     config: %{fault: :stale_capture, log: self()}
                   )

          assert [log] = CardLanes.executions()
          {failure, card_facts(failure, log)}
        end

      facts = Enum.map(rows, &elem(&1, 1))
      shrunk = Enum.count(rows, fn {failure, _facts} -> failure.shrink_runs > 0 end)

      IO.puts(
        "run order, shrunk: shrunk #{shrunk} of #{length(rows)}; list printed " <>
          "#{tally(facts, :block)} of #{length(rows)}; in the order a replay sent them " <>
          "#{tally(facts, :in_order)} of #{length(rows)}; marked #{tally(facts, :marked)} of " <>
          "#{length(rows)}"
      )

      assert shrunk > 0
      assert tally(facts, :block) == length(rows)
      assert tally(facts, :in_order) == length(rows)
      assert tally(facts, :marked) == length(rows)
    end

    test "control: the correct service fails no two-lane plan" do
      failed =
        for seed <- @seeds,
            match?(
              {:error, _},
              Next.run(Keyword.merge(@stale, seed: seed, config: %{}, shrink: false))
            ),
            do: seed

      IO.puts("run order, correct card service: failed #{length(failed)} of #{length(@seeds)}")
      assert failed == []
    end
  end

  # --- A model built to skip

  # The lines the list should hold for the lane commands of `plan` up to
  # `failing`, one per command in run order.
  defp expected_lines(plan, expected, failing) do
    keys = Enum.take(expected.order, Enum.find_index(expected.order, &(&1 == failing)) + 1)

    lines =
      for key <- keys do
        command = LanePredictions.leaf(plan, key).command

        "  lane #{lane_of(key)} #{inspect(key)} #{Text.short(command)}" <>
          cond do
            key == failing -> Text.marker()
            key in expected.skipped -> @not_sent
            true -> ""
          end
      end

    {keys, lines}
  end

  defp truncated(lines) when length(lines) > 50 do
    ["  ... #{length(lines) - 21} earlier commands left out" | Enum.take(lines, -21)]
  end

  defp truncated(lines), do: lines

  defp refund_rows(seeds, opts) do
    for seed <- seeds do
      {plan, result, received} = Refunds.run(seed, opts)
      expected = Expected.lanes(RefundModel, plan)
      failing = List.last(Refunds.sent(plan))
      {seed, plan, expected, failing, result, received}
    end
  end

  # Whether the commands the service received, in order, are the commands
  # of the keys `sent`, matched by module and every plain field.
  defp received_as?(plan, sent, received) do
    length(sent) == length(received) and
      Enum.all?(Enum.zip(sent, received), fn {key, {command, _assigns}} ->
        CardLanes.matches?(LanePredictions.leaf(plan, key).command, command)
      end)
  end

  describe "a two-lane plan with commands the run order skips" do
    test "lists every skipped command before the failing one, with the suffix, and the service never received it" do
      rows = refund_rows(@refund_seeds, @refund_opts)

      checked =
        for {seed, plan, expected, failing, {:error, %Failure{} = failure}, received} <- rows do
          block = Text.block(Failure.format(failure))
          {keys, lines} = expected_lines(plan, expected, failing)
          skipped = Enum.filter(keys, &(&1 in expected.skipped))

          %{
            seed: seed,
            skipped: length(skipped),
            listed: block == lines,
            suffixed:
              block != nil and
                Enum.count(block, &String.ends_with?(&1, @not_sent)) == length(skipped),
            not_received: received_as?(plan, Refunds.sent(plan), received)
          }
        end

      skipping = Enum.filter(checked, &(&1.skipped > 0))
      total = skipping |> Enum.map(& &1.skipped) |> Enum.sum()

      IO.puts(
        "run order, skipped commands: plans #{length(checked)} of #{length(rows)} failed; " <>
          "plans with a skipped command before the failing one #{length(skipping)}, " <>
          "#{total} such commands; list as expected #{Enum.count(checked, & &1.listed)} of " <>
          "#{length(checked)}; suffixed #{Enum.count(skipping, & &1.suffixed)} of " <>
          "#{length(skipping)}; never received #{Enum.count(checked, & &1.not_received)} of " <>
          "#{length(checked)}"
      )

      assert length(checked) == length(rows)
      assert skipping != []
      assert Enum.all?(checked, & &1.listed)
      assert Enum.all?(skipping, & &1.suffixed)
      assert Enum.all?(checked, & &1.not_received)
    end

    test "a command that is sent carries no suffix, and the failing one is marked" do
      rows = refund_rows(@refund_seeds, @refund_opts)

      sent_lines =
        for {_seed, _plan, _expected, _failing, {:error, %Failure{} = failure}, _received} <-
              rows,
            block = Text.block(Failure.format(failure)),
            line <- Enum.drop(block, -1),
            not String.ends_with?(line, @not_sent),
            do: line

      marked =
        for {_seed, _plan, _expected, failing, {:error, %Failure{} = failure}, _received} <-
              rows,
            block = Text.block(Failure.format(failure)),
            do: List.last(block) =~ "#{inspect(failing)} " and List.last(block) =~ Text.marker()

      IO.puts(
        "run order, sent commands: lines of sent commands #{length(sent_lines)}, all plain " <>
          "#{Enum.all?(sent_lines, &(not String.contains?(&1, "not sent") and not String.contains?(&1, "<-")))}; " <>
          "marked #{Enum.count(marked, & &1)} of #{length(rows)}"
      )

      assert sent_lines != []
      assert Enum.all?(sent_lines, &(not String.contains?(&1, "not sent")))
      assert length(marked) == length(rows) and Enum.all?(marked)
    end
  end

  describe "a plan that sends many lane commands before it fails" do
    test "leaves out the earliest commands, and says how many, then lists 21 lines" do
      rows = refund_rows(Enum.to_list(1..5), @big_opts)

      checked =
        for {seed, plan, expected, failing, {:error, %Failure{} = failure}, _received} <- rows do
          {_keys, lines} = expected_lines(plan, expected, failing)
          block = Text.block(Failure.format(failure))
          %{seed: seed, before: length(lines), listed: block == truncated(lines), block: block}
        end

      IO.puts(
        "run order, bound: lines before the cut #{Enum.map_join(checked, ",", & &1.before)}; " <>
          "printed #{inspect(Enum.map(checked, &(&1.block && length(&1.block))))}; " <>
          "as expected #{Enum.count(checked, & &1.listed)} of #{length(checked)}"
      )

      assert length(checked) == 5
      assert Enum.all?(checked, &(&1.before > 50))
      assert Enum.all?(checked, & &1.listed)

      for %{block: block} <- checked do
        assert length(block) == 22
        assert hd(block) =~ ~r/^  \.\.\. \d+ earlier commands left out$/
      end
    end

    test "control: a plan that sends 50 lane commands or fewer lists them all" do
      rows = refund_rows(@refund_seeds, @refund_opts)

      checked =
        for {_seed, plan, expected, failing, {:error, %Failure{} = failure}, _received} <- rows do
          {_keys, lines} = expected_lines(plan, expected, failing)
          {length(lines), Text.block(Failure.format(failure)) == lines}
        end

      IO.puts(
        "run order, short plans: plans #{length(checked)}, longest list " <>
          "#{checked |> Enum.map(&elem(&1, 0)) |> Enum.max()}; listed in full " <>
          "#{Enum.count(checked, &elem(&1, 1))} of #{length(checked)}"
      )

      assert Enum.all?(checked, fn {size, listed} -> size <= 50 and listed end)
    end
  end

  # --- A failure that no lane command caused

  describe "a failure at teardown of a two-lane plan" do
    setup do
      T.start_log()
      :ok
    end

    test "lists every lane command, and marks none" do
      rows =
        for seed <- @seeds do
          T.clear_log()
          plan = Next.plan(F.LaneModel, seed, @wallet_opts)

          assert {:error, %Failure{step: :teardown} = failure} =
                   T.run(F.LaneModel, seed, %{lose: true}, @wallet_opts)

          [execution] = T.executions()
          sent = for {:execute, module} <- execution, do: module
          prefix = length(LanePredictions.lane_leaves(plan, 0))
          block = Text.block(Failure.format(failure))
          order = LanePredictions.first_points(plan)

          expected =
            for key <- order do
              command = LanePredictions.leaf(plan, key).command
              "  lane #{lane_of(key)} #{inspect(key)} #{Text.short(command)}"
            end

          %{
            two_lanes: plan.schedule != %{},
            block: block,
            listed: block == expected,
            as_sent:
              block != nil and
                Enum.map(Text.entries(block), &elem(&1, 2)) ==
                  sent |> Enum.drop(prefix) |> Enum.map(&(&1 |> Module.split() |> List.last())),
            unmarked: block != nil and not Enum.any?(block, &String.contains?(&1, "<-"))
          }
        end

      two = Enum.filter(rows, & &1.two_lanes)
      one = Enum.reject(rows, & &1.two_lanes)

      IO.puts(
        "run order, teardown: plans with commands in both lanes #{length(two)} of " <>
          "#{length(rows)}; every command listed #{Enum.count(two, & &1.listed)} of " <>
          "#{length(two)}; in the order sent #{Enum.count(two, & &1.as_sent)} of " <>
          "#{length(two)}; none marked #{Enum.count(two, & &1.unmarked)} of #{length(two)}; " <>
          "other plans with a list #{Enum.count(one, &(&1.block != nil))} of #{length(one)}"
      )

      assert two != []
      assert Enum.all?(two, & &1.listed)
      assert Enum.all?(two, & &1.as_sent)
      assert Enum.all?(two, & &1.unmarked)
      assert Enum.all?(one, &(&1.block == nil))
    end
  end

  describe "a failure that no lane command caused, or a plan without two busy lanes" do
    setup do
      T.start_log()
      :ok
    end

    test "a failure at startup, at setup or at a prefix command prints no list" do
      startup =
        for seed <- @seeds do
          assert {:error, %Failure{step: :startup} = failure} =
                   T.run(F.LaneModel, seed, %{schema: 1}, @wallet_opts)

          {failure.plan.schedule != %{}, Text.block(Failure.format(failure))}
        end

      assert {:error, %Failure{step: nil} = setup_failure} =
               T.run(F.LaneModel, 1, %{setup: :fail}, @wallet_opts)

      prefix =
        for seed <- @seeds do
          assert {:error, %Failure{step: {0, _}} = failure} =
                   Next.run(
                     [
                       model: RefundModel,
                       adapter: SkipAdapter,
                       config: %{fail_at: 1},
                       seed: seed,
                       max_plans: 1,
                       shrink: false
                     ] ++ @refund_opts
                   )

          {failure.plan.schedule != %{}, Text.block(Failure.format(failure))}
        end

      two_lanes = Enum.count(startup ++ prefix, &elem(&1, 0))
      listed = Enum.count(startup ++ prefix, &(elem(&1, 1) != nil))

      IO.puts(
        "run order, no list: failures #{length(startup) + length(prefix) + 1} (startup, " <>
          "setup, prefix), of plans with both lanes busy #{two_lanes}; with a list " <>
          "#{listed + if(Text.block(Failure.format(setup_failure)), do: 1, else: 0)}"
      )

      assert two_lanes > 0
      assert listed == 0
      assert Text.block(Failure.format(setup_failure)) == nil
    end

    test "control: a plan with one lane prints the lines it printed before" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{} = failure} =
                   Next.run(
                     model: PayModel,
                     adapter: FaultAdapter,
                     config: %{fault: :declined_capture},
                     seed: seed,
                     max_steps: 12,
                     max_plans: 1,
                     shrink: false
                   )

          steps =
            Enum.flat_map(failure.plan.steps, fn step ->
              leaves =
                Enum.map(step.leaves || [], &"    #{inspect(&1.key)} #{inspect(&1.command)}")

              ["  #{inspect(step.key)} #{inspect(step.command)}" | leaves]
            end)

          after_first = failure |> Failure.format() |> Text.lines() |> tl()

          {after_first == ["Steps"] ++ steps ++ ["Shrink runs: 0"],
           Text.block(Failure.format(failure))}
        end

      IO.puts(
        "run order, one lane: lines after the first as before " <>
          "#{Enum.count(rows, &elem(&1, 0))} of #{length(rows)}; with a list " <>
          "#{Enum.count(rows, &(elem(&1, 1) != nil))}"
      )

      assert Enum.all?(rows, &elem(&1, 0))
      assert Enum.all?(rows, &(elem(&1, 1) == nil))
    end

    test "control: a plan whose lanes hold no step prints no list" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{} = failure} =
                   Next.run(
                     model: PayModel,
                     adapter: FaultAdapter,
                     config: %{fault: :declined_capture},
                     seed: seed,
                     max_steps: 12,
                     max_plans: 1,
                     shrink: false,
                     lanes: 2,
                     lane_steps: 0
                   )

          {failure.plan.schedule == %{}, Text.block(Failure.format(failure))}
        end

      IO.puts(
        "run order, empty lanes: plans without a schedule #{Enum.count(rows, &elem(&1, 0))} of " <>
          "#{length(rows)}; with a list #{Enum.count(rows, &(elem(&1, 1) != nil))}"
      )

      assert Enum.all?(rows, &elem(&1, 0))
      assert Enum.all?(rows, &(elem(&1, 1) == nil))
    end
  end

  # --- Overlapping commands

  describe "lane commands that overlapped" do
    @register_opts [lanes: 2, lane_steps: 3, yields: 2, max_steps: 0]
    @yielding %{Write => 2}

    defp one_write_each(seed) do
      RegisterLanes.script(
        RegisterLanes.Model,
        seed,
        @register_opts,
        %{1 => [Write, Read], 2 => [Write, Read]},
        %{1 => [0, 3, 3], 2 => [3, 3, 3]}
      )
    end

    defp one_write_over_two(seed) do
      RegisterLanes.script(
        RegisterLanes.Model,
        seed,
        @register_opts,
        %{1 => [Write, Read], 2 => [Write, Write, Read]},
        %{1 => [0, 3, 6], 2 => [6, 6, 6]}
      )
    end

    defp impossible_read(plan) do
      RegisterLanes.executions()

      result =
        Next.replay(plan.journal,
          model: RegisterLanes.Model,
          adapter: RegisterLanes.Adapter,
          config: %{yields: @yielding, log: self(), effect: :answer, fault: :impossible_read}
        )

      RegisterLanes.executions()
      result
    end

    defp overlapped(build, count) do
      line =
        "These commands overlapped, so #{count} orders of them could have explained the " <>
          "real events; the list shows the order PropertyDamage sent them in. A command " <>
          "whose call began while the failing command was still running may be missing " <>
          "from the list."

      for seed <- @seeds do
        plan = build.(seed)
        assert {:error, %Failure{orders: %{count: ^count}} = failure} = impossible_read(plan)
        lines = failure |> Failure.format() |> Text.lines()
        at = Enum.find_index(lines, &(&1 == Text.header()))
        order = LanePredictions.first_points(failure.plan)
        failing = failure.step

        listed =
          for key <- Enum.take(order, Enum.find_index(order, &(&1 == failing)) + 1),
              do: {lane_of(key), inspect(key)}

        shown =
          if at do
            lines
            |> Enum.drop(at + 1)
            |> Enum.take_while(&(&1 != "Steps"))
            |> Enum.filter(&String.starts_with?(&1, "  lane "))
            |> Text.entries()
            |> Enum.map(fn {lane, key, _short, _tail} -> {lane, key} end)
          end

        %{
          header: at != nil,
          line_after_header: at != nil and Enum.at(lines, at + 1) == line,
          listed: shown == listed
        }
      end
    end

    test "a line after the header says how many orders could have explained the events, 2 orders" do
      rows = overlapped(&one_write_each/1, 2)

      IO.puts(
        "run order, overlap, 2 orders: header #{Enum.count(rows, & &1.header)} of " <>
          "#{length(rows)}; the line after it #{Enum.count(rows, & &1.line_after_header)} of " <>
          "#{length(rows)}; commands as the schedule gives them " <>
          "#{Enum.count(rows, & &1.listed)} of #{length(rows)}"
      )

      assert Enum.all?(rows, & &1.header)
      assert Enum.all?(rows, & &1.line_after_header)
      assert Enum.all?(rows, & &1.listed)
    end

    test "the same, 3 orders" do
      rows = overlapped(&one_write_over_two/1, 3)

      IO.puts(
        "run order, overlap, 3 orders: header #{Enum.count(rows, & &1.header)} of " <>
          "#{length(rows)}; the line after it #{Enum.count(rows, & &1.line_after_header)} of " <>
          "#{length(rows)}; commands as the schedule gives them " <>
          "#{Enum.count(rows, & &1.listed)} of #{length(rows)}"
      )

      assert Enum.all?(rows, & &1.header)
      assert Enum.all?(rows, & &1.line_after_header)
      assert Enum.all?(rows, & &1.listed)
    end
  end
end
