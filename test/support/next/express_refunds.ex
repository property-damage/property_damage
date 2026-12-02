# A payment model whose refunds split in two at any depth, and an
# in-memory payment service to run it against. A payment gets at most one
# refund step, so three refunds of one payment come only from a refund
# whose split has a half that split again: a leaf two levels below its
# step. A later function lets every refund, at every level, go the
# express way.
#
# The service mints payment ids counted from 1 in each execution
# (`"pay-1"`, `"pay-2"`, ...), so two executions of one plan answer the
# same events, and it answers as the simulator predicts. With the
# adapter's `:fault` config key set to `:express_limit`, it refuses a third
# express refund of one payment with `{:error, {:express_limit, payment}}`.

defmodule PropertyDamage.Next.Test.ExpressRefunds.Paid do
  @moduledoc false
  import PropertyDamage, only: [external: 0]
  # The service mints the payment's id.
  defstruct [:amount, payment: external()]
end

defmodule PropertyDamage.Next.Test.ExpressRefunds.Refunded do
  @moduledoc false
  defstruct [:payment, :amount]
end

defmodule PropertyDamage.Next.Test.ExpressRefunds.Pay do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..1_000)}, fields)
end

defmodule PropertyDamage.Next.Test.ExpressRefunds.Refund do
  @moduledoc false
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

  # A step draws the payment and an amount below the payment's; an entry of
  # a split names both through its fields. Without a later function a
  # refund is never express.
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

defmodule PropertyDamage.Next.Test.ExpressRefunds.Simulator do
  @moduledoc false
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.ExpressRefunds.{Paid, Pay, Refund, Refunded}

  @impl true
  def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

  def simulate(%Refund{payment: id, amount: amount}, _state),
    do: [%Refunded{payment: id, amount: amount}]
end

defmodule PropertyDamage.Next.Test.ExpressRefunds.Payments do
  @moduledoc false
  # Each payment's amount and the amount refunded so far, and the payments
  # in order. It declares no check.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.ExpressRefunds.{Paid, Refunded}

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

defmodule PropertyDamage.Next.Test.ExpressRefunds.Functions do
  @moduledoc false
  import PropertyDamage.Next.StepSpec, only: [parent: 0]
  import PropertyDamage.Next.Gen, only: [integer: 1, member_of: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.ExpressRefunds.Refund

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

  # Any refund may go the express way. An entry of a split names its
  # fields with a function, which a fields: map given to StepSpec.merge/2
  # would replace, so the function is wrapped to add the express field to
  # what it returns.
  def express(%StepSpec{command: Refund, fields: fields} = spec) when is_function(fields, 1),
    do:
      StepSpec.merge(spec,
        fields: fn pd -> Map.put(fields.(pd), :express, member_of([false, true])) end
      )

  def express(%StepSpec{command: Refund} = spec),
    do: StepSpec.merge(spec, fields: %{express: member_of([false, true])})

  def express(spec), do: spec
end

defmodule PropertyDamage.Next.Test.ExpressRefunds.Model do
  @moduledoc false
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [recurse: 1]

  alias PropertyDamage.Next.StepSpec

  alias PropertyDamage.Next.Test.ExpressRefunds.{
    Functions,
    Pay,
    Payments,
    Refund,
    Simulator
  }

  def steps do
    [{Pay, weight: 2}, {Refund, weight: 3, when: &Refund.possible?/1}]
    |> StepSpec.rewrite(recurse(&Functions.split_refund/1))
    |> StepSpec.rewrite(&Functions.express/1)
  end

  def simulator, do: Simulator
  def command_sequence_projection, do: Payments
end

defmodule PropertyDamage.Next.Test.ExpressRefunds.Adapter do
  @moduledoc false
  # Runs the payment commands against an in-memory service started for each
  # execution.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.ExpressRefunds.{Paid, Pay, Refund, Refunded}

  @impl true
  def setup(config, _runtime) do
    {:ok, service} = Agent.start(fn -> %{payments: 0, express: %{}} end)
    {:ok, %{service: service, fault: Map.get(config, :fault)}}
  end

  @impl true
  def teardown(%{service: service}) do
    if Process.alive?(service), do: Agent.stop(service)
    :ok
  end

  @impl true
  def execute(command, _assigns, context),
    do: Agent.get_and_update(context.service, &answer(command, &1, context.fault))

  defp answer(%Pay{amount: amount}, service, _fault) do
    count = service.payments + 1
    {{:ok, [%Paid{amount: amount, payment: "pay-#{count}"}]}, %{service | payments: count}}
  end

  defp answer(%Refund{payment: id, amount: amount, express: express}, service, fault) do
    taken = Map.get(service.express, id, 0)

    cond do
      express == true and fault == :express_limit and taken >= 2 ->
        {{:error, {:express_limit, id}}, service}

      express == true ->
        {{:ok, [%Refunded{payment: id, amount: amount}]},
         %{service | express: Map.put(service.express, id, taken + 1)}}

      true ->
        {{:ok, [%Refunded{payment: id, amount: amount}]}, service}
    end
  end

  defp answer(other, service, _fault), do: {{:error, {:unexpected_command, other}}, service}
end
