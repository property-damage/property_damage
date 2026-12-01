defmodule PropertyDamage.Next.ShrinkLiftTest do
  # The shrink may replace an expanded node, a step or an entry below it
  # that has children in the plan, by one of its children, moving the
  # child's draws one level up. On the express refund model this reaches
  # the smallest plan from plans whose failing refund splits deeper than
  # that plan needs, and the final journal holds exactly the draws of its
  # plan. The candidate journal itself is pinned through a stand-in build.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal, Plan, Shrinker, Step}
  alias PropertyDamage.Next.Test.ExpressRefunds.{Adapter, Model, Pay, Refund}

  @moduletag timeout: 600_000

  defp run(seed, opts \\ []) do
    [
      model: Model,
      adapter: Adapter,
      config: %{fault: :express_limit},
      seed: seed,
      max_steps: 8,
      max_plans: 200,
      max_shrink_runs: 1_000,
      compare_events: true
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  # How many levels a leaf key lies below its step.
  defp depth({node, position}) when is_tuple(node) and is_integer(position), do: 1 + depth(node)
  defp depth(_step), do: 0

  defp failing_step(plan, key), do: Enum.find(plan.steps, &(&1.key == key))

  # The smallest plan for a third express refund: a payment of 4 and one
  # refund step of 3 whose three leaves each refund 1 the express way (see
  # the acceptance test for why).
  defp smallest?(%Plan{steps: [%Step{command: %Pay{amount: 4}}, %Step{} = refund]}) do
    match?(%Refund{amount: 3}, refund.command) and
      match?([_, _, _], refund.leaves) and
      Enum.all?(refund.leaves, &match?(%Refund{amount: 1, express: true}, &1.command))
  end

  defp smallest?(_plan), do: false

  # Each step's command, and below a refund step each leaf's depth, amount
  # and express flag.
  defp shape(plan) do
    for step <- plan.steps do
      leaves =
        for leaf <- step.leaves || [],
            do: {depth(leaf.key), leaf.command.amount, leaf.command.express}

      {step.command, leaves}
    end
  end

  describe "a failing refund that splits deeper than the smallest plan" do
    test "shrinks to the smallest plan, whose journal holds exactly its draws, the same way every time" do
      # Each seed's first failing step holds a leaf three levels or more
      # below the step, and the smallest plan none deeper than two: some
      # node must give its place to a child.
      for seed <- [5, 7, 8] do
        assert {:error, %Failure{} = failure} = run(seed)

        original = failing_step(failure.original.plan, failure.original.step)
        assert Enum.any?(original.leaves, &(depth(&1.key) >= 3))

        assert {:adapter_error, {:express_limit, _payment}} = failure.reason
        assert smallest?(failure.plan), "seed #{seed}: #{inspect(shape(failure.plan))}"

        rebuilt = Next.plan(Model, failure.journal, max_steps: 8)
        assert rebuilt.steps == failure.plan.steps
        assert rebuilt.journal.entries == failure.journal.entries

        assert {:error, %Failure{} = again} = run(seed)
        assert Journal.to_binary(again.journal) == Journal.to_binary(failure.journal)
        assert again.shrink_runs == failure.shrink_runs
      end
    end
  end

  describe "the run budget" do
    test "bounds the shrink runs when the shrink has expanded nodes to try" do
      for max <- [10, 25], seed <- [1, 2, 3] do
        assert {:error, %Failure{} = failure} = run(seed, max_shrink_runs: max)
        assert failure.shrink_runs <= max
        assert failure.shrink_ended == :cap
        assert {:adapter_error, {:express_limit, _payment}} = failure.reason
      end
    end
  end

  # --- The candidate journal of a lift, through a stand-in build

  # A stand-in build that reports each journal it is given. Each live pick
  # is a step; a node whose path entry holds alternative 1 has two children
  # at positions 0 and 1, and any other node is a leaf. A step's command is
  # its journal's entries, so two journals build the same plan only when
  # they hold the same entries.
  defp build(journal) do
    send(self(), {:built, journal.entries})

    steps =
      for {{step, :pick}, {:pick, _id, _module}} <- Enum.sort(journal.entries) do
        leaves =
          for key <- leaf_keys(step, journal.entries), do: %{key: key, command: key, assigns: %{}}

        path = if match?([_, _ | _], leaves), do: {1, Enum.map(leaves, & &1.command)}
        %Step{key: step, spec_id: 1, command: journal.entries, path: path, leaves: leaves}
      end

    drawn =
      journal.entries |> Map.keys() |> Enum.reject(&match?({_step, :pick}, &1)) |> Enum.sort()

    {%Plan{journal: journal, steps: steps, schedule: %{}}, drawn}
  end

  defp leaf_keys(node, entries) do
    case entries[{node, :path}] do
      {:member, 1, _index} -> leaf_keys({node, 0}, entries) ++ leaf_keys({node, 1}, entries)
      _leaf -> [node]
    end
  end

  # Shrinks the plan of `entries`, which fails only as it is, so the search
  # adopts nothing and tries every candidate; answers the entries of every
  # journal it built.
  defp candidates(entries) do
    journal = %Journal{seed: 1, max_steps: 2, entries: entries}
    {plan, drawn} = build(journal)
    reason = {:check, :exact, "only the plan itself fails"}

    execute = fn candidate ->
      if candidate.steps == plan.steps, do: {:error, {0, 1}, reason}, else: :ok
    end

    best = %{plan: plan, drawn: drawn, step: {0, 1}, reason: reason}
    {final, _runs, ended} = Shrinker.search(best, &build/1, execute, 5_000)
    assert ended == :done
    assert final.plan.steps == plan.steps
    built()
  end

  defp built(acc \\ []) do
    receive do
      {:built, entries} -> built([entries | acc])
    after
      0 -> acc
    end
  end

  @step {0, 1}
  @first {@step, 0}
  @second {@step, 1}

  describe "the candidate that lifts a child" do
    test "drops the node's subtree and path entries and moves the child's draws one level up" do
      held = %{
        {@step, :pick} => {:pick, 1, Refund},
        {@step, :command, :amount} => {:integer, 5, 1..10},
        {@step, :command, :currency} => {:member, :usd, 0},
        {@step, :assigns, :retry} => {:member, true, 1},
        {@step, :path} => {:member, 1, 1},
        {@step, :path, :first} => {:integer, 2, 1..4},
        {@first, :command, :amount} => {:integer, 2, 1..10},
        {@second, :command, :amount} => {:integer, 3, 1..10},
        {@second, :command, :note} => {:integer, 7, 1..10},
        {@second, :path} => {:member, 1, 1},
        {@second, :path, :first} => {:integer, 1, 1..2},
        {{@second, 0}, :command, :amount} => {:integer, 1, 1..10},
        {{@second, 1}, :command, :amount} => {:integer, 2, 1..10},
        {{0, 2}, :pick} => {:pick, 1, Pay},
        {{0, 2}, :command, :amount} => {:integer, 9, 1..10}
      }

      # The step gives its place to its second child: the child's own
      # entries win the step's keys, and the child's children become the
      # step's.
      step_lifted = %{
        {@step, :pick} => {:pick, 1, Refund},
        {@step, :command, :amount} => {:integer, 3, 1..10},
        {@step, :command, :currency} => {:member, :usd, 0},
        {@step, :assigns, :retry} => {:member, true, 1},
        {@step, :command, :note} => {:integer, 7, 1..10},
        {@step, :path} => {:member, 1, 1},
        {@step, :path, :first} => {:integer, 1, 1..2},
        {@first, :command, :amount} => {:integer, 1, 1..10},
        {@second, :command, :amount} => {:integer, 2, 1..10},
        {{0, 2}, :pick} => {:pick, 1, Pay},
        {{0, 2}, :command, :amount} => {:integer, 9, 1..10}
      }

      # The entry below the step gives its place to its first child, a
      # leaf: the entry loses its path entries and its children.
      entry_lifted =
        held
        |> Map.drop([
          {@second, :path},
          {@second, :path, :first},
          {{@second, 0}, :command, :amount},
          {{@second, 1}, :command, :amount}
        ])
        |> Map.put({@second, :command, :amount}, {:integer, 1, 1..10})

      tried = candidates(held)
      assert step_lifted in tried
      assert entry_lifted in tried
    end

    test "on a child that draws nothing leaves the node with no path entry" do
      # Both children send the step's drawn command and draw nothing of
      # their own.
      held = %{
        {@step, :pick} => {:pick, 1, Refund},
        {@step, :command, :amount} => {:integer, 5, 1..10},
        {@step, :path} => {:member, 1, 1}
      }

      assert Map.delete(held, {@step, :path}) in candidates(held)
    end
  end
end
