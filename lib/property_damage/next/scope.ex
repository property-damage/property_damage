defmodule PropertyDamage.Next.Scope do
  @moduledoc """
  The one argument PropertyDamage passes to every function a model gives
  to `when:`, `fields:` or `shared:`, so that one function works at a
  step, at an alternative and at an entry alike.

      {Withdraw, when: fn %{state: state} -> state.expected > 0 end}

  The same function may sit at a step, at an alternative or at an entry of
  a sequence, so each place receives the same struct. A model reads it by
  pattern, `fn %{state: state} -> ... end`, or by field, `scope.state`. It
  has four fields, and what each holds depends on the place:

  | Place | `state` | `parent` | `shared` | `predicted` |
  |---|---|---|---|---|
  | a step of `steps/0` (`when:`, `fields:`) | the predicted state | `nil` | `%{}` | `%{}` |
  | an alternative (`when:`, `shared:`) | the predicted state | the drawn command being expanded | `%{}` | `%{}` |
  | an entry of a sequence (`when:`, `fields:`) | the predicted state after the earlier leaves | the drawn command being expanded | the values the sequence drew with `shared:` | the events predicted for each earlier named entry of the sequence |

    * `state` is the predicted state at that moment. Inside a lane it is the
      lane's own state.
    * `parent` is the drawn command of the node whose alternative is being
      picked or run, and `nil` at a step of `steps/0`.
    * `shared` maps each name the sequence's `shared:` names to the value
      drawn for it, and is `%{}` for a sequence without `shared:`.
    * `predicted` maps the `as:` name of each earlier entry of the same
      sequence to the list of events the simulator predicted for it. An
      entry is there only once it was predicted: a withheld entry, whose
      `when:` did not hold, has no key. It never holds the names of an
      outer sequence: the entries of a nested expansion see their own
      sequence only. `PropertyDamage.Next.Command.event/3` and
      `PropertyDamage.Next.Command.event?/3` read one event from it.

  A value the system under test makes is a `PropertyDamage.Next.Placeholder`
  in `predicted` and in `state`, so a function here can pass it on but
  cannot test it.
  """

  @enforce_keys [:state, :parent, :shared, :predicted]
  defstruct [:state, :parent, :shared, :predicted]

  @type t :: %__MODULE__{
          state: term(),
          parent: struct() | nil,
          shared: map(),
          predicted: %{term() => [struct()]}
        }
end
