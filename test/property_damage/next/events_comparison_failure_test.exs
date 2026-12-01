defmodule PropertyDamage.Next.EventsComparisonFailureTest do
  # What a difference between predicted and real events leaves behind: a
  # journal that replays to the same failure when the option is given again,
  # a failure text that lists each leaf of each expanded step and names the
  # leaf, the predicted and the real events, and a shrink that ends.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal}
  alias PropertyDamage.Next.Test.CardPayments.{Adapter, Capture, Model}

  @moduletag timeout: 300_000

  # The option and the failure reason, as this file names them.
  @option :compare_events
  @differ :events_differ

  @config %{fault: :repeated_capture}

  defp run(seed, opts) do
    [
      model: Model,
      adapter: Adapter,
      config: @config,
      seed: seed,
      max_steps: 12,
      max_plans: 200,
      shrink: false
    ]
    |> Keyword.merge([{@option, true} | opts])
    |> Next.run()
  end

  defp leaves(%{leaves: nil} = step),
    do: [%{key: step.key, command: step.command, assigns: step.assigns}]

  defp leaves(%{leaves: leaves}), do: leaves

  defp leaf(plan, key),
    do: plan.steps |> Enum.flat_map(&leaves/1) |> Enum.find(&(&1.key == key))

  describe "replay" do
    test "the journal of a difference replays with the option to the same step, tag and leaf" do
      for seed <- 1..5 do
        assert {:error, %Failure{} = failure} = run(seed, [])
        assert {@differ, leaf_key, _predicted, _real} = failure.reason

        for journal <- [failure.journal, Journal.to_binary(failure.journal)] do
          replay = [model: Model, adapter: Adapter, config: @config]

          assert {:error, %Failure{} = again} = Next.replay(journal, [{@option, true} | replay])
          assert again.step == failure.step
          assert {@differ, ^leaf_key, _predicted, _real} = again.reason

          assert {:ok, %{plans: 1}} = Next.replay(journal, replay)
        end
      end
    end
  end

  describe "the failure text" do
    test "lists each leaf of each expanded step below the step and names the difference" do
      assert {:error, %Failure{} = failure} = run(1, [])
      assert {@differ, leaf_key, predicted, real} = failure.reason
      assert %Capture{} = leaf(failure.plan, leaf_key).command

      text = Failure.format(failure)
      [reason_line | lines] = String.split(text, "\n")

      assert reason_line =~ inspect(failure.step)
      assert reason_line =~ inspect(leaf_key)
      assert reason_line =~ inspect(predicted)
      assert reason_line =~ inspect(real)

      expanded = Enum.filter(failure.plan.steps, &(&1.leaves != nil))
      assert expanded != []

      for step <- expanded do
        at = Enum.find_index(lines, &String.starts_with?(&1, "  #{inspect(step.key)} "))
        assert at != nil, "no line for step #{inspect(step.key)}"

        step.leaves
        |> Enum.with_index(at + 1)
        |> Enum.each(fn {leaf, index} ->
          line = Enum.at(lines, index)
          assert indent(line) > 2, "the leaf #{inspect(leaf.key)} is not below its step"
          assert line =~ inspect(leaf.key)
          assert line =~ inspect(leaf.command.__struct__)
        end)
      end
    end
  end

  defp indent(line), do: String.length(line) - String.length(String.trim_leading(line))

  describe "shrink" do
    @tag timeout: 120_000
    test "a failing plan with alternatives shrinks to a failure and the shrink ends" do
      for seed <- 1..3 do
        assert {:error, %Failure{} = failure} = run(seed, shrink: true, max_shrink_runs: 40)
        assert failure.shrink_ended in [:done, :cap]

        IO.puts(
          "shrink of seed #{seed}: #{failure.shrink_runs} runs, ended #{failure.shrink_ended}, " <>
            "#{length(failure.original.plan.steps)} steps to #{length(failure.plan.steps)}, " <>
            "reason tag #{inspect(elem(failure.reason, 0))}"
        )
      end
    end
  end
end
