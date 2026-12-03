defmodule PropertyDamage.Next.ShrinkLimitsOrderTest do
  # With `max_shrink_runs` and `max_shrink_time` both set, the shrink stops
  # at whichever limit is spent first, and when both are spent at one check
  # the run limit wins. The clock is injected as in `shrink_time_limit_test.exs`:
  # each plan execution advances it by 10, and the check before the sixth
  # candidate (elapsed 50) is where a run limit of 6 is spent.
  #
  # Each probe runs seeds 1 to 20 and prints its counts. Run time: about 3
  # seconds.
  use ExUnit.Case, async: false

  Code.require_file("shrink_budget_fixtures.exs", __DIR__)

  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkBudget, as: B

  @moduletag timeout: 900_000

  setup_all do
    {:ok, entry: B.entry!()}
  end

  # The failures of the seeds, each run with the injected clock.
  defp failures(entry, extra) do
    results = B.map_seeds(B.seeds(), fn seed -> B.run_clocked(entry, seed, extra) end)
    failures = for {{:error, %Failure{} = failure}, _now} <- results, do: failure

    assert length(failures) == length(results),
           "every run fails with a Failure; the first answered #{inspect(hd(results), limit: 5)}"

    failures
  end

  test "the run limit lower: :cap", %{entry: entry} do
    results = failures(entry, max_shrink_runs: 4, max_shrink_time: 1_000)
    capped = Enum.filter(results, &(&1.shrink_ended == :cap and &1.shrink_runs == 4))

    IO.puts("run limit lower: :cap at 4 runs #{length(capped)} of #{length(results)}")
    assert length(capped) == length(results)
  end

  test "the time limit lower: :time", %{entry: entry} do
    # Checks at elapsed 0, 10, 20 and 30 start four runs; the one at 40 stops.
    results = failures(entry, max_shrink_runs: 50, max_shrink_time: 35)

    timed =
      Enum.filter(
        results,
        &(&1.shrink_ended == :time and &1.shrink_runs == 4 and B.shrink_time(&1) == 40)
      )

    IO.puts("time limit lower: :time at 4 runs, 40 ms #{length(timed)} of #{length(results)}")
    assert length(timed) == length(results)
  end

  test "both limits spent at the same check: the run limit wins", %{entry: entry} do
    results = failures(entry, max_shrink_runs: 6, max_shrink_time: 50)

    capped =
      for failure <- results,
          failure.shrink_ended == :cap,
          failure.shrink_runs <= 6,
          B.shrink_time(failure) == 10 * failure.shrink_runs,
          do: failure

    IO.puts("both limits spent at one check: :cap #{length(capped)} of #{length(results)}")
    assert length(capped) == length(results)
  end

  test "control: the run limit spent alone, one millisecond of time to spare, runs all six",
       %{entry: entry} do
    results = failures(entry, max_shrink_runs: 6, max_shrink_time: 51)

    capped =
      Enum.filter(
        results,
        &(&1.shrink_ended == :cap and &1.shrink_runs == 6 and B.shrink_time(&1) == 60)
      )

    IO.puts("run limit alone: :cap at 6 runs, 60 ms #{length(capped)} of #{length(results)}")
    assert length(capped) == length(results)
  end
end
