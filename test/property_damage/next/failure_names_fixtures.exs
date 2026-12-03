# Models, adapters and helpers for the tests that say how a failed run names
# the command that was sent: `failure_leaf_test.exs`,
# `failure_first_line_test.exs`, `failure_run_order_test.exs`,
# `failure_raise_message_test.exs`, `ack_wrong_runtime_test.exs` and
# `entry_own_gate_examples_test.exs`.
#
# This file is loaded by `Code.require_file/2` from those test files, so it
# never runs as a test. The card payment commands, projection and
# simulator are the ones of `test/support/next/card_payments.ex`.
#
# `FailureNames.FaultAdapter` wraps the card payment service of
# `PropertyDamage.Next.Test.CardPayments.Adapter`. Its config keys:
#
#   * `:fault` - `:declined_capture` (that service's own fault: every
#     capture answers `{:error, :capture_declined}`), `:declined_refund`
#     (every refund answers `{:error, :refund_declined}`), `:missing_key`
#     (a refund raises a `KeyError`, as a lookup of a missing key does) and
#     `:missing_key_capture` (a capture raises it). Without the key the
#     service is correct
#   * `:recorder` - a pid that receives `{:card_call, command, assigns,
#     answer}` for each call, as the wrapped service sends it

defmodule PropertyDamage.Next.Test.FailureNames.FaultAdapter do
  @moduledoc false
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.CardPayments
  alias PropertyDamage.Next.Test.CardPayments.{Capture, Captured, Pay, Refund}

  @impl true
  def setup(config, runtime), do: CardPayments.Adapter.setup(config, runtime)

  @impl true
  def teardown(context), do: CardPayments.Adapter.teardown(context)

  @impl true
  def execute(%Refund{}, _assigns, %{fault: :declined_refund}), do: {:error, :refund_declined}

  def execute(%Pay{}, _assigns, %{fault: :declined_pay}), do: {:error, :pay_declined}

  def execute(%Capture{} = command, assigns, %{fault: :wrong_amount} = context) do
    {:ok, [%Captured{amount: amount} = captured | rest]} =
      CardPayments.Adapter.execute(command, assigns, context)

    {:ok, [%{captured | amount: amount + 1} | rest]}
  end

  def execute(%Refund{}, _assigns, %{fault: :missing_key}), do: lookup()
  def execute(%Capture{}, _assigns, %{fault: :missing_key_capture}), do: lookup()

  def execute(command, assigns, context),
    do: CardPayments.Adapter.execute(command, assigns, context)

  # The system looks a record up by a key it does not hold.
  defp lookup, do: {:ok, [Map.fetch!(Process.get(:records, %{}), :id)]}
end

defmodule PropertyDamage.Next.Test.FailureNames.PayModel do
  @moduledoc false
  # Payments and refunds: a payment runs as it is, or as an authorization
  # then a capture (a step with two leaves); a refund is one command (a step
  # without leaves).
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.CardPayments.{Functions, Pay, Payments, Refund, Simulator}

  def steps do
    [Pay, {Refund, when: &Refund.possible?/1}]
    |> StepSpec.rewrite(once(&Functions.pay_in_two/1))
  end

  def simulator, do: Simulator
  def command_sequence_projection, do: Payments
end

defmodule PropertyDamage.Next.Test.FailureNames.Context do
  @moduledoc false
  # What an adapter keeps in its context, for a test that hands it to
  # `Runtime.ack/2` in place of the runtime.
  defstruct [:service, :calls]
end

defmodule PropertyDamage.Next.Test.FailureNames.Layers do
  @moduledoc false
  alias PropertyDamage.Next.StepSpec

  def retry(spec), do: StepSpec.merge(spec, assigns: %{retry: StreamData.constant(true)})
end

