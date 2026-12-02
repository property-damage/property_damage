defmodule PropertyDamage.Next.RunningExamplePlansTest do
  # Plans of a payment model whose steps use every form at once: a payment
  # that may run as an authorization and a capture, a refund split in two at
  # any depth, a capture that may be sent twice, and a retry assign on every
  # leaf. Nothing here runs against a system: each test reads the plans
  # generation builds.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next

  defmodule Paid do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    # The system mints the payment's id.
    defstruct [:amount, payment: external()]
  end

  defmodule Refunded do
    @moduledoc false
    defstruct [:payment, :amount]
  end

  defmodule Authorized do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    # The system mints the authorization's id.
    defstruct [:amount, authorization: external()]
  end

  defmodule Captured do
    @moduledoc false
    defstruct [:authorization, :amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]

    # Amounts stay small, so a split refund stays well under the depth
    # limit: each split lowers the amount, and a refund of at most 20 splits
    # at most 19 levels deep.
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
  end

  defmodule Refund do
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

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:authorization, :amount]
  end

  defmodule Simulator do
    @moduledoc false
    # Predicts each command's events, and tells the test process which
    # command it simulated.
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.RunningExamplePlansTest.{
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
    def simulate(command, state) do
      send(self(), {:simulated, command})
      predict(command, state)
    end

    defp predict(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]

    defp predict(%Refund{payment: id, amount: amount}, _state),
      do: [%Refunded{payment: id, amount: amount}]

    defp predict(%Authorize{amount: amount}, _state), do: [%Authorized{amount: amount}]

    # A capture books a payment once; capturing the same authorization again
    # does nothing.
    defp predict(%Capture{authorization: id, amount: amount}, state) do
      if MapSet.member?(state.captured, id),
        do: [],
        else: [%Captured{authorization: id, amount: amount}, %Paid{amount: amount}]
    end
  end

  defmodule Payments do
    @moduledoc false
    # Each payment's amount left to refund, the payments in order, and the
    # authorizations captured.
    use PropertyDamage.Model.Projection

    alias PropertyDamage.Next.RunningExamplePlansTest.{Captured, Paid, Refunded}

    @impl true
    def init, do: %{payments: %{}, order: [], captured: MapSet.new()}

    @impl true
    def apply(state, %Paid{payment: id, amount: amount}),
      do: %{state | payments: Map.put(state.payments, id, amount), order: state.order ++ [id]}

    def apply(state, %Refunded{payment: id, amount: amount}),
      do: %{state | payments: Map.update!(state.payments, id, &(&1 - amount))}

    def apply(state, %Captured{authorization: id}),
      do: %{state | captured: MapSet.put(state.captured, id)}

    def apply(state, _event), do: state
  end

  defmodule Functions do
    @moduledoc false
    import PropertyDamage.Next.StepSpec, only: [parent: 0]
    import PropertyDamage.Next.Command, only: [event: 3]
    import PropertyDamage.Next.Gen, only: [integer: 1, member_of: 1]

    alias PropertyDamage.Next.RunningExamplePlansTest.{
      Authorize,
      Authorized,
      Capture,
      Pay,
      Refund
    }

    alias PropertyDamage.Next.StepSpec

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
    def split_refund(%StepSpec{command: Refund}), do: split(0)
    def split_refund(spec), do: spec

    # The same split with a second refund one too large.
    def split_refund_one_over(%StepSpec{command: Refund}), do: split(1)
    def split_refund_one_over(spec), do: spec

    defp split(extra) do
      [
        parent(),
        {[
           {Refund,
            fields: fn %{parent: p, shared: s} -> %{payment: p.payment, amount: s.first} end},
           {Refund,
            fields: fn %{parent: p, shared: s} ->
              %{payment: p.payment, amount: p.amount - s.first + extra}
            end}
         ],
         when: fn %{parent: p} -> p.amount >= 2 end,
         shared: fn %{parent: p} -> %{first: integer(1..(p.amount - 1))} end}
      ]
    end

    # A capture is sent once or twice.
    def twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
    def twice(spec), do: spec

    def add_retry(spec), do: StepSpec.merge(spec, assigns: %{retry: member_of([false, true])})
  end

  defmodule ModelBase do
    @moduledoc false
    defmacro __using__(_opts) do
      quote do
        use PropertyDamage.Next.Model

        import PropertyDamage.Next.StepSpec, only: [once: 1, parent: 0, recurse: 1], warn: false

        alias PropertyDamage.Next.RunningExamplePlansTest.{Functions, Pay, Refund}
        alias PropertyDamage.Next.StepSpec

        def simulator, do: PropertyDamage.Next.RunningExamplePlansTest.Simulator
        def command_sequence_projection, do: PropertyDamage.Next.RunningExamplePlansTest.Payments
      end
    end
  end

  defmodule PaymentsModel do
    @moduledoc false
    use PropertyDamage.Next.RunningExamplePlansTest.ModelBase

    def steps do
      [Pay, {Refund, when: &Refund.possible?/1}]
      |> StepSpec.rewrite(once(&Functions.pay_in_two/1))
      |> StepSpec.rewrite(recurse(&Functions.split_refund/1))
      |> StepSpec.rewrite(once(&Functions.twice/1))
      |> StepSpec.rewrite(&Functions.add_retry/1)
    end
  end

  defmodule OneOverModel do
    @moduledoc false
    # The running example whose split refunds one more than its parent.
    use PropertyDamage.Next.RunningExamplePlansTest.ModelBase

    def steps do
      [Pay, {Refund, when: &Refund.possible?/1}]
      |> StepSpec.rewrite(once(&Functions.pay_in_two/1))
      |> StepSpec.rewrite(recurse(&Functions.split_refund_one_over/1))
      |> StepSpec.rewrite(once(&Functions.twice/1))
      |> StepSpec.rewrite(&Functions.add_retry/1)
    end
  end

  defmodule RefundLevelsModel do
    @moduledoc false
    # Refunds split at any depth, and every refund may also run after an
    # authorization of its amount: two recursive functions, so levels of
    # both kinds nest.
    use PropertyDamage.Next.RunningExamplePlansTest.ModelBase

    alias PropertyDamage.Next.RunningExamplePlansTest.Authorize

    def steps do
      [Pay, {Refund, when: &Refund.possible?/1}]
      |> StepSpec.rewrite(recurse(&Functions.split_refund/1))
      |> StepSpec.rewrite(recurse(&authorize_first/1))
    end

    defp authorize_first(%StepSpec{command: Refund}),
      do: [parent(), [{Authorize, fields: fn %{parent: p} -> %{amount: p.amount} end}, parent()]]

    defp authorize_first(spec), do: spec
  end

  @seeds 1..60
  @max_steps 8

  defp leaves(step) do
    case step.leaves do
      nil -> [%{key: step.key, command: step.command, assigns: step.assigns}]
      leaves -> leaves
    end
  end

  defp leaf_keys(plan),
    do: Enum.flat_map(plan.steps, &Enum.map(leaves(&1), fn leaf -> leaf.key end))

  defp simulated do
    receive do
      {:simulated, command} -> [command | simulated()]
    after
      0 -> []
    end
  end

  defp expanded?(plan), do: Enum.any?(plan.steps, &match?([_, _ | _], leaves(&1)))

  defp ancestors({inner, position} = key) when is_tuple(inner) and is_integer(position),
    do: [key | ancestors(inner)]

  defp ancestors(key), do: [key]

  # What a checker independent of generation finds wrong with a plan.
  defp violations(plan) do
    keys = leaf_keys(plan)

    key_violations =
      if Enum.sort(keys) == Enum.sort(Map.keys(plan.predicted)) and
           length(Enum.uniq(keys)) == length(keys),
         do: [],
         else: [{:leaf_keys, keys, Map.keys(plan.predicted)}]

    key_violations ++ Enum.flat_map(plan.steps, &step_violations(&1, plan))
  end

  defp step_violations(step, plan) do
    leaves = leaves(step)
    split_violations(step, leaves) ++ capture_violations(leaves, plan) ++ retry_violations(leaves)
  end

  # The refund leaves of a refund step refund its payment, each at least 1,
  # and add up to the step's amount.
  defp split_violations(%{command: %Refund{payment: payment, amount: amount}} = step, leaves) do
    commands = Enum.map(leaves, & &1.command)

    ok =
      Enum.all?(commands, &match?(%Refund{payment: ^payment, amount: a} when a >= 1, &1)) and
        commands |> Enum.map(& &1.amount) |> Enum.sum() == amount

    if ok, do: [], else: [{:split, step.key, step.command, commands}]
  end

  defp split_violations(_step, _leaves), do: []

  # Each capture carries the authorization and the amount of the event
  # predicted for the authorization of its own sequence.
  defp capture_violations(leaves, plan) do
    by_key = Map.new(leaves, &{&1.key, &1.command})

    leaves
    |> Enum.filter(&match?(%{command: %Capture{}}, &1))
    |> Enum.map(&capture_violation(&1.key, &1.command, by_key, plan))
    |> Enum.reject(&is_nil/1)
  end

  defp capture_violation(key, capture, by_key, plan) do
    authorize_key =
      Enum.find_value(ancestors(key), fn
        {node, 1} -> if match?(%Authorize{}, by_key[{node, 0}]), do: {node, 0}
        _other -> nil
      end)

    predicted = authorize_key && plan.predicted[authorize_key]

    case predicted do
      [%Authorized{authorization: authorization, amount: amount}] ->
        if capture.authorization == authorization and capture.amount == amount,
          do: nil,
          else: {:capture, key, capture, predicted}

      _other ->
        {:capture, key, capture, authorize_key, predicted}
    end
  end

  defp retry_violations(leaves) do
    for %{key: key, assigns: assigns} <- leaves,
        not is_boolean(Map.get(assigns, :retry)),
        do: {:retry, key, assigns}
  end

  defp outcome(model, seed) do
    {:ok, Next.plan(model, seed, max_steps: @max_steps)}
  rescue
    error -> {:raised, error}
  end

  describe "leaf keys and predictions" do
    for {name, model} <- [
          {"the running example", PaymentsModel},
          {"a model with refunds expanded by two recursive functions", RefundLevelsModel}
        ] do
      test "for #{name}, the leaf keys of every plan are the keys of its predictions, " <>
             "simulated in leaf order" do
        model = unquote(model)

        expanded =
          for seed <- @seeds, reduce: 0 do
            count ->
              simulated()
              plan = Next.plan(model, seed, max_steps: @max_steps)
              keys = leaf_keys(plan)

              commands =
                Enum.flat_map(plan.steps, &Enum.map(leaves(&1), fn leaf -> leaf.command end))

              assert Enum.sort(keys) == Enum.sort(Map.keys(plan.predicted)), "seed #{seed}"
              assert length(Enum.uniq(keys)) == length(keys), "seed #{seed}"
              assert simulated() == commands, "seed #{seed}"

              if expanded?(plan), do: count + 1, else: count
          end

        IO.puts("#{unquote(name)}: plans with a step of more than one leaf: #{expanded} of 60")
        assert expanded > 0
      end
    end
  end

  describe "the whole running example" do
    test "no plan of seeds 1..60 fails generation or the checker" do
      results = for seed <- @seeds, do: {seed, outcome(PaymentsModel, seed)}

      failed =
        results
        |> Enum.map(fn
          {seed, {:ok, plan}} -> {seed, violations(plan)}
          {seed, {:raised, error}} -> {seed, [{:raised, Exception.message(error)}]}
        end)
        |> Enum.reject(fn {_seed, problems} -> problems == [] end)

      expanded = Enum.count(for {_seed, {:ok, plan}} <- results, expanded?(plan), do: plan)

      IO.puts(
        "whole model, seeds 1..60, #{@max_steps} slots: failed #{length(failed)} of 60; " <>
          "plans with a step of more than one leaf: #{expanded}"
      )

      assert failed == []
      assert expanded > 0
    end

    test "the checker flags a split whose second refund is one too large" do
      flagged =
        Enum.count(@seeds, fn seed ->
          case outcome(OneOverModel, seed) do
            {:ok, plan} -> violations(plan) != []
            {:raised, _error} -> false
          end
        end)

      IO.puts("split one over, seeds 1..60: flagged #{flagged} of 60")
      assert flagged >= 1
    end
  end
end
