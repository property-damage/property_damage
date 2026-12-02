defmodule PropertyDamage.Next.UnresolvedValueTest do
  # A command that needs a value the system under test was predicted to
  # mint, but left out of its answer, cannot be sent. Outside the lanes the
  # leaf that should have minted the value is compared first, so the run
  # fails there with a count difference. Inside a lane nothing is compared,
  # so the later command is reached and the execution raises.
  #
  # A ticket service answers every issue with no event at all.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Placeholder}

  defmodule Issued do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct ticket: external()
  end

  defmodule Redeemed do
    @moduledoc false
    defstruct [:ticket]
  end

  defmodule Issue do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct []
  end

  defmodule Redeem do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:ticket]

    def possible?(%{state: state}), do: state.tickets != []

    def generator(state, fields), do: Map.merge(%{ticket: member_of(state.tickets)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    @impl true
    def simulate(%Issue{}, _state), do: [%Issued{}]
    def simulate(%Redeem{ticket: ticket}, _state), do: [%Redeemed{ticket: ticket}]
  end

  defmodule Tickets do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{tickets: []}

    @impl true
    def apply(state, %Issued{ticket: ticket}), do: %{state | tickets: state.tickets ++ [ticket]}
    def apply(state, _event), do: state
  end

  defmodule Model do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.StepSpec

    def steps, do: StepSpec.normalize([Issue, {Redeem, when: &Redeem.possible?/1}])
    def simulator, do: Simulator
    def command_sequence_projection, do: Tickets
  end

  defmodule Service do
    @moduledoc false
    # Answers an issue with no event, and a redeem with its ticket.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(config, _runtime), do: {:ok, config}

    @impl true
    def execute(%Issue{}, _assigns, _context), do: {:ok, []}

    def execute(%Redeem{ticket: ticket}, _assigns, _context),
      do: {:ok, [%Redeemed{ticket: ticket}]}
  end

  @lanes [lanes: 2, lane_steps: 3, max_steps: 0]

  # Whether a lane of `plan` holds a redeem of a ticket an earlier step of
  # the same lane issued.
  defp redeems_in_lane?(plan) do
    Enum.any?(plan.steps, fn
      %{key: {lane, _slot}, command: %Redeem{ticket: %Placeholder{step: {lane, _issued}}}}
      when lane in [1, 2] ->
        true

      _step ->
        false
    end)
  end

  defp run(seed, opts) do
    [model: Model, adapter: Service, seed: seed, max_plans: 1, shrink: false]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  test "a missing value fails at the making leaf outside the lanes, and raises inside them" do
    # Outside the lanes: the issue that should have minted the ticket fails
    # with a count difference, before any redeem needs it.
    assert {:error, %Failure{step: {0, 1}} = failure} = run(1, max_steps: 4)
    assert {:events_differ, {0, 1}, [%Issued{ticket: %Placeholder{}}], []} = failure.reason

    # Inside a lane: the redeem is reached, and its ticket cannot be made
    # concrete.
    seed = Enum.find(1..50, &redeems_in_lane?(Next.plan(Model, &1, @lanes)))
    assert seed, "no seed of 1..50 redeems a ticket issued in its own lane"

    assert {:error, %Failure{step: {lane, _slot}, reason: {:raise, %ArgumentError{} = error}}} =
             run(seed, @lanes)

    assert lane in [1, 2]

    assert error.message =~
             "a value the system under test was predicted to mint is missing from its answer"
  end
end
