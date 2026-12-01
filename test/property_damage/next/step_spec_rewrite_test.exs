defmodule PropertyDamage.Next.StepSpecRewriteTest do
  # The members of steps/0, rewrite/2 and the alternatives it attaches, a
  # spec in a returned list, parent() as an entry, once/1 and recurse/1, and
  # a later function applied to the leaves an earlier one produced. All of
  # it happens when the model loads; nothing here generates a plan.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1, recurse: 1]

  alias PropertyDamage.Next.{Gen, StepSpec}
  alias PropertyDamage.Next.StepSpec.Alternative
  alias PropertyDamage.Next.Test.Terms

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, _opts), do: %{amount: integer(1..100)}
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:authorization, :amount]
  end

  # --- Functions given to rewrite/2

  defp pay_in_two(%StepSpec{command: Pay}), do: [parent(), [{Authorize, []}, {Capture, []}]]
  defp pay_in_two(spec), do: spec

  defp twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
  defp twice(spec), do: spec

  defp split_refund(%StepSpec{command: Refund}), do: [parent(), [{Refund, []}, {Refund, []}]]
  defp split_refund(spec), do: spec

  defp pay_or_refund(%StepSpec{command: Pay}), do: [parent(), [{Refund, []}]]
  defp pay_or_refund(spec), do: spec

  defp tag(spec), do: StepSpec.merge(spec, assigns: %{tag: Gen.member_of([:a, :b])})

  defp always(_pd), do: true
  defp never(_pd), do: false

  # --- Helpers

  defp error(fun), do: Terms.raised(fun)

  defp one(member), do: hd(StepSpec.normalize([member]))

  # The shape of a spec's alternatives: `:parent`, or the entries of a
  # sequence, each its command, or `{:parent_entry, command}`.
  defp shapes(%StepSpec{alternatives: alternatives}), do: Enum.map(alternatives, &shape/1)

  defp shape(%Alternative{entries: :parent}), do: :parent

  defp shape(%Alternative{entries: entries}) when is_list(entries),
    do: Enum.map(entries, &entry/1)

  defp entry(%StepSpec{command: command, parent_entry: true}), do: {:parent_entry, command}
  defp entry(%StepSpec{command: command, parent_entry: false}), do: command

  defp entries(%StepSpec{alternatives: alternatives}),
    do: for(%Alternative{entries: [_ | _] = entries} <- alternatives, e <- entries, do: e)

  # Every spec under `spec`, at any depth, `spec` excluded.
  defp descendants(spec), do: Enum.flat_map(entries(spec), &[&1 | descendants(&1)])

  describe "members of steps/0" do
    test "a module, a tuple and a spec each normalize to a spec with no alternatives" do
      refund = one(Refund)

      assert [pay, weighted, ^refund] = StepSpec.normalize([Pay, {Capture, weight: 2}, refund])

      assert %StepSpec{command: Pay, weight: 1, alternatives: []} = pay
      assert %StepSpec{command: Capture, weight: 2, alternatives: []} = weighted
    end

    test "a normalized spec has no fields, no name and is not a parent entry" do
      assert %StepSpec{fields: nil, as: nil, alternatives: [], parent_entry: false} = one(Pay)
    end

    test "a sequence is never a member of steps/0" do
      for member <- [[Pay, Refund], {[Pay], weight: 1}] do
        assert %ArgumentError{} = error(fn -> StepSpec.normalize([member]) end)
        assert %ArgumentError{} = error(fn -> StepSpec.rewrite([member], & &1) end)
      end
    end

    test "parent() is never a member of steps/0" do
      assert %ArgumentError{} = error(fn -> StepSpec.normalize([parent()]) end)
      assert %ArgumentError{} = error(fn -> StepSpec.rewrite([parent()], & &1) end)
    end
  end

  describe "rewrite/2" do
    test "takes members as normalize/1 does" do
      assert [%StepSpec{command: Pay}, %StepSpec{command: Refund, weight: 3}] =
               StepSpec.rewrite([Pay, {Refund, weight: 3}], & &1)
    end

    test "a function that returns a spec changes that spec and attaches no alternatives" do
      add_note = fn
        %StepSpec{command: Pay} = spec ->
          StepSpec.merge(spec, assigns: %{note: Gen.member_of([:quiet])})

        spec ->
          spec
      end

      assert [pay, refund] = StepSpec.rewrite([Pay, Refund], add_note)

      assert Map.has_key?(pay.assigns, :note)
      assert pay.alternatives == []
      assert refund.assigns == %{}
      assert refund.alternatives == []
    end

    test "a list attaches alternatives to the spec it was given, keeping one spec per member" do
      assert [pay, refund] = StepSpec.rewrite([Pay, Refund], &pay_in_two/1)

      assert pay.command == Pay
      assert shapes(pay) == [:parent, [Authorize, Capture]]
      assert refund.command == Refund
      assert refund.alternatives == []
    end

    test "an empty list raises at load" do
      assert %ArgumentError{} = error(fn -> StepSpec.rewrite([Pay], fn _spec -> [] end) end)
    end

    test "a returned spec with a changed when: raises at load" do
      swap = fn spec -> %{spec | when: &never/1} end

      error = error(fn -> StepSpec.rewrite([{Pay, when: &always/1}], swap) end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "when"
    end
  end

  describe "alternatives" do
    test "parent() alone is the drawn command as it is, with weight 1" do
      [pay] = StepSpec.rewrite([Pay], &pay_in_two/1)

      assert [%Alternative{entries: :parent, weight: 1, when: nil, shared: nil}, _sequence] =
               pay.alternatives
    end

    test "{parent(), weight: 3} weighs 3" do
      [pay] =
        StepSpec.rewrite([Pay], fn
          %StepSpec{command: Pay} -> [{parent(), weight: 3}, [{Refund, []}]]
          spec -> spec
        end)

      assert [%Alternative{entries: :parent, weight: 3}, _sequence] = pay.alternatives
    end

    test "a sequence without a tuple weighs 1 and has no when: and no shared:" do
      [pay] = StepSpec.rewrite([Pay], &pay_in_two/1)

      assert [_parent, %Alternative{entries: [_, _], weight: 1, when: nil, shared: nil}] =
               pay.alternatives
    end

    test "a sequence's tuple sets weight:, when: and shared:" do
      gate = &always/1
      shared = %{first: Gen.integer(1..3)}

      [pay] =
        StepSpec.rewrite([Pay], fn
          %StepSpec{command: Pay} ->
            [parent(), {[{Refund, []}], weight: 2, when: gate, shared: shared}]

          spec ->
            spec
        end)

      assert [_parent, %Alternative{weight: 2, when: ^gate, shared: ^shared}] = pay.alternatives
    end

    test "parent() need not come first, and the alternatives keep the order returned" do
      [pay] =
        StepSpec.rewrite([Pay], fn
          %StepSpec{command: Pay} -> [[{Refund, []}], {[{Authorize, []}], weight: 2}, parent()]
          spec -> spec
        end)

      assert shapes(pay) == [[Refund], [Authorize], :parent]
      assert Enum.map(pay.alternatives, & &1.weight) == [1, 2, 1]
    end
  end

  describe "a spec in a returned list" do
    test "a spec other than the given one, as an alternative, is a sequence of one entry" do
      refund = one(Refund)
      gate = &always/1
      shared = %{first: Gen.integer(1..3)}

      [pay] =
        StepSpec.rewrite([Pay], fn
          %StepSpec{command: Pay} ->
            [parent(), refund, {refund, weight: 2, when: gate, shared: shared}]

          spec ->
            spec
        end)

      assert shapes(pay) == [:parent, [Refund], [Refund]]

      assert [
               _parent,
               %Alternative{weight: 1},
               %Alternative{weight: 2, when: ^gate, shared: ^shared}
             ] =
               pay.alternatives
    end

    test "a spec other than the given one, as an entry, is a new draw" do
      refund = one(Refund)

      [pay] =
        StepSpec.rewrite([Pay], fn
          %StepSpec{command: Pay} -> [parent(), [refund, {Capture, []}]]
          spec -> spec
        end)

      assert shapes(pay) == [:parent, [Refund, Capture]]
    end

    test "the given spec as an alternative raises at load, naming parent()" do
      error =
        error(fn ->
          StepSpec.rewrite([Pay], fn
            %StepSpec{command: Pay} = spec -> [spec, [{Refund, []}]]
            spec -> spec
          end)
        end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "parent()"
    end

    test "the given spec in a weighted tuple raises at load, naming parent()" do
      error =
        error(fn ->
          StepSpec.rewrite([Pay], fn
            %StepSpec{command: Pay} = spec -> [{spec, weight: 2}, [{Refund, []}]]
            spec -> spec
          end)
        end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "parent()"
    end

    test "the given spec as an entry raises at load, naming parent()" do
      error =
        error(fn ->
          StepSpec.rewrite([Pay], fn
            %StepSpec{command: Pay} = spec -> [parent(), [{Refund, []}, spec]]
            spec -> spec
          end)
        end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "parent()"
    end
  end

  describe "parent() as an entry" do
    test "is a parent entry of the parent's command" do
      [capture] = StepSpec.rewrite([Capture], once(&twice/1))

      assert shapes(capture) == [:parent, [{:parent_entry, Capture}, {:parent_entry, Capture}]]

      for entry <- entries(capture) do
        assert %StepSpec{command: Capture, parent_entry: true} = entry
      end
    end
  end

  describe "once/1 and recurse/1" do
    test "a bare function that would expand a parent() entry it returned raises, naming both" do
      error = error(fn -> StepSpec.rewrite([Capture], &twice/1) end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "recurse"
      assert Exception.message(error) =~ "once"
    end

    test "a bare function whose sequence mixes a new draw and a parent() entry raises, naming both" do
      fun = fn
        %StepSpec{command: Pay} -> [parent(), [{Authorize, []}, parent()]]
        spec -> spec
      end

      error = error(fn -> StepSpec.rewrite([Pay], fun) end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "recurse"
      assert Exception.message(error) =~ "once"
    end

    test "a bare function that would expand a new draw of its own command raises, naming both" do
      fun = fn
        %StepSpec{command: Pay} -> [parent(), [{Pay, []}]]
        spec -> spec
      end

      error = error(fn -> StepSpec.rewrite([Pay], fun) end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "recurse"
      assert Exception.message(error) =~ "once"
    end

    test "a bare function may return entries it changes without expanding them" do
      fun = fn
        %StepSpec{command: Pay} -> [parent(), [{Refund, []}]]
        spec -> tag(spec)
      end

      assert [%StepSpec{command: Pay}] = StepSpec.rewrite([Pay], fun)
    end

    test "once(fun) loads where the bare function raises, and leaves nothing to resolve" do
      [capture] = StepSpec.rewrite([Capture], once(&twice/1))

      for entry <- entries(capture) do
        assert entry.alternatives == []
        assert StepSpec.resolve(entry) == entry
      end
    end

    test "recurse(fun) loads, and resolve/1 applies fun again to each entry, level by level" do
      [capture] = StepSpec.rewrite([Capture], recurse(&twice/1))

      assert shapes(capture) == [:parent, [{:parent_entry, Capture}, {:parent_entry, Capture}]]

      first = hd(entries(capture))
      assert first.alternatives == []

      resolved = StepSpec.resolve(first)
      assert shapes(resolved) == [:parent, [{:parent_entry, Capture}, {:parent_entry, Capture}]]

      deeper = resolved |> entries() |> hd() |> StepSpec.resolve()
      assert shapes(deeper) == [:parent, [{:parent_entry, Capture}, {:parent_entry, Capture}]]
    end

    test "recurse(fun) applies fun again to a new draw it produced" do
      [refund] = StepSpec.rewrite([Refund], recurse(&split_refund/1))

      for entry <- entries(refund) do
        assert entry.alternatives == []
        assert shapes(StepSpec.resolve(entry)) == [:parent, [Refund, Refund]]
      end
    end

    test "resolve/1 returns a spec with nothing pending unchanged" do
      pay = one(Pay)
      assert StepSpec.resolve(pay) == pay
    end
  end

  describe "a later function" do
    test "attaches alternatives to an entry an earlier function produced" do
      [pay] =
        [Pay]
        |> StepSpec.rewrite(once(&pay_in_two/1))
        |> StepSpec.rewrite(once(&twice/1))

      assert shapes(pay) == [:parent, [Authorize, Capture]]

      capture = Enum.find(entries(pay), &(&1.command == Capture))
      assert shapes(capture) == [:parent, [{:parent_entry, Capture}, {:parent_entry, Capture}]]
    end

    test "changes the spec and every entry an earlier function produced" do
      [pay] =
        [Pay]
        |> StepSpec.rewrite(&pay_in_two/1)
        |> StepSpec.rewrite(&tag/1)

      assert Map.has_key?(pay.assigns, :tag)

      for entry <- entries(pay) do
        assert Map.has_key?(entry.assigns, :tag)
      end
    end

    test "reaches the entries a later resolve/1 creates" do
      [refund] =
        [Refund]
        |> StepSpec.rewrite(recurse(&split_refund/1))
        |> StepSpec.rewrite(&tag/1)

      for entry <- entries(refund) do
        assert Map.has_key?(entry.assigns, :tag)

        for created <- entry |> StepSpec.resolve() |> entries() do
          assert Map.has_key?(created.assigns, :tag)
        end
      end
    end

    test "that expands a spec which runs as it is adds a level of its own" do
      [pay] =
        [Pay]
        |> StepSpec.rewrite(once(&pay_in_two/1))
        |> StepSpec.rewrite(once(&pay_or_refund/1))

      # The earlier alternatives stay; the later ones are not their siblings.
      assert length(pay.alternatives) == 2
      assert [Authorize, Capture] in shapes(pay)
      refute [Refund] in shapes(pay)

      assert Enum.any?(descendants(pay), fn spec ->
               spec.command == Pay and shapes(spec) == [:parent, [Refund]]
             end)
    end
  end
end
