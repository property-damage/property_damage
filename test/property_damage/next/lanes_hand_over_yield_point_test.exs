defmodule PropertyDamage.Next.LanesHandOverYieldPointTest do
  # The hand-over reads every point of the removed lane-1 step, the point of
  # a yield included, since the shrinker has no record of which points ran.
  # A yield point that never ran does not change the execution, so the
  # lowering passes put its position at the lowest one before any round
  # that adopts nothing, and the hand-over, which runs only after such a
  # round, then finds the latest position on a point that ran. A yield
  # point keeps a later position only when the failure needs it, that is,
  # when the yield ran; the hand-over then gives that position on.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.{Journal, Plan, Shrinker, Step}

  @reason {:adapter_error, {:stale_capture, "auth-1"}}

  @a {1, 1}
  @b {1, 2}
  @c {2, 1}

  # Each step has two leaves, and with one yield allowed each leaf has two
  # points: point 1 starts leaf 0, point 2 is its yield, point 3 starts
  # leaf 1 and point 4 is its yield.
  @points 1..4

  defp built(acc \\ []) do
    receive do
      {:built, entries} -> built([entries | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # A stand-in build that reports each journal it is given. Each live pick
  # is a step: `@a` and `@b` in lane 1 and `@c` in lane 2, each with two
  # leaves, `{step, 0}` and `{step, 1}`.
  defp build(journal) do
    send(self(), {:built, journal.entries})

    live =
      for({{step, :pick}, {:pick, _id}} <- journal.entries, do: step)
      |> Enum.sort()

    steps =
      for step <- live do
        leaves = for k <- [0, 1], do: %{key: {step, k}, command: {step, k}, assigns: %{}}

        %Step{
          key: step,
          spec_id: 1,
          command: step,
          path: {1, [{step, 0}, {step, 1}]},
          leaves: leaves
        }
      end

    scheduled = if @c in live, do: Enum.filter(live, &match?({1, _}, &1)), else: []

    schedule =
      Map.new(scheduled, fn step ->
        {step, for(n <- @points, do: position(journal, step, n))}
      end)

    drawn =
      Enum.map(live, &{&1, :pick}) ++
        for step <- scheduled, n <- @points, part <- [0, 1], do: {step, :schedule, {n, part}}

    {%Plan{journal: journal, steps: steps, schedule: schedule}, drawn}
  end

  defp position(journal, step, n) do
    {:integer, i, _range} = journal.entries[{step, :schedule, {n, 0}}]
    {:integer, o, _range} = journal.entries[{step, :schedule, {n, 1}}]
    {i, o}
  end

  defp positions(entries, step, n, {i, o}) do
    Map.merge(entries, %{
      {step, :schedule, {n, 0}} => {:integer, i, 0..2},
      {step, :schedule, {n, 1}} => {:integer, o, 0..3}
    })
  end

  # Fails at `@c` when `@b`'s first point runs at position `{0, 1}`, by its
  # own position or, when that is earlier, right after `@a`'s latest
  # point. Every point of `@a` counts, its yield points included: this
  # stand-in runs as though each of `@a`'s leaves yields once.
  defp execute(plan) do
    keys = Enum.map(plan.steps, & &1.key)

    runs_at =
      case plan.schedule do
        %{@b => [first | _]} = schedule -> Enum.max([first | Map.get(schedule, @a, [])])
        _none -> nil
      end

    if @b in keys and @c in keys and runs_at == {0, 1},
      do: {:error, @c, @reason},
      else: :ok
  end

  test "gives on the position of a yield point that is later than every leaf start of the removed step" do
    entries =
      %{
        {@a, :pick} => {:pick, 1},
        {@b, :pick} => {:pick, 1},
        {@c, :pick} => {:pick, 1},
        {{2, 2}, :pick} => {:empty}
      }
      |> positions(@a, 1, {0, 0})
      |> positions(@a, 2, {0, 0})
      |> positions(@a, 3, {0, 0})
      |> positions(@a, 4, {0, 1})
      |> then(fn entries -> Enum.reduce(@points, entries, &positions(&2, @b, &1, {0, 0})) end)

    journal = %Journal{
      seed: 1,
      max_steps: 0,
      entries: entries,
      lanes: %{count: 2, steps: 2, yields: 1}
    }

    {plan, drawn} = build(journal)
    assert plan.schedule[@a] == [{0, 0}, {0, 0}, {0, 0}, {0, 1}]
    assert {:error, @c, @reason} = execute(plan)
    built()

    best = %{plan: plan, drawn: drawn, step: @c, reason: @reason}
    {final, _runs, ended} = Shrinker.search(best, &build/1, &execute/1, 200)

    # The candidate empties `@a` and copies the entries of its point 4, the
    # yield of its second leaf, to `@b`'s first point.
    handed =
      Enum.filter(built(), fn entries ->
        entries[{@a, :pick}] == {:empty} and
          entries[{@b, :schedule, {1, 0}}] == entries[{@a, :schedule, {4, 0}}] and
          entries[{@b, :schedule, {1, 1}}] == entries[{@a, :schedule, {4, 1}}] and
          entries[{@b, :schedule, {1, 1}}] == {:integer, 1, 0..3}
      end)

    assert ended == :done
    assert handed != []
    assert Enum.map(final.plan.steps, & &1.key) == [@b, @c]
    assert final.plan.schedule == %{@b => [{0, 1}, {0, 0}, {0, 0}, {0, 0}]}
    assert final.step == @c
  end
end
