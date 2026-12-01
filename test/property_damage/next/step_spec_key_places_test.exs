defmodule PropertyDamage.Next.StepSpecKeyPlacesTest do
  # Each place that takes a keyword list accepts its own keys and refuses
  # every other one at load, with an ArgumentError that names the key and
  # the place. One table drives every case, so a missing row shows.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.{Gen, StepSpec}
  alias PropertyDamage.Next.Test.Terms

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]
  end

  @keys [:weight, :when, :as, :fields, :assigns, :shared, :command_opts, :bogus]

  # {place, description in test names, legal keys, a word the message names}
  @places [
    {:step_in_normalize, "a step given to normalize/1",
     [:weight, :when, :fields, :assigns, :command_opts], "step"},
    {:step_in_rewrite, "a step given to rewrite/2",
     [:weight, :when, :fields, :assigns, :command_opts], "step"},
    {:entry, "an entry of a sequence", [:fields, :as, :assigns], "entry"},
    {:sequence, "a sequence's tuple", [:weight, :when, :shared], "alternative"},
    {:spec_alternative, "a spec alternative's tuple", [:weight, :when, :shared], "alternative"},
    {:parent_alternative, "a parent() alternative's tuple", [:weight], "parent()"},
    {:merge, "merge/2", [:fields, :assigns], "merge"}
  ]

  # A legal value for each key.
  defp value(:weight), do: 2
  defp value(:when), do: &always/1
  defp value(:as), do: :named
  defp value(:fields), do: %{amount: Gen.integer(1..5)}
  defp value(:assigns), do: %{note: Gen.member_of([:quiet, :loud])}
  defp value(:shared), do: %{first: Gen.integer(1..3)}
  defp value(:command_opts), do: [max_share: 0.5]
  defp value(:bogus), do: 1

  defp always(_pd), do: true

  # Loads `keyword` at `place`.
  defp load(:step_in_normalize, keyword), do: StepSpec.normalize([{Pay, keyword}])
  defp load(:step_in_rewrite, keyword), do: StepSpec.rewrite([{Pay, keyword}], & &1)
  defp load(:entry, keyword), do: expand_pay(fn -> [parent(), [{Refund, keyword}]] end)
  defp load(:sequence, keyword), do: expand_pay(fn -> [parent(), {[{Refund, []}], keyword}] end)

  defp load(:spec_alternative, keyword),
    do: expand_pay(fn -> [parent(), {hd(StepSpec.normalize([Refund])), keyword}] end)

  defp load(:parent_alternative, keyword),
    do: expand_pay(fn -> [{parent(), keyword}, [{Refund, []}]] end)

  defp load(:merge, keyword), do: StepSpec.merge(hd(StepSpec.normalize([Pay])), keyword)

  defp expand_pay(alternatives) do
    StepSpec.rewrite(
      [Pay],
      once(fn
        %StepSpec{command: Pay} -> alternatives.()
        spec -> spec
      end)
    )
  end

  test "the table covers every place and names only keys of the tested set" do
    assert length(@places) == 7

    for {_place, _description, legal, _word} <- @places do
      assert legal -- @keys == []
    end
  end

  for {place, description, legal, word} <- @places, key <- @keys do
    if key in legal do
      test "#{description} accepts #{key}:" do
        key = unquote(key)
        result = load(unquote(place), [{key, value(key)}])

        assert match?(%StepSpec{}, result) or match?([%StepSpec{}], result)
      end
    else
      test "#{description} refuses #{key}:, naming the key and the place" do
        key = unquote(key)
        error = Terms.raised(fn -> load(unquote(place), [{key, value(key)}]) end)

        assert %ArgumentError{} = error
        assert Exception.message(error) =~ "#{key}:"
        assert Exception.message(error) =~ unquote(word)
      end
    end
  end
end
