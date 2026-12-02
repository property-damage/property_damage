# A card payment model whose steps use every form at once, and an in-memory
# payment service to run it against. A payment runs as it is or as an
# authorization and a capture, a refund may split in two at any depth, a
# capture may be sent twice, and every leaf carries a retry assign. The
# model holds no check that would catch a wrong answer: only its
# predictions say what the service should answer.
#
# The service mints its own ids, counted from 1 in each execution
# (`"pay-1"`, `"auth-1"`, ...), so two executions of one plan answer the
# same events. The adapter's `:fault` config key selects a faulty service:
#
#   * `:repeated_capture` - a second capture of an authorization captures
#     again, answering as a first capture does
#   * `:previous_authorization` - a first capture of an authorization is
#     booked against the authorization minted just before it, when there
#     is one, and its `Captured` names that one
#   * `:declined_capture` - every capture answers
#     `{:error, :capture_declined}`
#
# With `:recorder` set to a pid, the adapter sends it
# `{:card_call, command, assigns, answer}` for each call of `execute/3`.

defmodule PropertyDamage.Next.Test.CardPayments.Paid do
  @moduledoc false
  import PropertyDamage, only: [external: 0]
  # The service mints the payment's id.
  defstruct [:amount, payment: external()]
end

defmodule PropertyDamage.Next.Test.CardPayments.Refunded do
  @moduledoc false
  defstruct [:payment, :amount]
end

defmodule PropertyDamage.Next.Test.CardPayments.Authorized do
  @moduledoc false
  import PropertyDamage, only: [external: 0]
  # The service mints the authorization's id.
  defstruct [:amount, authorization: external()]
end

defmodule PropertyDamage.Next.Test.CardPayments.Captured do
  @moduledoc false
  defstruct [:authorization, :amount]
end

defmodule PropertyDamage.Next.Test.CardPayments.Pay do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:amount]

  # Amounts stay small, so a split refund stays well under the depth limit.
  def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
end

defmodule PropertyDamage.Next.Test.CardPayments.Refund do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:payment, :amount]

  def possible?(%{state: state}), do: refundable(state) != []

  @doc "The payments with an amount left to refund, in the order they were made."
  def refundable(state), do: for(id <- state.order, state.payments[id] > 0, do: id)

  def generator(state, fields) do
    drawn =
      case refundable(state) do
        [] ->
          %{}

        ids ->
          %{
            payment: member_of(ids),
            amount: from(:payment, fn id -> integer(1..state.payments[id]) end)
          }
      end

    Map.merge(drawn, fields)
  end
end

defmodule PropertyDamage.Next.Test.CardPayments.Authorize do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:amount]
end

defmodule PropertyDamage.Next.Test.CardPayments.Capture do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:authorization, :amount]
end

defmodule PropertyDamage.Next.Test.CardPayments.Simulator do
  @moduledoc false
  @behaviour PropertyDamage.Model.Simulator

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
  def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

  def simulate(%Refund{payment: id, amount: amount}, _state),
    do: [%Refunded{payment: id, amount: amount}]

  def simulate(%Authorize{amount: amount}, _state), do: [%Authorized{amount: amount}]

  # A capture books a payment once; capturing the same authorization again
  # does nothing.
  def simulate(%Capture{authorization: id, amount: amount}, state) do
    if MapSet.member?(state.captured, id),
      do: [],
      else: [%Captured{authorization: id, amount: amount}, %Paid{amount: amount}]
  end
end

defmodule PropertyDamage.Next.Test.CardPayments.Payments do
  @moduledoc false
  # Each payment's amount left to refund, the payments in order, and the
  # authorizations captured. It declares no check.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.CardPayments.{Captured, Paid, Refunded}

  @impl true
  def init, do: %{payments: %{}, order: [], captured: MapSet.new()}

  @impl true
  def apply(state, %Paid{payment: id, amount: amount}),
    do: %{state | payments: Map.put(state.payments, id, amount), order: state.order ++ [id]}

  def apply(state, %Refunded{payment: id, amount: amount}),
    do: %{state | payments: Map.update(state.payments, id, 0, &(&1 - amount))}

  def apply(state, %Captured{authorization: id}),
    do: %{state | captured: MapSet.put(state.captured, id)}

  def apply(state, _event), do: state
end

