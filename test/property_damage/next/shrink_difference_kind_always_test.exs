defmodule PropertyDamage.Next.ShrinkDifferenceKindAlwaysTest do
  # With no option given, the shrink keeps a smaller plan only when it
  # fails with the same kind of difference of events (the count, the module
  # of an event, or its fields) at the same step or an earlier one. For each
  # kind, a payment service differs in that kind from an amount of 50 up
  # and in another kind from 10 to 49, so the shrink meets candidates of the
  # other kind on its way down. It must refuse them and stop at 50.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, StepSpec}

  @moduletag timeout: 300_000

  defmodule Paid do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:amount, payment: external()]
  end

  defmodule Refunded do
    @moduledoc false
    defstruct [:payment, :amount]
  end

  defmodule Declined do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..100)}, fields)
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]

    def possible?(%{state: state}), do: state.order != []

    def generator(state, fields),
      do: Map.merge(%{payment: member_of(state.order), amount: integer(1..100)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    @impl true
    def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

    def simulate(%Refund{payment: id, amount: amount}, _state),
      do: [%Refunded{payment: id, amount: amount}]
  end

  defmodule Payments do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{order: []}

    @impl true
    def apply(state, %Paid{payment: id}), do: %{state | order: state.order ++ [id]}
    def apply(state, _event), do: state
  end

  defmodule Model do
    @moduledoc false
    use PropertyDamage.Next.Model

    def steps, do: StepSpec.normalize([Pay, {Refund, when: &Refund.possible?/1}])
    def simulator, do: Simulator
    def command_sequence_projection, do: Payments
  end

  defmodule Service do
    @moduledoc false
    # Mints payment ids counted from 1 per execution and answers as
    # predicted, except where the config's `:rule` names a kind of
    # difference for the command: `:count` answers each event twice,
    # `:module` answers a `Declined` in place of each event, and `:fields`
    # answers each event with its amount raised by 1. It sends the
    # recorder `{:answered, kind}` for each command it answers differently.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(config, _runtime) do
      {:ok, service} = Agent.start(fn -> 0 end)
      {:ok, Map.put(config, :service, service)}
    end

    @impl true
    def teardown(%{service: service}) do
      if Process.alive?(service), do: Agent.stop(service)
      :ok
    end

    @impl true
    def execute(command, _assigns, context) do
      events = Agent.get_and_update(context.service, &answer(command, &1))
      kind = context.rule.(command)
      if kind != :none, do: send(context.recorder, {:answered, kind})
      {:ok, differ(kind, events)}
    end

    defp answer(%Pay{amount: amount}, count),
      do: {[%Paid{amount: amount, payment: "pay-#{count + 1}"}], count + 1}

    defp answer(%Refund{payment: id, amount: amount}, count),
      do: {[%Refunded{payment: id, amount: amount}], count}

    defp differ(:none, events), do: events
    defp differ(:count, events), do: events ++ events
    defp differ(:module, events), do: Enum.map(events, &%Declined{amount: &1.amount})
    defp differ(:fields, events), do: Enum.map(events, &%{&1 | amount: &1.amount + 1})
  end

  defp run(seed, rule) do
    Next.run(
      model: Model,
      adapter: Service,
      config: %{rule: rule, recorder: self()},
      seed: seed,
      max_steps: 8,
      max_plans: 200,
      max_shrink_runs: 1_000
    )
  end

  defp kind({:events_differ, _leaf_key, predicted, real}) do
    cond do
      length(predicted) != length(real) -> :count
      Enum.map(predicted, &module_of/1) != Enum.map(real, &module_of/1) -> :module
      true -> :fields
    end
  end

  defp kind(_other), do: :other

  defp module_of(%module{}), do: module
  defp module_of(other), do: other

  defp leaves(%{leaves: nil} = step), do: [%{key: step.key, command: step.command}]
  defp leaves(%{leaves: leaves}), do: leaves

  defp failing_command(plan, {:events_differ, leaf_key, _predicted, _real}) do
    plan.steps
    |> Enum.flat_map(&leaves/1)
    |> Enum.find(&(&1.key == leaf_key))
    |> Map.fetch!(:command)
  end

  defp answered(kind, count \\ 0) do
    receive do
      {:answered, ^kind} -> answered(kind, count + 1)
      {:answered, _other} -> answered(kind, count)
    after
      0 -> count
    end
  end

  # Shrinks each seed whose first failing plan differs in `above` at a
  # payment above 50. Asserts the service answered some candidate with
  # `below`, and the shrink still stopped at a payment of 50 that differs
  # in `above`.
  defp assert_refuses(above, below, seeds) do
    rule = fn
      %Pay{amount: amount} when amount >= 50 -> above
      %Pay{amount: amount} when amount >= 10 -> below
      _other -> :none
    end

    for seed <- seeds do
      assert {:error, %Failure{} = failure} = run(seed, rule)
      met = answered(below)
      assert kind(failure.original.reason) == above, "seed #{seed}"

      assert %Pay{amount: started} =
               failing_command(failure.original.plan, failure.original.reason)

      assert started > 50, "seed #{seed}"

      IO.puts(
        "#{above} kept over #{below}, seed #{seed}: candidates answered with #{below} #{met}, " <>
          "shrink runs #{failure.shrink_runs}"
      )

      assert met > 0, "seed #{seed}"
      assert kind(failure.reason) == above, "seed #{seed}"
      assert %Pay{amount: 50} = failing_command(failure.plan, failure.reason)
      assert length(failure.plan.steps) == 1
    end
  end

  describe "a difference whose kind would change in a smaller plan, no option given" do
    test "a count difference refuses candidates that differ in a module" do
      assert_refuses(:count, :module, [1, 2])
    end

    test "a module difference refuses candidates that differ in the fields" do
      assert_refuses(:module, :fields, [1, 2])
    end

    test "a fields difference refuses candidates that differ in the count" do
      assert_refuses(:fields, :count, [1, 2])
    end
  end

  describe "control: the other kind alone" do
    test "with no kind from 50 up, the same shrink goes below 50" do
      for below <- [:module, :fields, :count] do
        rule = fn
          %Pay{amount: amount} when amount >= 10 -> below
          _other -> :none
        end

        assert {:error, %Failure{} = failure} = run(1, rule)
        assert kind(failure.reason) == below
        assert %Pay{amount: 10} = failing_command(failure.plan, failure.reason)
      end
    end
  end
end
