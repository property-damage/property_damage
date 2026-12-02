defmodule PropertyDamage.Next.EventsComparedAcceptanceTest do
  # The floors the comparison of predicted and real events must keep now
  # that every run compares, with no option given. The card payment model
  # holds no check, so only its predictions find a faulty service. Each
  # test runs a fixed list of seeds, prints its counts and asserts its
  # floor. The control of each fault is the correct service, the fault
  # removed.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal, Placeholder}
  alias PropertyDamage.Next.Test.{CardPayments, ExpressRefunds}
  alias PropertyDamage.Next.Test.CardPayments.{Authorize, Capture, Captured, Paid}

  @moduletag timeout: 1_200_000

  @seeds Enum.to_list(1..20)

  # A payment service that captures a repeated capture again.
  @repeated_capture [
    model: CardPayments.Model,
    adapter: CardPayments.Adapter,
    config: %{fault: :repeated_capture},
    max_steps: 12
  ]

  # A payment service that refuses a third express refund of one payment.
  @express_refund [
    model: ExpressRefunds.Model,
    adapter: ExpressRefunds.Adapter,
    config: %{fault: :express_limit},
    max_steps: 8
  ]

  defp search(seed, fault, opts \\ []) do
    [
      model: CardPayments.Model,
      adapter: CardPayments.Adapter,
      config: %{fault: fault},
      seed: seed,
      max_steps: 12,
      max_plans: 200,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp shrunk(fault, seed, opts \\ []) do
    fault
    |> Keyword.merge(seed: seed, max_plans: 200, max_shrink_runs: 1_000)
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp leaves(%{leaves: nil} = step),
    do: [%{key: step.key, command: step.command, assigns: step.assigns}]

  defp leaves(%{leaves: leaves}), do: leaves

  defp plan_leaves(plan), do: Enum.flat_map(plan.steps, &leaves/1)

  defp leaf(plan, key), do: plan |> plan_leaves() |> Enum.find(&(&1.key == key))

  defp count(leaves, module), do: Enum.count(leaves, &is_struct(&1.command, module))

  # The capture leaf a difference names, or nil for any other failure.
  defp capture_difference({:error, %Failure{reason: {:events_differ, key, predicted, real}} = f}) do
    case leaf(f.plan, key) do
      %{command: %Capture{}} -> {f, predicted, real}
      _other -> nil
    end
  end

  defp capture_difference(_result), do: nil

  defp class({:events_differ, _leaf_key, predicted, real}) do
    cond do
      length(predicted) != length(real) ->
        {:events_differ, :count}

      Enum.map(predicted, &module_of/1) != Enum.map(real, &module_of/1) ->
        {:events_differ, :module}

      true ->
        {:events_differ, :fields}
    end
  end

  defp class({:adapter_error, {tag, _detail}}), do: {:adapter_error, tag}
  defp class({:adapter_error, reason}), do: {:adapter_error, reason}
  defp class(other), do: other

  defp module_of(%module{}), do: module
  defp module_of(other), do: other

  defp depth({node, position}) when is_tuple(node) and is_integer(position), do: 1 + depth(node)
  defp depth(_step), do: 0

  defp failures(fault) do
    for seed <- @seeds do
      assert {:error, %Failure{} = failure} = shrunk(fault, seed)
      {seed, failure}
    end
  end

  describe "a service that captures a repeated capture again" do
    test "is found on 20 of 20 seeds; the correct service on none" do
      found =
        for seed <- @seeds,
            {failure, predicted, real} <- [capture_difference(search(seed, :repeated_capture))] do
          assert predicted == []
          assert [%Captured{}, %Paid{}] = real
          failure
        end

      control = Enum.count(@seeds, &match?({:error, _}, search(&1, nil)))

      IO.puts(
        "repeated capture: found #{length(found)} of #{length(@seeds)}; " <>
          "correct service failed #{control} of #{length(@seeds)}"
      )

      assert length(found) == 20
      assert control == 0
    end
  end

  describe "a service that books a capture against the previous authorization" do
    test "is found on 20 of 20 seeds through the authorization field; the correct service on none" do
      found =
        for seed <- @seeds,
            {failure, predicted, real} <- [
              capture_difference(search(seed, :previous_authorization))
            ] do
          assert [%Captured{authorization: %Placeholder{}} = expected, %Paid{amount: amount}] =
                   predicted

          assert [%Captured{authorization: booked} = captured, %Paid{amount: ^amount}] = real
          assert is_binary(booked)
          assert Map.delete(captured, :authorization) == Map.delete(expected, :authorization)
          failure
        end

      authorized_twice = Enum.count(found, &(&1.plan |> plan_leaves() |> count(Authorize) >= 2))
      control = Enum.count(@seeds, &match?({:error, _}, search(&1, nil)))

      IO.puts(
        "previous authorization: found #{length(found)} of #{length(@seeds)}; " <>
          "failing plans with two authorizations or more #{authorized_twice}; " <>
          "correct service failed #{control} of #{length(@seeds)}"
      )

      assert length(found) == 20
      assert control == 0
    end
  end

  describe "the correct service" do
    test "fails no plan of seeds 1..60, and plans run steps of more than one leaf" do
      seeds = Enum.to_list(1..60)
      failed = for seed <- seeds, match?({:error, _}, search(seed, nil, max_plans: 1)), do: seed
      plans = for seed <- seeds, do: Next.plan(CardPayments.Model, seed, max_steps: 12)

      expanded =
        Enum.count(plans, fn plan -> Enum.any?(plan.steps, &match?([_, _ | _], leaves(&1))) end)

      flagged =
        Enum.count(seeds, &match?({:error, _}, search(&1, :repeated_capture, max_plans: 1)))

      IO.puts(
        "correct service: failed #{length(failed)} of #{length(seeds)}; " <>
          "plans with a step of more than one leaf #{expanded}; " <>
          "the same plans against a service that captures twice flagged #{flagged} of 60"
      )

      assert failed == []
      assert expanded > 0
      assert flagged >= 1
    end
  end

  describe "the shrink of a repeated capture" do
    test "reaches one step of an authorization and two captures on 20 of 20 seeds" do
      failures = failures(@repeated_capture)

      reached =
        for {seed, %Failure{plan: %{steps: [step]}} = failure} <- failures,
            match?(
              [%{command: %Authorize{}}, %{command: %Capture{}}, %{command: %Capture{}}],
              leaves(step)
            ),
            {:events_differ, second, _, _} = failure.reason,
            second == List.last(leaves(step)).key,
            class(failure.reason) == {:events_differ, :count},
            failure.shrink_ended == :done,
            do: seed

      IO.puts("repeated capture shrink: one step of three leaves in #{length(reached)} of 20")
      assert length(reached) == 20
    end
  end

  describe "the shrink of a third express refund" do
    test "reaches the smallest plan on 20 of 20 seeds; the correct service fails none" do
      failures = failures(@express_refund)

      reached =
        for {seed, %Failure{plan: %{steps: [pay, refund]}} = failure} <- failures,
            class(failure.reason) == {:adapter_error, :express_limit},
            match?(%ExpressRefunds.Pay{amount: 4}, pay.command),
            match?(%ExpressRefunds.Refund{amount: 3}, refund.command),
            match?([_, _, _], refund.leaves),
            Enum.all?(
              refund.leaves,
              &match?(%ExpressRefunds.Refund{amount: 1, express: true}, &1.command)
            ),
            Enum.sort(Enum.map(refund.leaves, &depth(&1.key))) == [1, 2, 2],
            do: seed

      control = Keyword.put(@express_refund, :config, %{})
      failed = Enum.count(@seeds, &match?({:error, _}, shrunk(control, &1)))

      IO.puts(
        "third express refund shrink: smallest plan in #{length(reached)} of 20; " <>
          "correct service failed #{failed} of 20"
      )

      assert failed == 0
      assert length(reached) == 20
    end
  end

  describe "every shrunk journal" do
    test "replays to its plan, failing at the same step with the same class, on 20 of 20" do
      for {label, fault} <- [
            {"repeated capture", @repeated_capture},
            {"third express refund", @express_refund}
          ] do
        replay_opts = Keyword.take(fault, [:model, :adapter, :config, :max_steps])
        control_opts = Keyword.put(replay_opts, :config, %{})

        rows =
          for {seed, failure} <- failures(fault) do
            binary = Journal.to_binary(failure.journal)
            again = Next.replay(binary, replay_opts)

            same =
              match?({:error, %Failure{}}, again) and
                elem(again, 1).plan.steps == failure.plan.steps and
                elem(again, 1).step == failure.step and
                class(elem(again, 1).reason) == class(failure.reason)

            {seed, same, Next.replay(binary, control_opts)}
          end

        same = for {seed, true, _control} <- rows, do: seed
        control = Enum.count(rows, &match?({_seed, _same, {:error, _}}, &1))

        IO.puts(
          "#{label}: shrunk journals that replay to the same failure #{length(same)} of 20; " <>
            "against the correct service #{control} of 20 fail"
        )

        assert length(same) == 20
        assert control == 0
      end
    end
  end
end