defmodule PropertyDamage.Next.Test.CardPayments.Functions do
  @moduledoc false
  import PropertyDamage.Next.StepSpec, only: [parent: 0]
  import PropertyDamage.Next.Command, only: [event: 3]
  import PropertyDamage.Next.Gen, only: [integer: 1, member_of: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.CardPayments.{Authorize, Authorized, Capture, Pay, Refund}

  # A payment runs as it is, or as an authorization and a capture.
  def pay_in_two(%StepSpec{command: Pay}),
    do: [
      parent(),
      [
        {Authorize, fields: fn %{parent: p} -> %{amount: p.amount} end, as: :auth},
        {Capture,
         fields: fn scope ->
           %{
             authorization: event(scope, :auth, Authorized).authorization,
             amount: event(scope, :auth, Authorized).amount
           }
         end}
      ]
    ]

  def pay_in_two(spec), do: spec

  # A refund runs as it is, or as two refunds that add up to it.
  def split_refund(%StepSpec{command: Refund}) do
    [
      parent(),
      {[
         {Refund,
          fields: fn %{parent: p, shared: s} -> %{payment: p.payment, amount: s.first} end},
         {Refund,
          fields: fn %{parent: p, shared: s} ->
            %{payment: p.payment, amount: p.amount - s.first}
          end}
       ],
       when: fn %{parent: p} -> p.amount >= 2 end,
       shared: fn %{parent: p} -> %{first: integer(1..(p.amount - 1))} end}
    ]
  end

  def split_refund(spec), do: spec

  # A capture is sent once or twice.
  def twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
  def twice(spec), do: spec

  def add_retry(spec), do: StepSpec.merge(spec, assigns: %{retry: member_of([false, true])})
end

defmodule PropertyDamage.Next.Test.CardPayments.Model do
  @moduledoc false
  # The whole card payment model: every step spec may hold alternatives.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [once: 1, recurse: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.CardPayments.{Functions, Pay, Payments, Refund, Simulator}

  def steps do
    [Pay, {Refund, when: &Refund.possible?/1}]
    |> StepSpec.rewrite(once(&Functions.pay_in_two/1))
    |> StepSpec.rewrite(recurse(&Functions.split_refund/1))
    |> StepSpec.rewrite(once(&Functions.twice/1))
    |> StepSpec.rewrite(&Functions.add_retry/1)
  end

  def simulator, do: Simulator
  def command_sequence_projection, do: Payments
end

defmodule PropertyDamage.Next.Test.CardPayments.PlainModel do
  @moduledoc false
  # Payments and refunds with the retry assign and no alternatives.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.CardPayments.{Functions, Pay, Payments, Refund, Simulator}

  def steps do
    [Pay, {Refund, when: &Refund.possible?/1}]
    |> StepSpec.normalize()
    |> StepSpec.rewrite(&Functions.add_retry/1)
  end

  def simulator, do: Simulator
  def command_sequence_projection, do: Payments
end

defmodule PropertyDamage.Next.Test.CardPayments.Adapter do
  @moduledoc false
  # Runs the card payment commands against an in-memory service started for
  # each execution. Acknowledges the retry assign whenever a call sets it.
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
      Agent.start(fn -> %{payments: 0, authorizations: [], captured: MapSet.new()} end)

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
    if Map.get(assigns, :retry), do: Runtime.ack(context.runtime, :retry)
    answer = Agent.get_and_update(context.service, &answer(command, &1, context.fault))

    if is_pid(context.recorder),
      do: send(context.recorder, {:card_call, command, assigns, answer})

    answer
  end

  defp answer(%Pay{amount: amount}, service, _fault) do
    {id, service} = mint_payment(service)
    {{:ok, [%Paid{amount: amount, payment: id}]}, service}
  end

  defp answer(%Authorize{amount: amount}, service, _fault) do
    id = "auth-#{length(service.authorizations) + 1}"

    {{:ok, [%Authorized{amount: amount, authorization: id}]},
     %{service | authorizations: service.authorizations ++ [id]}}
  end

  defp answer(%Capture{}, service, :declined_capture),
    do: {{:error, :capture_declined}, service}

  defp answer(%Capture{authorization: id, amount: amount}, service, fault) do
    if MapSet.member?(service.captured, id) and fault != :repeated_capture do
      {{:ok, []}, service}
    else
      booked = if fault == :previous_authorization, do: previous(service, id), else: id
      {payment, service} = mint_payment(%{service | captured: MapSet.put(service.captured, id)})

      {{:ok,
        [
          %Captured{authorization: booked, amount: amount},
          %Paid{amount: amount, payment: payment}
        ]}, service}
    end
  end

  defp answer(%Refund{payment: id, amount: amount}, service, _fault),
    do: {{:ok, [%Refunded{payment: id, amount: amount}]}, service}

  defp answer(other, service, _fault), do: {{:error, {:unexpected_command, other}}, service}

  defp mint_payment(service) do
    count = service.payments + 1
    {"pay-#{count}", %{service | payments: count}}
  end

  # The authorization minted just before `id`, or `id` when it is the first.
  defp previous(%{authorizations: authorizations}, id) do
    case Enum.find_index(authorizations, &(&1 == id)) do
      index when is_integer(index) and index > 0 -> Enum.at(authorizations, index - 1)
      _first -> id
    end
  end
end
