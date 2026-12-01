defmodule PropertyDamage.Next.ShrinkStepAlternativesTest do
  # How the shrink treats a step with alternatives: it lowers the pick of
  # an alternative toward the first one, removes a step together with the
  # later steps that hold a value one of its leaves minted, and keeps a step
  # whose nested pick is no longer offered after a value was lowered, fitting
  # that pick to an offered alternative.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal, Placeholder, Plan, Shrinker, Step, StepSpec}
  alias PropertyDamage.Next.Test.ExpressRefunds
  alias PropertyDamage.Next.Test.Shrink
  alias PropertyDamage.Next.Test.Shrink.Amount

  @moduletag timeout: 300_000

  defmodule Nothing do
    @moduledoc false
    # Folds nothing.
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state
  end

  defmodule Silent do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    @impl true
    def simulate(_command, _state), do: []
  end

  defmodule TwiceModel do
    @moduledoc false
    # An amount is sent once, or twice in a row.
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [once: 1, parent: 0]

    def steps do
      StepSpec.rewrite(
        [Amount],
        once(fn %StepSpec{command: Amount} -> [parent(), [parent(), parent()]] end)
      )
    end

    def simulator, do: Silent
    def command_sequence_projection, do: Nothing
  end

  defmodule SecondRefundService do
    @moduledoc false
    # A payment service that mints payment ids counted from 1 per execution,
    # answers as the express refund model predicts, and refuses a second
    # refund of one payment.
    @behaviour PropertyDamage.Next.Adapter

    alias PropertyDamage.Next.Test.ExpressRefunds.{Paid, Pay, Refund, Refunded}

    @impl true
    def setup(_config, _runtime) do
      {:ok, service} = Agent.start(fn -> %{payments: 0, refunded: MapSet.new()} end)
      {:ok, %{service: service}}
    end

    @impl true
    def teardown(%{service: service}) do
      if Process.alive?(service), do: Agent.stop(service)
      :ok
    end

    @impl true
    def execute(command, _assigns, context),
      do: Agent.get_and_update(context.service, &answer(command, &1))

    defp answer(%Pay{amount: amount}, service) do
      count = service.payments + 1
      {{:ok, [%Paid{amount: amount, payment: "pay-#{count}"}]}, %{service | payments: count}}
    end

    defp answer(%Refund{payment: id, amount: amount}, service) do
      if MapSet.member?(service.refunded, id),
        do: {{:error, {:second_refund, id}}, service},
        else:
          {{:ok, [%Refunded{payment: id, amount: amount}]},
           %{service | refunded: MapSet.put(service.refunded, id)}}
    end
  end

  # --- Helpers

  defp failing_step(plan, key), do: Enum.find(plan.steps, &(&1.key == key))

  # How many levels a leaf key lies below its step.
  defp depth({node, position}) when is_tuple(node) and is_integer(position), do: 1 + depth(node)
  defp depth(_step), do: 0

  describe "the pick of an alternative" do
    test "ends on the first alternative when the failure does not need the expansion" do
      fails? = fn %Amount{amount: amount}, _earlier -> amount >= 37 end

      for seed <- [2, 4, 8] do
        assert {:error, %Failure{} = failure} =
                 Next.run(
                   model: TwiceModel,
                   adapter: Shrink.Adapter,
                   config: %{fails?: fails?},
                   seed: seed,
                   max_steps: 4,
                   max_plans: 200,
                   max_shrink_runs: 1_000
                 )

        assert %Step{path: {1, _commands}} =
                 failing_step(failure.original.plan, failure.original.step)

        assert {:adapter_error, :seeded_bug} = failure.reason
        assert [%Step{key: key, path: {0, [%Amount{amount: 37}]}}] = failure.plan.steps
        assert failure.step == key
      end
    end
  end

  # --- A step and the later steps that hold a value one of its leaves minted

  # A stand-in build: each live pick is a step. A payment step runs as an
  # authorization and a capture, and the capture, its leaf at position 1,
  # mints the payment. A refund names the payment slot it refunds, and
  # refunds the first live payment instead when that slot holds none; it
  # holds the payment in its drawn command, or in the command of its one
  # leaf. A refund with no payment left is withdrawn.
  defp build(journal) do
    live =
      for({{step, :pick}, {:pick, kind}} <- journal.entries, do: {step, kind})
      |> Enum.sort()

    payments = for {step, :pay} <- live, do: step

    steps =
      Enum.flat_map(live, fn
        {step, :pay} ->
          leaves = [leaf({step, 0}, :authorize), leaf({step, 1}, :capture)]

          [
            %Step{
              key: step,
              spec_id: 1,
              command: :pay,
              path: {1, [:authorize, :capture]},
              leaves: leaves
            }
          ]

        {step, {:refund, target, holder}} ->
          case if(target in payments, do: target, else: List.first(payments)) do
            nil -> []
            paid -> [refund(step, {:refund, minted_by(paid)}, holder)]
          end
      end)

    drawn = Enum.map(steps, &{&1.key, :pick})
    {%Plan{journal: journal, steps: steps, schedule: %{}}, drawn}
  end

  defp leaf(key, command), do: %{key: key, command: command, assigns: %{}}

  defp refund(step, command, :command), do: %Step{key: step, spec_id: 2, command: command}

  defp refund(step, command, :leaf),
    do: %Step{
      key: step,
      spec_id: 3,
      command: :refund,
      path: {1, [command]},
      leaves: [leaf({step, 0}, command)]
    }

  # The payment the capture leaf of the payment step at `step` minted.
  defp minted_by(step), do: %Placeholder{step: {step, 1}, event_index: 0, path: [:payment]}

  defp refund_command(%Step{command: {:refund, _} = command}), do: command
  defp refund_command(%Step{leaves: [%{command: {:refund, _} = command}]}), do: command
  defp refund_command(_step), do: nil

  @reason {:check, :refund_lost, "lost"}

  # Fails at the last step when the plan pays the second payment and
  # refunds it exactly once, and refunds the first payment exactly when it
  # pays it.
  defp execute(plan) do
    refunds =
      for step <- plan.steps,
          {:refund, %Placeholder{step: {paid, 1}}} <- [refund_command(step)],
          do: paid

    paid = for %Step{key: key, command: :pay} <- plan.steps, do: key

    if {0, 2} in paid and Enum.count(refunds, &(&1 == {0, 2})) == 1 and
         {0, 1} in paid == {0, 1} in refunds do
      {:error, List.last(plan.steps).key, @reason}
    else
      :ok
    end
  end

  describe "a step and the later steps that hold a value one of its leaves minted" do
    for holder <- [:command, :leaf] do
      test "are removed together when the value is in the later step's #{holder}" do
        holder = unquote(holder)

        entries = %{
          {{0, 1}, :pick} => {:pick, :pay},
          {{0, 2}, :pick} => {:pick, :pay},
          {{0, 3}, :pick} => {:pick, {:refund, {0, 1}, holder}},
          {{0, 4}, :pick} => {:pick, {:refund, {0, 2}, holder}}
        }

        journal = %Journal{seed: 1, max_steps: 4, entries: entries}
        {plan, drawn} = build(journal)
        assert {:error, {0, 4}, @reason} = execute(plan)

        # Neither the payment at {0, 1} nor its refund at {0, 3} can go
        # alone: without the payment the refund refunds the payment at
        # {0, 2} a second time, and without the refund the payment is not
        # refunded.
        for alone <- [{0, 1}, {0, 3}] do
          {without, _drawn} =
            build(%{journal | entries: Map.put(entries, {alone, :pick}, {:empty})})

          assert execute(without) == :ok
        end

        best = %{plan: plan, drawn: drawn, step: {0, 4}, reason: @reason}
        {final, _runs, ended} = Shrinker.search(best, &build/1, &execute/1, 100)

        assert ended == :done
        assert Enum.map(final.plan.steps, & &1.key) == [{0, 2}, {0, 4}]

        assert {:refund, %Placeholder{step: {{0, 2}, 1}}} =
                 refund_command(List.last(final.plan.steps))
      end
    end
  end

  describe "a value lowered so that a nested alternative is no longer offered" do
    test "keeps the step, with the nested pick fitted to an offered alternative" do
      # The service refuses a second refund of one payment, so the smallest
      # plan refunds a payment of 3 with a refund step of 2 split into two
      # refunds of 1, one level below the step. Each seed's first failing
      # step holds a leaf two levels below it, so its shrink lowers values
      # that close the split of an entry.
      for seed <- [1, 3, 4] do
        assert {:error, %Failure{} = failure} =
                 Next.run(
                   model: ExpressRefunds.Model,
                   adapter: SecondRefundService,
                   seed: seed,
                   max_steps: 8,
                   max_plans: 200,
                   max_shrink_runs: 1_000,
                   compare_events: true
                 )

        original = failing_step(failure.original.plan, failure.original.step)
        assert Enum.any?(original.leaves, &(depth(&1.key) >= 2))

        assert {:adapter_error, {:second_refund, _payment}} = failure.reason
        assert failure.step == failure.original.step
        assert failure.withdrawn == []

        step = failing_step(failure.plan, failure.step)

        assert [
                 %{key: {key, 0}, command: %ExpressRefunds.Refund{amount: 1}},
                 %{key: {key, 1}, command: %ExpressRefunds.Refund{amount: 1}}
               ] = step.leaves

        assert key == step.key
      end
    end
  end
end
