defmodule PropertyDamage.Next.ShrinkTimeLimitTest do
  # `max_shrink_time` stops the shrink after a number of milliseconds of its
  # clock. The clock is injected (`Next.run/2`, the `:clock` key): an agent
  # that the adapter's `setup/2` advances by 10 for each plan execution, so
  # the counts are exact. With a limit of 55, executions start at elapsed 0,
  # 10, 20, 30, 40 and 50 (six runs), and the check at 60 stops the shrink.
  #
  # Each probe runs seeds 1 to 20 and prints its counts. Run time: about 5
  # seconds.
  use ExUnit.Case, async: false

  Code.require_file("shrink_budget_fixtures.exs", __DIR__)

  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkBudget, as: B

  @moduletag timeout: 900_000

  @notice "Shrinking stopped after 60 ms (max_shrink_time). " <>
            "The plan may shrink further; raise max_shrink_time or remove it."

  setup_all do
    {:ok, entry: B.entry!()}
  end

  defp last_line(failure) do
    failure |> Failure.format() |> String.trim_trailing() |> String.split("\n") |> List.last()
  end

  test "a time limit of 55 ms stops the shrink after six runs, at 60 ms", %{entry: entry} do
    results =
      B.map_seeds(B.seeds(), fn seed ->
        {result, _now} = B.run_clocked(entry, seed, max_shrink_time: 55)

        case result do
          {:error, %Failure{} = failure} -> {failure, B.replay(entry, failure)}
          other -> {other, nil}
        end
      end)

    stopped =
      for {%Failure{} = failure, replayed} <- results,
          failure.shrink_ended == :time,
          failure.shrink_runs == 6,
          B.shrink_time(failure) == 60,
          last_line(failure) == @notice,
          B.same_failure?(replayed, failure),
          do: failure

    IO.puts(
      "time limit 55 ms: stopped on time at 6 runs, 60 ms, notice, same replay " <>
        "#{length(stopped)} of #{length(results)}"
    )

    assert length(stopped) == length(results),
           "the first run answered #{inspect(hd(results), limit: 6)}"
  end

  test "control: without a time limit no shrink names :time and the time is the clock's advance",
       %{entry: entry} do
    results =
      B.map_seeds(B.seeds(), fn seed ->
        B.run_clocked(entry, seed, max_shrink_runs: 1_000)
      end)

    failures = for {{:error, %Failure{} = failure}, _now} <- results, do: failure
    assert length(failures) == length(results)

    timed = Enum.count(failures, &(&1.shrink_ended == :time))
    ended = for failure <- failures, failure.shrink_ended in [:done, :cap], do: failure
    # Each plan execution advances the clock by 10, the last one included.
    advance =
      for failure <- failures, B.shrink_time(failure) == 10 * failure.shrink_runs, do: failure

    longer = for failure <- failures, failure.shrink_runs > 6, do: failure

    IO.puts(
      "time limit control: named :time #{timed} of #{length(failures)}; " <>
        "ended :done or :cap #{length(ended)}; time equals the advance #{length(advance)}; " <>
        "needed more than 6 runs #{length(longer)}"
    )

    assert timed == 0
    assert length(ended) == length(failures)
    assert length(advance) == length(failures)
    assert length(longer) == length(failures)
  end

  test "a shrink that ends before the limit records :done and its time", %{entry: entry} do
    results =
      B.map_seeds(B.seeds(), fn seed ->
        B.run_clocked(entry, seed, max_shrink_time: 100_000, max_shrink_runs: 1_000)
      end)

    done =
      for {{:error, %Failure{} = failure}, _now} <- results,
          failure.shrink_ended == :done,
          B.shrink_time(failure) == 10 * failure.shrink_runs,
          not (Failure.format(failure) =~ "Shrinking stopped"),
          do: failure

    IO.puts(
      "time limit not reached: ended :done with its time #{length(done)} of #{length(results)}"
    )

    assert length(done) == length(results)
  end
end
