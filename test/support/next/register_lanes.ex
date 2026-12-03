# A register that the two lanes of a plan write and read, a service that
# can make a write yield, and helpers that script a plan's lanes.
#
# A write sets the register to its value and answers `Written`, whatever
# the register held. A read answers `ReadBack` with the value the register
# holds, and a count answers `Counted` with the number of writes so far. So
# the events of a write explain every order of the writes, while a read
# after two writes of the two lanes tells which took effect last.
#
# `PropertyDamage.Next.Test.RegisterLanes.Model` offers a write, a read and
# a count at every slot, with no `when:`, so a test sets each slot's pick in
# the journal. `CountingModel` is the same model with a simulator that
# tells the calling process of each call as `{:register_simulated, command}`.
#
# The service's config keys:
#
#   * `:yields` - a map from a command module to how many times a call of
#     it answers `{:yield, continuation}` before it answers (default `%{}`)
#   * `:effect` - the point of a write's call at which the register takes
#     its value: an integer counted from 1 (the call of `execute/3`), or
#     `:answer` (default), the point that answers. A point past the last is
#     the answer
#   * `:fault` - `:impossible_read` answers every read with a value no
#     write wrote. Without the key the service is correct
#   * `:log` - a pid that receives `{:register_setup, instance}` when an
#     execution starts and `{:register, instance, entry}` for each point of
#     a call, `entry` being `{:call, number, command}`, `{:yield, number}`,
#     `{:resume, number}` or `{:answer, number, events}`. `number` counts the
#     calls of the execution from 1

defmodule PropertyDamage.Next.Test.RegisterLanes.Written do
  @moduledoc false
  defstruct [:value]
end

defmodule PropertyDamage.Next.Test.RegisterLanes.ReadBack do
  @moduledoc false
  defstruct [:value]
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Counted do
  @moduledoc false
  defstruct [:writes]
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Write do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:value]
  def generator(_state, fields), do: Map.merge(%{value: integer(1..1_000_000_000)}, fields)
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Read do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:tag]
  def generator(_state, fields), do: Map.merge(%{tag: integer(1..1_000_000_000)}, fields)
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Count do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:tag]
  def generator(_state, fields), do: Map.merge(%{tag: integer(1..1_000_000_000)}, fields)
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Register do
  @moduledoc false
  # The register's value and the number of writes.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.RegisterLanes.Written

  @impl true
  def init, do: %{value: nil, writes: 0}

  @impl true
  def apply(state, %Written{value: value}), do: %{state | value: value, writes: state.writes + 1}
  def apply(state, _event), do: state
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Simulator do
  @moduledoc false
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.RegisterLanes.{
    Count,
    Counted,
    Read,
    ReadBack,
    Write,
    Written
  }

  @impl true
  def simulate(%Write{value: value}, _state), do: [%Written{value: value}]
  def simulate(%Read{}, state), do: [%ReadBack{value: state.value}]
  def simulate(%Count{}, state), do: [%Counted{writes: state.writes}]
end

defmodule PropertyDamage.Next.Test.RegisterLanes.CountingSimulator do
  @moduledoc false
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.RegisterLanes.Simulator

  @impl true
  def simulate(command, state) do
    send(self(), {:register_simulated, command})
    Simulator.simulate(command, state)
  end
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Model do
  @moduledoc false
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.RegisterLanes.{Count, Read, Register, Simulator, Write}

  def steps, do: StepSpec.normalize([Write, Read, Count])
  def simulator, do: Simulator
  def command_sequence_projection, do: Register
end

defmodule PropertyDamage.Next.Test.RegisterLanes.CountingModel do
  @moduledoc false
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.Test.RegisterLanes.{CountingSimulator, Model, Register}

  def steps, do: Model.steps()
  def simulator, do: CountingSimulator
  def command_sequence_projection, do: Register
end

