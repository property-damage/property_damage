defmodule PropertyDamage.Next.CheckFormsTest do
  # `@check every: [A, B]` in the new engine: it runs after each command or
  # event whose module is listed, once however often the list names it, and
  # after no other. The forms the engine still refuses, `@eventually`
  # included, are refused when the run loads the model, with a message that
  # names every form it accepts. Today's engine runs all of these forms and
  # stays as it is.
  #
  # The wallet system, its models and its checks are in
  # `check_forms_fixtures.exs`. Every probe runs plan 1 of each seed of a
  # saved list and prints its count.
  use ExUnit.Case, async: false

  Code.require_file("check_forms_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Fixtures, as: F
  alias PropertyDamage.Next.Test.Terms

  @seeds Enum.to_list(1..20)

  @accepted_forms [
    "@check every: N",
    "@check every: CommandModule",
    "@check every: [CommandModule, ...]",
    "@check at: :startup",
    "@check at: :teardown"
  ]

  setup do
    T.start_log()
    :ok
  end

  # The module of each command an execution sent, in order.
  defp executed(execution), do: for({:execute, module} <- execution, do: module)

  # The module of the command or event each evaluation of `name` received.
  defp evaluated(execution, name), do: for({:check, ^name, module} <- execution, do: module)

  # What `every: [Credit, Debited]` runs after, step by step: a credit
  # command, and the one event a debit answers.
  defp expected_listed(commands) do
    Enum.flat_map(commands, fn
      T.Credit -> [T.Credit]
      T.Debit -> [T.Events.Debited]
      _ping -> []
    end)
  end

  describe "every: [A, B] fires after each listed command or event and after no other" do
    test "a list of a command and an event runs after exactly those" do
      rows =
        for seed <- @seeds do
          T.clear_log()
          assert {:ok, %{plans: 1}} = T.run(F.EveryModel, seed)
          [execution] = T.executions()
          commands = executed(execution)
          {evaluated(execution, :refs_valid), expected_listed(commands), commands}
        end

      for {evaluations, expected, _commands} <- rows, do: assert(evaluations == expected)

      evaluations = rows |> Enum.flat_map(&elem(&1, 0)) |> length()
      expected = rows |> Enum.flat_map(&elem(&1, 1)) |> length()
      pings = rows |> Enum.flat_map(&elem(&1, 2)) |> Enum.count(&(&1 == T.Ping))

      IO.puts(
        "every: [Credit, Debited]: #{evaluations} evaluations for #{expected} listed " <>
          "commands and events over #{length(@seeds)} seeds; #{pings} pings ran, 0 evaluated"
      )

      assert evaluations == expected
      assert expected > 0
      assert pings > 0
    end

    test "a module listed twice runs the check once per command" do
      rows =
        for seed <- @seeds do
          T.clear_log()
          assert {:ok, %{plans: 1}} = T.run(F.TwiceModel, seed)
          [execution] = T.executions()
          {evaluated(execution, :twice), Enum.filter(executed(execution), &(&1 == T.Credit))}
        end

      for {evaluations, credits} <- rows, do: assert(evaluations == credits)

      credits = rows |> Enum.flat_map(&elem(&1, 1)) |> length()

      IO.puts(
        "every: [Credit, Credit]: one evaluation per credit, #{credits} credits over #{length(@seeds)} seeds"
      )

      assert credits > 0
    end
  end

  describe "every: [A, B] finds a system that mints a bad reference for a debit" do
    defp found_at_listed_step?(seed, model, overrides) do
      case T.run(model, seed, overrides) do
        {:error, %Failure{step: step, reason: {:check, :refs_valid, message}} = failure} ->
          debit = Enum.find(failure.plan.steps, &match?(%T.Debit{}, &1.command))
          step == debit.key and message =~ "reference 0"

        _other ->
          false
      end
    end

    test "the failure names the check and the step of the first debit" do
      found = Enum.count(@seeds, &found_at_listed_step?(&1, F.EveryModel, %{bad_ref: T.Debit}))
      IO.puts("every: [Credit, Debited], faulty system: found #{found} of #{length(@seeds)}")
      assert found == length(@seeds)
    end

    test "control: the same model without the check finds nothing" do
      found =
        Enum.count(@seeds, fn seed ->
          match?({:error, _}, T.run(F.BareModel, seed, %{bad_ref: T.Debit}))
        end)

      IO.puts("no check, faulty system: found #{found} of #{length(@seeds)}")
      assert found == 0
    end

    test "control: the correct system with the check finds nothing, and the check ran" do
      rows =
        for seed <- @seeds do
          T.clear_log()
          result = T.run(F.EveryModel, seed)
          [execution] = T.executions()
          {result, length(evaluated(execution, :refs_valid))}
        end

      found = Enum.count(rows, &match?({{:error, _}, _evaluations}, &1))
      evaluations = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      IO.puts("correct system: found #{found} of #{length(@seeds)}, #{evaluations} evaluations")
      assert found == 0
      assert evaluations > 0
    end
  end

  describe "load refusals" do
    test "every: [] is refused when run/1 loads the model, naming the check, before any adapter call" do
      error = Terms.raised(fn -> T.run(F.EmptyListModel, 1) end)

      assert %ArgumentError{} = error
      message = Exception.message(error)
      assert message =~ "#{inspect(T.EmptyList)}.empty_list/2"
      assert message =~ "every: []"
      assert T.entries() == []
    end

    test "every: [] is refused when replay/2 loads the model, before any adapter call" do
      journal = Next.plan(F.EmptyListModel, 1, max_steps: 4).journal

      error =
        Terms.raised(fn ->
          Next.replay(journal,
            model: F.EmptyListModel,
            adapter: T.Adapter,
            config: T.config(),
            max_steps: 4
          )
        end)

      assert %ArgumentError{} = error
      message = Exception.message(error)
      assert message =~ "#{inspect(T.EmptyList)}.empty_list/2"
      assert message =~ "every: []"
      assert T.entries() == []
    end

    test "a list holding a value that is no module is refused when the projection compiles" do
      for list <- ["[Foo, 1]", "[Foo, :bar]"] do
        source = """
        defmodule PropertyDamage.Next.CheckFormsTest.Listed#{System.unique_integer([:positive])} do
          use PropertyDamage.Model.Projection

          @impl true
          def init, do: %{}

          @impl true
          def apply(state, _event), do: state

          @check every: #{list}
          def listed(_state, _command_or_event), do: true
        end
        """

        {error, _diagnostics} =
          Code.with_diagnostics(fn -> Terms.raised(fn -> Code.compile_string(source) end) end)

        assert %ArgumentError{} = error
        assert Exception.message(error) =~ "Invalid trigger"
      end
    end

    test "@eventually is refused when the run loads the model, naming every accepted form" do
      error = Terms.raised(fn -> T.run(F.EventuallyModel, 1) end)

      assert %ArgumentError{} = error
      message = Exception.message(error)
      assert message =~ "#{inspect(T.Eventual)}.settles/2"
      assert message =~ "an @eventually check"
      for form <- @accepted_forms, do: assert(message =~ form)
    end

    test "every: :command and every: {2, Module} are refused with the same message shape" do
      for {model, projection, function} <- [
            {F.AnyCommandModel, T.AnyCommand, "any_command"},
            {F.CountedModuleModel, T.CountedModule, "every_second_credit"}
          ] do
        error = Terms.raised(fn -> T.run(model, 1) end)

        assert %ArgumentError{} = error
        message = Exception.message(error)
        assert message =~ "#{inspect(projection)}.#{function}/2"
        assert message =~ "not supported by this engine"
        for form <- @accepted_forms, do: assert(message =~ form)
      end
    end

    test "control: every: [A, B], at: :startup and at: :teardown load and run" do
      for model <- [F.EveryModel, F.StartupModel, F.TeardownModel] do
        assert {:ok, %{plans: 1}} = T.run(model, 1)
      end
    end
  end

  describe "today's engine" do
    # The old engine runs a projection with every: [A, B], at: :startup and
    # at: :teardown: one startup check before the first command, one
    # teardown check after the last, and the list check after each listed
    # command. It stays as it is.
    defmodule Alpha do
      @moduledoc false
      @behaviour PropertyDamage.Command
      defstruct []

      @impl true
      def generator(_overrides \\ %{}), do: StreamData.constant(%{})
    end

    defmodule Beta do
      @moduledoc false
      @behaviour PropertyDamage.Command
      defstruct []

      @impl true
      def generator(_overrides \\ %{}), do: StreamData.constant(%{})
    end

    defmodule Gamma do
      @moduledoc false
      @behaviour PropertyDamage.Command
      defstruct []

      @impl true
      def generator(_overrides \\ %{}), do: StreamData.constant(%{})
    end

    defmodule Forms do
      @moduledoc false
      use PropertyDamage.Model.Projection

      alias PropertyDamage.Next.CheckFormsTest.{Alpha, Beta}
      alias PropertyDamage.Next.Test.CheckForms, as: T

      @impl true
      def init, do: %{}

      @impl true
      def apply(state, _event), do: state

      @check every: [Alpha, Beta]
      def listed(_state, %module{}) do
        T.log({:old_check, :listed, module})
        true
      end

      @check at: :startup
      def started(_state, phase) do
        T.log({:old_check, :started, phase})
        true
      end

      @check at: :teardown
      def finished(_state, phase) do
        T.log({:old_check, :finished, phase})
        true
      end
    end

    defmodule OldModel do
      @moduledoc false
      use PropertyDamage.Model

      @impl true
      def commands,
        do: [
          PropertyDamage.Next.CheckFormsTest.Alpha,
          PropertyDamage.Next.CheckFormsTest.Beta,
          PropertyDamage.Next.CheckFormsTest.Gamma
        ]

      @impl true
      def command_sequence_projection, do: PropertyDamage.Next.CheckFormsTest.Forms
    end

    defmodule OldAdapter do
      @moduledoc false
      use PropertyDamage.Adapter

      alias PropertyDamage.Next.Test.CheckForms, as: T

      @impl true
      def setup(config) do
        T.log({:setup, :ok})
        {:ok, config}
      end

      @impl true
      def teardown(_context), do: T.log(:adapter_teardown)

      @impl true
      def execute(%module{}, _context, _runtime) do
        T.log({:execute, module})
        {:ok, []}
      end
    end

    test "a projection with every: [A, B], at: :startup and at: :teardown runs as before" do
      result =
        PropertyDamage.run(
          model: OldModel,
          targets: [OldAdapter],
          max_runs: 4,
          max_commands: 8,
          seed: 1,
          validate: false
        )

      assert {:ok, _report} = result

      executions = T.executions()
      assert executions != []

      for execution <- executions do
        commands = executed(execution)
        listed = for module <- commands, module in [Alpha, Beta], do: module
        assert for({:old_check, :listed, module} <- execution, do: module) == listed
        assert Enum.count(execution, &match?({:old_check, :started, :startup}, &1)) == 1
        assert Enum.count(execution, &match?({:old_check, :finished, :teardown}, &1)) == 1

        executes = for {{:execute, _}, index} <- Enum.with_index(execution), do: index
        started = Enum.find_index(execution, &match?({:old_check, :started, _}, &1))
        finished = Enum.find_index(execution, &match?({:old_check, :finished, _}, &1))

        assert started < Enum.min(executes, fn -> finished end)
        assert finished > Enum.max(executes, fn -> started end)
      end

      listed = Enum.flat_map(executions, &for({:old_check, :listed, m} <- &1, do: m))
      gamma = executions |> Enum.flat_map(&executed/1) |> Enum.count(&(&1 == Gamma))

      IO.puts(
        "today's engine: #{length(executions)} runs, #{length(listed)} list evaluations, #{gamma} unlisted commands"
      )

      assert listed != []
    end
  end
end
