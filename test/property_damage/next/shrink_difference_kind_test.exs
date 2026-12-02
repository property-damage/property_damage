defmodule PropertyDamage.Next.ShrinkDifferenceKindTest do
  # A difference between predicted and real events is classed by its kind:
  # the count of events, the module of an event at its position, or the
  # fields. The shrink keeps a smaller plan only when it differs in the
  # same kind at the same step or an earlier one, whatever the leaf, the
  # events and their values; a failure that moves to another leaf of the
  # same step is at the same step.
  #
  # Each test runs a payment service whose answer differs from the
  # prediction by a rule on the command it receives, so the test knows
  # which plan is the smallest of each kind.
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

  defmodule BatchModel do
    @moduledoc false
    # Every payment step sends two payments: one of a drawn amount, then one
    # of 60.
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [once: 1]

    def steps do
      StepSpec.rewrite(
        [Pay],
        once(fn %StepSpec{command: Pay} -> [[{Pay, []}, {Pay, fields: %{amount: 60}}]] end)
      )
    end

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

  defp run(model, seed, rule) do
    Next.run(
      model: model,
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

  defp leaf_key({:events_differ, leaf_key, _predicted, _real}), do: leaf_key

  defp slot({0, slot}), do: slot

  describe "a difference whose kind changes as the plan gets smaller" do
    test "shrinks only through plans of the kind it started from" do
      # A count difference from 50 up, a fields difference from 10 to 49.
      rule = fn
        %Pay{amount: amount} when amount >= 50 -> :count
        %Pay{amount: amount} when amount >= 10 -> :fields
        _other -> :none
      end

      for seed <- [1, 2] do
        assert {:error, %Failure{} = failure} = run(Model, seed, rule)
        assert kind(failure.original.reason) == :count

        assert %Pay{amount: started} =
                 failing_command(failure.original.plan, failure.original.reason)

        assert started > 50

        assert kind(failure.reason) == :count
        assert %Pay{amount: 50} = failing_command(failure.plan, failure.reason)
        assert length(failure.plan.steps) == 1
      end
    end
  end

  describe "each kind of difference" do
    test "a count, module or fields difference shrinks to the smallest plan of that kind" do
      for difference <- [:count, :module, :fields], seed <- [1, 2] do
        rule = fn
          %Pay{amount: amount} when amount >= 10 -> difference
          _other -> :none
        end

        assert {:error, %Failure{} = failure} = run(Model, seed, rule)
        assert kind(failure.original.reason) == difference

        assert %Pay{amount: started} =
                 failing_command(failure.original.plan, failure.original.reason)

        assert started > 10

        assert kind(failure.reason) == difference, "#{difference}, seed #{seed}"
        assert %Pay{amount: 10} = failing_command(failure.plan, failure.reason)
        assert length(failure.plan.steps) == 1
      end
    end
  end

  describe "a difference that moves" do
    test "to an earlier step with the same kind is kept" do
      # Any payment or refund of at most 5 differs in its count. Each seed's
      # first failing plan differs at a refund after a payment of more than
      # 5; a payment of 1 differs earlier.
      rule = fn
        %{amount: amount} when amount <= 5 -> :count
        _other -> :none
      end

      for seed <- [2, 7, 14] do
        assert {:error, %Failure{} = failure} = run(Model, seed, rule)
        assert %Refund{} = failing_command(failure.original.plan, failure.original.reason)

        assert kind(failure.reason) == :count
        assert slot(failure.step) < slot(failure.original.step)
        assert %Pay{amount: 1} = failing_command(failure.plan, failure.reason)
        assert length(failure.plan.steps) == 1
      end
    end

    test "to a later leaf of the same step is kept, and the step keeps all its leaves" do
      # A payment of 50 or more differs, so the second leaf of a step, a
      # payment of 60, differs once the first leaf is lowered below 50. Each
      # seed's first failing plan differs at the first leaf.
      rule = fn
        %Pay{amount: amount} when amount >= 50 -> :count
        _other -> :none
      end

      for seed <- [2, 3, 8] do
        assert {:error, %Failure{} = failure} = run(BatchModel, seed, rule)
        assert {step, 0} = leaf_key(failure.original.reason)

        assert kind(failure.reason) == :count
        assert failure.step == step
        assert leaf_key(failure.reason) == {step, 1}

        assert [%{key: ^step}] = failure.plan.steps

        assert [
                 %{key: {^step, 0}, command: %Pay{amount: 1}},
                 %{key: {^step, 1}, command: %Pay{amount: 60}}
               ] =
                 failure.plan.steps |> Enum.find(&(&1.key == step)) |> leaves()
      end
    end

    test "to an earlier leaf of the same step is kept" do
      # A payment of at most 5, or of exactly 60, differs, so the second
      # leaf of a step always does and the first does once it is lowered.
      # Each seed's first failing plan differs at the second leaf.
      rule = fn
        %Pay{amount: amount} when amount <= 5 or amount == 60 -> :count
        _other -> :none
      end

      for seed <- [1, 2, 3] do
        assert {:error, %Failure{} = failure} = run(BatchModel, seed, rule)
        assert {step, 1} = leaf_key(failure.original.reason)

        assert kind(failure.reason) == :count
        assert failure.step == step
        assert leaf_key(failure.reason) == {step, 0}
        assert %Pay{amount: 1} = failing_command(failure.plan, failure.reason)
        assert length(failure.plan.steps) == 1
      end
    end
  end
end
