# A payment model whose refunds split in two at any depth, and an in-memory
# payment service to run it against. A payment gets at most one refund step,
# so three refunds of one payment come only from a refund whose split has a
# half that split again: a leaf two levels below its step. A refund may go
# the express way at every level, and two models say so differently:
# `Corpus.Next.Express.FieldModel` sets express as a field of the refund
# command, and `Corpus.Next.Express.AssignModel` sets it as an assign of each
# entry of the split.
#
# The service mints payment ids counted from 1 in each execution (`"pay-1"`,
# `"pay-2"`, ...), so two executions of one plan answer the same events, and
# it answers as the simulator predicts. With the entry's `:bug` set to
# `:express_limit`, it refuses a third express refund of one payment with
# `{:error, {:express_limit, payment}}` and records the refusal in the fire
# log.

defmodule Corpus.Next.Express.Events do
  @moduledoc "What happened at the payment service."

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
end

defmodule Corpus.Next.Express.Pay do
  @moduledoc "Pay an amount from 1 to 1000."
  use PropertyDamage.Next.Command
  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..1_000)}, fields)
end

defmodule Corpus.Next.Express.Refund do
  @moduledoc """
  Refund part of a payment that has no refund yet: an amount below the
  payment's. An entry of a split names the payment and the amount through its
  fields. A refund is not express unless a later function says so.
  """
  use PropertyDamage.Next.Command
  defstruct [:payment, :amount, :express]

  def possible?(%{state: state}), do: fresh(state) != []

  @doc "The payments with an amount above 1 and no refund yet, in the order they were made."
  def fresh(state),
    do:
      for(
        id <- state.order,
        state.payments[id].amount > 1,
        state.payments[id].refunded == 0,
        do: id
      )

  def generator(state, fields), do: state |> own(fields) |> Map.merge(fields)

  defp own(_state, %{payment: _, amount: _}), do: %{express: false}

  defp own(state, _fields) do
    %{
      payment: member_of(fresh(state)),
      amount: from(:payment, fn id -> integer(1..(state.payments[id].amount - 1)) end),
      express: false
    }
  end
end

defmodule Corpus.Next.Express.Assigned.Refund do
  @moduledoc """
  Refund part of a payment that has no refund yet, like
  `Corpus.Next.Express.Refund` but without an express field: the express flag
  of a refund is an assign of its leaf, so a plan shows it there and nowhere
  else.
  """
  use PropertyDamage.Next.Command
  defstruct [:payment, :amount]

  alias Corpus.Next.Express

  defdelegate possible?(scope), to: Express.Refund

  def generator(state, fields), do: state |> own(fields) |> Map.merge(fields)

  defp own(_state, %{payment: _, amount: _}), do: %{}

  defp own(state, _fields) do
    %{
      payment: member_of(Express.Refund.fresh(state)),
      amount: from(:payment, fn id -> integer(1..(state.payments[id].amount - 1)) end)
    }
  end
end

defmodule Corpus.Next.Express.Simulator do
  @moduledoc "Predicts the events of a command before any service exists."
  @behaviour PropertyDamage.Model.Simulator

  alias Corpus.Next.Express.Events.{Paid, Refunded}
  alias Corpus.Next.Express.{Assigned, Pay, Refund}

  @impl true
  def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

  def simulate(%Refund{payment: id, amount: amount}, _state),
    do: [%Refunded{payment: id, amount: amount}]

  def simulate(%Assigned.Refund{payment: id, amount: amount}, _state),
    do: [%Refunded{payment: id, amount: amount}]
end

defmodule Corpus.Next.Express.Payments do
  @moduledoc """
  Tracks each payment's amount and the amount refunded so far, and the
  payments in order. It declares no check.
  """
  use PropertyDamage.Model.Projection

  alias Corpus.Next.Express.Events.{Paid, Refunded}

  @impl true
  def init, do: %{payments: %{}, order: []}

  @impl true
  def apply(state, %Paid{payment: id, amount: amount}) do
    payments = Map.put(state.payments, id, %{amount: amount, refunded: 0})
    %{state | payments: payments, order: state.order ++ [id]}
  end

  def apply(state, %Refunded{payment: id, amount: amount}),
    do: update_in(state, [:payments, id, :refunded], &(&1 + amount))

  def apply(state, _event), do: state
end

defmodule Corpus.Next.Express.Functions do
  @moduledoc "The functions that rewrite the steps of the express models."
  import PropertyDamage.Next.StepSpec, only: [parent: 0]
  import PropertyDamage.Next.Gen, only: [integer: 1, member_of: 1]

  alias Corpus.Next.Express.{Assigned, Refund}
  alias PropertyDamage.Next.StepSpec

  @doc "A refund runs as it is, or as two refunds that add up to it."
  def split_refund(%StepSpec{command: Refund}), do: split(Refund, [])
  def split_refund(spec), do: spec

  @doc """
  Like `split_refund/1` for an `Assigned.Refund`, with an express assign on each
  entry of the split.
  """
  def split_refund_with_assign(%StepSpec{command: Assigned.Refund}),
    do: split(Assigned.Refund, assigns: %{express: member_of([false, true])})

  def split_refund_with_assign(spec), do: spec

  @doc """
  Any refund may go the express way. An entry of a split names its fields
  with a function, which a fields: map given to `StepSpec.merge/2` would
  replace, so the function is wrapped to add the express field to what it
  returns.
  """
  def express(%StepSpec{command: Refund, fields: fields} = spec) when is_function(fields, 1),
    do:
      StepSpec.merge(spec,
        fields: fn pd -> Map.put(fields.(pd), :express, member_of([false, true])) end
      )

  def express(%StepSpec{command: Refund} = spec),
    do: StepSpec.merge(spec, fields: %{express: member_of([false, true])})

  def express(spec), do: spec

  defp split(refund, extra) do
    [
      parent(),
      {[
         {refund,
          [fields: fn %{parent: p, shared: s} -> %{payment: p.payment, amount: s.first} end] ++
            extra},
         {refund,
          [
            fields: fn %{parent: p, shared: s} ->
              %{payment: p.payment, amount: p.amount - s.first}
            end
          ] ++ extra}
       ],
       when: fn %{parent: p} -> p.amount >= 2 end,
       shared: fn %{parent: p} -> %{first: integer(1..(p.amount - 1))} end}
    ]
  end
