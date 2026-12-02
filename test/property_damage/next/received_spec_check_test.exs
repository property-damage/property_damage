defmodule PropertyDamage.Next.ReceivedSpecCheckTest do
  # rewrite/2 tells the spec a function received from any other spec by
  # equality with a copy of it that PD marks before the call, so the check
  # holds for a spec that crossed a process boundary. The mark stays inside
  # rewrite/2: no spec PD accepts carries it, and the model's fingerprint and
  # plans keep the values they had before the mark existed.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1, recurse: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Journal, Model, StepSpec}
  alias PropertyDamage.Next.StepSpec.Alternative
  alias PropertyDamage.Next.Test.CardPayments
  alias PropertyDamage.Next.Test.Terms

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  # Returns `spec` after a round trip through another process, which copies it.
  defp copied(spec), do: Task.await(Task.async(fn -> spec end))

  describe "the received spec returned through another process" do
    test "raises as an alternative, naming parent()" do
      assert_received_raises(fn spec -> [parent(), copied(spec)] end)
    end

    test "raises as an entry, naming parent()" do
      assert_received_raises(fn spec -> [parent(), [{Refund, []}, copied(spec)]] end)
    end
  end

  describe "the received spec put back with a field set to its own value" do
    test "raises as an alternative, since it equals the received spec" do
      assert_received_raises(fn spec -> [parent(), Map.put(spec, :weight, spec.weight)] end)
    end
  end

  describe "a spec the function derives from the received one with a change" do
    test "carries no mark when the function returns it in place of the received spec" do
      assert_unmarked(StepSpec.rewrite([Pay], fn spec -> %{spec | weight: 2} end))
    end

    test "carries no mark as an alternative" do
      assert_unmarked(
        StepSpec.rewrite([Pay], once(fn spec -> [parent(), %{spec | weight: 2}] end))
      )
    end

    test "carries no mark as an alternative in a weighted tuple" do
      fun = fn spec -> [parent(), {%{spec | weight: 2}, weight: 3}] end
      assert_unmarked(StepSpec.rewrite([Pay], once(fun)))
    end

    test "carries no mark as an entry of a sequence" do
      fun = fn spec -> [parent(), [{Refund, []}, %{spec | weight: 2}]] end
      assert_unmarked(StepSpec.rewrite([Pay], once(fun)))
    end

    test "carries no mark as an entry one level down, under recurse/1" do
      # The first level expands into a changed copy; recurse/1 applies the
      # function to that entry when generation resolves it, which changes it
      # again and stops.
      fun = fn
        %StepSpec{weight: 1} = spec -> [parent(), [{Refund, []}, %{spec | weight: 2}]]
        spec -> %{spec | weight: spec.weight + 1}
      end

      specs = StepSpec.rewrite([Pay], recurse(fun))
      nodes = Enum.flat_map(specs, &tree(&1, 3))

      assert Enum.any?(nodes, &(&1.weight == 3))
      assert_unmarked(specs)
    end

    test "carries no mark inside alternatives the function builds itself" do
      fun = fn spec ->
        %{spec | alternatives: [%Alternative{entries: [%{spec | weight: 2}]}]}
      end

      specs = StepSpec.rewrite([Pay], fun)

      assert [%StepSpec{alternatives: [%Alternative{entries: [%StepSpec{weight: 2}]}]}] = specs
      assert_unmarked(specs)
    end
  end

  describe "a model built with rewrite/2" do
    test "holds no marked spec, at any depth generation resolves" do
      specs = Model.specs!(CardPayments.Model)

      marked = for spec <- specs, node <- tree(spec, 4), Map.fetch!(node, :stamp) != nil, do: node

      assert Enum.flat_map(specs, &tree(&1, 4)) |> length() > length(specs)
      assert marked == []
    end

    test "keeps the fingerprint it had before PD marked the received spec" do
      assert Journal.fingerprint(Model.specs!(CardPayments.Model)) ==
               "f241e5adb0bc03b89903322c8a66d8c4875286c050ce29755d37ea61ad70e512"
    end

    test "draws the plans it drew before PD marked the received spec" do
      digests =
        for seed <- 1..5,
            do: :erlang.phash2(Next.plan(CardPayments.Model, seed, max_steps: 6).steps)

      assert digests == [119_240_651, 130_135_986, 42_696_430, 42_294_999, 1_451_356]
    end
  end

  defp assert_unmarked(specs) do
    nodes = Enum.flat_map(specs, &tree(&1, 3))

    assert Enum.any?(nodes, &(&1.weight != 1))
    assert Enum.filter(nodes, &(Map.fetch!(&1, :stamp) != nil)) == []
  end

  defp assert_received_raises(fun) do
    error = Terms.raised(fn -> StepSpec.rewrite([Pay], once(fun)) end)

    assert %ArgumentError{} = error
    assert Exception.message(error) =~ "returned the spec it received"
    assert Exception.message(error) =~ "write parent() to keep it as it is"
  end

  # `spec` and the specs below it, each resolved as generation resolves it
  # before a draw, down to `depth` levels of entries.
  defp tree(spec, 0), do: [spec]

  defp tree(spec, depth) do
    resolved = StepSpec.resolve(spec)

    entries =
      for %Alternative{entries: [_ | _] = entries} <- resolved.alternatives,
          entry <- entries,
          node <- tree(entry, depth - 1),
          do: node

    [spec, resolved | entries]
  end
end
