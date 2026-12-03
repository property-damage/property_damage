defmodule PropertyDamage.Next.EventsDifferMessageTest do
  # `Failure.format/1` for a difference of events still names the leaf, the
  # predicted events and the real ones, and says that either the system
  # under test or the simulator is wrong. When PD sent the leaf assigns, it
  # lists them, one line each, and says where the data belongs. A leaf sent
  # no assigns gets neither the list nor that sentence, and a failure of
  # another kind gets none of these texts.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Gen, StepSpec}

  @either "Either the system under test or the simulator is wrong; PropertyDamage cannot tell which."
  @sent "PropertyDamage sent the leaf these assigns:"
  @belongs "If a correct system hides this data, the system is wrong; if not, the data belongs in the command."

  defmodule Pinged do
    @moduledoc false
    defstruct [:n, :echo]
  end

  defmodule Ping do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: integer(1..9)}, fields)
  end

  defmodule RightSimulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.EventsDifferMessageTest.{Ping, Pinged}

    @impl true
    def simulate(%Ping{n: n}, _state), do: [%Pinged{n: n, echo: n}]
  end

  defmodule WrongSimulator do
    @moduledoc false
    # Predicts the echo one higher than the service answers it.
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.EventsDifferMessageTest.{Ping, Pinged}

    @impl true
    def simulate(%Ping{n: n}, _state), do: [%Pinged{n: n, echo: n + 1}]
  end

  defmodule PingCheck do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state

    @check every: PropertyDamage.Next.EventsDifferMessageTest.Ping
    def no_ping(_state, _command), do: PropertyDamage.fail!("a ping ran")
  end

  defmodule Specs do
    @moduledoc false
    alias PropertyDamage.Next.EventsDifferMessageTest.Ping

    # Three assigns of three types: an integer, a string and a boolean.
    def steps(:assigns) do
      StepSpec.normalize([
        {Ping,
         assigns: %{
           priority: Gen.integer(3..3),
           owner: Gen.member_of(["alice"]),
           express: Gen.member_of([true])
         }}
      ])
    end

    def steps(:plain), do: StepSpec.normalize([Ping])
  end

  for {name, specs, simulator, checks} <- [
        {PlainWrong, :plain, WrongSimulator, []},
        {AssignedWrong, :assigns, WrongSimulator, []},
        {AssignedRight, :assigns, RightSimulator, []},
        {AssignedChecked, :assigns, RightSimulator, [PingCheck]}
      ] do
    defmodule Module.concat(PropertyDamage.Next.EventsDifferMessageTest, name) do
      @moduledoc false
      use PropertyDamage.Next.Model
      alias PropertyDamage.Next.EventsDifferMessageTest.Specs
      alias PropertyDamage.Next.Test.Fixtures.EmptyProjection

      @specs specs
      @simulator simulator
      @checks checks

      def steps, do: Specs.steps(@specs)
      def simulator, do: @simulator
      def command_sequence_projection, do: EmptyProjection
      def check_projections, do: @checks
    end
  end

  defmodule Service do
    @moduledoc false
    # Answers each ping with its echo, sends the recorder the assigns it
    # was sent, and acknowledges each of them. The config may refuse every
    # ping (`refuse: true`) or raise on it (`raise: true`).
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.EventsDifferMessageTest.{Ping, Pinged}
    alias PropertyDamage.Next.Runtime

    @impl true
    def setup(config, runtime), do: {:ok, Map.put(config, :runtime, runtime)}

    @impl true
    def execute(%Ping{n: n}, assigns, context) do
      send(context.recorder, {:assigns, assigns})
      for {key, value} <- assigns, value, do: Runtime.ack(context.runtime, key)

      cond do
        Map.get(context, :refuse) -> {:error, :refused}
        Map.get(context, :raise) -> raise "the ping service is down"
        true -> {:ok, [%Pinged{n: n, echo: n}]}
      end
    end
  end

  defp model(name), do: Module.concat(PropertyDamage.Next.EventsDifferMessageTest, name)

  defp failure!(name, config \\ %{}) do
    result =
      Next.run(
        model: model(name),
        adapter: Service,
        config: Map.put(config, :recorder, self()),
        seed: 1,
        max_steps: 2,
        max_plans: 1,
        shrink: false
      )

    assert {:error, %Failure{} = failure} = result
    failure
  end

  # The assigns the service received for its first call.
  defp first_assigns do
    assert_received {:assigns, assigns}
    assigns
  end

  defp lines(text), do: String.split(text, "\n")

  defp index!(lines, text) do
    index = Enum.find_index(lines, &String.contains?(&1, text))
    assert index, "no line holds #{inspect(text)}"
    index
  end

  describe "a difference at a leaf sent no assigns" do
    test "names the leaf and the events, and says either side may be wrong" do
      failure = failure!(PlainWrong)
      assert {:events_differ, leaf_key, predicted, real} = failure.reason
      assert first_assigns() == %{}

      text = Failure.format(failure)
      assert text =~ inspect(leaf_key)
      assert text =~ inspect(predicted)
      assert text =~ inspect(real)
      assert text =~ @either
    end

    test "control: lists no assigns and says nothing of where data belongs" do
      text = PlainWrong |> failure!() |> Failure.format()
      refute text =~ @sent
      refute text =~ @belongs
    end
  end

  describe "a difference at a leaf sent assigns" do
    test "lists each assign the adapter received, then says where the data belongs" do
      failure = failure!(AssignedWrong)
      assert {:events_differ, _leaf_key, _predicted, _real} = failure.reason
      assigns = first_assigns()
      assert map_size(assigns) == 3

      lines = failure |> Failure.format() |> lines()
      assert Enum.any?(lines, &String.contains?(&1, @either))
      sent = index!(lines, @sent)
      belongs = index!(lines, @belongs)
      assert sent < belongs

      for {key, value} <- assigns do
        line =
          Enum.find_index(lines, fn line ->
            String.contains?(line, to_string(key)) and String.contains?(line, inspect(value))
          end)

        assert line, "no line holds #{inspect(key)} and #{inspect(value)}"
        assert sent < line and line < belongs
      end
    end
  end

  describe "a failure of another kind at a leaf sent assigns" do
    test "control: a failed check prints none of the texts" do
      failure = failure!(AssignedChecked)
      assert {:check, :no_ping, _message} = failure.reason
      assert map_size(first_assigns()) == 3
      assert_prints_none(failure)
    end

    test "control: an adapter error prints none of the texts" do
      failure = failure!(AssignedRight, %{refuse: true})
      assert {:adapter_error, :refused} = failure.reason
      assert map_size(first_assigns()) == 3
      assert_prints_none(failure)
    end

    test "control: a raise prints none of the texts" do
      failure = failure!(AssignedRight, %{raise: true})
      assert {:raise, %RuntimeError{}} = failure.reason
      assert map_size(first_assigns()) == 3
      assert_prints_none(failure)
    end
  end

  defp assert_prints_none(failure) do
    text = Failure.format(failure)
    refute text =~ @either
    refute text =~ @sent
    refute text =~ @belongs
  end
end
