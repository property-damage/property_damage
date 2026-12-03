defmodule PropertyDamage.Next.EntryOwnGateExamplesTest do
  # The two gates of the guide's section on gating an entry, each written
  # once as a spec and used twice: as a step and as an entry of the
  # sequence a step runs as.
  #
  # A validity gate on a capture holds while the last authorization the
  # model predicted was granted. The spec is a step and entry 2 of the
  # sequence an authorization then a capture. When the model predicts that
  # entry 1 was declined, the run sends no capture of that payment; when it
  # predicts a grant, it sends one.
  #
  # A limiting gate on a refund holds while fewer than 3 refunds are
  # predicted. The spec is a step and both entries of the sequence a
  # `RefundAll` runs as. Expanded with 2 refunds predicted, the sequence
  # sends one refund; with 1 or none, two.
  #
  # Each probe plans and runs a saved list of seeds against a correct
  # service, checks the commands the service received against the plan's
  # leaves, and prints the number of cases of each kind.
  use ExUnit.Case, async: true

  Code.require_file("failure_names_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Test.FailureNames.Gates
  alias PropertyDamage.Next.Test.FailureNames.Gates.{Authorize, Capture, Refund, RefundAll}
  alias PropertyDamage.Next.Test.LanePredictions

  @moduletag timeout: 600_000

  @seeds Enum.to_list(1..40)

  defp calls(acc \\ []) do
    receive do
      {:gate_call, command} -> calls([command | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # The commands a plan sends, in order, each leaf of a step in turn.
  defp sent(plan),
    do: for(step <- plan.steps, leaf <- LanePredictions.leaves(step), do: leaf.command)

  # Runs plan 1 of `seed` against the service, and answers whether it
  # ran clean and whether the service received the commands of the plan's
  # leaves in order.
  defp run(model, seed, max_steps) do
    calls()

    result =
      Next.run(
        model: model,
        adapter: Gates.Adapter,
        config: %{recorder: self()},
        seed: seed,
        max_steps: max_steps,
        max_plans: 1,
        shrink: false
      )

    {match?({:ok, _}, result), calls()}
  end

  describe "a validity gate used as a step and as entry 2" do
    @steps 8

    test "no capture follows a declined authorization, and one follows a granted one" do
      rows =
        for seed <- @seeds do
          plan = Next.plan(Gates.AuthorizeModel, seed, max_steps: @steps)
          {clean, received} = run(Gates.AuthorizeModel, seed, @steps)

          sequences =
            for %{path: {1, _}, leaves: [%Authorize{} = first | rest]} <-
                  Enum.map(plan.steps, fn step ->
                    %{
                      path: step.path,
                      leaves: if(step.leaves, do: Enum.map(step.leaves, & &1.command), else: [])
                    }
                  end),
                do: {first.decline, rest}

          %{
            clean: clean,
            received: received == sent(plan),
            sequences: sequences
          }
        end

      sequences = Enum.flat_map(rows, & &1.sequences)
      declined = for {true, rest} <- sequences, do: rest
      granted = for {false, rest} <- sequences, do: rest

      IO.puts(
        "validity gate: plans run #{Enum.count(rows, & &1.clean)} of #{length(rows)}; " <>
          "service received the plan's leaves #{Enum.count(rows, & &1.received)} of " <>
          "#{length(rows)}; declined authorizations #{length(declined)}, captures sent after " <>
          "them #{declined |> List.flatten() |> length()}; granted authorizations " <>
          "#{length(granted)}, captures sent after them " <>
          "#{granted |> List.flatten() |> Enum.count(&match?(%Capture{}, &1))}"
      )

      assert declined != []
      assert granted != []
      assert Enum.all?(rows, & &1.clean)
      assert Enum.all?(rows, & &1.received)
      assert Enum.all?(declined, &(&1 == []))
      assert Enum.all?(granted, &match?([%Capture{}], &1))
    end

    test "the same spec is also sent as a step of its own while a grant is predicted" do
      standalone =
        for seed <- @seeds,
            step <- Next.plan(Gates.AuthorizeModel, seed, max_steps: @steps).steps,
            match?(%Capture{}, step.command) and step.leaves == nil,
            do: step.key

      IO.puts("validity gate, as a step: captures sent as steps #{length(standalone)}")
      assert standalone != []
    end
  end

  describe "a limiting gate used as a step and as both entries" do
    @refund_steps 10

    # The refunds predicted before each step of `plan`, from the events the
    # plan predicts for the steps before it.
    defp refunds_before(plan) do
      plan.steps
      |> Enum.map_reduce(Gates.Books.init(), fn step, state ->
        events =
          for leaf <- LanePredictions.leaves(step),
              event <- Map.get(plan.predicted, leaf.key, []),
              do: event

        {{step, state.refunds}, Enum.reduce(events, state, &Gates.Books.apply(&2, &1))}
      end)
      |> elem(0)
    end

    test "sends one refund with 2 predicted, and two with 1 or none" do
      rows =
        for seed <- @seeds do
          plan = Next.plan(Gates.RefundModel, seed, max_steps: @refund_steps)
          {clean, received} = run(Gates.RefundModel, seed, @refund_steps)

          sequences =
            for {%{path: {1, _}} = step, before} <- refunds_before(plan),
                do: {before, Enum.count(step.leaves, &match?(%Refund{}, &1.command))}

          %{clean: clean, received: received == sent(plan), sequences: sequences}
        end

      sequences = Enum.flat_map(rows, & &1.sequences)
      at_two = for {2, refunds} <- sequences, do: refunds
      below_two = for {before, refunds} <- sequences, before <= 1, do: refunds

      IO.puts(
        "limiting gate: plans run #{Enum.count(rows, & &1.clean)} of #{length(rows)}; " <>
          "service received the plan's leaves #{Enum.count(rows, & &1.received)} of " <>
          "#{length(rows)}; sequences expanded with 2 predicted #{length(at_two)}, refunds " <>
          "sent #{inspect(Enum.frequencies(at_two))}; with 1 or none #{length(below_two)}, " <>
          "refunds sent #{inspect(Enum.frequencies(below_two))}"
      )

      assert at_two != []
      assert below_two != []
      assert Enum.all?(rows, & &1.clean)
      assert Enum.all?(rows, & &1.received)
      assert Enum.all?(at_two, &(&1 == 1))
      assert Enum.all?(below_two, &(&1 == 2))
    end

    test "the same spec is also sent as a step of its own, and the parent is sent as itself" do
      plans = for seed <- @seeds, do: Next.plan(Gates.RefundModel, seed, max_steps: @refund_steps)
      commands = for plan <- plans, step <- plan.steps, do: step.command

      standalone = Enum.count(commands, &match?(%Refund{}, &1))
      parents = Enum.count(commands, &match?(%RefundAll{}, &1))

      IO.puts(
        "limiting gate, other uses: refunds as steps #{standalone}; refund-all steps #{parents}"
      )

      assert standalone > 0
      assert parents > 0
    end
  end
end
