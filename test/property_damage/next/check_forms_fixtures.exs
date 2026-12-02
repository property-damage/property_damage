# Models, a system and projections for the tests of the check forms
# `every: [A, B]`, `at: :startup` and `at: :teardown` of the new engine.
#
# This file is loaded by `Code.require_file/2` from the test files that need
# it (and by a peer VM that replays a journal), so it never runs as a test.
#
# The system is a wallet. A credit adds to a stored total, a debit takes
# from it, a ping answers no events. Credits and debits answer an event that
# carries a reference the system mints (`external()`), so a system that
# mints a bad reference is a fault the simulator cannot see. Configuration
# keys of the adapter, all optional (see `config/1`):
#
#   * `:schema` - the version the system reports at setup (2 is the one the
#     startup check wants)
#   * `:verdict` - what the startup check returns: `:ok` (read the schema),
#     `false`, `nil`, `{:fail, message}` or `:raise`
#   * `:lose` - a credit is answered but never stored
#   * `:bad_ref` - the command module whose events carry the reference 0
#   * `:fail` - `{:error, Module}` or `{:raise, Module}`: that command fails
#   * `:decline` - an integer: a credit whose amount it divides is answered
#     with a `Rejected` event
#   * `:setup` - `:fail` makes `setup/2` answer an error
#
# Every call of the adapter and every evaluation of a check is logged to a
# named table when a test started one, in the order it happened.

defmodule PropertyDamage.Next.Test.CheckForms do
  @moduledoc false

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Test.CheckForms, as: T

  @defaults %{
    schema: 2,
    verdict: :ok,
    lose: false,
    bad_ref: nil,
    fail: nil,
    decline: nil,
    setup: :ok
  }

  @doc "The adapter configuration `overrides` describes."
  def config(overrides \\ %{}), do: Map.merge(@defaults, Map.new(overrides))

  @doc "Runs plan 1 of `seed` against the wallet, without shrinking."
  def run(model, seed, overrides \\ %{}, opts \\ []) do
    [
      model: model,
      adapter: T.Adapter,
      config: config(overrides),
      seed: seed,
      max_steps: 8,
      max_plans: 1,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  # --- The log

  @table :check_forms_log

  @doc "Starts the log in the calling process; the table goes with it."
  def start_log do
    :ets.new(@table, [:named_table, :public, :ordered_set])
    :ok
  end

  @doc "Adds `entry` to the log, when a log was started in this VM."
  def log(entry) do
    if :ets.whereis(@table) != :undefined,
      do: :ets.insert(@table, {System.unique_integer([:monotonic]), entry})

    :ok
  end

  @doc "Every entry logged so far, oldest first."
  def entries, do: @table |> :ets.tab2list() |> Enum.map(&elem(&1, 1))

  @doc "Empties the log."
  def clear_log, do: :ets.delete_all_objects(@table)

  @doc """
  The log split into executions: one list per `{:setup, _}` entry, the
  entries up to the next one.
  """
  def executions do
    entries()
    |> Enum.chunk_while(
      nil,
      fn
        {:setup, _} = entry, nil -> {:cont, [entry]}
        {:setup, _} = entry, acc -> {:cont, Enum.reverse(acc), [entry]}
        entry, nil -> {:cont, [entry], nil}
        entry, acc -> {:cont, [entry | acc]}
      end,
      fn
        nil -> {:cont, nil}
        acc -> {:cont, Enum.reverse(acc), nil}
      end
    )
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.Events do
  @moduledoc false

  defmodule Credited do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:amount, ref: external()]
  end

  defmodule Debited do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:amount, ref: external()]
  end

  defmodule Rejected do
    @moduledoc false
    defstruct [:amount]
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.Credit do
  @moduledoc false
  use PropertyDamage.Next.Command

  defstruct [:amount]

  # The lowest amount is 2.
  def generator(_state, _fields), do: %{amount: integer(2..9)}
end

defmodule PropertyDamage.Next.Test.CheckForms.Debit do
  @moduledoc false
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(state, _fields), do: %{amount: integer(1..state.balance)}
end

defmodule PropertyDamage.Next.Test.CheckForms.Ping do
  @moduledoc false
  use PropertyDamage.Next.Command

  defstruct [:n]

  def generator(_state, _fields), do: %{n: integer(1..3)}
end