defmodule PropertyDamage.Next.Test.RegisterLanes.Adapter do
  @moduledoc false
  # See the header of this file for the config keys.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.RegisterLanes.{
    Count,
    Counted,
    Read,
    ReadBack,
    Write,
    Written
  }

  @impossible -1

  @impl true
  def setup(config, _runtime) do
    {:ok, service} = Agent.start(fn -> %{value: nil, writes: 0, calls: 0} end)
    instance = make_ref()
    log = Map.get(config, :log)
    if is_pid(log), do: send(log, {:register_setup, instance})

    {:ok,
     %{
       service: service,
       instance: instance,
       log: log,
       yields: Map.get(config, :yields, %{}),
       effect: Map.get(config, :effect, :answer),
       fault: Map.get(config, :fault)
     }}
  end

  @impl true
  def teardown(%{service: service}) do
    if Process.alive?(service), do: Agent.stop(service)
    :ok
  end

  @impl true
  def execute(command, _assigns, context) do
    number = Agent.get_and_update(context.service, &{&1.calls + 1, %{&1 | calls: &1.calls + 1}})
    log(context, {:call, number, command})
    left = Map.get(context.yields, command.__struct__, 0)
    point(command, number, 1, left, context)
  end

  # Point `at` of call `number`, with `left` yields still to come.
  defp point(command, number, at, 0, context) do
    act(command, at, true, context)
    events = answer(command, context)
    log(context, {:answer, number, events})
    {:ok, events}
  end

  defp point(command, number, at, left, context) do
    act(command, at, false, context)
    log(context, {:yield, number})

    {:yield,
     fn ->
       log(context, {:resume, number})
       point(command, number, at + 1, left - 1, context)
     end}
  end

  # A write takes effect at the point its config names, or at its answer.
  defp act(%Write{value: value}, at, last?, context) do
    if at == context.effect or (last? and (context.effect == :answer or context.effect > at)),
      do: Agent.update(context.service, &%{&1 | value: value, writes: &1.writes + 1})
  end

  defp act(_command, _at, _last?, _context), do: :ok

  defp answer(%Write{value: value}, _context), do: [%Written{value: value}]

  defp answer(%Read{}, %{fault: :impossible_read}), do: [%ReadBack{value: @impossible}]

  defp answer(%Read{}, context),
    do: [%ReadBack{value: Agent.get(context.service, & &1.value)}]

  defp answer(%Count{}, context),
    do: [%Counted{writes: Agent.get(context.service, & &1.writes)}]

  defp log(%{log: pid, instance: instance}, entry) when is_pid(pid),
    do: send(pid, {:register, instance, entry})

  defp log(_context, _entry), do: :ok
end

defmodule PropertyDamage.Next.Test.RegisterLanes do
  @moduledoc false
  # Scripts the lanes of a register plan and reads the service's logs.

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Model, as: ModelSpecs

  @doc """
  The plan of `model` drawn from `seed` with `opts`, then with each lane's
  slots picked as `lanes` says (a map from lane to a list of command
  modules, one per slot from slot 1; a slot past the list is empty), and
  each lane-1 step's schedule entries set to the values `schedule` gives
  (a map from lane-1 slot to one value per point).
  """
  def script(model, seed, opts, lanes, schedule) do
    drawn = Next.plan(model, seed, opts)
    specs = ModelSpecs.specs!(model)
    lane_steps = Keyword.fetch!(opts, :lane_steps)

    picks =
      for lane <- [1, 2], slot <- 1..lane_steps, into: %{} do
        entry =
          case Enum.at(Map.fetch!(lanes, lane), slot - 1) do
            nil ->
              {:empty}

            module ->
              spec = Enum.find(specs, &(&1.command == module))
              {:pick, spec.id, module}
          end

        {{{lane, slot}, :pick}, entry}
      end

    picked = Next.plan(model, %{drawn.journal | entries: Map.merge(drawn.journal.entries, picks)})

    entries =
      for {slot, values} <- schedule,
          {value, point} <- Enum.with_index(values, 1),
          reduce: picked.journal.entries do
        entries ->
          key = {{1, slot}, :schedule, point}
          {:integer, _stored, range} = Map.fetch!(entries, key)
          Map.put(entries, key, {:integer, value, range})
      end

    Next.plan(model, %{picked.journal | entries: entries})
  end

  @doc """
  The executions the service logged to the calling process, oldest first,
  each as the list of its entries in order. Reads and removes those
  messages from the mailbox.
  """
  def executions, do: executions([], %{})

  defp executions(order, logs) do
    receive do
      {:register_setup, instance} ->
        executions([instance | order], Map.put(logs, instance, []))

      {:register, instance, entry} ->
        executions(order, Map.update!(logs, instance, &[entry | &1]))
    after
      0 -> order |> Enum.reverse() |> Enum.map(&Enum.reverse(Map.fetch!(logs, &1)))
    end
  end

  @doc """
  The pairs of calls in `log` that overlap, each as `{command, command}`:
  one call started before the other answered, and answered after the other
  started.
  """
  def overlaps(log) do
    indexed = Enum.with_index(log)

    started =
      for {{:call, number, command}, at} <- indexed, into: %{}, do: {number, {at, command}}

    answered = for {{:answer, number, _events}, at} <- indexed, into: %{}, do: {number, at}

    spans =
      for {number, {start, command}} <- started,
          do: {number, start, Map.get(answered, number, length(log)), command}

    for {a, start_a, end_a, command_a} <- spans,
        {b, start_b, end_b, command_b} <- spans,
        a < b,
        start_a < end_b and start_b < end_a,
        do: {command_a, command_b}
  end

  @doc "The events each call of `log` answered, in the order the calls answered."
  def answers(log), do: for({:answer, _number, events} <- log, do: events)

  @doc "Takes and counts the `{:register_simulated, command}` messages in the mailbox."
  def simulated, do: simulated(0)

  defp simulated(count) do
    receive do
      {:register_simulated, _command} -> simulated(count + 1)
    after
      0 -> count
    end
  end
end
