defmodule PropertyDamage.Next.CompareRefusalTextTest do
  # A projection with a `@compare` is refused at load, and the reason names
  # the one-target run, not a run of each plan more than once.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.Checks

  defmodule Projection do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state

    @compare every: :end
    def observed(state, _root), do: state
  end

  defmodule Model do
    @moduledoc false
    def command_sequence_projection, do: PropertyDamage.Next.Test.Fixtures.EmptyProjection
    def check_projections, do: [PropertyDamage.Next.CompareRefusalTextTest.Projection]
  end

  test "the refusal says a run has one target" do
    error = assert_raise ArgumentError, fn -> Checks.load!(Model) end

    assert Exception.message(error) =~
             "declares @compare, which is not supported by this engine: " <>
               "a run has one target, so there is nothing to compare"
  end
end
