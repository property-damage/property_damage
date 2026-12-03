defmodule PropertyDamage.Next.ShrinkDefaultBudgetTest do
  # A run without `max_shrink_runs` shrinks at most 500 runs. The failing
  # plan of the long note scheme needs more than 100 shrink runs and fewer
  # than 500, so under the default it converges (`shrink_ended` is `:done`),
  # and with a budget of 100 it stops (`:cap`).
  #
  # The probe runs seeds 1 to 20 and prints its counts. Run time: about 10
  # seconds.
  use ExUnit.Case, async: false

  Code.require_file("shrink_budget_fixtures.exs", __DIR__)

  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkBudget, as: B

  @moduletag timeout: 900_000

  setup_all do
    {:ok, entry: B.entry!()}
  end

  defp failures(entry, extra) do
    B.map_seeds(B.seeds(), fn seed -> {seed, B.run(entry, seed, extra)} end)
  end

  test "without max_shrink_runs the shrink runs past 100 and converges", %{entry: entry} do
    results = failures(entry, [])

    failed = for {seed, {:error, %Failure{} = failure}} <- results, do: {seed, failure}
    assert length(failed) == length(B.seeds()), "every seed fails: #{inspect(results, limit: 3)}"

    converged =
      for {_seed, %Failure{shrink_ended: :done, shrink_runs: runs}} <- failed,
          runs > 100,
          do: runs

    {min, median, max} =
      B.spread(Enum.map(failed, fn {_seed, failure} -> failure.shrink_runs end))

    IO.puts(
      "default budget: converged #{length(converged)} of #{length(failed)}; " <>
        "runs min/median/max #{min}/#{median}/#{max}"
    )

    assert length(converged) == length(failed)
  end

  test "control: with max_shrink_runs 100 the same seeds stop at the cap", %{entry: entry} do
    results = failures(entry, max_shrink_runs: 100)

    capped =
      for {_seed, {:error, %Failure{shrink_ended: :cap, shrink_runs: 100} = failure}} <- results,
          do: failure

    IO.puts("default budget control: capped at 100 runs #{length(capped)} of #{length(results)}")
    assert length(capped) == length(results)
  end
end
