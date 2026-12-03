defmodule PropertyDamage.Next.StepSpecMergeFieldsTest do
  # `StepSpec.merge(spec, fields: later)` on a spec whose `fields:` is
  # `earlier` composes the two: each side is resolved, a map as it is and a
  # function called with the scope, and the later keys win over the earlier
  # ones while the earlier keys the later side does not name stay. This
  # holds for a map or a function on either side. The command's generator
  # tells the test process the fields it receives.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Journal, Model, StepSpec}
  alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

  defmodule Item do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:a, :b, :c]

    def generator(_state, fields) do
      send(self(), {:item_fields, fields})
      Map.merge(%{a: 0, b: 0, c: 0}, fields)
    end
  end

  defmodule Sides do
    @moduledoc false
    # The earlier side writes a and b, the later side b and c, each as a map
    # or as a function of the scope.
    def earlier(:map), do: %{a: 1, b: 1}
    def earlier(:function), do: &__MODULE__.earlier_fields/1
    def later(:map), do: %{b: 2, c: 2}
    def later(:function), do: &__MODULE__.later_fields/1

    def earlier_fields(%PropertyDamage.Next.Scope{}), do: %{a: 1, b: 1}
    def later_fields(%PropertyDamage.Next.Scope{}), do: %{b: 2, c: 2}

    def steps(earlier, later) do
      [Item]
      |> StepSpec.normalize()
      |> Enum.map(&StepSpec.merge(&1, fields: earlier(earlier)))
      |> Enum.map(&StepSpec.merge(&1, fields: later(later)))
    end
  end

  for earlier <- [:map, :function], later <- [:map, :function] do
    name =
      Module.concat(
        __MODULE__,
        "#{Macro.camelize(to_string(earlier))}Then#{Macro.camelize(to_string(later))}"
      )

    defmodule name do
      @moduledoc false
      use PropertyDamage.Next.Model

      alias PropertyDamage.Next.StepSpecMergeFieldsTest.Sides

      @earlier earlier
      @later later

      def steps, do: Sides.steps(@earlier, @later)
      def simulator, do: NullSimulator
      def command_sequence_projection, do: EmptyProjection
    end
  end

  defp model(earlier, later),
    do:
      Module.concat(
        __MODULE__,
        "#{Macro.camelize(to_string(earlier))}Then#{Macro.camelize(to_string(later))}"
      )

  defp received(acc \\ []) do
    receive do
      {:item_fields, fields} -> received([fields | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  for earlier <- [:map, :function], later <- [:map, :function] do
    @earlier earlier
    @later later

    test "a #{later} merged over a #{earlier}: the command receives the earlier keys and the later keys, the later winning" do
      model = model(@earlier, @later)
      received()
      plan = Next.plan(model, 1, max_steps: 2)

      assert [_ | _] = plan.steps
      assert received() == List.duplicate(%{a: 1, b: 2, c: 2}, length(plan.steps))

      for step <- plan.steps, do: assert(step.command == %Item{a: 1, b: 2, c: 2})
    end

    test "a #{later} merged over a #{earlier}: the model's fingerprint is the same on two loads" do
      model = model(@earlier, @later)
      first = Journal.fingerprint(Model.specs!(model))
      second = Journal.fingerprint(Model.specs!(model))
      assert first == second

      plan = Next.plan(model, 1, max_steps: 2)
      assert Next.plan(model, plan.journal).steps == plan.steps
    end
  end
end
