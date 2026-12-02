defmodule PropertyDamage.Next.OutcomesTest do
  # A simulator may list several correct outcomes for one command with
  # `PropertyDamage.Next.outcomes/1`. Generation assumes the outcome the
  # journal records for the leaf, the first listed when it records none, and
  # a run that sees another listed outcome records it under
  # `{leaf_key, :outcome}` and goes on with the plan rebuilt from that
  # journal.
  #
  # The model asks a question whose answer is `Yes` or `No`; `Tally` reads
  # the count of `No` answers from the predicted state, and `Follow` is an
  # entry sent only after a predicted `No`. Every simulator reaches
  # `outcomes/1` at run time, through `outcomes/1` below, so this file
  # compiles where the function does not exist yet; one test compiles a
  # simulator that imports it, as a model author writes it.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Failure, Journal, StepSpec}

  @format :property_damage_next_journal
  @phrase "outcomes inside lanes are not supported yet"

  defmodule Yes do
    @moduledoc false
    defstruct [:n]
  end

  defmodule No do
    @moduledoc false
    defstruct [:n]
  end

  defmodule Booked do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct id: external()
  end

  defmodule Tallied do
    @moduledoc false
    defstruct [:seen]
  end

  defmodule Followed do
    @moduledoc false
    defstruct []
  end

  defmodule Ask do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n, :ref]

    def generator(_state, fields),
      do: Map.merge(%{n: integer(1..9), ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Go do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: integer(1..9)}, fields)
  end

  defmodule Tally do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:seen, :ref]
    def generator(state), do: %{seen: state.nos, ref: mint_per_run(:uuid)}
  end

  defmodule Follow do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:ref]
    def generator(_state, fields), do: Map.merge(%{ref: mint_per_run(:uuid)}, fields)
  end

  defmodule Nos do
    @moduledoc false
    # The number of No answers so far.
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.OutcomesTest, as: T

    @impl true
    def init, do: %{nos: 0}

    @impl true
    def apply(state, %T.No{}), do: %{state | nos: state.nos + 1}
    def apply(state, _event), do: state
  end

  # One simulator per way of answering an Ask. The other commands are
  # predicted the same way by each.
  for {name, kind} <- [
        Two: :two,
        Plain: :plain,
        One: :one,
        Empty: :empty,
        NotList: :not_list,
        Equal: :equal,
        Nested: :nested,
        Multi: :multi
      ] do
    defmodule Module.concat([PropertyDamage.Next.OutcomesTest, name, Simulator]) do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator
      alias PropertyDamage.Next.OutcomesTest, as: T

      @kind kind

      @impl true
      def simulate(%T.Ask{n: n}, _state), do: T.ask(@kind, n)
      def simulate(%T.Tally{seen: seen}, _state), do: [%T.Tallied{seen: seen}]
      def simulate(%T.Follow{}, _state), do: [%T.Followed{}]
    end

    defmodule Module.concat([PropertyDamage.Next.OutcomesTest, name, Model]) do
      @moduledoc false
      use PropertyDamage.Next.Model
      alias PropertyDamage.Next.OutcomesTest, as: T

      @simulator Module.concat([PropertyDamage.Next.OutcomesTest, name, Simulator])

      def steps, do: T.question_steps()
      def simulator, do: @simulator
      def command_sequence_projection, do: T.Nos
    end
  end

  defmodule GoModel do
    @moduledoc false
    # A Go step asks, then follows when the answer is predicted to be No.
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomesTest, as: T

    def steps do
      [{T.Go, weight: 2}, T.Tally]
      |> StepSpec.normalize()
      |> StepSpec.rewrite(once(&T.go/1))
    end

    def simulator, do: PropertyDamage.Next.OutcomesTest.Two.Simulator
    def command_sequence_projection, do: T.Nos
  end

  defmodule Service do
    @moduledoc false
    # Answers each Ask as `config.mode` says, keeps its own count of No
    # answers for Tally, and tells the recorder of each call.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.OutcomesTest, as: T

    @impl true
    def setup(config, _runtime) do
      {:ok, nos} = Agent.start(fn -> 0 end)
      {:ok, Map.put(config, :nos, nos)}
    end

    @impl true
    def teardown(%{nos: nos}) do
      if Process.alive?(nos), do: Agent.stop(nos)
      :ok
    end

    @impl true
    def execute(command, _assigns, context) do
      if pid = context[:recorder], do: send(pid, {:service_call, command})
      reply(command, context)
    end

    defp reply(%T.Ask{n: n}, context) do
      case answer(context.mode, n) do
        :yes ->
          {:ok, [%T.Yes{n: n}]}

        :no ->
          Agent.update(context.nos, &(&1 + 1))
          {:ok, [%T.No{n: n}]}

        :booked ->
          {:ok, [%T.Booked{id: "b-1"}]}

        :down ->
          {:error, :down}

        :raise ->
          raise "the service is down"
      end
    end

    defp reply(%T.Tally{}, context), do: {:ok, [%T.Tallied{seen: Agent.get(context.nos, & &1)}]}
    defp reply(%T.Follow{}, _context), do: {:ok, [%T.Followed{}]}

    defp answer(:parity, n), do: if(rem(n, 2) == 0, do: :no, else: :yes)
    defp answer(:yes, _n), do: :yes
    defp answer(:booked, _n), do: :booked
    defp answer(failing, n) when failing in [:down, :raise] and n in [1, 3], do: :no
    defp answer(failing, n) when failing in [:down, :raise] and rem(n, 2) == 0, do: failing
    defp answer(_failing, _n), do: :yes
  end

  # An Ask answered as the simulator of `kind` predicts it.
  @doc false
  def ask(:two, n), do: outcomes([[%Yes{n: n}], [%No{n: n}]])
  def ask(:plain, n), do: [%Yes{n: n}, %No{n: n}]
  def ask(:one, n), do: outcomes([[%Yes{n: n}]])
  def ask(:empty, _n), do: outcomes([])
  def ask(:not_list, n), do: outcomes([[%Yes{n: n}], %No{n: n}])
  def ask(:equal, n), do: outcomes([[%Yes{n: n}], [%Yes{n: n}]])
  def ask(:nested, n), do: [outcomes([[%Yes{n: n}], [%No{n: n}]])]
  def ask(:multi, n), do: outcomes([[%Yes{n: n}], [%Booked{}], [%Booked{id: "b-1"}]])

  @doc false
  def question_steps, do: StepSpec.normalize([{Ask, weight: 3}, Tally])

  @doc false
  def go(%StepSpec{command: Go}) do
    [
      [
        {Ask, as: :ask, fields: fn %{parent: go} -> %{n: go.n} end},
        {Follow, when: fn scope -> Command.event?(scope, :ask, No) end}
      ]
    ]
  end

  def go(spec), do: spec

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

  defp model(name), do: Module.concat([__MODULE__, name, Model])

  defp leaves(%{leaves: nil} = step), do: [%{key: step.key, command: step.command}]
  defp leaves(%{leaves: leaves}), do: leaves

  defp plan_leaves(plan), do: Enum.flat_map(plan.steps, &leaves/1)

  defp ask_leaves(plan), do: plan |> plan_leaves() |> Enum.filter(&is_struct(&1.command, Ask))

  defp outcome_entries(journal),
    do: Map.filter(journal.entries, fn {key, _index} -> match?({_leaf, :outcome}, key) end)

  # The outcome a journal records for a leaf: 1 when it records none.
  defp recorded(journal, leaf), do: Map.get(journal.entries, {leaf, :outcome}, 1)

  defp run(model, mode, seed, opts \\ []) do
    [
      model: model,
      adapter: Service,
      config: %{recorder: self(), mode: mode},
      seed: seed,
      max_steps: 6,
      max_plans: 1,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp replay(model, journal, mode, opts \\ []) do
    config = %{recorder: self(), mode: mode}
    Next.replay(journal, [model: model, adapter: Service, config: config] ++ opts)
  end

  defp service_calls(acc \\ []) do
    receive do
      {:service_call, command} -> service_calls([command | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp message_of(fun) do
    error = assert_raise ArgumentError, fun
    error.message
  end

  describe "outcomes/1 refusals" do
    test "an empty list of outcomes raises naming the command; one outcome plans" do
      message = message_of(fn -> Next.plan(model(Empty), 1, max_steps: 4) end)
      assert message =~ inspect(Ask)

      plan = Next.plan(model(One), 1, max_steps: 4)

      for leaf <- ask_leaves(plan),
          do: assert(plan.predicted[leaf.key] == [%Yes{n: leaf.command.n}])

      assert ask_leaves(plan) != []
    end

    test "an outcome that is not a list raises naming the command; lists plan" do
      message = message_of(fn -> Next.plan(model(NotList), 1, max_steps: 4) end)
      assert message =~ inspect(Ask)

      assert %Next.Plan{} = Next.plan(model(Two), 1, max_steps: 4)
    end

    test "two outcomes equal as predictions raise naming the command; different ones plan" do
      message = message_of(fn -> Next.plan(model(Equal), 1, max_steps: 4) end)
      assert message =~ inspect(Ask)

      assert %Next.Plan{} = Next.plan(model(Two), 1, max_steps: 4)
    end

    test "outcomes inside the returned list raise naming the command; the whole result plans" do
      message = message_of(fn -> Next.plan(model(Nested), 1, max_steps: 4) end)
      assert message =~ inspect(Ask)

      assert %Next.Plan{} = Next.plan(model(Two), 1, max_steps: 4)
    end
  end

  describe "the assumed outcome" do
    test "a plan from a seed predicts the first outcome at every leaf, and the state follows it" do
      plans = for seed <- 1..10, do: Next.plan(model(Two), seed, max_steps: 6)
      asks = Enum.flat_map(plans, &ask_leaves/1)

      tallies =
        plans |> Enum.flat_map(&plan_leaves/1) |> Enum.filter(&is_struct(&1.command, Tally))

      IO.puts("assumed outcome: #{length(asks)} ask leaves, #{length(tallies)} tallies")

      assert asks != []
      assert tallies != []

      for plan <- plans,
          leaf <- ask_leaves(plan),
          do: assert(plan.predicted[leaf.key] == [%Yes{n: leaf.command.n}])

      for leaf <- tallies, do: assert(leaf.command.seen == 0)
    end

    test "control: a plain list of two events stays one outcome" do
      plan = Next.plan(model(Plain), 1, max_steps: 6)
      asks = ask_leaves(plan)

      assert asks != []

      for leaf <- asks,
          do:
            assert(plan.predicted[leaf.key] == [%Yes{n: leaf.command.n}, %No{n: leaf.command.n}])

      assert {:error, %Failure{reason: {:events_differ, key, predicted, real}}} =
               run(model(Plain), :yes, 1)

      assert key == hd(asks).key
      assert predicted == [%Yes{n: hd(asks).command.n}, %No{n: hd(asks).command.n}]
      assert real == [%Yes{n: hd(asks).command.n}]
    end

    test "a journal recording outcome 2 predicts it, and the state, the gates and later draws follow" do
      {plan, go} =
        Enum.find_value(1..40, fn seed ->
          plan = Next.plan(GoModel, seed, max_steps: 6)
          go = Enum.find_index(plan.steps, &is_struct(&1.command, Go))

          if go && Enum.any?(Enum.drop(plan.steps, go + 1), &is_struct(&1.command, Tally)),
            do: {plan, Enum.at(plan.steps, go)}
        end)

      leaf = {go.key, 0}
      assert recorded(plan.journal, leaf) == 1
      assert [%{command: %Ask{}}] = go.leaves
      assert plan.predicted[leaf] == [%Yes{n: go.command.n}]

      journal = %{plan.journal | entries: Map.put(plan.journal.entries, {leaf, :outcome}, 2)}
      rebuilt = Next.plan(GoModel, journal)
      step = Enum.find(rebuilt.steps, &(&1.key == go.key))

      assert rebuilt.predicted[leaf] == [%No{n: go.command.n}]
      assert recorded(rebuilt.journal, leaf) == 2
      assert [%{command: %Ask{}}, %{key: {_, 1}, command: %Follow{}}] = step.leaves

      later = Enum.filter(rebuilt.steps, &(&1.key > go.key and is_struct(&1.command, Tally)))
      assert later != []
      for tally <- later, do: assert(tally.command.seen >= 1)
    end
  end

  describe "the outcome a run takes" do
    test "a run records the outcome the system took, and a replay of that journal takes no other outcome" do
      rows =
        for seed <- 1..10 do
          journal = Next.plan(model(Two), seed, max_steps: 6).journal

          assert {:ok, %{plans: 1, kept: _, journal: as_run}} =
                   replay(model(Two), journal, :parity)

          assert {:ok, _report} = run(model(Two), :parity, seed)
          {as_run, Next.plan(model(Two), as_run)}
        end

      taken =
        for {as_run, rebuilt} <- rows, leaf <- ask_leaves(rebuilt) do
          expected = if rem(leaf.command.n, 2) == 0, do: 2, else: 1
          assert recorded(as_run, leaf.key) == expected

          assert rebuilt.predicted[leaf.key] ==
                   if(expected == 2,
                     do: [%No{n: leaf.command.n}],
                     else: [%Yes{n: leaf.command.n}]
                   )

          expected
        end

      took = Enum.count(taken, &(&1 == 2))
      IO.puts("parity: #{took} of #{length(taken)} asks took outcome 2")
      assert took > 0

      for {as_run, _rebuilt} <- rows do
        assert {:ok, %{journal: again}} = replay(model(Two), as_run, :parity)
        assert outcome_entries(again) == outcome_entries(as_run)
      end
    end

    test "a replay starts from the recorded outcome and goes back to the first" do
      plan = Next.plan(model(Two), 2, max_steps: 6)
      asks = ask_leaves(plan)
      assert asks != []

      entries = Enum.reduce(asks, plan.journal.entries, &Map.put(&2, {&1.key, :outcome}, 2))
      journal = %{plan.journal | entries: entries}

      assert {:ok, %{journal: as_run}} = replay(model(Two), journal, :yes)
      for leaf <- asks, do: assert(recorded(as_run, leaf.key) == 1)
    end

    test "when several other outcomes match, the first listed wins" do
      plan = Next.plan(model(Multi), 1, max_steps: 6)
      asks = ask_leaves(plan)
      assert asks != []

      assert {:ok, %{journal: as_run}} = replay(model(Multi), plan.journal, :booked)
      for leaf <- asks, do: assert(recorded(as_run, leaf.key) == 2)
    end

    test "a leaf whose call fails takes no other outcome; the earlier leaves record theirs" do
      for mode <- [:down, :raise] do
        failures =
          for seed <- 1..30,
              match?({:error, _}, result = run(model(Two), mode, seed)),
              do: elem(result, 1)

        assert failures != []

        recorded_before =
          for %Failure{} = failure <- failures do
            failing = failing_leaf(Next.plan(model(Two), failure.journal))

            case {mode, failure.reason} do
              {:down, {:adapter_error, :down}} -> :ok
              {:raise, {:raise, %RuntimeError{}}} -> :ok
              other -> flunk("unexpected failure #{inspect(other)}")
            end

            assert rem(failing.command.n, 2) == 0
            refute Map.has_key?(failure.journal.entries, {failing.key, :outcome})

            failure.journal.entries
            |> Map.keys()
            |> Enum.count(&match?({_leaf, :outcome}, &1))
          end

        IO.puts(
          "#{mode}: #{length(failures)} failing plans, outcomes recorded before: #{Enum.sum(recorded_before)}"
        )

        assert Enum.sum(recorded_before) > 0
      end
    end
  end

  # The first Ask leaf whose call fails: the first even n.
  defp failing_leaf(plan), do: plan |> ask_leaves() |> Enum.find(&(rem(&1.command.n, 2) == 0))

  describe "a simulator written as a model author writes it" do
    @imported PropertyDamage.Next.OutcomesTest.Imported

    test "the import form compiles, plans the first outcome and runs" do
      outcomes!()

      unless Code.ensure_loaded?(Module.concat(@imported, Model)) do
        Code.compile_string("""
        defmodule #{inspect(@imported)}.Simulator do
          @behaviour PropertyDamage.Model.Simulator
          import PropertyDamage.Next, only: [outcomes: 1]
          alias PropertyDamage.Next.OutcomesTest.{Ask, Follow, Followed, No, Tallied, Tally, Yes}

          def simulate(%Ask{n: n}, _state), do: outcomes([[%Yes{n: n}], [%No{n: n}]])
          def simulate(%Tally{seen: seen}, _state), do: [%Tallied{seen: seen}]
          def simulate(%Follow{}, _state), do: [%Followed{}]
        end

        defmodule #{inspect(@imported)}.Model do
          use PropertyDamage.Next.Model

          def steps, do: PropertyDamage.Next.OutcomesTest.question_steps()
          def simulator, do: #{inspect(@imported)}.Simulator
          def command_sequence_projection, do: PropertyDamage.Next.OutcomesTest.Nos
        end
        """)
      end

      model = Module.concat(@imported, Model)
      plan = Next.plan(model, 4, max_steps: 6)
      asks = ask_leaves(plan)

      assert asks != []
      for leaf <- asks, do: assert(plan.predicted[leaf.key] == [%Yes{n: leaf.command.n}])

      assert {:ok, %{journal: as_run}} = replay(model, plan.journal, :parity)

      for leaf <- ask_leaves(Next.plan(model, as_run)),
          do:
            assert(recorded(as_run, leaf.key) == if(rem(leaf.command.n, 2) == 0, do: 2, else: 1))

      assert {:ok, _report} = run(model, :parity, 4)
    end
  end

  describe "the journal" do
    test "a saved journal is format version 4" do
      journal = Next.plan(model(Plain), 3, max_steps: 6).journal
      assert {@format, 4, _content} = journal |> Journal.to_binary() |> :erlang.binary_to_term()
    end

    test "a binary saved in format version 1, 2 or 3 is refused, naming its version and version 4" do
      for version <- [1, 2, 3] do
        older =
          :erlang.term_to_binary(
            {@format, version, %{seed: 1, max_steps: 1, entries: %{}, fingerprint: nil}}
          )

        message = message_of(fn -> Journal.from_binary(older) end)
        assert message =~ "format version #{version}"
        assert message =~ "version 4"
      end
    end

    test "a journal holding an outcome entry saves as version 4 and loads back equal" do
      journal = Next.plan(model(Plain), 3, max_steps: 6).journal

      leaf =
        journal |> then(&Next.plan(model(Plain), &1)) |> ask_leaves() |> hd() |> Map.fetch!(:key)

      journal = %{journal | entries: Map.put(journal.entries, {leaf, :outcome}, 2)}
      binary = Journal.to_binary(journal)

      assert {@format, 4, _content} = :erlang.binary_to_term(binary)
      assert Journal.from_binary(binary) == journal
    end
  end

  describe "lanes" do
    defmodule PlainOneSimulator do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator
      alias PropertyDamage.Next.OutcomesTest, as: T

      @impl true
      def simulate(%T.Ask{n: n}, _state), do: [%T.Yes{n: n}]
      def simulate(%T.Tally{seen: seen}, _state), do: [%T.Tallied{seen: seen}]
      def simulate(%T.Follow{}, _state), do: [%T.Followed{}]
    end

    defmodule TwinModel do
      @moduledoc false
      # The spec list of the outcomes model, with a simulator that lists none.
      use PropertyDamage.Next.Model
      alias PropertyDamage.Next.OutcomesTest, as: T

      def steps, do: T.question_steps()
      def simulator, do: PropertyDamage.Next.OutcomesTest.PlainOneSimulator
      def command_sequence_projection, do: T.Nos
    end

    test "a two-lane plan of a model with outcomes raises in plan/3, run/1 and replay/2 before any leaf runs" do
      model = model(Two)
      lanes = [max_steps: 2, lanes: 2]

      messages = [
        message_of(fn -> Next.plan(model, 1, lanes) end),
        message_of(fn -> run(model, :yes, 1, lanes) end),
        message_of(fn ->
          replay(model, Next.plan(TwinModel, 1, lanes).journal, :yes)
        end)
      ]

      for message <- messages do
        assert message =~ inspect(model)
        assert message =~ @phrase
      end

      assert service_calls() == []
    end

    test "control: the same model runs with one lane" do
      assert {:ok, _report} = run(model(Two), :parity, 1, max_steps: 2, max_plans: 3)
      assert {:ok, _report} = run(model(Two), :parity, 1, max_steps: 2, max_plans: 3, lanes: 1)
    end

    test "control: a model without outcomes runs two lanes" do
      assert {:ok, _report} = run(TwinModel, :yes, 1, max_steps: 2, max_plans: 3, lanes: 2)
      assert service_calls() != []
    end
  end
end
