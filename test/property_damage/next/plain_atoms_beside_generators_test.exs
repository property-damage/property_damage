defmodule PropertyDamage.Next.PlainAtomsBesideGeneratorsTest do
  # A generator map that holds atoms beside generators, as commands written
  # for the older engine do, arrives as written: the atoms reach the struct
  # unchanged, leave no journal entry, and a saved journal replays to the
  # same plan. Both `generator/1` and `generator/2` commands.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Journal, StepSpec}

  @seeds 1..5
  @max_steps 4

  defmodule StateOnly do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:currency, :kind, :amount]

    def generator(_state),
      do: %{currency: :eur, kind: :card, amount: integer(1..3)}
  end

  defmodule WithFields do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:currency, :kind, :amount]

    def generator(_state, fields),
      do: Map.merge(%{currency: :eur, kind: :card, amount: integer(1..3)}, fields)
  end

  defmodule StateOnlyModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    def steps,
      do: StepSpec.normalize([PropertyDamage.Next.PlainAtomsBesideGeneratorsTest.StateOnly])

    def simulator, do: PropertyDamage.Next.Test.Fixtures.NullSimulator
    def command_sequence_projection, do: PropertyDamage.Next.Test.Fixtures.EmptyProjection
  end

  defmodule WithFieldsModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    def steps,
      do: StepSpec.normalize([PropertyDamage.Next.PlainAtomsBesideGeneratorsTest.WithFields])

    def simulator, do: PropertyDamage.Next.Test.Fixtures.NullSimulator
    def command_sequence_projection, do: PropertyDamage.Next.Test.Fixtures.EmptyProjection
  end

  defp plan(model, seed), do: Next.plan(model, seed, max_steps: @max_steps)

  defp field_entries(journal, field),
    do: Enum.filter(Map.keys(journal.entries), &match?({_node, :command, ^field}, &1))

  for model <- [StateOnlyModel, WithFieldsModel] do
    describe "#{inspect(model)}" do
      test "the atoms reach the command as written and the generator beside them is drawn" do
        for seed <- @seeds do
          plan = plan(unquote(model), seed)
          assert length(plan.steps) == @max_steps

          for step <- plan.steps do
            assert step.command.currency == :eur
            assert step.command.kind == :card
            assert step.command.amount in 1..3
          end
        end
      end

      test "the atoms leave no journal entry and the generator leaves one per step" do
        for seed <- @seeds do
          journal = plan(unquote(model), seed).journal

          assert field_entries(journal, :currency) == []
          assert field_entries(journal, :kind) == []
          assert length(field_entries(journal, :amount)) == @max_steps
        end
      end

      test "a saved journal replays to the same plan" do
        for seed <- @seeds do
          plan = plan(unquote(model), seed)
          binary = Journal.to_binary(plan.journal)

          for journal <- [plan.journal, Journal.from_binary(binary, model: unquote(model))] do
            replayed = Next.plan(unquote(model), journal, max_steps: @max_steps)

            assert replayed.steps == plan.steps
            assert replayed.journal == plan.journal
          end
        end
      end
    end
  end
end
