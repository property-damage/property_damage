defmodule PropertyDamage.Next.ExpandedWithdrawnEntriesTest do
  # A slot whose stored pick is no longer offered is withdrawn and keeps its
  # entries in the rebuilt journal. For an expanded step that means the
  # draws of every level: the picks and shared values of the nodes below the
  # step, not only the step's own. When a later edit offers the command
  # again, the step comes back with the same leaves and values.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Journal, StepSpec}
  alias PropertyDamage.Next.Test.Terms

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
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]

    def possible?(%{state: state}), do: refundable(state) != []

    @doc "Payments with more than 1 left to refund, in the order they were made."
    def refundable(state), do: for(id <- state.order, state.payments[id] > 1, do: id)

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

    alias PropertyDamage.Next.ExpandedWithdrawnEntriesTest.{Paid, Pay, Refund, Refunded}

    @impl true
    def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

    def simulate(%Refund{payment: id, amount: amount}, _state),
      do: [%Refunded{payment: id, amount: amount}]
  end

  defmodule Payments do
    @moduledoc false
    use PropertyDamage.Model.Projection

    alias PropertyDamage.Next.ExpandedWithdrawnEntriesTest.{Paid, Refunded}

    @impl true
    def init, do: %{payments: %{}, order: []}

    @impl true
    def apply(state, %Paid{payment: id, amount: amount}),
      do: %{state | payments: Map.put(state.payments, id, amount), order: state.order ++ [id]}

    def apply(state, %Refunded{payment: id, amount: amount}),
      do: %{state | payments: Map.update!(state.payments, id, &(&1 - amount))}

    def apply(state, _event), do: state
  end

  defmodule SplitModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [parent: 0, recurse: 1]
    import PropertyDamage.Next.Gen, only: [integer: 1]

    alias PropertyDamage.Next.ExpandedWithdrawnEntriesTest.{Pay, Refund}

    def steps do
      [Pay, {Refund, when: &Refund.possible?/1}]
      |> StepSpec.rewrite(recurse(&split_refund/1))
    end

    # A refund runs as it is, or as two refunds that add up to it.
    defp split_refund(%StepSpec{command: Refund}),
      do: [
        parent(),
        {[
           {Refund,
            fields: fn %{parent: p, shared: s} -> %{payment: p.payment, amount: s.first} end},
           {Refund,
            fields: fn %{parent: p, shared: s} ->
              %{payment: p.payment, amount: p.amount - s.first}
            end}
         ],
         when: fn %{parent: p} -> p.amount >= 2 end,
         shared: fn %{parent: p} -> %{first: integer(1..(p.amount - 1))} end}
      ]

    defp split_refund(spec), do: spec

    def simulator, do: PropertyDamage.Next.ExpandedWithdrawnEntriesTest.Simulator
    def command_sequence_projection, do: PropertyDamage.Next.ExpandedWithdrawnEntriesTest.Payments
  end

  @max_steps 4
  @pay_amount {{0, 1}, :command, :amount}

  defp plan(seed_or_journal), do: Next.plan(SplitModel, seed_or_journal, max_steps: @max_steps)

  defp with_amount(%Journal{} = journal, amount),
    do: %{journal | entries: Map.put(journal.entries, @pay_amount, {:integer, amount, 1..20})}

  defp depth({inner, position}) when is_tuple(inner) and is_integer(position),
    do: 1 + depth(inner)

  defp depth(_step_key), do: 0

  defp under?(node, key) when node == key, do: true

  defp under?({inner, position}, key) when is_tuple(inner) and is_integer(position),
    do: under?(inner, key)

  defp under?(_node, _key), do: false

  # The journal entries of every level of the step at `key`.
  defp step_entries(%Journal{entries: entries}, key),
    do: Map.filter(entries, fn {entry_key, _entry} -> under?(elem(entry_key, 0), key) end)

  # A shared value drawn at a node below a refund step, above its lower bound.
  defp deep_shared(%Journal{entries: entries}) do
    Enum.find(entries, fn
      {{node, :path, :first}, {:integer, value, range}} ->
        depth(node) >= 1 and value > range.first

      _entry ->
        false
    end)
  end

  # A seed whose plan pays once, at slot 1, and later holds a refund split
  # at least two levels deep: making that payment too small to refund
  # withdraws every later slot.
  defp seed_paying_once_then_splitting do
    Enum.find(1..2_000, fn seed ->
      plan = plan(seed)

      case plan.steps do
        [%{key: {0, 1}, command: %Pay{amount: amount}} | rest] ->
          amount > 1 and not Enum.any?(rest, &match?(%{command: %Pay{}}, &1)) and
            deep_shared(plan.journal) != nil

        _steps ->
          false
      end
    end) || flunk("no seed pays once at slot 1 and then splits a refund two levels deep")
  end

  # That seed's plan with a deep shared value lowered to its lower bound,
  # as a shrinker would lower it, so the stored values differ from what the
  # keys draw afresh.
  defp lowered_plan do
    original = plan(seed_paying_once_then_splitting())
    {key, {:integer, _value, range}} = deep_shared(original.journal)
    entries = Map.put(original.journal.entries, key, {:integer, range.first, range})

    lowered = plan(%{original.journal | entries: entries})
    assert lowered.steps != original.steps
    lowered
  end

  test "a withdrawn expanded step keeps the entries of every level in the rebuilt journal" do
    lowered = lowered_plan()
    [_pay | later] = lowered.steps

    withdrawn = plan(with_amount(lowered.journal, 1))

    assert Enum.map(withdrawn.steps, & &1.key) == [{0, 1}]

    deep =
      for %{key: key} <- later,
          {entry_key, entry} <- step_entries(lowered.journal, key) do
        assert Enum.any?(withdrawn.withdrawn, &Terms.mentions?(&1, key))

        assert withdrawn.journal.entries[entry_key] == entry,
               "#{inspect(entry_key)} was not kept while its slot was withdrawn"

        depth(elem(entry_key, 0))
      end

    assert Enum.any?(deep, &(&1 >= 1))
  end

  test "rebuilding the search journal again keeps the withdrawn slots and their entries" do
    lowered = lowered_plan()
    withdrawn = plan(with_amount(lowered.journal, 1))
    again = plan(withdrawn.journal)

    assert again.steps == withdrawn.steps
    assert again.withdrawn == withdrawn.withdrawn
    assert again.journal.entries == withdrawn.journal.entries
  end

  test "a later edit that offers the command again brings the step back with its leaves" do
    lowered = lowered_plan()
    [%{command: %Pay{amount: amount}} | _later] = lowered.steps

    withdrawn = plan(with_amount(lowered.journal, 1))
    returned = plan(with_amount(plan(withdrawn.journal).journal, amount))

    assert Enum.any?(lowered.steps, &match?([_, _, _ | _], &1.leaves || []))
    assert returned.steps == lowered.steps
    assert returned.withdrawn == []
  end
end
