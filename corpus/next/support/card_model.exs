# A card payment model whose steps use every form at once, and an in-memory
# card service to run it against. A payment runs as it is or as an
# authorization and a capture, a refund may split in two at any depth, a
# capture may be sent twice, and every leaf carries a retry assign. The
# model holds no check that would catch a wrong answer: only its
# predictions say what the service should answer.
#
# The service mints its own ids, counted from 1 in each execution
# (`"pay-1"`, `"auth-1"`, ...), so two executions of one plan answer the
# same events. The entry's `:bug` selects a faulty service:
#
#   * `:repeated_capture`: a second capture of an authorization captures
#     again, answering as a first capture does
#   * `:previous_authorization`: a first capture of an authorization is
#     booked against the authorization minted just before it, when there
#     is one, and its `Captured` names that one
#   * `:stale_capture`: a first capture of an authorization other than the
#     one minted last is refused with `{:error, {:stale_capture, id}}`
#
# Each time one of these paths changes an answer, the service records it in
# the fire log.

defmodule Corpus.Next.Card.Events do
  @moduledoc "What happened at the card service."

  defmodule Paid do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    # The service mints the payment's id.
    defstruct [:amount, payment: external()]
  end

  defmodule Refunded do
    @moduledoc false
    defstruct [:payment, :amount]
  end

  defmodule Authorized do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    # The service mints the authorization's id.
    defstruct [:amount, authorization: external()]
  end

  defmodule Captured do
    @moduledoc false
    defstruct [:authorization, :amount]
  end
end

defmodule Corpus.Next.Card.Pay do
  @moduledoc "Pay an amount from 1 to 20."
  use PropertyDamage.Next.Command
  defstruct [:amount]

  # Amounts stay small, so a split refund stays well under the depth limit.
  def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
end

defmodule Corpus.Next.Card.Refund do
  @moduledoc """
  Refund part or all of a payment that still has an amount left: an amount
  from 1 up to what is left. A field the step writes in `fields:` replaces
  the one drawn here.
  """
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

defmodule Corpus.Next.Card.Authorize do
  @moduledoc "Authorize an amount. Only a step's fields set it."
  use PropertyDamage.Next.Command
  defstruct [:amount]
end

defmodule Corpus.Next.Card.Capture do
  @moduledoc "Capture an authorization. Only a step's fields set it."
  use PropertyDamage.Next.Command
  defstruct [:authorization, :amount]
end

defmodule Corpus.Next.Card.Simulator do
  @moduledoc "Predicts the events of a command before any service exists."
  @behaviour PropertyDamage.Model.Simulator

  alias Corpus.Next.Card.Events.{Authorized, Captured, Paid, Refunded}
  alias Corpus.Next.Card.{Authorize, Capture, Pay, Refund}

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

defmodule Corpus.Next.Card.Payments do
  @moduledoc """
  Tracks each payment's amount left to refund, the payments in order, and the
  authorizations captured. It declares no check.
  """
  use PropertyDamage.Model.Projection

  alias Corpus.Next.Card.Events.{Captured, Paid, Refunded}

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

defmodule Corpus.Next.Card.Functions do
  @moduledoc "The functions that rewrite the steps of `Corpus.Next.Card.Model`."
  import PropertyDamage.Next.StepSpec, only: [parent: 0]
  import PropertyDamage.Next.Command, only: [event: 3]
  import PropertyDamage.Next.Gen, only: [integer: 1, member_of: 1]

  alias Corpus.Next.Card.Events.Authorized
  alias Corpus.Next.Card.{Authorize, Capture, Pay, Refund}
  alias PropertyDamage.Next.StepSpec

  @doc "A payment runs as it is, or as an authorization and a capture."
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

  @doc "A refund runs as it is, or as two refunds that add up to it."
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

  @doc "A capture is sent once or twice."
  def twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
  def twice(spec), do: spec

  @doc "Every leaf carries a retry assign."
  def add_retry(spec), do: StepSpec.merge(spec, assigns: %{retry: member_of([false, true])})
end

defmodule Corpus.Next.Card.Model do
  @moduledoc """
  The whole card payment model: a payment runs as it is or as an
  authorization and a capture, a refund splits at any depth, and a capture
  is sent once or twice. Every leaf carries a retry assign.
  """
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [once: 1, recurse: 1]

  alias Corpus.Next.Card.{Functions, Pay, Payments, Refund, Simulator}
  alias PropertyDamage.Next.StepSpec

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

