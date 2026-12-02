# The split refund model, written for the new engine. It drives the same
# system as the entry in the default corpus directory, `Corpus.Scheme`, and
# reuses the commands, events, simulator and adapter of `scheme_model.exs`.
# A payment gets at most one refund step, and that refund runs as it is or as
# two refunds that add up to it, so a second refund of one payment comes only
# from a split.

Code.require_file("scheme_model.exs", __DIR__)

defmodule Corpus.Next.Scheme.SplitProjection do
  @moduledoc """
  Tracks what each payment's balance should be next to what the scheme
  reports, and which payments have a refund step. After every refund it
  checks that the two balances agree.
  """
  use PropertyDamage.Model.Projection

  alias Corpus.Next.Scheme.Events.{Paid, Refunded}
  alias Corpus.Next.Scheme.Refund

  @impl true
  def init, do: %{payments: %{}, order: [], last_refund: nil, refunded: MapSet.new()}

  @impl true
  def apply(state, %Paid{payment_id: id, amount: amount}) do
    %{
      state
      | payments: Map.put(state.payments, id, %{expected: amount, reported: amount}),
        order: state.order ++ [id]
    }
  end

  def apply(state, %Refunded{payment_id: id, amount: amount, balance: balance}) do
    state
    |> update_in([:payments, id], &%{expected: &1.expected - amount, reported: balance})
    |> Map.put(:last_refund, id)
    |> Map.update!(:refunded, &MapSet.put(&1, id))
  end

  def apply(state, _event), do: state

  @doc "The payments, in the order they were made, with a balance and no refund yet."
  def fresh(state),
    do: Enum.filter(state.order, &(state.payments[&1].expected > 0 and &1 not in state.refunded))

  @doc "Whether some payment has a balance and no refund yet."
  def fresh?(%{state: state}), do: fresh(state) != []

  @check every: Refund
  def balance_matches_model(state, _command) do
    %{expected: expected, reported: reported} = state.payments[state.last_refund]

    reported == expected or
      PropertyDamage.fail!(
        "The scheme reports a balance of #{reported}, the model expects #{expected}",
        expected: expected,
        reported: reported
      )
  end
end

defmodule Corpus.Next.Scheme.SplitFunctions do
  @moduledoc "The function that rewrites the refund step of `Corpus.Next.Scheme.SplitModel`."
  import PropertyDamage.Next.StepSpec, only: [parent: 0]
  import PropertyDamage.Next.Gen, only: [integer: 1]

  alias Corpus.Next.Scheme.Refund
  alias PropertyDamage.Next.StepSpec

  @doc "A refund runs as it is, or as two refunds that add up to it."
  def split_refund(%StepSpec{command: Refund}) do
    [
      parent(),
      {[
         {Refund,
          fields: fn %{parent: p, shared: s} -> %{payment_id: p.payment_id, amount: s.first} end},
         {Refund,
          fields: fn %{parent: p, shared: s} ->
            %{payment_id: p.payment_id, amount: p.amount - s.first}
          end}
       ],
       when: fn %{parent: p} -> p.amount >= 2 end,
       shared: fn %{parent: p} -> %{first: integer(1..(p.amount - 1))} end}
    ]
  end

  def split_refund(spec), do: spec
end

defmodule Corpus.Next.Scheme.SplitModel do
  @moduledoc """
  Pays and refunds. Only a payment with no refund yet is offered a refund
  step, which draws the first such payment and an amount from 1 up to its
  balance. The step runs as it is or as two refunds that add up to it.
  """
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias Corpus.Next.Scheme.{Pay, Refund, SplitFunctions, SplitProjection}
  alias PropertyDamage.Next.{Command, Gen, StepSpec}

  def steps do
    [{Pay, weight: 2}, {Refund, weight: 3, when: &SplitProjection.fresh?/1, fields: &fresh/1}]
    |> StepSpec.rewrite(once(&SplitFunctions.split_refund/1))
  end

  # The refund's payment and amount: the first payment with a balance and no
  # refund yet, and an amount up to that balance.
  defp fresh(%{state: state}) do
    %{
      payment_id: Gen.member_of([hd(SplitProjection.fresh(state))]),
      amount: Command.from(:payment_id, fn id -> Gen.integer(1..state.payments[id].expected) end)
    }
  end

  def command_sequence_projection, do: SplitProjection
  def check_projections, do: [SplitProjection]
  def simulator, do: Corpus.Next.Scheme.Simulator
end
