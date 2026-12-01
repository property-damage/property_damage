defmodule PropertyDamage.Next.Command do
  @moduledoc """
  What a command module gets from `use PropertyDamage.Next.Command`.

  A command module defines a struct and a generator: a function that
  returns a map from field name to value or generator. PD calls it at each
  draw of the command, draws each generator the map names under its own
  journal key, and builds the struct with `struct!/2`; every other field
  keeps its default.

  A module that defines `generator/1` is called as `generator(state)`, with
  the predicted state alone: it takes no fields, and a step or an entry
  that sets `fields:` on it raises when the model loads. Any other module is
  called as `generator(state, fields)`, where `fields` holds exactly what
  the step wrote in `fields:` (the map, or what its function returned),
  and `%{}` when it wrote none. PD lays nothing over the map the generator
  returns: the generator merges `fields` itself, usually with
  `Map.merge/2`, so a step's `amount: 50` arrives as the integer 50. The
  default `generator/2` returns `fields` as they are, and a module that
  defines `generator/1` keeps it, unused.

  A value of the map is drawn when it is a generator, a `from/2`, a mint
  marker, or a tuple of generators and atoms that holds a generator, such
  as `{:ok, integer(1..3)}`. Any value that holds no generator is plain:
  an integer, a float, a string, an atom, a map, a list, a tuple or a
  struct, and PD uses it as it is, with no journal entry. A generator
  inside a map, a list, a struct or a tuple that also holds a plain value
  raises, since PD would never draw it; so do a range and a function.

  `use` imports `PropertyDamage.Next.Gen` (StreamData's generator names,
  three of them answered with PD's descriptions), `from/2` and
  `PropertyDamage.mint_per_run/1`.

      defmodule Refund do
        use PropertyDamage.Next.Command

        defstruct [:payment, :amount, currency: :eur]

        def generator(state, fields) do
          Map.merge(
            %{
              payment: member_of(Map.keys(state.payments)),
              amount: from(:payment, fn p -> integer(1..state.payments[p]) end),
              currency: :eur
            },
            fields
          )
        end
      end

  A step `{Refund, fields: %{currency: :usd}}` sends refunds in dollars, and
  one with `fields: fn %{state: state} -> ... end` computes its fields
  from the predicted state at each draw.
  """

  alias PropertyDamage.Next.From

  @doc """
  The fields this command draws, as a map from field name to value or
  generator, given the predicted state and the fields the step wrote.
  """
  @callback generator(state :: term(), fields :: map()) :: map()

  @doc """
  The fields this command draws, given the predicted state alone. A module
  that defines it takes no fields.
  """
  @callback generator(state :: term()) :: map()

  @optional_callbacks generator: 1

  defmacro __using__(_opts) do
    quote do
      @behaviour PropertyDamage.Next.Command

      import PropertyDamage.Next.Gen
      import PropertyDamage.Next.Command, only: [from: 2]
      import PropertyDamage, only: [mint_per_run: 1]

      def generator(_state, fields), do: fields
      defoverridable generator: 2
    end
  end

  @doc """
  Marks a field whose generator depends on other drawn fields.

  With one field, `fun` receives that field's drawn value; with a list, a
  map of exactly the listed fields. `fun` returns a generator, never
  another `from/2`. PD calls it at the draw, after drawing the fields it
  names; nothing runs when `from/2` is called.
  """
  @spec from(atom() | [atom()], (term() -> term())) :: From.t()
  def from(field, fun) when is_atom(field) and is_function(fun, 1),
    do: %From{fields: field, fun: fun}

  def from([_ | _] = fields, fun) when is_function(fun, 1) do
    if Enum.all?(fields, &is_atom/1),
      do: %From{fields: fields, fun: fun},
      else: raise(ArgumentError, "from/2 takes field names (atoms), got: #{inspect(fields)}")
  end

  @doc """
  Reads the predicted event of `module` from the events an entry predicts.

  `events` is the list of events the simulator predicts for an earlier,
  named entry of a sequence, and `module` is the module of the event to
  read. Use it in a `fields:` function to carry a value the earlier entry
  produced into a later entry. It returns the one event of `module`, and
  raises `ArgumentError`, naming `module`, when `events` holds none or
  several.
  """
  @spec event([struct()], module()) :: struct()
  def event(events, module) when is_list(events) and is_atom(module) do
    case Enum.filter(events, &match?(%{__struct__: ^module}, &1)) do
      [event] ->
        event

      [] ->
        raise ArgumentError,
              "the entry predicts no #{inspect(module)} event, so event/2 has nothing to read"

      several ->
        raise ArgumentError,
              "the entry predicts #{length(several)} #{inspect(module)} events, " <>
                "so event/2 cannot tell which to read"
    end
  end

  @doc "Whether `module` is a command module: one that uses `PropertyDamage.Next.Command`."
  @spec command_module?(module()) :: boolean()
  def command_module?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and
      __MODULE__ in (module.module_info(:attributes)
                     |> Keyword.get_values(:behaviour)
                     |> List.flatten())
  end

  def command_module?(_other), do: false
end
