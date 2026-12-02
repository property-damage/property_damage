defmodule PropertyDamage.Next.StepSpecPublicFieldsTest do
  # A spec's struct holds what a model writes and what PD records on it,
  # never the bookkeeping resolve/1 needs only while it runs. A later
  # function still applies once to each spec that resolving creates; the
  # tests of later functions pin that.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.{Gen, StepSpec}

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defp twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
  defp twice(spec), do: spec

  defp tag(spec), do: StepSpec.merge(spec, assigns: %{tag: Gen.member_of([:a, :b])})

  test "the struct has no key for the marks resolve/1 sets while it runs" do
    refute Map.has_key?(StepSpec.__struct__(), :carried)
  end

  test "a resolved entry and every spec below it hold only the struct's own keys" do
    [capture] =
      [Capture]
      |> StepSpec.rewrite(once(&twice/1))
      |> StepSpec.rewrite(once(&twice/1))
      |> StepSpec.rewrite(&tag/1)

    keys = StepSpec.__struct__() |> Map.keys() |> Enum.sort()

    for spec <- tree(StepSpec.resolve(capture)) do
      assert spec |> Map.keys() |> Enum.sort() == keys
    end
  end

  defp tree(%StepSpec{alternatives: alternatives} = spec) do
    entries = for %{entries: [_ | _] = entries} <- alternatives, entry <- entries, do: entry
    [spec | Enum.flat_map(entries, &tree(&1 |> StepSpec.resolve()))]
  end
end
