defmodule PropertyDamage.Next.StepSpecTest do
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.{Command, Gen, StepSpec}
  alias PropertyDamage.Next.Test.Fixtures.{FieldsEcho, NotACommand}
  alias PropertyDamage.Next.Test.Scheme.{Pay, Refund}
  alias PropertyDamage.Next.Test.Terms

  defmodule Layers do
    @moduledoc false
    def small_amounts(%StepSpec{command: Pay} = spec),
      do: StepSpec.merge(spec, fields: %{amount: Gen.integer(1..10)})

    def small_amounts(spec), do: spec

    def heavier(%StepSpec{} = spec), do: %{spec | weight: spec.weight + 1}

    def unchanged(spec), do: spec

    def not_a_spec(_spec), do: :not_a_spec

    def echo_amount(%{amount: amount}), do: Gen.integer(amount..amount)
  end

  defp pay_spec, do: hd(StepSpec.normalize([Pay]))

  defp message(fun), do: Exception.message(Terms.raised(fun))

  describe "normalize/1" do
    test "a bare module is the module with PD's defaults" do
      assert [%StepSpec{command: Pay, weight: 1, when: nil, fields: nil} = spec] =
               StepSpec.normalize([Pay])

      assert spec.assigns == %{}
      assert spec.history == []
    end

    test "a module with a keyword list takes weight, when: and fields:" do
      possible? = &Refund.possible?/1

      assert [
               %StepSpec{
                 command: Refund,
                 weight: 3,
                 when: ^possible?,
                 fields: %{amount: 5}
               }
             ] =
               StepSpec.normalize([
                 {Refund, weight: 3, when: possible?, fields: %{amount: 5}}
               ])
    end

    test "a spec struct is taken as it is" do
      spec = pay_spec() |> StepSpec.merge(assigns: %{note: Gen.member_of([:quiet])})
      assert StepSpec.normalize([spec]) == [spec]
    end

    test "PD's keys are checked strictly" do
      assert message(fn -> StepSpec.normalize([{Pay, wieght: 2}]) end) =~ "wieght"
      assert message(fn -> StepSpec.normalize([{Pay, opts: [max_share: 0.5]}]) end) =~ "opts"
    end

    test "there is no overrides key" do
      assert message(fn -> StepSpec.normalize([{Pay, overrides: %{amount: 5}}]) end) =~
               "overrides"
    end

    test "a module that is not a command module is refused, naming it" do
      assert message(fn -> StepSpec.normalize([NotACommand]) end) =~ inspect(NotACommand)
      assert message(fn -> StepSpec.normalize([{String, []}]) end) =~ "String"
    end
  end

  describe "assigns" do
    test "merge/2 sets one assign key to a generator" do
      generator = Gen.member_of([:quiet, :loud])

      assert StepSpec.merge(pay_spec(), assigns: %{note: generator}).assigns ==
               %{note: generator}
    end

    test "merge/2 accepts every kind of generator and a mint as an assign" do
      for generator <- [
            Gen.integer(1..3),
            Gen.constant(:x),
            StreamData.integer(1..3),
            :an_atom,
            {StreamData.boolean(), :an_atom},
            PropertyDamage.mint_per_run(:uuid)
          ] do
        assert %StepSpec{} = StepSpec.merge(pay_spec(), assigns: %{note: generator})
      end
    end

    test "merge/2 refuses an assign that is not a generator, at the call, naming the key" do
      for value <- [5, 1..5, fn -> 1 end, %{a: Gen.boolean()}, [1, 2], "text"] do
        error = Terms.raised(fn -> StepSpec.merge(pay_spec(), assigns: %{note: value}) end)

        assert %ArgumentError{} = error
        assert Exception.message(error) =~ "the assign :note: expected a generator"
        assert Exception.message(error) =~ "constant"
      end
    end

    test "merge/2 refuses a from/2 marker as an assign, which belongs in a command's map" do
      marker = Command.from(:amount, fn a -> Gen.integer(a..a) end)

      assert %ArgumentError{} =
               Terms.raised(fn -> StepSpec.merge(pay_spec(), assigns: %{note: marker}) end)
    end

    test "merge/2 sets each key of an assigns: map" do
      spec = StepSpec.merge(pay_spec(), assigns: %{note: Gen.boolean(), tag: Gen.member_of([:t])})
      assert Map.keys(spec.assigns) |> Enum.sort() == [:note, :tag]
    end

    test "an assigns: function in merge/2 records a function of the drawn command" do
      echo = fn command -> %{echo: Layers.echo_amount(command)} end
      spec = StepSpec.merge(pay_spec(), assigns: echo)

      assert spec.assign_funs == [echo]
      assert spec.assigns == %{}
    end
  end

  describe "fields" do
    test "merge/2 refuses a fields: key the command does not have, at the call" do
      assert message(fn -> StepSpec.merge(pay_spec(), fields: %{amout: Gen.integer(1..2)}) end) =~
               "amout"
    end

    test "merge/2 merges a fields: map into the one the step wrote" do
      [spec] = StepSpec.normalize([{FieldsEcho, fields: %{a: 1, b: 2}}])

      merged = StepSpec.merge(spec, fields: %{b: 3})
      assert merged.fields == %{a: 1, b: 3}
    end
  end

  describe "rewrite/2 with a function that returns a spec" do
    test "applies one function to every spec" do
      [pay, refund] = StepSpec.rewrite([Pay, Refund], &Layers.heavier/1)

      assert pay.weight == 2
      assert refund.weight == 2
    end

    test "applies each function of a chain, in order" do
      [pay] =
        [{Pay, weight: 2}]
        |> StepSpec.rewrite(&Layers.heavier/1)
        |> StepSpec.rewrite(&Layers.small_amounts/1)

      assert pay.weight == 3
      assert Map.keys(pay.fields) == [:amount]
    end

    test "records the function in the history of the spec it changed" do
      [pay, refund] = StepSpec.rewrite([Pay, Refund], &Layers.small_amounts/1)

      assert Terms.mentions?(pay.history, &Layers.small_amounts/1)
      assert refund.fields == nil
    end

    test "a function that changes no spec does not raise and is recorded" do
      specs = StepSpec.normalize([Pay, Refund])
      result = StepSpec.rewrite(specs, &Layers.unchanged/1)

      assert Enum.map(result, &%{&1 | history: []}) == specs
      layer = &Layers.unchanged/1
      assert Enum.any?(result, &Terms.mentions?(&1.history, layer))
    end

    test "a function that returns something other than a spec raises, naming the function" do
      assert message(fn -> StepSpec.rewrite([Pay], &Layers.not_a_spec/1) end) =~ "not_a_spec"
    end
  end
end
