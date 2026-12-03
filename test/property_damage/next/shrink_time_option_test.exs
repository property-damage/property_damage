defmodule PropertyDamage.Next.ShrinkTimeOptionTest do
  # The option `max_shrink_time` of `run/1`: a positive integer of
  # milliseconds, or nil for no limit; anything else raises before the first
  # plan. `replay/2` refuses it as it refuses the other shrink options. A
  # failure that shrank nothing has `shrink_time` 0.
  #
  # Run time: about 3 seconds.
  use ExUnit.Case, async: false

  Code.require_file("shrink_budget_fixtures.exs", __DIR__)

  alias PropertyDamage.Corpus.FireLog
  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkBudget, as: B

  @moduletag timeout: 900_000

  setup_all do
    {:ok, entry: B.entry!()}
  end

  # The run's options with the recorder set, so a test sees whether a plan
  # ever ran: the adapter sends `{:budget_setup}` for each plan execution.
  defp raw_run(entry, extra) do
    {:ok, log} = FireLog.start_link()

    try do
      entry |> B.opts(1, log, extra, %{recorder: self()}) |> Next.run()
    after
      FireLog.stop(log)
    end
  end

  describe "an invalid max_shrink_time raises before the first plan" do
    for {label, value, shown} <- [
          {"zero", 0, "0"},
          {"a negative integer", -1, "-1"},
          {"a float", 1.5, "1.5"},
          {"a string", "100", ~s("100")}
        ] do
      for shrink <- [true, false] do
        test "#{label}, with shrink: #{shrink}", %{entry: entry} do
          message =
            "max_shrink_time is a positive integer of milliseconds, got: #{unquote(shown)}"

          assert_raise ArgumentError, message, fn ->
            raw_run(entry, max_shrink_time: unquote(value), shrink: unquote(shrink))
          end

          refute_received {:budget_setup}
        end
      end
    end

    test "nil is no limit", %{entry: entry} do
      assert {:error, %Failure{} = failure} = B.run(entry, 1, max_shrink_time: nil)
      assert failure.shrink_ended == :done
      assert failure.shrink_runs > 0
    end
  end

  describe "replay/2" do
    test "refuses max_shrink_time as it refuses the other shrink options (built behavior)",
         %{entry: entry} do
      assert {:error, %Failure{} = failure} = B.run(entry, 1, [])
      {:ok, log} = FireLog.start_link()

      try do
        for option <- [max_shrink_time: 100, max_shrink_runs: 100] do
          error =
            assert_raise ArgumentError, fn ->
              Next.replay(
                failure.journal,
                [
                  model: entry.model,
                  adapter: B.adapter(),
                  config: %{bug: entry.bug, fire_log: log}
                ] ++ [option]
              )
            end

          assert error.message =~ to_string(elem(option, 0))
        end
      after
        FireLog.stop(log)
      end
    end
  end

  describe "a failure that shrank nothing" do
    test "shrink: false gives shrink_time 0 and shrink_ended nil", %{entry: entry} do
      results = B.map_seeds(1..5, fn seed -> B.run(entry, seed, shrink: false) end)

      unshrunk =
        for {:error, %Failure{} = failure} <- results,
            B.shrink_time(failure) == 0,
            failure.shrink_ended == nil,
            failure.shrink_runs == 0,
            do: failure

      IO.puts("shrink: false: shrink_time 0, ended nil #{length(unshrunk)} of #{length(results)}")
      assert length(unshrunk) == length(results)
    end

    test "shrink: false with a time limit shrinks nothing either", %{entry: entry} do
      assert {:error, %Failure{} = failure} =
               B.run(entry, 1, shrink: false, max_shrink_time: 100)

      assert B.shrink_time(failure) == 0
      assert failure.shrink_ended == nil
    end

    test "a failure from replay/2 has shrink_time 0 and shrink_ended nil", %{entry: entry} do
      assert {:error, %Failure{} = failure} = B.run(entry, 1, [])
      assert {:error, %Failure{} = replayed} = B.replay(entry, failure)

      assert B.shrink_time(replayed) == 0
      assert replayed.shrink_ended == nil
    end

    test "a failure with no plan has shrink_time 0", %{entry: entry} do
      # The scheme is correct, so no plan fails; the run fails because
      # a plan of one step never draws a refund, which `never_drawn: :fail`
      # turns into a failure of the run as a whole.
      assert {:error, %Failure{plan: nil, reason: {:never_drawn, _specs}} = failure} =
               B.run(entry, 1, [max_steps: 1, max_plans: 1, never_drawn: :fail], %{bug: nil})

      assert B.shrink_time(failure) == 0
      assert failure.shrink_ended == nil
    end
  end
end
