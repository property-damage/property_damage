defmodule PropertyDamage.Next.LanesLeafScheduleTest do
  # In a plan with two lanes of a model whose steps have alternatives, each
  # leaf of a lane step is a point of the schedule, and so is each yield of
  # a leaf. Each point of a lane-1 step has a position `{i, o}`: it runs
  # before point `o` of the lane-2 step in slot `i + 1`, counting that
  # step's points over its leaves, or after lane 2 when `i` is the number of
  # lane slots. Positions are drawn into the journal under the step's key,
  # numbered by point across its leaves.
  #
  # The tests read the order of the calls the adapter received, each call
  # named by its lane and command.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Journal
  alias PropertyDamage.Next.Test.CardLanes
  alias PropertyDamage.Next.Test.CardPayments.{Authorize, Capture, Model}
  alias PropertyDamage.Next.Test.Lanes
  alias PropertyDamage.Next.Test.Lanes.RecordingEngine

  @moduletag timeout: 300_000

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]

  # One step in each lane and no prefix.
  @one_each [max_steps: 0, lanes: 2, lane_steps: 1, yields: 1]

  defp both_lanes?(plan), do: CardLanes.lane(plan, 1) != [] and CardLanes.lane(plan, 2) != []

  defp schedule_keys(journal),
    do: journal.entries |> Map.keys() |> Enum.filter(&match?({_owner, :schedule, _point}, &1))

  # The schedule entries the journal must hold for `plan`, each with the
  # range it is drawn from. A yield point, and the first point of a step's
  # first leaf, draw from `{0, 0}`; the first point of each later leaf
  # draws at or after the first point of the leaf before it.
  defp expected_entries(plan, journal) do
    %{steps: lane_steps, yields: yields} = journal.lanes

    lane_two =
      Map.new(CardLanes.lane(plan, 2), fn %{key: {2, slot}} = step ->
        {slot, length(CardLanes.leaves(step)) * (yields + 1)}
      end)

    for step <- CardLanes.lane(plan, 1), reduce: %{} do
      entries ->
        {entries, _start} =
          for {key, n} <- CardLanes.points(plan, step.key), reduce: {entries, {0, 0}} do
            {entries, start} ->
              {:integer, i, _range} = Map.fetch!(journal.entries, {key, :schedule, {n, 0}})
              {:integer, o, _range} = Map.fetch!(journal.entries, {key, :schedule, {n, 1}})
              leaf_start? = rem(n - 1, yields + 1) == 0
              {low_i, low_o} = if leaf_start?, do: start, else: {0, 0}
              low = if i == low_i, do: low_o, else: 0
              points = if i < lane_steps, do: Map.get(lane_two, i + 1, 0), else: 0

              entries =
                entries
                |> Map.put({key, :schedule, {n, 0}}, low_i..lane_steps)
                |> Map.put({key, :schedule, {n, 1}}, low..max(points - 1, 0))

              {entries, if(leaf_start?, do: {i, o}, else: start)}
          end

        entries
    end
  end

  defp leaf_modules(step), do: Enum.map(CardLanes.leaves(step), & &1.command.__struct__)

  # A seed whose plan, built with `opts`, satisfies `predicate`.
  defp seed_where(opts, predicate) do
    seed = Enum.find(1..2_000, &predicate.(Next.plan(Model, &1, opts)))
    assert is_integer(seed), "no seed in 1..2000 builds the plan this test needs"
    seed
  end

  # A plan with one step in each lane, each run as an authorization and a
  # capture, the two authorizations of different amounts so that every
  # call names its lane.
  defp authorize_and_capture_each do
    seed =
      seed_where(@one_each, fn plan ->
        with [one] <- CardLanes.lane(plan, 1),
             [two] <- CardLanes.lane(plan, 2),
             [Authorize, Capture] <- leaf_modules(one),
             [Authorize, Capture] <- leaf_modules(two) do
          hd(one.leaves).command.amount != hd(two.leaves).command.amount
        else
          _other -> false
        end
      end)

    Next.plan(Model, seed, @one_each)
  end

  # Replays `journal` against the correct service with `config`, and names
  # each logged point by its lane and command.
  defp replay_trace(plan, journal, config \\ %{}) do
    config = Map.put(config, :log, self())

    assert {:ok, _} =
             Next.replay(journal, model: Model, adapter: CardLanes.Adapter, config: config)

    assert [log] = CardLanes.executions()
    CardLanes.trace(plan, log)
  end

  describe "drawing the schedule" do
    test "a lane-1 step has one position per point of its leaves, as many as its leaves times yields + 1" do
      for seed <- 1..30 do
        plan = Next.plan(Model, seed, @lanes)
        assert both_lanes?(plan)
        lane_one = CardLanes.lane(plan, 1)

        assert plan.schedule |> Map.keys() |> Enum.sort() == Enum.map(lane_one, & &1.key)

        for step <- lane_one do
          positions = Map.fetch!(plan.schedule, step.key)

          assert {seed, length(positions)} == {seed, length(CardLanes.leaves(step)) * 2}
          assert positions == CardLanes.positions(plan, plan.journal, step.key)
        end
      end
    end

    test "the journal holds two entries per point of each lane-1 step, under the step's key, in their ranges" do
      for seed <- 1..30 do
        plan = Next.plan(Model, seed, @lanes)
        expected = expected_entries(plan, plan.journal)

        assert {seed, Enum.sort(schedule_keys(plan.journal))} ==
                 {seed, expected |> Map.keys() |> Enum.sort()}

        for {key, range} <- expected do
          assert {:integer, value, ^range} = Map.fetch!(plan.journal.entries, key)
          assert value in range
        end
      end
    end

    test "the positions are drawn last, by lane-1 step and point, the slot before the offset" do
      for seed <- 1..10 do
        Lanes.drawn_keys()
        plan = Next.plan(Model, seed, [engine: RecordingEngine] ++ @lanes)
        drawn = Lanes.drawn_keys()

        expected =
          for step <- CardLanes.lane(plan, 1),
              {key, n} <- CardLanes.points(plan, step.key),
              part <- [0, 1],
              do: {key, :schedule, {n, part}}

        assert expected != []
        assert Enum.take(drawn, -length(expected)) == expected
        refute Enum.any?(Enum.drop(drawn, -length(expected)), &match?({_, :schedule, _}, &1))
      end
    end

    test "the same seed and options build the same steps, schedule and journal" do
      for seed <- 1..10 do
        first = Next.plan(Model, seed, @lanes)
        again = Next.plan(Model, seed, @lanes)

        assert first.steps == again.steps
        assert first.schedule == again.schedule
        assert first.journal == again.journal
      end
    end
  end

  describe "running the schedule" do
    test "with every position {0, 0}, the prefix runs, then lane 1 to its end, then lane 2" do
      for seed <- 1..10 do
        plan = Next.plan(Model, seed, @lanes)

        zeros =
          Map.new(CardLanes.lane(plan, 1), fn step ->
            {step.key, List.duplicate({0, 0}, length(CardLanes.points(plan, step.key)))}
          end)

        journal = CardLanes.with_positions(plan.journal, plan, zeros)
        assert Next.plan(Model, journal).schedule == zeros

        expected =
          for lane <- [0, 1, 2],
              step <- CardLanes.lane(plan, lane),
              leaf <- CardLanes.leaves(step),
              do: leaf.command

        assert {:ok, _} =
                 Next.replay(journal,
                   model: Model,
                   adapter: CardLanes.Adapter,
                   config: %{log: self()}
                 )

        assert [log] = CardLanes.executions()
        calls = CardLanes.calls(log)

        assert {seed, length(calls)} == {seed, length(expected)}

        assert {seed,
                Enum.all?(Enum.zip(expected, calls), fn {l, {c, _answer}} ->
                  CardLanes.matches?(l, c)
                end)} ==
                 {seed, true}
      end
    end

    test "a lane-1 leaf runs between two leaves of a lane-2 step" do
      plan = authorize_and_capture_each()

      journal =
        CardLanes.with_positions(plan.journal, plan, %{{1, 1} => List.duplicate({0, 1}, 4)})

      assert replay_trace(plan, journal) == [
               {:call, {2, Authorize}},
               {:call, {1, Authorize}},
               {:call, {1, Capture}},
               {:call, {2, Capture}}
             ]
    end

    test "a lane-2 leaf runs between two leaves of a lane-1 step" do
      plan = authorize_and_capture_each()

      journal =
        CardLanes.with_positions(plan.journal, plan, %{
          {1, 1} => [{0, 0}, {0, 0}, {0, 2}, {0, 2}]
        })

      assert replay_trace(plan, journal) == [
               {:call, {1, Authorize}},
               {:call, {2, Authorize}},
               {:call, {1, Capture}},
               {:call, {2, Capture}}
             ]
    end

    test "a lane-1 point positioned on a lane-2 leaf's yield runs before that leaf resumes" do
      plan = authorize_and_capture_each()

      journal =
        CardLanes.with_positions(plan.journal, plan, %{{1, 1} => List.duplicate({0, 1}, 4)})

      assert replay_trace(plan, journal, %{yields: %{Authorize => 1}}) == [
               {:call, {2, Authorize}},
               {:yield, {2, Authorize}},
               {:call, {1, Authorize}},
               {:yield, {1, Authorize}},
               {:resume, {1, Authorize}},
               {:call, {1, Capture}},
               {:resume, {2, Authorize}},
               {:call, {2, Capture}}
             ]
    end

    test "a lane-1 point after lane 2's last slot runs after every lane-2 point" do
      plan = authorize_and_capture_each()

      journal =
        CardLanes.with_positions(plan.journal, plan, %{
          {1, 1} => [{0, 0}, {0, 0}, {1, 0}, {1, 0}]
        })

      assert replay_trace(plan, journal) == [
               {:call, {1, Authorize}},
               {:call, {2, Authorize}},
               {:call, {2, Capture}},
               {:call, {1, Capture}}
             ]
    end
  end

  describe "a saved journal" do
    test "rebuilds the same steps and schedule after a round trip through its binary" do
      for seed <- 1..20 do
        plan = Next.plan(Model, seed, @lanes)
        loaded = plan.journal |> Journal.to_binary() |> Journal.from_binary(model: Model)
        rebuilt = Next.plan(Model, loaded)

        assert loaded == plan.journal
        assert rebuilt.steps == plan.steps
        assert rebuilt.schedule == plan.schedule

        for step <- CardLanes.lane(plan, 1) do
          assert length(Map.fetch!(rebuilt.schedule, step.key)) ==
                   length(CardLanes.leaves(step)) * 2
        end
      end
    end

    test "holding a schedule entry of a whole lane-1 step is refused when its plan is rebuilt" do
      plan = Next.plan(Model, 1, @lanes)
      assert both_lanes?(plan)

      # The entries a plan with two lanes held before each leaf had its own
      # points: one integer per point of each lane-1 step, under its key.
      step_entries =
        for %{key: key} <- CardLanes.lane(plan, 1),
            point <- 1..2,
            into: %{},
            do: {{key, :schedule, point}, {:integer, 0, 0..6}}

      entries =
        plan.journal.entries |> Map.drop(schedule_keys(plan.journal)) |> Map.merge(step_entries)

      journal = %{plan.journal | entries: entries}
      binary = Journal.to_binary(journal)

      assert Journal.from_binary(binary, model: Model) == journal

      for rebuild <- [
            fn -> Next.plan(Model, journal) end,
            fn -> Next.replay(journal, model: Model, adapter: CardLanes.Adapter) end,
            fn -> Next.replay(binary, model: Model, adapter: CardLanes.Adapter) end
          ] do
        error = assert_raise ArgumentError, rebuild
        assert Exception.message(error) =~ "schedule"
      end
    end
  end
end
