defmodule PropertyDamage.Next.AcknowledgedWithoutRuntimeError do
  @moduledoc """
  Raised when `PropertyDamage.Next.Runtime.ack/2` receives, as its first
  argument, something other than the runtime PropertyDamage passed to the
  adapter's `setup/2`, so that an adapter that passes another value, such
  as its own context, fails at the call with a message that says where
  the runtime comes from.

      # Wrong: the first argument is the adapter's context.
      Runtime.ack(context, :retry)

      # Right: the runtime that setup/2 received, kept in the context.
      Runtime.ack(context.runtime, :retry)

  `value` is the argument received and `key` the key of the call. The error
  is a misuse of PropertyDamage, not a failure of the system under test:
  `PropertyDamage.Next.run/1` and `PropertyDamage.Next.replay/2` raise it,
  and a run does not shrink it.
  """

  defexception [:value, :key]

  @type t :: %__MODULE__{value: term(), key: term()}

  @value_limit 280
  @key_limit 80

  @impl true
  def message(%__MODULE__{value: value, key: key}) do
    "Runtime.ack/2 takes, as its first argument, the runtime that PropertyDamage passed " <>
      "to the adapter's setup/2. It received: #{bounded(value)}. " <>
      "Keep the runtime in the adapter's context and call " <>
      "Runtime.ack(runtime, #{cut(inspect(key, limit: 10, printable_limit: 40), @key_limit)})."
  end

  # The value inspected with limits, so the message stays short for any
  # value; a small value appears in full.
  defp bounded(value),
    do: value |> inspect(limit: 20, printable_limit: 120) |> cut(@value_limit)

  defp cut(text, limit) do
    if String.length(text) <= limit,
      do: text,
      else: String.slice(text, 0, limit - 3) <> "..."
  end
end