defmodule PropertyDamage.Next.Test.CheckForms.Folds do
  @moduledoc false
  # The state every projection of these tests folds: the balance and the
  # references that were not above 0.
  alias PropertyDamage.Next.Test.CheckForms.Events.{Credited, Debited}

  def init, do: %{balance: 0, bad: []}

  def apply(state, %Credited{amount: amount, ref: ref}),
    do: %{state | balance: state.balance + amount, bad: bad(state.bad, ref)}

  def apply(state, %Debited{amount: amount, ref: ref}),
    do: %{state | balance: state.balance - amount, bad: bad(state.bad, ref)}

  def apply(state, _event), do: state

  defp bad(bad, ref) when is_integer(ref) and ref <= 0, do: bad ++ [ref]
  defp bad(bad, _ref), do: bad
end

defmodule PropertyDamage.Next.Test.CheckForms.Wallet do
  @moduledoc false
  # The command-sequence projection of every model: it folds the predicted
  # events, so a debit is offered only while the predicted balance is above 0.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  def funded?(%{state: state}), do: state.balance > 0
end

defmodule PropertyDamage.Next.Test.CheckForms.Store do
  @moduledoc false
  # What the system holds, in an agent per execution. The checks read it
  # through the pid kept in a persistent term, since a check function sees
  # the projection state only.

  def start(config) do
    {:ok, agent} =
      Agent.start(fn ->
        %{version: config.schema, verdict: config.verdict, total: 0, refs: 0}
      end)

    :persistent_term.put({__MODULE__, :agent}, agent)
    agent
  end

  def stop(agent), do: if(Process.alive?(agent), do: Agent.stop(agent), else: :ok)

  def credit(agent, amount, lose?) do
    unless lose?, do: Agent.update(agent, &%{&1 | total: &1.total + amount})
  end

  def debit(agent, amount), do: Agent.update(agent, &%{&1 | total: &1.total - amount})

  def mint(agent), do: Agent.get_and_update(agent, &{&1.refs + 1, %{&1 | refs: &1.refs + 1}})

  def total, do: read(& &1.total)
  def version, do: read(& &1.version)
  def verdict, do: read(& &1.verdict)

  defp read(fun), do: {__MODULE__, :agent} |> :persistent_term.get() |> Agent.get(fun)
end

defmodule PropertyDamage.Next.Test.CheckForms.Simulator do
  @moduledoc false
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.CheckForms.{Credit, Debit}
  alias PropertyDamage.Next.Test.CheckForms.Events.{Credited, Debited}

  @impl true
  def simulate(%Credit{amount: amount}, _state), do: [%Credited{amount: amount}]
  def simulate(%Debit{amount: amount}, _state), do: [%Debited{amount: amount}]
  def simulate(_command, _state), do: []
end

defmodule PropertyDamage.Next.Test.CheckForms.OutcomeSimulator do
  @moduledoc false
  # A credit is Credited or, as a second correct outcome, Rejected.
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.CheckForms.{Credit, Debit}
  alias PropertyDamage.Next.Test.CheckForms.Events.{Credited, Debited, Rejected}

  @impl true
  def simulate(%Credit{amount: amount}, _state),
    do: PropertyDamage.Next.outcomes([[%Credited{amount: amount}], [%Rejected{amount: amount}]])

  def simulate(%Debit{amount: amount}, _state), do: [%Debited{amount: amount}]
  def simulate(_command, _state), do: []
end

defmodule PropertyDamage.Next.Test.CheckForms.Adapter do
  @moduledoc false
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.{Credit, Debit, Store}
  alias PropertyDamage.Next.Test.CheckForms.Events.{Credited, Debited, Rejected}

  @impl true
  def setup(config, _runtime) do
    T.log({:setup, config.setup})

    case config.setup do
      :fail -> {:error, :no_database}
      :ok -> {:ok, %{config: config, store: Store.start(config)}}
    end
  end

  @impl true
  def teardown(%{store: store}) do
    T.log(:adapter_teardown)
    Store.stop(store)
  end

  @impl true
  def execute(%module{} = command, _assigns, context) do
    T.log({:execute, module})

    case context.config.fail do
      {:error, ^module} -> {:error, :down}
      {:raise, ^module} -> raise "adapter boom"
      _other -> {:ok, answer(command, context)}
    end
  end

  defp answer(%Credit{amount: amount}, %{config: config, store: store}) do
    if is_integer(config.decline) and rem(amount, config.decline) == 0 do
      [%Rejected{amount: amount}]
    else
      Store.credit(store, amount, config.lose)
      [%Credited{amount: amount, ref: ref(config, store, Credit)}]
    end
  end

  defp answer(%Debit{amount: amount}, %{config: config, store: store}) do
    Store.debit(store, amount)
    [%Debited{amount: amount, ref: ref(config, store, Debit)}]
  end

  defp answer(_command, _context), do: []

  defp ref(%{bad_ref: module}, _store, module), do: 0
  defp ref(_config, store, _module), do: Store.mint(store)
