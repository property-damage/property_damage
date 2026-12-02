defmodule PropertyDamage.Next.MaybeExternalTest do
  # `PropertyDamage.maybe_external/0` marks a field the system under test
  # may mint or may leave `nil`. In the new engine, a real `nil` passes and
  # a later command that picks the value is sent `nil`; a real value
  # behaves exactly as one marked `external()`: a placeholder in the
  # prediction, the strict rule, the journal and the printed failure. In
  # today's engine it behaves exactly as `external()`.
  #
  # The event modules marked maybe_external() are compiled when a test
  # first needs them, so this file compiles without the marker.
  use ExUnit.Case, async: true

  alias PropertyDamage.External
  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal, Placeholder}

  @maybe_issued PropertyDamage.Next.MaybeExternalTest.MaybeIssued
  @maybe_created PropertyDamage.Next.MaybeExternalTest.MaybeCreated

  # --- The new engine: a ticket service

  defmodule Issued do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:n, ticket: external()]
  end

  defmodule Redeemed do
    @moduledoc false
    defstruct [:ticket]
  end

  defmodule Issue do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: integer(1..9)}, fields)
  end

  defmodule Redeem do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:ticket]

    def possible?(%{state: state}), do: state.tickets != []

    def generator(state, fields), do: Map.merge(%{ticket: member_of(state.tickets)}, fields)
  end

  defmodule Tickets do
    @moduledoc false
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.MaybeExternalTest.Redeemed

    @impl true
    def init, do: %{tickets: []}

    @impl true
    def apply(state, %Redeemed{}), do: state
    def apply(state, %{ticket: ticket}), do: %{state | tickets: state.tickets ++ [ticket]}
  end

  for {name, issued} <- [
        {Marked, PropertyDamage.Next.MaybeExternalTest.Issued},
        {Maybe, PropertyDamage.Next.MaybeExternalTest.MaybeIssued}
      ] do
    defmodule Module.concat([PropertyDamage.Next.MaybeExternalTest, name, Simulator]) do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator
      alias PropertyDamage.Next.MaybeExternalTest.{Issue, Redeem, Redeemed}

      @issued issued

      @impl true
      def simulate(%Issue{n: n}, _state), do: [struct(@issued, n: n)]
      def simulate(%Redeem{ticket: ticket}, _state), do: [%Redeemed{ticket: ticket}]
    end

    defmodule Module.concat([PropertyDamage.Next.MaybeExternalTest, name, Model]) do
      @moduledoc false
      use PropertyDamage.Next.Model
      alias PropertyDamage.Next.MaybeExternalTest.{Issue, Redeem, Tickets}
      alias PropertyDamage.Next.StepSpec

      @simulator Module.concat([PropertyDamage.Next.MaybeExternalTest, name, Simulator])

      def steps, do: StepSpec.normalize([Issue, {Redeem, when: &Redeem.possible?/1}])
      def simulator, do: @simulator
      def command_sequence_projection, do: Tickets
    end
  end

  defmodule TicketService do
    @moduledoc false
    # Mints tickets counted from 1 per execution and sends the recorder
    # `{:redeem, ticket}` per redeem. The config's `:fault` picks a wrong
    # answer: `:nil_ticket` answers every ticket `nil`, `:other_ticket`
    # answers each redeem with a ticket it was not sent, and `:other_n`
    # answers each issue with its `n` raised by 1.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.MaybeExternalTest.{Issue, Redeem, Redeemed}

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
    def execute(%Issue{n: n}, _assigns, context) do
      count = Agent.get_and_update(context.counter, &{&1 + 1, &1 + 1})
      ticket = if context[:fault] == :nil_ticket, do: nil, else: "ticket-#{count}"
      n = if context[:fault] == :other_n, do: n + 1, else: n
      {:ok, [struct(context.issued, n: n, ticket: ticket)]}
    end

    def execute(%Redeem{ticket: ticket}, _assigns, context) do
      send(context.recorder, {:redeem, ticket})
      answered = if context[:fault] == :other_ticket, do: "ticket-other", else: ticket
      {:ok, [%Redeemed{ticket: answered}]}
    end
  end

  # --- Today's engine: a producer and a consumer of its id

  defmodule Created do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:label, id: external()]
  end

  defmodule Create do
    @moduledoc false
    @behaviour PropertyDamage.Command
    defstruct [:label]

    @impl true
    def generator(overrides) do
      StreamData.fixed_map(
        PropertyDamage.Generator.merge_overrides(%{label: StreamData.constant("x")}, overrides)
      )
    end
  end

  defmodule Use do
    @moduledoc false
    @behaviour PropertyDamage.Command
    defstruct [:target]

    @impl true
    def generator(overrides) do
      StreamData.fixed_map(
        PropertyDamage.Generator.merge_overrides(%{target: StreamData.constant(nil)}, overrides)
      )
    end
  end

  defmodule Created.Projection do
    @moduledoc false
    @behaviour PropertyDamage.Model.Projection

    @impl true
    def init, do: %{created: []}

    @impl true
    def apply(state, %{label: _label, id: id}), do: %{state | created: [id | state.created]}
    def apply(state, _event), do: state
  end

  defmodule Consumer do
    @moduledoc false
    # Create answers the id the config's `:answer` names, or a fresh
    # `"real-..."` id; Use sends the test the target it was handed.
    use PropertyDamage.Adapter
    alias PropertyDamage.Next.MaybeExternalTest.{Create, Use}

    @impl true
    def setup(config), do: {:ok, config}

    @impl true
    def execute(%Create{label: label}, config, _runtime) do
      id =
        if Map.has_key?(config, :answer),
          do: config.answer,
          else: "real-#{System.unique_integer([:positive])}"

      {:ok, [struct(config.event, label: label, id: id)]}
    end

    def execute(%Use{target: target}, %{test_pid: pid}, _runtime) do
      send(pid, {:used, target})
      {:ok, []}
    end

    @impl true
    def teardown(_ctx), do: :ok
  end

  for {name, event} <- [
        {MarkedToday, PropertyDamage.Next.MaybeExternalTest.Created},
        {MaybeToday, PropertyDamage.Next.MaybeExternalTest.MaybeCreated}
      ] do
    defmodule Module.concat(PropertyDamage.Next.MaybeExternalTest, name) do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator
      use PropertyDamage.Model
      alias PropertyDamage.Generator
      alias PropertyDamage.Next.MaybeExternalTest.{Create, Use}

      @event event

      @impl true
      def commands do
        [
          Create,
          {Use,
           when: fn state -> state.created != [] end,
           overrides: fn state -> %{target: Generator.external_from(state, path: [:id])} end}
        ]
      end

      @impl true
      def command_sequence_projection,
        do: PropertyDamage.Next.MaybeExternalTest.Created.Projection

      @impl true
      def simulator, do: __MODULE__

      @impl PropertyDamage.Model.Simulator
      def simulate(%Create{label: label}, _state), do: [struct(@event, label: label)]
      def simulate(_command, _state), do: []
    end
  end

  # --- Helpers

  # Compiles the event modules marked maybe_external(), or fails the test
  # when PropertyDamage does not define the marker.
  defp define_maybe_events! do
    Code.ensure_loaded!(PropertyDamage)

    assert function_exported?(PropertyDamage, :maybe_external, 0),
           "PropertyDamage.maybe_external/0 is not defined"

    for {module, fields} <- [
          {@maybe_issued, "[:n, ticket: maybe_external()]"},
          {@maybe_created, "[:label, id: maybe_external()]"}
        ],
        not Code.ensure_loaded?(module) do
      Code.compile_string("""
      defmodule #{inspect(module)} do
        import PropertyDamage, only: [maybe_external: 0]
        defstruct #{fields}
      end
      """)
    end

    :ok
  end

  defp model(:marked), do: PropertyDamage.Next.MaybeExternalTest.Marked.Model
  defp model(:maybe), do: PropertyDamage.Next.MaybeExternalTest.Maybe.Model

  defp issued(:marked), do: Issued
  defp issued(:maybe), do: @maybe_issued

  defp run(marker, seed, opts \\ []) do
    {fault, opts} = Keyword.pop(opts, :fault)

    [
      model: model(marker),
      adapter: TicketService,
      config: %{recorder: self(), issued: issued(marker), fault: fault},
      seed: seed,
      max_steps: 8,
      max_plans: 1,
      shrink: false
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp redeemed(acc \\ []) do
    receive do
      {:redeem, ticket} -> redeemed([ticket | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp redeem_step(plan), do: Enum.find(plan.steps, &match?(%Redeem{}, &1.command))

  # The seeds of 1..20 whose plan of the model holds a redeem.
  defp redeeming_seeds(marker) do
    Enum.filter(1..20, &redeem_step(Next.plan(model(marker), &1, max_steps: 8)))
  end

  defp used(acc \\ []) do
    receive do
      {:used, target} -> used([target | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp run_today(model, config, seed) do
    PropertyDamage.run(
      model: model,
      targets: [{Consumer, config: Map.put(config, :test_pid, self())}],
      seed: seed,
      max_runs: 1,
      max_commands: 12,
      shrink: false
    )
  end

  # --- The new engine

  describe "a real value of a field marked maybe_external()" do
    test "a later command is sent the real value" do
      define_maybe_events!()
      seeds = redeeming_seeds(:maybe)
      assert seeds != []

      for seed <- seeds do
        assert {:ok, %{plans: 1}} = run(:maybe, seed)
        tickets = redeemed()
        assert tickets != []
        assert Enum.all?(tickets, &(is_binary(&1) and String.starts_with?(&1, "ticket-")))
      end
    end

    test "the prediction holds a placeholder, as for external()" do
      define_maybe_events!()

      for marker <- [:marked, :maybe] do
        plan = Next.plan(model(marker), 1, max_steps: 8)
        [%{key: key} | _] = plan.steps

        assert [%{ticket: %Placeholder{step: ^key, event_index: 0, path: [:ticket]}}] =
                 Map.fetch!(plan.predicted, key)
      end
    end

    test "a redeem answered with a ticket it was not sent differs, as for external()" do
      define_maybe_events!()
      [seed | _] = redeeming_seeds(:maybe)

      for marker <- [:marked, :maybe] do
        assert {:error, %Failure{} = failure} = run(marker, seed, fault: :other_ticket)
        step = redeem_step(failure.plan).key
        assert failure.step == step

        assert {:events_differ, ^step, [%Redeemed{ticket: %Placeholder{}}],
                [%Redeemed{ticket: "ticket-other"}]} = failure.reason
      end
    end

    test "a wrong concrete field beside a real value differs" do
      define_maybe_events!()

      assert {:error, %Failure{step: {0, 1}} = failure} = run(:maybe, 1, fault: :other_n)
      assert {:events_differ, {0, 1}, [predicted], [real]} = failure.reason
      assert real.n == predicted.n + 1
      assert real.ticket == "ticket-1"
      assert %Placeholder{} = predicted.ticket
    end

    test "the journal and the printed failure are those of external()" do
      define_maybe_events!()
      [seed | _] = redeeming_seeds(:maybe)

      assert {:error, %Failure{} = marked} = run(:marked, seed, fault: :other_ticket)
      assert {:error, %Failure{} = maybe} = run(:maybe, seed, fault: :other_ticket)

      assert maybe.journal.entries == marked.journal.entries
      assert Failure.format(maybe) == Failure.format(marked)

      replayed =
        Next.replay(Journal.to_binary(maybe.journal),
          model: model(:maybe),
          adapter: TicketService,
          config: %{recorder: self(), issued: @maybe_issued, fault: :other_ticket}
        )

      assert {:error, %Failure{} = again} = replayed
      assert again.step == maybe.step
      assert again.reason == maybe.reason
    end
  end

  describe "a nil answer for a field marked maybe_external()" do
    test "passes, and a later command is sent nil" do
      define_maybe_events!()
      seeds = redeeming_seeds(:maybe)

      for seed <- seeds do
        assert {:ok, %{plans: 1}} = run(:maybe, seed, fault: :nil_ticket)
        tickets = redeemed()
        assert tickets != []
        assert Enum.all?(tickets, &is_nil/1)
      end
    end

    test "control: the same nil answer for external() fails at the issue" do
      [seed | _] = redeeming_seeds(:marked)

      assert {:error, %Failure{step: {0, 1}, reason: {:events_differ, {0, 1}, _, real}}} =
               run(:marked, seed, fault: :nil_ticket)

      assert [%Issued{ticket: nil}] = real
      assert redeemed() == []
    end
  end

  # --- Today's engine

  describe "today's engine" do
    test "reads maybe_external() as external()" do
      define_maybe_events!()
      marker = @maybe_created |> struct() |> Map.fetch!(:id)

      assert External.external?(marker)
      assert External.external_paths(@maybe_created) == [[:id]]
      assert External.external_paths(@maybe_created) == External.external_paths(Created)
    end

    test "a run resolves a maybe_external() field as it resolves external()" do
      define_maybe_events!()
      maybe = PropertyDamage.Next.MaybeExternalTest.MaybeToday
      marked = PropertyDamage.Next.MaybeExternalTest.MarkedToday

      for seed <- 1..5 do
        assert {:ok, _stats} = run_today(marked, %{event: Created}, seed)
        marked_targets = used()
        assert {:ok, _stats} = run_today(maybe, %{event: @maybe_created}, seed)
        maybe_targets = used()

        assert length(maybe_targets) == length(marked_targets)
        assert Enum.all?(maybe_targets, &(is_binary(&1) and String.starts_with?(&1, "real-")))
        assert Enum.all?(marked_targets, &(is_binary(&1) and String.starts_with?(&1, "real-")))
      end
    end

    test "control: an external() answered nil still resolves to nil" do
      marked = PropertyDamage.Next.MaybeExternalTest.MarkedToday

      seed =
        Enum.find(1..20, fn seed ->
          match?({:ok, _}, run_today(marked, %{event: Created}, seed)) and used() != []
        end)

      assert seed

      assert {:ok, _stats} = run_today(marked, %{event: Created, answer: nil}, seed)
      targets = used()
      assert targets != []
      assert Enum.all?(targets, &is_nil/1)
    end
  end
end
