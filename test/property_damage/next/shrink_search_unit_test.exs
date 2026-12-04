defmodule PropertyDamage.Next.ShrinkSearchUnitTest do
  # `Shrinker.search/6` ends when an execution answers the plan already held
  # as the plan as run. The held plan has two steps. Every candidate that
  # `build` makes from an edited journal is a plan of one step, and every
  # execution answers `{:error, step, reason, held_plan}`: the failure of
  # the held plan, as the plan as run. Adopting that answer would hold the
  # same plan again and offer the same candidate again, for ever, so the
  # search must pass the candidate by.
  #
  # `build` counts its calls and throws when the count passes a bound, so a
  # search that does not end fails fast; the search also runs in a task
  # that is shut down after 5 seconds. The bound is 9 * (max_runs + 1): the
  # engine builds at most 2.13 plans per execution on the models of the
  # other tests, and 9 is at least four times that.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.{Journal, Plan, Shrinker, Step}

  @max_runs 25
  @bound 9 * (@max_runs + 1)
  @reason {:check, :queue_is_empty, "the queue holds a job"}
  @failing {0, 2}

  defmodule Probe do
    @moduledoc false
    defstruct [:n]
  end

  defp step(slot) do
    %Step{key: {0, slot}, spec_id: 1, command: %Probe{n: slot}}
  end

  defp journal(entries \\ %{}), do: %Journal{seed: 1, max_steps: 2, entries: entries}

  defp held, do: %Plan{steps: [step(1), step(2)], journal: journal()}
  defp candidate(journal), do: %Plan{steps: [step(1)], journal: journal}

  defp best, do: %{plan: held(), drawn: [], step: @failing, reason: @reason}

  # A held journal rebuilds the held plan; an edited one, the candidate.
  defp build_with(counter) do
    fn %Journal{entries: entries} = journal ->
      if :counters.get(counter, 1) >= @bound, do: throw({:build_bound, @bound})
      :counters.add(counter, 1, 1)
      if map_size(entries) == 0, do: {held(), []}, else: {candidate(journal), []}
    end
  end

  # The search in a task, as `{:returned, answer}`, `{:over_bound, n}` or `:hung`.
  defp search(execute) do
    counter = :counters.new(1, [])

    task =
      Task.async(fn ->
        try do
          {:returned, Shrinker.search(best(), build_with(counter), execute, @max_runs)}
        catch
          {:build_bound, n} -> {:over_bound, n}
        end
      end)

    case Task.yield(task, 5_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, answer} -> {answer, :counters.get(counter, 1)}
      nil -> {:hung, :counters.get(counter, 1)}
    end
  end

  test "an execution that answers the held plan as the plan as run is not adopted" do
    execute = fn _plan -> {:error, @failing, @reason, held()} end

    {answer, builds} = search(execute)

    assert match?({:returned, {_final, _runs, :done}}, answer),
           "the search did not return: #{inspect(answer)} after #{builds} builds " <>
             "(bound #{@bound}, timeout 5000 ms)"

    {:returned, {final, runs, :done}} = answer
    assert runs <= @max_runs
    assert builds <= @bound
    assert final.plan.steps == held().steps
  end

  test "control: an execution that fails the candidate itself is adopted" do
    execute = fn plan -> {:error, @failing, @reason, plan} end

    {answer, builds} = search(execute)

    assert match?({:returned, {_final, _runs, :done}}, answer)
    {:returned, {final, runs, :done}} = answer
    assert runs <= @max_runs
    assert builds <= @bound
    assert length(final.plan.steps) == 1
  end
end
