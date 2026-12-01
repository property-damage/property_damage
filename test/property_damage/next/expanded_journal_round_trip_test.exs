defmodule PropertyDamage.Next.ExpandedJournalRoundTripTest do
  # A journal of a plan whose steps expand at two levels saves to a binary,
  # loads back, and rebuilds the same plan: the same steps, leaves and
  # predicted events, in this VM and in a fresh one.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Journal

  @moduletag timeout: 120_000

  {:module, paid, paid_beam, _} =
    defmodule Paid do
      @moduledoc false
      import PropertyDamage, only: [external: 0]
      defstruct [:amount, payment: external()]
    end

  {:module, pay, pay_beam, _} =
    defmodule Pay do
      @moduledoc false
      use PropertyDamage.Next.Command
      defstruct [:amount]
      def generator(_state, fields), do: Map.merge(%{amount: integer(1..9)}, fields)
    end

  {:module, note, note_beam, _} =
    defmodule Note do
      @moduledoc false
      use PropertyDamage.Next.Command
      defstruct [:word]
    end

  {:module, simulator, simulator_beam, _} =
    defmodule Simulator do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator

      @impl true
      def simulate(%PropertyDamage.Next.ExpandedJournalRoundTripTest.Pay{amount: amount}, _state),
        do: [%PropertyDamage.Next.ExpandedJournalRoundTripTest.Paid{amount: amount}]

      def simulate(_command, _state), do: []
    end

  {:module, payments, payments_beam, _} =
    defmodule Payments do
      @moduledoc false
      use PropertyDamage.Model.Projection

      @impl true
      def init, do: %{paid: []}

      @impl true
      def apply(state, %PropertyDamage.Next.ExpandedJournalRoundTripTest.Paid{payment: id}),
        do: %{state | paid: state.paid ++ [id]}

      def apply(state, _event), do: state
    end

  {:module, model, model_beam, _} =
    defmodule Model do
      @moduledoc false
      # A payment runs as it is, or as a note and the payment, sharing a
      # word; the note runs as it is or is sent twice.
      use PropertyDamage.Next.Model

      import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]
      import PropertyDamage.Next.Gen, only: [member_of: 1]

      alias PropertyDamage.Next.ExpandedJournalRoundTripTest.{Note, Pay}
      alias PropertyDamage.Next.StepSpec

      def steps do
        [Pay]
        |> StepSpec.rewrite(once(&pay/1))
        |> StepSpec.rewrite(once(&note/1))
      end

      defp pay(%StepSpec{command: Pay}),
        do: [
          parent(),
          {[{Note, fields: fn %{shared: s} -> %{word: s.word} end}, parent()],
           shared: %{word: member_of([:alpha, :beta, :gamma])}}
        ]

      defp pay(spec), do: spec

      defp note(%StepSpec{command: Note}), do: [parent(), [parent(), parent()]]
      defp note(spec), do: spec

      def simulator, do: PropertyDamage.Next.ExpandedJournalRoundTripTest.Simulator

      def command_sequence_projection,
        do: PropertyDamage.Next.ExpandedJournalRoundTripTest.Payments
    end

  @beams [
    {paid, paid_beam},
    {pay, pay_beam},
    {note, note_beam},
    {simulator, simulator_beam},
    {payments, payments_beam},
    {model, model_beam}
  ]
  @model model
  @max_steps 4

  defp depth({inner, position}) when is_tuple(inner) and is_integer(position),
    do: 1 + depth(inner)

  defp depth(_step_key), do: 0

  defp nested?(plan) do
    Enum.any?(plan.steps, fn step -> Enum.any?(step.leaves || [], &(depth(&1.key) >= 2)) end)
  end

  defp nested_plan do
    Enum.find_value(1..100, fn seed ->
      plan = Next.plan(@model, seed, max_steps: @max_steps)
      if nested?(plan), do: plan
    end) || flunk("no seed of 1..100 expands a step two levels deep")
  end

  test "a saved journal rebuilds the same plan in this VM" do
    plans = for seed <- 1..20, do: Next.plan(@model, seed, max_steps: @max_steps)

    for plan <- plans do
      loaded = plan.journal |> Journal.to_binary() |> Journal.from_binary(model: @model)
      rebuilt = Next.plan(@model, loaded)

      assert loaded == plan.journal
      assert rebuilt.steps == plan.steps
      assert rebuilt.predicted == plan.predicted
      assert rebuilt.journal.entries == plan.journal.entries
    end

    nested = Enum.count(plans, &nested?/1)
    IO.puts("journal round trip, seeds 1..20: plans with a leaf two levels deep: #{nested}")
    assert nested > 0
  end

  test "a saved journal loads and rebuilds the same plan in a fresh VM" do
    plan = nested_plan()
    binary = Journal.to_binary(plan.journal)

    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: paths})

    on_exit(fn ->
      try do
        :peer.stop(peer)
      catch
        :exit, _ -> :ok
      end
    end)

    for {module, beam} <- @beams do
      assert {:module, ^module} =
               :peer.call(peer, :code, :load_binary, [module, ~c"nofile", beam])
    end

    loaded = :peer.call(peer, Journal, :from_binary, [binary, [model: @model]], 60_000)
    assert loaded == plan.journal

    rebuilt = :peer.call(peer, Next, :plan, [@model, loaded], 60_000)
    assert rebuilt.steps == plan.steps
    assert rebuilt.predicted == plan.predicted
  end
end
