defmodule PropertyDamage.Next.LanesShrinkTest do
  # The shrinker lowers a schedule value like any other journal entry. A
  # race keeps a step in each lane and a schedule that interleaves them; a
  # failure that one lane reaches on its own shrinks to one lane, or to the
  # schedule that runs lane 1 to its end before lane 2.
  #
  # The race fixture deposits once in the prefix and withdraws once in each
  # lane, each withdrawal yielding once between its check and its apply.
  # With values [v1, v2] for the two parts of the lane-1 withdrawal, the
  # race overdraws the account for [0, 1], [0, 2], [1, 0], [1, 1] and
  # [1, 2], and [0, 0] passes: both checks must run before either apply.
  # Lowering one value at a time from a failing schedule ends at [0, 1] or
  # [1, 0]; it ends at [0, 1] whenever v1 starts at 0.
  #
  # Every lane leaf is compared with its prediction before the checks run,
  # so a seeded overdraw shows first as a withdrawal whose real balance is
  # negative, which no order of the lane leaves predicts. Each such failure
  # is checked against the overdraw check too: folded over the real events
  # of the same plan, `never_overdrawn` still fails.
  use ExUnit.Case, async: true

  @moduletag timeout: 300_000

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Engine.{Native, StreamDataSource}
  alias PropertyDamage.Next.Test.Lanes
  alias PropertyDamage.Next.Test.Lanes.{Adapter, Balance, Deposit, OnceModel, Withdraw}
  alias PropertyDamage.Next.Test.Lanes.Events.Withdrew

  defmodule Recording do
    @moduledoc false
    # The lane adapter, telling the process named by the config key `:test`
    # the events of each leaf as it completes.
    @behaviour PropertyDamage.Next.Adapter

    alias PropertyDamage.Next.Test.Lanes.Adapter

    @impl true
    def setup(config, runtime), do: Adapter.setup(config, runtime)

    @impl true
    def teardown(context), do: Adapter.teardown(context)

    @impl true
    def execute(command, assigns, context),
      do: told(Adapter.execute(command, assigns, context), context)

    defp told({:yield, continuation}, context),
      do: {:yield, fn -> told(continuation.(), context) end}

    defp told({:ok, events} = answer, context) do
      send(context.config.test, {:answered, events})
      answer
    end

    defp told(answer, _context), do: answer
  end

  # A withdrawal of a lane whose real balance is negative, the difference
  # the comparison finds before the overdraw check runs.
  defp overdrawn_difference?(
         {:events_differ, {lane, _slot}, _predicted, [%Withdrew{balance: balance}]}
       ),
       do: lane in [1, 2] and balance < 0

  defp overdrawn_difference?(_reason), do: false

  # The overdraw check on the real events of the failure's plan, replayed
  # and folded in the order the leaves completed.
  defp overdraw_check_fails?(failure, config, engine) do
    Next.replay(failure.journal,
      model: OnceModel,
      adapter: Recording,
      config: Map.put(config, :test, self()),
      engine: engine
    )

    state = Enum.reduce(answered([]), Balance.init(), &Balance.apply(&2, &1))

    try do
      Balance.never_overdrawn(state, nil)
      false
    rescue
      PropertyDamage.CheckFailed -> true
    end
  end

  defp answered(acc) do
    receive do
      {:answered, events} -> answered(acc ++ events)
    after
      0 -> acc
    end
  end

  @once [
    model: OnceModel,
    adapter: Adapter,
    max_steps: 1,
    lanes: 2,
    lane_steps: 1,
    yields: 1,
    max_plans: 200
  ]

  defp lanes_with_steps(plan),
    do: plan.steps |> Enum.map(&elem(&1.key, 0)) |> Enum.filter(&(&1 > 0)) |> Enum.uniq()

  defp all_zero?(schedule),
    do: schedule |> Map.values() |> List.flatten() |> Enum.all?(&(&1 == 0))

  for engine <- [Native, StreamDataSource] do
    @engine engine

    if engine == StreamDataSource, do: @tag(:patched_stream_data)

    test "a schedule value the race does not need is lowered, to a smallest failing schedule, the race showing as a negative balance no order of the lanes predicts, on #{inspect(engine)}" do
      results =
        for seed <- 1..20 do
          config = %{bug: :race}

          assert {:error, failure} =
                   Next.run(@once ++ [seed: seed, engine: @engine, config: config])

          %{{1, 1} => original} = Lanes.schedule_of(failure.original.journal)
          %{{1, 1} => final} = Lanes.schedule_of(failure.journal)

          assert Lanes.get(failure.plan, :schedule) == %{{1, 1} => final}

          assert [
                   %{key: {0, 1}, command: %Deposit{amount: 1}},
                   %{key: {1, 1}, command: %Withdraw{amount: 1}},
                   %{key: {2, 1}, command: %Withdraw{amount: 1}}
                 ] = Enum.sort_by(failure.plan.steps, & &1.key)

          assert {seed, overdrawn_difference?(failure.reason)} == {seed, true}
          assert {seed, overdrawn_difference?(failure.original.reason)} == {seed, true}
          assert {seed, overdraw_check_fails?(failure, config, @engine)} == {seed, true}
          assert {seed, overdraw_check_fails?(failure, %{}, @engine)} == {seed, false}

          # No value rose, the final schedule is one from which lowering any
          # one value passes, and a start at v1 = 0 ends at the smallest.
          assert {seed, Enum.zip_with(final, original, &(&1 <= &2))} == {seed, [true, true]}
          assert {seed, final} in [{seed, [0, 1]}, {seed, [1, 0]}]
          if hd(original) == 0, do: assert({seed, final} == {seed, [0, 1]})

          if original not in [[0, 1], [1, 0]],
            do: assert({seed, final < original} == {seed, true})

          assert {:error, again} =
                   Next.replay(failure.journal,
                     model: OnceModel,
                     adapter: Adapter,
                     config: config,
                     engine: @engine
                   )

          assert again.step == failure.step
          assert again.reason == failure.reason

          {original, final}
        end

      # Some seed's first failing plan held a value the race did not need.
      assert Enum.any?(results, fn {original, final} -> final < original end)
    end
  end

  test "on the final plan of a race, the schedule of all zeros passes and each smallest failing schedule fails" do
    assert {:error, failure} = Next.run(@once ++ [seed: 1, config: %{bug: :race}])

    for {values, expected} <- [{[0, 0], :ok}, {[0, 1], :error}, {[1, 0], :error}] do
      journal = Lanes.with_schedule(failure.journal, %{{1, 1} => values})

      result =
        Next.replay(journal, model: OnceModel, adapter: Adapter, config: %{bug: :race})

      assert {values, elem(result, 0)} == {values, expected}
    end
  end

  for engine <- [Native, StreamDataSource] do
    @engine engine

    if engine == StreamDataSource, do: @tag(:patched_stream_data)

    test "a failure one lane reaches alone, a negative balance its prediction does not hold, shrinks to one lane or to a schedule of zeros, on #{inspect(engine)}" do
      for seed <- 1..10 do
        config = %{bug: :full_twice}

        assert {:error, failure} =
                 Next.run(@once ++ [seed: seed, engine: @engine, config: config])

        assert {seed, overdrawn_difference?(failure.reason)} == {seed, true}
        assert {seed, overdraw_check_fails?(failure, config, @engine)} == {seed, true}
        assert {seed, overdraw_check_fails?(failure, %{}, @engine)} == {seed, false}
        schedule = Lanes.get(failure.plan, :schedule)
        lanes = lanes_with_steps(failure.plan)

        assert {seed, length(lanes) < 2 or all_zero?(schedule)} == {seed, true}
      end
    end

    if engine == StreamDataSource, do: @tag(:patched_stream_data)

    test "a race keeps a step in each lane and a schedule that is not all zeros, on #{inspect(engine)}" do
      for seed <- 1..5 do
        assert {:error, failure} =
                 Next.run(
                   model: Lanes.Model,
                   adapter: Adapter,
                   seed: seed,
                   max_steps: 4,
                   lanes: 2,
                   lane_steps: 3,
                   yields: 1,
                   max_plans: 500,
                   engine: @engine,
                   config: %{bug: :race}
                 )

        schedule = Lanes.get(failure.plan, :schedule)

        assert {seed, Enum.sort(lanes_with_steps(failure.plan))} == {seed, [1, 2]}
        assert {seed, all_zero?(schedule)} == {seed, false}
      end
    end
  end
end
