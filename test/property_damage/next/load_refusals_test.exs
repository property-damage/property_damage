defmodule PropertyDamage.Next.LoadRefusalsTest do
  # What a model may not write, refused when it loads: a when:, fields: or
  # shared: function of any arity but one, two entries of one sequence with
  # equal names, a name that would not print the same on every run, and
  # weight: on an entry. Each refusal is an ArgumentError naming the key and
  # the place, and each sits beside its accepting twin. A message may show
  # the refused function, whose text names this module, so the module's
  # name holds none of the place words the tests look for.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.StepSpec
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

  defp one(_scope), do: true
  defp two(_scope, _more), do: true
  defp none, do: true

  defp fields_one(_scope), do: %{}
  defp fields_two(_scope, _named), do: %{}
  defp fields_none, do: %{}

  # Pay expanded into `alternatives`.
  defp expand_pay(alternatives) do
    StepSpec.rewrite(
      [Pay],
      once(fn
        %StepSpec{command: Pay} -> alternatives
        spec -> spec
      end)
    )
  end

  defp entry(keyword), do: expand_pay([parent(), [{Refund, keyword}]])
  defp alternative(keyword), do: expand_pay([parent(), {[{Refund, []}], keyword}])
  defp step(keyword), do: StepSpec.normalize([{Pay, keyword}])
  defp merged(keyword), do: StepSpec.merge(hd(StepSpec.normalize([Pay])), keyword)

  defp refused(fun, key, place) do
    error = Terms.raised(fun)

    assert %ArgumentError{} = error
    assert Exception.message(error) =~ key
    assert String.downcase(Exception.message(error)) =~ place
  end

  defp accepted(fun) do
    result =
      try do
        fun.()
      rescue
        error -> flunk("expected the model to load, got: #{Exception.message(error)}")
      end

    assert match?(%StepSpec{}, result) or match?([%StepSpec{} | _], result)
  end

  describe "when:" do
    test "of two arguments at a step raises, and of one argument loads" do
      refused(fn -> step(when: &two/2) end, "when:", "step")
      accepted(fn -> step(when: &one/1) end)
    end

    test "of two arguments at an alternative raises, and of one argument loads" do
      refused(fn -> alternative(when: &two/2) end, "when:", "alternative")
      accepted(fn -> alternative(when: &one/1) end)
    end

    test "of two arguments at an entry raises, and of one argument loads" do
      refused(fn -> entry(when: &two/2) end, "when:", "entry")
      accepted(fn -> entry(when: &one/1) end)
    end

    test "of no argument raises at a step, at an alternative and at an entry" do
      refused(fn -> step(when: &none/0) end, "when:", "step")
      refused(fn -> alternative(when: &none/0) end, "when:", "alternative")
      refused(fn -> entry(when: &none/0) end, "when:", "entry")
    end
  end

  describe "fields:" do
    test "of two arguments at a step raises, and of one argument loads" do
      refused(fn -> step(fields: &fields_two/2) end, "fields:", "step")
      refused(fn -> StepSpec.rewrite([{Pay, fields: &fields_two/2}], & &1) end, "fields:", "step")
      accepted(fn -> step(fields: &fields_one/1) end)
    end

    test "of two arguments at an entry raises, and of one argument loads" do
      refused(fn -> entry(fields: &fields_two/2) end, "fields:", "entry")
      accepted(fn -> entry(fields: &fields_one/1) end)
    end

    test "of two arguments through merge/2 raises, and of one argument is set" do
      refused(fn -> merged(fields: &fields_two/2) end, "fields:", "merge")
      accepted(fn -> merged(fields: &fields_one/1) end)
    end

    test "of no argument raises at a step, at an entry and through merge/2" do
      refused(fn -> step(fields: &fields_none/0) end, "fields:", "step")
      refused(fn -> entry(fields: &fields_none/0) end, "fields:", "entry")
      refused(fn -> merged(fields: &fields_none/0) end, "fields:", "merge")
    end
  end

  describe "shared:" do
    test "of two arguments raises, and of one argument loads" do
      refused(fn -> alternative(shared: &fields_two/2) end, "shared:", "alternative")
      accepted(fn -> alternative(shared: &fields_one/1) end)
    end

    test "of no argument raises" do
      refused(fn -> alternative(shared: &fields_none/0) end, "shared:", "alternative")
    end
  end

  describe "as:" do
    test "two entries of one sequence with equal names raise, and distinct names load" do
      refused(
        fn -> expand_pay([parent(), [{Refund, as: :refund}, {Refund, as: :refund}]]) end,
        "as:",
        "entry"
      )

      refused(
        fn ->
          expand_pay([parent(), [{Refund, as: {:refund, 1}}, {Refund, as: {:refund, 1}}]])
        end,
        "as:",
        "entry"
      )

      accepted(fn ->
        expand_pay([parent(), [{Refund, as: {:refund, 1}}, {Refund, as: {:refund, 2}}]])
      end)
    end

    test "one name in two different sequences loads" do
      accepted(fn ->
        expand_pay([parent(), [{Refund, as: {:refund, 1}}], [{Refund, as: {:refund, 1}}]])
      end)
    end

    test "a name holding a function raises, and one holding an integer loads" do
      refused(fn -> entry(as: {:refund, &fields_one/1}) end, "as:", "entry")
      accepted(fn -> entry(as: {:refund, 1}) end)
    end

    test "a name holding a pid nested in a list raises, and one holding integers loads" do
      refused(fn -> entry(as: {:refund, [self()]}) end, "as:", "entry")
      accepted(fn -> entry(as: {:refund, [1]}) end)
    end

    test "a name holding a reference or a port, at any depth, raises" do
      [port | _ports] = Port.list()

      refused(fn -> entry(as: {:refund, %{id: make_ref()}}) end, "as:", "entry")
      refused(fn -> entry(as: [{:refund, port}]) end, "as:", "entry")
      accepted(fn -> entry(as: [{:refund, %{id: "alice"}}]) end)
    end
  end

  describe "weight:" do
    test "on an entry raises, and an entry without it loads" do
      refused(fn -> entry(weight: 2) end, "weight:", "entry")
      accepted(fn -> entry(fields: %{amount: 1}) end)
    end
  end
end
