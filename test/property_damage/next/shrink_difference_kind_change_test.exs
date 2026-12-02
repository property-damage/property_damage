defmodule PropertyDamage.Next.ShrinkDifferenceKindChangeTest do
  # A difference of events keeps its kind while it shrinks, even where a
  # smaller plan would differ in the kind checked after it: a count
  # difference does not give way to a module difference, and a module
  # difference does not give way to a fields difference.
  #
  # Each test runs a payment service whose answer differs from the
  # prediction by a rule on the payment's amount: one kind from 50 up,
  # another from 10 to 49. The shrink must stop at an amount of 50.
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
    # Payments, and refunds of a payment made earlier.
    use PropertyDamage.Next.Model

    def steps, do: StepSpec.normalize([Pay, {Refund, when: &Refund.possible?/1}])
    def simulator, do: Simulator
    def command_sequence_projection, do: Payments
  end

  defmodule Service do
    @moduledoc false
    # A payment service that mints payment ids counted from 1 per
    # execution and answers as predicted, except where the config's `:rule`
    # names a kind of difference for the command: `:count` answers each
    # event twice, `:module` answers a `Declined` in place of each event,
    # and `:fields` answers each event with its amount raised by 1.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(config, _runtime) do
      {:ok, service} = Agent.start(fn -> 0 end)
      {:ok, %{service: service, rule: Map.fetch!(config, :rule)}}
    end

    @impl true
    def teardown(%{service: service}) do
      if Process.alive?(service), do: Agent.stop(service)
      :ok
    end

    @impl true
    def execute(command, _assigns, context) do
      events = Agent.get_and_update(context.service, &answer(command, &1))
      {:ok, differ(context.rule.(command), events)}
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

  # --- Helpers

  defp run(seed, rule) do
    Next.run(
      model: Model,
      adapter: Service,
      config: %{rule: rule},
      seed: seed,
      max_steps: 8,
      max_plans: 200,
      max_shrink_runs: 1_000,
      compare_events: true
    )
  end

  # The kind of a difference: the count when the lengths differ, else the
  # module when some event's module differs at its position (a value that
  # is not a struct counts as itself), else the fields.
  defp kind({:events_differ, _leaf_key, predicted, real}) do
    cond do
      length(predicted) != length(real) -> :count
      Enum.map(predicted, &module_of/1) != Enum.map(real, &module_of/1) -> :module
      true -> :fields
    end
  end

  defp module_of(%module{}), do: module
  defp module_of(other), do: other

  defp leaves(%{leaves: nil} = step), do: [%{key: step.key, command: step.command}]
  defp leaves(%{leaves: leaves}), do: leaves

  # The command of the leaf a difference names.
  defp failing_command(plan, {:events_differ, leaf_key, _predicted, _real}) do
    plan.steps
    |> Enum.flat_map(&leaves/1)
    |> Enum.find(&(&1.key == leaf_key))
    |> Map.fetch!(:command)
  end

  # Shrinks seeds 1 and 2, whose first failing plan differs in `above` at a
  # payment above 50, and asserts each shrink stops at a payment of 50
  # that still differs in `above`.
  defp assert_keeps_kind(above, below) do
    rule = fn
      %Pay{amount: amount} when amount >= 50 -> above
      %Pay{amount: amount} when amount >= 10 -> below
      _other -> :none
    end

    for seed <- [1, 2] do
      assert {:error, %Failure{} = failure} = run(seed, rule)
      assert kind(failure.original.reason) == above

      assert %Pay{amount: started} =
               failing_command(failure.original.plan, failure.original.reason)

      assert started > 50

      assert kind(failure.reason) == above, "seed #{seed}"
      assert %Pay{amount: 50} = failing_command(failure.plan, failure.reason)
      assert length(failure.plan.steps) == 1
    end
  end

  describe "a difference whose kind would change in a smaller plan" do
    test "a count difference shrinks only through plans that differ in their count" do
      assert_keeps_kind(:count, :module)
    end

    test "a module difference shrinks only through plans that differ in a module" do
      assert_keeps_kind(:module, :fields)
    end
  end
end
