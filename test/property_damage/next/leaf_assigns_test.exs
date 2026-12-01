defmodule PropertyDamage.Next.LeafAssignsTest do
  # The assigns a leaf would be sent with are one map, merged with
  # Map.merge/2 from the top level down: the step's own assigns first, the
  # leaf's own last. A parent() entry adds none of its own. A function given
  # to a later rewrite/2 that sets an assign reaches every leaf, also a leaf
  # sent through parent() after the step's parent() moved a level down.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1, recurse: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

  defmodule Top do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Middle do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Bottom do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Functions do
    @moduledoc false
    import PropertyDamage.Next.StepSpec, only: [parent: 0]

    alias PropertyDamage.Next.Gen
    alias PropertyDamage.Next.LeafAssignsTest.{Authorize, Bottom, Capture, Middle, Top}
    alias PropertyDamage.Next.StepSpec

    # Each level draws its assigns from its own range: the step from 1..9,
    # the middle entry from 10..19, the bottom entry from 20..29.
    def top(%StepSpec{command: Top}),
      do: [[{Middle, assigns: %{b: Gen.integer(10..19), c: Gen.integer(10..19)}}]]

    def top(spec), do: spec

    def middle(%StepSpec{command: Middle}),
      do: [[{Bottom, assigns: %{c: Gen.integer(20..29), d: Gen.integer(20..29)}}, parent()]]

    def middle(spec), do: spec

    def twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
    def twice(spec), do: spec

    def authorize_first(%StepSpec{command: Capture}),
      do: [parent(), [{Authorize, []}, parent()]]

    def authorize_first(spec), do: spec

    def tag(spec), do: StepSpec.merge(spec, assigns: %{tag: Gen.member_of([:a, :b])})
  end

  defmodule ThreeLevels do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.Gen
    alias PropertyDamage.Next.LeafAssignsTest.{Functions, Top}

    def steps do
      [{Top, assigns: %{a: Gen.integer(1..9), b: Gen.integer(1..9)}}]
      |> StepSpec.rewrite(once(&Functions.top/1))
      |> StepSpec.rewrite(once(&Functions.middle/1))
    end

    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule TaggedOnce do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.LeafAssignsTest.{Capture, Functions}

    def steps do
      [Capture]
      |> StepSpec.rewrite(once(&Functions.twice/1))
      |> StepSpec.rewrite(once(&Functions.authorize_first/1))
      |> StepSpec.rewrite(&Functions.tag/1)
    end

    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule TaggedRecurse do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.LeafAssignsTest.{Capture, Functions}

    def steps do
      [Capture]
      |> StepSpec.rewrite(once(&Functions.twice/1))
      |> StepSpec.rewrite(recurse(&Functions.authorize_first/1))
      |> StepSpec.rewrite(&Functions.tag/1)
    end

    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  @step {0, 1}

  describe "three levels of assigns" do
    test "a leaf gets the step's assigns, then its middle entry's, then its own" do
      for seed <- 1..20 do
        [step] = Next.plan(ThreeLevels, seed, max_steps: 1).steps
        assert %{a: a, b: b} = step.assigns
        assert map_size(step.assigns) == 2
        assert a in 1..9 and b in 1..9

        assert [bottom, copy] = step.leaves
        assert bottom.key == {{@step, 0}, 0}
        assert %Bottom{} = bottom.command

        assert %{a: ^a, b: middle_b, c: bottom_c, d: bottom_d} = bottom.assigns
        assert map_size(bottom.assigns) == 4
        assert middle_b in 10..19
        assert bottom_c in 20..29 and bottom_d in 20..29

        assert copy.key == {{@step, 0}, 1}
        assert %Middle{} = copy.command
        assert %{a: ^a, b: ^middle_b, c: middle_c} = copy.assigns
        assert map_size(copy.assigns) == 3
        assert middle_c in 10..19
      end
    end

    test "a parent() entry's leaf carries its ancestors' merged assigns and nothing of its own" do
      plan = Next.plan(ThreeLevels, 1, max_steps: 1)
      [step] = plan.steps
      [_bottom, copy] = step.leaves
      own = Enum.filter(Map.keys(plan.journal.entries), &match?({{{0, 1}, 0}, 1}, elem(&1, 0)))

      assert own == []
      assert copy.assigns |> Map.keys() |> Enum.sort() == [:a, :b, :c]
    end
  end

  describe "a later function that sets an assign" do
    for model <- [TaggedOnce, TaggedRecurse] do
      test "#{inspect(model)}: every leaf of every plan of seeds 1..60 holds the assign" do
        missing =
          for seed <- 1..60,
              step <- Next.plan(unquote(model), seed, max_steps: 4).steps,
              leaf <- step.leaves,
              not Map.has_key?(leaf.assigns, :tag),
              do: {seed, leaf.key}

        assert missing == []
      end

      test "#{inspect(model)}: the plans of seeds 1..60 send a capture through parent() " <>
             "below the step" do
        nested =
          for seed <- 1..60,
              step <- Next.plan(unquote(model), seed, max_steps: 4).steps,
              leaf <- step.leaves,
              match?(%{key: {{_, _}, _}, command: %Capture{}}, leaf),
              do: leaf

        IO.puts("#{inspect(unquote(model))}: captures sent below the step: #{length(nested)}")
        assert nested != []
      end
    end
  end
end
