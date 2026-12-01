defmodule PropertyDamage.Next.StepLeavesExecutionTest do
  # A step whose spec has alternatives runs as its leaves: each leaf is one
  # call of execute/3, in order, with the leaf's command and merged assigns,
  # and its real events are stored under the leaf's key, so a later leaf or
  # step receives the value the system minted for it. The drawn parent of an
  # expanded step is sent only as a leaf. The checks run once per leaf, and
  # a failing leaf fails the run at its step.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Placeholder}

  alias PropertyDamage.Next.Test.CardPayments.{
    Adapter,
    Authorize,
    Authorized,
    Capture,
    Model,
    Paid,
    Pay,
    PlainModel,
    Refund
  }

  @moduletag timeout: 120_000

  @seeds 1..24
  @max_steps 12

  defmodule LeafChecks do
    @moduledoc false
    # Tells the test process each command its checks ran for.
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state

    @check every: PropertyDamage.Next.Test.CardPayments.Capture
    def capture_checked(_state, command) do
      send(self(), {:checked, command})
      true
    end

    @check every: PropertyDamage.Next.Test.CardPayments.Pay
    def pay_checked(_state, command) do
      send(self(), {:checked, command})
      true
    end
  end

  defmodule CheckedModel do
    @moduledoc false
    # The card payment model with checks on every capture and every payment.
    use PropertyDamage.Next.Model

    def steps, do: PropertyDamage.Next.Test.CardPayments.Model.steps()
    def simulator, do: PropertyDamage.Next.Test.CardPayments.Model.simulator()

    def command_sequence_projection,
      do: PropertyDamage.Next.Test.CardPayments.Model.command_sequence_projection()

    def check_projections, do: [PropertyDamage.Next.StepLeavesExecutionTest.LeafChecks]
  end

  defp run(seed, opts \\ []) do
    [
      model: Model,
      adapter: Adapter,
      config: %{recorder: self()},
      seed: seed,
      max_steps: @max_steps,
      max_plans: 1,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp plan(model \\ Model, seed), do: Next.plan(model, seed, max_steps: @max_steps)

  # The commands a step sends: its leaves, or the step itself.
  defp leaves(%{leaves: nil} = step),
    do: [%{key: step.key, command: step.command, assigns: step.assigns}]

  defp leaves(%{leaves: leaves}), do: leaves

  defp plan_leaves(plan), do: Enum.flat_map(plan.steps, &leaves/1)

  defp expanded?(step), do: match?([_, _ | _], leaves(step))

  defp calls do
    receive do
      {:card_call, command, assigns, answer} -> [{command, assigns, answer} | calls()]
    after
      0 -> []
    end
  end

  defp checked do
    receive do
      {:checked, command} -> [command | checked()]
    after
      0 -> []
    end
  end

  # The real events of each leaf, by leaf key, from the calls in leaf order.
  defp answers(leaves, calls) do
    leaves
    |> Enum.zip(calls)
    |> Map.new(fn {leaf, {_command, _assigns, {:ok, events}}} -> {leaf.key, events} end)
  end

  # `term` with each placeholder replaced by the value at its place in the
  # real events.
  defp concrete(%Placeholder{step: key, event_index: index, path: path}, answers),
    do: answers |> Map.fetch!(key) |> Enum.at(index) |> get_in(Enum.map(path, &Access.key/1))

  defp concrete(%module{} = struct, answers),
    do:
      struct(module, Map.new(Map.from_struct(struct), fn {k, v} -> {k, concrete(v, answers)} end))

  defp concrete(other, _answers), do: other

  defp nested?({inner, position}) when is_tuple(inner) and is_integer(position), do: true
  defp nested?(_key), do: false

  defp step_of({inner, position}) when is_tuple(inner) and is_integer(position),
    do: step_of(inner)

  defp step_of(key), do: key

  describe "each leaf is one call" do
    test "the calls are the plan's leaves in order, each with its command and merged assigns" do
      expanded =
        for seed <- @seeds, reduce: 0 do
          count ->
            assert {:ok, _report} = run(seed), "seed #{seed}"
            plan = plan(seed)
            leaves = plan_leaves(plan)
            calls = calls()

            assert length(calls) == length(leaves), "seed #{seed}"
            answers = answers(leaves, calls)

            for {leaf, {command, assigns, _answer}} <- Enum.zip(leaves, calls) do
              assert command == concrete(leaf.command, answers),
                     "seed #{seed}, #{inspect(leaf.key)}"

              assert assigns == leaf.assigns, "seed #{seed}, #{inspect(leaf.key)}"
            end

            count + Enum.count(plan.steps, &expanded?/1)
        end

      IO.puts("steps of more than one leaf over seeds #{inspect(@seeds)}: #{expanded}")
      assert expanded > 0
      assert Enum.any?(PropertyDamage.Next.Model.specs!(Model), &(&1.alternatives != []))
    end

    test "the drawn payment of a step run as an authorization and a capture is never sent" do
      replaced =
        for seed <- @seeds, reduce: 0 do
          count ->
            assert {:ok, _report} = run(seed)
            plan = plan(seed)
            sent = for {%Pay{} = pay, _assigns, _answer} <- calls(), do: pay
            pay_leaves = for %{command: %Pay{}} = leaf <- plan_leaves(plan), do: leaf

            assert length(sent) == length(pay_leaves), "seed #{seed}"

            count +
              Enum.count(plan.steps, fn step ->
                match?(%Pay{}, step.command) and
                  Enum.all?(leaves(step), &(not match?(%Pay{}, &1.command)))
              end)
        end

      IO.puts("payment steps sent only as an authorization and captures: #{replaced}")
      assert replaced > 0
    end

    test "a capture receives the authorization its own authorize leaf minted" do
      captures =
        for seed <- @seeds,
            assert({:ok, _report} = run(seed)),
            plan = plan(seed),
            calls = calls(),
            answers = answers(plan_leaves(plan), calls),
            step <- plan.steps,
            {%{command: %Capture{}} = leaf, index} <- Enum.with_index(leaves(step)),
            {_command, _assigns, _answer} = call <- [call_of(plan, calls, leaf.key)] do
          authorize = Enum.find(Enum.take(leaves(step), index), &match?(%Authorize{}, &1.command))
          assert %Placeholder{step: own} = leaf.command.authorization
          assert own == authorize.key

          [%Authorized{authorization: minted}] = Map.fetch!(answers, authorize.key)
          {%Capture{authorization: sent}, _assigns, _answer} = call
          assert is_binary(sent)
          assert sent == minted, "seed #{seed}, #{inspect(leaf.key)}"
          leaf.key
        end

      IO.puts("capture leaves checked: #{length(captures)}")
      assert captures != []
    end

    test "a refund of a payment minted inside an expanded step receives the real payment id" do
      refunds =
        for seed <- @seeds,
            assert({:ok, _report} = run(seed)),
            plan = plan(seed),
            calls = calls(),
            answers = answers(plan_leaves(plan), calls),
            %{command: %Refund{payment: %Placeholder{step: source}}} = leaf <- plan_leaves(plan),
            nested?(source),
            step_of(source) != step_of(leaf.key) do
          {%Refund{payment: sent}, _assigns, _answer} = call_of(plan, calls, leaf.key)

          %Paid{payment: minted} =
            answers |> Map.fetch!(source) |> Enum.find(&match?(%Paid{}, &1))

          assert is_binary(sent)
          assert sent == minted, "seed #{seed}, #{inspect(leaf.key)}"
          leaf.key
        end

      IO.puts("refunds of a payment minted inside an expanded step: #{length(refunds)}")
      assert refunds != []
    end
  end

  defp capturing?(step), do: Enum.any?(leaves(step), &is_struct(&1.command, Capture))

  defp call_of(plan, calls, key) do
    index = Enum.find_index(plan_leaves(plan), &(&1.key == key))
    Enum.at(calls, index)
  end

  describe "checks" do
    test "a check on a command runs once per leaf of that command, never for a drawn parent" do
      captures =
        for seed <- @seeds, reduce: 0 do
          count ->
            assert {:ok, _report} = run(seed, model: CheckedModel)
            sent = for {command, _assigns, _answer} <- calls(), do: command
            triggering = Enum.filter(sent, &(is_struct(&1, Capture) or is_struct(&1, Pay)))

            assert checked() == triggering, "seed #{seed}"
            count + Enum.count(triggering, &is_struct(&1, Capture))
        end

      IO.puts("capture leaves checked once each: #{captures}")
      assert captures > 0
    end
  end

  describe "a failing leaf" do
    test "an adapter error at the second leaf fails the run at the step, with the adapter's reason" do
      checked =
        for seed <- @seeds,
            plan = plan(seed),
            step = Enum.find(plan.steps, &capturing?/1),
            step != nil do
          assert {:error, %Failure{} = failure} =
                   run(seed, config: %{recorder: self(), fault: :declined_capture})

          assert failure.step == step.key
          assert failure.reason == {:adapter_error, :capture_declined}
          assert [%{command: %Authorize{}}, %{command: %Capture{}} | _] = leaves(step)
          assert [%Capture{} | _] = calls() |> Enum.map(&elem(&1, 0)) |> Enum.reverse()
          seed
        end

      assert checked != []
    end
  end

  describe "run/1 and replay/2" do
    test "replay/2 runs a journal of a model with alternatives, sending the same calls as run/1" do
      for seed <- Enum.take(@seeds, 6) do
        assert {:ok, _report} = run(seed)
        sent = calls()

        assert {:ok, %{plans: 1}} =
                 Next.replay(plan(seed).journal,
                   model: Model,
                   adapter: Adapter,
                   config: %{recorder: self()}
                 )

        assert calls() == sent
      end
    end

    test "a model without alternatives sends each step's command and assigns, as it did before" do
      for seed <- @seeds do
        assert {:ok, _report} = run(seed, model: PlainModel)
        plan = plan(PlainModel, seed)
        calls = calls()

        assert Enum.all?(plan.steps, &(&1.leaves == nil))
        assert length(calls) == length(plan.steps)
        answers = answers(plan.steps, calls)

        for {step, {command, assigns, _answer}} <- Enum.zip(plan.steps, calls) do
          assert command == concrete(step.command, answers)
          assert assigns == step.assigns
        end
      end
    end
  end
end
