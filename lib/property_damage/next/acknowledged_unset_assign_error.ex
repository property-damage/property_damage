defmodule PropertyDamage.Next.AcknowledgedUnsetAssignError do
  @moduledoc """
  Raised when an adapter acknowledges an assign the command it is running
  did not carry, so that the run report never counts an acknowledgment of
  an assign that was not sent.

      # The command's assigns are %{retry: false}: the assign is unset,
      # and the call raises this error.
      Runtime.ack(context.runtime, :retry)

  An assign is unset when the command's assigns have no such key, or its
  drawn value is `nil` or `false`. The command is a leaf for a step with
  alternatives (see `PropertyDamage.Next.Step`), and the step itself
  otherwise. `key` is the acknowledged key and `assigns` the keys that
  command did set. The error is a misuse of PropertyDamage, not a failure
  of the system under test: `PropertyDamage.Next.run/1` and
  `PropertyDamage.Next.replay/2` raise it, and a run does not shrink it.
  """

  defexception [:key, assigns: []]

  @type t :: %__MODULE__{key: atom(), assigns: [atom()]}

  @impl true
  def message(%__MODULE__{key: key, assigns: assigns}) do
    "the adapter acknowledged the assign #{inspect(key)}, but the running step did not set it " <>
      "(assigns set at this step: #{inspect(assigns)}); " <>
      "acknowledge an assign only when the step carries it"
  end
end
