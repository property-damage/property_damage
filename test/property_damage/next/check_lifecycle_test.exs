defmodule PropertyDamage.Next.CheckLifecycleTest do
  # `@check at: :startup` and `@check at: :teardown` in the new engine. A
  # startup check runs once per execution, after the adapter's setup and
  # before the first command, on the projections' initial states. A teardown
  # check runs once, after the last command and before the adapter's
  # teardown, on the final states, and only if every command succeeded. A
  # failure of either names `:startup` or `:teardown` as its step.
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

  @seeds Enum.to_list(1..20)

  # Seeds whose plan of 8 steps draws a ping, which the models with a step
  # check or a failing adapter fail on. Seeds 11 and 12 draw none.
  @ping_seeds Enum.to_list(1..22) -- [11, 12]

  setup do
    T.start_log()
    :ok
  end

  # The result of plan 1 of `seed` and what the one execution logged.
  defp run_logged(model, seed, overrides \\ %{}, opts \\ []) do
    T.clear_log()
    result = T.run(model, seed, overrides, opts)
    {result, T.executions()}
  end

  defp index(execution, pattern_fun), do: Enum.find_index(execution, pattern_fun)

  defp last_index(execution, pattern_fun) do
    execution
    |> Enum.with_index()
    |> Enum.filter(&pattern_fun.(elem(&1, 0)))
    |> List.last()
    |> elem(1)
  end

  defp count(execution, pattern_fun), do: Enum.count(execution, pattern_fun)

  defp executes?(entry), do: match?({:execute, _}, entry)
  defp startup_check?(entry), do: match?({:check, :schema_ready, _, _}, entry)
  defp teardown_check?(entry), do: match?({:check, :balanced, _, _, _}, entry)
  defp adapter_teardown?(entry), do: entry == :adapter_teardown

  # The balance the plan's commands leave, from the plan itself.
  defp final_balance(plan) do
    Enum.reduce(plan.steps, 0, fn
      %{command: %T.Credit{amount: amount}}, balance -> balance + amount
      %{command: %T.Debit{amount: amount}}, balance -> balance - amount
      _ping, balance -> balance
    end)
  end

  describe "at: :startup runs once per execution, before the first command" do
    test "after setup, before the first execute, on the initial state" do
      rows =
        for seed <- @seeds do
          assert {{:ok, %{plans: 1}}, [execution]} = run_logged(F.StartupModel, seed)

          assert [{:setup, :ok} | _rest] = execution

          assert [{:check, :schema_ready, :startup, state}] =
                   Enum.filter(execution, &startup_check?/1)

          assert state == T.Folds.init()
          assert index(execution, &startup_check?/1) < index(execution, &executes?/1)
          {count(execution, &startup_check?/1), count(execution, &match?({:setup, :ok}, &1))}
        end

      evaluations = rows |> Enum.map(&elem(&1, 0)) |> Enum.sum()
      setups = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "startup: #{evaluations} evaluations for #{setups} successful setups over #{length(@seeds)} seeds"
      )

      assert evaluations == setups
      assert setups == length(@seeds)
    end
  end

  describe "at: :teardown runs once per succeeding execution, after the last command" do
    test "after the last execute, before the adapter's teardown, on the final state" do
      rows =
        for seed <- @seeds do
          assert {{:ok, %{plans: 1}}, [execution]} = run_logged(F.TeardownModel, seed)
          plan = Next.plan(F.TeardownModel, seed, max_steps: 8)

          assert [{:check, :balanced, :teardown, balance, total}] =
                   Enum.filter(execution, &teardown_check?/1)

          assert balance == final_balance(plan)
          assert total == balance
          assert index(execution, &teardown_check?/1) > last_index(execution, &executes?/1)
          assert index(execution, &teardown_check?/1) < index(execution, &adapter_teardown?/1)
          count(execution, &teardown_check?/1)
        end

      IO.puts(
        "teardown: #{Enum.sum(rows)} evaluations for #{length(@seeds)} succeeding executions"
      )

      assert Enum.sum(rows) == length(@seeds)
    end

    test "control: an execution whose command failed runs no teardown check" do
      model = F.AllFormsModel

      rows =
        for seed <- @ping_seeds do
          {result, [execution]} = run_logged(model, seed, %{fail: {:error, T.Ping}})
          {result, count(execution, &teardown_check?/1), count(execution, &adapter_teardown?/1)}
        end

      failed = Enum.count(rows, &match?({{:error, %Failure{}}, _, _}, &1))
      evaluations = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "failed command: #{failed} of #{length(@ping_seeds)} failed, #{evaluations} teardown evaluations"
      )

      assert failed == length(@ping_seeds)
      assert evaluations == 0
      assert Enum.all?(rows, &(elem(&1, 2) == 1))
    end
  end

  describe "each form finds a faulty system" do
    test "at: :startup finds a system that reports the wrong schema" do
      rows =
        for seed <- @seeds do
          {result, [execution]} = run_logged(F.StartupModel, seed, %{schema: 1})
          {result, count(execution, &executes?/1)}
        end

      found =
        Enum.count(rows, fn
          {{:error, %Failure{step: :startup, reason: {:check, :schema_ready, message}}}, _} ->
            message =~ "schema version 1"

          _other ->
            false
        end)

      sent = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "startup, faulty system: found #{found} of #{length(@seeds)}; #{sent} commands sent"
      )

      assert found == length(@seeds)
      assert sent == 0
    end

    test "control: the startup model without the check finds nothing" do
      found = Enum.count(@seeds, &match?({:error, _}, T.run(F.BareModel, &1, %{schema: 1})))
      IO.puts("startup, no check: found #{found} of #{length(@seeds)}")
      assert found == 0
    end

    test "control: the correct system with the startup check finds nothing, and the check ran" do
      rows =
        for seed <- @seeds do
          {result, [execution]} = run_logged(F.StartupModel, seed)
          {result, count(execution, &startup_check?/1)}
        end

      found = Enum.count(rows, &match?({{:error, _}, _}, &1))
      evaluations = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "startup, correct system: found #{found} of #{length(@seeds)}, #{evaluations} evaluations"
      )

      assert found == 0
      assert evaluations > 0
    end

    test "at: :teardown finds a system that loses every credit it answered" do
      found =
        Enum.count(@seeds, fn seed ->
          case T.run(F.TeardownModel, seed, %{lose: true}) do
            {:error, %Failure{step: :teardown, reason: {:check, :balanced, message}} = failure} ->
              message =~ "the events say" and failure.sent_assigns == nil and
                failure.plan.steps == Next.plan(F.TeardownModel, seed, max_steps: 8).steps

            _other ->
              false
          end
        end)

      IO.puts("teardown, faulty system: found #{found} of #{length(@seeds)}")
      assert found == length(@seeds)
    end

    test "control: the teardown model without the check finds nothing" do
      found = Enum.count(@seeds, &match?({:error, _}, T.run(F.BareModel, &1, %{lose: true})))
      IO.puts("teardown, no check: found #{found} of #{length(@seeds)}")
      assert found == 0
    end

    test "control: the correct system with the teardown check finds nothing, and the check ran" do
      rows =
        for seed <- @seeds do
          {result, [execution]} = run_logged(F.TeardownModel, seed)
          {result, count(execution, &teardown_check?/1)}
        end

      found = Enum.count(rows, &match?({{:error, _}, _}, &1))
      evaluations = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "teardown, correct system: found #{found} of #{length(@seeds)}, #{evaluations} evaluations"
      )

      assert found == 0
      assert evaluations > 0
    end
  end

  describe "a startup check fails as any check does" do
    # The startup check returns what the system's configuration says.
    for {name, verdict, text} <- [
          {"false", false, nil},
          {"nil", nil, nil},
          {"{:fail, message}", {:fail, "schema drifted"}, "schema drifted"},
          {"a raise", :raise, "startup boom"}
        ] do
      test "a startup check that returns #{name} fails before any command" do
        verdict = unquote(Macro.escape(verdict))
        text = unquote(text || "")

        failures =
          for seed <- @seeds do
            {result, [execution]} = run_logged(F.AllFormsModel, seed, %{verdict: verdict})
            assert {:error, %Failure{} = failure} = result
            assert count(execution, &executes?/1) == 0
            assert count(execution, &adapter_teardown?/1) == 1
            assert count(execution, &teardown_check?/1) == 0
            failure
          end

        for failure <- failures do
          assert failure.step == :startup
          assert failure.sent_assigns == nil
          assert {:check, :schema_ready, message} = failure.reason
          assert is_binary(message) and message != ""
          assert message =~ text
        end

        IO.puts(
          "startup returning #{unquote(name)}: failed at :startup #{length(failures)} of #{length(@seeds)}"
        )
      end
    end

    test "control: a system that reports schema 2 runs the model with the startup check to its end" do
      for seed <- @seeds, verdict <- [:ok] do
        assert {{:ok, %{plans: 1}}, [_execution]} =
                 run_logged(F.StartupModel, seed, %{verdict: verdict})
      end
    end
  end

  describe "no teardown check runs after a failure" do
    @cases [
      {"an adapter error", %{fail: {:error, T.Ping}}, 1},
      {"a raise in the adapter", %{fail: {:raise, T.Ping}}, 1},
      {"a failing step check", %{}, 1},
      {"a failing startup check", %{schema: 1}, 1},
      {"a failing setup", %{setup: :fail}, 0}
    ]

    for {name, overrides, adapter_teardowns} <- @cases do
      test "after #{name}: no teardown evaluation, and the adapter's teardown as setup allows" do
        overrides = unquote(Macro.escape(overrides))

        rows =
          for seed <- @ping_seeds do
            {result, executions} = run_logged(F.AllFormsModel, seed, overrides)
            [execution] = executions
            {result, execution}
          end

        failed = Enum.count(rows, &match?({{:error, %Failure{}}, _}, &1))

        evaluations =
          rows |> Enum.map(fn {_, e} -> count(e, &teardown_check?/1) end) |> Enum.sum()

        startups = rows |> Enum.map(fn {_, e} -> count(e, &startup_check?/1) end) |> Enum.sum()

        IO.puts(
          "after #{unquote(name)}: #{failed} of #{length(@ping_seeds)} failed, " <>
            "#{evaluations} teardown evaluations, #{startups} startup evaluations"
        )

        assert failed == length(@ping_seeds)
        assert evaluations == 0

        for {_result, execution} <- rows,
            do: assert(count(execution, &adapter_teardown?/1) == unquote(adapter_teardowns))
      end
    end

    test "the seeds hold a ping, and a plan without one runs every check, the teardown check once" do
      for seed <- @ping_seeds do
        commands = Next.plan(F.AllFormsModel, seed, max_steps: 8).steps |> Enum.map(& &1.command)
        assert Enum.any?(commands, &match?(%T.Ping{}, &1))
      end

      for seed <- [11, 12] do
        refute Enum.any?(
                 Next.plan(F.AllFormsModel, seed, max_steps: 8).steps,
                 &match?(%{command: %T.Ping{}}, &1)
               )

        assert {{:ok, %{plans: 1}}, [execution]} = run_logged(F.AllFormsModel, seed)
        assert count(execution, &teardown_check?/1) == 1
      end
    end

    test "a failing setup runs no startup check and fails with no step" do
      for seed <- @ping_seeds do
        assert {{:error, %Failure{step: nil}}, [execution]} =
                 run_logged(F.AllFormsModel, seed, %{setup: :fail})

        assert count(execution, &startup_check?/1) == 0
        assert count(execution, &executes?/1) == 0
      end
    end
  end

  describe "Failure.format/1" do
    defp first_line(failure), do: failure |> Failure.format() |> String.split("\n") |> hd()

    test "a startup failure starts with its own line, then the steps and the shrink runs" do
      assert {:error, %Failure{step: :startup} = failure} =
               T.run(F.StartupModel, 1, %{schema: 1})

      assert first_line(failure) ==
               "Failed at startup, before the first step: #{inspect(failure.reason)}"

      text = Failure.format(failure)
      assert text =~ "\nSteps\n"
      assert text =~ "\nShrink runs: 0\n"
    end

    test "a teardown failure starts with its own line" do
      assert {:error, %Failure{step: :teardown} = failure} =
               T.run(F.TeardownModel, 1, %{lose: true})

      assert first_line(failure) ==
               "Failed at teardown, after the last step: #{inspect(failure.reason)}"

      assert Failure.format(failure) =~ "\nSteps\n"
    end

    test "control: a failure at a step names the step and the command" do
      assert {:error, %Failure{step: step} = failure} = T.run(F.StepOnlyModel, 1)
      assert match?({_lane, _slot}, step)

      assert first_line(failure) ==
               "Failed at step #{inspect(step)} (Credit): #{inspect(failure.reason)}"
    end
  end
end
