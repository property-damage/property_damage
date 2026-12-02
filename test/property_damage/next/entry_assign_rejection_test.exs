defmodule PropertyDamage.Next.EntryAssignRejectionTest do
  # A payment service that refuses the third express refund of one payment,
  # where express is an assign that only the entries of a split refund set.
  # The service reads each refund leaf with the assigns it would be sent
  # with, so finding its fault needs the entries' own assigns merged into
  # each leaf's map. Nothing runs against a system: the service is a
  # function over the leaves of a plan, in order.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next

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
    # Small amounts keep a split refund well under the depth limit.
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]

    def possible?(%{state: state}), do: refundable(state) != []

    @doc "The payments with an amount left to refund, in the order they were made."
    def refundable(state), do: for(id <- state.order, state.payments[id] > 0, do: id)

    def generator(state, fields) do
      drawn =
        case refundable(state) do
          [] ->
            %{}

          ids ->
            %{
              payment: member_of(ids),
              amount: from(:payment, fn id -> integer(1..state.payments[id]) end)
            }
        end

      Map.merge(drawn, fields)
    end
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.EntryAssignRejectionTest.{Paid, Pay, Refund, Refunded}

    @impl true
    def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

    def simulate(%Refund{payment: id, amount: amount}, _state),
      do: [%Refunded{payment: id, amount: amount}]
  end

  defmodule Payments do
    @moduledoc false
    use PropertyDamage.Model.Projection

    alias PropertyDamage.Next.EntryAssignRejectionTest.{Paid, Refunded}

    @impl true
    def init, do: %{payments: %{}, order: []}

    @impl true
    def apply(state, %Paid{payment: id, amount: amount}),
      do: %{state | payments: Map.put(state.payments, id, amount), order: state.order ++ [id]}

    def apply(state, %Refunded{payment: id, amount: amount}),
      do: %{state | payments: Map.update!(state.payments, id, &(&1 - amount))}

    def apply(state, _event), do: state
  end

  defmodule Split do
    @moduledoc false
    import PropertyDamage.Next.StepSpec, only: [parent: 0]
    import PropertyDamage.Next.Gen, only: [integer: 1, member_of: 1]

    alias PropertyDamage.Next.EntryAssignRejectionTest.Refund
    alias PropertyDamage.Next.StepSpec

    # A refund runs as it is, or as two refunds that add up to it, each of
    # which draws its own express assign.
    def with_express(%StepSpec{command: Refund}),
      do: split(assigns: %{express: member_of([false, true])})

    def with_express(spec), do: spec

    # The same split without the assign.
    def plain(%StepSpec{command: Refund}), do: split([])
    def plain(spec), do: spec

    defp split(extra) do
      [
        parent(),
        {[
           {Refund,
            [fields: fn %{parent: p, shared: s} -> %{payment: p.payment, amount: s.first} end] ++
              extra},
           {Refund,
            [
              fields: fn %{parent: p, shared: s} ->
                %{payment: p.payment, amount: p.amount - s.first}
              end
            ] ++ extra}
         ],
         when: fn %{parent: p} -> p.amount >= 2 end,
         shared: fn %{parent: p} -> %{first: integer(1..(p.amount - 1))} end}
      ]
    end
  end

  defmodule EntryAssignModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [recurse: 1]

    alias PropertyDamage.Next.EntryAssignRejectionTest.{Pay, Refund, Split}
    alias PropertyDamage.Next.StepSpec

    def steps do
      [Pay, {Refund, when: &Refund.possible?/1}]
      |> StepSpec.rewrite(recurse(&Split.with_express/1))
    end

    def simulator, do: PropertyDamage.Next.EntryAssignRejectionTest.Simulator
    def command_sequence_projection, do: PropertyDamage.Next.EntryAssignRejectionTest.Payments
  end

  defmodule WithoutAssignModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [recurse: 1]

    alias PropertyDamage.Next.EntryAssignRejectionTest.{Pay, Refund, Split}
    alias PropertyDamage.Next.StepSpec

    def steps do
      [Pay, {Refund, when: &Refund.possible?/1}]
      |> StepSpec.rewrite(recurse(&Split.plain/1))
    end

    def simulator, do: PropertyDamage.Next.EntryAssignRejectionTest.Simulator
    def command_sequence_projection, do: PropertyDamage.Next.EntryAssignRejectionTest.Payments
  end

  @seeds 1..20
  @max_plans 200
  @max_steps 8

  # The seed of plan `number` searched from `seed`, as run/1 derives it.
  defp plan_seed(seed, 1), do: seed
  defp plan_seed(seed, number), do: :erlang.phash2({:plan, seed, number}, 4_294_967_296)

  defp leaves(step) do
    case step.leaves do
      nil -> [%{key: step.key, command: step.command, assigns: step.assigns}]
      leaves -> leaves
    end
  end

  # Whether the service refuses some leaf of `plan`, reading each leaf's
  # assigns with `read`: it refuses the third express refund of a payment.
  defp rejected?(plan, read) do
    plan.steps
    |> Enum.flat_map(fn step -> Enum.map(leaves(step), &{&1.command, read.(step, &1)}) end)
    |> Enum.reduce_while(%{}, fn
      {%Refund{payment: id}, %{express: true}}, counts ->
        taken = Map.get(counts, id, 0)
        if taken >= 2, do: {:halt, :rejected}, else: {:cont, Map.put(counts, id, taken + 1)}

      _leaf, counts ->
        {:cont, counts}
    end)
    |> Kernel.==(:rejected)
  end

  defp leaf_assigns(_step, leaf), do: leaf.assigns
  defp step_assigns(step, _leaf), do: step.assigns

  # For one seed: how many plans the search built until the service
  # refused one with `read` (nil if none of them), over `@max_plans` plans.
  defp search(model, seed, read) do
    Enum.find(1..@max_plans, fn number ->
      model |> Next.plan(plan_seed(seed, number), max_steps: @max_steps) |> rejected?(read)
    end)
  end

  test "the service's fault is found through each leaf's merged assigns, and not without them" do
    found = for seed <- @seeds, do: {seed, search(EntryAssignModel, seed, &leaf_assigns/2)}
    step_only = for seed <- @seeds, do: search(EntryAssignModel, seed, &step_assigns/2)
    without_assign = for seed <- @seeds, do: search(WithoutAssignModel, seed, &leaf_assigns/2)

    count = fn results -> Enum.count(results, &(&1 != nil)) end
    found_count = count.(Enum.map(found, &elem(&1, 1)))

    IO.puts(
      "entry assign, seeds 1..20, up to #{@max_plans} plans each: found #{found_count} of 20; " <>
        "plans searched per seed #{inspect(Enum.map(found, &elem(&1, 1)))}; " <>
        "reading the step's own assigns: found #{count.(step_only)} of 20; " <>
        "model without the assign: found #{count.(without_assign)} of 20"
    )

    assert found_count == 20
    assert count.(step_only) == 0
    assert count.(without_assign) == 0
  end
end
