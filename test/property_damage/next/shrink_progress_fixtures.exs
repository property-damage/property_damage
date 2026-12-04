# The system, model and helpers for the tests that a shrink always ends:
# `shrink_always_returns_test.exs`, `shrink_build_bound_test.exs`,
# `shrink_unchanged_without_outcomes_test.exs` and `shrink_search_unit_test.exs`.
#
# This file is loaded by `Code.require_file/2` from those test files, so it
# never runs as a test.
#
# The system is a job queue with leases. A job is queued, leased or done.
# `Claim` leases a queued job, `Fail` puts a leased job back in the queue
# and `Complete` finishes a leased job. Two rules of the system are unknown
# to the model:
#
#   * contention: with the config key `:contention`, every 4th claim of an
#     execution loses a race against another worker and the job stays
#     queued. The simulator of `Model` lists that answer as the second
#     outcome of a claim; the simulator of `PlainModel` does not;
#   * the fault: with the config key `:fault`, finishing a job that was
#     leased more than once fails with a stale-lease error.
#
# The failing plan is an enqueue, a claim, a fail, a claim and a complete;
# a shrink of it passes through plans where a claim slot that the shrink
# emptied is offered again with the other outcome stored for it.

defmodule PropertyDamage.Next.Test.ShrinkProgress.Events do
  @moduledoc false

  defmodule Queued do
    @moduledoc false
    defstruct [:id]
  end

  defmodule Leased do
    @moduledoc false
    defstruct [:id, :attempts]
  end

  defmodule Refused do
    @moduledoc false
    defstruct [:id]
  end

  defmodule Released do
    @moduledoc false
    defstruct [:id, :attempts]
  end

  defmodule Finished do
    @moduledoc false
    defstruct [:id]
  end
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.Commands do
  @moduledoc false

  alias PropertyDamage.Next.Test.ShrinkProgress.Board

  defmodule Enqueue do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct []
  end

  defmodule Claim do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:job]

    def generator(state, fields) do
      Map.merge(
        %{job: member_of(Board.queued(state))},
        fields
      )
    end
  end

  defmodule Fail do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:job]

    def generator(state, fields) do
      Map.merge(
        %{job: member_of(Board.leased(state))},
        fields
      )
    end
  end

  defmodule Complete do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:job]

    def generator(state, fields) do
      Map.merge(
        %{job: member_of(Board.leased(state))},
        fields
      )
    end
  end
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.Board do
  @moduledoc false
  # What the model expects: the status and the attempts of every job.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.ShrinkProgress.Events.{
    Finished,
    Leased,
    Queued,
    Released
  }

  @impl true
  def init, do: %{jobs: %{}}

  @impl true
  def apply(state, %Queued{id: id}), do: put(state, id, :queued, 0)
  def apply(state, %Leased{id: id, attempts: n}), do: put(state, id, :leased, n)
  def apply(state, %Released{id: id, attempts: n}), do: put(state, id, :queued, n)
  def apply(state, %Finished{id: id}), do: put(state, id, :done, state.jobs[id].attempts)
  def apply(state, _event), do: state

  def next_id(state), do: map_size(state.jobs) + 1
  def queued(state), do: ids(state, :queued)
  def leased(state), do: ids(state, :leased)
  def attempts(state, id), do: state.jobs[id].attempts

  defp ids(state, status), do: for({id, %{status: ^status}} <- state.jobs, do: id)

  defp put(state, id, status, attempts),
    do: %{state | jobs: Map.put(state.jobs, id, %{status: status, attempts: attempts})}
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.Simulator do
  @moduledoc false
  # A claim lists two outcomes: the lease, then the lost race.
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.ShrinkProgress.Board
  alias PropertyDamage.Next.Test.ShrinkProgress.Commands.{Claim, Complete, Enqueue, Fail}

  alias PropertyDamage.Next.Test.ShrinkProgress.Events.{
    Finished,
    Leased,
    Queued,
    Refused,
    Released
  }

  @impl true
  def simulate(%Enqueue{}, state), do: [%Queued{id: Board.next_id(state)}]

  def simulate(%Claim{job: job}, state) do
    PropertyDamage.Next.outcomes([
      [%Leased{id: job, attempts: Board.attempts(state, job) + 1}],
      [%Refused{id: job}]
    ])
  end

  def simulate(%Fail{job: job}, state),
    do: [%Released{id: job, attempts: Board.attempts(state, job)}]

  def simulate(%Complete{job: job}, _state), do: [%Finished{id: job}]
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.PlainSimulator do
  @moduledoc false
  # One answer for every command: the same predictions as `Simulator`, with
  # no listed outcomes.
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.ShrinkProgress.Board
  alias PropertyDamage.Next.Test.ShrinkProgress.Commands.{Claim, Complete, Enqueue, Fail}
  alias PropertyDamage.Next.Test.ShrinkProgress.Events.{Finished, Leased, Queued, Released}

  @impl true
  def simulate(%Enqueue{}, state), do: [%Queued{id: Board.next_id(state)}]

  def simulate(%Claim{job: job}, state),
    do: [%Leased{id: job, attempts: Board.attempts(state, job) + 1}]

  def simulate(%Fail{job: job}, state),
    do: [%Released{id: job, attempts: Board.attempts(state, job)}]

  def simulate(%Complete{job: job}, _state), do: [%Finished{id: job}]
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.Model do
  @moduledoc false
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.ShrinkProgress.Board
  alias PropertyDamage.Next.Test.ShrinkProgress.Commands.{Claim, Complete, Enqueue, Fail}

  def steps do
    StepSpec.normalize([
      Enqueue,
      {Claim, when: fn %{state: s} -> Board.queued(s) != [] end},
      {Fail, when: fn %{state: s} -> Board.leased(s) != [] end},
      {Complete, when: fn %{state: s} -> Board.leased(s) != [] end}
    ])
  end

  def simulator, do: PropertyDamage.Next.Test.ShrinkProgress.Simulator
  def command_sequence_projection, do: PropertyDamage.Next.Test.ShrinkProgress.Board
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.PlainModel do
  @moduledoc false
  # The steps of `Model`, with a simulator that lists no outcomes.
  use PropertyDamage.Next.Model

  def steps, do: PropertyDamage.Next.Test.ShrinkProgress.Model.steps()
  def simulator, do: PropertyDamage.Next.Test.ShrinkProgress.PlainSimulator
  def command_sequence_projection, do: PropertyDamage.Next.Test.ShrinkProgress.Board
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.Adapter do
  @moduledoc false
  # Starts a queue for each plan execution and sends each command to it.
  # Config keys: `:contention`, `:fault` (see the head of this file) and
  # `:clock`, an `Agent` holding an integer that `setup/2` advances by
  # `:step` (default 10) for each plan execution.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.ShrinkProgress.Commands.{Claim, Complete, Enqueue, Fail}

  alias PropertyDamage.Next.Test.ShrinkProgress.Events.{
    Finished,
    Leased,
    Queued,
    Refused,
    Released
  }

  @impl true
  def setup(config, _runtime) do
    if clock = config[:clock], do: Agent.update(clock, &(&1 + Map.get(config, :step, 10)))
    {:ok, queue} = Agent.start(fn -> %{claims: 0, jobs: %{}} end)
    {:ok, %{queue: queue, config: config}}
  end

  @impl true
  def teardown(%{queue: queue}), do: Agent.stop(queue)

  @impl true
  def execute(%Enqueue{}, _assigns, %{queue: queue}) do
    id =
      Agent.get_and_update(queue, fn s ->
        id = map_size(s.jobs) + 1
        {id, %{s | jobs: Map.put(s.jobs, id, %{status: :queued, attempts: 0})}}
      end)

    {:ok, [%Queued{id: id}]}
  end

  def execute(%Claim{job: job}, _assigns, %{queue: queue, config: config}) do
    answer =
      Agent.get_and_update(queue, fn s ->
        s = %{s | claims: s.claims + 1}
        j = s.jobs[job]

        cond do
          config[:contention] && rem(s.claims, 4) == 0 -> {:refused, s}
          j.status == :queued -> {{:leased, j.attempts + 1}, lease(s, job, j)}
          true -> {{:invalid, j.status}, s}
        end
      end)

    case answer do
      {:leased, attempts} -> {:ok, [%Leased{id: job, attempts: attempts}]}
      :refused -> {:ok, [%Refused{id: job}]}
      other -> {:error, other}
    end
  end

  def execute(%Fail{job: job}, _assigns, %{queue: queue}) do
    answer =
      Agent.get_and_update(queue, fn s ->
        j = s.jobs[job]

        if j.status == :leased,
          do: {{:released, j.attempts}, put_in(s.jobs[job], %{j | status: :queued})},
          else: {{:invalid, j.status}, s}
      end)

    case answer do
      {:released, attempts} -> {:ok, [%Released{id: job, attempts: attempts}]}
      other -> {:error, other}
    end
  end

  def execute(%Complete{job: job}, _assigns, %{queue: queue, config: config}) do
    answer =
      Agent.get_and_update(queue, fn s ->
        j = s.jobs[job]

        cond do
          j.status != :leased -> {{:invalid, j.status}, s}
          config[:fault] && j.attempts > 1 -> {{:stale_lease, job}, s}
          true -> {:finished, put_in(s.jobs[job], %{j | status: :done})}
        end
      end)

    case answer do
      :finished -> {:ok, [%Finished{id: job}]}
      other -> {:error, other}
    end
  end

  defp lease(s, job, j), do: put_in(s.jobs[job], %{j | status: :leased, attempts: j.attempts + 1})
