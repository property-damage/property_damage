defmodule PropertyDamage.Next.ShrinkAlwaysReturnsTest do
  # A shrink ends on every model, under every option set. The model is a job
  # queue whose claim lists two outcomes (the lease, then a lost race) and
  # whose system loses every 4th claim; a job leased twice cannot be
  # finished. On some seeds a block removal makes the outcome stored for a
  # claim stale, and the plan as run then equals the plan already held. A
  # shrink that adopts it again repeats the same candidate for ever, spends
  # no run and reads no clock, so neither `max_shrink_runs` nor
  # `max_shrink_time` stops it.
  #
  # Each test runs the 20 seeds of the fixture, one run at a time, each
  # inside a task that is shut down after 5 seconds, and prints how many
  # runs returned. A run that returns must keep its limits and its failure
  # must replay: the same reason class at the same step.
  use ExUnit.Case, async: false

  Code.require_file("shrink_progress_fixtures.exs", __DIR__)

  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkProgress.Helpers, as: H

  @moduletag timeout: 300_000

  # A returning shrink takes at most 34 ms on these seeds.
  @limit_ms H.timeout_ms()

  defp probe(label, opts, max_runs, ended) do
    outcomes = for seed <- H.seeds(), do: {seed, H.run_bounded(seed, opts)}

    hung = for {seed, :hung} <- outcomes, do: seed
    failures = for {_seed, {:returned, {:error, %Failure{} = failure}}} <- outcomes, do: failure
    within = Enum.count(failures, &(&1.shrink_runs <= max_runs))
    ended_as = Enum.count(failures, &(&1.shrink_ended in ended))
    replayed = Enum.count(failures, &H.same_failure?(H.replay(&1), &1))

    IO.puts(
      "#{label}: #{length(failures)} of #{length(outcomes)} returned; " <>
        "runs within #{max_runs}: #{within}; ended as #{inspect(ended)}: #{ended_as}; " <>
        "same replay: #{replayed}"
    )

    assert hung == [],
           "the shrink did not return within #{@limit_ms} ms on seed #{List.first(hung)} " <>
             "(seeds that did not return: #{inspect(hung)})"

    assert length(failures) == length(outcomes),
           "a run did not fail: #{inspect(outcomes, limit: 6)}"

    assert within == length(failures), "a shrink spent more than #{max_runs} runs"

    assert ended_as == length(failures),
           "a shrink ended for another reason than #{inspect(ended)}"

    assert replayed == length(failures), "a failure did not replay to the same reason and step"
  end

  test "with the default options every shrink returns, within 500 runs" do
    probe("default options", [], 500, [:done, :cap])
  end

  test "with max_shrink_runs 25 every shrink returns, within 25 runs" do
    probe("max_shrink_runs 25", [extra: [max_shrink_runs: 25]], 25, [:done, :cap])
  end

  test "with max_shrink_time and an injected clock every shrink returns, on :time or :done" do
    # Each plan execution advances the clock by 10; a limit of 205 allows 21
    # executions, so a long shrink stops on :time and a short one on :done.
    probe(
      "max_shrink_time 205, clock step 10",
      [extra: [max_shrink_time: 205], clock_step: 10],
      500,
      [:time, :done]
    )
  end
end
