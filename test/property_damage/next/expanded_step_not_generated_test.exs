defmodule PropertyDamage.Next.ExpandedStepNotGeneratedTest do
  # A model may load with expanded steps and steps that set fields:, but
  # generation does not draw them yet: building a plan of such a model
  # raises, naming the step's command.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Model
  alias PropertyDamage.Next.Test.Scheme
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

  defmodule ExpandedModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [parent: 0]

    alias PropertyDamage.Next.ExpandedStepNotGeneratedTest.{Pay, Refund}
    alias PropertyDamage.Next.StepSpec
    alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

    def steps do
      StepSpec.rewrite([Pay], fn
        %StepSpec{command: Pay} -> [parent(), [{Refund, []}]]
        spec -> spec
      end)
    end

    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule FieldsModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.ExpandedStepNotGeneratedTest.Pay
    alias PropertyDamage.Next.{Gen, StepSpec}
    alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

    def steps, do: StepSpec.normalize([{Pay, fields: %{amount: Gen.integer(1..5)}}])
    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defp refused(fun) do
    error = Terms.raised(fun)

    assert %ArgumentError{} = error
    assert Exception.message(error) =~ inspect(Pay)
  end

  test "plan/3 on a model with an expanded step raises, naming its command" do
    assert [_pay] = Model.specs!(ExpandedModel)
    refused(fn -> Next.plan(ExpandedModel, 1, max_steps: 3) end)
  end

  test "plan/3 on a model with a step that sets fields: raises, naming its command" do
    assert [_pay] = Model.specs!(FieldsModel)
    refused(fn -> Next.plan(FieldsModel, 1, max_steps: 3) end)
  end

  test "run/1 on a model with an expanded step raises, naming its command" do
    assert [_pay] = Model.specs!(ExpandedModel)

    refused(fn ->
      Next.run(model: ExpandedModel, adapter: Scheme.Adapter, seed: 1, max_steps: 3, max_plans: 1)
    end)
  end
end
