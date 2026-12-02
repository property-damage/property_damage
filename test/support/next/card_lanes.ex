# A payment service for the card payment model run in two lanes, and helpers
# that read what it was asked to do.
#
# `PropertyDamage.Next.Test.CardLanes.Adapter` answers the card payment
# commands as `PropertyDamage.Next.Test.CardPayments.Adapter` does: ids are
# counted from 1 in each execution (`"pay-1"`, `"auth-1"`, ...), so two
# executions of one plan answer the same events, and the retry assign is
# acknowledged whenever a call sets it. Its config keys:
#
#   * `:fault` - `:stale_capture` gives a payment service that refuses a
#     first capture of an authorization other than the one it minted last,
#     with `{:error, {:stale_capture, id}}`. A second capture of one
#     authorization answers `[]`, as the correct service does. Without the
#     key the service is correct
#   * `:yields` - a map from a command module to how many times a call of
#     that command answers `{:yield, continuation}` before it answers
#     (default `%{}`: no call yields). The service acts when the call
#     answers, so an authorization is minted at its last point
#   * `:log` - a pid that receives `{:card_lanes_setup, instance}` when an
#     execution starts and `{:card_lanes, instance, entry}` for each point
#     of a call, `entry` being `{:call, number, command}` for a call of
#     `execute/3`, `{:yield, number}` for each yield, `{:resume, number}`
#     for each call of a continuation and `{:answer, number, answer}` when
#     the call answers. `number` counts the calls of the
#     execution from 1, and `instance` is a reference unique to it.
#
# `PropertyDamage.Next.Test.CardLanes` reads those logs, works out which
# lane each call belongs to, and reads and writes a journal's schedule
# entries of a lane-1 step.

