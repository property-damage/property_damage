defmodule PropertyDamage.Next.Generation do
  @moduledoc false
  # Builds a plan from a model and a journal, slot by slot, carrying the
  # predicted state.
  #
  # At each slot it keeps the specs whose `when:` holds on the predicted
  # state and picks one: the stored pick if the journal has one and that
  # spec is still offered, a weighted draw from the key's seed if the
  # journal has none. A stored pick no longer offered withdraws the slot:
  # no step, and generation goes on; the slot's entries stay in the rebuilt
  # journal. An empty pick, `{:empty}`, yields no step and draws nothing
  # for its slot; it is written back and withdraws nothing. The picked spec's command fields and
  # assigns are drawn through the engine, each under its own key; then the
  # simulator predicts the command's events and the command-sequence
  # projection folds them into the state the next slot reads.
  #
  # A spec with alternatives is a node: after its own draws, it picks one
  # offered alternative by weight, an engine draw under `{node, :path}`,
  # draws the sequence's shared values under `{node, :path, name}` in name
  # order, and runs each entry in order as a node of its own, keyed
  # `{node, position}`, depth first. A node that picks parent(), and an
  # entry with no alternatives, is a leaf: it is simulated and folded right
  # away, under its own key, so a later entry reads the state after it. A
  # parent() entry sends its node's drawn command and draws nothing. Each
  # leaf carries the assigns of the nodes above it, merged from the step
  # down. An entry whose `when:` does not hold is withheld: it is neither
  # resolved nor drawn, sent or predicted, and the entries after it keep
  # their positions. An entry is resolved (`StepSpec.resolve/1`) before it is
  # drawn, one level at a time, and an expansion deeper than 32 levels below
  # the step raises.
  #
  # Keys: the step is `{lane, slot}`, with lane 0 for a one-lane plan and
  # slots counted from 1. A draw is `{step, :pick}`,
  # `{node, :command, field}`, `{node, :assigns, key}`, `{node, :path}` or
  # `{node, :path, name}`, where a node is the step or an entry below it.
  #
  # The command module's generator gets the fields the spec writes as they
  # are, and a plain value in the map it returns is used as it is, with no
  # draw and no entry.
  #
  # With two lanes, the prefix is lane 0's `max_steps` slots, built as a
  # one-lane plan is. Lane 1 and lane 2 then have `lane_steps` slots each,
  # and each lane starts from the predicted state after the prefix: a lane
  # folds only its own steps' events, so a `when:` in a lane holds when that
  # lane runs alone after the prefix. Once both lanes are built, and only if
  # each holds a step, the schedule is drawn. Its kind depends on the model.
  # For a model without alternatives, each lane-1 step in slot order draws
  # one integer per point, `{{1, slot}, :schedule, point}` for points 1 to
  # `yields + 1`, each naming a lane-2 position from 0 to
  # `lane_steps * (yields + 1)`. For a model with a spec that has
  # alternatives, every leaf has `yields + 1` points, a step without leaves
  # being one leaf, and each lane-1 step in slot order draws two values per
  # point `n` of its leaves, numbered from 1 in run order:
  # `{{1, slot}, :schedule, {n, 0}}`, the lane-2 slot `i` up to
  # `lane_steps`, then `{{1, slot}, :schedule, {n, 1}}`, the offset among
  # the points of the lane-2 step in slot `i + 1`, 0 when that slot is
  # empty or `i` is `lane_steps`. A yield point's position, and the first
  # leaf's first point, draw from `{0, 0}`; the first point of each later
  # leaf draws at or after the first point of the leaf before it: `i` from
  # that point's slot, and the offset from that point's offset when `i` is
  # the same slot, from 0 otherwise. Once a lane-2 leaf took another listed
  # outcome, an offset stored past the last point of a lane-2 step from its
  # slot on, in the slot stored with it, is kept as stored, so the plan
  # rebuilt after that outcome keeps the schedule as run. The entries hang
  # on the step's key, so a
  # pick lowered to `parent()` or a lift keeps them. Rebuilding such a
  # model's plan from a journal that holds an integer entry of a whole step
  # raises. Drawing the schedule last leaves every key of the prefix and of
  # the lanes drawn as it would be without one.
  #
  # After the schedule, the lane leaves are predicted again in the order
  # they complete when no leaf yields (`Schedule.order/4`, which shares its
  # rule with execution), from the predicted state after the prefix. Those
  # predictions, their placeholders and listed outcomes, replace the
  # lane-alone ones under the same keys; nothing is drawn and no gate is
  # asked again, so the commands and the entries sent stay as each lane
  # drew them. A lane leaf whose command or assigns name a value that its
  # lane's creating leaf does not create in that order is skipped
  # (`Skip.skipped?/2`, which execution decides with too): it has no
  # prediction and leaves the state as it is, and a leaf that names a
  # value of a skipped leaf is skipped the same way.
  #
  # A generator that a from/2 function, a fields: function or an assigns:
  # function returns, when it is not a PropertyDamage description, reaches the engine
  # wrapped with its site. For a fields: function, that holds where the
  # command's generator map still holds the generator for its field.
  # Unless the engine says it fits such a value, the site goes on the plan's
  # kept list, or, in raise mode, generation raises at its first draw.
  #
  # A mint marker is stamped at its first draw with the step and the
  # location of its key, and a stamped marker keeps its stamp: a marker the
  # model reads back from its predicted state names the step that drew it,
  # so execution gives it the same value there.
  #
  # A simulator may return `outcomes/1` for a command, listing several
  # outcomes, each a list of events. The leaf assumes the outcome the journal
  # records under `{leaf, :outcome}`, a positive integer counted from 1 in
  # the listed order, and the first when it records none; only an index
  # above 1 is written back. A recorded index outside the outcomes listed
  # now raises `ModelChangedError`, except in a rebuild and for a lane leaf
  # (see `assumed/4`). The assumed outcome is the leaf's prediction, so the
  # state, a later entry's
  # `predicted` scope, its gates and the later draws all follow it; the
  # plan's `outcomes` holds every listed outcome, for execution to compare
  # the real events with the others. Each outcome is checked where
  # `simulate/2` returns it. In a plan with two lanes, a lane leaf assumes
  # the same recorded outcome in the lane-alone draws and in the prediction
  # in order.

  alias PropertyDamage.External
  alias PropertyDamage.Mint
  alias PropertyDamage.Next.Engine.Dependent

  alias PropertyDamage.Next.{
    DependentStreamDataError,
    From,
    Gen,
    GeneratorCheck,
    Journal,
    ModelChangedError,
    Outcomes,
    Placeholder,
    Plan,
    Schedule,
    Scope,
    Skip,
    Step,
    StepSpec
  }

  @prefix 0

  @doc "Builds the plan of `specs` from `journal`."
  @spec build(module(), [StepSpec.t()], Journal.t(), keyword()) :: Plan.t()
  def build(model, specs, journal, opts), do: model |> trace(specs, journal, opts) |> elem(0)

  @doc """
  Builds the plan of `specs` from `journal`, and lists the keys of its
  field and assign draws in the order they were drawn.
  """
  @spec trace(module(), [StepSpec.t()], Journal.t(), keyword()) :: {Plan.t(), [term()]}
  def trace(model, specs, %Journal{} = journal, opts) do
    projection = model.command_sequence_projection()

    acc = %{
      model: model,
      specs: specs,
      engine: Keyword.fetch!(opts, :engine),
      simulator: model.simulator(),
      projection: projection,
      journal: journal,
      state: projection.init(),
      entries: %{},
      steps: [],
      withdrawn: [],
      drawn: [],
      mode: Keyword.get(opts, :dependent_stream_data, :warn),
      stale_outcomes: Keyword.get(opts, :stale_outcomes, :raise),
      kept: [],
      eligible: MapSet.new(),
      predicted: %{},
      nullable: MapSet.new(),
      outcomes: %{}
    }

    max_steps = Keyword.fetch!(opts, :max_steps)
    acc = Enum.reduce(1..max_steps//1, acc, &slot(@prefix, &1, &2))
    {acc, schedule, lanes} = lanes(acc, opts)

    plan = %Plan{
      steps: Enum.reverse(acc.steps),
      journal: %{journal | entries: acc.entries, max_steps: max_steps, lanes: lanes},
      withdrawn: Enum.reverse(acc.withdrawn),
      kept: Enum.reverse(acc.kept),
      eligible: acc.eligible |> MapSet.to_list() |> Enum.sort(),
      schedule: schedule,
      predicted: acc.predicted,
      nullable: acc.nullable,
      outcomes: acc.outcomes
    }

    {plan, Enum.reverse(acc.drawn)}
  end

  # --- Lanes

  defp lanes(acc, opts) do
    case Keyword.get(opts, :lanes, 1) do
      1 ->
        {acc, %{}, nil}

      2 ->
        lane_steps = Keyword.fetch!(opts, :lane_steps)
        yields = Keyword.fetch!(opts, :yields)
        forked = acc.state

        acc =
          Enum.reduce([1, 2], acc, fn lane, acc ->
            Enum.reduce(1..lane_steps//1, %{acc | state: forked}, &slot(lane, &1, &2))
          end)

        {acc, schedule} =
          if leaf_schedule?(acc.specs) do
            refuse_step_entries!(acc.journal)
            leaf_schedule(acc, lane_steps, yields)
          else
            schedule(acc, lane_steps, yields)
          end

        acc = in_order(acc, forked, schedule, yields)
        {acc, schedule, %{count: 2, steps: lane_steps, yields: yields}}
    end
  end

  # Predicts the lane leaves again, in the order they complete when no leaf
  # yields (`Schedule.order/4`, the rule execution runs the lanes by), from
  # `start`, the predicted state after the prefix. Each prediction replaces
  # the lane-alone one under the same key, its placeholders and listed
  # outcomes those of the new prediction. A leaf that names a value its
  # lane does not create in this order is skipped (`Skip.skipped?/2`, the
  # function execution decides with): it predicts nothing and leaves the
  # state as it is. Nothing is drawn and no gate is asked again. The
  # `{leaf, :outcome}` entries stay those the lane-alone prediction wrote:
  # both predictions read the same journal entry, and the lane-alone draws
  # need it.
  defp in_order(acc, start, schedule, yields) do
    lane = fn n ->
      acc.steps |> Enum.filter(&match?(%Step{key: {^n, _slot}}, &1)) |> Enum.reverse()
    end

    order = Schedule.order(lane.(1), lane.(2), schedule, yields)
    keys = Enum.map(order, & &1.leaf.key)
    lane_keys = MapSet.new(keys)

    acc = %{
      acc
      | state: start,
        nullable: MapSet.reject(acc.nullable, &MapSet.member?(lane_keys, &1.step)),
        predicted: Map.drop(acc.predicted, keys),
        outcomes: Map.drop(acc.outcomes, keys)
    }

    Enum.reduce(order, acc, fn %{leaf: leaf}, acc ->
      if Skip.skipped?(leaf, &Skip.predicted?(acc.predicted, &1)),
        do: acc,
        else: predict(leaf.command, leaf.key, acc)
    end)
  end

  @doc """
  The outcomes the model's simulator predicts for the leaf `key` sending
  `command`, after `before`, the predicted events of every leaf before it
  in one order, folded from the projection's initial state:
  `{:outcomes, listed}` when the simulator returned `outcomes/1`, else
  `{:plain, outcome}`. Each outcome is `%{events: events, nullable:
  placeholders}`, marked as a plan holds it. Execution calls this, through
  a function the caller gives, for an order of lane leaves that is not the
  plan's.
  """
  @spec predict_leaf(module(), [struct()], struct(), term()) ::
          {:outcomes, [map()]} | {:plain, map()}
  def predict_leaf(model, before, command, key) do
    projection = model.command_sequence_projection()
    state = Enum.reduce(before, projection.init(), &projection.apply(&2, &1))

    case model.simulator().simulate(command, state) do
      %Outcomes{listed: listed} ->
        {:outcomes, listed!(listed, command, key)}

      predicted ->
        plain!(predicted, command)
        {:plain, marked(predicted, key)}
    end
  end

  # The kind of schedule depends on the model, never on the plan, so no
  # edit of a journal changes it: a model with a spec that has alternatives
  # schedules each leaf.
  defp leaf_schedule?(specs), do: Enum.any?(specs, &(StepSpec.resolve(&1).alternatives != []))

  # A journal written before each leaf had its own points holds one integer
  # entry per point of a whole lane-1 step. Its positions name nothing in a
  # schedule of leaves, so it is refused rather than read.
  defp refuse_step_entries!(journal) do
    old =
      journal.entries
      |> Map.keys()
      |> Enum.sort()
      |> Enum.find(
        &match?({{1, slot}, :schedule, point} when is_integer(slot) and is_integer(point), &1)
      )

    if old do
      raise ArgumentError,
            "the journal holds #{inspect(old)}, a schedule entry of a whole lane step; " <>
              "PropertyDamage now schedules each leaf of a model whose steps have alternatives, " <>
              "so it cannot rebuild this journal. Build the plan again from its seed"
    end
  end

  # One position per point of each lane-1 step's leaves, the step's points
  # numbered from 1 across its leaves in run order: first the lane-2 slot
  # `i`, then the offset `o` among the points of the lane-2 step there.
  defp leaf_schedule(acc, lane_steps, yields) do
    lane_one =
      acc.steps |> Enum.filter(&match?(%Step{key: {1, _slot}}, &1)) |> Enum.sort_by(& &1.key)

    points =
      for %Step{key: {2, slot}} = step <- acc.steps, into: %{}, do: {slot, points(step, yields)}

    lane_two = %{points: points, kept_from: outcome_slot(acc.journal)}

    if lane_one == [] or points == %{} do
      {acc, %{}}
    else
      Enum.reduce(lane_one, {acc, %{}}, fn step, {acc, schedule} ->
        {positions, acc} = step_positions(acc, step, lane_steps, lane_two, yields)
        {acc, Map.put(schedule, step.key, positions)}
      end)
    end
  end

  # The positions of one lane-1 step's points. The first point of each leaf
  # draws at or after the first point of the leaf before it, the step's
  # first leaf from `{0, 0}`: a point positioned earlier than the points
  # before it runs right after them anyway, so this keeps every reachable
  # interleaving and makes one that splits the step more likely. A yield
  # point draws from `{0, 0}`: it runs only when its leaf yields, and a
  # range tied to its leaf would give the shrinker one more value whose
  # range moves each time an earlier value falls.
  defp step_positions(acc, step, lane_steps, lane_two, yields) do
    {positions, {acc, _start}} =
      Enum.map_reduce(1..points(step, yields), {acc, {0, 0}}, fn n, {acc, start} ->
        leaf_start? = rem(n - 1, yields + 1) == 0
        low = if leaf_start?, do: start, else: {0, 0}
        {position, acc} = position(acc, {step.key, n}, lane_steps, lane_two, low)
        {position, {acc, if(leaf_start?, do: position, else: start)}}
      end)

    {positions, acc}
  end

  # Draws a position at or after `{low_i, low_o}`: the slot `i` from
  # `low_i`, then the offset from `low_o` when `i` is `low_i` and from 0
  # otherwise. An offset ranges over the points of the lane-2 step in slot
  # `i + 1`, and is 0 for an empty slot or for `i = lane_steps`, after
  # lane 2. Once a lane-2 leaf took another listed outcome, the lane-2
  # steps from its slot on may have lost leaves since the offsets were
  # drawn (a decline withholds a later entry). An offset stored past the
  # last point of such a step, in the slot stored with it, is then kept as
  # stored rather than lowered: a point placed there runs after every point
  # of the step, as it did, so the rebuilt plan keeps the schedule as run.
  # Any other stored offset is fitted as any stored value is.
  defp position(acc, {key, n}, lane_steps, lane_two, {low_i, low_o}) do
    slot_key = {key, :schedule, {n, 0}}
    offset_key = {key, :schedule, {n, 1}}
    {i, acc} = draw(acc, slot_key, Gen.integer(low_i..lane_steps))
    offsets = if i < lane_steps, do: Map.get(lane_two.points, i + 1, 0), else: 0
    low = if i == low_i, do: low_o, else: 0

    stored =
      if lane_two.kept_from != nil and i + 1 >= lane_two.kept_from and
           stored_integer(acc.journal, slot_key) == i,
         do: stored_integer(acc.journal, offset_key) || 0,
         else: 0

    high = Enum.max([offsets - 1, low, stored])
    {o, acc} = draw(acc, offset_key, Gen.integer(low..high))
    {{i, o}, acc}
  end

  # The first lane-2 slot holding a leaf whose journal records another
  # listed outcome than the first, or nil.
  defp outcome_slot(journal) do
    slots =
      for {{leaf, :outcome}, _index} <- journal.entries,
          Skip.lane(leaf) == 2,
          {2, slot} = root(leaf),
          do: slot

    Enum.min(slots, fn -> nil end)
  end

  defp root({node, _position}) when is_tuple(node), do: root(node)
  defp root(key), do: key

  # The integer a journal stores under `key`, by either engine's entry, or
  # nil when it stores none.
  defp stored_integer(journal, key) do
    case Map.get(journal.entries, key) do
      {_kind, value, _rest} when is_integer(value) -> value
      _none -> nil
    end
  end

  # The points of a step: `yields + 1` for each of its leaves, a step
  # without leaves being one leaf.
  defp points(%Step{leaves: nil}, yields), do: yields + 1
  defp points(%Step{leaves: leaves}, yields), do: length(leaves) * (yields + 1)

  defp schedule(acc, lane_steps, yields) do
    keys = Enum.map(acc.steps, & &1.key)
    lane_one = keys |> Enum.filter(&match?({1, _slot}, &1)) |> Enum.sort()

    if lane_one == [] or not Enum.any?(keys, &match?({2, _slot}, &1)) do
      {acc, %{}}
    else
      positions = Gen.integer(0..(lane_steps * (yields + 1)))

      Enum.reduce(lane_one, {acc, %{}}, fn step, {acc, schedule} ->
        {values, acc} =
          Enum.map_reduce(1..(yields + 1), acc, fn point, acc ->
            draw(acc, {step, :schedule, point}, positions)
          end)

        {acc, Map.put(schedule, step, values)}
      end)
    end
  end

  # --- The pick

  defp slot(lane, slot, acc) do
    key = {lane, slot}
    pick_key = {key, :pick}
    offered = Enum.filter(acc.specs, &offered?(&1, acc.state))
    acc = %{acc | eligible: Enum.reduce(offered, acc.eligible, &MapSet.put(&2, &1.id))}

    case Map.fetch(acc.journal.entries, pick_key) do
      {:ok, {:empty} = entry} ->
        put_entry(acc, pick_key, entry)

      {:ok, {:pick, id, module} = entry} ->
        acc = put_entry(acc, pick_key, entry)

        case Enum.find(offered, &(&1.id == id and &1.command == module)) do
          nil -> withdraw(acc, key, module)
          spec -> step(spec, key, acc)
        end

      _none ->
        fresh_pick(offered, key, pick_key, acc)
    end
  end

  # A withdrawn slot keeps its entries, those of every level below the step
  # included, copied from the journal it was rebuilt from, so a later edit
  # that offers its command again brings the step back with the values it
  # had.
  defp withdraw(acc, key, module) do
    kept =
      Map.filter(acc.journal.entries, fn {entry_key, _entry} ->
        is_tuple(entry_key) and under?(elem(entry_key, 0), key)
      end)

    %{
      acc
      | entries: Map.merge(acc.entries, kept),
        withdrawn: [%{key: key, command: module} | acc.withdrawn]
    }
  end

  # Whether `node` is the step `key` or a node below it.
  defp under?(key, key), do: true

  defp under?({node, position}, key) when is_tuple(node) and is_integer(position),
    do: under?(node, key)

  defp under?(_node, _key), do: false

  defp fresh_pick([], _key, _pick_key, acc), do: acc

  defp fresh_pick(offered, key, pick_key, acc) do
    spec = weighted(offered, Journal.key_seed(acc.journal.seed, pick_key))
    acc |> put_entry(pick_key, {:pick, spec.id, spec.command}) |> then(&step(spec, key, &1))
  end

  defp offered?(%StepSpec{when: nil}, _state), do: true

  defp offered?(%StepSpec{when: predicate}, state),
    do: holds?(predicate, scope(state, nil, %{}, %{}))

  defp holds?(predicate, %Scope{} = scope), do: predicate.(scope) not in [false, nil]

  defp scope(state, parent, shared, predicted),
    do: %Scope{state: state, parent: parent, shared: shared, predicted: predicted}

  defp weighted(specs, seed) do
    total = specs |> Enum.map(& &1.weight) |> Enum.sum()
    {point, _state} = :rand.uniform_s(total, :rand.seed_s(:exsss, seed))

    Enum.reduce_while(specs, point, fn spec, left ->
      if left <= spec.weight, do: {:halt, spec}, else: {:cont, left - spec.weight}
    end)
  end

  # --- One step

  defp step(%StepSpec{} = spec, key, acc) do
    spec = StepSpec.resolve(spec)

    {command, assigns, acc} = draw_node(spec, key, scope(acc.state, nil, %{}, %{}), acc)

    step = %Step{key: key, spec_id: spec.id, command: command, assigns: assigns}

    case spec.alternatives do
      [] ->
        %{predict(command, key, acc) | steps: [step | acc.steps]}

      _alternatives ->
        node = %{key: key, step: key, depth: 0, command: command, assigns: assigns}
        {index, leaves, acc} = expand(spec, node, acc)
        step = %{step | path: {index, Enum.map(leaves, & &1.command)}, leaves: leaves}
        %{acc | steps: [step | acc.steps]}
    end
  end

  # The command and the assigns of one node: a step or an entry.
  defp draw_node(spec, key, scope, acc) do
    {command, acc} = draw_command(spec, key, scope, acc)
    {assigns, acc} = draw_assigns(spec, command, key, acc)
    {command, assigns, acc}
  end

  # The simulator's prediction for the leaf `key`: a plain list is one
  # outcome; an `outcomes/1` value lists several, and the leaf assumes the
  # one the journal records under `{key, :outcome}`, the first when it
  # records none. An index above 1 is written back, so the rebuilt journal
  # keeps it. For a recorded index outside the outcomes listed now, see
  # `assumed/4`.
  defp predict(command, key, acc) do
    {events, nullable, acc} =
      case acc.simulator.simulate(command, acc.state) do
        %Outcomes{listed: listed} ->
          listed = listed!(listed, command, key)
          index = assumed(acc, key, command, length(listed))
          %{events: events, nullable: nullable} = Enum.at(listed, index - 1)
          acc = if index > 1, do: put_entry(acc, {key, :outcome}, index), else: acc
          {events, nullable, %{acc | outcomes: Map.put(acc.outcomes, key, listed)}}

        predicted ->
          plain!(predicted, command)
          assumed(acc, key, command, 1)
          %{events: events, nullable: nullable} = marked(predicted, key)
          {events, nullable, acc}
      end

    state = Enum.reduce(events, acc.state, &acc.projection.apply(&2, &1))

    %{
      acc
      | state: state,
        predicted: Map.put(acc.predicted, key, events),
        nullable: MapSet.union(acc.nullable, nullable)
    }
  end

  # One outcome as a plan holds it: its events with a placeholder for each
  # external() marker, and the placeholders the system may answer nil for.
  defp marked(predicted, key) do
    events =
      predicted
      |> Enum.with_index()
      |> Enum.map(fn {event, index} -> mark_externals(event, key, index, []) end)

    nullable =
      for {event, index} <- Enum.with_index(predicted),
          path <- maybe_paths(event, []),
          into: MapSet.new(),
          do: %Placeholder{step: key, event_index: index, path: Enum.reverse(path)}

    %{events: events, nullable: nullable}
  end

  # The index of the outcome the leaf `key` assumes, among the `count` its
  # simulator lists now (1 for a plain list). A recorded index outside them
  # means the model changed since the journal was written, and a plan built
  # from a journal the caller gives raises `ModelChangedError` for a leaf
  # outside the lanes. Two cases assume the first instead, and the rebuilt
  # journal drops the entry:
  #
  #   * a rebuild with `stale_outcomes: :first`, which the shrinker and an
  #     execution's rebuild ask for: an edit of another value, or another
  #     outcome taken by an earlier leaf, can leave a later leaf with fewer
  #     outcomes than the journal recorded for it;
  #   * a lane leaf: its recorded index counts the outcomes listed in the
  #     order of the lane leaves that explained the real events, which may
  #     be neither the lane-alone order nor the order the plan predicts in,
  #     so neither listing generation makes bounds it.
  defp assumed(acc, key, command, count) do
    case Map.get(acc.journal.entries, {key, :outcome}) do
      nil -> 1
      index when is_integer(index) and index >= 1 and index <= count -> index
      recorded -> outside(acc, key, command, recorded, count)
    end
  end

  defp outside(%{stale_outcomes: :raise} = acc, key, command, recorded, count) do
    if Skip.lane(key) == @prefix do
      raise ModelChangedError,
        model: acc.model,
        leaf: key,
        command: command.__struct__,
        recorded: recorded,
        listed: count
    end

    1
  end

  defp outside(_acc, _key, _command, _recorded, _count), do: 1

  defp listed!([_ | _] = listed, command, key) do
    module = command.__struct__

    marked =
      Enum.map(listed, fn
        events when is_list(events) ->
          plain!(events, command)
          marked(events, key)

        other ->
          raise ArgumentError,
                "#{inspect(module)}: each outcome given to outcomes/1 is a list of events, " <>
                  "got: #{inspect(other)}"
      end)

    duplicate =
      marked
      |> Enum.map(& &1.events)
      |> Enum.frequencies()
      |> Enum.find(fn {_events, count} -> count > 1 end)

    if duplicate do
      raise ArgumentError,
            "#{inspect(module)}: the simulator listed the outcome #{inspect(elem(duplicate, 0))} " <>
              "more than once; each outcome given to outcomes/1 must differ from the others"
    end

    marked
  end

  defp listed!(other, command, _key) do
    raise ArgumentError,
          "#{inspect(command.__struct__)}: outcomes/1 takes a non-empty list of outcomes, " <>
            "each a list of events, got: #{inspect(other)}"
  end

  # An `outcomes/1` value counts only as the whole result of `simulate/2`.
  defp plain!(predicted, command) when is_list(predicted) do
    if Enum.any?(predicted, &is_struct(&1, Outcomes)) do
      raise ArgumentError,
            "#{inspect(command.__struct__)}: the simulator returned outcomes/1 inside a list; " <>
              "return it as the whole result of simulate/2"
    end
  end

  defp plain!(_predicted, _command), do: :ok

  # --- Levels and leaves

  @max_depth 32

  # Expands the resolved `spec` of a node whose command and own assigns are
  # drawn. `node` holds its key, the step's key, its depth below the step,
  # the drawn command and the assigns merged from the step down to it.
  # Returns the index of the pick and the node's leaves, each simulated in
  # order.
  defp expand(%StepSpec{alternatives: []}, node, acc),
    do: {nil, [leaf(node)], predict(node.command, node.key, acc)}

  defp expand(%StepSpec{alternatives: alternatives} = spec, node, acc) do
    gate = scope(acc.state, node.command, %{}, %{})

    domain =
      for {alternative, index} <- Enum.with_index(alternatives),
          alternative_offered?(alternative, gate),
          _share <- 1..alternative.weight,
          do: index

    if domain == [], do: none_offered!(spec, node)

    {index, acc} = draw(acc, {node.key, :path}, Gen.member_of(domain))
    {leaves, acc} = run_alternative(Enum.at(alternatives, index), spec, node, acc)
    {index, leaves, acc}
  end

  defp alternative_offered?(%StepSpec.Alternative{when: nil}, _gate), do: true

  defp alternative_offered?(%StepSpec.Alternative{when: predicate}, gate),
    do: holds?(predicate, gate)

  defp leaf(node), do: %{key: node.key, command: node.command, assigns: node.assigns}

  defp run_alternative(%StepSpec.Alternative{entries: :parent}, _spec, node, acc),
    do: {[leaf(node)], predict(node.command, node.key, acc)}

  defp run_alternative(%StepSpec.Alternative{} = alternative, spec, node, acc) do
    if node.depth + 1 > @max_depth, do: too_deep!(spec, node)

    {shared, acc} = draw_shared(alternative.shared, spec, node, acc)

    {leaves, _predicted, acc} =
      alternative.entries
      |> Enum.with_index()
      |> Enum.reduce({[], %{}, acc}, fn {entry, position}, {leaves, predicted, acc} ->
        scope = scope(acc.state, node.command, shared, predicted)

        if withheld?(entry, scope) do
          {leaves, predicted, acc}
        else
          {more, acc} = run_entry(StepSpec.resolve(entry), {node.key, position}, scope, node, acc)

          predicted =
            if entry.as != nil,
              do: Map.put(predicted, entry.as, events(more, acc)),
              else: predicted

          {leaves ++ more, predicted, acc}
        end
      end)

    {leaves, acc}
  end

  # An entry whose `when:` does not hold is withheld: it is not resolved,
  # drawn, sent or predicted, and the entries after it keep their keys. A
  # `parent()` entry has no gate of its own: a `when:` it carries is that of
  # the spec it copies, which was asked at the spec's own place.
  defp withheld?(%StepSpec{parent_entry: true}, _scope), do: false
  defp withheld?(%StepSpec{when: nil}, _scope), do: false
  defp withheld?(%StepSpec{when: gate}, scope), do: not holds?(gate, scope)

  # A `parent()` entry sends the drawn command of its node and draws
  # nothing of its own; any other entry draws its command and assigns.
  defp run_entry(entry, key, scope, node, acc) do
    {command, own, acc} =
      if entry.parent_entry,
        do: {node.command, %{}, acc},
        else: draw_node(entry, key, scope, acc)

    child = %{
      node
      | key: key,
        depth: node.depth + 1,
        command: command,
        assigns: Map.merge(node.assigns, own)
    }

    {_index, leaves, acc} = expand(entry, child, acc)
    {leaves, acc}
  end

  # The events predicted for `leaves`, in order: what a later entry's
  # `when:` and `fields:` functions read of an entry named with `as:`.
  defp events(leaves, acc), do: Enum.flat_map(leaves, &Map.fetch!(acc.predicted, &1.key))

  # The values every entry of a sequence sees, drawn once under the node's
  # key in name order. A plain value is used as it is.
  defp draw_shared(nil, _spec, _node, acc), do: {%{}, acc}

  defp draw_shared(fun, spec, node, acc) when is_function(fun, 1),
    do:
      draw_shared(
        shared_map!(fun.(scope(acc.state, node.command, %{}, %{})), spec),
        spec,
        node,
        acc
      )

  defp draw_shared(%{} = values, spec, node, acc) do
    values
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce({%{}, acc}, fn {name, value}, {drawn, acc} ->
      where = "#{inspect(spec.command)}, the shared: value #{inspect(name)}"

      {value, acc} =
        case GeneratorCheck.classify!(value, where) do
          :plain -> {value, acc}
          :draw -> draw(acc, {node.key, :path, name}, value)
        end

      {Map.put(drawn, name, value), acc}
    end)
  end

  defp shared_map!(%{} = values, _spec) when not is_struct(values), do: values

  defp shared_map!(other, spec) do
    raise ArgumentError,
          "#{inspect(spec.command)}: a shared: function must return a map from name to " <>
            "value or generator, got: #{inspect(other)}"
  end

  defp none_offered!(spec, node) do
    raise ArgumentError,
          "#{inspect(spec.command)}: no alternative is offered at #{inspect(node.key)}, " <>
            "since the when: of every alternative is false for #{inspect(node.command)}; " <>
            "leave one alternative without a when:, such as parent()"
  end

  defp too_deep!(spec, node) do
    raise ArgumentError,
          "the step #{inspect(node.step)} expands #{inspect(spec.command)} more than " <>
            "#{@max_depth} levels below the step; an expansion that applies again " <>
            "needs a when: on its alternative that stops it"
  end

  # --- The command

  defp draw_command(%StepSpec{command: module} = spec, key, scope, acc) do
    # The fields the step writes, as `generator/2` receives them, and the
    # part a `fields:` function returned. What a map wrote is the same for
    # every draw, so nothing in it depends on another draw.
    {generated, computed} =
      if takes_no_fields?(module) do
        {module.generator(acc.state), %{}}
      else
        {written, computed} = StepSpec.written_fields(spec.fields, scope, module)
        {module.generator(acc.state, written), computed}
      end

    {fields, plain} =
      generated
      |> field_map!(module)
      |> check_fields!(module)

    fields = mark_computed(fields, plain, computed, spec)

    # A plain value is the field's value as it is: it draws nothing.
    {drawn, acc} =
      fields
      |> draw_order(module)
      |> Enum.reduce({%{}, acc}, fn field, {drawn, acc} ->
        value = Map.fetch!(fields, field)

        {value, acc} =
          if field in plain,
            do: {value, acc},
            else: draw_field(module, field, value, drawn, key, acc)

        {Map.put(drawn, field, value), acc}
      end)

    {struct!(module, drawn), acc}
  end

  defp takes_no_fields?(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :generator, 1)

  # A `fields:` function reads the scope, so a generator it returned may
  # depend on other draws of the step, as one a from/2 function returns
  # does. Where the generator map still holds that generator for its field,
  # the generator is wrapped with its site as `dependent/2` wraps a from/2
  # result. A from/2 is left to `draw_field/6`, which wraps what its function
  # returns.
  defp mark_computed(fields, _plain, computed, _spec) when map_size(computed) == 0, do: fields

  defp mark_computed(fields, plain, computed, %StepSpec{command: module, id: id}) do
    Map.new(fields, fn {field, value} ->
      if field not in plain and not is_struct(value, From) and
           Map.fetch(computed, field) == {:ok, value} do
        {field, dependent(value, %{site: :fields, command: module, key: field, spec: id})}
      else
        {field, value}
      end
    end)
  end

  defp field_map!(%{} = fields, _module) when not is_struct(fields), do: fields

  defp field_map!(other, module) do
    raise ArgumentError,
          "#{inspect(module)}.generator/2 must return a plain map from field name to " <>
            "generator, such as %{amount: integer(1..100)}, got: #{inspect(other)}"
  end

  defp check_fields!(fields, module) do
    struct_fields = module.__struct__() |> Map.delete(:__struct__)

    Enum.each(fields, fn {field, _value} ->
      unless is_atom(field) and Map.has_key?(struct_fields, field) do
        raise ArgumentError,
              "#{inspect(module)}: the generator map names #{inspect(field)}, " <>
                "which is not a field of the struct"
      end
    end)

    plain =
      for {field, value} <- fields,
          GeneratorCheck.classify!(value, "#{inspect(module)}, field #{inspect(field)}") ==
            :plain,
          into: MapSet.new(),
          do: field

    {fields, plain}
  end

  # Fields with no from/2 first, sorted by name so a journal replays the
  # same way on every machine; then each from/2 field once the fields it
  # names are drawn, the lowest name first among those ready.
  defp draw_order(fields, module) do
    {dependent, plain} = Enum.split_with(fields, &match?({_, %From{}}, &1))

    sources =
      Map.new(dependent, fn {field, %From{fields: names}} -> {field, List.wrap(names)} end)

    for {field, names} <- sources, name <- names, not Map.has_key?(fields, name) do
      raise ArgumentError,
            "#{inspect(module)}, field #{inspect(field)}: from/2 names #{inspect(name)}, " <>
              "which the generator map does not draw"
    end

    plain = plain |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    order_dependent(plain, sources, module)
  end

  defp order_dependent(done, sources, _module) when map_size(sources) == 0, do: done

  defp order_dependent(done, sources, module) do
    ready =
      sources
      |> Enum.filter(fn {_field, names} -> Enum.all?(names, &(&1 in done)) end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    case ready do
      [field | _] ->
        order_dependent(done ++ [field], Map.delete(sources, field), module)

      [] ->
        raise ArgumentError,
              "#{inspect(module)}: the from/2 fields #{inspect(sources |> Map.keys() |> Enum.sort())} " <>
                "depend on each other in a cycle"
    end
  end

  defp draw_field(module, field, %From{fields: names, fun: fun}, drawn, key, acc) do
    generator = names |> inputs(drawn) |> fun.() |> from_result(module, field)
    draw(acc, {key, :command, field}, generator)
  end

  defp draw_field(_module, field, generator, _drawn, key, acc),
    do: draw(acc, {key, :command, field}, generator)

  defp inputs(name, drawn) when is_atom(name), do: Map.fetch!(drawn, name)
  defp inputs(names, drawn), do: Map.take(drawn, names)

  # What a from/2 function returned, as the engine receives it (see
  # `dependent/2`).
  defp from_result(%From{}, module, field) do
    raise ArgumentError,
          "#{inspect(module)}, field #{inspect(field)}: the from/2 function returned another " <>
            "from/2. Write a chain of dependencies as separate fields."
  end

  defp from_result(value, module, field) do
    unless GeneratorCheck.accepted?(value) do
      GeneratorCheck.refuse!(
        value,
        "#{inspect(module)}, field #{inspect(field)}, the value its from/2 function returned"
      )
    end

    dependent(value, %{site: :field, command: module, key: field, spec: nil})
  end

  # A PropertyDamage description or a mint marker as it is; any other
  # generator wrapped with its site, so the engine knows it depends on
  # another value of the step.
  defp dependent(%Gen{kind: kind} = description, _site) when kind != :delegated,
    do: description

  defp dependent(%Mint{} = marker, _site), do: marker
  defp dependent(generator, site), do: %Dependent{generator: generator, site: site}

  # --- Assigns

  # The assigns: functions run first, since they need only the command; the
  # keys they return are drawn after the step's other assigns, in sorted
  # order, and win a key the step also sets as a generator.
  defp draw_assigns(%StepSpec{assigns: assigns} = spec, command, key, acc) do
    computed = computed_assigns(spec, command)
    plain = assigns |> Map.drop(Map.keys(computed)) |> Enum.sort_by(&elem(&1, 0))

    {drawn, acc} =
      Enum.reduce(plain, {%{}, acc}, fn {name, generator}, {drawn, acc} ->
        {value, acc} = draw(acc, {key, :assigns, name}, generator)
        {Map.put(drawn, name, value), acc}
      end)

    computed
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce({drawn, acc}, fn {name, generator}, {drawn, acc} ->
      site = %{site: :assign, command: spec.command, key: name, spec: spec.id}
      {value, acc} = draw(acc, {key, :assigns, name}, dependent(generator, site))
      {Map.put(drawn, name, value), acc}
    end)
  end

  defp computed_assigns(%StepSpec{assign_funs: funs, command: module}, command) do
    Enum.reduce(funs, %{}, fn fun, computed ->
      Map.merge(computed, assigns_result!(fun.(command), module))
    end)
  end

  defp assigns_result!(%{} = result, module) when not is_struct(result) do
    Enum.each(result, fn {name, generator} ->
      unless is_atom(name) and GeneratorCheck.accepted?(generator) do
        GeneratorCheck.refuse!(
          generator,
          "#{inspect(module)}, the assigns: function, assign #{inspect(name)}"
        )
      end
    end)

    result
  end

  defp assigns_result!(other, module) do
    raise ArgumentError,
          "#{inspect(module)}: an assigns: function must return a plain map from assign " <>
            "key to generator, got: #{inspect(other)}"
  end

  # --- Drawing one value

  # A marker drawn under `{step, kind, name}` is stamped with the step and
  # the path `[kind, name]`, where it sits in the step; a stamped marker,
  # read back from the predicted state, keeps the stamp it has.
  defp draw(acc, {step, kind, name}, %Mint{position: nil} = marker),
    do: {Mint.reify(marker, step, [kind, name]), acc}

  defp draw(acc, _key, %Mint{} = marker), do: {marker, acc}

  defp draw(acc, key, %Dependent{generator: generator, site: site} = dependent) do
    cond do
      fits_dependent?(acc.engine, generator) ->
        engine_draw(acc, key, dependent)

      acc.mode == :raise ->
        raise DependentStreamDataError, site: site, generator: generator

      true ->
        kept = if site in acc.kept, do: acc.kept, else: [site | acc.kept]
        engine_draw(%{acc | kept: kept}, key, dependent)
    end
  end

  defp draw(acc, key, generator), do: engine_draw(acc, key, generator)

  defp engine_draw(acc, key, generator) do
    {value, entry} = acc.engine.draw(acc.journal, key, generator, acc.journal.seed)
    {value, %{put_entry(acc, key, entry) | drawn: [key | acc.drawn]}}
  end

  # An engine says it can fit a dependent value by exporting
  # `fits_dependent?/1` and answering true; without it, it cannot.
  defp fits_dependent?(engine, generator) do
    Code.ensure_loaded?(engine) and function_exported?(engine, :fits_dependent?, 1) and
      engine.fits_dependent?(generator) == true
  end

  defp put_entry(acc, key, entry), do: %{acc | entries: Map.put(acc.entries, key, entry)}

  # --- Values the system under test creates

  # Replaces each external() marker in a predicted event with a placeholder
  # naming the step, the event's index and the field's path.
  defp mark_externals(value, key, index, path) do
    cond do
      External.external?(value) ->
        %Placeholder{step: key, event_index: index, path: Enum.reverse(path)}

      is_struct(value) ->
        value
        |> Map.from_struct()
        |> Enum.reduce(value, fn {field, inner}, acc ->
          Map.put(acc, field, mark_externals(inner, key, index, [field | path]))
        end)

      is_map(value) ->
        Map.new(value, fn {k, inner} -> {k, mark_externals(inner, key, index, [k | path])} end)

      is_list(value) ->
        mark_list(value, 0, key, index, path)

      true ->
        value
    end
  end

  defp mark_list([head | tail], position, key, index, path),
    do: [
      mark_externals(head, key, index, [position | path])
      | mark_list(tail, position + 1, key, index, path)
    ]

  defp mark_list(tail, _position, _key, _index, _path), do: tail

  # The paths, innermost key first, of the maybe_external() markers in a
  # predicted event: the placeholders generation puts there are the ones
  # the system may answer nil for. It walks the event as mark_externals/4
  # does, so the two agree on every path.
  defp maybe_paths(value, path) do
    cond do
      External.maybe_external?(value) ->
        [path]

      External.external?(value) ->
        []

      is_struct(value) ->
        value |> Map.from_struct() |> Enum.flat_map(fn {k, v} -> maybe_paths(v, [k | path]) end)

      is_map(value) ->
        Enum.flat_map(value, fn {k, v} -> maybe_paths(v, [k | path]) end)

      is_list(value) ->
        maybe_list(value, 0, path)

      true ->
        []
    end
  end

  defp maybe_list([head | tail], position, path),
    do: maybe_paths(head, [position | path]) ++ maybe_list(tail, position + 1, path)

  defp maybe_list(_tail, _position, _path), do: []
end
