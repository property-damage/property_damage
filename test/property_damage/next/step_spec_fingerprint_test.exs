defmodule PropertyDamage.Next.StepSpecFingerprintTest do
  # The fingerprint by which PD refuses to replay a journal on a changed
  # model covers the alternatives, their weights and their entries, at any
  # depth, and keeps its value for a spec list with no alternatives.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Gen, Journal, Model, ModelChangedError, StepSpec}
  alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}
  alias PropertyDamage.Next.Test.Scheme

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]

    # Tells the test process that generation reached this step.
    def generator(_state, _opts) do
      send(self(), :generated)
      %{amount: integer(1..100)}
    end
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:authorization, :amount]
  end

  defmodule Steps do
    @moduledoc false
    # Pay expanded into a sequence, whose Capture entry is expanded again.
    # Each option changes one thing.
    import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

    alias PropertyDamage.Next.StepSpecFingerprintTest.{Authorize, Capture, Pay, Refund}

    def build(opts \\ []) do
      [Pay, Refund]
      |> StepSpec.rewrite(once(&pay(&1, opts)))
      |> StepSpec.rewrite(once(&capture(&1, opts)))
    end

    defp pay(%StepSpec{command: Pay}, opts) do
      first = if opts[:entry_module], do: Refund, else: Authorize
      extra = if opts[:extra_entry], do: [{Refund, []}], else: []
      sequence = [{first, []}, {Capture, []}] ++ extra

      alternatives = [parent(), {sequence, weight: Keyword.get(opts, :weight, 2)}]
      if opts[:extra_alternative], do: alternatives ++ [[{Refund, []}]], else: alternatives
    end

    defp pay(spec, _opts), do: spec

    defp capture(%StepSpec{command: Capture}, opts),
      do: [{parent(), weight: Keyword.get(opts, :nested_weight, 1)}, [parent(), parent()]]

    defp capture(spec, _opts), do: spec
  end

  defmodule LightModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.StepSpecFingerprintTest.Steps

    def steps, do: Steps.build(weight: 2)
    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule HeavyModel do
    @moduledoc false
    # LightModel with the sequence's weight raised from 2 to 3.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.StepSpecFingerprintTest.Steps

    def steps, do: Steps.build(weight: 3)
    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defp with_ids(specs),
    do: specs |> Enum.with_index(1) |> Enum.map(fn {spec, id} -> %{spec | id: id} end)

  defp fingerprint(opts), do: opts |> Steps.build() |> with_ids() |> Journal.fingerprint()

  test "the same model built twice gives the same fingerprint" do
    assert fingerprint([]) == fingerprint([])
  end

  test "an alternative's weight changes the fingerprint" do
    refute fingerprint([]) == fingerprint(weight: 3)
  end

  test "one alternative more changes the fingerprint" do
    refute fingerprint([]) == fingerprint(extra_alternative: true)
  end

  test "an entry's command module changes the fingerprint" do
    refute fingerprint([]) == fingerprint(entry_module: true)
  end

  test "one entry more in a sequence changes the fingerprint" do
    refute fingerprint([]) == fingerprint(extra_entry: true)
  end

  test "a nested alternative's weight changes the fingerprint" do
    refute fingerprint([]) == fingerprint(nested_weight: 2)
  end

  test "a journal saved before an alternative's weight changed is refused before generation" do
    recorded = Journal.fingerprint(Model.specs!(LightModel))
    journal = %Journal{seed: 1, max_steps: 3, entries: %{}, fingerprint: recorded}

    assert_raise ModelChangedError, fn ->
      Next.replay(journal, model: HeavyModel, adapter: Scheme.Adapter)
    end

    refute_received :generated
  end

  test "a spec list with no alternatives keeps the fingerprint it had" do
    [pay, refund] =
      StepSpec.normalize([
        {Scheme.Pay, weight: 2},
        {Scheme.Refund, weight: 3, command_opts: [max_share: 0.5]}
      ])

    specs = [
      %{pay | id: 1, assigns: %{note: Gen.member_of([:quiet, :loud])}},
      %{refund | id: 2}
    ]

    assert Enum.all?(specs, &(&1.alternatives == []))

    assert Journal.fingerprint(specs) ==
             "4bfc24915d57b70318faba64050fc2d9bf72ac9e5fb632d0cae12b5fce43c3c6"
  end
end