defmodule PropertyDamage.Next.Test.CardLanes do
  @moduledoc false

  alias PropertyDamage.Mint
  alias PropertyDamage.Next.{Placeholder, Step}

  # --- The logs

  @doc """
  The executions the adapter logged to the calling process, oldest first,
  each as the list of its entries in order. Reads and removes those
  messages from the mailbox.
  """
  def executions, do: executions([], %{})

  defp executions(order, logs) do
    receive do
      {:card_lanes_setup, instance} ->
        executions([instance | order], Map.put(logs, instance, []))

      {:card_lanes, instance, entry} ->
        executions(order, Map.update!(logs, instance, &[entry | &1]))
    after
      0 -> order |> Enum.reverse() |> Enum.map(&Enum.reverse(Map.fetch!(logs, &1)))
    end
  end

  @doc "The calls in `log`, in order, each as `{command, answer}` (`nil` when it never answered)."
  def calls(log) do
    answers = for {:answer, number, answer} <- log, into: %{}, do: {number, answer}
    for {:call, number, command} <- log, do: {command, Map.get(answers, number)}
  end

  # --- The leaves of a plan

  @doc "The leaves of `step` in run order; a step without leaves is its own one leaf."
  def leaves(%Step{leaves: nil} = step),
    do: [%{key: step.key, command: step.command, assigns: step.assigns}]

  def leaves(%Step{leaves: leaves}), do: leaves

  @doc "The steps of `plan` in lane `lane`, in slot order."
  def lane(plan, lane),
    do:
      plan.steps |> Enum.filter(&match?(%Step{key: {^lane, _slot}}, &1)) |> Enum.sort_by(& &1.key)

  @doc "The step of `plan` under `key`."
  def step(plan, key), do: Enum.find(plan.steps, &(&1.key == key))

  # --- Which lane each call belongs to

  @doc """
  Works out the step each call of `calls` belongs to, by matching the calls
  against the prefix's leaves, then against an interleaving of lane 1's
  leaves and lane 2's leaves, each lane in order. A call is a command, or
  `{command, answer}` when its answer is known. A call matches a leaf when
  it has the leaf's module and every field of the leaf that holds no
  placeholder or mint marker has the call's value. An interleaving is kept
  only when every field of a leaf that holds a placeholder has, in the
  call, the value the placeholder's leaf minted under that interleaving:
  the field at the placeholder's path in the event at its index, among the
  events the call matched to that leaf answered. A placeholder whose
  leaf's answer is unknown or holds no such field rules nothing out.

  Answers `{:ok, [{lane, step_key}]}`, one per call, when exactly one kept
  interleaving explains the calls, `:ambiguous` when more than one does,
  and `:none` when none does.
  """
  def attribute(plan, calls) do
    case attributions(plan, calls) do
      {:ok, [one]} -> {:ok, one}
      {:ok, []} -> :none
      {:ok, _many} -> :ambiguous
      :too_many -> :ambiguous
    end
  end

  @doc """
  Every kept interleaving that explains `calls`, as `attribute/2` reads
  them, up to `cap` of them before the minted values are checked:
  `{:ok, [attribution]}`, or `:too_many` past `cap`.
  """
  def attributions(plan, calls, cap \\ 10_000) do
    calls = Enum.map(calls, &call_and_answer/1)
    prefix = for step <- lane(plan, 0), leaf <- leaves(step), do: {0, step.key, leaf}
    one = for step <- lane(plan, 1), leaf <- leaves(step), do: {1, step.key, leaf}
    two = for step <- lane(plan, 2), leaf <- leaves(step), do: {2, step.key, leaf}
    {head, rest} = Enum.split(calls, length(prefix))
    prefix = Enum.take(prefix, length(head))

    if Enum.all?(Enum.zip(prefix, head), fn {{_, _, leaf}, {call, _}} ->
         matches?(leaf.command, call)
       end) do
      found = all_paths(one, two, rest, cap + 1)

      if length(found) > cap do
        :too_many
      else
        kept =
          for path <- found,
              entries = prefix ++ path,
              minted_values_agree?(entries, calls),
              do: Enum.map(entries, fn {lane, key, _leaf} -> {lane, key} end)

        {:ok, kept}
      end
    else
      {:ok, []}
    end
  end

  defp call_and_answer({%_{} = command, answer}), do: {command, answer}
  defp call_and_answer(%_{} = command), do: {command, nil}

  defp all_paths(_one, _two, [], _cap), do: [[]]

  defp all_paths(one, two, [call | calls], cap) do
    from_one = next_paths(one, call, cap, &all_paths(&1, two, calls, &2))
    from_two = next_paths(two, call, cap, &all_paths(one, &1, calls, &2))
    Enum.take(from_one ++ from_two, cap)
  end

  defp next_paths([{_lane, _key, leaf} = entry | rest], {call, _answer}, cap, more) do
    if matches?(leaf.command, call), do: Enum.map(more.(rest, cap), &[entry | &1]), else: []
  end

  defp next_paths([], _call, _cap, _more), do: []

  # Whether, with the calls matched to `entries` in order, every placeholder
  # of a leaf holds in its call the value its leaf minted.
  defp minted_values_agree?(entries, calls) do
    answers =
      for {{_lane, _key, leaf}, {_call, answer}} <- Enum.zip(entries, calls),
          into: %{},
          do: {leaf.key, answer}

    Enum.all?(Enum.zip(entries, calls), fn {{_lane, _key, leaf}, {call, _answer}} ->
      agree?(leaf.command, call, answers)
    end)
  end

  defp agree?(%Placeholder{} = placeholder, value, answers) do
    case minted(placeholder, answers) do
      {:ok, minted} -> minted == value
      :unknown -> true
    end
  end

  defp agree?(%Mint{}, _value, _answers), do: true

  defp agree?(%module{} = planned, %module{} = value, answers),
    do: agree?(Map.from_struct(planned), Map.from_struct(value), answers)

  defp agree?(%{} = planned, %{} = value, answers) when not is_struct(planned) do
    Enum.all?(planned, fn {field, inner} ->
      not Map.has_key?(value, field) or agree?(inner, Map.fetch!(value, field), answers)
    end)
  end

  defp agree?(planned, value, answers) when is_list(planned) and is_list(value) do
    length(planned) != length(value) or
      Enum.all?(Enum.zip(planned, value), fn {p, v} -> agree?(p, v, answers) end)
  end

  defp agree?(_planned, _value, _answers), do: true

  defp minted(%Placeholder{step: leaf, event_index: index, path: path}, answers) do
    with {:ok, events} when is_list(events) <- Map.get(answers, leaf),
         event when not is_nil(event) <- Enum.at(events, index),
         {:ok, value} <- dig(event, path) do
      {:ok, value}
    else
      _unknown -> :unknown
    end
  end

  defp dig(value, []), do: {:ok, value}

  defp dig(%{} = map, [field | rest]) do
    case Map.fetch(map, field) do
      {:ok, inner} -> dig(inner, rest)
      :error -> :error
    end
  end

  defp dig(list, [position | rest]) when is_list(list) and is_integer(position) do
    case Enum.fetch(list, position) do
      {:ok, inner} -> dig(inner, rest)
      :error -> :error
    end
  end

  defp dig(_value, _path), do: :error

  @doc "Whether `call`, a command sent to the adapter, is the call of the planned `leaf`."
  def matches?(%module{} = leaf, %module{} = call) do
    leaf
    |> Map.from_struct()
    |> Enum.all?(fn {field, value} -> pd_value?(value) or Map.fetch!(call, field) == value end)
  end

  def matches?(_leaf, _call), do: false

  defp pd_value?(%Placeholder{}), do: true
  defp pd_value?(%Mint{}), do: true
  defp pd_value?(%_{} = struct), do: struct |> Map.from_struct() |> pd_value?()
  defp pd_value?(map) when is_map(map), do: Enum.any?(map, fn {_k, v} -> pd_value?(v) end)
  defp pd_value?(list) when is_list(list), do: Enum.any?(list, &pd_value?/1)
  defp pd_value?(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> pd_value?()
  defp pd_value?(_value), do: false

  @doc """
  Whether, in `attribution`, some lane step with two leaves or more has a
  call of the other lane between its first call and its last.
  """
  def inside?(attribution) do
    indexed = Enum.with_index(attribution)

    indexed
    |> Enum.filter(fn {{lane, _key}, _index} -> lane in [1, 2] end)
    |> Enum.group_by(fn {owner, _index} -> owner end, fn {_owner, index} -> index end)
    |> Enum.any?(fn {{lane, _key}, indices} ->
      first = Enum.min(indices)
      last = Enum.max(indices)

      Enum.any?(indexed, fn {{other, _}, at} -> at > first and at < last and other == 3 - lane end)
    end)
  end

  @doc """
  The yields of `log` whose call is in a lane, each as `{lane, interleaved?}`:
  `interleaved?` is true when a call of the other lane comes between the
  yield and its resumption. `attribution` is the answer of `attribute/2`
  for the calls of `log`.
  """
  def yields(log, attribution) do
    lanes = log |> numbers() |> Enum.zip(attribution) |> Map.new()
    indexed = Enum.with_index(log)

    for {{:yield, number}, at} <- indexed,
        {lane, _key} = Map.fetch!(lanes, number),
        lane in [1, 2] do
      resumed =
        Enum.find_value(indexed, fn
          {{:resume, ^number}, later} when later > at -> later
          _entry -> nil
        end) || length(log)

      interleaved? =
        Enum.any?(indexed, fn
          {{:call, other, _command}, between} when between > at and between < resumed ->
            elem(Map.fetch!(lanes, other), 0) == 3 - lane

          _entry ->
            false
        end)

      {lane, interleaved?}
    end
  end

  defp numbers(log), do: for({:call, number, _command} <- log, do: number)

  @doc """
  `log` with each call named by its lane and command module, as
  `{:call | :yield | :resume, {lane, module}}`. Answers `:ambiguous` or
  `:none` when `attribute/2` does.
  """
  def trace(plan, log) do
    with {:ok, attribution} <- attribute(plan, calls(log)) do
      named =
        for {{:call, number, command}, {lane, _key}} <-
              Enum.zip(calls_with_numbers(log), attribution),
            into: %{},
            do: {number, {lane, command.__struct__}}

      for entry <- log, not match?({:answer, _number, _answer}, entry) do
        case entry do
          {:call, number, _command} -> {:call, Map.fetch!(named, number)}
          {kind, number} -> {kind, Map.fetch!(named, number)}
        end
      end
    end
  end

  defp calls_with_numbers(log), do: for({:call, _number, _command} = call <- log, do: call)

  # --- Schedule entries of a lane-1 step

  @doc """
  The points of the lane-1 step `key` of `plan`, in run order, each as
  `{key, n}`: `n` numbers the points of all the step's leaves from 1, each
  leaf having `yields + 1` points.
  """
  def points(plan, key) do
    yields = plan.journal.lanes.yields
    count = length(leaves(step(plan, key))) * (yields + 1)
    for n <- 1..count, do: {key, n}
  end

  @doc "The position `{i, o}` the journal holds for point `n` of the lane-1 step `key`."
  def position(journal, {key, n}) do
    {:integer, i, _range} = Map.fetch!(journal.entries, {key, :schedule, {n, 0}})
    {:integer, o, _range} = Map.fetch!(journal.entries, {key, :schedule, {n, 1}})
    {i, o}
  end

  @doc "The positions the journal holds for each point of the lane-1 step `key`."
  def positions(plan, journal, key), do: Enum.map(points(plan, key), &position(journal, &1))

  @doc """
  `journal` with the points of each lane-1 step in `positions` (a map of
  step key to one `{i, o}` per point, in run order) set to those positions.
  Every entry must exist and be an integer entry of PD's own engine; its
  range is kept.
  """
  def with_positions(journal, plan, positions) do
    entries =
      for {key, values} <- positions,
          {{^key, n}, {i, o}} <- Enum.zip(points(plan, key), values),
          {part, value} <- [{0, i}, {1, o}],
          reduce: journal.entries do
        entries ->
          entry_key = {key, :schedule, {n, part}}
          {:integer, _stored, range} = Map.fetch!(entries, entry_key)
          Map.put(entries, entry_key, {:integer, value, range})
      end

    %{journal | entries: entries}
  end
end

defmodule PropertyDamage.Next.Test.CardLanes.Adapter do
  @moduledoc false
  # See the header of this file for the config keys.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Runtime

  alias PropertyDamage.Next.Test.CardPayments.{
    Authorize,
    Authorized,
    Capture,
    Captured,
    Paid,
    Pay,
    Refund,
    Refunded
  }

  @impl true
  def setup(config, runtime) do
    {:ok, service} =
      Agent.start(fn ->
        %{payments: 0, authorizations: [], captured: MapSet.new(), calls: 0}
      end)

    instance = make_ref()
    log = Map.get(config, :log)
    if is_pid(log), do: send(log, {:card_lanes_setup, instance})

    {:ok,
     %{
       service: service,
       runtime: runtime,
       instance: instance,
       log: log,
       fault: Map.get(config, :fault),
       yields: Map.get(config, :yields, %{})
     }}
  end

  @impl true
  def teardown(%{service: service}) do
    if Process.alive?(service), do: Agent.stop(service)
    :ok
  end

  @impl true
  def execute(command, assigns, context) do
    if Map.get(assigns, :retry), do: Runtime.ack(context.runtime, :retry)
    number = Agent.get_and_update(context.service, &{&1.calls + 1, %{&1 | calls: &1.calls + 1}})
    log(context, {:call, number, command})
    point(command, number, Map.get(context.yields, command.__struct__, 0), context)
  end

  # The call yields `left` more times, then answers.
  defp point(command, number, 0, context) do
    answer = Agent.get_and_update(context.service, &answer(command, &1, context.fault))
    log(context, {:answer, number, answer})
    answer
  end

  defp point(command, number, left, context) do
    log(context, {:yield, number})

    {:yield,
     fn ->
       log(context, {:resume, number})
       point(command, number, left - 1, context)
     end}
  end

  defp log(%{log: pid, instance: instance}, entry) when is_pid(pid),
    do: send(pid, {:card_lanes, instance, entry})

  defp log(_context, _entry), do: :ok

  defp answer(%Pay{amount: amount}, service, _fault) do
    {id, service} = mint_payment(service)
    {{:ok, [%Paid{amount: amount, payment: id}]}, service}
  end

  defp answer(%Authorize{amount: amount}, service, _fault) do
    id = "auth-#{length(service.authorizations) + 1}"

    {{:ok, [%Authorized{amount: amount, authorization: id}]},
     %{service | authorizations: service.authorizations ++ [id]}}
  end

  defp answer(%Capture{authorization: id, amount: amount}, service, fault) do
    cond do
      MapSet.member?(service.captured, id) ->
        {{:ok, []}, service}

      fault == :stale_capture and id != List.last(service.authorizations) ->
        {{:error, {:stale_capture, id}}, service}

      true ->
        {payment, service} = mint_payment(%{service | captured: MapSet.put(service.captured, id)})

        {{:ok,
          [%Captured{authorization: id, amount: amount}, %Paid{amount: amount, payment: payment}]},
         service}
    end
  end

  defp answer(%Refund{payment: id, amount: amount}, service, _fault),
    do: {{:ok, [%Refunded{payment: id, amount: amount}]}, service}

  defp answer(other, service, _fault), do: {{:error, {:unexpected_command, other}}, service}

  defp mint_payment(service) do
    count = service.payments + 1
    {"pay-#{count}", %{service | payments: count}}
  end
end
