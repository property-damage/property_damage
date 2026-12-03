defmodule PropertyDamage.Next.ShrinkCommandIntegrityTest do
  # A time limit never interrupts a command: a plan execution always runs to
  # its end, so every command the adapter started has finished when the run
  # returns. The adapter records the start and the end of each command and
  # sleeps 1 ms in each; the limit is a real 40 ms, which stops the shrink of
  # most seeds, since an unlimited shrink takes far longer.
  #
  # The probe runs seeds 1 to 8 and prints its counts. Run time: about 5
  # seconds.
  use ExUnit.Case, async: false

  Code.require_file("shrink_budget_fixtures.exs", __DIR__)

  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkBudget, as: B

  @moduletag timeout: 900_000

  @seeds Enum.to_list(1..8)

  setup_all do
    {:ok, entry: B.entry!()}
  end

  defp probe(entry, extra) do
    B.map_seeds(@seeds, fn seed ->
      {:ok, log} = Agent.start_link(fn -> [] end)
      result = B.run(entry, seed, extra, %{log: log, pause: 1})
      entries = Agent.get(log, & &1)
      Agent.stop(log)
      {result, entries}
    end)
  end

  test "no started command is cut by the time limit", %{entry: entry} do
    results = probe(entry, max_shrink_time: 40, max_shrink_runs: 1_000)

    failures = for {{:error, %Failure{} = failure}, _log} <- results, do: failure
    assert length(failures) == length(@seeds)

    started =
      results
      |> Enum.map(fn {_result, log} -> Enum.count(log, &match?({:start, _}, &1)) end)
      |> Enum.sum()

    cut = results |> Enum.map(fn {_result, log} -> B.cut(log) end) |> Enum.sum()
    timed = Enum.count(failures, &(&1.shrink_ended == :time))

    IO.puts(
      "commands started #{started}, cut #{cut}; " <>
        "seeds stopped on :time #{timed} of #{length(failures)}"
    )

    assert started > 0
    assert timed > 0
    assert cut == 0
  end

  test "control: the cut count sees a command that started and did not finish" do
    log = [{:end, :a}, {:start, :b}, {:start, :a}]
    assert B.cut(log) == 1
    assert B.cut([{:end, :a}, {:start, :a}]) == 0
  end

  test "control: without a time limit no seed stops on :time", %{entry: entry} do
    results = probe(entry, max_shrink_runs: 1_000)

    timed =
      Enum.count(results, fn {result, _log} ->
        match?({:error, %Failure{shrink_ended: :time}}, result)
      end)

    ended =
      Enum.count(results, fn {result, _log} ->
        match?({:error, %Failure{shrink_ended: :done}}, result)
      end)

    IO.puts("no time limit: stopped on :time #{timed} of #{length(results)}, :done #{ended}")
    assert timed == 0
    assert ended == length(results)
  end
end
