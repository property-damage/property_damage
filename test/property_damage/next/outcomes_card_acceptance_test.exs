defmodule PropertyDamage.Next.OutcomesCardAcceptanceTest do
  # A card model whose simulator lists two correct outcomes for an
  # authorization: Authorized first, Declined second. The card service
  # declines every amount divisible by 7, which the model does not predict.
  # A payment runs as an authorization, then a capture that is sent only
  # when the authorization is predicted, or recorded, to be Authorized. A
  # refund picks a captured amount from the predicted state.
  #
  # PD assumes the first outcome; when the service declines, PD records the
  # second outcome for that leaf, rebuilds the rest of the plan from the
  # journal and goes on. Each probe runs a fixed list of seeds, prints its
  # counts and asserts its floor. The faulty service books the next capture
  # after a decline for double its amount; its controls are the correct
  # service, and a model in which no step can run after a decline.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Failure, Journal, StepSpec}

  @moduletag timeout: 1_800_000

  @slots 12
  @declining Enum.to_list(1..60)
  @faulty Enum.to_list(1..20)

  defmodule Authorized do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Declined do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Captured do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Refunded do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount, :ref]
    def generator(_state, fields), do: Map.merge(%{ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount, :ref]
    def generator(_state, fields), do: Map.merge(%{ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount, :ref]

    def generator(state, fields),
      do: Map.merge(%{amount: member_of(state.captured), ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.OutcomesCardAcceptanceTest, as: T

    @impl true
    def simulate(%T.Authorize{amount: amount}, _state),
      do: T.outcomes([[%T.Authorized{amount: amount}], [%T.Declined{amount: amount}]])

    def simulate(%T.Capture{amount: amount}, _state), do: [%T.Captured{amount: amount}]
    def simulate(%T.Refund{amount: amount}, _state), do: [%T.Refunded{amount: amount}]
  end

  defmodule Cards do
    @moduledoc false
    # The captured amounts not yet refunded, and whether any authorization
    # was declined.
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.OutcomesCardAcceptanceTest, as: T

    @impl true
    def init, do: %{captured: [], declined: false}

    @impl true
    def apply(state, %T.Captured{amount: amount}),
      do: %{state | captured: state.captured ++ [amount]}

    def apply(state, %T.Refunded{amount: amount}),
      do: %{state | captured: state.captured -- [amount]}

    def apply(state, %T.Declined{}), do: %{state | declined: true}
    def apply(state, _event), do: state
  end

  defmodule CardModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomesCardAcceptanceTest, as: T

    def steps do
      [{T.Pay, weight: 2}, {T.Refund, when: &T.refundable?/1}]
      |> StepSpec.normalize()
      |> StepSpec.rewrite(once(&T.pay_by_card/1))
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Cards
  end

  defmodule ClosedModel do
    @moduledoc false
    # The card model, except that no step is offered once an authorization
    # was declined.
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomesCardAcceptanceTest, as: T

    def steps do
      [{T.Pay, weight: 2, when: &T.open?/1}, {T.Refund, when: &T.open_refundable?/1}]
      |> StepSpec.normalize()
      |> StepSpec.rewrite(once(&T.pay_by_card/1))
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Cards
  end

  defmodule CardService do
    @moduledoc false
    # Declines an amount divisible by 7. With `bug: :double_after_decline`
    # it books the next capture after a decline for double its amount. Tells
    # the recorder of every call.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.OutcomesCardAcceptanceTest, as: T

    @impl true
    def setup(config, _runtime) do
      {:ok, pending} = Agent.start(fn -> false end)
      {:ok, Map.put(config, :pending, pending)}
    end

    @impl true
    def teardown(%{pending: pending}) do
      if Process.alive?(pending), do: Agent.stop(pending)
      :ok
    end

    @impl true
    def execute(command, _assigns, context) do
      if pid = context[:recorder], do: send(pid, {:card_call, command})
      {:ok, answer(command, context)}
    end

    defp answer(%T.Authorize{amount: amount}, context) do
      if rem(amount, 7) == 0 do
        Agent.update(context.pending, fn _ -> true end)
        [%T.Declined{amount: amount}]
      else
        [%T.Authorized{amount: amount}]
      end
    end

    defp answer(%T.Capture{amount: amount}, context) do
      doubled? = context[:bug] == :double_after_decline and Agent.get(context.pending, & &1)
      Agent.update(context.pending, fn _ -> false end)
      [%T.Captured{amount: if(doubled?, do: 2 * amount, else: amount)}]
    end

    defp answer(%T.Refund{amount: amount}, _context), do: [%T.Refunded{amount: amount}]
  end

  @doc false
  def pay_by_card(%StepSpec{command: Pay}) do
    [
      [
        {Authorize, as: :auth, fields: fn %{parent: pay} -> %{amount: pay.amount} end},
        {Capture,
         when: fn scope -> Command.event?(scope, :auth, Authorized) end,
         fields: fn scope -> %{amount: Command.event(scope, :auth, Authorized).amount} end}
      ]
    ]
  end

  def pay_by_card(spec), do: spec

  @doc false
  def refundable?(%{state: state}), do: state.captured != []

  @doc false
  def open?(%{state: state}), do: not state.declined

  @doc false
  def open_refundable?(scope), do: open?(scope) and refundable?(scope)

  # `PropertyDamage.Next.outcomes/1`, reached at run time.
  @doc false
  def outcomes(list) do
    outcomes!()
    call(:outcomes, [list])
  end

  defp call(fun, args), do: apply(Next, fun, args)

  defp outcomes! do
    Code.ensure_loaded!(Next)

    unless function_exported?(Next, :outcomes, 1),
      do: flunk("PropertyDamage.Next.outcomes/1 is not defined")
  end

  @correct %{}
  @buggy %{bug: :double_after_decline}

  defp run(model, config, seed, opts) do
    [
      model: model,
      adapter: CardService,
      config: Map.put(config, :recorder, self()),
      seed: seed,
      max_steps: @slots
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp replay(model, journal, config \\ @correct) do
    Next.replay(journal,
      model: model,
      adapter: CardService,
      config: Map.put(config, :recorder, self())
    )
  end

  # The journal as run of plan 1 of `seed` against the correct service.
  defp as_run(seed) do
    journal = Next.plan(CardModel, seed, max_steps: @slots).journal
    assert {:ok, %{plans: 1, journal: as_run}} = replay(CardModel, journal)
    as_run
  end

  defp leaves(%{leaves: nil} = step), do: [%{key: step.key, command: step.command}]
  defp leaves(%{leaves: leaves}), do: leaves

  defp plan_leaves(plan), do: Enum.flat_map(plan.steps, &leaves/1)

  defp leaf(plan, key), do: plan |> plan_leaves() |> Enum.find(&(&1.key == key))

  # The leaves a journal records another outcome for, with the index, in
  # the order the plan rebuilt from it runs them.
  defp taken(model, journal) do
    order = model |> Next.plan(journal) |> plan_leaves() |> Enum.map(& &1.key)

    journal.entries
    |> Enum.filter(fn {key, index} -> match?({_leaf, :outcome}, key) and index != 1 end)
    |> Enum.map(fn {{leaf, :outcome}, index} -> {leaf, index} end)
    |> Enum.sort_by(fn {leaf, _index} -> Enum.find_index(order, &(&1 == leaf)) end)
  end

  defp declined_authorizations(model, journal) do
    plan = Next.plan(model, journal)

    for {leaf, 2} <- taken(model, journal),
        do: assert(%{command: %Authorize{}} = leaf(plan, leaf))
  end

  # Whether a failure is the seeded fault: a capture leaf whose real amount
  # is double the predicted one, at that leaf's step.
  defp doubled?(model, %Failure{reason: {:events_differ, key, predicted, real}} = failure) do
    with [%Captured{amount: amount}] <- predicted,
         [%Captured{amount: booked}] <- real,
         %{command: %Capture{}} <- leaf(Next.plan(model, failure.journal), key) do
      booked == 2 * amount and failure.step == elem(key, 0)
    else
      _other -> false
    end
  end

  defp doubled?(_model, _failure), do: false

  defp kind({:events_differ, _key, predicted, real}) do
    cond do
      length(predicted) != length(real) -> :count
      Enum.map(predicted, & &1.__struct__) != Enum.map(real, & &1.__struct__) -> :module
      true -> :fields
    end
  end

  defp card_calls(acc \\ []) do
    receive do
      {:card_call, command} -> card_calls([command | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp unsent(command), do: %{command | ref: nil}

  # The report's outcome rows, read without naming the field in code, so
  # that this file compiles where the report has no such field.
  defp outcome_rows(report) do
    case report |> Map.to_list() |> List.keyfind(:outcomes, 0) do
      {:outcomes, rows} -> rows
      nil -> flunk("PropertyDamage.Next.Report has no outcomes field")
    end
  end

  defp found(model, config, seed, opts \\ []) do
    result = run(model, config, seed, Keyword.merge([max_plans: 200, shrink: false], opts))
    card_calls()
    result
  end

  describe "a correct service that declines some authorizations" do
    test "no plan fails, plans take the declined outcome, and a rebuild may withdraw slots" do
      rows =
        for seed <- @declining do
          result = run(CardModel, @correct, seed, max_plans: 1, shrink: false)
          as_run = as_run(seed)
          card_calls()
          {result, as_run}
        end

      failed = Enum.count(rows, &match?({{:error, _}, _as_run}, &1))
      took = Enum.count(rows, fn {_result, as_run} -> taken(CardModel, as_run) != [] end)

      withdrawn =
        Enum.sum(
          for {_result, as_run} <- rows, do: length(Next.plan(CardModel, as_run).withdrawn)
        )

      for {_result, as_run} <- rows, do: declined_authorizations(CardModel, as_run)

      IO.puts(
        "declining service: failed #{failed} of #{length(@declining)}; " <>
          "took another outcome #{took} of #{length(@declining)}; " <>
          "slots withdrawn by rebuilds #{withdrawn}"
      )

      assert failed == 0
      assert took > 0
    end

    test "each change of outcome keeps the run prefix: the leaves already run, with the same keys and commands" do
      counts =
        for seed <- @declining do
          generated = Next.plan(CardModel, seed, max_steps: @slots)
          as_run = as_run(seed)
          sent = card_calls()
          final = Next.plan(CardModel, as_run)
          changes = taken(CardModel, as_run)

          # The service received exactly the leaves of the plan rebuilt from
          # the journal as run, in order, each once.
          assert Enum.map(sent, &unsent/1) == Enum.map(plan_leaves(final), &unsent(&1.command))

          case changes do
            [] ->
              assert plan_leaves(final) == plan_leaves(generated)

            [{first, _index} | _more] ->
              assert prefix(generated, first) == prefix(final, first)
          end

          # Each later change of outcome, from the plan the earlier changes left.
          last =
            Enum.reduce(changes, generated, fn {leaf, index}, before ->
              entries = Map.put(before.journal.entries, {leaf, :outcome}, index)
              rebuilt = Next.plan(CardModel, %{before.journal | entries: entries})
              assert prefix(before, leaf) == prefix(rebuilt, leaf)
              rebuilt
            end)

          assert plan_leaves(last) == plan_leaves(final)
          length(changes)
        end

      IO.puts(
        "run prefix: #{Enum.sum(counts)} changes of outcome over #{length(@declining)} plans"
      )

      assert Enum.sum(counts) > 0
    end
  end

  # The leaves of `plan` up to and including `key`, each as its key and
  # command.
  defp prefix(plan, key) do
    leaves = plan_leaves(plan)
    index = Enum.find_index(leaves, &(&1.key == key))
    assert index, "leaf #{inspect(key)} is not in the plan"
    leaves |> Enum.take(index + 1) |> Enum.map(&{&1.key, &1.command})
  end

  describe "a service that books the next capture after a decline for double" do
    test "the fault is found on every seed" do
      results = for seed <- @faulty, do: found(CardModel, @buggy, seed)
      found = Enum.count(results, &match?({:error, %Failure{}}, &1))
      doubled = Enum.count(results, &doubled?(CardModel, elem(&1, 1)))

      IO.puts(
        "double after decline: failed #{found} of #{length(@faulty)}, " <>
          "the doubled capture #{doubled} of #{length(@faulty)}"
      )

      assert doubled == length(@faulty)
    end

    test "control: the correct service fails on no seed" do
      failed = Enum.count(@faulty, &match?({:error, _}, found(CardModel, @correct, &1)))
      IO.puts("correct service: failed #{failed} of #{length(@faulty)}")
      assert failed == 0
    end

    test "control: a model in which no step follows a decline never finds the fault" do
      results = for seed <- @faulty, do: found(ClosedModel, @buggy, seed)
      failed = Enum.count(results, &match?({:error, _}, &1))
      IO.puts("no step after a decline: failed #{failed} of #{length(@faulty)}")
      assert failed == 0
    end

    test "the failure comes back on a second run and on a replay of its journal, which records the outcome" do
      rows =
        for seed <- @faulty do
          assert {:error, %Failure{} = first} = found(CardModel, @buggy, seed)
          assert {:error, %Failure{} = second} = found(CardModel, @buggy, seed)
          assert {:error, %Failure{} = replayed} = replay(CardModel, first.journal, @buggy)
          card_calls()
          {first, second, replayed}
        end

      again =
        Enum.count(rows, fn {first, second, _replayed} ->
          {first.step, first.reason, first.journal} ==
            {second.step, second.reason, second.journal}
        end)

      replayed =
        Enum.count(rows, fn {first, _second, replayed} ->
          {replayed.step, replayed.reason, taken(CardModel, replayed.journal)} ==
            {first.step, first.reason, taken(CardModel, first.journal)}
        end)

      for {first, _second, _replayed} <- rows do
        assert doubled?(CardModel, first)
        assert first.journal == first.original.journal
        assert taken(CardModel, first.journal) != []
        declined_authorizations(CardModel, first.journal)
        assert first.journal |> Journal.to_binary() |> Journal.from_binary() == first.journal
      end

      IO.puts(
        "double after decline, unshrunk: same failure on a second run #{again} of " <>
          "#{length(@faulty)}, on a replay #{replayed} of #{length(@faulty)}"
      )

      assert again == length(@faulty)
      assert replayed == length(@faulty)
    end

    test "the shrunk failure has two steps, records the outcome, keeps its kind and replays" do
      rows =
        for seed <- @faulty do
          assert {:error, %Failure{} = failure} =
                   found(CardModel, @buggy, seed, shrink: true, max_shrink_runs: 1_000)

          assert {:error, %Failure{} = replayed} = replay(CardModel, failure.journal, @buggy)
          card_calls()
          {failure, replayed}
        end

      two = Enum.count(rows, fn {failure, _replayed} -> length(failure.plan.steps) == 2 end)

      replayed =
        Enum.count(rows, fn {failure, replayed} ->
          {replayed.step, replayed.reason} == {failure.step, failure.reason}
        end)

      for {failure, _replayed} <- rows do
        assert doubled?(CardModel, failure)
        assert kind(failure.reason) == kind(failure.original.reason)
        assert taken(CardModel, failure.journal) != []
        assert taken(CardModel, failure.original.journal) != []
        declined_authorizations(CardModel, failure.journal)
      end

      IO.puts(
        "double after decline, shrunk: two steps #{two} of #{length(@faulty)}, " <>
          "same failure on a replay #{replayed} of #{length(@faulty)}"
      )

      assert two == length(@faulty)
      assert replayed == length(@faulty)
    end
  end

  describe "the leaves a run sends" do
    test "no leaf runs twice, over the declining and the faulty probes" do
      declining =
        for seed <- @declining do
          {:ok, _report} = run(CardModel, @correct, seed, max_plans: 1, shrink: false)
          as_run = as_run(seed)
          {card_calls(), length(taken(CardModel, as_run))}
        end

      faulty =
        for seed <- @faulty do
          result = run(CardModel, @buggy, seed, max_plans: 200, shrink: false)
          calls = card_calls()

          taken =
            case result do
              {:error, %Failure{journal: journal}} -> length(taken(CardModel, journal))
              {:ok, _report} -> 0
            end

          {calls, taken}
        end

      rows = declining ++ faulty
      sent = rows |> Enum.flat_map(&elem(&1, 0)) |> Enum.frequencies_by(& &1.ref)
      most = sent |> Map.values() |> Enum.max()
      taken = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "card leaves: #{map_size(sent)} leaves sent, at most #{most} call per leaf, " <>
          "#{taken} other outcomes taken"
      )

      assert most == 1
      assert taken > 0
    end

    test "a run that takes other outcomes executes max_plans plans, and a rebuilt plan holds at most max_steps slots" do
      assert {:ok, report} = run(CardModel, @correct, 7, max_plans: 30, shrink: false)
      card_calls()

      rows = outcome_rows(report)
      declined = Enum.find(rows, &match?(%{command: Authorize, outcome: 2}, &1))

      IO.puts("plan count: #{report.plans} plans, declined outcome taken #{declined.count} times")

      assert report.plans == 30
      assert declined.count > 0

      for seed <- @declining do
        as_run = as_run(seed)
        card_calls()
        rebuilt = Next.plan(CardModel, as_run)

        assert as_run.max_steps == @slots
        assert length(rebuilt.steps) <= @slots
        for %{key: {0, slot}} <- rebuilt.steps, do: assert(slot in 1..@slots)
      end
    end
  end
end