end

defmodule Corpus.Next.Express.FieldModel do
  @moduledoc """
  Pays and refunds, where each refund splits at any depth and every refund
  draws its express flag as a field of the command.
  """
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [recurse: 1]

  alias Corpus.Next.Express.{Functions, Pay, Payments, Refund, Simulator}
  alias PropertyDamage.Next.StepSpec

  def steps do
    [{Pay, weight: 2}, {Refund, weight: 3, when: &Refund.possible?/1}]
    |> StepSpec.rewrite(recurse(&Functions.split_refund/1))
    |> StepSpec.rewrite(&Functions.express/1)
  end

  def simulator, do: Simulator
  def command_sequence_projection, do: Payments
end

defmodule Corpus.Next.Express.AssignModel do
  @moduledoc """
  Pays and refunds, where each refund splits at any depth and each entry of
  a split draws its express flag as an assign. Its refund command has no
  express field, so the service reads the flag from the assigns of the leaf.
  """
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [recurse: 1]

  alias Corpus.Next.Express.{Assigned, Functions, Pay, Payments, Simulator}
  alias PropertyDamage.Next.StepSpec

  def steps do
    [{Pay, weight: 2}, {Assigned.Refund, weight: 3, when: &Assigned.Refund.possible?/1}]
    |> StepSpec.rewrite(recurse(&Functions.split_refund_with_assign/1))
  end

  def simulator, do: Simulator
  def command_sequence_projection, do: Payments
end

defmodule Corpus.Next.Express.Service do
  @moduledoc """
  An in-memory payment service. Started with `bug: nil` it answers as
  `Corpus.Next.Express.Simulator` predicts. With `bug: :express_limit` it
  refuses a third express refund of one payment.

  Options: `:bug` (default `nil`) and `:fire_log`.
  """

  use Agent

  alias Corpus.Next.Express.Events.{Paid, Refunded}
  alias PropertyDamage.Corpus.FireLog

  @doc "Starts a service."
  def start(opts) do
    log = Keyword.get(opts, :fire_log)
    instance = FireLog.started(log)

    Agent.start_link(fn ->
      %{bug: Keyword.get(opts, :bug), log: log, instance: instance, payments: 0, express: %{}}
    end)
  end

  @doc "Stops the service."
  def stop(service), do: Agent.stop(service)

  @doc "Accepts a payment of `amount`; returns its `Paid` event."
  def pay(service, amount) do
    Agent.get_and_update(service, fn state ->
      count = state.payments + 1
      {{:ok, [%Paid{amount: amount, payment: "pay-#{count}"}]}, %{state | payments: count}}
    end)
  end

  @doc "Accepts a refund, express or not; returns its events or a refusal."
  def refund(service, payment, amount, express?) do
    Agent.get_and_update(service, fn state ->
      taken = Map.get(state.express, payment, 0)

      cond do
        express? and state.bug == :express_limit and taken >= 2 ->
          FireLog.fired(state.log, state.instance)
          {{:error, {:express_limit, payment}}, state}

        express? ->
          {{:ok, [%Refunded{payment: payment, amount: amount}]},
           %{state | express: Map.put(state.express, payment, taken + 1)}}

        true ->
          {{:ok, [%Refunded{payment: payment, amount: amount}]}, state}
      end
    end)
  end
end

defmodule Corpus.Next.Express.Adapter do
  @moduledoc """
  Runs the payment commands against a `Corpus.Next.Express.Service` started
  with the entry's `:bug` and `:fire_log`, taken from the run's config. A
  refund is express when its command says so.
  """
  @behaviour PropertyDamage.Next.Adapter

  alias Corpus.Next.Express.{Pay, Refund, Service}

  @impl true
  def setup(config, _runtime) do
    {:ok, service} = Service.start(bug: config[:bug], fire_log: config[:fire_log])
    {:ok, %{service: service}}
  end

  @impl true
  def teardown(%{service: service}) do
    if Process.alive?(service), do: Service.stop(service)
    :ok
  end

  @impl true
  def execute(%Pay{amount: amount}, _assigns, %{service: service}),
    do: Service.pay(service, amount)

  def execute(%Refund{payment: id, amount: amount, express: express}, _assigns, %{
        service: service
      }),
      do: Service.refund(service, id, amount, express == true)
end

defmodule Corpus.Next.Express.AssignAdapter do
  @moduledoc """
  Runs the payment commands against a `Corpus.Next.Express.Service` started
  with the entry's `:bug` and `:fire_log`, taken from the run's config. A
  refund is express when the assigns of its leaf say so, and the adapter
  acknowledges the assign.
  """
  @behaviour PropertyDamage.Next.Adapter

  alias Corpus.Next.Express.{Assigned, Pay, Service}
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
  def execute(%Pay{amount: amount}, _assigns, %{service: service}),
    do: Service.pay(service, amount)

  def execute(%Assigned.Refund{payment: id, amount: amount}, assigns, context) do
    express? = Map.get(assigns, :express) == true
    if express?, do: Runtime.ack(context.runtime, :express)
    Service.refund(context.service, id, amount, express?)
  end
end
