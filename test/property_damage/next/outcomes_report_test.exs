defmodule PropertyDamage.Next.OutcomesReportTest do
  # Three uses of listed outcomes beside the card model:
  #
  #   * a wheel whose spin lands on one of three listed outcomes and whose
  #     coin flips to one of two; the run report counts, per command and
  #     outcome, the compared leaves whose real events matched it, and the
  #     counts equal the outcomes the journals as run record;
  #   * a ticket desk that queues a visit (the first outcome) or opens it
  #     with a ticket the desk makes (the second outcome, its ticket marked
  #     external()); a later entry uses the ticket read from the predicted
  #     state, and the desk must receive the real ticket it made;
  #   * an oracle that sometimes answers Maybe, which the simulator does not
  #     list: the leaf fails, its predicted events are the outcome PD
  #     assumed, and the failure's text says so.
  #
  # Every adapter call carries a value minted once per leaf, so a leaf run
  # twice would show as one value sent twice.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Failure, Report, StepSpec}

  alias PropertyDamage.Next.OutcomesReportTest.{
    Blue,
    Flip,
    Green,
    Heads,
    Maybe,
    No,
    Open,
    Queued,
    Red,
    Spin,
    Tails,
    Visit,
    Yes
  }

  @moduletag timeout: 1_200_000

  @seeds Enum.to_list(1..30)
  @slots 8

  @line "The simulator listed 2 outcomes for this leaf and the real events match none of them; " <>
          "the predicted events above are the outcome PropertyDamage assumed."

  for name <- ~w(Red Green Blue Heads Tails Yes No Maybe Queued) do
    defmodule Module.concat(__MODULE__, name) do
      @moduledoc false
      defstruct [:n]
    end
  end

  defmodule Noted do
    @moduledoc false
    defstruct []
  end

  defmodule Opened do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:n, ticket: external()]
  end

  defmodule Used do
    @moduledoc false
    defstruct [:ticket]
  end

  for name <- ~w(Spin Flip Ask Visit Open) do
    defmodule Module.concat(__MODULE__, name) do
      @moduledoc false
      use PropertyDamage.Next.Command
      defstruct [:n, :ref]

      def generator(_state, fields),
        do: Map.merge(%{n: integer(1..30), ref: mint_per_run(:uuid)}, fields)
    end
  end

  defmodule Note do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:ref]
    def generator(_state, fields), do: Map.merge(%{ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Use do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:ticket, :ref]
    def generator(_state, fields), do: Map.merge(%{ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    # `config` names the outcomes an Ask lists: two, three, or a plain list.
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.OutcomesReportTest, as: T

    @impl true
    def simulate(%T.Spin{n: n}, _state),
      do: T.outcomes([[%T.Red{n: n}], [%T.Green{n: n}], [%T.Blue{n: n}]])

    def simulate(%T.Flip{n: n}, _state), do: T.outcomes([[%T.Heads{n: n}], [%T.Tails{n: n}]])
    def simulate(%T.Note{}, _state), do: [%T.Noted{}]
    def simulate(%T.Open{n: n}, _state), do: T.outcomes([[%T.Queued{n: n}], [%T.Opened{n: n}]])
    def simulate(%T.Use{ticket: ticket}, _state), do: [%T.Used{ticket: ticket}]
  end

  for {name, listed} <- [Two: :two, Three: :three, Plain: :plain] do
    defmodule Module.concat([__MODULE__, name, Simulator]) do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator
      alias PropertyDamage.Next.OutcomesReportTest, as: T

      @listed listed

      @impl true
      def simulate(%T.Ask{n: n}, _state), do: T.ask(@listed, n)
    end

    defmodule Module.concat([__MODULE__, name, Model]) do
      @moduledoc false
      use PropertyDamage.Next.Model
      alias PropertyDamage.Next.OutcomesReportTest, as: T

      @simulator Module.concat([PropertyDamage.Next.OutcomesReportTest, name, Simulator])

      def steps, do: StepSpec.normalize([T.Ask])
      def simulator, do: @simulator
      def command_sequence_projection, do: T.Tickets
    end
  end

  defmodule Tickets do
    @moduledoc false
    # The tickets the desk opened, in order.
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.OutcomesReportTest, as: T

    @impl true
    def init, do: %{tickets: []}

    @impl true
    def apply(state, %T.Opened{ticket: ticket}), do: %{state | tickets: state.tickets ++ [ticket]}
    def apply(state, _event), do: state
  end

  defmodule WheelModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomesReportTest, as: T

    def steps, do: StepSpec.normalize([{T.Spin, weight: 2}, T.Flip, T.Note])
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Tickets
  end

  defmodule NoteModel do
    @moduledoc false
    # A model that lists no outcomes.
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomesReportTest, as: T

    def steps, do: StepSpec.normalize([T.Note])
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Tickets
  end

  defmodule DeskModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomesReportTest, as: T

    def steps do
      [T.Visit, T.Note]
      |> StepSpec.normalize()
      |> StepSpec.rewrite(once(&T.visit/1))
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Tickets
  end

  defmodule Service do
    @moduledoc false
    # The wheel lands by n modulo 3 and the coin by n's parity; the desk
    # opens a visit of even n with a ticket counted per execution and
    # queues the others; the oracle answers Maybe for n divisible by 5, No
    # for other even n and Yes otherwise. Tells the recorder of each call
    # and its answer.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.OutcomesReportTest, as: T

    @impl true
    def setup(config, _runtime) do
      {:ok, counter} = Agent.start(fn -> 0 end)
      {:ok, Map.put(config, :counter, counter)}
    end

    @impl true
    def teardown(%{counter: counter}) do
      if Process.alive?(counter), do: Agent.stop(counter)
      :ok
    end

    @impl true
    def execute(command, _assigns, context) do
      events = answer(command, context)
      send(context.recorder, {:service, command, events})
      {:ok, events}
    end

    defp answer(%T.Spin{n: n}, _context) do
      case rem(n, 3) do
        1 -> [%T.Red{n: n}]
        2 -> [%T.Green{n: n}]
        0 -> [%T.Blue{n: n}]
      end
    end

    defp answer(%T.Flip{n: n}, _context),
      do: if(rem(n, 2) == 0, do: [%T.Tails{n: n}], else: [%T.Heads{n: n}])

    defp answer(%T.Note{}, _context), do: [%T.Noted{}]

    defp answer(%T.Open{n: n}, context) when rem(n, 2) == 0 do
      count = Agent.get_and_update(context.counter, &{&1 + 1, &1 + 1})
      [%T.Opened{n: n, ticket: "ticket-#{count}"}]
    end

    defp answer(%T.Open{n: n}, _context), do: [%T.Queued{n: n}]
    defp answer(%T.Use{ticket: ticket}, _context), do: [%T.Used{ticket: ticket}]
    defp answer(%T.Ask{n: n}, _context) when rem(n, 5) == 0, do: [%T.Maybe{n: n}]
    defp answer(%T.Ask{n: n}, _context) when rem(n, 2) == 0, do: [%T.No{n: n}]
    defp answer(%T.Ask{n: n}, _context), do: [%T.Yes{n: n}]
  end

  @doc false
  def ask(:two, n), do: outcomes([[%Yes{n: n}], [%No{n: n}]])
  def ask(:three, n), do: outcomes([[%Yes{n: n}], [%No{n: n}], [%Maybe{n: n}]])
  def ask(:plain, n), do: [%Yes{n: n}]

  @doc false
  def visit(%StepSpec{command: Visit}) do
    [
      [
        {Open, as: :open, fields: fn %{parent: visit} -> %{n: visit.n} end},
        {Use,
         when: fn scope -> Command.event?(scope, :open, Opened) end,
         fields: fn %{state: state} -> %{ticket: List.last(state.tickets)} end}
      ]
    ]
  end

  def visit(spec), do: spec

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

  defp ask_model(name), do: Module.concat([__MODULE__, name, Model])

  defp run(model, seed, opts \\ []) do
    [
      model: model,
      adapter: Service,
      config: %{recorder: self()},
      seed: seed,
      max_steps: @slots,
      max_plans: 1,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp replay(model, journal),
    do: Next.replay(journal, model: model, adapter: Service, config: %{recorder: self()})

  defp as_run(model, seed) do
    journal = Next.plan(model, seed, max_steps: @slots).journal
    assert {:ok, %{plans: 1, journal: as_run}} = replay(model, journal)
    as_run
  end

  defp calls(acc \\ []) do
    receive do
      {:service, command, events} -> calls([{command, events} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp leaves(%{leaves: nil} = step), do: [%{key: step.key, command: step.command}]
  defp leaves(%{leaves: leaves}), do: leaves

  defp plan_leaves(plan), do: Enum.flat_map(plan.steps, &leaves/1)

  defp recorded(journal, leaf), do: Map.get(journal.entries, {leaf, :outcome}, 1)

  defp taken_count(journal),
    do:
      Enum.count(journal.entries, fn {key, index} -> match?({_, :outcome}, key) and index != 1 end)

  # The report's outcome rows, read without naming the field in code, so
  # that this file compiles where the report has no such field.
  defp outcome_rows(report) do
    case report |> Map.to_list() |> List.keyfind(:outcomes, 0) do
      {:outcomes, rows} -> rows
      nil -> flunk("PropertyDamage.Next.Report has no outcomes field")
    end
  end

  @listed %{Spin => [[Red], [Green], [Blue]], Flip => [[Heads], [Tails]]}

  # Per command and outcome, the leaves of the plan rebuilt from a journal
  # as run whose command lists outcomes, counted by the outcome recorded.
  defp recount(model, as_run) do
    model
    |> Next.plan(as_run)
    |> plan_leaves()
    |> Enum.filter(&Map.has_key?(@listed, &1.command.__struct__))
    |> Enum.frequencies_by(&{&1.command.__struct__, recorded(as_run, &1.key)})
  end

  describe "the report of a wheel with three outcomes" do
    test "each outcome is taken, and the report counts what the journals as run record" do
      rows =
        for seed <- @seeds do
          assert {:ok, report} = run(WheelModel, seed)
          as_run = as_run(WheelModel, seed)
          calls()
          {report, recount(WheelModel, as_run)}
        end

      for {report, recount} <- rows do
        rows = outcome_rows(report)
        commands = recount |> Map.keys() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

        expected =
          for command <- Enum.sort(commands),
              {events, index} <- Enum.with_index(@listed[command], 1) do
            %{
              command: command,
              outcome: index,
              events: events,
              count: Map.get(recount, {command, index}, 0)
            }
          end

        assert rows == expected

        text = Report.format(report)

        for row <- rows do
          assert text =~ inspect(row.command)
          assert text =~ Integer.to_string(row.outcome)
          assert text =~ Integer.to_string(row.count)
          for event <- row.events, do: assert(text =~ inspect(event))
        end
      end

      taken =
        rows
        |> Enum.flat_map(fn {report, _recount} -> outcome_rows(report) end)
        |> Enum.group_by(&{&1.command, &1.outcome}, & &1.count)
        |> Map.new(fn {key, counts} -> {key, Enum.sum(counts)} end)

      IO.puts("wheel: outcomes taken #{inspect(Enum.sort(taken))}")

      for index <- 1..3, do: assert(Map.get(taken, {Spin, index}, 0) > 0)
      for index <- 1..2, do: assert(Map.get(taken, {Flip, index}, 0) > 0)
    end

    test "control: a model that lists no outcomes reports none" do
      assert {:ok, report} = run(NoteModel, 1)
      calls()
      assert outcome_rows(report) == []
    end
  end

  describe "a ticket made inside the second outcome" do
    test "the desk receives the real ticket it made; a queued visit sends no use" do
      rows =
        for seed <- @seeds do
          assert {:ok, _report} = run(DeskModel, seed)
          calls()
        end

      pairs = rows |> Enum.flat_map(&Enum.chunk_every(&1, 2, 1, :discard))

      used =
        for [{%Open{}, [%Opened{ticket: ticket}]}, {%Use{} = use, _events}] <- pairs,
            do: {ticket, use.ticket}

      queued_then_used =
        Enum.count(pairs, &match?([{%Open{}, [%Queued{}]}, {%Use{}, _events}], &1))

      queued = rows |> List.flatten() |> Enum.count(&match?({%Open{}, [%Queued{}]}, &1))
      uses = rows |> List.flatten() |> Enum.count(&match?({%Use{}, _events}, &1))

      IO.puts(
        "ticket desk: #{uses} uses, #{length(used)} right after an opened visit; " <>
          "#{queued} queued visits, #{queued_then_used} followed by a use"
      )

      assert used != []
      assert length(used) == uses
      for {made, received} <- used, do: assert(is_binary(made) and received == made)
      assert queued > 0
      assert queued_then_used == 0
    end
  end

  describe "an answer no listed outcome matches" do
    # The seeds whose plan holds an Ask the oracle answers Maybe, and that
    # leaf with its command.
    defp maybe_leaves(model) do
      for seed <- @seeds,
          leaf = model |> Next.plan(seed, max_steps: @slots) |> maybe_leaf(),
          do: {seed, leaf}
    end

    defp maybe_leaf(plan),
      do: plan |> plan_leaves() |> Enum.find(&(rem(&1.command.n, 5) == 0))

    test "fails at that leaf with the assumed outcome as its prediction, and says so" do
      model = ask_model(Two)
      expected = maybe_leaves(model)
      results = for seed <- @seeds, do: {seed, run(model, seed)}
      calls()

      failed =
        for {seed, {:error, %Failure{} = failure}} <- results do
          {^seed, leaf} = List.keyfind(expected, seed, 0)
          n = leaf.command.n

          assert {:events_differ, key, predicted, real} = failure.reason
          assert key == leaf.key
          assert predicted == [%Yes{n: n}]
          assert real == [%Maybe{n: n}]
          assert Failure.format(failure) =~ @line
          seed
        end

      IO.puts("no listed outcome: failed #{length(failed)} of #{length(expected)}")

      assert expected != []
      assert Enum.sort(failed) == Enum.map(expected, &elem(&1, 0))
    end

    test "a replay of a journal recording outcome 2 at that leaf predicts outcome 2" do
      model = ask_model(Two)

      for {seed, leaf} <- maybe_leaves(model) do
        journal = Next.plan(model, seed, max_steps: @slots).journal
        journal = %{journal | entries: Map.put(journal.entries, {leaf.key, :outcome}, 2)}

        assert {:error, %Failure{reason: {:events_differ, key, predicted, _real}} = failure} =
                 replay(model, journal)

        assert key == leaf.key
        assert predicted == [%No{n: leaf.command.n}]
        assert Failure.format(failure) =~ @line
      end

      calls()
    end

    test "the report counts the leaves that matched before the failing one, and no shrink run" do
      model = ask_model(Two)

      for {seed, leaf} <- maybe_leaves(model) do
        assert {:error, %Failure{} = failure} = run(model, seed)
        assert {:error, %Failure{} = shrunk} = run(model, seed, shrink: true)
        calls()

        before =
          model
          |> Next.plan(failure.journal)
          |> plan_leaves()
          |> Enum.take_while(&(&1.key != leaf.key))

        rows = outcome_rows(failure.report)
        assert rows |> Enum.map(& &1.count) |> Enum.sum() == length(before)
        assert outcome_rows(shrunk.report) == rows
      end
    end

    test "control: listed as a third outcome, the same answer fails no plan" do
      model = ask_model(Three)
      expected = maybe_leaves(model)
      failed = Enum.count(@seeds, &match?({:error, _}, run(model, &1)))
      calls()

      IO.puts("third outcome listed: failed #{failed} of #{length(expected)}")

      assert expected != []
      assert failed == 0
    end

    test "control: a leaf with one plain outcome prints no line about listed outcomes" do
      model = ask_model(Plain)
      failures = for seed <- @seeds, {:error, failure} <- [run(model, seed)], do: failure
      calls()

      assert failures != []

      for failure <- failures do
        assert {:events_differ, _key, _predicted, _real} = failure.reason
        refute Failure.format(failure) =~ "The simulator listed"
      end
    end
  end

  describe "the leaves a run sends" do
    test "no leaf runs twice, over the wheel, the desk and the oracle" do
      wheel =
        for seed <- @seeds do
          {:ok, _report} = run(WheelModel, seed)
          {calls(), taken_count(as_run(WheelModel, seed))}
        end

      desk =
        for seed <- @seeds do
          {:ok, _report} = run(DeskModel, seed)
          {calls(), taken_count(as_run(DeskModel, seed))}
        end

      oracle =
        for model <- [ask_model(Two), ask_model(Three)], seed <- @seeds do
          taken =
            case run(model, seed) do
              {:error, %Failure{journal: journal}} -> taken_count(journal)
              {:ok, _report} -> 0
            end

          {calls(), taken}
        end

      rows = wheel ++ desk ++ oracle
      sent = rows |> Enum.flat_map(&elem(&1, 0)) |> Enum.frequencies_by(&elem(&1, 0).ref)
      most = sent |> Map.values() |> Enum.max()
      taken = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "wheel, desk and oracle: #{map_size(sent)} leaves sent, at most #{most} call per " <>
          "leaf, #{taken} other outcomes taken"
      )

      assert most == 1
      assert taken > 0
    end
  end
end