end

# --- Check projections. Each folds the real events and declares checks of one form.

defmodule PropertyDamage.Next.Test.CheckForms.EveryList do
  @moduledoc false
  # After a credit command and after a Debited event; the references the
  # system minted must be above 0.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Credit
  alias PropertyDamage.Next.Test.CheckForms.Events.Debited
  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: [Credit, Debited]
  def refs_valid(state, %module{}) do
    T.log({:check, :refs_valid, module})
    state.bad == [] or {:fail, "the system minted the reference #{hd(state.bad)}"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.EveryTwice do
  @moduledoc false
  # A module listed twice.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Credit
  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: [Credit, Credit]
  def twice(_state, %module{}) do
    T.log({:check, :twice, module})
    true
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.Startup do
  @moduledoc false
  # Before the first command: the system must report schema 2. The verdict
  # the system's configuration names lets a test make the check return each
  # kind of failure.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.{Folds, Store}

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check at: :startup
  def schema_ready(state, phase) do
    T.log({:check, :schema_ready, phase, state})

    case Store.verdict() do
      :ok -> Store.version() == 2 or {:fail, "schema version #{Store.version()}, expected 2"}
      false -> false
      nil -> nil
      {:fail, _message} = failure -> failure
      :raise -> raise "startup boom"
    end
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.Teardown do
  @moduledoc false
  # After the last command: what the events say the wallet holds must equal
  # what the system holds.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.{Folds, Store}

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check at: :teardown
  def balanced(state, phase) do
    total = Store.total()
    T.log({:check, :balanced, phase, state.balance, total})

    state.balance == total or
      {:fail, "the events say #{state.balance}, the system holds #{total}"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.PingGuard do
  @moduledoc false
  # A step check that fails on every ping.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.{Folds, Ping}

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: Ping
  def no_pings(_state, _command) do
    T.log({:check, :no_pings, Ping})
    {:fail, "a ping ran"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.AmountFloor do
  @moduledoc false
  # A step check named `balanced`, like the teardown check of
  # `TeardownBalanced`: it fails when a credit reaches the lowest amount.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.{Credit, Folds}

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: Credit
  def balanced(_state, %Credit{amount: amount}) do
    ok? = amount != 2
    T.log({:check, :balanced, :step, ok?})
    ok? or {:fail, "a credit of the lowest amount"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.TeardownBalanced do
  @moduledoc false
  # A teardown check named `balanced` that logs its verdict.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.{Folds, Store}

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check at: :teardown
  def balanced(state, _phase) do
    ok? = state.balance == Store.total()
    T.log({:check, :balanced, :teardown, ok?})
    ok? or {:fail, "the events say #{state.balance}, the system holds #{Store.total()}"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.LimitStep do
  @moduledoc false
  # A step check named `balanced`: the balance must stay at 15 or below.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.{Credit, Folds}

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: Credit
  def balanced(state, _command) do
    ok? = state.balance <= 15
    T.log({:check, :balanced, :step, ok?})
    ok? or {:fail, "the balance #{state.balance} is above 15"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.LimitTeardown do
  @moduledoc false
  # A teardown check named `balanced` that fails on the plans a smaller
  # candidate makes: the balance must end above 15.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check at: :teardown
  def balanced(state, _phase) do
    ok? = state.balance > 15
    T.log({:check, :balanced, :teardown, ok?})
    ok? or {:fail, "the balance #{state.balance} is not above 15"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.TooMuch do
  @moduledoc false
  # A teardown check: the balance must end at 15 or below.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check at: :teardown
  def too_much(state, _phase) do
    ok? = state.balance <= 15
    T.log({:check, :too_much, :teardown, ok?})
    ok? or {:fail, "the balance #{state.balance} is above 15"}
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.TooLittle do
  @moduledoc false
  # Another teardown check: the balance must end at 10 or above.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check at: :teardown
  def too_little(state, _phase) do
    ok? = state.balance >= 10
    T.log({:check, :too_little, :teardown, ok?})
    ok? or {:fail, "the balance #{state.balance} is below 10"}
  end
end

# --- Check forms the engine keeps refusing (and the empty list, which it refuses
# by name).

defmodule PropertyDamage.Next.Test.CheckForms.EmptyList do
  @moduledoc false
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: []
  def empty_list(_state, _command_or_event), do: true
end

defmodule PropertyDamage.Next.Test.CheckForms.Eventual do
  @moduledoc false
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms.Events.Credited
  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @eventually after: Credited, timeout: 50, interval: 10
  def settles(_state, _event), do: fn _state -> true end
end

defmodule PropertyDamage.Next.Test.CheckForms.AnyCommand do
  @moduledoc false
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: :command
  def any_command(_state, _command), do: true
end

defmodule PropertyDamage.Next.Test.CheckForms.CountedModule do
  @moduledoc false
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CheckForms.Credit
  alias PropertyDamage.Next.Test.CheckForms.Folds

  @impl true
  def init, do: Folds.init()

  @impl true
  def apply(state, event), do: Folds.apply(state, event)

  @check every: {2, Credit}
  def every_second_credit(_state, _command), do: true
end

# --- Models. Each lists the check projections of one scenario.

defmodule PropertyDamage.Next.Test.CheckForms.Models do
  @moduledoc false
  # Defines a model: steps are credit (weight 2), debit (weight 3, while the
  # predicted balance is above 0) and ping (weight 1), unless `:steps` says
  # otherwise.
  defmacro model(name, checks, opts \\ []) do
    simulator = Keyword.get(opts, :simulator, PropertyDamage.Next.Test.CheckForms.Simulator)
    steps = Keyword.get(opts, :steps, :wallet)

    quote do
      defmodule unquote(name) do
        @moduledoc false
        use PropertyDamage.Next.Model

        alias PropertyDamage.Next.StepSpec
        alias PropertyDamage.Next.Test.CheckForms.{Credit, Debit, Ping, Wallet}

        def steps do
          case unquote(steps) do
            :wallet ->
              StepSpec.normalize([
                {Credit, weight: 2},
                {Debit, weight: 3, when: &Wallet.funded?/1},
                {Ping, weight: 1}
              ])

            :credits_and_pings ->
              StepSpec.normalize([{Credit, weight: 2}, {Ping, weight: 1}])

            :credits ->
              StepSpec.normalize([Credit])
          end
        end

        def simulator, do: unquote(simulator)
        def command_sequence_projection, do: Wallet
        def check_projections, do: unquote(checks)
      end
    end
  end
end

defmodule PropertyDamage.Next.Test.CheckForms.Fixtures do
  @moduledoc false
  # The models. They live in this module's body so one require defines all.
  require PropertyDamage.Next.Test.CheckForms.Models, as: Models

  alias PropertyDamage.Next.Test.CheckForms, as: T

  Models.model(EveryModel, [T.EveryList])
  Models.model(TwiceModel, [T.EveryTwice])
  Models.model(StartupModel, [T.Startup])
  Models.model(TeardownModel, [T.Teardown])
  Models.model(BareModel, [])
  Models.model(AllFormsModel, [T.Startup, T.Teardown, T.PingGuard])
  Models.model(LaneModel, [T.Startup, T.Teardown, T.EveryList])

  Models.model(OutcomeModel, [T.Startup, T.Teardown],
    simulator: T.OutcomeSimulator,
    steps: :credits_and_pings
  )

  Models.model(ShrinkTeardownModel, [T.TeardownBalanced, T.AmountFloor],
    steps: :credits_and_pings
  )

  Models.model(StepFirstModel, [T.LimitStep, T.LimitTeardown], steps: :credits)
  Models.model(StepOnlyModel, [T.LimitStep], steps: :credits)
  Models.model(TwoTeardownModel, [T.TooMuch, T.TooLittle], steps: :credits)
  Models.model(EmptyListModel, [T.EmptyList])
  Models.model(EventuallyModel, [T.Eventual])
  Models.model(AnyCommandModel, [T.AnyCommand])
  Models.model(CountedModuleModel, [T.CountedModule])
end
