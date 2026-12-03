defmodule PropertyDamage.Next.PlanDocsTest do
  # The placeholders a system may answer `nil` for are the engine's own
  # business: no public documentation names the plan field that holds them.
  # Neither the documentation of `PropertyDamage.Next.Plan` nor any guide
  # contains the word, while the plan's documentation still describes its
  # other fields.
  use ExUnit.Case, async: true

  defp guides, do: Path.wildcard(Path.expand("../../../guides/**/*.md", __DIR__))

  defp moduledoc do
    assert {:docs_v1, _anno, _language, _format, %{"en" => doc}, _meta, _docs} =
             Code.fetch_docs(PropertyDamage.Next.Plan)

    doc
  end

  test "the documentation of PropertyDamage.Next.Plan does not name nullable" do
    refute moduledoc() =~ "nullable"
  end

  test "no guide names nullable" do
    guides = guides()
    assert guides != []

    for guide <- guides do
      refute File.read!(guide) =~ "nullable", "#{guide} names nullable"
    end
  end

  test "control: the documentation of PropertyDamage.Next.Plan still describes its other fields" do
    doc = moduledoc()

    for field <- ~w(steps journal schedule predicted outcomes) do
      assert doc =~ "`#{field}`"
    end
  end
end
