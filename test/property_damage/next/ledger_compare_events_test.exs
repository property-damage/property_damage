# The command structs are matched below, so the model compiles before the test.
Code.require_file("../../../corpus/next/support/ledger_model.exs", __DIR__)

defmodule PropertyDamage.Next.LedgerCompareEventsTest do
  # The ledger model of `corpus/next` predicts every event its system
  # answers, so it runs with predicted and real events compared: the
  # correct ledger passes, and a ledger that debits a large withdrawal
  # twice fails at the withdrawal with a difference of events, found before
  # the model's own balance check runs.
  #
  # async: false because the corpus support files load once for the whole VM.
  use ExUnit.Case, async: false

  alias Corpus.Next.Ledger.{Adapter, Model, Withdraw}
  alias Corpus.Next.Ledger.Events.Withdrawn
  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure

  defp run(seed, bug) do
    Next.run(
      model: Model,
      adapter: Adapter,
      config: %{bug: bug},
      seed: seed,
      max_steps: 10,
      max_plans: 20,
      shrink: false,
      compare_events: true
    )
  end

  test "the correct ledger passes with predicted and real events compared" do
    for seed <- 1..5, do: assert({:ok, %{plans: 20}} = run(seed, nil), "seed #{seed}")
  end

  test "a ledger that debits a large withdrawal twice fails with a difference of events" do
    assert {:error, %Failure{} = failure} = run(1, :double_debit_from_12)

    assert {:events_differ, key, [%Withdrawn{} = predicted], [%Withdrawn{} = real]} =
             failure.reason

    assert key == failure.step
    assert %Withdraw{} = Enum.find(failure.plan.steps, &(&1.key == key)).command
    assert real.balance < predicted.balance
  end
end
