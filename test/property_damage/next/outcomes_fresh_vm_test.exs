defmodule PropertyDamage.Next.OutcomesFreshVmTest do
  # A failure's journal records the outcome a leaf took when it was not the
  # first listed. Saved as a binary, it must replay in a VM that has loaded
  # nothing yet, and fail there at the same leaf with the same reason.
  #
  # The card service declines every amount divisible by 7, and after a
  # decline books the next capture for double its amount. The model lists
  # Authorized and Declined for an authorization, and offers a capture only
  # while an authorization is open. Every module of the model is defined
  # here, so the peer VM gets its compiled code as a binary.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal}
  alias PropertyDamage.Next.OutcomesFreshVmTest, as: T

  @moduletag timeout: 300_000

  Module.register_attribute(__MODULE__, :beams, accumulate: true)

  {:module, name, beam, _} =
    defmodule Authorized do
      @moduledoc false
      defstruct [:amount]
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Declined do
      @moduledoc false
      defstruct [:amount]
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Captured do
      @moduledoc false
      defstruct [:amount]
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Authorize do
      @moduledoc false
      use PropertyDamage.Next.Command
      defstruct [:amount]
      def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Capture do
      @moduledoc false
      use PropertyDamage.Next.Command
      defstruct [:amount]
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Simulator do
      @moduledoc false
      # Reaches PropertyDamage.Next.outcomes/1 at run time, so this file
      # compiles where the function does not exist yet.
      @behaviour PropertyDamage.Model.Simulator

      @impl true
      def simulate(%T.Authorize{amount: amount}, _state) do
        listed = [[%T.Authorized{amount: amount}], [%T.Declined{amount: amount}]]
        outcomes(PropertyDamage.Next, :outcomes, listed)
      end

      def simulate(%T.Capture{amount: amount}, _state), do: [%T.Captured{amount: amount}]

      defp outcomes(module, fun, listed) do
        Code.ensure_loaded!(module)

        unless function_exported?(module, fun, 1),
          do:
            raise(ExUnit.AssertionError, message: "PropertyDamage.Next.outcomes/1 is not defined")

        apply(module, fun, [listed])
      end
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Open do
      @moduledoc false
      # The amount of the open authorization, or nil.
      use PropertyDamage.Model.Projection

      @impl true
      def init, do: %{open: nil}

      @impl true
      def apply(state, %T.Authorized{amount: amount}), do: %{state | open: amount}
      def apply(state, _event), do: %{state | open: nil}
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Model do
      @moduledoc false
      use PropertyDamage.Next.Model
      alias PropertyDamage.Next.StepSpec

      def steps do
        StepSpec.normalize([
          {T.Authorize, weight: 2},
          {T.Capture,
           when: fn %{state: state} -> state.open != nil end,
           fields: fn %{state: state} -> %{amount: state.open} end}
        ])
      end

      def simulator, do: T.Simulator
      def command_sequence_projection, do: T.Open
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Service do
      @moduledoc false
      @behaviour PropertyDamage.Next.Adapter

      @impl true
      def setup(config, _runtime) do
        {:ok, pending} = Agent.start(fn -> false end)
        {:ok, Map.put(config, :pending, pending)}
      end

      @impl true
      def teardown(%{pending: pending}) do
        if Process.alive?(pending), do: Agent.stop(pending)
        :ok
      end

      @impl true
      def execute(%T.Authorize{amount: amount}, _assigns, context) do
        if rem(amount, 7) == 0 do
          Agent.update(context.pending, fn _ -> true end)
          {:ok, [%T.Declined{amount: amount}]}
        else
          {:ok, [%T.Authorized{amount: amount}]}
        end
      end

      def execute(%T.Capture{amount: amount}, _assigns, context) do
        doubled? = Agent.get_and_update(context.pending, &{&1, false})
        {:ok, [%T.Captured{amount: if(doubled?, do: 2 * amount, else: amount)}]}
      end
    end

  @beams {name, beam}

  {:module, name, beam, _} =
    defmodule Remote do
      @moduledoc false
      # Replays a saved journal in the peer and answers what a failure
      # names: its step and its reason.
      def replay(binary) do
        case PropertyDamage.Next.replay(binary, model: T.Model, adapter: T.Service, config: %{}) do
          {:error, failure} -> {:error, failure.step, failure.reason}
          {:ok, _result} -> :ok
        end
      end
    end

  @beams {name, beam}

  @all_beams @beams

  setup do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: paths})

    on_exit(fn ->
      try do
        :peer.stop(peer)
      catch
        :exit, _ -> :ok
      end
    end)

    %{peer: peer}
  end

  defp failure(seed, shrink) do
    Next.run(
      model: Model,
      adapter: Service,
      config: %{},
      seed: seed,
      max_steps: 10,
      max_plans: 200,
      shrink: shrink
    )
  end

  defp outcome_entries(journal),
    do: Enum.filter(journal.entries, fn {key, _index} -> match?({_leaf, :outcome}, key) end)

  test "a failure's journal, saved with its recorded outcome, replays in a fresh VM to the same failure",
       %{peer: peer} do
    for {name, beam} <- @all_beams do
      assert {:module, ^name} = :peer.call(peer, :code, :load_binary, [name, ~c"nofile", beam])
    end

    rows =
      for seed <- 1..3, shrink <- [false, true] do
        assert {:error, %Failure{} = failure} = failure(seed, shrink)
        assert Enum.any?(outcome_entries(failure.journal), &match?({_key, 2}, &1))

        binary = Journal.to_binary(failure.journal)
        remote = :peer.call(peer, Remote, :replay, [binary], 60_000)
        {remote == {:error, failure.step, failure.reason}, failure}
      end

    same = Enum.count(rows, &elem(&1, 0))
    IO.puts("fresh VM replay: same failure #{same} of #{length(rows)}")

    for {_same, failure} <- rows do
      assert {:events_differ, _key, [%Captured{amount: amount}], [%Captured{amount: booked}]} =
               failure.reason

      assert booked == 2 * amount
    end

    assert same == length(rows)
  end
end
