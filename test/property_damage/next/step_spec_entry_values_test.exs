defmodule PropertyDamage.Next.StepSpecEntryValuesTest do
  # The values a step, an entry or an alternative takes: fields:, shared:,
  # assigns: and an alternative's when:, each a map or a function of the
  # right arity; event/3, which reads an earlier entry's predicted event;
  # and assigns: as a function of the drawn command, at generation.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Gen, Scope, Step, StepSpec}
  alias PropertyDamage.Next.StepSpec.Alternative
  alias PropertyDamage.Next.Test.Fixtures, as: F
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

  defmodule Authorized do
    @moduledoc false
    defstruct [:authorization, :amount]
  end

  defmodule Declined do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule EchoModel do
    @moduledoc false
    # The step's assigns: a function of the drawn Pay, as a step tuple key.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.StepSpecEntryValuesTest, as: T

    def steps, do: StepSpec.normalize([{T.Pay, assigns: &T.echo/1}])
    def simulator, do: F.NullSimulator
    def command_sequence_projection, do: F.EmptyProjection
  end

  defmodule MergedEchoModel do
    @moduledoc false
    # The same function, set through merge/2.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.StepSpecEntryValuesTest, as: T

    def steps,
      do: StepSpec.rewrite([T.Pay], fn spec -> StepSpec.merge(spec, assigns: &T.echo/1) end)

    def simulator, do: F.NullSimulator
    def command_sequence_projection, do: F.EmptyProjection
  end

  @doc false
  def echo(%Pay{amount: amount}), do: %{echo: Gen.integer(amount..amount)}

  defp error(fun), do: Terms.raised(fun)

  defp pay_spec, do: hd(StepSpec.normalize([Pay]))

  # Loads Pay expanded into `alternative` after parent().
  defp expand_pay(alternative) do
    StepSpec.rewrite(
      [Pay],
      once(fn
        %StepSpec{command: Pay} -> [parent(), alternative]
        spec -> spec
      end)
    )
  end

  defp sequence_of(pay), do: pay.alternatives |> Enum.at(1)

  defp assert_echoes(model) do
    plan = Next.plan(model, 5, max_steps: 6)
    assert plan.steps != []

    for %Step{key: key, command: %Pay{amount: amount}, assigns: assigns} <- plan.steps do
      assert assigns.echo == amount
      assert plan.journal.entries[{key, :assigns, :echo}] == {:integer, amount, amount..amount}
    end
  end

  defp refused(fun, key) do
    error = error(fun)
    assert %ArgumentError{} = error
    assert Exception.message(error) =~ key
  end

  describe "fields:" do
    test "is a map, on a step, on an entry and in merge/2" do
      fields = %{amount: Gen.integer(1..5)}

      assert [%StepSpec{fields: ^fields}] = StepSpec.normalize([{Pay, fields: fields}])
      assert %StepSpec{fields: ^fields} = StepSpec.merge(pay_spec(), fields: fields)

      [pay] = expand_pay([{Refund, fields: fields}])
      assert [%StepSpec{fields: ^fields}] = sequence_of(pay).entries
    end

    test "is a function of the scope, which also holds the earlier named entries" do
      one = fn %{parent: parent} -> %{amount: Gen.integer(1..parent.amount)} end
      named = fn %{predicted: %{pay: _pay}} -> %{amount: Gen.integer(1..5)} end

      assert %StepSpec{fields: ^one} = StepSpec.merge(pay_spec(), fields: one)
      assert [%StepSpec{fields: ^one}] = StepSpec.normalize([{Pay, fields: one}])

      [pay] = expand_pay([{Pay, as: :pay}, {Refund, fields: named}])
      assert [%StepSpec{as: :pay}, %StepSpec{fields: ^named}] = sequence_of(pay).entries
    end

    test "as a function of two arguments raises at load" do
      two = fn _pd, _named -> %{} end

      refused(fn -> StepSpec.normalize([{Pay, fields: two}]) end, "fields")
      refused(fn -> StepSpec.merge(pay_spec(), fields: two) end, "fields")
      refused(fn -> expand_pay([{Refund, fields: two}]) end, "fields")
    end

    test "that is neither a map nor a function raises at load" do
      refused(fn -> StepSpec.normalize([{Pay, fields: 5}]) end, "fields")
      refused(fn -> StepSpec.merge(pay_spec(), fields: 5) end, "fields")
      refused(fn -> expand_pay([{Refund, fields: 5}]) end, "fields")
    end

    test "as a function of three arguments raises at load" do
      three = fn _pd, _named, _extra -> %{} end

      refused(fn -> StepSpec.normalize([{Pay, fields: three}]) end, "fields")
      refused(fn -> expand_pay([{Refund, fields: three}]) end, "fields")
    end
  end

  describe "shared:" do
    test "is a map or a function of the scope, on a sequence's tuple" do
      map = %{first: Gen.integer(1..3)}
      fun = fn %{parent: parent} -> %{first: Gen.integer(1..parent.amount)} end

      for shared <- [map, fun] do
        [pay] = expand_pay({[{Refund, []}], shared: shared})
        assert %Alternative{shared: ^shared} = sequence_of(pay)
      end
    end

    test "that is neither a map nor a function raises at load" do
      refused(fn -> expand_pay({[{Refund, []}], shared: 5}) end, "shared")
    end

    test "as a function of two arguments raises at load" do
      refused(fn -> expand_pay({[{Refund, []}], shared: fn _pd, _more -> %{} end}) end, "shared")
    end
  end

  describe "an alternative's when:" do
    test "is a function of one argument, the scope" do
      gate = fn %{parent: parent} -> parent.amount >= 2 end

      [pay] = expand_pay({[{Refund, []}], when: gate})
      assert %Alternative{when: ^gate} = sequence_of(pay)
    end

    test "as a function of two arguments raises at load" do
      refused(fn -> expand_pay({[{Refund, []}], when: fn _pd, _more -> true end}) end, "when")
    end

    test "that is not a function raises at load" do
      refused(fn -> expand_pay({[{Refund, []}], when: :always}) end, "when")
    end
  end

  describe "assigns:" do
    test "is a map of generators, on a step, on an entry and in merge/2" do
      assigns = %{note: Gen.member_of([:quiet, :loud])}

      assert [%StepSpec{assigns: %{note: _}}] = StepSpec.normalize([{Pay, assigns: assigns}])
      assert %StepSpec{assigns: %{note: _}} = StepSpec.merge(pay_spec(), assigns: assigns)

      [pay] = expand_pay([{Refund, assigns: assigns}])
      assert [%StepSpec{assigns: %{note: _}}] = sequence_of(pay).entries
    end

    test "is a function of the drawn command, on a step, on an entry and in merge/2" do
      assert [%StepSpec{}] = StepSpec.normalize([{Pay, assigns: &echo/1}])
      assert %StepSpec{} = StepSpec.merge(pay_spec(), assigns: &echo/1)
      assert [%StepSpec{}] = expand_pay([{Pay, assigns: &echo/1}])
    end

    test "that is neither a map nor a function raises at load" do
      refused(fn -> StepSpec.normalize([{Pay, assigns: 5}]) end, "assigns")
      refused(fn -> StepSpec.merge(pay_spec(), assigns: 5) end, "assigns")
      refused(fn -> expand_pay([{Refund, assigns: 5}]) end, "assigns")
    end

    test "as a function of two arguments raises at load" do
      two = fn _command, _more -> %{} end

      refused(fn -> StepSpec.normalize([{Pay, assigns: two}]) end, "assigns")
      refused(fn -> StepSpec.merge(pay_spec(), assigns: two) end, "assigns")
    end

    test "assign_from_command/3 is gone" do
      Code.ensure_loaded!(StepSpec)
      refute function_exported?(StepSpec, :assign_from_command, 3)
    end

    test "a function of the drawn command, as a step key, gives each step its assigns" do
      assert_echoes(EchoModel)
    end

    test "a function of the drawn command, set through merge/2, gives each step its assigns" do
      assert_echoes(MergedEchoModel)
    end
  end

  describe "event/3" do
    defp scope_with(predicted),
      do: %Scope{state: %{}, parent: nil, shared: %{}, predicted: predicted}

    test "returns the single event of the module among an entry's predicted events" do
      authorized = %Authorized{authorization: "auth-1", amount: 7}
      scope = scope_with(%{auth: [%Declined{amount: 1}, authorized]})

      assert Command.event(scope, :auth, Authorized) == authorized
    end

    test "raises, naming the module, when the entry predicts no such event" do
      for events <- [[], [%Declined{amount: 1}]] do
        error = error(fn -> Command.event(scope_with(%{auth: events}), :auth, Authorized) end)

        assert %ArgumentError{} = error
        assert Exception.message(error) =~ inspect(Authorized)
      end
    end
  end
end
