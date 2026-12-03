defmodule PropertyDamage.Next.FailureFirstLineTest do
  # The first line of a failure's text names the command that was sent when
  # the run failed, when that command is a leaf of a step with leaves and
  # not the step itself: `Failed at leaf <leaf key> of step <step key>
  # (<command>): <reason>`, `<command>` being the last segment of the
  # command's module name. A failure at a step that is one command, or at a
  # step that sent its drawn command as its one leaf, names the step and the
  # command: `Failed at step <step key> (<command>): <reason>`. A failure
  # with no command keeps its line: the startup and teardown lines.
  #
  # The leaf key each probe expects is worked out here from the plan, never
  # read off the failure. Each probe runs a saved list of seeds and prints
  # its counts.
  use ExUnit.Case, async: false

  Code.require_file("check_forms_fixtures.exs", __DIR__)
  Code.require_file("failure_names_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.CardLanes
  alias PropertyDamage.Next.Test.CardPayments.{Capture, Model}
  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Fixtures, as: F
  alias PropertyDamage.Next.Test.FailureNames.{CheckedPayModel, FaultAdapter, PayModel}

  @moduletag timeout: 900_000

  @seeds Enum.to_list(1..20)

  @stale [
    model: Model,
    adapter: CardLanes.Adapter,
    config: %{fault: :stale_capture},
    max_plans: 200,
    max_shrink_runs: 1_000,
    lanes: 2,
    lane_steps: 3,
    yields: 1,
    max_steps: 4
  ]

  defp pay(model, seed, fault, opts) do
    [
      model: model,
      adapter: FaultAdapter,
      config: %{fault: fault},
      seed: seed,
      max_steps: 12,
      max_plans: 1
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp first_line(failure), do: failure |> Next.Failure.format() |> String.split("\n") |> hd()

  # The key of the second leaf of the failing step.
  defp second_leaf_key(%Failure{step: step}), do: {step, 1}

  # `fun` over each seed's failure, as a list of `{expected, actual}` lines.
  defp lines(model, fault, opts, expected) do
    for seed <- @seeds do
      assert {:error, %Failure{} = failure} = pay(model, seed, fault, opts)
      {expected.(failure), first_line(failure)}
    end
  end

  defp matching(rows), do: Enum.count(rows, fn {expected, actual} -> expected == actual end)

  defp leaf_line(failure, short) do
    "Failed at leaf #{inspect(second_leaf_key(failure))} of step #{inspect(failure.step)} " <>
      "(#{short}): #{inspect(failure.reason)}"
  end

  describe "a failure at a leaf that is not its step" do
    test "names the leaf, its step and the command, for an adapter error" do
      rows = lines(PayModel, :declined_capture, [shrink: false], &leaf_line(&1, "Capture"))

      IO.puts(
        "first line, adapter error at a leaf: as expected #{matching(rows)} of #{length(rows)}"
      )

      assert matching(rows) == length(rows)
    end

    test "names the leaf of the shrunk plan, for an adapter error" do
      rows = lines(PayModel, :declined_capture, [], &leaf_line(&1, "Capture"))

      IO.puts("first line, shrunk: as expected #{matching(rows)} of #{length(rows)}")
      assert matching(rows) == length(rows)
    end

    test "names the leaf, its step and the command, for a failing check" do
      rows = lines(CheckedPayModel, nil, [shrink: false], &leaf_line(&1, "Capture"))

      reasons =
        for seed <- @seeds do
          {:error, %Failure{reason: reason}} = pay(CheckedPayModel, seed, nil, shrink: false)
          reason
        end

      checks = Enum.count(reasons, &match?({:check, :no_capture, "a capture was sent"}, &1))

      IO.puts(
        "first line, check at a leaf: failing checks #{checks} of #{length(rows)}; " <>
          "as expected #{matching(rows)} of #{length(rows)}"
      )

      assert checks == length(rows)
      assert matching(rows) == length(rows)
    end

    test "names the leaf, its step and the command, for events that differ" do
      rows = lines(PayModel, :wrong_amount, [shrink: false], &leaf_line(&1, "Capture"))

      differing =
        for seed <- @seeds do
          {:error, %Failure{reason: reason}} = pay(PayModel, seed, :wrong_amount, shrink: false)
          reason
        end

      differ = Enum.count(differing, &match?({:events_differ, {_step, 1}, _, _}, &1))

      IO.puts(
        "first line, events differ at a leaf: differing events #{differ} of #{length(rows)}; " <>
          "as expected #{matching(rows)} of #{length(rows)}"
      )

      assert differ == length(rows)
      assert matching(rows) == length(rows)
    end

    test "names the leaf inside a lane" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{} = failure} =
                   Next.run(Keyword.merge(@stale, seed: seed, shrink: false))

          step = Enum.find(failure.plan.steps, &(&1.key == failure.step))
          capture = Enum.find(CardLanes.leaves(step), &match?(%Capture{}, &1.command))

          {"Failed at leaf #{inspect(capture.key)} of step #{inspect(failure.step)} (Capture): " <>
             inspect(failure.reason), first_line(failure)}
        end

      IO.puts("first line, lanes: as expected #{matching(rows)} of #{length(rows)}")
      assert matching(rows) == length(rows)
    end
  end

  describe "any other failure" do
    test "a step that is one command names the step and the command" do
      rows =
        lines(PayModel, :declined_refund, [shrink: false], fn failure ->
          "Failed at step #{inspect(failure.step)} (Refund): {:adapter_error, :refund_declined}"
        end)

      IO.puts("first line, one command: as expected #{matching(rows)} of #{length(rows)}")
      assert matching(rows) == length(rows)
    end

    test "a payment sent as itself names the step and the command, though its step has leaves" do
      rows =
        lines(PayModel, :declined_pay, [shrink: false], fn failure ->
          "Failed at step #{inspect(failure.step)} (Pay): {:adapter_error, :pay_declined}"
        end)

      IO.puts("first line, parent leaf: as expected #{matching(rows)} of #{length(rows)}")
      assert matching(rows) == length(rows)
    end

    test "startup and teardown keep their lines" do
      startup =
        for seed <- @seeds do
          assert {:error, %Failure{step: :startup} = failure} =
                   T.run(F.StartupModel, seed, %{schema: 1})

          {"Failed at startup, before the first step: #{inspect(failure.reason)}",
           first_line(failure)}
        end

      teardown =
        for seed <- @seeds do
          assert {:error, %Failure{step: :teardown} = failure} =
                   T.run(F.TeardownModel, seed, %{lose: true})

          {"Failed at teardown, after the last step: #{inspect(failure.reason)}",
           first_line(failure)}
        end

      IO.puts(
        "first line, lifecycle: startup as before #{matching(startup)} of #{length(startup)}; " <>
          "teardown as before #{matching(teardown)} of #{length(teardown)}"
      )

      assert matching(startup) == length(startup)
      assert matching(teardown) == length(teardown)
    end
  end
end
