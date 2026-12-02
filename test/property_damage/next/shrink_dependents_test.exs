defmodule PropertyDamage.Next.ShrinkDependentsTest do
  # The shrink removes a step together with the later steps that hold a
  # placeholder of it, through run/1. In this till a large refund is lost
  # once every payment has exactly one refund, so a failing plan can carry
  # an extra payment and its refund. Neither goes alone: without the
  # payment its refund picks the other payment, refunded twice, and without
  # the refund the extra payment stays unrefunded. Only the removal of both
  # together reaches the smallest plan, a payment and its refund.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure

  defmodule Paid do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:amount, payment: external()]
  end

  defmodule Refunded do
    @moduledoc false
    defstruct [:payment, :amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]

    def generator(_state, _fields), do: %{amount: integer(1..100)}
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]

    def possible?(%{state: state}), do: state.payments != []

    def generator(state, _fields),
      do: %{payment: member_of(state.payments), amount: integer(1..100)}
  end

  defmodule Payments do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{payments: []}

    @impl true
    def apply(state, %Paid{payment: id}), do: %{state | payments: state.payments ++ [id]}
    def apply(state, _event), do: state
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    @impl true
    def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

    def simulate(%Refund{payment: id, amount: amount}, _state),
      do: [%Refunded{payment: id, amount: amount}]
  end

  defmodule Model do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.StepSpec

    def steps, do: StepSpec.normalize([Pay, {Refund, when: &Refund.possible?/1}])
    def simulator, do: Simulator
    def command_sequence_projection, do: Payments
  end

  defmodule Adapter do
    @moduledoc false
    # Mints payment ids counted from 1 in each execution. A refund of 50 or
    # more that leaves every payment with exactly one refund is lost.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(_config, _runtime) do
      {:ok, till} = Agent.start(fn -> %{next: 1, refunds: %{}} end)
      {:ok, %{till: till}}
    end

    @impl true
    def teardown(%{till: till}) do
      if Process.alive?(till), do: Agent.stop(till)
      :ok
    end

    @impl true
    def execute(command, _assigns, %{till: till}),
      do: Agent.get_and_update(till, &answer(command, &1))

    defp answer(%Pay{amount: amount}, till) do
      id = "p#{till.next}"
      till = %{till | next: till.next + 1, refunds: Map.put(till.refunds, id, 0)}
      {{:ok, [%Paid{amount: amount, payment: id}]}, till}
    end

    defp answer(%Refund{payment: id, amount: amount}, till) do
      till = update_in(till.refunds[id], &(&1 + 1))

      if amount >= 50 and Enum.all?(Map.values(till.refunds), &(&1 == 1)),
        do: {{:error, {:lost_refund, id}}, till},
        else: {{:ok, [%Refunded{payment: id, amount: amount}]}, till}
    end
  end

  # On these seeds the other passes stop at a plan with an extra payment
  # and its refund, and only this removal goes on to the smallest plan.
  @seeds [29, 44, 98, 107, 123]

  test "a payment and its later refund go together, to reach a payment and its refund" do
    for seed <- @seeds do
      assert {:error, %Failure{} = failure} =
               Next.run(
                 model: Model,
                 adapter: Adapter,
                 seed: seed,
                 max_steps: 8,
                 max_plans: 200,
                 max_shrink_runs: 1_000
               )

      assert failure.shrink_ended == :done
      assert [%Pay{amount: 1}, %Refund{amount: 50}] = Enum.map(failure.plan.steps, & &1.command)
    end
  end
end
