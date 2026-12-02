# A small refund system for the tests of a plan's one execution: payments
# and refunds run against a fresh system per execution, with a recorder that
# tells the test process each setup, each call of `execute/3` and each
# teardown.
#
# The models are compiled with the test support, so a peer VM that shares
# the code paths loads them by name.

defmodule PropertyDamage.Next.Test.RefundRun.Events do
  @moduledoc false

  defmodule Paid do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    # The system mints the payment's id.
    defstruct [:amount, payment: external()]
  end

  defmodule Refunded do
    @moduledoc false
    # `credited` is what the system credited for the refund.
    defstruct [:payment, :amount, :credited]
  end
end

defmodule PropertyDamage.Next.Test.RefundRun.Pay do
  @moduledoc false
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, _fields), do: %{amount: integer(1..1_000)}
end

defmodule PropertyDamage.Next.Test.RefundRun.Refund do
  @moduledoc false
  # Refunds part or all of one earlier payment, up to its amount.
  use PropertyDamage.Next.Command

  defstruct [:payment, :amount]

  def possible?(%{state: state}), do: state.payments != []

  def generator(state, _fields) do
    %{
      payment: member_of(state.payments),
      amount: from(:payment, fn payment -> integer(1..Map.fetch!(state.amounts, payment)) end)
    }
  end
end

defmodule PropertyDamage.Next.Test.RefundRun.State do
  @moduledoc false
  # The predicted state generation reads: the payments in order and the
  # amount of each.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.RefundRun.Events.Paid

  @impl true
  def init, do: %{payments: [], amounts: %{}}

  @impl true
  def apply(state, %Paid{payment: payment, amount: amount}),
    do: %{
      state
      | payments: state.payments ++ [payment],
        amounts: Map.put(state.amounts, payment, amount)
    }

  def apply(state, _event), do: state
end

defmodule PropertyDamage.Next.Test.RefundRun.Simulator do
  @moduledoc false
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.RefundRun.Events.{Paid, Refunded}
  alias PropertyDamage.Next.Test.RefundRun.{Pay, Refund}

  @impl true
  def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

  def simulate(%Refund{payment: payment, amount: amount}, _state),
    do: [%Refunded{payment: payment, amount: amount, credited: amount}]

  def simulate(_command, _state), do: []
end

defmodule PropertyDamage.Next.Test.RefundRun.System do
  @moduledoc false
  # The refund system, one per execution. It counts the commands it executed.
  use Agent

  def start,
    do: Agent.start_link(fn -> %{next: 1, payments: %{}, refunded: 0, executed: 0} end)

  def stop(system), do: Agent.stop(system)

  def executed(system), do: Agent.get(system, & &1.executed)

  def pay(system, amount) do
    update(system, fn state ->
      id = "p#{state.next}"
      payments = Map.put(state.payments, id, %{amount: amount, refunds: 0})
      {id, %{state | next: state.next + 1, payments: payments}}
    end)
  end

  @doc "Refunds `amount` of payment `id`; returns `{:ok, credited}` or `{:error, reason}`."
  def refund(system, id, amount) do
    update(system, fn state ->
      case Map.fetch(state.payments, id) do
        :error ->
          {{:error, {:unknown_payment, id}}, state}

        {:ok, payment} ->
          payments = Map.put(state.payments, id, %{payment | refunds: payment.refunds + 1})
          {{:ok, amount}, %{state | payments: payments, refunded: state.refunded + amount}}
      end
    end)
  end

  defp update(system, fun) do
    Agent.get_and_update(system, fn state ->
      {reply, state} = fun.(state)
      {reply, %{state | executed: state.executed + 1}}
    end)
  end
end

defmodule PropertyDamage.Next.Test.RefundRun.Adapter do
  @moduledoc false
  # Runs the refund commands against a fresh system per execution.
  #
  # Config keys:
  #
  #   * `:recorder` - a pid that receives `{:run_setup, instance}` at each
  #     setup, `{:run_executed, instance, command, assigns, result}` for
  #     each call of `execute/3`, and `{:run_teardown, instance, executed}`
  #     at each teardown, `executed` being the number of commands that
  #     system ran. `instance` is a reference unique to the execution
  #   * `:ack` - true acknowledges every assign the step set
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Runtime
  alias PropertyDamage.Next.Test.RefundRun.Events.{Paid, Refunded}
  alias PropertyDamage.Next.Test.RefundRun.{Pay, Refund, System}

  @impl true
  def setup(config, runtime) do
    {:ok, system} = System.start()
    instance = make_ref()
    notify(config, {:run_setup, instance})
    {:ok, %{system: system, instance: instance, config: config, runtime: runtime}}
  end

  @impl true
  def teardown(%{system: system, instance: instance, config: config}) do
    notify(config, {:run_teardown, instance, System.executed(system)})
    System.stop(system)
  end

  @impl true
  def execute(command, assigns, context) do
    if context.config[:ack] do
      for {key, value} <- assigns, value, do: Runtime.ack(context.runtime, key)
    end

    result = call(command, context)
    notify(context.config, {:run_executed, context.instance, command, assigns, result})
    result
  end

  defp call(%Pay{amount: amount}, %{system: system}) do
    id = System.pay(system, amount)
    {:ok, [%Paid{payment: id, amount: amount}]}
  end

  defp call(%Refund{payment: id, amount: amount}, %{system: system}) do
    case System.refund(system, id, amount) do
      {:ok, credited} -> {:ok, [%Refunded{payment: id, amount: amount, credited: credited}]}
      {:error, reason} -> {:error, reason}
    end
  end

  defp notify(%{recorder: pid}, message) when is_pid(pid), do: send(pid, message)
  defp notify(_config, _message), do: :ok
