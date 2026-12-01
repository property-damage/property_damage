defmodule PropertyDamage.Next.JournalDigestTest do
  # The bytes of a saved journal are pinned. The digests below were computed
  # in a fresh OS process (`mix run`) from plans of fixture models: the
  # scheme model on four seeds, and the scheme model with two assigns on two
  # seeds. A plan journal with one extra entry, or one changed entry, gives
  # a different digest.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Journal
  alias PropertyDamage.Next.Test.LayerJournal
  alias PropertyDamage.Next.Test.Scheme

  @digests [
    {Scheme.Model, 1, "d9d612194a73a46a45bcab02e5261d132b2557f24bcdd1d079f6b43c2b945dc1"},
    {Scheme.Model, 2, "5c02d5268ca2596ddac0d4ae0a04436bd6c4475f3d083f35ceead1f272ca5ee5"},
    {Scheme.Model, 3, "9a6c5530d2aa12ea5b4d116c09aa77d359f0e140201311c4889354200bbfbc18"},
    {Scheme.Model, 4, "8d6c8f2551b32059baac1cae9c31bc6b5e8b128f0bcc75a7f88f3d31aee777d3"},
    {LayerJournal.Base, 1, "738564a125710033984a207199a21ff18d522c5ff54b5c3b43b6bedc827df11a"},
    {LayerJournal.Base, 2, "7c579c02a0e0bb4d51778a51f7429a5425ff22767f197bb3ec1413187dd75ea7"}
  ]

  defp digest(journal) do
    journal
    |> Journal.to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  for {model, seed, expected} <- @digests do
    test "#{inspect(model)} on seed #{seed} saves the pinned bytes" do
      journal = Next.plan(unquote(model), unquote(seed), max_steps: 20).journal

      assert digest(journal) == unquote(expected)
      refute journal.entries |> Map.keys() |> Enum.any?(&match?({_, :path}, &1))
    end
  end

  test "the journal with assigns holds assign entries, so its digest covers them" do
    journal = Next.plan(LayerJournal.Base, 1, max_steps: 20).journal

    assert journal.entries |> Map.keys() |> Enum.any?(&match?({_, :assigns, _}, &1))
  end
end
