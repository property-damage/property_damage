# A card model whose two lanes refund the same payments, and a payment
# service to run it against.
#
# A payment runs as it is, or as an authorization and a capture. A refund
# picks a payment with an amount left and refunds at most what is left in
# its lane's own predicted state, so a lane alone never refunds too much:
# only the other lane's refunds can leave too little. Each refund carries a
# note assign drawn from a wide range, which the service acknowledges.
#
# `PropertyDamage.Next.Test.ContendRefunds.Model` has a total simulator: a
# refund of more than is left of its payment in the state it is given is
# predicted refused, with its own event. `LaneAloneModel` has the same
# steps and a simulator that predicts every refund booked, whatever is
# left. Neither model holds a check.
#
# The service mints its ids, counted from 1 in each execution, so two
# executions of one plan answer the same events. Its config keys:
#
#   * `:fault` - `:double_refund` books every refund, even one of more than
#     is left. Without the key the service refuses such a refund
#   * `:recorder` - a pid that receives `{:contend_call, command, answer}`
#     for each call

defmodule PropertyDamage.Next.Test.ContendRefunds.RefundRefused do
  @moduledoc false
  defstruct [:payment, :amount]
end

defmodule PropertyDamage.Next.Test.ContendRefunds.Functions do
  @moduledoc false
  import PropertyDamage.Next.Gen, only: [integer: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.CardPayments.Refund

  # Every refund carries a note drawn from a wide range.
  def note(%StepSpec{command: Refund} = spec),
    do: StepSpec.merge(spec, assigns: %{note: integer(1..1_000_000_000)})

  def note(spec), do: spec
end

defmodule PropertyDamage.Next.Test.ContendRefunds.Simulator do
  @moduledoc false
  # Predicts a refund booked when its amount is at most what is left of its
  # payment in the given state, and refused otherwise.
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.CardPayments
  alias PropertyDamage.Next.Test.CardPayments.{Refund, Refunded}
  alias PropertyDamage.Next.Test.ContendRefunds.RefundRefused

  @impl true
  def simulate(%Refund{payment: id, amount: amount}, state) do
    case Map.get(state.payments, id) do
      left when is_integer(left) and amount <= left -> [%Refunded{payment: id, amount: amount}]
      _too_little -> [%RefundRefused{payment: id, amount: amount}]
    end
  end

  def simulate(command, state), do: CardPayments.Simulator.simulate(command, state)
end

defmodule PropertyDamage.Next.Test.ContendRefunds.Model do
  @moduledoc false
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.CardPayments.{Functions, Pay, Payments, Refund}
  alias PropertyDamage.Next.Test.ContendRefunds

  def steps do
    [{Pay, weight: 2}, {Refund, weight: 3, when: &Refund.possible?/1}]
    |> StepSpec.rewrite(once(&Functions.pay_in_two/1))
    |> StepSpec.rewrite(&ContendRefunds.Functions.note/1)
  end

  def simulator, do: ContendRefunds.Simulator
  def command_sequence_projection, do: Payments
end

defmodule PropertyDamage.Next.Test.ContendRefunds.LaneAloneModel do
  @moduledoc false
  # The same steps, with a simulator that predicts every refund booked.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.Test.CardPayments
  alias PropertyDamage.Next.Test.ContendRefunds.Model

  def steps, do: Model.steps()
  def simulator, do: CardPayments.Simulator
  def command_sequence_projection, do: CardPayments.Payments
end

defmodule PropertyDamage.Next.Test.ContendRefunds.Adapter do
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

  alias PropertyDamage.Next.Test.ContendRefunds.RefundRefused

  @impl true
  def setup(config, runtime) do
    {:ok, service} =
      Agent.start(fn -> %{payments: 0, left: %{}, authorizations: [], captured: MapSet.new()} end)

    {:ok,
     %{
       service: service,
       runtime: runtime,
       fault: Map.get(config, :fault),
       recorder: Map.get(config, :recorder)
     }}
  end

  @impl true
  def teardown(%{service: service}) do
    if Process.alive?(service), do: Agent.stop(service)
    :ok
  end

  @impl true
  def execute(command, assigns, context) do
    if Map.get(assigns, :note), do: Runtime.ack(context.runtime, :note)
    answer = Agent.get_and_update(context.service, &answer(command, &1, context.fault))

    if is_pid(context.recorder),
      do: send(context.recorder, {:contend_call, command, answer})

    answer
  end

  defp answer(%Pay{amount: amount}, service, _fault) do
    {id, service} = mint_payment(service, amount)
    {{:ok, [%Paid{amount: amount, payment: id}]}, service}
  end

  defp answer(%Authorize{amount: amount}, service, _fault) do
    id = "auth-#{length(service.authorizations) + 1}"

    {{:ok, [%Authorized{amount: amount, authorization: id}]},
     %{service | authorizations: service.authorizations ++ [id]}}
  end

  defp answer(%Capture{authorization: id, amount: amount}, service, _fault) do
    if MapSet.member?(service.captured, id) do
      {{:ok, []}, service}
    else
      service = %{service | captured: MapSet.put(service.captured, id)}
      {payment, service} = mint_payment(service, amount)

      {{:ok,
        [%Captured{authorization: id, amount: amount}, %Paid{amount: amount, payment: payment}]},
       service}
    end
  end

  defp answer(%Refund{payment: id, amount: amount}, service, fault) do
    left = Map.get(service.left, id)

    if fault == :double_refund or (is_integer(left) and amount <= left) do
      service = %{service | left: Map.update(service.left, id, -amount, &(&1 - amount))}
      {{:ok, [%Refunded{payment: id, amount: amount}]}, service}
    else
      {{:ok, [%RefundRefused{payment: id, amount: amount}]}, service}
    end
  end

  defp answer(other, service, _fault), do: {{:error, {:unexpected_command, other}}, service}

  defp mint_payment(service, amount) do
    count = service.payments + 1
    id = "pay-#{count}"
    {id, %{service | payments: count, left: Map.put(service.left, id, amount)}}
  end
end

defmodule PropertyDamage.Next.Test.ContendRefunds.Remote do
  @moduledoc false
  # Replays a saved journal of the contending model in a peer VM against the
  # service with `config`, and answers what a failure names: its step and
  # its reason.

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Test.ContendRefunds.{Adapter, Model}

  def replay(binary, config) do
    case Next.replay(binary, model: Model, adapter: Adapter, config: config) do
      {:error, failure} -> {:error, failure.step, failure.reason}
      {:ok, _result} -> :ok
    end
  end
end
