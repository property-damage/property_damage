# The command structs are matched below, so the model compiles before the test.
Code.require_file("../../../corpus/next/support/scheme_model.exs", __DIR__)

defmodule PropertyDamage.Next.CorpusFieldsTest do
  # The refund model of `corpus/next` writes the refund's amount in the
  # step's fields:, and `Refund` merges it over its own. Its plans are the
  # plans of the same model written with a command change that replaces the
  # amount in the generator's map: the same steps and the same draws.
  #
  # async: false because the corpus support files load once for the whole VM.
  use ExUnit.Case, async: false

  alias Corpus.Next.Scheme.{Pay, Projection, Refund, RefundModel}
  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Gen, Model, Step, StepSpec}

  defmodule ChangedModel do
    @moduledoc false
    # The refund model as a command change, without fields:.
    use PropertyDamage.Next.Model

    def steps do
      [pay, refund] =
        StepSpec.normalize([
          {Pay, weight: 2},
          {Refund, weight: 3, when: &Projection.refundable?/1}
        ])

      [pay, StepSpec.update_command(refund, &favor_full_refund/2)]
    end

    defp favor_full_refund(fields, state) do
      amount =
        Command.from(:payment_id, fn id ->
          balance = state.payments[id].expected
          Gen.frequency([{19, Gen.integer(1..balance)}, {1, Gen.constant(balance)}])
        end)

      Map.put(fields, :amount, amount)
    end

    def command_sequence_projection, do: RefundModel.command_sequence_projection()
    def check_projections, do: RefundModel.check_projections()
    def simulator, do: RefundModel.simulator()
  end

  @seeds 1..20
  @max_steps 8

  test "the refund step writes its amount in fields:" do
    assert [%StepSpec{command: Pay, fields: nil}, %StepSpec{command: Refund, fields: fields}] =
             Model.specs!(RefundModel)

    assert is_function(fields, 1)
  end

  test "its plans hold the steps and draws of the model written with a command change" do
    refunds =
      for seed <- @seeds, reduce: 0 do
        count ->
          plan = Next.plan(RefundModel, seed, max_steps: @max_steps)
          changed = Next.plan(ChangedModel, seed, max_steps: @max_steps)

          assert plan.steps == changed.steps, "seed #{seed}"
          assert plan.journal.entries == changed.journal.entries, "seed #{seed}"

          for %Step{key: key, command: %Refund{}} <- plan.steps do
            assert Map.has_key?(plan.journal.entries, {key, :command, :amount}), "seed #{seed}"
          end

          count + Enum.count(plan.steps, &match?(%Step{command: %Refund{}}, &1))
      end

    IO.puts("refund model with fields:, seeds 1..20: refund steps #{refunds}")
    assert refunds > 0
  end
end
