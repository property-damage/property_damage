defmodule PropertyDamage.Next.Placeholder do
  @moduledoc """
  Stands for a value the system under test creates, such as an id, while
  the plan is drawn, so that a later command can name the value before
  the system has created it.

      defmodule Wallet.Issued do
        import PropertyDamage, only: [external: 0]

        # The wallet creates the receipt number.
        defstruct [:amount, number: external()]
      end

  If the simulator predicts one event, `%Wallet.Issued{amount: 5}`, for
  the top-up at step `{0, 1}`, generation puts this placeholder in its
  `number` field:

      %PropertyDamage.Next.Placeholder{step: {0, 1}, event_index: 0, path: [:number]}

  When a predicted event has a field marked `PropertyDamage.external()`
  or `PropertyDamage.maybe_external()`, generation puts a placeholder
  there, so later commands can name the value before it exists (for
  example a payment id picked with `member_of/1`). A placeholder is
  identified by `step`, the key of the command that produced the event,
  the event's index in that command's events (from 0) and the field's
  path inside the event. For a step with alternatives the key is the key
  of a leaf (see `PropertyDamage.Next.Step`), and for a step without, the
  step's own key. At execution PropertyDamage replaces the placeholder
  with the value at the same place in the real events that command
  returned; the system under test never sees it.

  [Getting started with the new engine](next_getting_started.md#11-a-value-the-system-creates)
  builds a model around such a value.
  """

  @enforce_keys [:step, :event_index, :path]
  defstruct [:step, :event_index, :path]

  @type t :: %__MODULE__{
          step: term(),
          event_index: non_neg_integer(),
          path: [atom() | non_neg_integer()]
        }
end