defmodule PropertyDamage.Next.Test.FailureNames.RetryModel do
  @moduledoc false
  # A command that carries the assign `:retry` at every step.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.FailureNames.Layers
  alias PropertyDamage.Next.Test.Fixtures, as: F

  def steps, do: [F.Plain] |> StepSpec.normalize() |> StepSpec.rewrite(&Layers.retry/1)
  def simulator, do: F.NullSimulator
  def command_sequence_projection, do: F.EmptyProjection
end

defmodule PropertyDamage.Next.Test.FailureNames.AckAdapter do
  @moduledoc false
  # Acknowledges the assign `:retry` of each step. Its config key `:ack`
  # says what it hands over as the first argument: `:runtime` (the right one),
  # or a value to hand over in its place, or `:none` (it acknowledges nothing); the key `:log` is a pid that receives
  # `{:setup, instance}` when an execution starts and
  # `{:before_ack, instance}` just before each call of `Runtime.ack/2`.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Runtime

  @impl true
  def setup(config, runtime) do
    instance = make_ref()
    log = Map.get(config, :log)
    if is_pid(log), do: send(log, {:setup, instance})
    {:ok, %{runtime: runtime, ack: Map.get(config, :ack, :runtime), log: log, instance: instance}}
  end

  @impl true
  def execute(_command, %{retry: true}, context) do
    if is_pid(context.log), do: send(context.log, {:before_ack, context.instance})

    case context.ack do
      :none -> :ok
      :runtime -> Runtime.ack(context.runtime, :retry)
      other -> Runtime.ack(other, :retry)
    end

    {:ok, []}
  end

  def execute(_command, _assigns, _context), do: {:ok, []}
end

defmodule PropertyDamage.Next.Test.FailureNames.SkipAdapter do
  @moduledoc false
  # The refund service of `PropertyDamage.Next.Test.ReverseRefunds`, wrapped
  # so a test can make it fail at a call it picks. Config keys: `:fail_at`
  # (the number, from 1, of the call that answers `{:error, :injected}`;
  # without it the service is correct) and `:recorder`, a pid that receives
  # `{:received, command, assigns}` for each call, the failing one included.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.ReverseRefunds.Adapter

  @impl true
  def setup(config, runtime) do
    {:ok, inner} = Adapter.setup(%{}, runtime)

    {:ok,
     %{
       inner: inner,
       counter: :counters.new(1, []),
       fail_at: Map.get(config, :fail_at),
       recorder: Map.get(config, :recorder)
     }}
  end

  @impl true
  def teardown(%{inner: inner}), do: Adapter.teardown(inner)

  @impl true
  def execute(command, assigns, context) do
    :counters.add(context.counter, 1, 1)
    number = :counters.get(context.counter, 1)
    if is_pid(context.recorder), do: send(context.recorder, {:received, command, assigns})

    if number == context.fail_at,
      do: {:error, :injected},
      else: Adapter.execute(command, assigns, context.inner)
  end
end

# --- Checks

defmodule PropertyDamage.Next.Test.FailureNames.CaptureCheck do
  @moduledoc false
  # A check that fails after every capture.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{}

  @impl true
  def apply(state, _event), do: state

  @check every: PropertyDamage.Next.Test.CardPayments.Capture
  def no_capture(_state, _command), do: {:fail, "a capture was sent"}
end

defmodule PropertyDamage.Next.Test.FailureNames.CheckedPayModel do
  @moduledoc false
  # `PayModel` with a check that fails after every capture.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.Test.FailureNames.{CaptureCheck, PayModel}

  def steps, do: PayModel.steps()
  def simulator, do: PayModel.simulator()
  def command_sequence_projection, do: PayModel.command_sequence_projection()
  def check_projections, do: [CaptureCheck]
end

