# The adapter and helpers for the tests of the shrink's run and time limits:
# `shrink_default_budget_test.exs`, `shrink_time_limit_test.exs`,
# `shrink_limits_order_test.exs`, `shrink_command_integrity_test.exs` and
# `shrink_time_option_test.exs`.
#
# This file is loaded by `Code.require_file/2` from those test files, so it
# never runs as a test. The system is the refund scheme of the corpus entry
# `long_note` (`corpus/next`): a refund note over 40 characters is cut, and
# the model's check sees it. Its failing plan needs about 120 to 160 shrink
# runs, which is what every test here relies on.
#
# `ShrinkBudget.Adapter` wraps the adapter of that entry. Its config keys:
#
#   * `:bug`, `:fire_log` - as the wrapped adapter reads them
#   * `:clock` - an `Agent` holding an integer; `setup/2`, which runs once
#     per plan execution, adds `:step` to it (default 10)
#   * `:recorder` - a pid that receives `{:budget_setup}` for each `setup/2`
#   * `:log` - an `Agent` holding a list; `execute/3` appends `{:start, ref}`
#     on entry and `{:end, ref}` before it returns
#   * `:pause` - milliseconds `execute/3` sleeps after it has started

defmodule PropertyDamage.Next.Test.ShrinkBudget.Adapter do
  @moduledoc false
  @behaviour PropertyDamage.Next.Adapter

  # The entry's adapter is compiled when the entry loads, after this file.
  @wrapped Module.concat([Corpus, Next, Scheme, Noted, Adapter])

  @impl true
  def setup(config, runtime) do
    if clock = config[:clock], do: Agent.update(clock, &(&1 + Map.get(config, :step, 10)))
    if recorder = config[:recorder], do: send(recorder, {:budget_setup})
    {:ok, context} = @wrapped.setup(config, runtime)
    {:ok, Map.put(context, :budget, config)}
  end

  @impl true
  def teardown(context), do: @wrapped.teardown(context)

  @impl true
  def execute(command, assigns, %{budget: config} = context) do
    ref = make_ref()
    if log = config[:log], do: Agent.update(log, &[{:start, ref} | &1])
    if pause = config[:pause], do: Process.sleep(pause)
    answer = @wrapped.execute(command, assigns, context)
    if log = config[:log], do: Agent.update(log, &[{:end, ref} | &1])
    answer
  end
end

defmodule PropertyDamage.Next.Test.ShrinkBudget do
  @moduledoc false

  import ExUnit.Assertions

  alias PropertyDamage.Corpus.{FireLog, Loader}
  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkBudget.Adapter

  @doc "The seeds every probe of the long note scheme runs over."
  def seeds, do: Enum.to_list(1..20)

  @doc "The wrapping adapter, for a test that calls the engine itself."
  def adapter, do: Adapter

  @doc "Loads the corpus entry `long_note` and its support files."
  def entry! do
    {:ok, [entry]} = Loader.load("corpus/next", ["long_note"])
    entry
  end

  @doc """
  The options of a run of the entry on `seed` with the fault on, `log` being
  the fire log of that run. `extra` are options of `Next.run/1`; `config` is
  merged into the adapter's config.
  """
  def opts(entry, seed, log, extra \\ [], config \\ %{}) do
    [
      model: entry.model,
      adapter: Adapter,
      config: Map.merge(%{bug: entry.bug, fire_log: log}, config),
      seed: seed,
      max_steps: entry.max_commands,
      max_plans: 200
    ]
    |> Keyword.merge(extra)
  end

  @doc """
  Runs the entry on `seed`, as `opts/5` says. With `clock` (a function) the
  run is `Next.run/2` with the private clock seam. Answers the result of the
  run, or `{:raised, exception}` when it raised, so a test asserts on the
  result.
  """
  def run(entry, seed, extra \\ [], config \\ %{}, clock \\ nil) do
    {:ok, log} = FireLog.start_link()

    try do
      call(opts(entry, seed, log, extra, config), clock)
    rescue
      exception -> {:raised, exception}
    after
      FireLog.stop(log)
    end
  end

  @doc """
  Runs the entry on `seed` with an injected clock that each plan execution
  advances by `step` milliseconds (see the adapter's `:clock` key), the run
  being `Next.run/2` with that clock. Answers `{result, clock_now}`.
  """
  def run_clocked(entry, seed, extra, step \\ 10, config \\ %{}) do
    {agent, now} = clock()
    result = run(entry, seed, extra, Map.merge(%{clock: agent, step: step}, config), now)
    {result, now.()}
  end

  @doc """
  `fun.(seed)` over `seeds`, four at a time, in the order of `seeds`. Each
  call is its own run with its own system, so the answers do not depend on
  the order they finish in.
  """
  def map_seeds(seeds, fun) do
    seeds
    |> Task.async_stream(fun, max_concurrency: 4, timeout: :infinity, ordered: true)
    |> Enum.map(fn {:ok, answer} -> answer end)
  end

  defp call(opts, nil), do: Next.run(opts)

  defp call(opts, clock) do
    Code.ensure_loaded!(Next)

    assert function_exported?(Next, :run, 2),
           "PropertyDamage.Next.run/2 (the private clock seam) is not defined"

    run = Function.capture(Next, :run, 2)
    run.(opts, clock: clock)
  end

  @doc "An `Agent` clock: `{agent, fun}`, the fun answering the agent's integer."
  def clock do
    {:ok, agent} = Agent.start_link(fn -> 0 end)
    {agent, fn -> Agent.get(agent, & &1) end}
  end

  @doc "The journal of `failure` replayed on the same system."
  def replay(entry, failure) do
    {:ok, log} = FireLog.start_link()

    try do
      Next.replay(failure.journal,
        model: entry.model,
        adapter: Adapter,
        config: %{bug: entry.bug, fire_log: log},
        max_steps: entry.max_commands
      )
    after
      FireLog.stop(log)
    end
  end

  @doc "Whether `replay` failed with the reason class and step of `failure`."
  def same_failure?({:error, %Failure{} = replayed}, %Failure{} = failure),
    do: class(replayed.reason) == class(failure.reason) and replayed.step == failure.step

  def same_failure?(_other, _failure), do: false

  defp class({:check, name, _message}), do: {:check, name}
  defp class({:adapter_error, {tag, _}}) when is_atom(tag), do: {:adapter_error, tag}
  defp class({:raise, %module{}}), do: {:raise, module}
  defp class(other), do: other

  @doc "`{min, median, max}` of a non-empty list of integers."
  def spread(numbers) do
    sorted = Enum.sort(numbers)
    {List.first(sorted), Enum.at(sorted, div(length(sorted), 2)), List.last(sorted)}
  end

  @doc "The failure's `shrink_time`, read so a missing key is not a `KeyError`."
  def shrink_time(%Failure{} = failure), do: failure |> Map.from_struct() |> Map.get(:shrink_time)

  @doc "The number of started commands that did not finish, in a recorder's log."
  def cut(log) do
    {started, ended} = Enum.split_with(log, &match?({:start, _ref}, &1))
    ends = MapSet.new(ended, fn {:end, ref} -> ref end)
    Enum.count(started, fn {:start, ref} -> not MapSet.member?(ends, ref) end)
  end
end
