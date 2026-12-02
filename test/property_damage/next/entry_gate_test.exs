defmodule PropertyDamage.Next.EntryGateTest do
  # A when: on an entry is a gate: PD calls it before it draws the entry,
  # and an entry whose gate does not hold is withheld. A withheld entry is
  # not sent, predicts nothing and draws nothing, and the entries after it
  # keep their positions and keys. The gate's value is read from the test
  # process, where generation runs, so one model serves every value.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Journal, Model, StepSpec}

  defmodule Authorized do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Refunded do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Captured do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..9)}, fields)
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..5)}, fields)
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..5)}, fields)
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..5)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.EntryGateTest, as: T

    @impl true
    def simulate(%T.Authorize{amount: amount}, _state), do: [%T.Authorized{amount: amount}]
    def simulate(%T.Refund{amount: amount}, _state), do: [%T.Refunded{amount: amount}]
    def simulate(%T.Capture{amount: amount}, _state), do: [%T.Captured{amount: amount}]
    def simulate(_command, _state), do: []
  end

  defmodule Log do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{log: []}

    @impl true
    def apply(state, event), do: %{state | log: state.log ++ [event]}
  end

  defmodule GateModel do
    @moduledoc false
    # Pay runs as Authorize, a gated Refund named :held, and Capture.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EntryGateTest, as: T

    def steps, do: StepSpec.rewrite([T.Pay], once(&T.pay_in_three(&1, true)))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Log
  end

  defmodule UngatedModel do
    @moduledoc false
    # GateModel with no gate on Refund.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EntryGateTest, as: T

    def steps, do: StepSpec.rewrite([T.Pay], once(&T.pay_in_three(&1, false)))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Log
  end

  defmodule NestedGateModel do
    @moduledoc false
    # Pay runs as Authorize and a gated Capture, and the Capture runs as it
    # is or twice: an entry with a gate and alternatives of its own.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EntryGateTest, as: T

    def steps do
      [T.Pay]
      |> StepSpec.rewrite(once(&T.pay_then_gated_capture/1))
      |> StepSpec.rewrite(once(&T.capture_once_or_twice/1))
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Log
  end

  # --- Functions the models call

  @doc false
  def gate(_scope) do
    send(self(), :gate)
    Process.get(:gate_value, true)
  end

  @doc false
  def refund_fields(_scope) do
    send(self(), :refund_fields)
    %{}
  end

  @doc false
  # Reads the entry named :held from Capture's fields:, and reports both
  # readings to the test process.
  def capture_fields(scope) do
    held? = read(:event?, [scope, :held, Refunded])
    read = outcome(fn -> read(:event, [scope, :held, Refunded]) end)
    send(self(), {:capture_reads, held?, read})
    %{}
  end

  # Calls Command.event?/3 or Command.event/3 through apply/3, so that this
  # file compiles without a warning where they do not exist yet.
  defp read(fun, args), do: apply(Command, fun, args)

  defp outcome(fun) do
    {:ok, fun.()}
  rescue
    error -> {:raised, error}
  end

  @doc false
  def pay_in_three(%StepSpec{command: Pay}, gated?) do
    gate = if gated?, do: [when: &gate/1], else: []

    [
      [
        {Authorize, as: :auth},
        {Refund, [as: :held, fields: &refund_fields/1] ++ gate},
        {Capture, fields: &capture_fields/1}
      ]
    ]
  end

  def pay_in_three(spec, _gated?), do: spec

  @doc false
  def pay_then_gated_capture(%StepSpec{command: Pay}),
    do: [[{Authorize, as: :auth}, {Capture, when: &gate/1}]]

  def pay_then_gated_capture(spec), do: spec

  @doc false
  def capture_once_or_twice(%StepSpec{command: Capture}),
    do: [parent(), {[parent(), parent()], when: &pick/1}]

  def capture_once_or_twice(spec), do: spec

  @doc false
  def pick(_scope) do
    send(self(), :pick)
    true
  end

  # --- Helpers

  defp plan!(model, gate_value, opts \\ [max_steps: 4]) do
    Process.put(:gate_value, gate_value)
    plan = Next.plan(model, 1, opts)
    {plan, drain()}
  rescue
    error -> flunk("#{inspect(model)} did not load or plan: #{Exception.message(error)}")
  end

  defp specs!(model) do
    Model.specs!(model)
  rescue
    error -> flunk("#{inspect(model)} did not load: #{Exception.message(error)}")
  end

  defp drain(acc \\ []) do
    receive do
      message -> drain([message | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp leaf_keys(step), do: Enum.map(step.leaves, & &1.key)

  # Whether `node` is `key` or a node below it.
  defp under?(key, key), do: true
  defp under?({node, position}, key) when is_integer(position), do: under?(node, key)
  defp under?(_node, _key), do: false

  defp journal_nodes(plan) do
    for key <- Map.keys(plan.journal.entries), is_tuple(key), do: elem(key, 0)
  end

  defp drawn_under?(plan, key), do: Enum.any?(journal_nodes(plan), &under?(&1, key))

  defp predicted_under?(plan, key), do: Enum.any?(Map.keys(plan.predicted), &under?(&1, key))

  # --- Tests

  test "an entry accepts when:" do
    loaded =
      try do
        StepSpec.rewrite(
          [Pay],
          once(fn
            %StepSpec{command: Pay} -> [parent(), [{Refund, when: fn _scope -> true end}]]
            spec -> spec
          end)
        )
      rescue
        error -> flunk("an entry with when: did not load: #{Exception.message(error)}")
      end

    assert [%StepSpec{command: Pay}] = loaded
  end

  test "the gate is called before the entry's fields are drawn" do
    {plan, messages} = plan!(GateModel, true)
    calls = Enum.filter(messages, &(&1 in [:gate, :refund_fields]))

    assert plan.steps != []
    assert calls == List.flatten(List.duplicate([:gate, :refund_fields], length(plan.steps)))
  end

  test "a fields: function on an entry whose gate is false is never called" do
    {plan, messages} = plan!(GateModel, false)

    assert Enum.count(messages, &(&1 == :gate)) == length(plan.steps)
    refute :refund_fields in messages
  end

  test "a withheld entry is no leaf, predicts nothing and draws nothing, " <>
         "and the entries after it keep their keys" do
    {plan, _messages} = plan!(GateModel, false)
    assert plan.steps != []

    for %{key: step} = step_struct <- plan.steps do
      held = {step, 1}

      assert leaf_keys(step_struct) == [{step, 0}, {step, 2}]
      assert [%Authorize{}, %Capture{}] = Enum.map(step_struct.leaves, & &1.command)
      refute predicted_under?(plan, held)
      refute drawn_under?(plan, held)
      assert Map.has_key?(plan.journal.entries, {{step, 2}, :command, :amount})
    end
  end

  test "an entry whose gate holds is a leaf at its own key and draws under it" do
    {plan, _messages} = plan!(GateModel, true)
    assert plan.steps != []

    for %{key: step} = step_struct <- plan.steps do
      assert leaf_keys(step_struct) == [{step, 0}, {step, 1}, {step, 2}]
      assert predicted_under?(plan, {step, 1})
      assert Map.has_key?(plan.journal.entries, {{step, 1}, :command, :amount})
    end
  end

  test "a truthy value other than true holds the gate, and nil and false withhold the entry" do
    for {value, leaves} <- [
          {true, 3},
          {:yes, 3},
          {0, 3},
          {"", 3},
          {%{}, 3},
          {nil, 2},
          {false, 2}
        ] do
      {plan, _messages} = plan!(GateModel, value)
      assert plan.steps != []

      for step <- plan.steps do
        assert {value, length(step.leaves)} == {value, leaves}
      end
    end
  end

  test "a later entry reading a withheld entry: event?/3 is false and event/3 raises naming it" do
    {_plan, messages} = plan!(GateModel, false)
    reads = for {:capture_reads, held?, read} <- messages, do: {held?, read}

    assert reads != []

    for {held?, read} <- reads do
      assert held? == false
      assert {:raised, %ArgumentError{} = error} = read
      assert Exception.message(error) =~ inspect(:held)
    end
  end

  test "a later entry reading an entry whose gate held: event?/3 is true and event/3 returns it" do
    {_plan, messages} = plan!(GateModel, true)
    reads = for {:capture_reads, held?, read} <- messages, do: {held?, read}

    assert reads != []

    for {held?, read} <- reads do
      assert held? == true
      assert {:ok, %Refunded{}} = read
    end
  end

  test "a gated entry with alternatives of its own calls its gate once per draw, before its pick" do
    {plan, messages} = plan!(NestedGateModel, true)
    calls = Enum.filter(messages, &(&1 in [:gate, :pick]))

    assert plan.steps != []
    assert calls == List.flatten(List.duplicate([:gate, :pick], length(plan.steps)))
  end

  test "a gated entry with alternatives whose gate is false picks nothing and sends nothing" do
    {plan, messages} = plan!(NestedGateModel, false)
    assert plan.steps != []

    assert Enum.filter(messages, &(&1 in [:gate, :pick])) ==
             List.duplicate(:gate, length(plan.steps))

    for %{key: step} = step_struct <- plan.steps do
      assert leaf_keys(step_struct) == [{step, 0}]
      refute drawn_under?(plan, {step, 1})
    end
  end

  test "a gate on an entry changes the model's fingerprint" do
    gated = GateModel |> specs!() |> Journal.fingerprint()
    ungated = UngatedModel |> specs!() |> Journal.fingerprint()

    refute gated == ungated
  end
end
