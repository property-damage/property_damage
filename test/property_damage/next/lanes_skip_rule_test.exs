defmodule PropertyDamage.Next.LanesSkipRuleTest do
  # A lane leaf that names a value its lane did not mint is skipped. These
  # tests cover two cases beside the main ones: the skip after lane leaves
  # overlapped, when more than one order of the lane leaves still stands,
  # and a value named by an assign rather than by a command field. A last
  # test shows that a value no earlier leaf is predicted to mint is still
  # refused before it reaches the adapter, for a plan edited by hand.
  #
  # The shelf holds one item after the prefix. A take mints a token when
  # the shelf holds an item and answers empty otherwise; a use names a
  # token by a command field, and a spend names one by an assign only. Each
  # lane draws from its own predicted state, so both lanes predict their
  # take minting a token, while only one take gets the item.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Checks, Execution, Gen, Generation, Placeholder, StepSpec}
  alias PropertyDamage.Next.Test.RegisterLanes

  defmodule Stocked do
    @moduledoc false
    defstruct []
  end

  defmodule Took do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct token: external()
  end

  defmodule Empty do
    @moduledoc false
    defstruct []
  end

  defmodule Used do
    @moduledoc false
    defstruct [:token]
  end

  defmodule Unused do
    @moduledoc false
    defstruct [:token]
  end

  defmodule Noted do
    @moduledoc false
    defstruct []
  end

  defmodule Spent do
    @moduledoc false
    defstruct []
  end

  defmodule Put do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct []
  end

  defmodule Take do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:tag]
    def generator(_state, fields), do: Map.merge(%{tag: integer(1..1_000_000_000)}, fields)
  end

  defmodule Use do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:token]
    def generator(state, fields), do: Map.merge(%{token: member_of(state.tokens)}, fields)
  end

  defmodule Note do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:tag]
    def generator(_state, fields), do: Map.merge(%{tag: integer(1..1_000_000_000)}, fields)
  end

  defmodule Redeem do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:token]
    def generator(state, fields), do: Map.merge(%{token: member_of(state.tokens)}, fields)
  end

  defmodule Spend do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:tag]
    def generator(_state, fields), do: Map.merge(%{tag: integer(1..1_000_000_000)}, fields)
  end

  defmodule Shelf do
    @moduledoc false
    # The items on the shelf, the tokens taken and not used, and whether
    # the shelf was stocked.
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.LanesSkipRuleTest, as: T

    @impl true
    def init, do: %{stock: 0, tokens: [], put: false}

    @impl true
    def apply(state, %T.Stocked{}), do: %{state | stock: state.stock + 1, put: true}

    def apply(state, %T.Took{token: token}),
      do: %{state | stock: state.stock - 1, tokens: state.tokens ++ [token]}

    def apply(state, %T.Used{token: token}),
      do: %{state | tokens: List.delete(state.tokens, token)}

    def apply(state, _event), do: state
  end

  defmodule Simulator do
    @moduledoc false
    # Total: a take is predicted empty when the shelf holds nothing.
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.LanesSkipRuleTest, as: T

    @impl true
    def simulate(%T.Put{}, _state), do: [%T.Stocked{}]
    def simulate(%T.Take{}, %{stock: stock}) when stock > 0, do: [%T.Took{}]
    def simulate(%T.Take{}, _state), do: [%T.Empty{}]

    def simulate(%T.Use{token: token}, state),
      do: if(token in state.tokens, do: [%T.Used{token: token}], else: [%T.Unused{token: token}])

    def simulate(%T.Note{}, _state), do: [%T.Noted{}]
    def simulate(%T.Spend{}, _state), do: [%T.Spent{}]
  end

  @doc false
  def unput?(%{state: state}), do: not state.put
  @doc false
  def stocked?(%{state: state}), do: state.put
  @doc false
  def tokens?(%{state: state}), do: state.tokens != []

  defmodule StockModel do
    @moduledoc false
    # Puts once, then takes, uses a token by its field, or notes.
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.LanesSkipRuleTest, as: T

    def steps do
      StepSpec.normalize([
        {T.Put, when: &T.unput?/1},
        {T.Take, when: &T.stocked?/1},
        {T.Use, when: &T.tokens?/1},
        {T.Note, when: &T.stocked?/1}
      ])
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Shelf
  end

  @doc false
  def spend(%StepSpec{command: Redeem}), do: [[Spend]]
  def spend(spec), do: spec

  defmodule RedeemModel do
    @moduledoc false
    # Puts once, then takes, or redeems a token: the redeem step sends one
    # spend, which carries the token as an assign only.
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.LanesSkipRuleTest, as: T

    def steps do
      [
        {T.Put, when: &T.unput?/1},
        {T.Take, when: &T.stocked?/1},
        {T.Redeem,
         when: &T.tokens?/1,
         assigns: fn %T.Redeem{token: token} -> %{token: Gen.member_of([token])} end}
      ]
      |> StepSpec.normalize()
      |> StepSpec.rewrite(once(&T.spend/1))
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Shelf
  end

  defmodule Service do
    @moduledoc false
    # The shelf. Config keys: `:effect` (`:answer`, the default: a take
    # takes the item at its answer; `:start`: at its call), `:yields` (a
    # map from command module to the times its call yields) and
    # `:recorder` (a pid told `{:shelf_call, command, assigns}` per call).
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.LanesSkipRuleTest, as: T

    @impl true
    def setup(config, _runtime) do
      {:ok, shelf} = Agent.start(fn -> %{stock: 0, tokens: [], count: 0} end)

      {:ok,
       %{
         shelf: shelf,
         effect: Map.get(config, :effect, :answer),
         yields: Map.get(config, :yields, %{}),
         recorder: Map.get(config, :recorder)
       }}
    end

    @impl true
    def teardown(%{shelf: shelf}) do
      if Process.alive?(shelf), do: Agent.stop(shelf)
      :ok
    end

    @impl true
    def execute(command, assigns, context) do
      if is_pid(context.recorder), do: send(context.recorder, {:shelf_call, command, assigns})
      left = Map.get(context.yields, command.__struct__, 0)

      case command do
        %T.Take{} when context.effect == :start ->
          taken = take(context)
          later(left, fn -> {:ok, [taken]} end)

        %T.Take{} ->
          later(left, fn -> {:ok, [take(context)]} end)

        other ->
          later(left, fn -> {:ok, answer(other, assigns, context)} end)
      end
    end

    defp later(0, answer), do: answer.()
    defp later(left, answer), do: {:yield, fn -> later(left - 1, answer) end}

    defp take(context) do
      Agent.get_and_update(context.shelf, fn
        %{stock: stock} = shelf when stock > 0 ->
          token = "token-#{shelf.count + 1}"

          {%T.Took{token: token},
           %{shelf | stock: stock - 1, tokens: shelf.tokens ++ [token], count: shelf.count + 1}}

        shelf ->
          {%T.Empty{}, shelf}
      end)
    end

    defp answer(%T.Put{}, _assigns, context) do
      Agent.update(context.shelf, &%{&1 | stock: &1.stock + 1})
      [%T.Stocked{}]
    end

    defp answer(%T.Use{token: token}, _assigns, context) do
      Agent.get_and_update(context.shelf, fn shelf ->
        if token in shelf.tokens,
          do: {[%T.Used{token: token}], %{shelf | tokens: List.delete(shelf.tokens, token)}},
          else: {[%T.Unused{token: token}], shelf}
      end)
    end

    defp answer(%T.Note{}, _assigns, _context), do: [%T.Noted{}]

    defp answer(%T.Spend{}, %{token: token}, context) do
      if token in Agent.get(context.shelf, & &1.tokens), do: [%T.Spent{}], else: [:no_such_token]
    end
  end

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 1]
  @seeds Enum.to_list(1..5)
  @yielding %{Take => 1}

  defp calls(acc \\ []) do
    receive do
      {:shelf_call, command, assigns} -> calls([{command, assigns} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp leaf_key(plan, lane, module) do
    Enum.find_value(plan.steps, fn
      %{key: {^lane, _slot} = key, command: %^module{}} -> key
      _step -> nil
    end)
  end

  # Executes `plan` as `PropertyDamage.Next.replay/2` does, and answers
  # what the execution ran: the lane leaves skipped and the orders left
  # standing after each compared lane leaf.
  defp ran(plan, config) do
    opts = [
      ignored: [],
      rebuild: &Next.plan(StockModel, &1),
      predict: &Generation.predict_leaf(StockModel, &1, &2, &3)
    ]

    {:ok, ran} = Execution.as_run(plan, Service, config, Checks.load!(StockModel), opts)
    calls()
    ran
  end

  defp run_shelf(plan, effect) do
    config = %{effect: effect, yields: @yielding, recorder: self()}

    result =
      Next.replay(plan.journal, model: StockModel, adapter: Service, config: config)

    {result, Enum.map(calls(), &elem(&1, 0)), ran(plan, Map.delete(config, :recorder))}
  end

  describe "after lane leaves overlapped, with more than one order standing" do
    # Lane 1 takes, then uses its token; lane 2 takes, then notes. Lane 1's
    # take starts first and yields; lane 2's take and note run inside it.
    # The plan predicts lane 1's take first, so minting the token.
    defp first_take_yields(seed) do
      RegisterLanes.script(
        StockModel,
        seed,
        @lanes,
        %{1 => [Take, Use], 2 => [Take, Note]},
        %{1 => [0, 4], 2 => [4, 4]}
      )
    end

    # Lane 1 takes, notes, then uses its token; lane 2 takes. Lane 2's take
    # starts first and yields; lane 1's take and note run inside it. The
    # plan predicts lane 2's take first, so lane 1's take mints nothing.
    defp second_take_yields(seed) do
      RegisterLanes.script(
        StockModel,
        seed,
        @lanes,
        %{1 => [Take, Note, Use], 2 => [Take]},
        %{1 => [1, 1], 2 => [1, 1], 3 => [2, 2]}
      )
    end

    test "a leaf whose minting leaf's real events lack its value is skipped, though the plan predicts the value minted" do
      rows =
        for seed <- @seeds do
          plan = first_take_yields(seed)
          use_key = leaf_key(plan, 1, Use)
          {result, sent, ran} = run_shelf(plan, :answer)

          %{
            predicted?: Map.has_key?(plan.predicted, use_key),
            passed?: match?({:ok, _}, result),
            sent?: Enum.any?(sent, &match?(%Use{}, &1)),
            skipped: ran.skipped,
            standing: List.last(ran.cost.standing)
          }
        end

      IO.puts(
        "skip after an overlap, token taken by the other lane: #{Enum.count(rows, & &1.passed?)} " <>
          "of #{length(rows)} passed; uses sent #{Enum.count(rows, & &1.sent?)}; orders standing " <>
          "when the use came #{inspect(Enum.map(rows, & &1.standing))}"
      )

      for row <- rows do
        assert row.predicted?
        assert row.standing == 2
        assert row.passed?
        refute row.sent?
        assert row.skipped == [Use]
      end
    end

    test "a leaf whose minting leaf's real events hold its value is sent, though the plan predicts no value minted" do
      rows =
        for seed <- @seeds do
          plan = second_take_yields(seed)
          use_key = leaf_key(plan, 1, Use)
          {result, sent, ran} = run_shelf(plan, :answer)

          %{
            predicted?: Map.has_key?(plan.predicted, use_key),
            passed?: match?({:ok, _}, result),
            sent?: Enum.any?(sent, &match?(%Use{token: "token-" <> _}, &1)),
            skipped: ran.skipped,
            standing: List.last(ran.cost.standing)
          }
        end

      IO.puts(
        "skip after an overlap, token taken by the use's own lane: " <>
          "#{Enum.count(rows, & &1.passed?)} of #{length(rows)} passed; uses sent " <>
          "#{Enum.count(rows, & &1.sent?)}; orders standing when the use came " <>
          "#{inspect(Enum.map(rows, & &1.standing))}"
      )

      for row <- rows do
        refute row.predicted?
        assert row.standing == 2
        assert row.passed?
        assert row.sent?
        assert row.skipped == []
      end
    end

    test "control: with the take acting at its call, one order stands and the plan's prediction decides" do
      for {build, sent?} <- [{&first_take_yields/1, true}, {&second_take_yields/1, false}],
          seed <- @seeds do
        plan = build.(seed)
        {result, sent, ran} = run_shelf(plan, :start)

        assert {seed, match?({:ok, _}, result)} == {seed, true}
        assert {seed, List.last(ran.cost.standing)} == {seed, 1}
        assert {seed, Enum.any?(sent, &match?(%Use{}, &1))} == {seed, sent?}
      end
    end
  end

  describe "a value named by an assign" do
    @redeem [lanes: 2, lane_steps: 2, yields: 0, max_steps: 1]
    @redeem_seeds Enum.to_list(1..80)

    # The spend leaves of the lanes of `plan`, each with whether the plan
    # predicts it (a skipped leaf has no prediction).
    defp spends(plan) do
      for %{key: {lane, _slot}, leaves: [_ | _] = leaves} <- plan.steps,
          lane in [1, 2],
          %{command: %Spend{}} = leaf <- leaves,
          do: Map.put(leaf, :predicted?, Map.has_key?(plan.predicted, leaf.key))
    end

    defp placeholder?(term), do: match?(%Placeholder{}, term)

    test "a spend whose assign names a token its lane did not take is skipped; one whose token was taken is sent with it" do
      rows =
        for seed <- @redeem_seeds,
            plan = Next.plan(RedeemModel, seed, @redeem),
            spends = spends(plan),
            spends != [] do
          result =
            Next.replay(plan.journal,
              model: RedeemModel,
              adapter: Service,
              config: %{recorder: self()}
            )

          {seed, spends, result, calls()}
        end

      skipped = for {_, spends, _, _} <- rows, spend <- spends, not spend.predicted?, do: spend
      kept = for {_, spends, _, _} <- rows, spend <- spends, spend.predicted?, do: spend
      failed = for {seed, _, {:error, _}, _} <- rows, do: seed

      sent =
        for {_, _, _, calls} <- rows,
            {%Spend{} = command, assigns} <- calls,
            do: {command, assigns}

      IO.puts(
        "spends naming a token by an assign: plans #{length(rows)}; skipped #{length(skipped)}, " <>
          "sent #{length(kept)}; failed #{length(failed)}"
      )

      # The assign alone names the token: no spend's command holds it.
      assert Enum.all?(
               skipped ++ kept,
               &(placeholder?(&1.assigns.token) and &1.command.tag != nil)
             )

      assert skipped != []
      assert kept != []
      assert failed == []

      for spend <- skipped, do: refute(Enum.any?(sent, &(elem(&1, 0) == spend.command)))

      for spend <- kept do
        assert Enum.any?(sent, fn {command, assigns} ->
                 command == spend.command and match?("token-" <> _, assigns.token)
               end)
      end
    end
  end

  describe "a value no earlier leaf is predicted to mint" do
    test "a plan edited to name such a value is refused before the leaf reaches the adapter" do
      plan =
        Enum.find_value(1..200, fn seed ->
          plan = Next.plan(StockModel, seed, max_steps: 4)
          if Enum.any?(plan.steps, &match?(%{command: %Use{token: %Placeholder{}}}, &1)), do: plan
        end)

      assert plan, "no seed of 1..200 uses a token in one lane"
      run = &Execution.run(&1, Service, %{recorder: self()}, Checks.load!(StockModel), [])

      # Control: the plan as generation built it runs without a failure.
      assert :ok = run.(plan)
      calls()

      # The use names a token at an event index its take never answers.
      steps =
        Enum.map(plan.steps, fn
          %{command: %Use{token: %Placeholder{} = token}} = step ->
            %{step | command: %Use{token: %{token | event_index: 5}}}

          step ->
            step
        end)

      assert {:error, {0, _slot}, {:raise, %ArgumentError{message: message}}, nil} =
               run.(%{plan | steps: steps})

      assert message =~ "predicted to mint is missing"
      refute Enum.any?(calls(), &match?({%Use{}, _}, &1))
    end
  end
end
