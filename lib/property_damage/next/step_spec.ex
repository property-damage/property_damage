defmodule PropertyDamage.Next.StepSpec do
  @moduledoc """
  A step spec: how PropertyDamage draws one kind of step. A model writes
  its step specs in `steps/0`, so that the new engine knows which
  commands a plan may hold, how often, when, and with which fields and
  assigns.

      def steps do
        StepSpec.normalize([
          {TopUp, weight: 3},
          {Withdraw, when: fn %{state: state} -> state.expected > 0 end}
        ])
      end

  A spec holds a command module (an atom; PropertyDamage builds a struct
  of it only at a draw), a weight, an optional `when:` predicate, the
  fields the module's `generator/2` receives (`fields`), and the assigns
  for the ports. PropertyDamage sets `id` to the spec's position in the
  model's list, counted from 1, when it loads the model; a model never
  writes an id. [Getting started with the new engine](next_getting_started.md#4-the-model-and-its-step-specs)
  writes a first list of step specs, and [Steps with
  alternatives](expansions.md) teaches `rewrite/2` and the alternatives.

  ## Members

  `steps/0` of a model returns a list of members. A member is a command
  module, `{Module, keyword}`, or a `%StepSpec{}`. A list of commands is
  never a member, and neither is `parent/0`. `normalize/1` turns a list of
  members into specs:

      StepSpec.normalize([
        {Pay, weight: 2},
        {Refund, weight: 3, when: &Refund.possible?/1, fields: %{currency: :usd}},
        RefundedTotal
      ])

  In a step's keyword list PropertyDamage reads `weight:`, `when:`, `fields:`
  and `assigns:`. Any other key raises, naming the key and the place.

  ## One argument: the scope

  Every function a model gives to `when:`, `fields:` or `shared:`, at a
  step, at an alternative or at an entry, receives one
  `PropertyDamage.Next.Scope`. A spec travels between these places, so one
  function written once works at each of them. Here `Refund.possible?/1`
  reads it by pattern: `def possible?(%{state: state}), do: ...`. See
  `PropertyDamage.Next.Scope` for what each field holds at each place. A
  function of any other arity raises `ArgumentError` when the spec is built,
  naming the key and the place.

  ## Changing specs

  `merge/2` is the one function that sets fields and assigns on a spec, and
  `rewrite/2` is the one operation that changes specs. `rewrite/2` gives each
  spec to a function, which returns either a spec or a list of alternatives:

      StepSpec.rewrite([Pay, Refund], fn
        %StepSpec{command: Pay} -> [parent(), [{Authorize, []}, {Capture, []}]]
        spec -> spec
      end)

  A returned spec replaces the given one. It may not change `when:`. The
  spec records the function in its `history`, marked `:changed` or
  `:unchanged`, so a run report counts the specs each function changed. A
  function that changes no spec does not raise. Chain calls to apply several
  functions in order.

  A returned list holds the alternatives of the given spec, which stays one
  spec: PropertyDamage attaches the alternatives to it, in the order returned,
  in its `alternatives` field. An empty list raises. An alternative is one of:

    * `parent()`: the drawn command as it is;
    * a sequence: a list of entries, run one after another;
    * a spec other than the given one: a sequence of that one entry;
    * any of these in a tuple `{alternative, keyword}`.

  The keyword list of a sequence or of a spec takes `weight:` (default 1),
  `when:` (a function of the scope) and `shared:` (a map or a function of
  the scope). That of `parent()` takes `weight:` only. The given
  spec raises, as an alternative and as an entry: write `parent()` for it.
  Only the spec the function received is the given one: a spec the function
  builds is a new draw, even when it equals the given one field for field.
  The received spec stays the given one as long as the function returns it
  unchanged, a copy passed through another process included.

  An entry is a command module, `{Module, keyword}` with `fields:`, `as:`,
  `assigns:` and `when:`, a spec other than the given one, or `parent()`.
  An entry made with `parent()` carries the command of the given spec and
  has `parent_entry: true`. `weight:` on an entry, and `as:` on a step,
  raise.

  `as:` names an entry so that a later entry of the same sequence can read
  what it was predicted to produce, through the scope's `predicted` field.
  A name is any term, such as `{:refund, i}` built in a loop, a string or
  an integer; `nil` is no name. Two entries of one sequence with equal
  names raise `ArgumentError`, and so does a name that holds a function, a
  pid, a reference or a port at any depth, since it would not be the same
  on every run. One name may appear in two sequences. Entries that a
  `recurse/1` function creates during generation are checked when it
  creates them.

  `when:` on an entry is a gate. PropertyDamage calls it with the entry's
  scope before it draws the entry, and before its pick if the entry has
  alternatives of its own, once per draw. A result of `false` or `nil`
  withholds the entry: it is not sent, predicts nothing and draws nothing, so
  the journal holds no key under its node, and a later entry's `predicted` has
  no key for its name. The entries after it keep their positions and keys. A
  gate reads predictions, typically with
  `PropertyDamage.Next.Command.event?/3`; a value the system under test makes
  is a placeholder at that point, so a gate may not test it.

      [
        {Authorize, as: :auth},
        {Capture,
         when: fn scope -> Command.event?(scope, :auth, Authorized) end,
         fields: fn scope -> %{amount: Command.event(scope, :auth, Authorized).amount} end}
      ]

  A spec given as an entry keeps its `when:`, which is then the entry's
  gate. A `parent()` entry has no gate.

  `fields:` is a map from field name to value or generator, or a function of
  the scope that returns such a map; `PropertyDamage.Next.Command.event/3`
  reads an earlier named entry's predicted event from the scope.
  PropertyDamage hands the map to the command's `generator/2` exactly as
  written, so `amount: 50` arrives as the integer 50, and the generator merges
  it over its own (see `PropertyDamage.Next.Command`). Each key must be a
  field of the command's struct: a map is checked when the model loads, and
  what a function returns at each draw. `fields:` on a command module that
  defines `generator/1` raises when the model loads. A StreamData generator
  that a function returns may depend on other draws, so where the command's
  generator map holds it, PropertyDamage treats it as one a `from/2` function
  returns (see the `:dependent_stream_data` option of
  `PropertyDamage.Next.plan/3`). `assigns:` is a map from key to generator, or
  a function of the drawn command that returns such a map.

  `merge/2` sets `fields:` and `assigns:` on a spec. `weight:`, `when:` and
  `as:` raise there.

  A command whose module defines `generator/1` takes no fields. Nothing
  outside a command changes the map its generator returns: a step reaches
  that map only through `fields:`, which the command's `generator/2` merges
  over its own map.

  ## Later functions, `once/1` and `recurse/1`

  A function given to a later `rewrite/2` applies to every leaf that earlier
  functions produced, as a level of its own. When it expands a spec that also
  runs as it is, the new alternatives sit below that spec: its `parent()`
  alternative becomes a sequence of one `parent()` entry that carries them.

  A bare function must not expand an entry that it returned, whether a new
  draw or a `parent()` entry: that would never end, and `rewrite/2` raises.
  To find out, `rewrite/2` calls a bare function once more on each entry of
  the sequences it returned. Wrap the function to say what is meant. `once(fun)` applies `fun` to the
  specs it is given only. `recurse(fun)` also applies `fun` again to the
  entries it produced, one level at a time: each such entry holds `fun`
  pending, and generation applies it when it reaches the entry.

  A function given to a later `rewrite/2` that changes a spec, rather than
  expanding it, also changes every spec that has alternatives, since
  PropertyDamage draws such a spec's command and assigns before it picks an
  alternative. To learn which it does, `rewrite/2` calls it once on such a
  spec. A list it returns there expands the spec where it runs as it is,
  through a `parent()` alternative, and is dropped for a spec without one.

  ## Generation

  At a step whose spec has alternatives, PropertyDamage draws the spec's
  command and assigns, then picks one alternative by weight among those whose
  `when:` holds, and records the pick in the journal under `{node, :path}`,
  where `node` is the step's key. A `shared:` value is drawn once, under
  `{node, :path, name}`, in name order; a plain value is used as it is. Then
  each entry runs in order: the entry at position `p`, counted from 0, has the
  key `{node, p}` and is a node of its own, drawn and expanded the same way,
  depth first, unless its `when:` withholds it. A `parent()` entry sends the
  drawn command of its node and draws nothing of its own. A node that picks
  `parent()`, and an entry with no alternatives, is a leaf: a command
  PropertyDamage sends, which the simulator predicts in turn, so a later entry
  is drawn from the state after the earlier leaves. A leaf carries the assigns
  of every node above it, merged from the step down with `Map.merge/2`, its
  own last. See `PropertyDamage.Next.Step` for the leaves of a step.

  If no alternative is offered at a node, generation raises. A leaf may sit
  at most 32 levels below its step: an expansion that would go deeper
  raises, asking for a `when:` that stops it.

  `PropertyDamage.Next.run/1` and `PropertyDamage.Next.replay/2` send each
  leaf as its own call of the adapter's `execute/3`, in order.
  """

  alias PropertyDamage.Next.{Command, GeneratorCheck, Scope}

  @enforce_keys [:command]
  defstruct [
    :command,
    :id,
    weight: 1,
    when: nil,
    assigns: %{},
    assign_funs: [],
    history: [],
    fields: nil,
    as: nil,
    alternatives: [],
    parent_entry: false,
    pending: [],
    # A reference set only on the copy of a spec that `rewrite/2` hands to a
    # function, so that the copy, returned unchanged, tells itself apart
    # from every other spec. No spec `rewrite/2` returns carries one.
    stamp: nil
  ]

  defmodule Alternative do
    @moduledoc """
    One way a step may run: the drawn command as it is, or a sequence of
    entries. `PropertyDamage.Next.StepSpec.rewrite/2` builds these structs
    from the list a function returns, and stores them in the spec's
    `alternatives` field, so that generation can pick one at each draw.

        StepSpec.rewrite([Pay, Refund], fn
          %StepSpec{command: Pay} -> [parent(), [{Authorize, []}, {Capture, []}]]
          spec -> spec
        end)

    Here the `Pay` spec gets two alternatives: one whose `entries` is
    `:parent`, and one whose `entries` holds an `Authorize` spec and a
    `Capture` spec.

    `entries` is `:parent` for the alternative that runs the drawn command
    as it is, and otherwise a list of `%PropertyDamage.Next.StepSpec{}`,
    one per entry. PropertyDamage picks among the alternatives of a step by
    `weight`. `when` is `nil` or a function of one
    `PropertyDamage.Next.Scope` that says whether the alternative is
    offered. `shared` is `nil`, a map or a function of the scope: the
    values every entry of the sequence sees.
    """

    defstruct entries: :parent, weight: 1, when: nil, shared: nil

    @type t :: %__MODULE__{
            entries: :parent | [PropertyDamage.Next.StepSpec.t()],
            weight: pos_integer(),
            when: (PropertyDamage.Next.Scope.t() -> as_boolean(term())) | nil,
            shared: map() | (PropertyDamage.Next.Scope.t() -> map()) | nil
          }
  end

  defmodule Parent do
    @moduledoc false
    # What `parent/0` returns: the given spec, as an alternative or an entry.
    defstruct []
  end

  defmodule Reach do
    @moduledoc false
    # What `once/1` and `recurse/1` return: a function and how far it reaches.
    @enforce_keys [:fun, :mode]
    defstruct [:fun, :mode]
  end

  defmodule Copy do
    @moduledoc false
    # Lives only while resolve/1 runs, in place of an entry: the copy of the
    # resolved spec that a later function made when it expanded the spec
    # where it runs as it is, and the later functions whose change that copy
    # already carries, so they skip it. resolve/1 unwraps every copy before
    # it returns.
    @enforce_keys [:spec, :carried]
    defstruct [:spec, :carried]
  end

  @typedoc "A member of a model's `steps/0`."
  @type member :: module() | {module(), keyword()} | t()

  @typedoc """
  An alternative a function given to `rewrite/2` returns, as an element of
  its list.
  """
  @type alternative :: parent() | t() | [term()] | {parent() | t() | [term()], keyword()}

  @type parent :: %Parent{}

  @type reach :: %Reach{}

  @type t :: %__MODULE__{
          command: module(),
          id: pos_integer() | nil,
          weight: pos_integer(),
          when: (Scope.t() -> as_boolean(term())) | nil,
          assigns: %{atom() => term()},
          assign_funs: [(struct() -> map())],
          history: [{function(), :changed | :unchanged}],
          fields: map() | (Scope.t() -> map()) | nil,
          as: term(),
          alternatives: [Alternative.t()],
          parent_entry: boolean(),
          pending: [{function(), :once | :recurse | :bare, :expand | :created | :self}],
          stamp: reference() | nil
        }

  @step_keys [:weight, :when, :fields, :assigns]
  @entry_keys [:fields, :as, :assigns, :when]
  @alternative_keys [:weight, :when, :shared]
  @parent_keys [:weight]
  @merge_keys [:fields, :assigns]

  @doc """
  Turns a list of members into specs, in order, and returns them. A
  model's `steps/0` passes its list through this function, since the new
  engine reads step specs, not bare modules.

      StepSpec.normalize([
        {TopUp, weight: 3},
        {Withdraw, when: fn %{state: state} -> state.expected > 0 end}
      ])

  `entries` is a list of members: `Module` is `{Module, []}`. In
  `{Module, keyword}` the keyword list holds PropertyDamage's own keys,
  checked strictly: `weight`, `when`, `fields` and `assigns`. `when:` and a
  `fields:` function each receive one `PropertyDamage.Next.Scope`. A
  `%StepSpec{}` is taken as it is. The specs have no `id` yet; PropertyDamage
  sets it when it loads the model (see `PropertyDamage.Next.Model`).

  Raises `ArgumentError` for a module that does not use
  `PropertyDamage.Next.Command`, for a key outside the four above, for a
  weight that is not a positive integer, for a `when:` that is neither
  `nil` nor a function of one argument, for `fields:` or `assigns:` of the
  wrong shape (see `merge/2`), a `fields:` function of any arity but one
  included, and for any other member, a list of commands and `parent/0`
  included. Each message names the key and the place.
  """
  @spec normalize([member()]) :: [t()]
  def normalize(entries) when is_list(entries), do: Enum.map(entries, &new/1)

  defp new(%__MODULE__{} = spec), do: spec

  defp new(%Parent{}) do
    raise ArgumentError,
          "parent() is not a step: it stands for the spec a function given to " <>
            "StepSpec.rewrite/2 received, inside the list that function returns"
  end

  defp new(module) when is_atom(module), do: new({module, []})

  defp new({module, keyword}) when is_atom(module) and is_list(keyword),
    do: build(module, keyword, @step_keys, "a step")

  defp new(other) do
    raise ArgumentError,
          "a step entry is a command module, {module, keyword} or a %StepSpec{}, got: " <>
            inspect(other)
  end

  defp build(module, keyword, legal, place) do
    keyword = keys!(keyword, legal, place)

    %__MODULE__{
      command: command_module!(module),
      weight: weight!(Keyword.get(keyword, :weight, 1), "a step's"),
      when: when!(Keyword.get(keyword, :when), place),
      as: as!(Keyword.get(keyword, :as))
    }
    |> put_fields(keyword[:fields], place)
    |> put_assigns(keyword[:assigns])
  end

  # --- Values of fields: and assigns:

  @doc """
  Sets `fields:` and `assigns:` on `spec` and returns the spec, so that a
  layer given to `rewrite/2` can add fields or assigns to specs it did
  not write.

      StepSpec.rewrite(steps, fn
        %StepSpec{command: Pay} = spec -> StepSpec.merge(spec, assigns: %{retry: boolean()})
        spec -> spec
      end)

  This is the one function that sets fields and assigns on a spec.
  `keyword` takes `fields:` and `assigns:`. `fields:` is a map from field
  name to value or generator, or a function of one argument, the
  `PropertyDamage.Next.Scope` of the place where the spec is drawn.
  PropertyDamage hands it to the command's `generator/2`, which merges it
  over its own map. A `fields:` value composes with the one the spec
  already has: each side is resolved, a map as it is and a function
  called with the scope, and the later side's keys win, while the earlier
  keys it does not name stay. Two maps merge at once into a map; with a
  function on either side, the spec holds a function of the scope that
  resolves and merges both sides at each draw. A key that is not a field
  of the command's struct raises, and so does `fields:` on a command
  module that defines `generator/1`. `assigns:` is a map from key to
  generator or mint marker, or a function of the drawn command that
  returns such a map. A map sets its keys. A function adds to the
  functions the spec already has: at a draw PropertyDamage calls each in
  order, and the later one wins a key they share.

  Raises `ArgumentError` for any other key (`weight:`, `when:` and `as:`
  included), naming `merge/2`; for a `fields:` or `assigns:` value of
  another shape, a `fields:` function of any arity but one included,
  naming `merge/2`; for an assign value that is not a generator; for a
  `fields:` key that is not a field of the command's struct; and for
  `fields:` on a command module that defines `generator/1`.
  """
  @spec merge(t(), keyword()) :: t()
  def merge(%__MODULE__{} = spec, keyword) do
    keyword = keys!(keyword, @merge_keys, "StepSpec.merge/2")
    spec |> put_fields(keyword[:fields], "StepSpec.merge/2") |> put_assigns(keyword[:assigns])
  end

  defp put_fields(spec, nil, _place), do: spec

  defp put_fields(%__MODULE__{command: module} = spec, value, place) do
    if Code.ensure_loaded?(module) and function_exported?(module, :generator, 1) do
      raise ArgumentError,
            "#{inspect(module)} defines generator/1, which takes no fields, so fields: " <>
              "cannot be set on it; define generator/2 to receive them"
    end

    %{spec | fields: combine_fields(spec.fields, fields!(value, module, place), module)}
  end

  # Two maps merge at once. With a function on either side, the result is a
  # function of the scope that resolves both sides at each draw and merges
  # them, the later keys winning. Called with the private tag
  # `{StepSpec, :sides}` instead of a scope, it answers its two sides, so
  # `written_fields/3` can tell the keys a function wrote from those a map
  # wrote.
  defp combine_fields(nil, later, _module), do: later
  defp combine_fields(%{} = earlier, %{} = later, _module), do: Map.merge(earlier, later)

  defp combine_fields(earlier, later, module) do
    fn
      {__MODULE__, :sides} -> {earlier, later}
      scope -> scope |> merge_written(earlier, later, module) |> elem(0)
    end
  end

  @doc false
  # The fields `fields` writes at a draw with `scope`, as `generator/2`
  # receives them, and the part of them that a function returned: a map
  # writes its keys and computes none; a function computes all it writes; a
  # merged value writes both sides, the later keys winning, and computes the
  # keys whose winning side computed them. Each key must be a field of
  # `module`'s struct.
  @spec written_fields(map() | (Scope.t() -> map()) | nil, Scope.t(), module()) ::
          {map(), map()}
  def written_fields(nil, _scope, _module), do: {%{}, %{}}
  def written_fields(%{} = fields, _scope, module), do: {field_keys!(fields, module), %{}}

  def written_fields(fun, scope, module) when is_function(fun, 1) do
    case sides(fun) do
      {earlier, later} ->
        merge_written(scope, earlier, later, module)

      nil ->
        written = field_keys!(fun.(scope), module)
        {written, written}
    end
  end

  defp merge_written(scope, earlier, later, module) do
    {earlier_written, earlier_computed} = written_fields(earlier, scope, module)
    {later_written, later_computed} = written_fields(later, scope, module)

    {Map.merge(earlier_written, later_written),
     earlier_computed |> Map.drop(Map.keys(later_written)) |> Map.merge(later_computed)}
  end

  # The two sides of a merged `fields:` function, or nil for any other
  # function: only `combine_fields/3` makes a function of this module that a
  # spec holds in `fields`.
  defp sides(fun) do
    if Function.info(fun, :module) == {:module, __MODULE__} and
         Function.info(fun, :type) == {:type, :local},
       do: fun.({__MODULE__, :sides})
  end

  defp fields!(value, module, _place) when is_map(value) and not is_struct(value),
    do: field_keys!(value, module)

  defp fields!(value, _module, _place) when is_function(value, 1), do: value

  defp fields!(other, _module, place) do
    raise ArgumentError,
          "the fields: of #{place} is a map from field name to value or generator, or a " <>
            "function of one argument, a PropertyDamage.Next.Scope, got: #{inspect(other)}"
  end

  @doc false
  # Returns `fields`, the map a step's `fields:` holds or its function
  # returned, once every key is a field of `module`'s struct.
  @spec field_keys!(term(), module()) :: map()
  def field_keys!(fields, module) when is_map(fields) and not is_struct(fields) do
    struct_fields = module.__struct__() |> Map.delete(:__struct__)

    case Enum.find(Map.keys(fields), &(not Map.has_key?(struct_fields, &1))) do
      nil ->
        fields

      key ->
        raise ArgumentError,
              "#{inspect(module)}: fields: names #{inspect(key)}, which is not a field " <>
                "of the struct"
    end
  end

  def field_keys!(other, module) do
    raise ArgumentError,
          "#{inspect(module)}: a fields: function must return a map from field name to " <>
            "value or generator, got: #{inspect(other)}"
  end

  defp put_assigns(spec, nil), do: spec

  defp put_assigns(spec, value) when is_map(value) and not is_struct(value) do
    Enum.reduce(value, spec, fn
      {key, generator}, acc when is_atom(key) ->
        accepted!(generator, "the assign #{inspect(key)}")
        %{acc | assigns: Map.put(acc.assigns, key, generator)}

      {key, _generator}, _acc ->
        raise ArgumentError,
              "assigns: names each assign with an atom, got the key: #{inspect(key)}"
    end)
  end

  defp put_assigns(spec, value) when is_function(value, 1),
    do: %{spec | assign_funs: spec.assign_funs ++ [value]}

  defp put_assigns(_spec, other) do
    raise ArgumentError,
          "assigns: is a map from key to generator, or a function of the drawn command, " <>
            "got: #{inspect(other)}"
  end

  defp shared!(nil), do: nil
  defp shared!(value) when is_map(value) and not is_struct(value), do: value
  defp shared!(value) when is_function(value, 1), do: value

  defp shared!(other) do
    raise ArgumentError,
          "an alternative's shared: is a map or a function of one argument, a " <>
            "PropertyDamage.Next.Scope, got: #{inspect(other)}"
  end

  defp alternative_when!(nil), do: nil
  defp alternative_when!(fun) when is_function(fun, 1), do: fun

  defp alternative_when!(other) do
    raise ArgumentError,
          "an alternative's when: is a function of one argument, a PropertyDamage.Next.Scope, " <>
            "got: #{inspect(other)}"
  end

  # A name is any term that prints the same on every run, since a later
  # entry reads the earlier one by it and the fingerprint covers it.
  defp as!(nil), do: nil

  defp as!(name) do
    if stable?(name) do
      name
    else
      raise ArgumentError,
            "as: names an entry with a term that holds no function, pid, reference or " <>
              "port, got: #{inspect(name)}"
    end
  end

  defp stable?(term) when is_function(term) or is_pid(term) or is_reference(term),
    do: false

  defp stable?(term) when is_port(term), do: false
  defp stable?(term) when is_tuple(term), do: term |> Tuple.to_list() |> stable?()
  defp stable?([head | tail]), do: stable?(head) and stable?(tail)
  defp stable?(%{} = map), do: Enum.all?(Map.to_list(map), &stable?/1)
  defp stable?(_term), do: true

  # Each entry of one sequence that carries a name carries its own: a later
  # entry could not tell two of the same name apart.
  defp names!(entries) do
    entries
    |> Enum.map(& &1.as)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&as!/1)
    |> Enum.frequencies()
    |> Enum.find(fn {_name, count} -> count > 1 end)
    |> case do
      nil ->
        entries

      {name, _count} ->
        raise ArgumentError,
              "as: #{inspect(name)} names more than one entry of a sequence; give each " <>
                "entry of a sequence its own name"
    end
  end

  defp keys!(keyword, legal, place) do
    unless Keyword.keyword?(keyword) do
      raise ArgumentError, "the options of #{place} are a keyword list, got: #{inspect(keyword)}"
    end

    case Enum.find(keyword, fn {key, _value} -> key not in legal end) do
      nil ->
        keyword

      {key, _value} ->
        raise ArgumentError,
              "#{key}: is not a key of #{place}; it takes " <>
                Enum.map_join(legal, ", ", &"#{&1}:")
    end
  end

  # --- Notes on what a function did

  defp keeps_when!(%__MODULE__{when: kept} = result, %__MODULE__{when: kept}, _fun),
    do: result

  defp keeps_when!(%__MODULE__{}, %__MODULE__{command: command}, fun) do
    raise ArgumentError,
          "the function #{inspect(fun)} given to StepSpec.rewrite/2 changed the when: of the " <>
            "spec for #{inspect(command)}; a function never changes when:"
  end

  defp note_layer(result, original, fun) do
    mark = if unchanged?(result, original), do: :unchanged, else: :changed
    %{result | history: result.history ++ [{fun, mark}]}
  end

  defp unchanged?(result, original), do: %{result | history: []} == %{original | history: []}

  # --- Rewriting

  @doc """
  Stands for the spec a function given to `rewrite/2` received, inside the
  list that function returns, so that one alternative can run the drawn
  command as it is. It takes no arguments and returns a marker that only
  `rewrite/2` reads.

      StepSpec.rewrite([TopUp], once(fn %StepSpec{command: TopUp} ->
        [parent(), [{TopUp, fields: %{amount: 10}}, {TopUp, fields: %{amount: 10}}]]
      end))

  As an alternative it is the drawn command as it is. As an entry of a
  sequence it sends the drawn command, which carries the command of the
  given spec. `{parent(), weight: n}` weighs the alternative, `n` being a
  positive integer, and takes no other key.

  `parent()` itself raises nothing. Outside the list that a function given
  to `rewrite/2` returns it is not a step: `normalize/1`, and so `rewrite/2`
  on a list of members, raises `ArgumentError` for it.
  """
  @spec parent() :: parent()
  def parent, do: %Parent{}

  @doc """
  Wraps `fun` so that `rewrite/2` applies it only to the specs it is
  given, which lets `fun` return entries of the same command without
  expanding them again.

      StepSpec.rewrite([TopUp], once(&split/1))

  `fun` is a function of one spec that returns a spec or a non-empty list
  of alternatives, as `rewrite/2` takes it. The result is a value to give
  to `rewrite/2` in place of `fun`: it applies `fun` to the specs of the
  list and leaves the entries `fun` returns as they are. Use it for a
  function that would expand an entry of its own result: a bare function
  raises there. A `fun` that is not a function of one argument raises
  `FunctionClauseError`.
  """
  @spec once((t() -> t() | [alternative()])) :: reach()
  def once(fun) when is_function(fun, 1), do: %Reach{fun: fun, mode: :once}

  @doc """
  Wraps `fun` so that `rewrite/2` also applies it to the entries it
  produced, one level at a time, which lets an expansion nest: a top-up
  that splits into top-ups that may split again.

      StepSpec.rewrite([TopUp], recurse(&split/1))

  `fun` is a function of one spec that returns a spec or a non-empty list
  of alternatives, as `rewrite/2` takes it. The result is a value to give
  to `rewrite/2` in place of `fun`. Each entry that `fun` produces holds
  `fun` pending, and generation applies it when it reaches the entry, one
  level below. Use it for a function that expands its own entries, such as
  a refund that splits into refunds that may split again. The model must
  stop the expansion with a `when:`: generation raises for a leaf more than
  32 levels below its step. A `fun` that is not a function of one argument
  raises `FunctionClauseError`.
  """
  @spec recurse((t() -> t() | [alternative()])) :: reach()
  def recurse(fun) when is_function(fun, 1), do: %Reach{fun: fun, mode: :recurse}

  @doc """
  Changes the specs of `members` with `fun`, and returns the specs. A
  model uses it to give a step alternatives, or to change specs with a
  layer, and the run report counts the specs each function changed.

      StepSpec.rewrite([Pay, Refund], fn
        %StepSpec{command: Pay} -> [parent(), [{Authorize, []}, {Capture, []}]]
        spec -> spec
      end)

  `members` is a list of members, taken as `normalize/1` takes it. `fun`
  is a function of one spec, or such a function wrapped with `once/1` or
  `recurse/1`. It receives each spec and returns a spec or a non-empty list
  of alternatives. See the module documentation for the alternatives a list
  may hold.

  A returned spec replaces the given one and may not change `when:`. A
  returned list leaves the given spec in place and attaches the
  alternatives to it. Where a spec already has alternatives, `fun` applies
  to each of its entries, and to the spec itself if one of its alternatives
  is `parent()`. A list returned there sits below that alternative.

  `rewrite/2` calls `fun` once on each spec it receives, a spec that
  already has alternatives included: a change applies to such a spec, and
  a list returned for one without a `parent()` alternative is dropped. A
  bare `fun` that returns a list is also called once on each entry of the
  list's sequences, to check that it expands none of them; under `once/1`
  and `recurse/1` it is not, and under `recurse/1` generation calls `fun`
  on each entry when it reaches it.

  Raises `ArgumentError`:

    * for an invalid member (see `normalize/1`);
    * when `fun` returns anything but a `%StepSpec{}` or a non-empty list,
      an empty list included;
    * when `fun` returns a spec with another `when:`;
    * for an invalid alternative: the given spec itself, the spec `fun`
      received returned unchanged, even as a copy passed through another
      process, and not one `fun` builds equal to it (write `parent()`),
      an unknown key in a keyword list, a weight that is not a positive
      integer, an entry that is not a command module, `{Module, keyword}`,
      `parent()` or a spec, a `when:` or `fields:` function of any arity
      but one, or a `shared:` that is neither a map nor a function of one
      argument;
    * for two entries of one sequence with equal `as:` names, and for a
      name that holds a function, a pid, a reference or a port;
    * when a bare `fun` would expand an entry of its own result, naming
      `once/1` and `recurse/1`.
  """
  @spec rewrite([member()], (t() -> t() | [alternative()]) | reach()) :: [t()]
  def rewrite(members, %Reach{fun: fun, mode: mode}) when is_list(members),
    do: members |> normalize() |> Enum.map(&rewrite_spec(&1, fun, mode))

  def rewrite(members, fun) when is_list(members) and is_function(fun, 1),
    do: members |> normalize() |> Enum.map(&rewrite_spec(&1, fun, :bare))

  # Each spec records one history entry per call. `fun` records its own when
  # it returns a spec; when it returns a list, nothing was recorded, so the
  # entry is made here: `:changed` for an expansion, `:unchanged` for a list
  # dropped because the spec has no `parent()` alternative.
  defp rewrite_spec(spec, fun, mode) do
    result = visit(spec, fun, mode)

    if length(result.history) == length(spec.history) do
      mark = if bare_history(result) == bare_history(spec), do: :unchanged, else: :changed
      %{result | history: result.history ++ [{fun, mark}]}
    else
      result
    end
  end

  # The spec with the history of itself and of every entry below it cleared,
  # so that a spec an entry's history alone differs on counts as unchanged.
  defp bare_history(%Copy{spec: spec}), do: bare_history(spec)

  defp bare_history(%__MODULE__{alternatives: alternatives} = spec) do
    alternatives =
      Enum.map(alternatives, fn
        %Alternative{entries: [_ | _] = entries} = alternative ->
          %{alternative | entries: Enum.map(entries, &bare_history/1)}

        alternative ->
          alternative
      end)

    %{spec | history: [], alternatives: alternatives}
  end

  @doc false
  # Applies the function an entry holds pending, one level, and the later
  # functions recorded after it. An entry with nothing pending comes back as
  # it is.
  #
  # A later function that changed the entry was applied to it when it was
  # recorded, so a copy of the entry made here already carries that change.
  # Such a copy is wrapped in a `Copy` that names the later functions it
  # carries, and they skip it; every wrapper is removed before the entry is
  # returned.
  @spec resolve(t()) :: t()
  def resolve(%__MODULE__{pending: []} = spec), do: spec

  def resolve(%__MODULE__{pending: [{fun, mode, :expand} | later]} = spec) do
    resolved = visit(%{spec | pending: []}, fun, mode)

    later
    |> Enum.with_index(1)
    |> Enum.reduce(resolved, fn
      {{later_fun, later_mode, :created}, _position}, acc ->
        visit_entries(acc, later_fun, later_mode)

      {{later_fun, later_mode, :self}, position}, acc ->
        carried = for {fun, _mode, :created} <- Enum.drop(later, position), do: fun
        acc |> visit(later_fun, later_mode) |> mark_copy(acc, carried)
    end)
    |> clear_marks()
  end

  # Wraps the copy that a function made of `before`, the spec as it was,
  # when it expanded the spec where it runs as it is.
  defp mark_copy(spec, _before, []), do: spec

  defp mark_copy(%__MODULE__{alternatives: after_visit} = spec, before, carried) do
    alternatives =
      before.alternatives
      |> Enum.zip(after_visit)
      |> Enum.map(fn
        {%Alternative{entries: :parent}, %Alternative{entries: [copy]} = alternative} ->
          %{alternative | entries: [%Copy{spec: copy, carried: carried}]}

        {_before, alternative} ->
          alternative
      end)

    %{spec | alternatives: alternatives}
  end

  defp clear_marks(%Copy{spec: spec}), do: clear_marks(spec)

  defp clear_marks(%__MODULE__{alternatives: alternatives} = spec) do
    alternatives =
      Enum.map(alternatives, fn
        %Alternative{entries: [_ | _] = entries} = alternative ->
          %{alternative | entries: Enum.map(entries, &clear_marks/1)}

        alternative ->
          alternative
      end)

    %{spec | alternatives: alternatives}
  end

  # A copy skips a later function it already carries, but that function
  # still reaches the entries below it. A copy that a function expands where
  # it runs as it is gets a copy of its own, which carries the same changes.
  defp visit(%Copy{spec: spec, carried: carried} = copy, fun, mode) do
    if fun in carried do
      %{copy | spec: visit_entries(spec, fun, mode)}
    else
      %{copy | spec: spec |> visit(fun, mode) |> mark_copy(spec, carried)}
    end
  end

  # A spec with nothing attached: a leaf that `fun` may change or expand.
  defp visit(%__MODULE__{alternatives: [], pending: []} = spec, fun, mode) do
    case apply_fun(spec, fun) do
      {:spec, result} -> result
      {:list, list, received} -> expand(received, list, fun, mode)
    end
  end

  # An entry that holds a function pending: it is a leaf now and has
  # alternatives once resolved. A change `fun` makes to it is made now, and
  # `fun` reaches the entries the resolution creates. An expansion `fun`
  # makes is checked now and made once the entry is resolved.
  defp visit(%__MODULE__{alternatives: [], pending: pending} = spec, fun, mode) do
    bare = %{spec | pending: []}

    case apply_fun(bare, fun) do
      {:spec, result} ->
        %{result | pending: pending ++ [{fun, mode, :created}]}

      {:list, list, received} ->
        expand(received, list, fun, mode)
        %{spec | pending: pending ++ [{fun, mode, :self}]}
    end
  end

  defp visit(%__MODULE__{} = spec, fun, mode) do
    spec |> visit_entries(fun, mode) |> apply_to_self(fun, mode)
  end

  defp visit_entries(%__MODULE__{alternatives: alternatives} = spec, fun, mode) do
    %{spec | alternatives: Enum.map(alternatives, &visit_sequence(&1, fun, mode))}
  end

  defp visit_sequence(%Alternative{entries: :parent} = alternative, _fun, _mode), do: alternative

  defp visit_sequence(%Alternative{entries: entries} = alternative, fun, mode),
    do: %{alternative | entries: Enum.map(entries, &visit(&1, fun, mode))}

  # The spec itself is drawn before any of its alternatives runs, so a
  # change `fun` makes applies to it: a `parent()` entry sends what it drew.
  # An expansion applies only where the spec runs as it is, through a
  # `parent()` alternative. Only calling `fun` tells a change from an
  # expansion, so `fun` is called once here even for a spec without a
  # `parent()` alternative, where a list it returns is dropped.
  defp apply_to_self(%__MODULE__{alternatives: alternatives} = spec, fun, mode) do
    bare = %{spec | alternatives: [], pending: []}

    case apply_fun(bare, fun) do
      {:spec, result} ->
        %{result | alternatives: alternatives}

      {:list, list, received} ->
        if Enum.any?(alternatives, &(&1.entries == :parent)),
          do: expand_below(spec, received, list, fun, mode),
          else: spec
    end
  end

  # The list expands the spec that runs as it is, so its alternatives go one
  # level down: the `parent()` alternative becomes a sequence of one entry,
  # a copy of the spec that carries them. The alternative keeps its weight.
  defp expand_below(spec, received, list, fun, mode) do
    nested = %{expand(received, list, fun, mode) | parent_entry: true}

    alternatives =
      Enum.map(spec.alternatives, fn
        %Alternative{entries: :parent} = alternative -> %{alternative | entries: [nested]}
        alternative -> alternative
      end)

    %{spec | alternatives: alternatives}
  end

  # Calls `fun` on a stamped copy of `spec`. A returned list comes back with
  # that copy, the received spec, against which the list's specs are checked.
  defp apply_fun(spec, fun) do
    received = %{spec | stamp: make_ref()}

    case fun.(received) do
      %__MODULE__{} = result ->
        {:spec, result |> unstamp() |> keeps_when!(spec, fun) |> note_layer(spec, fun)}

      [] ->
        raise ArgumentError,
              "the function #{inspect(fun)} given to StepSpec.rewrite/2 returned an empty list " <>
                "for #{inspect(spec.command)}; return the spec, or a list that holds at least " <>
                "one alternative"

      [_ | _] = list ->
        {:list, list, received}

      other ->
        raise ArgumentError,
              "the function #{inspect(fun)} given to StepSpec.rewrite/2 returned " <>
                "#{inspect(other)}, not a %StepSpec{} or a list of alternatives"
    end
  end

  # `received` is the stamped spec `fun` received; the expanded spec drops
  # the stamp.
  defp expand(%__MODULE__{} = received, list, fun, mode) do
    pending = if mode == :recurse, do: [{fun, :recurse, :expand}], else: []
    alternatives = Enum.map(list, &alternative!(&1, received, pending))
    if mode == :bare, do: refuse_expansion!(alternatives, fun)
    %{received | alternatives: alternatives, stamp: nil}
  end

  # A bare function that would expand an entry it returned never stops
  # unless the model says how far it reaches. Only calling the function on
  # each such entry tells whether it would, so the check calls it once per
  # entry and drops what it returns; the model loading is the one place a
  # bare function can be caught.
  defp refuse_expansion!(alternatives, fun) do
    for %Alternative{entries: [_ | _] = entries} <- alternatives, entry <- entries do
      if is_list(fun.(entry)) do
        raise ArgumentError,
              "the function #{inspect(fun)} given to StepSpec.rewrite/2 would expand " <>
                "an entry it returned, for #{inspect(entry.command)}; write recurse(fun) to " <>
                "expand each level of entries, or once(fun) to expand only the specs it is given"
      end
    end

    :ok
  end

  defp alternative!(%Parent{}, _spec, _pending), do: %Alternative{entries: :parent}

  defp alternative!({%Parent{}, keyword}, _spec, _pending) do
    keyword = keys!(keyword, @parent_keys, "a parent() alternative")
    weight = weight!(Keyword.get(keyword, :weight, 1), "an alternative's")
    %Alternative{entries: :parent, weight: weight}
  end

  defp alternative!(%__MODULE__{} = other, spec, pending) do
    if given?(other, spec), do: given!(), else: alternative!({[other], []}, spec, pending)
  end

  defp alternative!({%__MODULE__{} = other, keyword}, spec, pending) when is_list(keyword) do
    if given?(other, spec), do: given!(), else: alternative!({[other], keyword}, spec, pending)
  end

  defp alternative!([_ | _] = entries, spec, pending),
    do: alternative!({entries, []}, spec, pending)

  defp alternative!({[_ | _] = entries, keyword}, spec, pending) when is_list(keyword) do
    keyword = keys!(keyword, @alternative_keys, "an alternative")

    %Alternative{
      entries: entries |> Enum.map(&(&1 |> entry!(spec) |> hold(pending))) |> names!(),
      weight: weight!(Keyword.get(keyword, :weight, 1), "an alternative's"),
      when: alternative_when!(keyword[:when]),
      shared: shared!(keyword[:shared])
    }
  end

  defp alternative!(other, spec, _pending) do
    raise ArgumentError,
          "an alternative for #{inspect(spec.command)} is parent(), a spec, or a non-empty " <>
            "list of entries, each alone or with a keyword list, got: #{inspect(other)}"
  end

  defp hold(%__MODULE__{} = entry, pending), do: %{entry | pending: entry.pending ++ pending}

  defp entry!(%Parent{}, spec), do: %__MODULE__{command: spec.command, parent_entry: true}

  defp entry!(%__MODULE__{} = other, spec),
    do: if(given?(other, spec), do: given!(), else: unstamp(other))

  defp entry!(module, _spec) when is_atom(module),
    do: build(module, [], @entry_keys, "an entry of a sequence")

  defp entry!({module, keyword}, _spec) when is_atom(module) and is_list(keyword),
    do: build(module, keyword, @entry_keys, "an entry of a sequence")

  defp entry!(other, spec) do
    raise ArgumentError,
          "an entry for #{inspect(spec.command)} is a command module, {module, keyword}, " <>
            "parent() or a spec, got: #{inspect(other)}"
  end

  # Whether `returned` is the spec the function received, unchanged: equal
  # to it, stamp included. A copy made in another process keeps the stamp,
  # so it is the received spec too. A spec the function builds carries no
  # stamp, so it is a new draw, even when it equals the received spec field
  # for field, and so is one derived from the received spec with a change.
  defp given?(returned, received), do: returned == received

  # Removes the stamp from a spec PropertyDamage accepts from a function, and from the
  # specs its alternatives hold, so that none outlives the call that set it.
  defp unstamp(%__MODULE__{alternatives: alternatives} = spec) when is_list(alternatives),
    do: %{spec | stamp: nil, alternatives: Enum.map(alternatives, &unstamp_entries/1)}

  defp unstamp(%__MODULE__{} = spec), do: %{spec | stamp: nil}

  defp unstamp_entries(%Alternative{entries: [_ | _] = entries} = alternative),
    do: %{alternative | entries: Enum.map(entries, &unstamp_entry/1)}

  defp unstamp_entries(alternative), do: alternative

  defp unstamp_entry(%__MODULE__{} = entry), do: unstamp(entry)
  defp unstamp_entry(entry), do: entry

  defp given! do
    raise ArgumentError,
          "a function given to StepSpec.rewrite/2 returned the spec it received as an " <>
            "alternative or an entry; write parent() to keep it as it is"
  end

  # --- Checks

  defp command_module!(module) do
    if Command.command_module?(module) do
      module
    else
      raise ArgumentError,
            "#{inspect(module)} is not a command module: a step's command must " <>
              "use PropertyDamage.Next.Command"
    end
  end

  defp accepted!(value, where) do
    if GeneratorCheck.accepted?(value), do: value, else: GeneratorCheck.refuse!(value, where)
  end

  defp weight!(weight, _owner) when is_integer(weight) and weight > 0, do: weight

  defp weight!(other, owner),
    do: raise(ArgumentError, "#{owner} weight is a positive integer, got: #{inspect(other)}")

  defp when!(nil, _place), do: nil
  defp when!(fun, _place) when is_function(fun, 1), do: fun

  defp when!(other, place) do
    raise ArgumentError,
          "the when: of #{place} is nil or a function of one argument, a " <>
            "PropertyDamage.Next.Scope, got: #{inspect(other)}"
  end
end