defmodule Corpus.Next.Card.Service do
  @moduledoc """
  An in-memory card service. Started with `bug: nil` it answers as
  `Corpus.Next.Card.Simulator` predicts. See the header of this file for the
  bugs behind the switch.

  Options: `:bug` (default `nil`) and `:fire_log`.
  """

  use Agent

  alias Corpus.Next.Card.Events.{Authorized, Captured, Paid}
  alias PropertyDamage.Corpus.FireLog

  @doc "Starts a service."
  def start(opts) do
    log = Keyword.get(opts, :fire_log)
    instance = FireLog.started(log)

    Agent.start_link(fn ->
      %{
        bug: Keyword.get(opts, :bug),
        log: log,
        instance: instance,
        payments: 0,
        authorizations: [],
        captured: MapSet.new()
      }
    end)
  end

  @doc "Stops the service."
  def stop(service), do: Agent.stop(service)

  @doc "Accepts a payment of `amount`; returns its `Paid` event."
  def pay(service, amount), do: Agent.get_and_update(service, &do_pay(&1, amount))

  @doc "Authorizes `amount`; returns its `Authorized` event."
  def authorize(service, amount), do: Agent.get_and_update(service, &do_authorize(&1, amount))

  @doc "Captures authorization `id`; returns the events or a refusal."
  def capture(service, id, amount), do: Agent.get_and_update(service, &do_capture(&1, id, amount))

  defp do_pay(state, amount) do
    {payment, state} = mint_payment(state)
    {{:ok, [%Paid{amount: amount, payment: payment}]}, state}
  end

  defp do_authorize(state, amount) do
    id = "auth-#{length(state.authorizations) + 1}"

    {{:ok, [%Authorized{amount: amount, authorization: id}]},
     %{state | authorizations: state.authorizations ++ [id]}}
  end

  defp do_capture(state, id, amount) do
    first? = not MapSet.member?(state.captured, id)

    cond do
      not first? and state.bug == :repeated_capture ->
        FireLog.fired(state.log, state.instance)
        book(state, id, id, amount)

      not first? ->
        {{:ok, []}, state}

      state.bug == :stale_capture and id != List.last(state.authorizations) ->
        FireLog.fired(state.log, state.instance)
        {{:error, {:stale_capture, id}}, state}

      state.bug == :previous_authorization and previous(state, id) != id ->
        FireLog.fired(state.log, state.instance)
        book(state, id, previous(state, id), amount)

      true ->
        book(state, id, id, amount)
    end
  end

  # Books a payment for the capture of `id`, naming `booked` in the event.
  defp book(state, id, booked, amount) do
    {payment, state} = mint_payment(%{state | captured: MapSet.put(state.captured, id)})

    {{:ok,
      [
        %Captured{authorization: booked, amount: amount},
        %Paid{amount: amount, payment: payment}
      ]}, state}
  end

  defp mint_payment(state) do
    count = state.payments + 1
    {"pay-#{count}", %{state | payments: count}}
  end

  # The authorization minted just before `id`, or `id` when it is the first.
  defp previous(%{authorizations: authorizations}, id) do
    case Enum.find_index(authorizations, &(&1 == id)) do
      index when is_integer(index) and index > 0 -> Enum.at(authorizations, index - 1)
      _first -> id
    end
  end
end

defmodule Corpus.Next.Card.Adapter do
  @moduledoc """
  Runs the card commands against a `Corpus.Next.Card.Service` started with
  the entry's `:bug` and `:fire_log`, taken from the run's config. It
  acknowledges the retry assign whenever a call sets it.
  """
  @behaviour PropertyDamage.Next.Adapter

  alias Corpus.Next.Card.Events.Refunded
  alias Corpus.Next.Card.{Authorize, Capture, Pay, Refund, Service}
  alias PropertyDamage.Next.Runtime

  @impl true
  def setup(config, runtime) do
    {:ok, service} = Service.start(bug: config[:bug], fire_log: config[:fire_log])
    {:ok, %{service: service, runtime: runtime}}
  end

  @impl true
  def teardown(%{service: service}) do
    if Process.alive?(service), do: Service.stop(service)
    :ok
  end

  @impl true
  def execute(command, assigns, context) do
    if Map.get(assigns, :retry), do: Runtime.ack(context.runtime, :retry)
    call(command, context.service)
  end

  defp call(%Pay{amount: amount}, service), do: Service.pay(service, amount)
  defp call(%Authorize{amount: amount}, service), do: Service.authorize(service, amount)

  defp call(%Capture{authorization: id, amount: amount}, service),
    do: Service.capture(service, id, amount)

  defp call(%Refund{payment: id, amount: amount}, _service),
    do: {:ok, [%Refunded{payment: id, amount: amount}]}

  defp call(other, _service), do: {:error, {:unexpected_command, other}}
end
