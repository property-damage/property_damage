defmodule PropertyDamage.Next.ModelChangedError do
  @moduledoc """
  Raised when a journal is replayed on a model that changed since the
  journal was recorded, so that PropertyDamage never builds a plan from a
  journal whose entries it can no longer read.

      # The journal was saved before a step spec was added to the model.
      PropertyDamage.Next.replay(binary, model: Wallet.Model, adapter: Wallet.Adapter)
      # ** (PropertyDamage.Next.ModelChangedError) the model changed: ...

  Two changes raise it:

    * The model's spec list changed. The journal's picks name specs by
      their position in the list, so after a change PropertyDamage cannot
      tell which spec a pick meant. `expected` and `actual` hold the
      recorded and the current fingerprint.
    * The journal records, for a leaf outside the lanes, an outcome index
      outside the outcomes the model's simulator now lists for that leaf
      (see `PropertyDamage.Next.outcomes/1`; a plain list of events is one
      outcome). The index names an outcome by its place in the listing,
      so PropertyDamage cannot tell which outcome it meant. `leaf` holds
      the leaf's key, `command` its command module, `recorded` the
      recorded index and `listed` the number of outcomes listed now.

  In both cases PropertyDamage refuses the journal instead of guessing.
  [Failures and replay](next_failures_and_replay.md#the-model-changed)
  shows the error and what to do about it.
  """

  defexception [:model, :expected, :actual, :leaf, :command, :recorded, :listed]

  @impl true
  def message(%__MODULE__{leaf: nil, model: model}) do
    "the model changed: #{inspect(model)} no longer has the spec list the journal was " <>
      "recorded on (a spec was added, removed, moved or reweighted, or its option, " <>
      "change or assign keys differ), so the journal cannot be replayed on it"
  end

  def message(%__MODULE__{} = error) do
    "the model changed: the journal records that the command #{inspect(error.command)} " <>
      "at #{inspect(error.leaf)} took outcome #{inspect(error.recorded)}, but the simulator " <>
      "of #{inspect(error.model)} now lists #{outcomes(error.listed)} for it. PropertyDamage " <>
      "finds a recorded outcome by its place in that list, so it cannot tell which outcome " <>
      "the journal meant, and it does not build a plan from this journal"
  end

  defp outcomes(1), do: "1 outcome"
  defp outcomes(count), do: "#{count} outcomes"
end
