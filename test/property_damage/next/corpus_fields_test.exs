# The command structs are matched below, so the model compiles before the test.
Code.require_file("../../../corpus/next/support/scheme_model.exs", __DIR__)

defmodule PropertyDamage.Next.CorpusFieldsTest do
  # The refund model of `corpus/next` writes the refund's amount in the
  # step's fields:, and `Refund` merges it over its own. Every refund step of
  # its plans draws the amount under the key of the command's amount field.
  #
  # async: false because the corpus support files load once for the whole VM.
  use ExUnit.Case, async: false

  alias Corpus.Next.Scheme.{Pay, Refund, RefundModel}
  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Model, Step, StepSpec}

  @seeds 1..20
  @max_steps 8

  test "the refund step writes its amount in fields:" do
    assert [%StepSpec{command: Pay, fields: nil}, %StepSpec{command: Refund, fields: fields}] =
             Model.specs!(RefundModel)

    assert is_function(fields, 1)
  end

  test "its plans draw the refund amount under the command's amount key" do
    refunds =
      for seed <- @seeds, reduce: 0 do
        count ->
          plan = Next.plan(RefundModel, seed, max_steps: @max_steps)

          for %Step{key: key, command: %Refund{}} <- plan.steps do
            assert Map.has_key?(plan.journal.entries, {key, :command, :amount}), "seed #{seed}"
          end

          count + Enum.count(plan.steps, &match?(%Step{command: %Refund{}}, &1))
      end

    IO.puts("refund model with fields:, seeds 1..20: refund steps #{refunds}")
    assert refunds > 0
  end
end
