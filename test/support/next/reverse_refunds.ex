# A payment model whose refunds mint an id that later commands name, and a
# payment service to run it against.
#
# A payment mints its id. A refund picks a payment with an amount left and
# refunds at most what is left in its lane's own predicted state; the
# service books it with a refund id it mints, or refuses it with an event
# that carries no refund id when too little is left. A reversal names a
# booked refund by its id and mints a reversal id; a confirmation names a
# reversal by its id. So in a plan with two lanes that refund the same
# payment, a lane can draw a reversal of a refund it predicted booked while
# the other lane's refund, run first, leaves too little: in the order the
# leaves run, that refund is refused and mints no id.
#
# The simulator is total: it predicts a refund refused when too little is
# left, a reversal refused when its refund is not open, and a confirmation
# refused when its reversal is not open, each with its own event. The model
# holds no check.
#
# The service mints its ids, counted from 1 in each execution, so two
# executions of one plan answer the same events. Its config keys:
#
#   * `:fault` - `:omit_refund_id` books a refund as the correct service
#     does but answers `Refunded` with a `nil` refund id. Without the key
#     the service is correct
#   * `:recorder` - a pid that receives `{:reverse_call, command, assigns}`
#     for each call of `execute/3`

defmodule PropertyDamage.Next.Test.ReverseRefunds.Paid do
  @moduledoc false
  import PropertyDamage, only: [external: 0]
  defstruct [:amount, payment: external()]
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Refunded do
  @moduledoc false
  import PropertyDamage, only: [external: 0]
  defstruct [:payment, :amount, refund: external()]
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.RefundRefused do
  @moduledoc false
  defstruct [:payment, :amount]
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Reversed do
  @moduledoc false
  import PropertyDamage, only: [external: 0]
  defstruct [:refund, reversal: external()]
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.ReverseRefused do
  @moduledoc false
  defstruct [:refund]
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Confirmed do
  @moduledoc false
  defstruct [:reversal]
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.ConfirmRefused do
  @moduledoc false
  defstruct [:reversal]
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Pay do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..10)}, fields)
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Refund do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:payment, :amount]

  def possible?(%{state: state}), do: refundable(state) != []

  def refundable(state), do: for(id <- state.order, state.left[id] > 0, do: id)

  def generator(state, fields) do
    drawn =
      case refundable(state) do
        [] ->
          %{}

        ids ->
          %{
            payment: member_of(ids),
            amount: from(:payment, fn id -> integer(1..state.left[id]) end)
          }
      end

    Map.merge(drawn, fields)
  end
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Reverse do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:refund]

  def possible?(%{state: state}), do: state.refunds != []

  def generator(state, fields) do
    drawn = if state.refunds == [], do: %{}, else: %{refund: member_of(state.refunds)}
    Map.merge(drawn, fields)
  end
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Confirm do
  @moduledoc false
  use PropertyDamage.Next.Command
  defstruct [:reversal]

  def possible?(%{state: state}), do: state.reversals != []

  def generator(state, fields) do
    drawn = if state.reversals == [], do: %{}, else: %{reversal: member_of(state.reversals)}
    Map.merge(drawn, fields)
  end
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Simulator do
  @moduledoc false
  # Total: each command is predicted from what the given state holds.
  @behaviour PropertyDamage.Model.Simulator

  alias PropertyDamage.Next.Test.ReverseRefunds.{
    Confirm,
    Confirmed,
    ConfirmRefused,
    Paid,
    Pay,
    Refund,
    Refunded,
    RefundRefused,
    Reverse,
    Reversed,
    ReverseRefused
  }

  @impl true
  def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

  def simulate(%Refund{payment: id, amount: amount}, state) do
    case Map.get(state.left, id) do
      left when is_integer(left) and amount <= left -> [%Refunded{payment: id, amount: amount}]
      _too_little -> [%RefundRefused{payment: id, amount: amount}]
    end
  end

  def simulate(%Reverse{refund: refund}, state) do
    if refund in state.refunds,
      do: [%Reversed{refund: refund}],
      else: [%ReverseRefused{refund: refund}]
  end

  def simulate(%Confirm{reversal: reversal}, state) do
    if reversal in state.reversals,
      do: [%Confirmed{reversal: reversal}],
      else: [%ConfirmRefused{reversal: reversal}]
  end
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Books do
  @moduledoc false
  # Each payment's amount left, the payments in order, the refunds open to
  # reverse and the reversals open to confirm. It declares no check.
  use PropertyDamage.Model.Projection

  alias PropertyDamage.Next.Test.ReverseRefunds.{Confirmed, Paid, Refunded, Reversed}

  @impl true
  def init, do: %{left: %{}, order: [], refunds: [], reversals: []}

  @impl true
  def apply(state, %Paid{payment: id, amount: amount}),
    do: %{state | left: Map.put(state.left, id, amount), order: state.order ++ [id]}

  def apply(state, %Refunded{payment: id, amount: amount, refund: refund}),
    do: %{
      state
      | left: Map.update(state.left, id, 0, &(&1 - amount)),
        refunds: state.refunds ++ [refund]
    }

  def apply(state, %Reversed{refund: refund, reversal: reversal}),
    do: %{
      state
      | refunds: List.delete(state.refunds, refund),
        reversals: state.reversals ++ [reversal]
    }

  def apply(state, %Confirmed{reversal: reversal}),
    do: %{state | reversals: List.delete(state.reversals, reversal)}

  def apply(state, _event), do: state
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Model do
  @moduledoc false
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.ReverseRefunds

  def steps do
    StepSpec.normalize([
      {ReverseRefunds.Pay, weight: 2},
      {ReverseRefunds.Refund, weight: 3, when: &ReverseRefunds.Refund.possible?/1},
      {ReverseRefunds.Reverse, weight: 3, when: &ReverseRefunds.Reverse.possible?/1},
      {ReverseRefunds.Confirm, weight: 3, when: &ReverseRefunds.Confirm.possible?/1}
    ])
  end

  def simulator, do: ReverseRefunds.Simulator
  def command_sequence_projection, do: ReverseRefunds.Books
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Adapter do
  @moduledoc false
  # See the header of this file for the config keys.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Test.ReverseRefunds.{
    Confirm,
    Confirmed,
    ConfirmRefused,
    Paid,
    Pay,
    Refund,
    Refunded,
    RefundRefused,
    Reverse,
    Reversed,
    ReverseRefused
  }

  @impl true
  def setup(config, _runtime) do
    {:ok, service} =
      Agent.start(fn ->
        %{count: 0, left: %{}, refunds: MapSet.new(), reversals: MapSet.new()}
      end)

    {:ok,
     %{service: service, fault: Map.get(config, :fault), recorder: Map.get(config, :recorder)}}
  end

  @impl true
  def teardown(%{service: service}) do
    if Process.alive?(service), do: Agent.stop(service)
    :ok
  end

  @impl true
  def execute(command, assigns, context) do
    if is_pid(context.recorder), do: send(context.recorder, {:reverse_call, command, assigns})
    Agent.get_and_update(context.service, &answer(command, &1, context.fault))
  end

  defp answer(%Pay{amount: amount}, service, _fault) do
    {id, service} = mint(service, "pay")

    {{:ok, [%Paid{amount: amount, payment: id}]},
     %{service | left: Map.put(service.left, id, amount)}}
  end

  defp answer(%Refund{payment: id, amount: amount}, service, fault) do
    left = Map.get(service.left, id)

    if is_integer(left) and amount <= left do
      {refund, service} = mint(service, "refund")

      service = %{
        service
        | left: Map.put(service.left, id, left - amount),
          refunds: MapSet.put(service.refunds, refund)
      }

      answered = if fault == :omit_refund_id, do: nil, else: refund
      {{:ok, [%Refunded{payment: id, amount: amount, refund: answered}]}, service}
    else
      {{:ok, [%RefundRefused{payment: id, amount: amount}]}, service}
    end
  end

  defp answer(%Reverse{refund: refund}, service, _fault) do
    if MapSet.member?(service.refunds, refund) do
      {reversal, service} = mint(service, "reversal")

      service = %{
        service
        | refunds: MapSet.delete(service.refunds, refund),
          reversals: MapSet.put(service.reversals, reversal)
      }

      {{:ok, [%Reversed{refund: refund, reversal: reversal}]}, service}
    else
      {{:ok, [%ReverseRefused{refund: refund}]}, service}
    end
  end

  defp answer(%Confirm{reversal: reversal}, service, _fault) do
    if MapSet.member?(service.reversals, reversal) do
      {{:ok, [%Confirmed{reversal: reversal}]},
       %{service | reversals: MapSet.delete(service.reversals, reversal)}}
    else
      {{:ok, [%ConfirmRefused{reversal: reversal}]}, service}
    end
  end

  defp answer(other, service, _fault), do: {{:error, {:unexpected_command, other}}, service}

  defp mint(service, prefix) do
    count = service.count + 1
    {"#{prefix}-#{count}", %{service | count: count}}
  end
