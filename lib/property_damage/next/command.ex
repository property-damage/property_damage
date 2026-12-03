defmodule PropertyDamage.Next.Command do
  @moduledoc """
  Makes a module a command module: a struct that the adapter sends to
  the system, with a generator that tells the new engine how to draw its
  fields. `use PropertyDamage.Next.Command` gives the module this
  behaviour, a default `generator/2` and the generator functions.

      defmodule Wallet.TopUp do
        use PropertyDamage.Next.Command

        defstruct [:amount]

        def generator(_state, fields), do: Map.merge(%{amount: integer(10..100)}, fields)
      end

  A command module defines a struct and a generator: a function that
  returns a map from field name to value or generator. PropertyDamage
  calls it at each draw of the command, draws each generator the map
  names under its own journal key, and builds the struct with
  `struct!/2`; every other field keeps its default.

  A module that defines `generator/1` is called as `generator(state)`,
  with the predicted state alone: it takes no fields, and a step or an
  entry that sets `fields:` on it raises when the model loads. Any other
  module is called as `generator(state, fields)`, where `fields` holds
  exactly what the step wrote in `fields:` (the map, or what its function
  returned), and `%{}` when it wrote none. PropertyDamage lays nothing
  over the map the generator returns: the generator merges `fields`
  itself, usually with `Map.merge/2`, so a step's `amount: 50` arrives as
  the integer 50. The default `generator/2` returns `fields` as they are,
  and a module that defines `generator/1` keeps it, unused.

  A value of the map is drawn when it is a generator, a `from/2`, a mint
  marker, or a tuple of generators and atoms that holds a generator, such
  as `{:ok, integer(1..3)}`. Any value that holds no generator is plain:
  an integer, a float, a string, an atom, a map, a list, a tuple or a
  struct, and PropertyDamage uses it as it is, with no journal entry. A
  generator inside a map, a list, a struct or a tuple that also holds a
  plain value raises, since PropertyDamage would never draw it; so do a
  range and a function.

  `use` imports `PropertyDamage.Next.Gen` (StreamData's generator names,
  three of them answered with PropertyDamage's descriptions), `from/2`
  and `PropertyDamage.mint_per_run/1`. The module below draws a refund
  whose amount depends on the drawn payment:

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
  from the predicted state at each draw: a `fields:` function receives one
  `PropertyDamage.Next.Scope`, whose `state` field holds that state.

  In a sequence, a later entry reads what an earlier, named entry was
  predicted to produce with `event/3`, and its `when:` asks with `event?/3`:

      [
        {Authorize, as: :auth},
        {Capture,
         when: fn scope -> event?(scope, :auth, Authorized) end,
         fields: fn scope -> %{amount: event(scope, :auth, Authorized).amount} end}
      ]

  `event/3` and `event?/3` are not imported by `use`: call them as
  `PropertyDamage.Next.Command.event/3`, or import them.

  [Getting started with the new engine](next_getting_started.md#3-the-commands)
  writes the commands of a first model.
  """

  alias PropertyDamage.Next.{From, Scope}

  @doc """
  The fields this command draws, as a map from field name to value or
  generator, given the predicted state and the fields the step wrote. The
  new engine calls it at each draw of the command and builds the struct
  from what it returns.

      def generator(state, fields),
        do: Map.merge(%{amount: integer(1..state.expected)}, fields)
  """
  @callback generator(state :: term(), fields :: map()) :: map()

  @doc """
  The fields this command draws, given the predicted state alone. A
  module that defines it takes no fields, so a step spec cannot set
  `fields:` on it.

      def generator(state), do: %{amount: integer(1..state.expected)}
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
  Marks a field whose generator depends on other drawn fields, so that
  PropertyDamage draws those fields first and passes their values to
  `fun`.

      # One field: fun receives the drawn payment.
      amount: from(:payment, fn payment -> integer(1..state.payments[payment]) end)

      # A list: fun receives a map of exactly the listed fields.
      fee: from([:amount, :currency], fn %{amount: a, currency: c} -> fee(a, c) end)

  With one field, `fun` receives that field's drawn value; with a list, a
  map of exactly the listed fields. `fun` returns a generator, never
  another `from/2`. PropertyDamage calls it at the draw, after drawing
  the fields it names; nothing runs when `from/2` is called. A list that
  holds anything but atoms raises `ArgumentError`.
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
  Reads the event of `module` that the earlier entry named `name` was
  predicted to produce, so that a later entry of a sequence can reuse a
  value from it.

      {Capture, fields: fn scope -> %{amount: event(scope, :auth, Authorized).amount} end}

  `scope` is the `PropertyDamage.Next.Scope` a `when:` or `fields:`
  function of an entry receives, and `name` is the `as:` name of an earlier
  entry of the same sequence. Use it to carry a value the earlier entry
  produced into a later entry. It returns the one event of `module` in
  `scope.predicted[name]`.

  Raises `ArgumentError`, naming `module`, when the entry predicted none or
  several events of `module`, and naming `name` when no earlier entry of the
  sequence was predicted under that name, a withheld entry included. A gate
  that only asks whether the event is there calls `event?/3`.
  """
  @spec event(Scope.t(), term(), module()) :: struct()
  def event(%Scope{predicted: predicted}, name, module) when is_atom(module) do
    case Map.fetch(predicted, name) do
      {:ok, events} ->
        case of_module(events, module) do
          [event] ->
            event

          [] ->
            raise ArgumentError,
                  "the entry #{inspect(name)} predicts no #{inspect(module)} event, " <>
                    "so event/3 has nothing to read"

          several ->
            raise ArgumentError,
                  "the entry #{inspect(name)} predicts #{length(several)} " <>
                    "#{inspect(module)} events, so event/3 cannot tell which to read"
        end

      :error ->
        raise ArgumentError,
              "no earlier entry of this sequence was predicted under the name " <>
                "#{inspect(name)}, so event/3 has nothing to read; an entry whose " <>
                "when: did not hold is not predicted"
    end
  end

  @doc """
  Answers whether the earlier entry named `name` was predicted to produce
  exactly one event of `module`, so that an entry's `when:` can gate the
  entry on it without raising.

      {Capture, when: fn scope -> event?(scope, :auth, Authorized) end}

  `scope` and `name` are as in `event/3`. It returns `false` when the entry
  predicted none or several events of `module`, and when no earlier entry
  of the sequence was predicted under `name`, a withheld entry included. It
  never raises for those cases, so an entry's `when:` can call it to send
  the entry only after the earlier one is predicted to succeed.
  """
  @spec event?(Scope.t(), term(), module()) :: boolean()
  def event?(%Scope{predicted: predicted}, name, module) when is_atom(module) do
    case Map.fetch(predicted, name) do
      {:ok, events} -> match?([_one], of_module(events, module))
      :error -> false
    end
  end

  defp of_module(events, module), do: Enum.filter(events, &match?(%{__struct__: ^module}, &1))

  @doc """
  Answers whether `module` is a command module: one that uses
  `PropertyDamage.Next.Command`. `PropertyDamage.Next.StepSpec` calls it
  to refuse a step whose module is not a command module.

      PropertyDamage.Next.Command.command_module?(Wallet.TopUp)
      #=> true

      PropertyDamage.Next.Command.command_module?(Wallet.Service)
      #=> false

  It loads `module` first, and answers `false` for a module that cannot
  be loaded and for any value that is not an atom.
  """
  @spec command_module?(module()) :: boolean()
  def command_module?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and
      __MODULE__ in (module.module_info(:attributes)
                     |> Keyword.get_values(:behaviour)
                     |> List.flatten())
  end

  def command_module?(_other), do: false
end