end

defmodule PropertyDamage.Next.Test.RefundRun.Layers do
  @moduledoc false
  alias PropertyDamage.Next.{Gen, StepSpec}

  @doc "An assign `:tag` on every spec, drawn from 1 to 5, so always set."
  def tag(spec), do: StepSpec.merge(spec, assigns: %{tag: Gen.integer(1..5)})
end

defmodule PropertyDamage.Next.Test.RefundRun.PlainModel do
  @moduledoc false
  # Payments and refunds, nothing compared.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.RefundRun.{Pay, Refund, Simulator, State}

  def steps,
    do: StepSpec.normalize([{Pay, weight: 1}, {Refund, weight: 2, when: &Refund.possible?/1}])

  def simulator, do: Simulator
  def command_sequence_projection, do: State
end

defmodule PropertyDamage.Next.Test.RefundRun.AssignModel do
  @moduledoc false
  # The plain model with an assign on every spec.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.RefundRun.{Layers, PlainModel, State}

  def steps, do: StepSpec.rewrite(PlainModel.steps(), &Layers.tag/1)
  def simulator, do: PlainModel.simulator()
  def command_sequence_projection, do: State
end

defmodule PropertyDamage.Next.Test.RefundRun.StatedAlternativesModel do
  @moduledoc false
  # The plain model, which also defines `expansions/0`. The engine never
  # calls it, so the function changes nothing.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.Test.RefundRun.{PlainModel, Refund, State}

  def steps, do: PlainModel.steps()
  def simulator, do: PlainModel.simulator()
  def command_sequence_projection, do: State
  def expansions, do: [{Refund, fn refund, _state -> [[refund]] end}]
end

defmodule PropertyDamage.Next.Test.RefundRun.Recorded do
  @moduledoc false
  # Reads what the refund adapter told the test process.

  alias PropertyDamage.Next.Placeholder
  alias PropertyDamage.Next.Test.RefundRun.Pay

  @doc "The adapter's messages still in the mailbox, in the order sent."
  def messages, do: drain([]) |> Enum.reverse()

  defp drain(acc) do
    receive do
      {:run_setup, _} = message -> drain([message | acc])
      {:run_executed, _, _, _, _} = message -> drain([message | acc])
      {:run_teardown, _, _} = message -> drain([message | acc])
    after
      0 -> acc
    end
  end

  @doc """
  Every execution the adapter reported, in setup order, as
  `%{instance:, calls: [{command, assigns, result}], teardown: executed | nil}`.
  """
  def executions(messages \\ messages()) do
    {order, by} =
      Enum.reduce(messages, {[], %{}}, fn
        {:run_setup, instance}, {order, by} ->
          {[instance | order],
           Map.put(by, instance, %{instance: instance, calls: [], teardown: nil})}

        {:run_executed, instance, command, assigns, result}, {order, by} ->
          {order, update_in(by, [instance, :calls], &(&1 ++ [{command, assigns, result}]))}

        {:run_teardown, instance, executed}, {order, by} ->
          {order, put_in(by, [instance, :teardown], executed)}
      end)

    order |> Enum.reverse() |> Enum.map(&Map.fetch!(by, &1))
  end

  @doc """
  `command` as the refund adapter receives it in an execution of `plan`:
  a payment placeholder becomes the id the system mints, `p<n>` for the
  `n`th payment step of the plan.
  """
  def concrete(command, plan) do
    pays = plan.steps |> Enum.filter(&match?(%Pay{}, &1.command)) |> Enum.map(& &1.key)

    command
    |> Map.from_struct()
    |> Enum.reduce(command, fn
      {field, %Placeholder{step: step}}, acc ->
        index = Enum.find_index(pays, &(&1 == step))
        Map.put(acc, field, "p#{index + 1}")

      _other, acc ->
        acc
    end)
  end
end
