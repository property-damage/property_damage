defmodule PropertyDamage.Next.Checks do
  @moduledoc false
  # The checks an execution evaluates: the `@check` functions of the model's
  # check projections and of its command-sequence projection, each projection
  # folding the real events the adapter returns. A projection named in both
  # roles is one projection: its state is folded once and its checks run
  # once per trigger.
  #
  # This engine runs five check forms. Three follow the steps: `every: N`,
  # sampled over the commands and events executed so far (a command counts
  # one, and so does each of its events, as in today's engine);
  # `every: Module`, after each command or event of that module; and
  # `every: [Module, ...]`, after each command or event of any listed module
  # (a module listed twice fires once). Two bound the execution:
  # `at: :startup` runs once on the initial states, after the adapter's setup
  # and before the first leaf, and `at: :teardown` runs once on the final
  # states, after the last leaf and before the adapter's teardown. A
  # lifecycle check receives its projection's state and the phase atom, and
  # fails as a step check does. Loading a model whose projections declare any
  # other check form raises, so no check is skipped without a word.
  #
  # Where this engine differs from today's for the lifecycle forms: it has no
  # pollers, so the teardown point is "after the last leaf", not "after the
  # pollers settle"; it runs one target, so a failed execution runs no
  # teardown check.
  #
  # A projection that declares any `@compare` is refused when the model
  # loads: a run has one target, so there is nothing to compare across
  # targets.
  #
  # After a step, every projection first folds all of the step's events; then
  # the checks the command triggers run, then those each event triggers, in
  # event order. A check fails by returning `nil` or `false`, by returning
  # `{:fail, message}`, or by raising (`PropertyDamage.fail!/2` raises); the
  # verdict is read by today's check runner.

  alias PropertyDamage.Model.Projection.Checks, as: ProjectionChecks
  alias PropertyDamage.Telemetry
  alias PropertyDamage.Verdict

  @type t :: %{
          projections: [module()],
          states: map(),
          counters: map()
        }

  @doc """
  The projections whose checks run: the check projections of `model`, then
  its command-sequence projection unless it is one of them. Raises
  `ArgumentError` unless every check they declare has a schedule this engine
  runs and none declares a `@compare`.
  """
  @spec load!(module()) :: [module()]
  def load!(model) do
    projections = model.check_projections()

    unless is_list(projections) and Enum.all?(projections, &is_atom/1) do
      raise ArgumentError,
            "#{inspect(model)}.check_projections/0 must return a list of projection " <>
              "modules, got: #{inspect(projections)}"
    end

    projections = Enum.uniq(projections ++ [model.command_sequence_projection()])
    Enum.each(projections, &supported!/1)
    projections
  end

  @doc """
  The state of a fresh execution: every projection at `init/0`.
  """
  @spec init([module()]) :: t()
  def init(projections) do
    %{
      projections: projections,
      states: Map.new(projections, &{&1, &1.init()}),
      counters: %{step: 0, command: 0, event: 0}
    }
  end

  @doc """
  Runs every `at: phase` check of every projection on the projections'
  current states, in projection order and then declaration order. Each
  check receives its projection's state and `phase`. Returns the checks with
  a firing recorded per check, or the first failing check as
  `{:check, name, message}`; a check that raises fails as one that returns
  `false` does.
  """
  @spec phase(t(), :startup | :teardown) ::
          {:ok, t()} | {:error, {:check, atom(), String.t()}}
  def phase(checks, phase) do
    checks.projections
    |> Enum.reduce_while({:ok, checks.counters}, fn projection, {:ok, counters} ->
      state = Map.fetch!(checks.states, projection)

      projection
      |> ProjectionChecks.phase_checks(phase)
      |> Enum.reduce_while({:ok, counters}, fn check, {:ok, counters} ->
        counters = ProjectionChecks.record_fire(counters, projection, check.name)

        outcome =
          Telemetry.check_span(nil, projection, check.name, fn ->
            projection
            |> apply(check.function_name, [state, phase])
            |> Verdict.check(check.name)
          end)

        case outcome do
          :ok -> {:cont, {:ok, counters}}
          {:failed, exception, _stacktrace} -> {:halt, {:error, check.name, exception}}
        end
      end)
      |> case do
        {:ok, counters} -> {:cont, {:ok, counters}}
        failure -> {:halt, failure}
      end
    end)
    |> case do
      {:ok, counters} -> {:ok, %{checks | counters: counters}}
      {:error, name, exception} -> {:error, {:check, name, Exception.message(exception)}}
    end
  end

  @doc """
  Folds one step's real events into every projection and runs the checks
  the command and its events trigger. Returns the new state, or the first
  failing check as `{:check, name, message}`.
  """
  @spec step(t(), struct(), [struct()]) :: {:ok, t()} | {:error, {:check, atom(), String.t()}}
  def step(checks, command, events) do
    states =
      Map.new(checks.states, fn {projection, state} ->
        {projection, Enum.reduce(events, state, &projection.apply(&2, &1))}
      end)

    triggers = [{:command, command} | Enum.map(events, &{:event, &1})]

    Enum.reduce_while(triggers, {:ok, %{checks | states: states}}, fn trigger, {:ok, checks} ->
      case trigger(checks, trigger) do
        {:ok, checks} -> {:cont, {:ok, checks}}
        {:error, _reason} = failure -> {:halt, failure}
      end
    end)
  end

  defp trigger(checks, {type, %module{} = term}) do
    counters =
      Enum.reduce([:step, type, module], checks.counters, fn key, acc ->
        Map.update(acc, key, 1, &(&1 + 1))
      end)

    step_ctx = %{step_type: type, module: module, command_or_event: term}

    checks.projections
    |> Enum.reduce_while({:ok, counters}, fn projection, {:ok, counters} ->
      state = Map.fetch!(checks.states, projection)

      case ProjectionChecks.step_checks(projection, state, step_ctx, counters) do
        {:ok, counters} ->
          {:cont, {:ok, counters}}

        {:error, name, {exception, _stacktrace}, _counters} ->
          {:halt, {:error, {:check, name, Exception.message(exception)}}}
      end
    end)
    |> case do
      {:ok, counters} -> {:ok, %{checks | counters: counters}}
      failure -> failure
    end
  end

  # --- The schedules this engine runs

  defp supported!(projection) do
    for check <- ProjectionChecks.list(projection) do
      case supported(check) do
        :ok ->
          :ok

        {:error, :empty} ->
          raise ArgumentError,
                "#{inspect(projection)}.#{check.function_name}/2 declares @check every: [], " <>
                  "which lists no module, so the check would never run"

        {:error, {:not_a_module, modules, value}} ->
          raise ArgumentError,
                "#{inspect(projection)}.#{check.function_name}/2 declares " <>
                  "@check every: #{inspect(modules)}, which lists #{inspect(value)}, not a module"

        {:error, :unsupported} ->
          raise ArgumentError,
                "#{inspect(projection)}.#{check.function_name}/2 declares #{describe(check)}, " <>
                  "which is not supported by this engine yet: it runs @check every: N, " <>
                  "@check every: CommandModule, @check every: [CommandModule, ...], " <>
                  "@check at: :startup and @check at: :teardown only"
      end
    end

    for %{name: name} <- compares(projection) do
      raise ArgumentError,
            "#{inspect(projection)}.#{name}/2 declares @compare, which is not supported " <>
              "by this engine: a run has one target, so there is nothing to compare"
    end

    :ok
  end

  defp compares(projection) do
    if Code.ensure_loaded?(projection) and function_exported?(projection, :__compares__, 0),
      do: projection.__compares__(),
      else: []
  end

  defp supported(%{type: :synchronous, trigger: %{type: :every_step}}), do: :ok
  defp supported(%{type: :synchronous, trigger: %{type: :every_n, target: :step}}), do: :ok

  defp supported(%{type: :synchronous, trigger: %{type: :at, phase: phase}})
       when phase in [:startup, :teardown],
       do: :ok

  defp supported(%{type: :synchronous, trigger: %{type: :modules, modules: []}}),
    do: {:error, :empty}

  defp supported(%{type: :synchronous, trigger: %{type: :modules, modules: modules}})
       when is_list(modules) do
    case Enum.find(modules, &(not module?(&1))) do
      nil -> :ok
      value -> {:error, {:not_a_module, modules, value}}
    end
  end

  defp supported(_check), do: {:error, :unsupported}

  defp module?(value),
    do: is_atom(value) and String.starts_with?(Atom.to_string(value), "Elixir.")

  defp describe(%{type: :polling}), do: "an @eventually check"
  defp describe(%{trigger: %{type: :at, phase: phase}}), do: "@check at: #{inspect(phase)}"
  defp describe(%{trigger: trigger}), do: "a @check with the schedule #{inspect(trigger)}"
end
