defmodule PropertyDamage.Next.EventsComparisonOptionTest do
  # The comparison of predicted and real events is a run option of run/1
  # and replay/2, a boolean that is off by default. Off, or left out, it
  # changes no result. On, it compares the leaves of the prefix of a plan
  # with two lanes and no leaf of a lane step.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Report}
  alias PropertyDamage.Next.Test.CardPayments
  alias PropertyDamage.Next.Test.Lanes
  alias PropertyDamage.Next.Test.Retry
  alias PropertyDamage.Next.Test.Scheme
  alias PropertyDamage.Next.Test.Shrink.Till
  alias PropertyDamage.Next.Test.Terms

  @moduletag timeout: 300_000

  # The option and the failure reason, as this file names them.
  @option :compare_events
  @differ :events_differ

  defmodule Ping do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct []
  end

  defmodule Pong do
    @moduledoc false
    defstruct [:n]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    @impl true
    def simulate(_ping, _state), do: [%PropertyDamage.Next.EventsComparisonOptionTest.Pong{n: 1}]
  end

  defmodule Adapter do
    @moduledoc false
    # A system that answers every ping with another number than predicted.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(config, _runtime), do: {:ok, config}

    @impl true
    def execute(_ping, _assigns, _context),
      do: {:ok, [%PropertyDamage.Next.EventsComparisonOptionTest.Pong{n: 2}]}
  end

  defmodule LeavesModel do
    @moduledoc false
    # Every ping step runs as two pings.
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [once: 1]

    alias PropertyDamage.Next.EventsComparisonOptionTest.{Ping, Simulator}
    alias PropertyDamage.Next.StepSpec

    def steps, do: StepSpec.rewrite([Ping], once(&twice/1))
    defp twice(%StepSpec{command: Ping}), do: [[Ping, Ping]]
    defp twice(spec), do: spec

    def simulator, do: Simulator
    def command_sequence_projection, do: PropertyDamage.Next.Test.Fixtures.EmptyProjection
  end

  defmodule PlainModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EventsComparisonOptionTest.{Ping, Simulator}
    alias PropertyDamage.Next.StepSpec

    def steps, do: StepSpec.normalize([Ping])
    def simulator, do: Simulator
    def command_sequence_projection, do: PropertyDamage.Next.Test.Fixtures.EmptyProjection
  end

  defp card_run(seed, opts) do
    [
      model: CardPayments.Model,
      adapter: CardPayments.Adapter,
      config: %{fault: :repeated_capture},
      seed: seed,
      max_steps: 12,
      max_plans: 200,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  describe "off by default" do
    test "a system that captures a repeated capture again passes with the option off or left out" do
      for seed <- 1..3 do
        omitted = card_run(seed, [])
        assert {:ok, %Report{plans: 200}} = omitted
        assert card_run(seed, [{@option, false}]) == omitted
      end

      assert {:error, %Failure{reason: {@differ, _key, _predicted, _real}}} =
               card_run(1, [{@option, true}])
    end
  end

  describe "the option's values" do
    test "run/1 accepts true and false and raises naming the option for any other value" do
      run = [model: PlainModel, adapter: Adapter, seed: 1, max_steps: 1, max_plans: 1]

      assert {:error, %Failure{}} = Next.run(run ++ [{@option, true}])
      assert {:ok, _report} = Next.run(run ++ [{@option, false}])

      for value <- [:yes, nil, "true", 1] do
        error = Terms.raised(fn -> Next.run(run ++ [{@option, value}]) end)
        assert %ArgumentError{} = error
        assert Exception.message(error) =~ inspect(@option)
      end
    end

    test "replay/2 accepts true and false and raises naming the option for any other value" do
      journal = Next.plan(PlainModel, 1, max_steps: 1).journal
      replay = [model: PlainModel, adapter: Adapter]

      assert {:error, %Failure{}} = Next.replay(journal, replay ++ [{@option, true}])
      assert {:ok, _} = Next.replay(journal, replay ++ [{@option, false}])

      for value <- [:yes, nil, "true", 1],
          journal <- [journal, Next.Journal.to_binary(journal)] do
        error = Terms.raised(fn -> Next.replay(journal, replay ++ [{@option, value}]) end)
        assert %ArgumentError{} = error
        assert Exception.message(error) =~ inspect(@option)
      end
    end
  end

  @lanes [lanes: 2, lane_steps: 2, yields: 1]

  defp lane_run(model, max_steps) do
    [model: model, adapter: Adapter, seed: 1, max_plans: 5, shrink: false]
    |> Keyword.merge([{:max_steps, max_steps}, {@option, true}] ++ @lanes)
    |> Next.run()
  end

  describe "lanes" do
    test "a difference at a leaf of a lane step is not compared" do
      plan = Next.plan(LeavesModel, 1, [max_steps: 0] ++ @lanes)
      assert [_ | _] = plan.steps

      assert Enum.all?(
               plan.steps,
               &match?(%{key: {lane, _slot}, leaves: [_, _]} when lane in [1, 2], &1)
             )

      assert {:ok, %Report{plans: 5}} = lane_run(LeavesModel, 0)
    end

    test "a difference at a lane step without alternatives is not compared" do
      assert {:ok, %Report{plans: 5}} = lane_run(PlainModel, 0)
    end

    test "the same difference in the prefix of a plan with two lanes fails at the prefix step" do
      assert {:error, %Failure{} = failure} = lane_run(LeavesModel, 1)
      assert failure.step == {0, 1}

      assert failure.reason ==
               {@differ, {{0, 1}, 0}, [%Pong{n: 1}], [%Pong{n: 2}]}

      assert {:error, %Failure{step: {0, 1}, reason: {@differ, {0, 1}, _, _}}} =
               lane_run(PlainModel, 1)
    end
  end

  describe "the option off changes no result of the existing models" do
    # Each case: a model of the existing suite with its adapter, config and
    # options, and whether its runs of seeds 1 to 3 pass or fail.
    @cases [
      {"a payment scheme that passes", Scheme.Model, Scheme.Adapter, %{},
       [max_steps: 20, max_plans: 10], :passes},
      {"a payment scheme whose refunds are never credited, shrunk", Scheme.Model, Scheme.Adapter,
       %{fault: :skip_credit}, [max_steps: 20, max_plans: 10], :fails},
      {"a till that loses a payment's fifth refund, shrunk", Till.Model, Till.Adapter,
       %{bug: true}, [max_steps: 20, max_plans: 50], :fails},
      {"payments retried with keys minted per run", Retry.Model, Retry.Adapter, %{},
       [max_steps: 6, max_plans: 10], :passes},
      {"an account in two lanes", Lanes.Model, Lanes.Adapter, %{},
       [max_steps: 3, lanes: 2, lane_steps: 3, yields: 1, max_plans: 10], :passes},
      {"an account in two lanes that overdraws on a race", Lanes.Model, Lanes.Adapter,
       %{bug: :race}, [max_steps: 3, lanes: 2, lane_steps: 3, yields: 1, max_plans: 50], :fails}
    ]

    for {name, model, adapter, config, opts, verdict} <- @cases do
      test "#{name}: the option false gives the result of the option left out" do
        verdicts =
          for seed <- [1, 2, 3] do
            run =
              [model: unquote(model), adapter: unquote(adapter), seed: seed] ++
                [config: unquote(Macro.escape(config))] ++ unquote(opts)

            omitted = Next.run(run)
            off = Next.run(run ++ [{@option, false}])

            assert off == omitted, "seed #{seed}"
            if match?({:ok, _report}, omitted), do: :passes, else: :fails
          end

        assert verdicts == List.duplicate(unquote(verdict), 3)
      end
    end
  end
end
