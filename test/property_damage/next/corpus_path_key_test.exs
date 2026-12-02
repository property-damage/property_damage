defmodule PropertyDamage.Next.CorpusPathKeyTest do
  # async: false because the corpus support files load once for the whole VM.
  # The corpus engine prints a step whose pick is not `parent()` with the
  # leaves of that pick under `path:`, and a step that runs the plain path
  # without the key.
  use ExUnit.Case, async: false

  alias PropertyDamage.Corpus.{Engine, Entry, Loader, Measure}

  @corpus "corpus/next"
  @plan_cap 200
  @seeds [1, 2]

  setup_all do
    {:ok, [%Entry{} = entry]} = Loader.load(@corpus, ["third_express_refund"])
    {:ok, entry: entry}
  end

  test "a step with a pick other than parent() lists its leaves under path:", %{entry: entry} do
    for seed <- @seeds do
      result = Engine.Next.run(entry, seed, @plan_cap)

      assert result.found?, "seed #{seed}: bug not found within #{@plan_cap} plans"
      assert [%{command: :pay} = pay, %{command: :refund, path: leaves}] = result.shrunk

      refute Map.has_key?(pay, :path)

      assert [_, _, _] = leaves
      assert Enum.all?(leaves, &match?(%{command: :refund, express: true, amount: 1}, &1))
      assert Measure.matches_minimum?(entry, result.shrunk)
    end
  end

  test "control: with the bug off the run finds nothing and prints no plan", %{entry: entry} do
    result = Engine.Next.run(%{entry | bug: nil}, 1, @plan_cap)

    refute result.found?
    assert result.shrunk == nil
  end
end