# --- The guide's two gates at an entry

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Authorized do
  @moduledoc false
  defstruct [:amount]
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Declined do
  @moduledoc false
  defstruct [:amount]
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Captured do
  @moduledoc false
  defstruct [:amount]
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Refunded do
  @moduledoc false
  defstruct [:amount]
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Pay do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:amount]
  def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Authorize do
  @moduledoc false
  # `decline` says whether the service declines the authorization.
  use PropertyDamage.Next.Command
  defstruct [:amount, :decline]
  def generator(_state, fields), do: Map.merge(%{decline: boolean()}, fields)
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Capture do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:amount]
  def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Refund do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:amount]
  def generator(_state, fields), do: Map.merge(%{amount: integer(1..5)}, fields)
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.RefundAll do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct []
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Simulator do
  @moduledoc false
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.FailureNames.Gates.{
    Authorize,
    Authorized,
    Capture,
    Captured,
    Declined,
    Pay,
    Refund,
    RefundAll,
    Refunded
  }

  @impl true
  def simulate(%Pay{amount: amount}, _state), do: [%Authorized{amount: amount}]
  def simulate(%Authorize{decline: true, amount: amount}, _state), do: [%Declined{amount: amount}]
  def simulate(%Authorize{amount: amount}, _state), do: [%Authorized{amount: amount}]
  def simulate(%Capture{amount: amount}, _state), do: [%Captured{amount: amount}]
  def simulate(%Refund{amount: amount}, _state), do: [%Refunded{amount: amount}]
  def simulate(%RefundAll{}, _state), do: []
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Books do
  @moduledoc false
  # `authorized` is 1 while the last authorization predicted was granted and
  # 0 once one was declined; `refunds` counts the refunds predicted.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.FailureNames.Gates.{Authorized, Declined, Refunded}

  @impl true
  def init, do: %{authorized: 0, refunds: 0}

  @impl true
  def apply(state, %Authorized{}), do: %{state | authorized: 1}
  def apply(state, %Declined{}), do: %{state | authorized: 0}
  def apply(state, %Refunded{}), do: %{state | refunds: state.refunds + 1}
  def apply(state, _event), do: state
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.AuthorizeModel do
  @moduledoc false
  # `capture` is one spec, used as a step and as entry 2 of the sequence a
  # payment runs as. Its gate holds while the last authorization predicted
  # was granted.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.FailureNames.Gates.{Authorize, Books, Capture, Pay, Simulator}

  def capture, do: {Capture, when: fn %{state: state} -> state.authorized > 0 end}

  def steps, do: StepSpec.rewrite([Pay, capture()], once(&pay_in_two/1))

  defp pay_in_two(%StepSpec{command: Pay}),
    do: [
      parent(),
      [{Authorize, fields: fn %{parent: pay} -> %{amount: pay.amount} end}, capture()]
    ]

  defp pay_in_two(spec), do: spec

  def simulator, do: Simulator
  def command_sequence_projection, do: Books
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.RefundModel do
  @moduledoc false
  # `refund` is one spec, used as a step and as both entries of the sequence
  # a `RefundAll` runs as. Its gate holds while fewer than 3 refunds are
  # predicted.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.FailureNames.Gates.{Books, Refund, RefundAll, Simulator}

  def refund, do: {Refund, when: fn %{state: state} -> state.refunds < 3 end}

  def steps, do: StepSpec.rewrite([RefundAll, refund()], once(&refund_all/1))

  defp refund_all(%StepSpec{command: RefundAll}), do: [parent(), [refund(), refund()]]
  defp refund_all(spec), do: spec

  def simulator, do: Simulator
  def command_sequence_projection, do: Books
end

defmodule PropertyDamage.Next.Test.FailureNames.Gates.Adapter do
  @moduledoc false
  # A correct service for the gate models: it answers what the simulator
  # predicts, and tells the recorder of every call.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.FailureNames.Gates.{
    Authorize,
    Authorized,
    Capture,
    Captured,
    Declined,
    Pay,
    Refund,
    RefundAll,
    Refunded
  }

  @impl true
  def setup(config, _runtime), do: {:ok, %{recorder: Map.fetch!(config, :recorder)}}

  @impl true
  def execute(command, _assigns, %{recorder: recorder}) do
    send(recorder, {:gate_call, command})
    {:ok, answer(command)}
  end

  defp answer(%Pay{amount: amount}), do: [%Authorized{amount: amount}]
  defp answer(%Authorize{decline: true, amount: amount}), do: [%Declined{amount: amount}]
  defp answer(%Authorize{amount: amount}), do: [%Authorized{amount: amount}]
  defp answer(%Capture{amount: amount}), do: [%Captured{amount: amount}]
  defp answer(%Refund{amount: amount}), do: [%Refunded{amount: amount}]
  defp answer(%RefundAll{}), do: []
