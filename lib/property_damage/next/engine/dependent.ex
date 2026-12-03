defmodule PropertyDamage.Next.Engine.Dependent do
  @moduledoc """
  Wraps a generator whose value depends on another value of the step, so
  that an engine knows the dependence and where the generator came from.

  The wrapped generator is one that a `from/2` function, a `fields:`
  function or a dependent assign (a key that an `assigns:` function of
  `PropertyDamage.Next.StepSpec` returned) returned and that is not a
  PropertyDamage description: a plain StreamData generator or a delegated
  one. For the field below, of a command `Order`, the engine receives
  `%Dependent{generator: list_of(...), site: %{site: :field, command: Order,
  key: :lines, spec: nil}}`:

      lines: from(:count, fn count -> list_of(integer(1..9), length: count) end)

  Generation hands it to the engine instead of the bare generator. `site`
  names where it was returned:

    * `%{site: :field, command: module, key: field, spec: nil}` for a
      `from/2` field;
    * `%{site: :fields, command: module, key: field, spec: id}` for a
      field whose generator a `fields:` function of the spec with that id
      returned, `id` being `nil` for an entry of a sequence, when the
      command's generator map holds that generator for the field;
    * `%{site: :assign, command: module, key: assign, spec: id}` for a
      dependent assign of the spec with that id.

  An engine draws `generator`. PropertyDamage's own engine,
  `PropertyDamage.Next.Engine.Native`, draws it as any other StreamData
  generator, with its path; see `PropertyDamage.Next.Engine` for how
  generation warns about such a site, or raises.
  """

  @enforce_keys [:generator, :site]
  defstruct [:generator, :site]

  @typedoc "Where a dependent generator was returned."
  @type site :: %{
          site: :field | :fields | :assign,
          command: module(),
          key: atom(),
          spec: pos_integer() | nil
        }

  @type t :: %__MODULE__{generator: term(), site: site()}
end
