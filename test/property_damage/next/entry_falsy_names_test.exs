defmodule PropertyDamage.Next.EntryFalsyNamesTest do
  # Only nil means "no name": false and 0 name an entry like any other term.
  # A later entry reads such an entry by its name, and the fingerprint tells
  # each of them from an entry without a name.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Journal, Model, StepSpec}

  defmodule Refunded do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:note]
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..5)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.EntryFalsyNamesTest, as: T

    @impl true
    def simulate(%T.Refund{amount: amount}, _state), do: [%T.Refunded{amount: amount}]
    def simulate(_command, _state), do: []
  end

  defmodule Count do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{events: 0}

    @impl true
    def apply(state, _event), do: %{state | events: state.events + 1}
  end

  for {model, name} <- [FalseModel: false, ZeroModel: 0, NilModel: nil] do
    defmodule Module.concat(__MODULE__, model) do
      @moduledoc false
      use PropertyDamage.Next.Model

      alias PropertyDamage.Next.EntryFalsyNamesTest, as: T

      @name name
      def steps, do: StepSpec.rewrite([T.Pay], once(&T.refunds(&1, @name)))
      def simulator, do: T.Simulator
      def command_sequence_projection, do: T.Count
    end
  end

  @doc false
  # Pay runs as a refund named `name` and a second refund that, when the
  # first is readable by that name, repeats its amount.
  def refunds(%StepSpec{command: Pay}, name) do
    [
      parent(),
      [
        {Refund, as: name},
        {Refund,
         fields: fn scope ->
           if Command.event?(scope, name, Refunded),
             do: %{amount: Command.event(scope, name, Refunded).amount},
             else: %{amount: 0}
         end}
      ]
    ]
  end

  def refunds(spec, _name), do: spec

  defp second_amounts(model) do
    for seed <- 1..10,
        step <- Next.plan(model, seed, max_steps: 3).steps,
        match?([%{command: %Refund{}}, %{command: %Refund{}}], step.leaves),
        do: Enum.map(step.leaves, & &1.command.amount)
  end

  defp fingerprint(model), do: model |> Model.specs!() |> Journal.fingerprint()

  for model <- [FalseModel, ZeroModel] do
    test "#{inspect(model)}: a later entry reads the entry by its name" do
      pairs = second_amounts(Module.concat(__MODULE__, unquote(model)))
      assert pairs != []
      assert Enum.all?(pairs, fn [first, second] -> second == first end)
    end
  end

  test "control: an entry without a name is not readable" do
    pairs = second_amounts(__MODULE__.NilModel)
    assert pairs != []
    assert Enum.all?(pairs, fn [_first, second] -> second == 0 end)
  end

  test "the fingerprint tells false and 0 from no name and from each other" do
    prints =
      Enum.map([FalseModel, ZeroModel, NilModel], &fingerprint(Module.concat(__MODULE__, &1)))

    assert prints == Enum.uniq(prints)
  end
end