end

# --- What the tests read off a plan and a failure's text

defmodule PropertyDamage.Next.Test.FailureNames.Text do
  @moduledoc false
  # The lines of a failure's text.

  @header "Commands of the two lanes (the two sequences of commands PropertyDamage runs in " <>
            "parallel), in the order PropertyDamage sent them:"

  @doc "The first line of the block that lists the commands of the two lanes."
  def header, do: @header

  @doc """
  The failure's `leaf` key, `nil` when the failure has no such key. It is
  read through `apply/3`, so a test that runs before the key exists
  compiles without a type warning and fails at its assertion.
  """
  def leaf(failure) do
    read = :get
    apply(Map, read, [failure, :leaf])
  end

  @doc "The line that marks the failing command."
  def marker, do: "  <- failed here"

  @doc "The lines of `text`, without the final newline."
  def lines(text), do: text |> String.split("\n") |> Enum.drop(-1)

  @doc """
  The lines of the block under the header, up to the line `Steps`, without
  the line about overlapping commands; `nil` when the text has no header.
  """
  def block(text) do
    case Enum.drop_while(lines(text), &(&1 != @header)) do
      [] ->
        nil

      [_header | rest] ->
        rest
        |> Enum.take_while(&(&1 != "Steps"))
        |> Enum.reject(&String.starts_with?(&1, "These commands overlapped"))
    end
  end

  @doc """
  The lines of the block as `{lane, key_text, short, tail}`, `tail` being
  what follows the short name (`""` when nothing does).
  """
  def entries(block) do
    for line <- block do
      [_, lane, key, short, tail] =
        Regex.run(~r/^  lane (\d) (\{.*\}) (\w+)(.*)$/, line)

      {String.to_integer(lane), key, short, tail}
    end
  end

  @doc "The last segment of the module name of `command`."
  def short(%module{}), do: module |> Module.split() |> List.last()
end

defmodule PropertyDamage.Next.Test.FailureNames.Refunds do
  @moduledoc false
  # Runs the two-lane refund model of `PropertyDamage.Next.Test.ReverseRefunds`
  # so that its service fails at the last command PropertyDamage sends.
  # That model's steps are single commands, and the commands the run order
  # skips are never sent.

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Test.FailureNames.SkipAdapter
  alias PropertyDamage.Next.Test.LanePredictions
  alias PropertyDamage.Next.Test.ReverseRefunds.{Expected, Model}

  @doc """
  The keys of the commands the run sends for `plan`, in order: the prefix,
  then the lane commands in run order without the skipped ones.
  """
  def sent(plan) do
    expected = Expected.lanes(Model, plan)
    prefix = Enum.map(LanePredictions.lane_leaves(plan, 0), & &1.key)
    prefix ++ Enum.reject(expected.order, &(&1 in expected.skipped))
  end

  @doc """
  Runs plan 1 of `seed` with `opts` (as for `Next.run/1`) against a service
  that fails at the command it is sent last. Answers the result and the
  commands the service received, in order.
  """
  def run(seed, opts) do
    plan = Next.plan(Model, seed, opts)
    fail_at = length(sent(plan))

    result =
      Next.run(
        [
          model: Model,
          adapter: SkipAdapter,
          config: %{fail_at: fail_at, recorder: self()},
          seed: seed,
          max_plans: 1,
          shrink: false
        ] ++ opts
      )

    {plan, result, received()}
  end

  defp received(acc \\ []) do
    receive do
      {:received, command, assigns} -> received([{command, assigns} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
