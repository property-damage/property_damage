defmodule PropertyDamage.Next.CorpusLeafAssignsTest do
  # async: false because the corpus support files load once for the whole VM.
  # The corpus engine prints the truthy assigns of each leaf of a step beside
  # the leaf's command, so a plan tells an express refund from a plain one
  # when the service reads that flag from the assigns.
  use ExUnit.Case, async: false

  alias PropertyDamage.Corpus.{Engine, Entry, Loader, Measure}

  @corpus "corpus/next"
  @plan_cap 200
  @seeds [1, 2]

  setup_all do
    {:ok, [%Entry{} = entry]} = Loader.load(@corpus, ["third_express_refund_by_assign"])
    {:ok, entry: entry}
  end

  test "each leaf of the shrunk plan shows its express assign, and the plan is the minimum",
       %{entry: entry} do
    for seed <- @seeds do
      result = Engine.Next.run(entry, seed, @plan_cap)

      assert result.found?, "seed #{seed}: bug not found within #{@plan_cap} plans"
      assert [pay, %{command: :refund, path: leaves} = refund] = result.shrunk

      refute Map.has_key?(pay, :express)
      assert [_, _, _] = leaves
      assert Enum.all?(leaves, &match?(%{command: :refund, amount: 1, express: true}, &1))

      # The refund command has no express field, so the step shows none.
      refute Map.has_key?(refund, :express)
      assert Measure.matches_minimum?(entry, result.shrunk)
    end
  end
end
