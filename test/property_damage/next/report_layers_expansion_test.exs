defmodule PropertyDamage.Next.ReportLayersExpansionTest do
  # A layer that expands a spec into alternatives is counted by the run
  # report like a layer that changes a spec, under its own name.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1, recurse: 1]

  alias PropertyDamage.Next.{Report, StepSpec}

  defmodule A do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: 1}, fields)
  end

  defmodule B do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: 1}, fields)
  end

  defmodule L do
    @moduledoc false
    alias PropertyDamage.Next.StepSpec
    import PropertyDamage.Next.StepSpec, only: [parent: 0]

    def expand(%StepSpec{command: A}), do: [parent(), [B]]
    def expand(spec), do: spec

    def change(%StepSpec{command: B} = spec), do: %{spec | weight: 5}
    def change(spec), do: spec

    def change_a(%StepSpec{command: A} = spec), do: %{spec | weight: 7}
    def change_a(spec), do: spec

    def nothing(spec), do: spec

    def alone(%StepSpec{command: A}), do: [[B]]
    def alone(spec), do: spec

    def drop(%StepSpec{command: A}), do: [[B]]
    def drop(spec), do: spec
  end

  defp counts(specs),
    do: Enum.map(Report.layers(specs), fn %{layer: layer, specs_changed: n} -> {layer, n} end)

  defp name(fun), do: "#{inspect(L)}.#{fun}/1"

  test "a layer that expands one spec of two counts that spec" do
    specs = StepSpec.rewrite([A, B], once(&L.expand/1))
    assert counts(specs) == [{name(:expand), 1}]
  end

  test "a model whose only spec is expanded still lists the layer" do
    specs = StepSpec.rewrite([A], once(&L.expand/1))
    assert counts(specs) == [{name(:expand), 1}]
  end

  test "a recursing layer that expands a spec counts it" do
    specs = StepSpec.rewrite([A, B], recurse(&L.expand/1))
    assert counts(specs) == [{name(:expand), 1}]
  end

  test "an expansion in a later layer is not shifted onto an earlier layer" do
    specs =
      [A, B]
      |> StepSpec.rewrite(&L.nothing/1)
      |> StepSpec.rewrite(once(&L.expand/1))

    assert counts(specs) == [{name(:nothing), 0}, {name(:expand), 1}]
  end

  test "a later layer that changes an expanded spec is counted under its own layer" do
    specs =
      [A, B]
      |> StepSpec.rewrite(once(&L.expand/1))
      |> StepSpec.rewrite(&L.change_a/1)
      |> StepSpec.rewrite(&L.change/1)

    assert counts(specs) == [{name(:expand), 1}, {name(:change_a), 1}, {name(:change), 1}]
  end

  test "a layer that expands a spec an earlier layer expanded is counted once, under itself" do
    specs =
      [A, B]
      |> StepSpec.rewrite(once(&L.expand/1))
      |> StepSpec.rewrite(once(&L.expand/1))

    assert counts(specs) == [{name(:expand), 1}, {name(:expand), 1}]
  end

  test "a list dropped for a spec without a parent() alternative counts as unchanged" do
    specs =
      [A, B]
      |> StepSpec.rewrite(once(&L.alone/1))
      |> StepSpec.rewrite(&L.drop/1)
      |> StepSpec.rewrite(&L.change/1)

    assert [{_, 1}, {_, 0}, {_, 1}] = counts(specs)
  end

  test "every spec records one history entry per call" do
    specs =
      [A, B]
      |> StepSpec.rewrite(once(&L.expand/1))
      |> StepSpec.rewrite(&L.drop/1)

    assert Enum.all?(specs, &(length(&1.history) == 2))
  end
end
