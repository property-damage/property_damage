defmodule PropertyDamage.Next.LanesOutcomeScheduleTest do
  # A lane leaf that takes another listed outcome can withhold a later
  # entry of its step: a declined authorization sends no capture. The
  # lane-2 step then has fewer points, and a lane-1 schedule position that
  # named one of the points withheld lies past the step's last point. The
  # plan rebuilt after the outcome keeps that position as stored, so the
  # journal as run holds the schedule that ran.
  #
  # Each lane pays once, as an authorization followed by a capture sent
  # only after an authorization predicted, or recorded, Authorized. The
  # service declines the amounts its config names.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, StepSpec}

  defmodule Authorized do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Declined do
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
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..1_000_000)}, fields)
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.LanesOutcomeScheduleTest, as: T

    @impl true
    def simulate(%T.Authorize{amount: amount}, _state),
      do:
        PropertyDamage.Next.outcomes([
          [%T.Authorized{amount: amount}],
          [%T.Declined{amount: amount}]
        ])

    def simulate(%T.Capture{amount: amount}, _state), do: [%T.Captured{amount: amount}]
  end

  defmodule Cards do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state
  end

  @doc false
  def pay_by_card(%StepSpec{command: Pay}) do
    [
      [
        {Authorize, as: :auth, fields: fn %{parent: pay} -> %{amount: pay.amount} end},
        {Capture,
         when: fn scope -> Command.event?(scope, :auth, Authorized) end,
         fields: fn %{parent: pay} -> %{amount: pay.amount} end}
      ]
    ]
  end

  def pay_by_card(spec), do: spec

  defmodule CardModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.LanesOutcomeScheduleTest, as: T

    def steps, do: [T.Pay] |> StepSpec.normalize() |> StepSpec.rewrite(once(&T.pay_by_card/1))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Cards
  end

  defmodule CardService do
    @moduledoc false
    # Declines an authorization whose amount is in the config's `:decline`
    # list, and tells the config's `:recorder` of each call.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.LanesOutcomeScheduleTest, as: T

    @impl true
    def setup(config, _runtime), do: {:ok, config}

    @impl true
    def execute(command, _assigns, config) do
      if pid = config[:recorder], do: send(pid, {:card_call, command})

      case command do
        %T.Authorize{amount: amount} ->
          if amount in Map.get(config, :decline, []),
            do: {:ok, [%T.Declined{amount: amount}]},
            else: {:ok, [%T.Authorized{amount: amount}]}

        %T.Capture{amount: amount} ->
          {:ok, [%T.Captured{amount: amount}]}
      end
    end
  end

  @lanes [lanes: 2, lane_steps: 1, yields: 1, max_steps: 0]

  # Lane 1's authorization runs first, its yield point names the second
  # point of lane 2's capture, and lane 1's capture runs after lane 2.
  @positions [{0, 0}, {0, 3}, {1, 0}, {1, 0}]

  defp scheduled(seed) do
    drawn = Next.plan(CardModel, seed, @lanes)

    entries =
      for {{i, o}, n} <- Enum.with_index(@positions, 1),
          {part, value} <- [{0, i}, {1, o}],
          reduce: drawn.journal.entries do
        entries ->
          key = {{1, 1}, :schedule, {n, part}}
          {:integer, _stored, _range} = Map.fetch!(entries, key)
          Map.put(entries, key, {:integer, value, 0..value})
      end

    Next.plan(CardModel, %{drawn.journal | entries: entries})
  end

  defp lane_two_authorization(plan) do
    %{leaves: [%{key: key, command: %Authorize{amount: amount}} | _]} =
      Enum.find(plan.steps, &match?(%{key: {2, 1}}, &1))

    {key, amount}
  end

  defp calls(acc \\ []) do
    receive do
      {:card_call, command} -> calls([command | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "the plan rebuilt after lane 2's authorization is declined keeps lane 1's schedule as stored" do
    for seed <- 1..5 do
      plan = scheduled(seed)
      assert {seed, plan.schedule[{1, 1}]} == {seed, @positions}
      {key, _amount} = lane_two_authorization(plan)

      declined = %{plan.journal | entries: Map.put(plan.journal.entries, {key, :outcome}, 2)}
      rebuilt = Next.plan(CardModel, declined)

      # Lane 2 now sends no capture, so its step has two points, and the
      # yield point of lane 1's authorization lies past them.
      assert {seed, length(Enum.find(rebuilt.steps, &match?(%{key: {2, 1}}, &1)).leaves)} ==
               {seed, 1}

      assert {seed, rebuilt.schedule[{1, 1}]} == {seed, @positions}
    end
  end

  test "a run whose lane-2 authorization is declined records the schedule that ran, and its journal replays it" do
    for seed <- 1..5 do
      plan = scheduled(seed)
      {_key, amount} = lane_two_authorization(plan)
      config = %{decline: [amount], recorder: self()}

      assert {:ok, %{journal: as_run}} =
               Next.replay(plan.journal, model: CardModel, adapter: CardService, config: config)

      ran = calls()
      final = Next.plan(CardModel, as_run)
      assert {seed, final.schedule[{1, 1}]} == {seed, @positions}

      assert {:ok, %{journal: again}} =
               Next.replay(as_run, model: CardModel, adapter: CardService, config: config)

      assert {seed, calls()} == {seed, ran}
      assert {seed, again} == {seed, as_run}
    end
  end

  test "control: a run whose authorizations are all approved keeps the schedule it was built with" do
    for seed <- 1..5 do
      plan = scheduled(seed)

      assert {:ok, %{journal: as_run}} =
               Next.replay(plan.journal, model: CardModel, adapter: CardService, config: %{})

      assert {seed, as_run} == {seed, plan.journal}
    end
  end
end
