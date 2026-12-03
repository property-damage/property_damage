defmodule PropertyDamage.Next.LanesOutcomesTest do
  # Listed outcomes in a plan with two lanes. A payment runs as an
  # authorization, then a capture sent only when the authorization is
  # predicted, or recorded, to be Authorized. The simulator lists Authorized
  # first and Declined second; the card service declines every amount
  # divisible by 7. Each lane holds one payment and the prefix none, so a
  # capture that follows a decline follows one of the other lane.
  #
  # PD assumes Authorized; when the service declines a lane leaf, PD records
  # the second outcome for that leaf, rebuilds the plan from the journal,
  # keeps the schedule as run and the leaves already sent in both lanes, and
  # goes on. The faulty service books the next capture after a decline for
  # double its amount; its control is the correct service. Each probe runs a
  # saved list of seeds, prints its counts and asserts its floor. Every
  # adapter call carries a value minted once per leaf, so a leaf sent twice
  # would show as one value sent twice.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Failure, StepSpec}
  alias PropertyDamage.Next.Test.LanePredictions

  @moduletag timeout: 1_800_000

  @lanes [lanes: 2, lane_steps: 1, yields: 1, max_steps: 0]
  @declining Enum.to_list(1..60)
  @faulty Enum.to_list(1..20)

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
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount, :ref]
    def generator(_state, fields), do: Map.merge(%{ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount, :ref]
    def generator(_state, fields), do: Map.merge(%{ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.LanesOutcomesTest, as: T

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
    # The captured amounts and the number of declines.
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.LanesOutcomesTest, as: T

    @impl true
    def init, do: %{captured: [], declined: 0}

    @impl true
    def apply(state, %T.Captured{amount: amount}),
      do: %{state | captured: state.captured ++ [amount]}

    def apply(state, %T.Declined{}), do: %{state | declined: state.declined + 1}
    def apply(state, _event), do: state
  end

  defmodule CardModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.LanesOutcomesTest, as: T

    def steps, do: [T.Pay] |> StepSpec.normalize() |> StepSpec.rewrite(once(&T.pay_by_card/1))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Cards
  end

  defmodule CardService do
    @moduledoc false
    # Declines an amount divisible by 7. With `bug: :double_after_decline`
    # it books the next capture after a decline for double its amount. Tells
    # the recorder of every call.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.LanesOutcomesTest, as: T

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
    def execute(command, _assigns, context) do
      if pid = context[:recorder], do: send(pid, {:lane_card_call, command})
      {:ok, answer(command, context)}
    end

    defp answer(%T.Authorize{amount: amount}, context) do
      if rem(amount, 7) == 0 do
        Agent.update(context.pending, fn _ -> true end)
        [%T.Declined{amount: amount}]
      else
        [%T.Authorized{amount: amount}]
      end
    end

    defp answer(%T.Capture{amount: amount}, context) do
      doubled? = context[:bug] == :double_after_decline and Agent.get(context.pending, & &1)
      Agent.update(context.pending, fn _ -> false end)
      [%T.Captured{amount: if(doubled?, do: 2 * amount, else: amount)}]
    end
  end

  @doc false
  def pay_by_card(%StepSpec{command: Pay}) do
    [
      [
        {Authorize, as: :auth, fields: fn %{parent: pay} -> %{amount: pay.amount} end},
        {Capture,
         when: fn scope -> Command.event?(scope, :auth, Authorized) end,
         fields: fn scope -> %{amount: Command.event(scope, :auth, Authorized).amount} end}
      ]
    ]
  end

  def pay_by_card(spec), do: spec

  @correct %{}
  @buggy %{bug: :double_after_decline}

  # Runs `fun`, failing the test when PD refuses the plan with two lanes.
  defp built(fun) do
    fun.()
  rescue
    error in ArgumentError ->
      flunk(
        "PD refused a plan with two lanes of a model that lists outcomes: " <>
          Exception.message(error)
      )
  end

  defp run(config, seed, opts) do
    built(fn ->
      [
        model: CardModel,
        adapter: CardService,
        config: Map.put(config, :recorder, self()),
        seed: seed
      ]
      |> Keyword.merge(@lanes)
      |> Keyword.merge(opts)
      |> Next.run()
    end)
  end

  defp replay(journal, config \\ @correct) do
    built(fn ->
      Next.replay(journal,
        model: CardModel,
        adapter: CardService,
        config: Map.put(config, :recorder, self())
      )
    end)
  end

  defp plan(seed_or_journal),
    do: built(fn -> Next.plan(CardModel, seed_or_journal, plan_opts(seed_or_journal)) end)

  defp plan_opts(seed) when is_integer(seed), do: @lanes
  defp plan_opts(_journal), do: []

  defp card_calls(acc \\ []) do
    receive do
      {:lane_card_call, command} -> card_calls([command | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp unsent(command), do: %{command | ref: nil}

  # The plan, the journal as run and the calls of plan 1 of `seed` against
  # the correct service.
  defp as_run(seed) do
    generated = plan(seed)
    card_calls()
    assert {:ok, %{plans: 1, journal: as_run}} = replay(generated.journal)
    {generated, as_run, card_calls()}
  end

  # The leaves of `plan` in the order they run when no leaf yields: the
  # prefix, then the lanes as the schedule interleaves them.
  defp run_order(plan) do
    prefix = for leaf <- LanePredictions.lane_leaves(plan, 0), do: leaf.key
    Enum.map(prefix ++ LanePredictions.first_points(plan), &LanePredictions.leaf(plan, &1))
  end

  # The leaves a journal records another outcome for, with the index, in
  # the order the plan rebuilt from it runs them.
  defp taken(journal) do
    order = journal |> plan() |> run_order() |> Enum.map(& &1.key)

    journal.entries
    |> Enum.filter(fn {key, index} -> match?({_leaf, :outcome}, key) and index != 1 end)
    |> Enum.map(fn {{leaf, :outcome}, index} -> {leaf, index} end)
    |> Enum.sort_by(fn {leaf, _index} -> Enum.find_index(order, &(&1 == leaf)) end)
  end

  defp lane_of(plan, key), do: plan |> LanePredictions.leaf(key) |> Map.fetch!(:step) |> elem(0)

  # The leaves of `plan` up to and including `key` in run order, each as its
  # key and command, and the schedule positions of the points of those of
  # lane 1.
  defp sent(plan, key) do
    leaves = run_order(plan)
    index = Enum.find_index(leaves, &(&1.key == key))
    assert index, "leaf #{inspect(key)} is not in the plan"
    sent = Enum.take(leaves, index + 1)
    yields = plan.journal.lanes.yields

    positions =
      for %{step: {1, _slot} = step, key: leaf} <- sent do
        k =
          plan
          |> LanePredictions.steps(1)
          |> Enum.find(&(&1.key == step))
          |> LanePredictions.leaves()
          |> Enum.find_index(&(&1.key == leaf))

        {leaf, plan.schedule |> Map.fetch!(step) |> Enum.slice(k * (yields + 1), yields + 1)}
      end

    {Enum.map(sent, &{&1.key, &1.command}), positions}
  end

  # Whether a failure is the seeded fault after a decline in the other lane:
  # a capture leaf whose real amount is double the predicted one, in a lane
  # whose other lane holds a leaf recorded as Declined.
  defp doubled_after_other_lane?(
         %Failure{reason: {:events_differ, key, predicted, real}} = failure
       ) do
    plan = plan(failure.journal)

    with [%Captured{amount: amount}] <- predicted,
         [%Captured{amount: booked}] <- real,
         %{command: %Capture{}, step: {lane, _slot}} <- LanePredictions.leaf(plan, key) do
      declined_lanes = for {leaf, 2} <- taken(failure.journal), do: lane_of(plan, leaf)
      booked == 2 * amount and (3 - lane) in declined_lanes
    else
      _other -> false
    end
  end

  defp doubled_after_other_lane?(_failure), do: false

  # The report's outcome rows, read without naming the field in code.
  defp outcome_rows(report) do
    case report |> Map.to_list() |> List.keyfind(:outcomes, 0) do
      {:outcomes, rows} -> rows
      nil -> flunk("PropertyDamage.Next.Report has no outcomes field")
    end
  end

  # The report rows a journal as run gives: per outcome of an
  # authorization, the leaves of the plan rebuilt from it that recorded it.
  defp recount(as_run) do
    counts =
      as_run
      |> plan()
      |> run_order()
      |> Enum.filter(&match?(%Authorize{}, &1.command))
      |> Enum.frequencies_by(&Map.get(as_run.entries, {&1.key, :outcome}, 1))

    for {events, outcome} <- Enum.with_index([[Authorized], [Declined]], 1) do
      %{command: Authorize, outcome: outcome, events: events, count: Map.get(counts, outcome, 0)}
    end
  end

  describe "a correct service that declines some authorizations in either lane" do
    test "fails no plan, plans take the declined outcome at a lane leaf, and the report counts the lane leaves" do
      rows =
        for seed <- @declining do
          result = run(@correct, seed, max_plans: 1, shrink: false)
          {_generated, as_run, _calls} = as_run(seed)
          {seed, result, as_run}
        end

      failed = for {seed, {:error, _}, _} <- rows, do: seed

      took =
        for {seed, _result, as_run} <- rows,
            plan = plan(as_run),
            Enum.any?(taken(as_run), fn {leaf, _index} -> lane_of(plan, leaf) in [1, 2] end),
            do: seed

      counted =
        for {seed, {:ok, report}, as_run} <- rows,
            outcome_rows(report) == recount(as_run),
            do: seed

      IO.puts(
        "outcomes in lanes, correct service: failed #{length(failed)} of #{length(@declining)}; " <>
          "took another outcome at a lane leaf #{length(took)} of #{length(@declining)}; " <>
          "report counts equal to the journals as run #{length(counted)} of #{length(@declining)}"
      )

      assert failed == []
      assert took != []
      assert length(counted) == length(@declining)
    end

    test "each change of outcome keeps the schedule as run and the leaves already sent in both lanes" do
      counts =
        for seed <- @declining do
          {generated, as_run, calls} = as_run(seed)
          final = plan(as_run)

          # The service received exactly the leaves of the plan rebuilt from
          # the journal as run, in the order that plan runs them, each once.
          assert {seed, Enum.map(calls, &unsent/1)} ==
                   {seed, Enum.map(run_order(final), &unsent(&1.command))}

          changes = taken(as_run)

          last =
            Enum.reduce(changes, generated, fn {leaf, index}, before ->
              entries = Map.put(before.journal.entries, {leaf, :outcome}, index)
              rebuilt = plan(%{before.journal | entries: entries})
              assert {seed, leaf, sent(rebuilt, leaf)} == {seed, leaf, sent(before, leaf)}

              assert rebuilt.predicted[leaf] == [
                       %Declined{amount: LanePredictions.leaf(rebuilt, leaf).command.amount}
                     ]

              rebuilt
            end)

          assert run_order(last) == run_order(final)
          length(changes)
        end

      IO.puts(
        "outcomes in lanes: #{Enum.sum(counts)} changes of outcome over #{length(@declining)} " <>
          "plans, each keeping the schedule as run and the leaves sent"
      )

      assert Enum.sum(counts) > 0
    end

    test "a replay of a journal that records an outcome at a lane leaf predicts that outcome there" do
      rows =
        for seed <- @declining,
            {_generated, as_run, _calls} = as_run(seed),
            {leaf, 2} <- taken(as_run) do
          replayed = plan(as_run)
          amount = LanePredictions.leaf(replayed, leaf).command.amount
          assert {:ok, %{journal: again}} = replay(as_run)
          card_calls()
          {replayed.predicted[leaf] == [%Declined{amount: amount}], again == as_run}
        end

      IO.puts(
        "outcomes in lanes, replayed journals: predicted the recorded outcome " <>
          "#{Enum.count(rows, &elem(&1, 0))} of #{length(rows)}; journal unchanged " <>
          "#{Enum.count(rows, &elem(&1, 1))} of #{length(rows)}"
      )

      assert rows != []
      assert Enum.all?(rows, &(&1 == {true, true}))
    end
  end

  describe "a service that books the next capture after a decline for double" do
    test "the fault, which shows only after a decline in the other lane, is found on every seed" do
      results = for seed <- @faulty, do: run(@buggy, seed, max_plans: 200, shrink: false)
      card_calls()
      found = Enum.count(results, &match?({:error, %Failure{}}, &1))

      doubled =
        Enum.count(
          results,
          &(match?({:error, %Failure{}}, &1) and doubled_after_other_lane?(elem(&1, 1)))
        )

      IO.puts(
        "outcomes in lanes, double after a decline in the other lane: failed #{found} of " <>
          "#{length(@faulty)}, the doubled capture #{doubled} of #{length(@faulty)}"
      )

      assert doubled == length(@faulty)
    end

    test "control: the correct service fails on no seed" do
      failed =
        Enum.count(
          @faulty,
          &match?({:error, _}, run(@correct, &1, max_plans: 200, shrink: false))
        )

      card_calls()
      IO.puts("outcomes in lanes, correct service: failed #{failed} of #{length(@faulty)}")
      assert failed == 0
    end
  end

  describe "the leaves a run sends" do
    test "no leaf is sent twice, over the declining and the faulty probes" do
      declining =
        for seed <- @declining do
          run(@correct, seed, max_plans: 1, shrink: false)
          {_generated, as_run, _calls} = as_run(seed)
          {card_calls(), length(taken(as_run))}
        end

      faulty =
        for seed <- @faulty do
          result = run(@buggy, seed, max_plans: 200, shrink: false)

          taken =
            case result do
              {:error, %Failure{journal: journal}} -> length(taken(journal))
              {:ok, _report} -> 0
            end

          {card_calls(), taken}
        end

      rows = declining ++ faulty
      sent = rows |> Enum.flat_map(&elem(&1, 0)) |> Enum.frequencies_by(& &1.ref)
      most = sent |> Map.values() |> Enum.max(fn -> 0 end)
      taken = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "outcomes in lanes: #{map_size(sent)} leaves sent, at most #{most} call per leaf, " <>
          "#{taken} other outcomes taken"
      )

      assert taken > 0
      assert most == 1
    end
  end

  describe "a model that lists outcomes, with two lanes" do
    test "builds with plan/3, runs with run/1 and replays with replay/2 without raising" do
      opts = [lanes: 2, lane_steps: 3, yields: 1, max_steps: 2]

      plan = built(fn -> Next.plan(CardModel, 1, opts) end)
      assert Enum.any?(Map.keys(plan.outcomes), &(lane_of(plan, &1) in [1, 2]))

      assert {:ok, _report} =
               built(fn ->
                 Next.run(
                   [model: CardModel, adapter: CardService, config: %{}, seed: 1, max_plans: 5] ++
                     opts
                 )
               end)

      assert {:ok, _result} =
               built(fn -> Next.replay(plan.journal, model: CardModel, adapter: CardService) end)
    end

    test "control: the same model builds and runs with one lane" do
      plan = Next.plan(CardModel, 1, max_steps: 4)
      assert plan.outcomes != %{}

      assert {:ok, _report} =
               Next.run(
                 model: CardModel,
                 adapter: CardService,
                 seed: 1,
                 max_steps: 4,
                 max_plans: 5
               )
    end
  end
end
