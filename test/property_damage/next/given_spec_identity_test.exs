defmodule PropertyDamage.Next.GivenSpecIdentityTest do
  # Only the spec a function given to rewrite/2 received raises when the
  # function returns it as an alternative or an entry. A spec the function
  # builds itself is a new draw, even when it equals the received one field
  # for field.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.StepSpec.Alternative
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

  # A spec of `Pay` built inside the function, equal to the one the
  # function receives for the member `Pay`.
  defp built_pay, do: hd(StepSpec.normalize([Pay]))

  defp shapes(%StepSpec{alternatives: alternatives}) do
    Enum.map(alternatives, fn
      %Alternative{entries: :parent} -> :parent
      %Alternative{entries: entries} -> Enum.map(entries, &{&1.command, &1.parent_entry})
    end)
  end

  describe "a spec the function builds, equal to the received one" do
    test "is a new draw as an alternative" do
      [pay] =
        StepSpec.rewrite([Pay], once(fn _spec -> [parent(), built_pay()] end))

      assert built_pay() == hd(StepSpec.normalize([Pay]))
      assert shapes(pay) == [:parent, [{Pay, false}]]
    end

    test "is a new draw as an alternative in a weighted tuple" do
      [pay] =
        StepSpec.rewrite([Pay], once(fn _spec -> [parent(), {built_pay(), weight: 2}] end))

      assert shapes(pay) == [:parent, [{Pay, false}]]
      assert [_parent, %Alternative{weight: 2}] = pay.alternatives
    end

    test "is a new draw as an entry" do
      [pay] =
        StepSpec.rewrite([Pay], once(fn _spec -> [parent(), [{Refund, []}, built_pay()]] end))

      assert shapes(pay) == [:parent, [{Refund, false}, {Pay, false}]]
    end

    test "is a new draw for a later function that expands a spec with alternatives" do
      [pay] =
        [Pay]
        |> StepSpec.rewrite(once(fn _spec -> [parent(), [{Refund, []}]] end))
        |> StepSpec.rewrite(
          once(fn
            %StepSpec{command: Pay} -> [parent(), [built_pay()]]
            spec -> spec
          end)
        )

      assert [:parent, [{Pay, false}]] in Enum.map(nested(pay), &shapes/1)
    end
  end

  describe "the received spec itself" do
    test "raises as an alternative, naming parent()" do
      assert_given_raises(fn spec -> [parent(), spec] end)
    end

    test "raises as an alternative in a weighted tuple, naming parent()" do
      assert_given_raises(fn spec -> [parent(), {spec, weight: 2}] end)
    end

    test "raises as an entry, naming parent()" do
      assert_given_raises(fn spec -> [parent(), [{Refund, []}, spec]] end)
    end

    test "raises for a later function that expands a spec with alternatives" do
      [pay] = StepSpec.rewrite([Pay], once(fn _spec -> [parent(), [{Refund, []}]] end))

      error =
        Terms.raised(fn ->
          StepSpec.rewrite(
            [pay],
            once(fn
              %StepSpec{command: Pay} = spec -> [parent(), [spec]]
              spec -> spec
            end)
          )
        end)

      assert %ArgumentError{} = error
      assert Exception.message(error) =~ "write parent() to keep it as it is"
    end
  end

  defp assert_given_raises(fun) do
    error = Terms.raised(fn -> StepSpec.rewrite([Pay], once(fun)) end)

    assert %ArgumentError{} = error
    assert Exception.message(error) =~ "returned the spec it received"
    assert Exception.message(error) =~ "write parent() to keep it as it is"
  end

  # The specs that hang below `spec`'s alternatives, at every depth.
  defp nested(%StepSpec{alternatives: alternatives}) do
    for %Alternative{entries: [_ | _] = entries} <- alternatives,
        entry <- entries,
        spec <- [entry | nested(entry)],
        do: spec
  end
end
