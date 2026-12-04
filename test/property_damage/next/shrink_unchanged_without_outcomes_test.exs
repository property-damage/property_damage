defmodule PropertyDamage.Next.ShrinkUnchangedWithoutOutcomesTest do
  # A shrink of a model whose simulator lists no outcomes is not changed by
  # the rule that a plan is held at most once. The control model has the
  # steps of the job queue of the fixture, one predicted answer for every
  # command, and a system that answers what is predicted; the fault is on.
  # Each of the 20 seeds fails and shrinks to a plan of five steps, and the
  # table below pins, per seed, the digest of that plan and `shrink_runs`.
  # A table row is the digest of the list of `{step key, command}` of the
  # shrunk plan (see `Helpers.digest/1`; the text it hashes holds only
  # integers and module names, so it is the same on every run and VM) and
  # the number of shrink runs.
  #
  # The table is the answer of the engine before the rule existed. The test
  # asserts that a run reproduces it exactly, and that the failure replays.
  use ExUnit.Case, async: true

  Code.require_file("shrink_progress_fixtures.exs", __DIR__)

  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkProgress.Helpers, as: H
  alias PropertyDamage.Next.Test.ShrinkProgress.PlainModel

  @moduletag timeout: 300_000

  # seed => {digest of the shrunk plan, shrink_runs}
  @table %{
    1 => {"faadbd7956bca1d6", 18},
    2 => {"cb215de024c45864", 17},
    3 => {"d7d9a23bba3ff8d7", 17},
    5 => {"945d1932125060ef", 26},
    7 => {"fd1b03398f1e095e", 15},
    8 => {"18366c644a6847e8", 33},
    10 => {"19d546ba7720e53e", 18},
    13 => {"faadbd7956bca1d6", 21},
    18 => {"64297cd8de781abd", 18},
    20 => {"8b3016bdcf5cda77", 16},
    22 => {"8b3016bdcf5cda77", 16},
    25 => {"ff822fe521f4817e", 24},
    28 => {"40ace9f28c232869", 31},
    30 => {"9a3c601e6ea71082", 13},
    33 => {"c11896be6d06ee01", 27},
    36 => {"ea887c9f6526b929", 16},
    40 => {"d2fa65d18da08744", 21},
    45 => {"ea828e2bf4c76f8b", 7},
    50 => {"a187d2b22879e85e", 26},
    53 => {"76880df9cdbe416c", 28}
  }

  @config %{fault: true}

  test "without listed outcomes every seed shrinks to the table's plan in the table's runs" do
    results =
      for seed <- H.seeds() do
        {seed, H.run_bounded(seed, model: PlainModel, config: @config)}
      end

    shrunk =
      for {seed, {:returned, {:error, %Failure{} = failure}}} <- results,
          do: {seed, failure}

    reproduced =
      for {seed, failure} <- shrunk,
          @table[seed] == {H.digest(failure.plan), failure.shrink_runs},
          do: seed

    replayed =
      for {_seed, failure} <- shrunk,
          H.same_failure?(H.replay(failure, model: PlainModel, config: @config), failure),
          do: failure

    IO.puts(
      "no listed outcomes: failed and shrank #{length(shrunk)} of #{length(results)}; " <>
        "table reproduced #{length(reproduced)} of #{length(results)}; " <>
        "same replay #{length(replayed)}"
    )

    assert map_size(@table) == length(H.seeds())
    assert shrunk != [], "no seed failed"
    assert length(shrunk) == length(results), "a seed did not fail and shrink"

    assert length(reproduced) == length(results),
           "the table was not reproduced on seeds " <>
             inspect(H.seeds() -- reproduced)

    assert length(replayed) == length(shrunk)
  end
end
