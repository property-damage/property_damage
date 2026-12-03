defmodule PropertyDamage.Next.Adapter do
  @moduledoc """
  The behaviour of an adapter: the bridge from a plan to the system under
  test. The adapter sends each command to the system and answers the
  events it observed, so that PropertyDamage can compare them with the
  predicted events and run the checks.

      defmodule Wallet.Adapter do
        @behaviour PropertyDamage.Next.Adapter

        @impl true
        def setup(_config, _runtime), do: Wallet.Service.start()

        @impl true
        def execute(%Wallet.TopUp{amount: amount}, _assigns, wallet) do
          balance = Wallet.Service.top_up(wallet, amount)
          {:ok, [%Wallet.ToppedUp{amount: amount, balance: balance}]}
        end

        @impl true
        def teardown(wallet), do: Wallet.Service.stop(wallet)
      end

  PropertyDamage calls `c:setup/2` once per execution, `c:execute/3` once
  per leaf, and `c:teardown/1` at the end if the adapter defines it. A
  leaf is a command PropertyDamage sends: each leaf of a step whose spec
  has alternatives, or the step itself for a step without (see
  `PropertyDamage.Next.Step`). The adapter receives each leaf's command
  and assigns with every PropertyDamage value replaced by a concrete one;
  it never receives a placeholder, a mint marker, a slot, a journal key
  or any other PropertyDamage identifier.

  [Getting started with the new engine](next_getting_started.md#7-the-adapter)
  writes a whole adapter.

  ## Steps that yield

  A step in a lane can let a step of the other lane run in the middle of
  it, so that a test can reach the interleavings a real system meets
  when two requests overlap. Between two leaves of a lane step,
  PropertyDamage may run the other lane with no sign from the adapter.
  Inside one call, `execute/3` marks such a place by returning
  `{:yield, continuation}`:

      def execute(%Shop.Refund{amount: amount}, _assigns, shop) do
        enough? = amount <= Agent.get(shop, & &1)

        {:yield,
         fn ->
           if enough? do
             Agent.update(shop, &(&1 - amount))
             {:ok, [%Shop.Refunded{amount: amount}]}
           else
             {:ok, [%Shop.Refused{amount: amount}]}
           end
         end}
      end

  The work done so far stays done. `continuation` is a function of no
  arguments that does the rest when PropertyDamage calls it, and it
  answers as `execute/3` does: `{:ok, events}`, `{:error, reason}`, or
  `{:yield, continuation}` again. Between the yield and the call,
  PropertyDamage may run part of a step of the other lane.
  PropertyDamage calls each continuation at most once, in the process
  that called `execute/3`, and `PropertyDamage.Next.Runtime.ack/2` sees
  the same leaf running as during `execute/3`. In the prefix, and in a
  plan without lanes, PropertyDamage calls the continuation right away.
  Each call of `execute/3` in a lane, the call of one leaf, may yield at
  most `:yields` times (default 1); one more yield fails its step. The
  bound is per call, so a step whose leaves each yield within it may
  yield more often in all. If another step fails first, PropertyDamage
  never calls the open continuation. `teardown/1` then runs as after any
  failure and must release whatever that continuation held. A raise,
  exit or throw in a continuation fails the step, as one in `execute/3`
  does. An adapter that never yields works unchanged: each of its calls
  is one part that nothing interleaves. [Steps with
  alternatives](expansions.md#two-lanes) teaches the two lanes.

  In a lane, the system may refuse a command that its own lane's state
  allowed, because the other lane got there first. Report such a refusal
  as an event, so the projections fold it. `{:error, reason}` still fails
  the run.

  Any other answer from `execute/3` or from a continuation, a `{:yield, _}`
  whose second element is not a function of no arguments included, fails
  the step with an `ArgumentError`.
  """

  alias PropertyDamage.Next.Runtime

  @doc """
  Starts what the execution needs and returns the context `execute/3`
  receives, so that each plan runs against a fresh system.

  `config` is the run's `:config` option. `runtime` is the value that
  `PropertyDamage.Next.Runtime.ack/2` takes as its first argument; an
  adapter that acknowledges assigns keeps it in the context:

      def setup(_config, runtime) do
        {:ok, wallet} = Wallet.Service.start()
        {:ok, %{wallet: wallet, runtime: runtime}}
      end
  """
  @callback setup(config :: term(), runtime :: Runtime.t()) ::
              {:ok, context :: term()} | {:error, term()}

  @typedoc "The rest of a step that yielded: called with no arguments, it answers as `execute/3` does."
  @type continuation :: (-> {:ok, [struct()]} | {:error, term()} | {:yield, continuation()})

  @doc """
  Runs one command against the system and returns the events it
  observed, so that PropertyDamage can compare them with the predicted
  events and fold them into the projections.

      def execute(%Wallet.TopUp{amount: amount}, _assigns, wallet) do
        balance = Wallet.Service.top_up(wallet, amount)
        {:ok, [%Wallet.ToppedUp{amount: amount, balance: balance}]}
      end

  A step in a lane may instead return `{:yield, continuation}` at a place
  where a step of the other lane may run, and `continuation` does the
  rest when PropertyDamage calls it. See "Steps that yield" in the module
  documentation.
  """
  @callback execute(command :: struct(), assigns :: map(), context :: term()) ::
              {:ok, [struct()]} | {:error, term()} | {:yield, continuation()}

  @doc """
  Stops what `setup/2` started, so that no system outlives its plan. It
  runs after a failing leaf or check too; a teardown that raises is
  logged and never changes the result of the execution.

      def teardown(wallet), do: Wallet.Service.stop(wallet)
  """
  @callback teardown(context :: term()) :: term()

  @optional_callbacks teardown: 1
end
