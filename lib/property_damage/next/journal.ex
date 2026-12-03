defmodule PropertyDamage.Next.Journal do
  @moduledoc """
  The record of every draw of a plan, keyed by where generation made it.
  A journal rebuilds its plan, so a failure's journal can be saved, loaded
  in another VM and replayed to the same failure.

      binary = PropertyDamage.Next.Journal.to_binary(failure.journal)
      File.write!("withdraw.journal", binary)

      # Later, in another mix run or mix test:
      journal =
        "withdraw.journal"
        |> File.read!()
        |> PropertyDamage.Next.Journal.from_binary(model: Wallet.Model)

      PropertyDamage.Next.replay(journal, model: Wallet.Model, adapter: Wallet.Adapter)

  A journal holds the seed the plan was built from, the number of slots
  the plan had, one entry per key, and a fingerprint of the model's spec
  list. PropertyDamage rebuilds the plan by running generation again
  against the entries: a key with an entry that still fits gives back its
  value, and a key with no entry draws afresh from the seed.
  [Failures and replay](next_failures_and_replay.md#7-the-journal) saves,
  loads and replays a journal step by step.

  The fingerprint covers each spec's command module, position and weight,
  and the keys of its assigns. For a spec with alternatives it also
  covers each alternative, recursively: its weight, whether it has a
  `when:` and a `shared:`, and its entries, with each entry's command
  module, name (`as:`), whether it has a `when:`, whether it is a
  `parent()` entry, and the keys of its fields and assigns where those are
  maps. A spec that sets `fields:`, or an assigns function, adds that to
  its description. It does not cover functions or values, so an edit
  inside a `when:` function, a `fields:` function or an assigns function,
  or a new value in a `fields:` map, goes unnoticed, and so do the keys an
  assigns function returns. A `recurse/1` function returns its first
  level when the model loads, and the fingerprint covers that level; the
  levels it returns during generation are not covered, so a change that
  shows only below the first level goes unnoticed. A journal whose
  fingerprint does not match the model is refused with
  `PropertyDamage.Next.ModelChangedError`: PropertyDamage never guesses
  which spec a stored pick meant.

  `to_binary/1` and `from_binary/2` save and load a journal. The binary
  carries a format version, and loading refuses any other version. It
  holds the four fields above, the lanes of a plan with two lanes, and
  nothing about where it was recorded: no PropertyDamage version, no
  model version, no module digest. A replay on a model whose spec list
  changed is refused through the fingerprint; a changed generator is not
  detected, and the engine fits or redraws the values stored for it.

  Format version 4 records a StreamData value with its path in the
  generator's shrink tree, `{:stream_data, value, path}`, may hold an
  empty pick `{:empty}` for a slot that yields no step, may hold an
  entry of `PropertyDamage.Next.Engine.StreamDataSource`,
  `{:source, value, positions}`, and may hold the outcome a leaf took. An
  outcome entry sits under `{leaf_key, :outcome}` and is a bare positive
  integer: the index, counted from 1 in the listed order, of the outcome
  the leaf's simulator listed with `PropertyDamage.Next.outcomes/1` that
  the system took, when it was not the first. No entry means the first.
  Generation assumes the recorded outcome, so a journal saved from a run
  rebuilds the plan as it ran. Versions 1, 2 and 3 are refused. A member
  entry may hold a mint marker that the model read back from its predicted state,
  with the stamp generation gave it.

  `lanes` is `nil` for a plan whose steps run one after another, and
  `%{count: 2, steps: lane_steps, yields: yields}` for a plan with two
  lanes (see `PropertyDamage.Next.plan/3`). Format version 4 may carry this
  field: a binary without it is a one-lane journal, so every binary saved
  before the field existed loads as one. A two-lane journal also holds the
  schedule entries of its lane-1 steps (see `PropertyDamage.Next.Plan` for
  the positions), in one of two forms by model. For a model without
  alternatives: one integer under `{{1, slot}, :schedule, point}` for each
  point of each lane-1 step. For a model with a spec that has
  alternatives: two integers per point `n` of the step's leaves, numbered
  from 1 across its leaves in run order, the lane-2 slot under
  `{{1, slot}, :schedule, {n, 0}}` and the offset under
  `{{1, slot}, :schedule, {n, 1}}`. Both forms load in format version 4.
  The first form is the one PropertyDamage wrote for every two-lane
  journal before each leaf had its own points; rebuilding a plan of a model with
  alternatives from a journal that holds it raises `ArgumentError`, since
  its positions name whole steps.

  A step whose spec has alternatives records the pick of each node under
  `{node, :path}`, and the shared values of the picked sequence under
  `{node, :path, name}`, where `node` is the step's key or the key of an
  entry below it (see `PropertyDamage.Next.Step`); an entry's fields and
  assigns sit under `{node, :command, field}` and `{node, :assigns, key}`,
  as a step's do. A pick is an ordinary member entry whose value is the
  index of the alternative picked, counted from 0, drawn among the offered
  alternatives with each repeated as many times as its weight, so lowering
  it moves toward the first alternative. Format version 4 saves and loads
  these entries. A plain value of a command's generator map draws nothing
  and has no entry.

  A journal can be loaded in a VM other than the one that saved it, such as
  a later `mix test` or `mix run`. The binary names atoms:
  PropertyDamage's own module and field names, and the model's command
  modules, event modules and field names. Loading never creates an atom,
  so a binary from elsewhere cannot fill the atom table, and every atom
  the journal names must already exist. `from_binary/2` loads
  PropertyDamage's own modules first, and with the `:model` option it
  also loads the model and the modules it names, which creates the
  model's atoms. Pass `:model` whenever the journal comes from another VM.
  """

  alias PropertyDamage.Mint
  alias PropertyDamage.Next.Engine.Dependent
  alias PropertyDamage.Next.{Gen, Journal.Atoms, Model, Placeholder, StepSpec}

  @enforce_keys [:seed]
  defstruct seed: nil, max_steps: nil, entries: %{}, fingerprint: nil, lanes: nil

  @typedoc "The lanes a journal recorded: `nil` for one lane."
  @type lanes ::
          %{count: 2, steps: non_neg_integer(), yields: non_neg_integer()} | nil

  @type t :: %__MODULE__{
          seed: integer(),
          max_steps: non_neg_integer() | nil,
          entries: %{term() => tuple() | pos_integer()},
          fingerprint: binary() | nil,
          lanes: lanes()
        }

  @format :property_damage_next_journal
  @version 4
  @own_modules [Gen, Dependent, Placeholder, Mint, Range]
  @entry_atoms [
    :pick,
    :command,
    :assigns,
    :integer,
    :member,
    :stream_data,
    :empty,
    :source,
    :schedule,
    :lanes,
    :count,
    :steps,
    :yields,
    :path,
    :outcome
  ]

  @doc """
  Saves `journal` as a binary that `from_binary/2` loads, so that a
  failing plan can be kept in a file and replayed later. Equal journals
  give equal bytes in every VM.

      File.write!("withdraw.journal", PropertyDamage.Next.Journal.to_binary(failure.journal))
  """
  @spec to_binary(t()) :: binary()
  def to_binary(%__MODULE__{} = journal) do
    content = Map.take(journal, [:seed, :max_steps, :entries, :fingerprint])

    # A one-lane journal leaves the field out, so it saves the four fields
    # it saved before lanes existed.
    content = if journal.lanes, do: Map.put(content, :lanes, journal.lanes), else: content
    # `:deterministic` writes map keys in term order, so equal journals give
    # equal bytes in every VM, not in the order this VM created the atoms.
    :erlang.term_to_binary({@format, @version, content}, [:deterministic])
  end

  @doc """
  Loads a journal saved by `to_binary/1`, so that `PropertyDamage.Next.plan/3`
  or `PropertyDamage.Next.replay/2` can rebuild its plan.

      journal =
        "withdraw.journal"
        |> File.read!()
        |> PropertyDamage.Next.Journal.from_binary(model: Wallet.Model)

  Loading creates no atom, so every atom the journal names must exist in
  this VM. PropertyDamage's own modules are loaded first, so a journal
  that names only PropertyDamage's atoms and atoms this VM already knows
  always loads. Options:

    * `:model` - the model the journal was recorded on. Before decoding,
      the model module, each spec's command module, the simulator, the
      command-sequence projection and the check projections are loaded,
      which creates the atoms they name (event modules, field names). Pass
      it whenever the journal was saved in another VM.

  Raises `ArgumentError` for a binary that names an atom this VM does not
  know (the message names the atom and says to pass `:model`), for a
  binary that is not a saved journal, and for one saved in another format
  version.
  """
  @spec from_binary(binary(), keyword()) :: t()
  def from_binary(binary, opts \\ []) when is_binary(binary) and is_list(opts) do
    model = opts |> Keyword.validate!([:model]) |> Keyword.get(:model)
    load_own_modules()
    if model, do: load_model!(model)
    binary |> decode(model) |> journal!()
  end

  @doc """
  Returns the seed of one key: a function of the journal's seed and the
  key alone, so an entry under one key never changes what another key
  draws. An engine draws each key from this seed.

      PropertyDamage.Next.Journal.key_seed(42, {{0, 1}, :command, :amount})
      #=> a non-negative integer, the same in every VM
  """
  @spec key_seed(integer(), term()) :: non_neg_integer()
  def key_seed(seed, key), do: :erlang.phash2({seed, key}, 4_294_967_296)

  @doc """
  Returns the fingerprint of a spec list whose ids are set, so that a
  rebuild can refuse a journal recorded on another spec list. See the
  module documentation for what the fingerprint covers.

      Wallet.Model
      |> PropertyDamage.Next.Model.specs!()
      |> PropertyDamage.Next.Journal.fingerprint()
      #=> a lowercase hex SHA-256 string, 64 characters long
  """
  @spec fingerprint([StepSpec.t()]) :: binary()
  def fingerprint(specs) when is_list(specs) do
    specs
    |> Enum.map(&describe/1)
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  # A spec with none of the newer parts describes as it did before they
  # existed, so a journal saved on such a model keeps its fingerprint. The
  # two empty lists stand where the keys of the removed command options and
  # of the removed command changes were, and keep that shape.
  defp describe(%StepSpec{} = spec, extra \\ []) do
    base =
      {spec.command, spec.id, spec.weight, [], [], spec.assigns |> Map.keys() |> Enum.sort()}

    case describe_parts(spec) ++ extra do
      [] -> base
      parts -> Tuple.insert_at(base, tuple_size(base), parts)
    end
  end

  defp describe_parts(%StepSpec{} = spec) do
    [
      fields: values_shape(spec.fields),
      as: spec.as,
      assign_funs: length(spec.assign_funs),
      parent_entry: spec.parent_entry,
      pending: Enum.map(spec.pending, fn {_fun, mode, role} -> {mode, role} end),
      alternatives: Enum.map(spec.alternatives, &describe_alternative/1)
    ]
    # Only nil means an entry has no name: false and 0 are names.
    |> Enum.reject(fn
      {:as, name} -> name == nil
      {_part, value} -> value in [nil, false, 0, []]
    end)
  end

  defp describe_alternative(%StepSpec.Alternative{entries: :parent} = alternative),
    do: {:parent, alternative.weight, alternative.when != nil, values_shape(alternative.shared)}

  defp describe_alternative(%StepSpec.Alternative{entries: entries} = alternative) do
    {Enum.map(entries, &describe_entry/1), alternative.weight, alternative.when != nil,
     values_shape(alternative.shared)}
  end

  # An entry with a gate adds that to its description, as an alternative's
  # `when:` does; one without describes as it did before entries had gates.
  # A `parent()` entry has no gate of its own (see the generation of a
  # sequence), and a step's own `when:` is not described.
  defp describe_entry(%StepSpec{when: gate, parent_entry: false} = entry) when gate != nil,
    do: describe(entry, gated: true)

  defp describe_entry(%StepSpec{} = entry), do: describe(entry)

  defp values_shape(nil), do: nil
  defp values_shape(%{} = map), do: {:map, map |> Map.keys() |> Enum.sort()}
  defp values_shape(fun) when is_function(fun), do: :function

  # Modules load on first use, so in a fresh VM even PropertyDamage's own atoms may not
  # exist yet. Loading the modules whose terms entries hold creates the atoms
  # of those terms. The atoms of entry keys and tags are named here instead,
  # since the modules that write them call this one: this module's literals
  # are created when it loads, and returning them keeps them in its code.
  defp load_own_modules do
    Enum.each(@own_modules, &Code.ensure_loaded/1)
    @entry_atoms
  end

  # Loading a module creates the atoms it names as literals, so loading the
  # model and every module it names creates the atoms of its journals.
  defp load_model!(model) when is_atom(model) and model not in [true, false] do
    Code.ensure_loaded!(model)

    commands = model |> Model.specs!() |> Enum.map(& &1.command)

    named =
      Enum.flat_map(
        [:simulator, :command_sequence_projection, :check_projections],
        &named(model, &1)
      )

    for module <- commands ++ named, is_atom(module), do: Code.ensure_loaded(module)
  end

  defp load_model!(other) do
    raise ArgumentError, "the :model option is a module, got: #{inspect(other)}"
  end

  defp named(model, callback) do
    if function_exported?(model, callback, 0),
      do: List.wrap(apply(model, callback, [])),
      else: []
  end

  # A saved journal names only atoms that exist once its model is loaded, so
  # decoding refuses to create any: a binary from elsewhere cannot fill the
  # atom table.
  defp decode(binary, model) do
    :erlang.binary_to_term(binary, [:safe])
  rescue
    ArgumentError -> undecodable!(binary, model)
  end

  # `:safe` refuses an unknown atom and a binary that is not a term alike.
  # A binary that scans as a whole journal term naming unknown atoms is the
  # first case; anything else is not a journal.
  defp undecodable!(binary, model) do
    case Atoms.unknown(binary, @format) do
      {:ok, [_ | _] = names} -> unknown_atoms!(names, model)
      _ -> not_a_journal!()
    end
  end

  defp unknown_atoms!(names, model) do
    shown = names |> Enum.take(5) |> Enum.map_join(", ", &show_atom/1)
    more = if length(names) > 5, do: " and #{length(names) - 5} more", else: ""

    hint =
      if model,
        do:
          "even after loading #{inspect(model)} and the modules it names; " <>
            "the journal may have been recorded on another model",
        else: "pass the journal's model as `model:`, or load the model's modules, first"

    raise ArgumentError,
          "the journal refers to atoms not yet loaded in this VM: #{shown}#{more}; #{hint}"
  end

  defp show_atom("Elixir." <> module), do: module
  defp show_atom(name), do: ":" <> name

  defp journal!(
         {@format, @version,
          %{seed: seed, max_steps: max_steps, entries: entries, fingerprint: fingerprint} =
            content}
       )
       when is_integer(seed) and is_map(entries) and
              ((is_integer(max_steps) and max_steps >= 0) or is_nil(max_steps)) and
              (is_binary(fingerprint) or is_nil(fingerprint)) do
    %__MODULE__{
      seed: seed,
      max_steps: max_steps,
      entries: entries,
      fingerprint: fingerprint,
      lanes: content |> Map.get(:lanes) |> lanes!()
    }
  end

  defp journal!({@format, version, _content}) do
    raise ArgumentError,
          "the journal was saved in format version #{inspect(version)}; " <>
            "this version of PropertyDamage loads version #{@version} only"
  end

  defp journal!(_other), do: not_a_journal!()

  defp lanes!(nil), do: nil

  defp lanes!(%{count: 2, steps: steps, yields: yields} = lanes)
       when map_size(lanes) == 3 and is_integer(steps) and steps >= 0 and is_integer(yields) and
              yields >= 0,
       do: lanes

  defp lanes!(_other), do: not_a_journal!()

  defp not_a_journal! do
    raise ArgumentError, "the binary is not a journal saved by PropertyDamage.Next.Journal"
  end
end
