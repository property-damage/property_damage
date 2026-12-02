# The corpus command structs are matched below, so the models compile before the test.
Code.require_file("../../../corpus/next/support/scheme_model.exs", __DIR__)
Code.require_file("../../../corpus/next/support/scheme_model_depth.exs", __DIR__)
Code.require_file("../../../corpus/next/support/express_model.exs", __DIR__)

defmodule PropertyDamage.Next.StepSpecVerbsTest do
  # `merge/2` is the one function that sets fields and assigns, and `rewrite/2`
  # the one that changes specs. Each replacement form draws what the removed
  # form drew: the expected values are the draws of the models before the
  # removed functions left.
  #
  # async: false because the corpus support files load once for the whole VM.
  use ExUnit.Case, async: false

  @moduletag :capture_log

  alias Corpus.Next.Express
  alias Corpus.Next.Scheme
  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Step, StepSpec}
  alias PropertyDamage.Next.Test.LayerJournal
  alias PropertyDamage.Next.Test.Scheme, as: TestScheme

  @removed [
    assign: 3,
    merge_assigns: 2,
    put_command_field: 3,
    merge_command_fields: 2,
    update_command: 2,
    transform: 2
  ]

  test "the six removed functions are not exported, and merge/2 and rewrite/2 are" do
    Code.ensure_loaded!(StepSpec)

    for {name, arity} <- @removed do
      refute function_exported?(StepSpec, name, arity), "#{name}/#{arity}"
    end

    assert function_exported?(StepSpec, :merge, 2)
    assert function_exported?(StepSpec, :rewrite, 2)
  end

  defp amounts(model, seed, command, max_steps) do
    plan = Next.plan(model, seed, max_steps: max_steps)
    for %Step{command: %^command{amount: amount}} <- plan.steps, do: amount
  end

  test "an assigns: map through merge/2, over chained rewrite/2 calls, draws the recorded assigns" do
    tenants = fn seed ->
      plan = Next.plan(LayerJournal.Base, seed, max_steps: 8)

      for %Step{command: %TestScheme.Pay{}, assigns: assigns} <- plan.steps,
          do: assigns.tenant
    end

    assert tenants.(1) == [9, 8, 9, 3, 4]
    assert tenants.(2) == [1, 3, 8]
  end

  test "a fields: map through merge/2 draws the recorded amounts" do
    pays = Scheme.Pay
    assert amounts(Scheme.DepthModel, 1, pays, 12) == [4, 4, 7, 4, 8, 9]
    assert amounts(Scheme.DepthModel, 2, pays, 12) == [7, 1, 5, 1, 3]
    assert amounts(Scheme.DepthModel, 4, pays, 12) == [8, 2, 10]
  end

  test "a fields: function with a merging generator/2 draws the recorded amounts" do
    refunds = Scheme.Refund
    assert amounts(Scheme.DepthModel, 1, refunds, 12) == [1, 1, 1, 1, 1, 1]
    assert amounts(Scheme.DepthModel, 2, refunds, 12) == [7, 1, 3, 1, 1, 1, 1]
    assert amounts(Scheme.DepthModel, 4, refunds, 12) == [1, 2, 5, 1, 1, 1, 1, 1, 1]
  end

  test "chained rewrite/2 calls draw the recorded fields, and a wrapped fields: function keeps its keys" do
    assert amounts(LayerJournal.AddsOptionLayer, 1, TestScheme.Refund, 8) ==
             [114, 546]

    plan = Next.plan(Express.FieldModel, 2, max_steps: 8)

    leaves =
      for %Step{leaves: leaves} <- plan.steps,
          %{key: key, command: %Express.Refund{amount: amount, express: express}} <-
            leaves || [],
          do: {key, amount, express}

    assert leaves == [
             {{{0, 2}, 0}, 186, false},
             {{{0, 2}, 1}, 25, false},
             {{{{0, 4}, 0}, 0}, 7, false},
             {{{{0, 4}, 0}, 1}, 19, true},
             {{{0, 4}, 1}, 55, false},
             {{0, 6}, 177, true}
           ]
  end
end
