defmodule PropertyDamage.Next.EntryNamesTest do
  # as: names an entry with any term: a tuple built in a loop, a string, an
  # integer. A later entry reads an earlier one by that name, a model that
  # names its entries so runs against a system, and the name is part of the
  # model's fingerprint.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Journal, StepSpec}

  defmodule Refunded do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Totaled do
    @moduledoc false
    defstruct [:sum]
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

  defmodule Total do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:sum]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.EntryNamesTest, as: T

    @impl true
    def simulate(%T.Refund{amount: amount}, _state), do: [%T.Refunded{amount: amount}]
    def simulate(%T.Total{sum: sum}, _state), do: [%T.Totaled{sum: sum}]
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

  defmodule RefundsModel do
    @moduledoc false
    # Pay runs as three refunds named {:refund, 1} to {:refund, 3}, built in
    # a loop, and a Total that adds up what they predicted.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EntryNamesTest, as: T

    def steps, do: StepSpec.rewrite([T.Pay], once(&T.refunds/1))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Count
  end

  defmodule MixedNamesModel do
    @moduledoc false
    # Pay runs as a refund named "first", one named 2, and a Total of both.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EntryNamesTest, as: T

    def steps, do: StepSpec.rewrite([T.Pay], once(&T.mixed_names/1))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Count
  end

  defmodule Adapter do
    @moduledoc false
    # An in-memory till: a refund adds its amount, and a total answers the
    # sum since the last total.
    @behaviour PropertyDamage.Next.Adapter

    alias PropertyDamage.Next.EntryNamesTest, as: T

    @impl true
    def setup(_config, _runtime) do
      {:ok, till} = Agent.start(fn -> 0 end)
      {:ok, %{till: till}}
    end

    @impl true
    def teardown(%{till: till}) do
      if Process.alive?(till), do: Agent.stop(till)
      :ok
    end

    @impl true
    def execute(%T.Refund{amount: amount}, _assigns, %{till: till}) do
      Agent.update(till, &(&1 + amount))
      {:ok, [%T.Refunded{amount: amount}]}
    end

    def execute(%T.Total{}, _assigns, %{till: till}),
      do: {:ok, [%T.Totaled{sum: Agent.get_and_update(till, &{&1, 0})}]}

    def execute(other, _assigns, _context), do: {:error, {:unexpected_command, other}}
  end

  @names for i <- 1..3, do: {:refund, i}

  # Command.event/3, called through apply/3 so that this file compiles
  # without a warning where it does not exist yet.
  defp event(scope, name, module), do: read(:event, [scope, name, module])
  defp read(fun, args), do: apply(Command, fun, args)

  @doc false
  def refunds(%StepSpec{command: Pay}) do
    refunds = for name <- @names, do: {Refund, as: name}
    [refunds ++ [{Total, fields: &total/1}]]
  end

  def refunds(spec), do: spec

  @doc false
  def total(scope),
    do: %{sum: @names |> Enum.map(&event(scope, &1, Refunded).amount) |> Enum.sum()}

  @doc false
  def mixed_names(%StepSpec{command: Pay}) do
    [
      [
        {Refund, as: "first"},
        {Refund, as: 2},
        {Total,
         fields: fn scope ->
           %{sum: event(scope, "first", Refunded).amount + event(scope, 2, Refunded).amount}
         end}
      ]
    ]
  end

  def mixed_names(spec), do: spec

  defp load!(fun) do
    fun.()
  rescue
    error -> flunk("the model did not load or plan: #{Exception.message(error)}")
  end

  # Pay expanded into the entries `entries`, after parent().
  defp expand_pay(entries) do
    StepSpec.rewrite(
      [Pay],
      once(fn
        %StepSpec{command: Pay} -> [parent(), entries]
        spec -> spec
      end)
    )
  end

  defp fingerprint(entries) do
    load!(fn -> entries |> expand_pay() |> Enum.map(&%{&1 | id: 1}) |> Journal.fingerprint() end)
  end

  # Each step's leaves are refunds and then one Total of their amounts.
  defp assert_totals(plan, refunds) do
    assert plan.steps != []

    for step <- plan.steps do
      commands = Enum.map(step.leaves, & &1.command)
      {refund_leaves, [%Total{sum: sum}]} = Enum.split(commands, refunds)

      assert Enum.all?(refund_leaves, &is_struct(&1, Refund))
      assert sum == refund_leaves |> Enum.map(& &1.amount) |> Enum.sum()
    end
  end

  test "entries named {:refund, i} in a loop load, and a later entry reads each by its name" do
    plan = load!(fn -> Next.plan(RefundsModel, 1, max_steps: 4) end)

    assert_totals(plan, 3)
  end

  test "a model whose entries are named {:refund, i} runs against a system" do
    result =
      load!(fn ->
        Next.run(
          model: RefundsModel,
          adapter: Adapter,
          seed: 1,
          max_steps: 4,
          max_plans: 5,
          compare_events: true,
          shrink: false
        )
      end)

    assert {:ok, _report} = result
  end

  test "an entry named with a string and one named with an integer are read by those names" do
    plan = load!(fn -> Next.plan(MixedNamesModel, 1, max_steps: 4) end)

    assert_totals(plan, 2)
  end

  test "two entries with as: nil load" do
    assert [%StepSpec{command: Pay}] =
             expand_pay([{Refund, as: nil}, {Refund, as: nil}, {Total, []}])
  end

  test "changing one name changes the fingerprint" do
    named = fn second -> [{Refund, as: {:refund, 1}}, {Refund, as: second}, {Total, []}] end

    assert fingerprint(named.({:refund, 2})) == fingerprint(named.({:refund, 2}))
    refute fingerprint(named.({:refund, 2})) == fingerprint(named.({:refund, 9}))
    refute fingerprint(named.({:refund, 2})) == fingerprint(named.("second"))
  end
end
