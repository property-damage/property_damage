defmodule PropertyDamage.Next.Outcomes do
  @moduledoc false
  # The value `PropertyDamage.Next.outcomes/1` returns: the outcomes a
  # simulator lists for one command, in the order it listed them, each a
  # list of events. Generation checks the list where it meets the return of
  # `simulate/2`, since only there does it know the command.

  @enforce_keys [:listed]
  defstruct [:listed]

  @type t :: %__MODULE__{listed: term()}
end
