defmodule PropertyDamage.Next.LanesHandOverTest do
  # How the shrink treats the positions of lane-1 leaves. A lane-1 point
  # whose position is earlier than the point before it in its lane runs
  # right after that point, so a lane-1 step can carry the position its
  # next step runs at. The shrink may remove such a step and hand its
  # latest position to the first point of the next lane-1 step, so that
  # step runs where it ran. Schedule entries belong to the step and are
  # numbered by point across its leaves, so a lift leaves them as they are.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Journal, Plan, Shrinker, Step}
  alias PropertyDamage.Next.Test.CardLanes
  alias PropertyDamage.Next.Test.CardPayments.{Authorize, Capture, Model}

  @moduletag timeout: 300_000

  @reason {:adapter_error, {:stale_capture, "auth-1"}}

  defp built(acc \\ []) do
    receive do
      {:built, entries} -> built([entries | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # --- The hand-over, through a stand-in build

  @a {1, 1}
  @b {1, 2}
  @c {2, 1}

  # A stand-in build that reports each journal it is given. Each live pick
  # is a step: `@a` and `@b` in lane 1 and `@c` in lane 2, each with two
  # leaves, `{step, 0}` and `{step, 1}`. With no yield, each leaf has one
  # point, numbered 1 and 2, whose position the step's entries hold.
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
        {step, for(n <- [1, 2], do: position(journal, step, n))}
      end)

    drawn =
      Enum.map(live, &{&1, :pick}) ++
        for step <- scheduled, n <- [1, 2], part <- [0, 1], do: {step, :schedule, {n, part}}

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
      {step, :schedule, {n, 1}} => {:integer, o, 0..1}
    })
  end

  # Fails at `@c` when `@b`'s first leaf runs between `@c`'s two leaves:
  # at position `{0, 1}`, where it runs either by its own position or,
  # when its position is earlier, right after `@a`'s latest point.
  defp execute(plan) do
    keys = Enum.map(plan.steps, & &1.key)

    runs_at =
      case plan.schedule do
        %{@b => [first | _]} = schedule ->
          Enum.max([first | Map.get(schedule, @a, [])])

        _none ->
          nil
      end

    if @b in keys and @c in keys and runs_at == {0, 1},
      do: {:error, @c, @reason},
      else: :ok
  end

  describe "the hand-over" do
    test "removes a lane-1 step and gives its latest position to the next lane-1 step's first point" do
      entries =
        %{
          {@a, :pick} => {:pick, 1},
          {@b, :pick} => {:pick, 1},
          {@c, :pick} => {:pick, 1},
          {{2, 2}, :pick} => {:empty}
        }
        |> positions(@a, 1, {0, 0})
        |> positions(@a, 2, {0, 1})
        |> positions(@b, 1, {0, 0})
        |> positions(@b, 2, {0, 0})

      journal = %Journal{
        seed: 1,
        max_steps: 0,
        entries: entries,
        lanes: %{count: 2, steps: 2, yields: 0}
      }

      {plan, drawn} = build(journal)
      assert plan.schedule == %{@a => [{0, 0}, {0, 1}], @b => [{0, 0}, {0, 0}]}
      assert {:error, @c, @reason} = execute(plan)
      built()

      best = %{plan: plan, drawn: drawn, step: @c, reason: @reason}
      {final, _runs, ended} = Shrinker.search(best, &build/1, &execute/1, 200)

      handed =
        Enum.filter(built(), fn entries ->
          entries[{@a, :pick}] == {:empty} and entries[{@b, :pick}] == {:pick, 1} and
            match?({:integer, 0, _}, entries[{@b, :schedule, {1, 0}}]) and
            match?({:integer, 1, _}, entries[{@b, :schedule, {1, 1}}])
        end)

      assert ended == :done
      assert handed != []
      assert Enum.map(final.plan.steps, & &1.key) == [@b, @c]
      assert final.plan.schedule == %{@b => [{0, 1}, {0, 0}]}
      assert final.step == @c
    end
  end

  # --- The lift in lanes, through the card payment model

  @one_each [max_steps: 0, lanes: 2, lane_steps: 1, yields: 1]

  defp below?({parent, position}, node) when is_tuple(parent) and is_integer(position),
    do: parent == node or below?(parent, node)

  defp below?(_inner, _node), do: false

  defp schedule_entries(entries),
    do: Map.filter(entries, fn {key, _entry} -> match?({_owner, :schedule, _point}, key) end)

  describe "the lift" do
    test "leaves the step's schedule entries as they are, numbered by point" do
      # A lane-1 step run as an authorization and a capture sent twice: its
      # capture node has two children.
      seed =
        Enum.find(1..2_000, fn seed ->
          plan = Next.plan(Model, seed, @one_each)

          with [%{key: step} = one] <- CardLanes.lane(plan, 1),
               [_two] <- CardLanes.lane(plan, 2) do
            Enum.map(CardLanes.leaves(one), &{&1.key, &1.command.__struct__}) == [
              {{step, 0}, Authorize},
              {{{step, 1}, 0}, Capture},
              {{{step, 1}, 1}, Capture}
            ]
          else
            _other -> false
          end
        end)

      assert is_integer(seed)
      held = Next.plan(Model, seed, @one_each)
      node = {{1, 1}, 1}

      [_kept, child, removed] =
        Enum.map(CardLanes.leaves(CardLanes.step(held, {1, 1})), & &1.key)

      assert child == {node, 0} and removed == {node, 1}

      # Three leaves of two points each: points 1 to 6 under the step's key.
      held_schedule = schedule_entries(held.journal.entries)

      assert held_schedule |> Map.keys() |> Enum.sort() ==
               for(n <- 1..6, part <- [0, 1], do: {{1, 1}, :schedule, {n, part}})

      build = fn journal ->
        send(self(), {:built, journal.entries})
        plan = Next.plan(Model, journal)

        drawn =
          plan.journal.entries
          |> Map.keys()
          |> Enum.reject(&match?({_, :pick}, &1))
          |> Enum.sort()

        {plan, drawn}
      end

      reason = {:check, :exact, "only the plan itself fails"}

      execute = fn candidate ->
        if candidate.steps == held.steps and candidate.schedule == held.schedule,
          do: {:error, {1, 1}, reason},
          else: :ok
      end

      drawn =
        held.journal.entries |> Map.keys() |> Enum.reject(&match?({_, :pick}, &1)) |> Enum.sort()

      best = %{plan: held, drawn: drawn, step: {1, 1}, reason: reason}
      built()
      {_final, _runs, ended} = Shrinker.search(best, build, execute, 5_000)
      assert ended == :done

      # The capture node gives its place to its first child. The schedule
      # entries stay as they are: the leaves keep the positions by number,
      # and the entries past the new count of points drop from the final
      # journal.
      # The candidate holds the held keys, without those below the node and
      # the node's path entry, and with the child's keys moved to the node.
      moved =
        for key <- Map.keys(held.journal.entries),
            is_tuple(key) and elem(key, 0) == child,
            do: put_elem(key, 0, node)

      lift_keys =
        held.journal.entries
        |> Map.keys()
        |> Enum.reject(&(is_tuple(&1) and (below?(elem(&1, 0), node) or &1 == {node, :path})))
        |> Enum.concat(moved)
        |> MapSet.new()

      lifted = Enum.filter(built(), &(MapSet.new(Map.keys(&1)) == lift_keys))

      assert lifted != []
      assert Enum.all?(lifted, &(schedule_entries(&1) == held_schedule))
    end
  end
end