end

defmodule PropertyDamage.Next.Test.ReverseRefunds.Expected do
  @moduledoc false
  # What a test computes on its own about a plan with two lanes whose
  # leaves never yield: which lane leaves name a value that their own
  # lane's earlier leaf does not mint in the order the leaves run, and the
  # events of every other lane leaf predicted in that order without them.
  #
  # The lane leaves run in the order of their first points
  # (`LanePredictions.first_points/1`), from the predicted state after the
  # prefix. A lane leaf is skipped when its command or assigns hold a
  # placeholder of a lane leaf that is skipped, or of a lane leaf whose
  # events, predicted in that order, hold no value at the placeholder's
  # place. A skipped leaf predicts nothing and changes no state.

  alias PropertyDamage.Next.Placeholder
  alias PropertyDamage.Next.Test.LanePredictions

  @doc """
  `%{order: keys, skipped: keys, predicted: map}` for `plan`: the lane leaf
  keys in run order, the skipped ones in run order, and the events of each
  lane leaf not skipped, as a map from leaf key to events.
  """
  def lanes(model, plan) do
    projection = model.command_sequence_projection()
    order = LanePredictions.first_points(plan)
    lane_keys = MapSet.new(order)

    {skipped, predicted, _state} =
      Enum.reduce(order, {[], %{}, LanePredictions.after_prefix(model, plan)}, fn key,
                                                                                  {skipped,
                                                                                   predicted,
                                                                                   state} ->
        leaf = LanePredictions.leaf(plan, key)

        named =
          [leaf.command, leaf.assigns]
          |> placeholders()
          |> Enum.filter(&MapSet.member?(lane_keys, &1.step))

        if Enum.any?(named, &(&1.step in skipped or not minted?(&1, predicted))) do
          {[key | skipped], predicted, state}
        else
          events = LanePredictions.predict(model, plan, leaf, state)

          {skipped, Map.put(predicted, key, events),
           Enum.reduce(events, state, &projection.apply(&2, &1))}
        end
      end)

    %{order: order, skipped: Enum.reverse(skipped), predicted: predicted}
  end

  @doc "Every placeholder held anywhere in `term`."
  def placeholders(%Placeholder{} = placeholder), do: [placeholder]

  def placeholders(%_{} = struct),
    do: struct |> Map.from_struct() |> Map.values() |> placeholders()

  def placeholders(%{} = map), do: map |> Map.values() |> placeholders()
  def placeholders(list) when is_list(list), do: Enum.flat_map(list, &placeholders/1)

  def placeholders(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> placeholders()

  def placeholders(_other), do: []

  # Whether the events predicted for the placeholder's leaf hold it at its
  # place.
  defp minted?(%Placeholder{step: key, event_index: index, path: path} = placeholder, predicted) do
    with {:ok, events} <- Map.fetch(predicted, key),
         event when not is_nil(event) <- Enum.at(events, index) do
      dig(event, path) == {:ok, placeholder}
    else
      _missing -> false
    end
  end

  defp dig(value, []), do: {:ok, value}

  defp dig(%{} = map, [field | rest]) do
    case Map.fetch(map, field) do
      {:ok, inner} -> dig(inner, rest)
      :error -> :error
    end
  end

  defp dig(list, [position | rest]) when is_list(list) and is_integer(position) do
    case Enum.fetch(list, position) do
      {:ok, inner} -> dig(inner, rest)
      :error -> :error
    end
  end

  defp dig(_value, _path), do: :error
end
