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
    {Scheme.Model, 1, "927c468ae57d202be7def7660c778b9589e145ca6d595a34f10b8606b7ad88fe"},
    {Scheme.Model, 2, "9b37624f3a931131099661f0c12bb0777bb95daa9782c1130d8da77834b3e35c"},
    {Scheme.Model, 3, "9b7730a47ddab3f560ed8bbba8b748106e7d81cb1ed8f0ee2631a54f9e697370"},
    {Scheme.Model, 4, "0bcd7a0b43c9d5b53a628802118eee205c1d8e1af5a7efcd893ccd65c808fafa"},
    {LayerJournal.Base, 1, "05c420899b6314f93176dff41f85aba5aeba2442939b17e1c6cf77418de751cc"},
    {LayerJournal.Base, 2, "5d3f7d3e7729e8a38bb2f510e06e43334a5e03672be4048ad828f53da321ca47"}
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
