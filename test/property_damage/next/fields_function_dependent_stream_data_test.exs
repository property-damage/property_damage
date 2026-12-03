defmodule PropertyDamage.Next.FieldsFunctionDependentStreamDataTest do
  # A fields: function reads its scope, so a StreamData generator it returns
  # can depend on other draws, as one a from/2 function returns does. The
  # two forms meet the same treatment: in warn mode the site is on the kept
  # list and warned about once, and in raise mode generation raises
  # DependentStreamDataError at the first draw. One of PD's descriptions, a
  # fields: map and a value the command's generator replaces are left as
  # they are.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.Test.OwnLog, only: [with_own_log: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{DependentStreamDataError, Gen, StepSpec}
  alias PropertyDamage.Next.Test.Fixtures, as: F

  defmodule State do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{top: 9}

    @impl true
    def apply(state, _event), do: state
  end

  defmodule ViaFields do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..3)}, fields)
  end

  defmodule ViaFrom do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:top, :amount]

    def generator(_state, _fields),
      do: %{top: integer(9..9), amount: from(:top, fn top -> StreamData.integer(1..top) end)}
  end

  defmodule Stubborn do
    @moduledoc false
    # Keeps its own generator for every field the step writes.
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, _fields), do: %{amount: integer(1..3)}
  end

  defmodule ModelBase do
    @moduledoc false
    defmacro __using__(_opts) do
      quote do
        use PropertyDamage.Next.Model
        def simulator, do: F.NullSimulator
        def command_sequence_projection, do: State
      end
    end
  end

  defmodule FieldsModel do
    @moduledoc false
    use ModelBase

    def steps,
      do:
        StepSpec.normalize([
          {ViaFields, fields: fn %{state: s} -> %{amount: StreamData.integer(1..s.top)} end}
        ])
  end

  defmodule FromModel do
    @moduledoc false
    use ModelBase
    def steps, do: StepSpec.normalize([ViaFrom])
  end

  defmodule DescriptionModel do
    @moduledoc false
    use ModelBase

    def steps,
      do:
        StepSpec.normalize([
          {ViaFields, fields: fn %{state: s} -> %{amount: Gen.integer(1..s.top)} end}
        ])
  end

  defmodule MapModel do
    @moduledoc false
    use ModelBase
    def steps, do: StepSpec.normalize([{ViaFields, fields: %{amount: StreamData.integer(1..9)}}])
  end

  defmodule MergedModel do
    @moduledoc false
    # A fields: map merged over a fields: function, and the reverse: the
    # map's StreamData generator wins its key.
    use ModelBase

    def steps do
      map = %{amount: StreamData.integer(1..9)}
      function = fn %{state: s} -> %{amount: StreamData.integer(1..s.top)} end

      [ViaFields, ViaFields]
      |> StepSpec.normalize()
      |> Enum.with_index()
      |> Enum.map(fn
        {spec, 0} -> spec |> StepSpec.merge(fields: function) |> StepSpec.merge(fields: map)
        {spec, 1} -> spec |> StepSpec.merge(fields: map)
      end)
    end
  end

  defmodule MergedFunctionModel do
    @moduledoc false
    # A fields: function merged over a fields: map: the function's StreamData
    # generator wins its key.
    use ModelBase

    def steps do
      [ViaFields]
      |> StepSpec.normalize()
      |> Enum.map(fn spec ->
        spec
        |> StepSpec.merge(fields: %{amount: StreamData.integer(1..9)})
        |> StepSpec.merge(fields: fn %{state: s} -> %{amount: StreamData.integer(1..s.top)} end)
      end)
    end
  end

  defmodule StubbornModel do
    @moduledoc false
    use ModelBase

    def steps,
      do:
        StepSpec.normalize([
          {Stubborn, fields: fn _pd -> %{amount: StreamData.integer(1..9)} end}
        ])
  end

  @fields_site %{site: :fields, command: ViaFields, key: :amount, spec: 1}
  @from_site %{site: :field, command: ViaFrom, key: :amount, spec: nil}

  @merged_text "a StreamData generator. PropertyDamage's engine cannot fit its value when the " <>
                 "field it depends on changes. Return one of PropertyDamage's descriptions " <>
                 "instead: integer/1, " <>
                 "member_of/1 or boolean/0."

  defp plan(model, mode), do: Next.plan(model, 1, max_steps: 3, dependent_stream_data: mode)

  # The number of warnings in `log`: each names PD's three descriptions once.
  defp warnings(log), do: log |> String.split("boolean/0") |> length() |> Kernel.-(1)

  test "warn mode: the fields: form keeps its site and warns once, as the from/2 form does" do
    {fields_plan, fields_log} = with_own_log(fn -> plan(FieldsModel, :warn) end)
    {from_plan, from_log} = with_own_log(fn -> plan(FromModel, :warn) end)

    assert length(fields_plan.steps) == 3
    assert length(from_plan.steps) == 3
    assert fields_plan.kept == [@fields_site]
    assert from_plan.kept == [@from_site]
    assert warnings(fields_log) == 1
    assert warnings(from_log) == 1
    assert fields_log =~ inspect(ViaFields) <> ", field :amount: the fields: function returned"
    assert from_log =~ inspect(ViaFrom) <> ", field :amount: the from/2 function returned"

    for step <- fields_plan.steps, do: assert(step.command.amount in 1..9)
  end

  test "raise mode: the fields: form raises at its first draw, as the from/2 form does" do
    fields_error = assert_raise DependentStreamDataError, fn -> plan(FieldsModel, :raise) end
    from_error = assert_raise DependentStreamDataError, fn -> plan(FromModel, :raise) end

    assert fields_error.site == @fields_site
    assert from_error.site == @from_site

    assert Exception.message(fields_error) =~
             inspect(ViaFields) <> ", field :amount: the fields: function returned "

    assert Exception.message(from_error) =~
             inspect(ViaFrom) <> ", field :amount: the from/2 function returned "

    assert Exception.message(fields_error) =~ @merged_text
    assert Exception.message(from_error) =~ @merged_text
  end

  test "a description from a fields: function, a fields: map and a replaced value are left as they are" do
    for model <- [DescriptionModel, MapModel, StubbornModel], mode <- [:warn, :raise] do
      {plan, log} = with_own_log(fn -> plan(model, mode) end)

      assert length(plan.steps) == 3, inspect({model, mode})
      assert plan.kept == [], inspect({model, mode})
      assert warnings(log) == 0, inspect({model, mode})
    end
  end

  test "merged fields: the side that wins a key decides, a map's generator left as it is, a function's kept" do
    {map_wins, map_log} = with_own_log(fn -> plan(MergedModel, :warn) end)
    {function_wins, function_log} = with_own_log(fn -> plan(MergedFunctionModel, :warn) end)

    assert map_wins.steps != []
    assert map_wins.kept == []
    assert warnings(map_log) == 0
    assert function_wins.kept == [@fields_site]
    assert warnings(function_log) == 1
  end
end
