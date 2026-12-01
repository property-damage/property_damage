defmodule PropertyDamage.Next.EventsComparisonAcceptanceTest do
  # The comparison of predicted and real events finds faults that the card
  # payment model holds no check for, and flags nothing on the correct
  # service. Each test runs a fixed list of seeds, prints how many found the
  # fault and how many plans exercised what the fault needs, and asserts the
  # floor; each also runs a control that shows the count can come out the
  # other way.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Placeholder}

  alias PropertyDamage.Next.Test.CardPayments.{
    Adapter,
    Authorize,
    Capture,
    Captured,
    Model,
    Paid
  }

  @moduletag timeout: 600_000

  # The option and the failure reason, as this file names them.
  @option :compare_events
  @differ :events_differ

  defp run(seed, fault, compare, opts \\ []) do
    [
      model: Model,
      adapter: Adapter,
      config: %{fault: fault},
      seed: seed,
      max_steps: 12,
      max_plans: 200,
      shrink: false
    ]
    |> Keyword.merge([{@option, compare} | opts])
    |> Next.run()
  end

  defp leaves(%{leaves: nil} = step),
    do: [%{key: step.key, command: step.command, assigns: step.assigns}]

  defp leaves(%{leaves: leaves}), do: leaves

  defp plan_leaves(plan), do: Enum.flat_map(plan.steps, &leaves/1)

  defp leaf(plan, key), do: plan |> plan_leaves() |> Enum.find(&(&1.key == key))

  defp step(plan, key), do: Enum.find(plan.steps, &(&1.key == key))

  defp count(leaves, module), do: Enum.count(leaves, &is_struct(&1.command, module))

  # The capture leaf a difference names, or nil for any other failure.
  defp capture_difference({:error, %Failure{reason: {@differ, key, predicted, real}} = failure}) do
    case leaf(failure.plan, key) do
      %{command: %Capture{}} -> {failure, predicted, real}
      _other -> nil
    end
  end

  defp capture_difference(_result), do: nil

  describe "a service that captures a repeated capture again, with no check in the model" do
    test "the comparison finds it on every seed, and finds nothing with the option off" do
      seeds = Enum.to_list(1..20)

      found =
        for seed <- seeds,
            {failure, predicted, real} <- [capture_difference(run(seed, :repeated_capture, true))] do
          assert predicted == []
          assert [%Captured{}, %Paid{}] = real
          IO.puts("repeated capture, seed #{seed}: found at plan #{failure.plan_number}")
          failure
        end

      twice =
        Enum.count(found, fn failure ->
          failure.plan |> step(failure.step) |> leaves() |> count(Capture) >= 2
        end)

      IO.puts(
        "repeated capture, option on: found #{length(found)} of #{length(seeds)}; " <>
          "failing steps that sent a capture twice: #{twice}"
      )

      assert length(found) == 20

      control = Enum.to_list(1..3)
      off = for seed <- control, do: run(seed, :repeated_capture, false)
      missed = Enum.count(off, &match?({:ok, _report}, &1))

      IO.puts(
        "repeated capture, option off: found #{length(control) - missed} of #{length(control)}"
      )

      assert missed == 3
    end
  end

  describe "a service that books a capture against the previous authorization" do
    test "the strict rule finds it on every seed through the authorization field" do
      seeds = Enum.to_list(1..20)

      found =
        for seed <- seeds,
            {failure, predicted, real} <- [
              capture_difference(run(seed, :previous_authorization, true))
            ] do
          assert [%Captured{authorization: %Placeholder{}} = expected, %Paid{amount: amount}] =
                   predicted

          assert [%Captured{authorization: booked} = captured, %Paid{amount: ^amount}] = real
          assert is_binary(booked)
          assert Map.delete(captured, :authorization) == Map.delete(expected, :authorization)
          IO.puts("previous authorization, seed #{seed}: found at plan #{failure.plan_number}")
          failure
        end

      authorized_twice = Enum.count(found, &(&1.plan |> plan_leaves() |> count(Authorize) >= 2))

      IO.puts(
        "previous authorization, option on: found #{length(found)} of #{length(seeds)}; " <>
          "failing plans with two authorizations or more: #{authorized_twice}"
      )

      assert length(found) == 20

      off = for seed <- seeds, do: run(seed, :previous_authorization, false)
      missed = Enum.count(off, &match?({:ok, _report}, &1))

      IO.puts(
        "previous authorization, option off: found #{length(seeds) - missed} of #{length(seeds)}"
      )

      assert missed == 20
    end
  end

  describe "the correct service" do
    test "no plan of seeds 1..60 fails with the option on" do
      seeds = Enum.to_list(1..60)
      results = for seed <- seeds, do: {seed, run(seed, nil, true, max_plans: 1)}
      failed = for {seed, {:error, failure}} <- results, do: {seed, failure.step, failure.reason}
      plans = for seed <- seeds, do: Next.plan(Model, seed, max_steps: 12)

      expanded =
        Enum.count(plans, fn plan -> Enum.any?(plan.steps, &match?([_, _ | _], leaves(&1))) end)

      strict = Enum.count(plans, &names_another_leaf?/1)

      IO.puts(
        "correct service, option on: failed #{length(failed)} of #{length(seeds)}; " <>
          "plans with a step of more than one leaf: #{expanded}; " <>
          "plans whose predictions hold a placeholder of another leaf: #{strict}"
      )

      assert failed == []
      assert expanded > 0
      assert strict > 0

      flagged =
        Enum.count(seeds, &match?({:error, _}, run(&1, :repeated_capture, true, max_plans: 1)))

      IO.puts("the same plans against a service that captures twice: flagged #{flagged} of 60")
      assert flagged >= 1
    end
  end

  defp names_another_leaf?(plan) do
    Enum.any?(plan.predicted, fn {key, events} ->
      events |> placeholders() |> Enum.any?(&(&1.step != key))
    end)
  end

  defp placeholders(%Placeholder{} = placeholder), do: [placeholder]
  defp placeholders(%_{} = struct), do: struct |> Map.from_struct() |> placeholders()
  defp placeholders(%{} = map), do: map |> Map.values() |> placeholders()
  defp placeholders(list) when is_list(list), do: Enum.flat_map(list, &placeholders/1)
  defp placeholders(_other), do: []
end
