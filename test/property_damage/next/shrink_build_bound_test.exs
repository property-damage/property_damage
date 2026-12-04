defmodule PropertyDamage.Next.ShrinkBuildBoundTest do
  # A shrink builds a bounded number of plans. The count is the number of
  # calls of `PropertyDamage.Next.Generation.trace/4`, which every plan
  # build makes, read with call-count tracing, so it needs no option of the
  # engine. A shrink that repeats one candidate for ever builds thousands
  # of plans a second while it spends no run.
  #
  # The bound is K * (max_shrink_runs + 1) builds for a whole run, plan
  # generation before the failure included. On the 20 seeds of the fixture
  # with `max_shrink_runs: 25`, the shrinks that end build 11 to 45 plans,
  # at most 2.13 per execution (`shrink_runs + 1` counts the closing one).
  # K is 9, at least four times that.
  #
  # The engine runs in a task. The test reads the count every 10 ms and
  # shuts the task down when the count passes the bound, so a run that does
  # not end fails the test within a fraction of a second and names its seed.
  use ExUnit.Case, async: false

  Code.require_file("shrink_progress_fixtures.exs", __DIR__)

  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Generation
  alias PropertyDamage.Next.Test.ShrinkProgress.Helpers, as: H

  @moduletag timeout: 300_000

  @max_runs 25
  @k 9
  @bound @k * (@max_runs + 1)
  @mfa {Generation, :trace, 4}

  setup do
    Code.ensure_loaded!(Generation)
    _matched = :erlang.trace_pattern(@mfa, true, [:call_count])
    on_exit(fn -> :erlang.trace_pattern(@mfa, false, [:call_count]) end)
    :ok
  end

  defp builds do
    {:call_count, count} = :erlang.trace_info(@mfa, :call_count)
    count
  end

  # `{:returned, result, builds}`, `{:over, builds}` when the count passed
  # the bound, or `{:hung, builds}` when the run neither ended nor passed it
  # in `H.timeout_ms/0`.
  defp counted_run(seed) do
    :erlang.trace_pattern(@mfa, :restart, [:call_count])
    task = Task.async(fn -> H.run(seed, extra: [max_shrink_runs: @max_runs]) end)
    deadline = System.monotonic_time(:millisecond) + H.timeout_ms()
    watch(task, deadline)
  end

  defp watch(task, deadline) do
    case Task.yield(task, 10) do
      {:ok, result} ->
        {:returned, result, builds()}

      nil ->
        cond do
          builds() > @bound ->
            Task.shutdown(task, :brutal_kill)
            {:over, builds()}

          System.monotonic_time(:millisecond) > deadline ->
            Task.shutdown(task, :brutal_kill)
            {:hung, builds()}

          true ->
            watch(task, deadline)
        end
    end
  end

  test "with max_shrink_runs 25 a run builds at most 9 times 26 plans, on every seed" do
    outcomes = for seed <- H.seeds(), do: {seed, counted_run(seed)}

    within =
      for {seed, {:returned, {:error, %Failure{}}, count}} <- outcomes,
          count <= @bound,
          do: {seed, count}

    over = for {seed, {kind, count}} <- outcomes, kind in [:over, :hung], do: {seed, count}

    IO.puts(
      "plan builds under #{@bound}: #{length(within)} of #{length(outcomes)}; " <>
        "most builds by a run that ended: #{within |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)}"
    )

    {first_seed, first_builds} = List.first(over, {nil, nil})

    assert over == [],
           "seed #{first_seed} built more than #{@bound} plans (#{first_builds} builds) " <>
             "and the shrink had not returned (seeds: #{inspect(Enum.map(over, &elem(&1, 0)))})"

    assert length(within) == length(outcomes)
  end
end