end

defmodule PropertyDamage.Next.Test.ShrinkProgress.Helpers do
  @moduledoc false
  # The seeds, the bounded runs and the replay that the tests of this
  # fixture share. Every run of the engine is inside a `Task` that is shut
  # down when it does not answer in time, so a shrink that does not end
  # fails the test that started it and never stalls the suite.

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.ShrinkProgress, as: S

  @seeds [1, 2, 3, 5, 7, 8, 10, 13, 18, 20, 22, 25, 28, 30, 33, 36, 40, 45, 50, 53]

  @doc "The 20 seeds on which the model fails and shrinks."
  def seeds, do: @seeds

  @doc """
  Time one run may take, in milliseconds. A shrink that ends takes 34 ms or
  less on the seeds above; this is at least ten times that and the floor of
  5 seconds.
  """
  def timeout_ms, do: 5_000

  @doc "The system's config: a lost race on every 4th claim, and the fault."
  def config, do: %{contention: true, fault: true}

  @doc """
  Runs the engine on `seed` and answers `{:returned, result}`, or `:hung`
  when it did not answer in `timeout_ms/0`. Options: `:model` (default
  `S.Model`), `:config` (default `config/0`), `:extra` (options of
  `Next.run/1`) and `:clock_step`, which runs with an injected clock that
  each plan execution advances by that many milliseconds.
  """
  def run_bounded(seed, opts \\ []) do
    task = Task.async(fn -> run(seed, opts) end)

    case Task.yield(task, timeout_ms()) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> {:returned, result}
      nil -> :hung
    end
  end

  @doc "The unbounded run that `run_bounded/2` wraps."
  def run(seed, opts \\ []) do
    run_opts =
      [
        model: Keyword.get(opts, :model, S.Model),
        adapter: S.Adapter,
        config: Keyword.get(opts, :config, config()),
        seed: seed,
        max_plans: 200
      ] ++ Keyword.get(opts, :extra, [])

    case opts[:clock_step] do
      nil ->
        Next.run(run_opts)

      step ->
        {:ok, agent} = Agent.start_link(fn -> 0 end)
        config = Map.merge(run_opts[:config], %{clock: agent, step: step})

        Next.run(Keyword.put(run_opts, :config, config), clock: fn -> Agent.get(agent, & &1) end)
    end
  end

  @doc "The journal of `failure` replayed on a fresh system, as `Next.replay/2` answers."
  def replay(%Failure{} = failure, opts \\ []) do
    Next.replay(failure.journal,
      model: Keyword.get(opts, :model, S.Model),
      adapter: S.Adapter,
      config: Keyword.get(opts, :config, config())
    )
  end

  @doc "Whether `replayed` failed with the reason class and step of `failure`."
  def same_failure?({:error, %Failure{} = replayed}, %Failure{} = failure),
    do: class(replayed.reason) == class(failure.reason) and replayed.step == failure.step

  def same_failure?(_other, _failure), do: false

  defp class({:check, name, _message}), do: {:check, name}
  defp class({:adapter_error, {tag, _}}) when is_atom(tag), do: {:adapter_error, tag}
  defp class({:raise, %module{}}), do: {:raise, module}
  defp class(other), do: other

  @doc """
  A digest of the plan's steps: the first 16 hex characters of the SHA-256
  of the inspected list of `{step key, command}`. A step key is a tuple of
  integers and a command a struct of integers, so the text is the same on
  every run and on every VM.
  """
  def digest(plan) do
    plan.steps
    |> Enum.map(&{&1.key, &1.command})
    |> inspect(limit: :infinity, printable_limit: :infinity)
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end
end
