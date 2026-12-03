defmodule PropertyDamage.Next.EventsComparedAlwaysTest do
  # PD compares every leaf with its prediction, inside the lanes as in the
  # prefix, with no option to turn it on or off: the count of events, the
  # module at each position, then every field. `compare_events:` is not an
  # option of `run/1` or `replay/2`, and passing it raises as any unknown
  # key does. A leaf whose adapter call fails fails with that call's
  # reason.
  #
  # One ping service answers every ping with `%Pinged{n: n, echo: n}`. Each
  # model differs from the others only in its simulator, so each fault is a
  # wrong prediction and each control the right one.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal}

  defmodule Pinged do
    @moduledoc false
    defstruct [:n, :echo]
  end

  defmodule Other do
    @moduledoc false
    defstruct [:n]
  end

  defmodule Ping do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: integer(1..9)}, fields)
  end

  defmodule Simulators do
    @moduledoc false
    # The events each kind of simulator predicts for a ping of `n`.
    alias PropertyDamage.Next.EventsComparedAlwaysTest.{Other, Pinged}

    def predict(:right, n), do: [%Pinged{n: n, echo: n}]
    def predict(:field, n), do: [%Pinged{n: n, echo: n + 1}]
    def predict(:count, n), do: [%Pinged{n: n, echo: n}, %Pinged{n: n, echo: n}]
    def predict(:module, n), do: [%Other{n: n}]
  end

  defmodule Service do
    @moduledoc false
    # Answers each ping as the right simulator predicts. The config may
    # refuse every ping (`refuse: true`) or raise on it (`raise: true`),
    # and with `recorder:` set it sends that process `{:ping, n}` per call.
    @behaviour PropertyDamage.Next.Adapter

    alias PropertyDamage.Next.EventsComparedAlwaysTest.{Ping, Pinged}

    @impl true
    def setup(config, _runtime), do: {:ok, config}

    @impl true
    def execute(%Ping{n: n}, _assigns, config) do
      if pid = Map.get(config, :recorder), do: send(pid, {:ping, n})

      cond do
        Map.get(config, :refuse) -> {:error, :refused}
        Map.get(config, :raise) -> raise "the ping service is down"
        true -> {:ok, [%Pinged{n: n, echo: n}]}
      end
    end
  end

  for kind <- [:right, :field, :count, :module] do
    defmodule Module.concat(
                PropertyDamage.Next.EventsComparedAlwaysTest,
                Macro.camelize("#{kind}_simulator")
              ) do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator

      alias PropertyDamage.Next.EventsComparedAlwaysTest.{Ping, Simulators}

      @kind kind

      @impl true
      def simulate(%Ping{n: n}, _state), do: Simulators.predict(@kind, n)
    end

    defmodule Module.concat(
                PropertyDamage.Next.EventsComparedAlwaysTest,
                Macro.camelize("#{kind}_model")
              ) do
      @moduledoc false
      use PropertyDamage.Next.Model

      alias PropertyDamage.Next.EventsComparedAlwaysTest.Ping
      alias PropertyDamage.Next.StepSpec
      alias PropertyDamage.Next.Test.Fixtures.EmptyProjection

      @simulator Module.concat(
                   PropertyDamage.Next.EventsComparedAlwaysTest,
                   Macro.camelize("#{kind}_simulator")
                 )

      def steps, do: StepSpec.normalize([Ping])
      def simulator, do: @simulator
      def command_sequence_projection, do: EmptyProjection
    end
  end

  defp model(kind),
    do:
      Module.concat(PropertyDamage.Next.EventsComparedAlwaysTest, Macro.camelize("#{kind}_model"))

  defp run(kind, opts \\ []) do
    [
      model: model(kind),
      adapter: Service,
      seed: 1,
      max_steps: 3,
      max_plans: 1,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  # The kind of a difference, in the order the comparison checks.
  defp kind({:events_differ, _leaf_key, predicted, real}) do
    cond do
      length(predicted) != length(real) -> :count
      Enum.map(predicted, &module_of/1) != Enum.map(real, &module_of/1) -> :module
      true -> :fields
    end
  end

  defp module_of(%module{}), do: module
  defp module_of(other), do: other

  defp calls(acc \\ []) do
    receive do
      {:ping, n} -> calls([n | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # Asserts a failure at the first step, whose one leaf has the step's key,
  # with a difference of `expected` kind between the plan's prediction and
  # the service's answer.
  defp assert_differs(result, expected) do
    assert {:error, %Failure{reason: {:events_differ, leaf_key, predicted, real}} = failure} =
             result

    assert failure.step == {0, 1}
    assert leaf_key == failure.step
    assert predicted == Map.fetch!(failure.plan.predicted, leaf_key)
    [%{command: %Ping{n: n}} | _] = failure.plan.steps
    assert real == [%Pinged{n: n, echo: n}]
    assert kind(failure.reason) == expected
    failure
  end

  describe "the compare_events option" do
    test "run/1 raises on it exactly as on an unknown key, and runs without it" do
      unknown = assert_raise ArgumentError, fn -> run(:right, bogus: true) end
      given = assert_raise ArgumentError, fn -> run(:right, compare_events: true) end

      assert given.message == String.replace(unknown.message, "bogus", "compare_events")
      assert_raise ArgumentError, fn -> run(:right, compare_events: false) end

      assert {:ok, %{plans: 1}} = run(:right)
    end

    test "replay/2 raises on it exactly as on an unknown key, and replays without it" do
      journal = Next.plan(model(:right), 1, max_steps: 3).journal
      opts = [model: model(:right), adapter: Service]

      for saved <- [journal, Journal.to_binary(journal)] do
        unknown = assert_raise ArgumentError, fn -> Next.replay(saved, opts ++ [bogus: true]) end

        given =
          assert_raise ArgumentError, fn ->
            Next.replay(saved, opts ++ [compare_events: true])
          end

        assert given.message == String.replace(unknown.message, "bogus", "compare_events")
        assert {:ok, %{plans: 1}} = Next.replay(saved, opts)
      end
    end
  end

  describe "a run with no option given" do
    test "a simulator that predicts one field wrong fails with the difference" do
      assert_differs(run(:field), :fields)
    end

    test "control: the right simulator passes, every leaf compared" do
      assert {:ok, %{plans: plans}} = run(:right, config: %{recorder: self()}, max_plans: 20)
      compared = length(calls())
      IO.puts("right simulator: #{plans} plans passed, #{compared} leaves compared")
      assert plans == 20
      assert compared > 0
    end

    test "a simulator that predicts one event too many fails with a count difference" do
      assert_differs(run(:count), :count)
    end

    test "a simulator that predicts another module fails with a module difference" do
      assert_differs(run(:module), :module)
    end
  end

  describe "lanes" do
    test "a wrong prediction inside a lane fails at the first lane leaf, as in the prefix" do
      lanes = [lanes: 2, lane_steps: 2, max_steps: 0, config: %{recorder: self()}]

      for seed <- 1..5 do
        assert {:error, %Failure{step: {lane, _slot} = step} = failure} =
                 run(:field, [seed: seed] ++ lanes)

        assert lane in [1, 2]
        assert {:events_differ, ^step, predicted, [%Pinged{n: n, echo: n}]} = failure.reason
        assert predicted == Map.fetch!(failure.plan.predicted, step)
        assert kind(failure.reason) == :fields
        assert [_] = calls()
      end

      assert_differs(run(:field), :fields)
    end
  end

  describe "the leaves that are not compared" do
    test "a leaf whose adapter call fails fails with that call's reason, not a difference" do
      assert {:error, %Failure{step: {0, 1}, reason: {:adapter_error, :refused}}} =
               run(:field, config: %{refuse: true})

      assert {:error, %Failure{step: {0, 1}, reason: {:raise, %RuntimeError{}}}} =
               run(:field, config: %{raise: true})

      # Control: the same leaf answered normally differs.
      assert_differs(run(:field), :fields)
    end
  end

  describe "replay/2" do
    test "a journal saved from a difference replays to the same difference" do
      failure = assert_differs(run(:field, shrink: true), :fields)

      fields = failure.journal |> Map.from_struct() |> Map.keys() |> Enum.map(&to_string/1)
      refute Enum.any?(fields, &String.contains?(&1, "compare"))

      opts = [model: model(:field), adapter: Service]

      for saved <- [failure.journal, Journal.to_binary(failure.journal)] do
        assert {:error, %Failure{} = again} = Next.replay(saved, opts)
        assert again.step == failure.step
        assert again.reason == failure.reason
      end

      # Control: the same journal against the right simulator passes.
      assert {:ok, %{plans: 1}} =
               Next.replay(failure.journal, model: model(:right), adapter: Service)
    end
  end
end
