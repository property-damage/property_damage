defmodule PropertyDamage.Next.LanesLeafYieldsTest do
  # A leaf of a lane step that yields lets the other lane run before it
  # resumes, as a lane step without alternatives does. The `:yields` option
  # bounds the yields of each leaf, not those of a whole step. The service
  # here yields in chosen commands and logs every call, yield and
  # resumption, so a test reads which lane ran in between.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.CardLanes
  alias PropertyDamage.Next.Test.CardPayments.{Authorize, Capture, Model}

  @moduletag timeout: 300_000

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]
  @seeds Enum.to_list(1..60)

  defp leaf_modules(step), do: Enum.map(CardLanes.leaves(step), & &1.command.__struct__)

  defp seed_where(opts, predicate) do
    seed = Enum.find(1..2_000, &predicate.(Next.plan(Model, &1, opts)))
    assert is_integer(seed), "no seed in 1..2000 builds the plan this test needs"
    seed
  end

  # One step in each lane, no prefix, each lane step run as an
  # authorization and a capture, the two authorizations of different
  # amounts so that every call names its lane.
  defp one_each(opts) do
    seed_where(opts, fn plan ->
      with [] <- CardLanes.lane(plan, 0),
           [one] <- CardLanes.lane(plan, 1),
           [two] <- CardLanes.lane(plan, 2),
           [Authorize, Capture] <- leaf_modules(one),
           [Authorize, Capture] <- leaf_modules(two) do
        hd(one.leaves).command.amount != hd(two.leaves).command.amount
      else
        _other -> false
      end
    end)
  end

  describe "a yield inside a leaf of a lane step" do
    test "lets the other lane call before the leaf resumes, in both lanes" do
      rows =
        for seed <- @seeds do
          plan = Next.plan(Model, seed, @lanes)

          result =
            Next.replay(plan.journal,
              model: Model,
              adapter: CardLanes.Adapter,
              config: %{yields: %{Authorize => 1}, log: self()}
            )

          assert [log] = CardLanes.executions()

          case CardLanes.attribute(plan, CardLanes.calls(log)) do
            {:ok, attribution} -> {seed, result, CardLanes.yields(log, attribution)}
            :ambiguous -> {seed, result, :ambiguous}
            :none -> flunk("seed #{seed}: no interleaving of the lanes explains the calls")
          end
        end

      failed = for {seed, {:error, _}, _} <- rows, do: seed
      ambiguous = for {seed, _, :ambiguous} <- rows, do: seed
      yields = for {_seed, _result, [_ | _] = found} <- rows, yield <- found, do: yield
      lane_one = Enum.count(yields, &(&1 == {1, true}))
      lane_two = Enum.count(yields, &(&1 == {2, true}))

      IO.puts(
        "yielding authorizations, two lanes: failed #{length(failed)} of #{length(@seeds)}; " <>
          "lane yields #{length(yields)}; with a call of the other lane before the resumption: " <>
          "lane 1 #{lane_one}, lane 2 #{lane_two}; plans whose calls were ambiguous " <>
          "#{length(ambiguous)}"
      )

      assert failed == []
      assert lane_one > 0
      assert lane_two > 0
    end

    test "fails the step past the :yields bound with an ArgumentError naming the option" do
      opts = [max_steps: 0, lanes: 2, lane_steps: 1, yields: 1]
      seed = one_each(opts)
      plan = Next.plan(Model, seed, opts)
      config = %{yields: %{Authorize => 2}}

      assert {:error, %Failure{} = failure} =
               Next.replay(plan.journal, model: Model, adapter: CardLanes.Adapter, config: config)

      assert {:raise, %ArgumentError{} = error} = failure.reason
      assert Exception.message(error) =~ ":yields"
      assert failure.step in [{1, 1}, {2, 1}]

      raised = Next.plan(Model, seed, Keyword.put(opts, :yields, 2))
      assert raised.steps == plan.steps

      assert {:ok, _} =
               Next.replay(raised.journal,
                 model: Model,
                 adapter: CardLanes.Adapter,
                 config: config
               )
    end

    test "is bounded per leaf: a step whose leaves yield more than :yields in all passes, with the other lane running in between" do
      opts = [max_steps: 0, lanes: 2, lane_steps: 1, yields: 1]
      plan = Next.plan(Model, one_each(opts), opts)

      # The lane-1 authorization yields at once and resumes at lane 2's
      # capture, so lane 2's authorization runs in between.
      journal =
        CardLanes.with_positions(plan.journal, plan, %{
          {1, 1} => [{0, 0}, {0, 2}, {0, 2}, {0, 2}]
        })

      config = %{yields: %{Authorize => 1, Capture => 1}, log: self()}

      assert {:ok, _} =
               Next.replay(journal, model: Model, adapter: CardLanes.Adapter, config: config)

      assert [log] = CardLanes.executions()

      assert CardLanes.trace(plan, log) == [
               {:call, {1, Authorize}},
               {:yield, {1, Authorize}},
               {:call, {2, Authorize}},
               {:yield, {2, Authorize}},
               {:resume, {2, Authorize}},
               {:resume, {1, Authorize}},
               {:call, {1, Capture}},
               {:yield, {1, Capture}},
               {:resume, {1, Capture}},
               {:call, {2, Capture}},
               {:yield, {2, Capture}},
               {:resume, {2, Capture}}
             ]
    end
  end
end
