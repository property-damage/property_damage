defmodule PropertyDamage.Next.StepFieldsTest do
  # How a step's fields reach a command's generator, and which values a
  # generator's map may hold.
  #
  # A module that exports generator/1 takes no fields, and setting fields:
  # on it raises at load. Any other module is called as generator(state,
  # fields), where fields holds exactly what the step wrote, and merges them
  # itself: PD overlays nothing. A generator's map may hold plain values next
  # to generators; a plain value draws nothing. A generator hidden inside a
  # map, a list or a tuple with a plain value raises, and so do a range and a
  # function.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Gen, StepSpec}
  alias PropertyDamage.Next.Test.Terms

  defmodule Marked do
    @moduledoc false
    # A predicted state a generator can recognize.
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{marker: :from_state}

    @impl true
    def apply(state, _event), do: state
  end

  defmodule Box do
    @moduledoc false
    defstruct [:inner]
  end

  defmodule Charge do
    @moduledoc false
    # Tells the test process which fields it received.
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount, :note]

    def generator(_state, fields) do
      send(self(), {:charge_fields, fields})

      Map.merge(
        %{payment: member_of([:p1, :p2]), amount: integer(1..1_000), note: "fixed note"},
        fields
      )
    end
  end

  defmodule Echo do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]

    def generator(_state, fields) do
      send(self(), {:echo_fields, fields})
      Map.merge(%{amount: integer(1..5)}, fields)
    end
  end

  defmodule StateOnly do
    @moduledoc false
    # Takes no fields: its generator reads the predicted state alone.
    use PropertyDamage.Next.Command
    defstruct [:value]

    def generator(state) do
      send(self(), {:generator_state, state})
      %{value: member_of([state.marker])}
    end
  end

  defmodule Pair do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:a, :b]

    def generator(_state, fields),
      do: Map.merge(%{a: integer(1..3), b: from(:a, fn a -> integer(a..a) end)}, fields)
  end

  defmodule Bare do
    @moduledoc false
    # Defines no generator.
    use PropertyDamage.Next.Command
    defstruct [:amount, :note]
  end

  defmodule Stubborn do
    @moduledoc false
    # Ignores the fields it receives.
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, _fields), do: %{amount: integer(7..7)}
  end

  defmodule Plains do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:int, :float, :string, :atom, :flag, :nothing, :map, :list, :tuple, :date]

    def generator(_state, fields) do
      Map.merge(
        %{
          int: 5,
          float: 1.5,
          string: "s",
          atom: :eur,
          flag: true,
          nothing: nil,
          map: %{a: 1},
          list: [1, 2],
          tuple: {1, 2},
          date: ~D[2026-12-01]
        },
        fields
      )
    end
  end

  defmodule Drawn do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:count, :constant, :tagged]

    def generator(_state, fields) do
      Map.merge(
        %{
          count: integer(1..3),
          constant: StreamData.constant(9),
          tagged: {:ok, integer(1..3)}
        },
        fields
      )
    end
  end

  @plain_values [
    int: 5,
    float: 1.5,
    string: "s",
    atom: :eur,
    flag: true,
    nothing: nil,
    map: %{a: 1},
    list: [1, 2],
    tuple: {1, 2},
    date: ~D[2026-12-01]
  ]

  # Values a generator's map may not hold, each in a command of its own.
  @refused [
    {"a map holding a generator", quote(do: %{a: integer(1..3)})},
    {"a list holding a generator", quote(do: [integer(1..3)])},
    {"a tuple holding a generator and a plain value", quote(do: {1, integer(1..3)})},
    {"a range", quote(do: 1..3)},
    {"a function", quote(do: &Kernel.+/2)},
    {"a struct holding a generator in a field",
     quote(do: %PropertyDamage.Next.StepFieldsTest.Box{inner: integer(1..3)})}
  ]

  for {{_label, value}, index} <- Enum.with_index(@refused) do
    defmodule Module.concat(__MODULE__, "Refused#{index}") do
      @moduledoc false
      use PropertyDamage.Next.Command
      defstruct [:odd_field]
      def generator(_state, fields), do: Map.merge(%{odd_field: unquote(value)}, fields)
    end
  end

  defmodule ModelBase do
    @moduledoc false
    defmacro __using__(_opts) do
      quote do
        use PropertyDamage.Next.Model

        alias PropertyDamage.Next.StepFieldsTest.{
                Bare,
                Charge,
                Drawn,
                Echo,
                Pair,
                Plains,
                StateOnly,
                Stubborn
              },
              warn: false

        alias PropertyDamage.Next.{Gen, StepSpec}, warn: false

        def simulator, do: PropertyDamage.Next.Test.Fixtures.NullSimulator
        def command_sequence_projection, do: PropertyDamage.Next.StepFieldsTest.Marked
      end
    end
  end

  for {{_label, _value}, index} <- Enum.with_index(@refused) do
    defmodule Module.concat(__MODULE__, "Refused#{index}Model") do
      @moduledoc false
      use PropertyDamage.Next.StepFieldsTest.ModelBase

      def steps,
        do:
          StepSpec.normalize([
            Module.concat(PropertyDamage.Next.StepFieldsTest, "Refused#{unquote(index)}")
          ])
    end
  end

  defmodule ChargeFifty do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([{Charge, fields: %{amount: 50}}])
  end

  defmodule ChargeAsWritten do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([Charge])
  end

  defmodule EchoNone do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([Echo])
  end

  defmodule EchoDescription do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase

    def steps,
      do: StepSpec.normalize([{Echo, fields: fn _pd -> %{amount: Gen.integer(1..5)} end}])
  end

  defmodule EchoStreamData do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase

    def steps,
      do: StepSpec.normalize([{Echo, fields: fn _pd -> %{amount: StreamData.integer(1..5)} end}])
  end

  defmodule UnknownInMap do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([{Echo, fields: %{bogus_key: 1}}])
  end

  defmodule UnknownFromFunction do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([{Echo, fields: fn _pd -> %{bogus_key: 1} end}])
  end

  defmodule StateOnlyModel do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([StateOnly])
  end

  defmodule PairModel do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([{Pair, fields: %{a: 5}}])
  end

  defmodule BareModel do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([{Bare, fields: %{amount: Gen.integer(1..5), note: "x"}}])
  end

  defmodule StubbornModel do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([{Stubborn, fields: %{amount: 50}}])
  end

  defmodule PlainsModel do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([Plains])
  end

  defmodule DrawnModel do
    @moduledoc false
    use PropertyDamage.Next.StepFieldsTest.ModelBase
    def steps, do: StepSpec.normalize([Drawn])
  end

  defp plan(model, seed \\ 1), do: Next.plan(model, seed, max_steps: 1)

  defp command(model, seed \\ 1) do
    [step] = plan(model, seed).steps
    step.command
  end

  defp field_entries(journal, field),
    do: Enum.filter(Map.keys(journal.entries), &match?({_node, :command, ^field}, &1))

  defp messages(tag) do
    receive do
      {^tag, value} -> [value | messages(tag)]
    after
      0 -> []
    end
  end

  defp refused(fun, parts) do
    error = Terms.raised(fun)
    assert %ArgumentError{} = error
    for part <- parts, do: assert(Exception.message(error) =~ part)
  end

  describe "a module that exports generator/1" do
    test "raises at load when a step sets fields: on it, naming the command" do
      refused(fn -> StepSpec.normalize([{StateOnly, fields: %{value: :x}}]) end, [
        inspect(StateOnly),
        "fields:"
      ])
    end

    test "raises at load when an entry sets fields: on it, naming the command" do
      refused(
        fn ->
          StepSpec.rewrite(
            [Echo],
            once(fn %StepSpec{command: Echo} -> [[{StateOnly, fields: %{value: :x}}]] end)
          )
        end,
        [inspect(StateOnly), "fields:"]
      )
    end

    test "raises at load when merge/2 sets fields: on it, naming the command" do
      [spec] = StepSpec.normalize([StateOnly])

      refused(fn -> StepSpec.merge(spec, fields: %{value: :x}) end, [
        inspect(StateOnly),
        "fields:"
      ])
    end

    test "is called with the predicted state, and its map is drawn" do
      messages(:generator_state)
      plan = plan(StateOnlyModel)
      [step] = plan.steps

      seen = messages(:generator_state)
      assert seen != []
      assert Enum.all?(seen, &(&1 == %{marker: :from_state}))
      assert step.command == %StateOnly{value: :from_state}
      assert field_entries(plan.journal, :value) != []
    end
  end

  describe "the fields a generator/2 receives" do
    test "are an empty map when the step sets none" do
      messages(:echo_fields)
      command(EchoNone)

      assert Enum.uniq(messages(:echo_fields)) == [%{}]
    end

    test "hold a plain value the step wrote as it is" do
      messages(:charge_fields)
      charge = command(ChargeFifty)
      seen = messages(:charge_fields)

      assert seen != []
      assert Enum.all?(seen, &(&1 == %{amount: 50} and is_integer(&1.amount)))
      assert charge.amount == 50
    end

    test "hold the PD generator a fields: function returned, bare" do
      messages(:echo_fields)
      echo = command(EchoDescription)
      seen = messages(:echo_fields)

      assert seen != []
      assert Enum.all?(seen, &(&1 == %{amount: Gen.integer(1..5)}))
      assert echo.amount in 1..5
    end

    test "hold the StreamData generator a fields: function returned, bare" do
      messages(:echo_fields)
      echo = command(EchoStreamData)
      seen = messages(:echo_fields)

      assert seen != []
      assert Enum.all?(seen, &match?(%{amount: %StreamData{}}, &1))
      assert Enum.all?(seen, &(map_size(&1) == 1))
      assert echo.amount in 1..5
    end

    test "are not laid over the generator's map: a generator that ignores them keeps its own" do
      assert command(StubbornModel).amount == 7
    end

    test "reach a from/2 field: it sees the value the step set for its source" do
      plan = plan(PairModel)
      [step] = plan.steps

      assert step.command == %Pair{a: 5, b: 5}
      assert field_entries(plan.journal, :a) == []
    end

    test "are what the default generator/2 returns" do
      assert Bare.generator(%{}, %{amount: 5, note: "x"}) == %{amount: 5, note: "x"}

      plan = plan(BareModel)
      [step] = plan.steps

      assert %Bare{amount: amount, note: "x"} = step.command
      assert amount in 1..5
      assert field_entries(plan.journal, :amount) != []
      assert field_entries(plan.journal, :note) == []
    end
  end

  describe "keys of fields:" do
    test "an unknown key in a fields: map raises, naming the key" do
      refused(fn -> plan(UnknownInMap) end, ["bogus_key"])
    end

    test "an unknown key a fields: function returns raises, naming the key" do
      refused(fn -> plan(UnknownFromFunction) end, ["bogus_key"])
    end

    test "command_opts: on a step raises, naming the key and the place" do
      refused(fn -> StepSpec.normalize([{Echo, command_opts: [share: 0.5]}]) end, [
        "command_opts:",
        "step"
      ])
    end

    test "merge_command_opts/2 no longer exists" do
      Code.ensure_loaded!(StepSpec)
      refute function_exported?(StepSpec, :merge_command_opts, 2)
    end
  end

  describe "values in a generator's map" do
    test "a plain value reaches the command as it is and draws nothing" do
      plan = plan(PlainsModel)
      [step] = plan.steps

      for {field, value} <- @plain_values do
        assert Map.fetch!(step.command, field) === value, "field #{inspect(field)}"
        assert field_entries(plan.journal, field) == [], "field #{inspect(field)}"
      end
    end

    test "a generator, a StreamData generator and a tuple of an atom and a generator are drawn" do
      plan = plan(DrawnModel)
      [step] = plan.steps

      assert step.command.count in 1..3
      assert step.command.constant == 9
      assert {:ok, n} = step.command.tagged
      assert n in 1..3

      for field <- [:count, :constant, :tagged] do
        assert field_entries(plan.journal, field) != [], "field #{inspect(field)}"
      end
    end

    for {{label, _value}, index} <- Enum.with_index(@refused) do
      test "#{label} raises, naming the command and the field" do
        command = Module.concat(__MODULE__, "Refused#{unquote(index)}")
        model = Module.concat(__MODULE__, "Refused#{unquote(index)}Model")

        refused(fn -> plan(model) end, [inspect(command), "odd_field"])
      end
    end
  end

  describe "a step that writes amount: 50" do
    test "hands the integer to generator/2 and draws neither the amount nor the plain note" do
      seeds = 1..20

      exact =
        Enum.count(seeds, fn seed ->
          messages(:charge_fields)
          plan = plan(ChargeFifty, seed)
          seen = messages(:charge_fields)
          [step] = plan.steps

          seen != [] and Enum.all?(seen, &(&1 == %{amount: 50} and is_integer(&1.amount))) and
            step.command.amount == 50 and field_entries(plan.journal, :amount) == [] and
            field_entries(plan.journal, :note) == []
        end)

      control =
        Enum.count(seeds, fn seed ->
          field_entries(plan(ChargeAsWritten, seed).journal, :amount) != []
        end)

      IO.puts(
        "amount: 50, seeds 1..20: exact and undrawn in #{exact} of 20; " <>
          "without fields:, the amount drawn in #{control} of 20"
      )

      assert exact == 20
      assert control == 20
    end
  end
end
