defmodule PropertyDamage.Next.CheckFormsLanesTest do
  # The new check forms in a plan with two lanes and in a plan that is
  # rebuilt while it runs. A startup check runs before any leaf of the
  # prefix or the lanes reaches the adapter, and a teardown check after the
  # last leaf of both lanes. `every: [A, B]` fires once per command or event
  # of a listed module, as `every: Module` does. A leaf that takes another
  # listed outcome rebuilds the plan, and the execution still runs the
  # startup check once and the teardown check once.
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
  @lanes [max_steps: 2, lanes: 2, lane_steps: 3]
  @outcome_seeds Enum.to_list(1..30)

  setup do
    T.start_log()
    :ok
  end

  defp run_logged(model, seed, overrides, opts) do
    T.clear_log()
    result = T.run(model, seed, overrides, opts)
    {result, T.executions()}
  end

  defp executes?(entry), do: match?({:execute, _}, entry)
  defp startup_check?(entry), do: match?({:check, :schema_ready, _, _}, entry)
  defp teardown_check?(entry), do: match?({:check, :balanced, _, _, _}, entry)
  defp adapter_teardown?(entry), do: entry == :adapter_teardown

  defp index(execution, fun), do: Enum.find_index(execution, fun)

  defp last_index(execution, fun) do
    execution |> Enum.with_index() |> Enum.filter(&fun.(elem(&1, 0))) |> List.last() |> elem(1)
  end

  defp count(execution, fun), do: Enum.count(execution, fun)

  defp final_balance(plan) do
    Enum.reduce(plan.steps, 0, fn
      %{command: %T.Credit{amount: amount}}, balance -> balance + amount
      %{command: %T.Debit{amount: amount}}, balance -> balance - amount
      _ping, balance -> balance
    end)
  end

  describe "a plan with two lanes" do
    test "the startup check runs before any leaf of the prefix or the lanes reaches the adapter" do
      rows =
        for seed <- @seeds do
          plan = Next.plan(F.LaneModel, seed, @lanes)
          assert {{:ok, %{plans: 1}}, [execution]} = run_logged(F.LaneModel, seed, %{}, @lanes)

          assert count(execution, &startup_check?/1) == 1
          assert index(execution, &startup_check?/1) < index(execution, &executes?/1)
          {length(plan.steps), count(execution, &executes?/1)}
        end

      steps = rows |> Enum.map(&elem(&1, 0)) |> Enum.sum()
      sent = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "lanes, startup: #{sent} commands sent for #{steps} steps, one startup check per execution over #{length(@seeds)} seeds"
      )

      assert sent == steps
      assert steps > 0
    end

    test "the teardown check runs once after the last leaf of both lanes, on the final state" do
      for seed <- @seeds do
        plan = Next.plan(F.LaneModel, seed, @lanes)
        assert {{:ok, %{plans: 1}}, [execution]} = run_logged(F.LaneModel, seed, %{}, @lanes)

        assert count(execution, &executes?/1) == length(plan.steps)
        assert count(execution, &teardown_check?/1) == 1
        assert index(execution, &teardown_check?/1) > last_index(execution, &executes?/1)
        assert index(execution, &teardown_check?/1) < index(execution, &adapter_teardown?/1)

        assert Enum.find(execution, &teardown_check?/1) ==
                 {:check, :balanced, :teardown, final_balance(plan), final_balance(plan)}
      end
    end

    test "a teardown check finds a system that loses credits, at teardown, with the plan as run" do
      found =
        Enum.count(@seeds, fn seed ->
          case T.run(F.LaneModel, seed, %{lose: true}, @lanes) do
            {:error, %Failure{step: :teardown, reason: {:check, :balanced, _}} = failure} ->
              failure.plan.steps == Next.plan(F.LaneModel, seed, @lanes).steps

            _other ->
              false
          end
        end)

      correct = Enum.count(@seeds, &match?({:error, _}, T.run(F.LaneModel, &1, %{}, @lanes)))

      IO.puts(
        "lanes, teardown: found #{found} of #{length(@seeds)}; correct system failed #{correct}"
      )

      assert found == length(@seeds)
      assert correct == 0
    end

    test "every: [A, B] fires once per command or event of a listed module" do
      rows =
        for seed <- @seeds do
          assert {{:ok, %{plans: 1}}, [execution]} = run_logged(F.LaneModel, seed, %{}, @lanes)
          commands = for {:execute, module} <- execution, do: module
          evaluated = for {:check, :refs_valid, module} <- execution, do: module

          assert Enum.frequencies(evaluated) ==
                   Map.reject(
                     %{
                       T.Credit => Enum.count(commands, &(&1 == T.Credit)),
                       T.Events.Debited => Enum.count(commands, &(&1 == T.Debit))
                     },
                     fn {_module, n} -> n == 0 end
                   )

          {length(evaluated), Enum.count(commands, &(&1 == T.Ping))}
        end

      evaluations = rows |> Enum.map(&elem(&1, 0)) |> Enum.sum()
      pings = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "lanes, every: [Credit, Debited]: #{evaluations} evaluations over #{length(@seeds)} seeds; #{pings} pings ran, none evaluated"
      )

      assert evaluations > 0
      assert pings > 0
    end

    test "every: [A, B] finds a system that mints a bad reference for a debit" do
      found =
        Enum.count(@seeds, fn seed ->
          match?(
            {:error, %Failure{reason: {:check, :refs_valid, _}}},
            T.run(F.LaneModel, seed, %{bad_ref: T.Debit}, @lanes)
          )
        end)

      IO.puts(
        "lanes, every: [Credit, Debited], faulty system: found #{found} of #{length(@seeds)}"
      )

      assert found == length(@seeds)
    end
  end

  describe "a plan rebuilt while it runs" do
    defp rebuilds(report) do
      report.outcomes |> Enum.filter(&(&1.outcome > 1)) |> Enum.map(& &1.count) |> Enum.sum()
    end

    test "runs the startup check once and the teardown check once in the execution" do
      rows =
        for seed <- @outcome_seeds do
          assert {{:ok, %{plans: 1} = report}, executions} =
                   run_logged(F.OutcomeModel, seed, %{decline: 3}, max_steps: 8)

          assert [execution] = executions
          assert count(execution, &startup_check?/1) == 1
          assert count(execution, &teardown_check?/1) == 1
          assert index(execution, &startup_check?/1) < index(execution, &executes?/1)
          assert index(execution, &teardown_check?/1) > last_index(execution, &executes?/1)
          assert index(execution, &teardown_check?/1) < index(execution, &adapter_teardown?/1)
          rebuilds(report)
        end

      rebuilt = Enum.count(rows, &(&1 > 0))

      IO.puts(
        "rebuilds: #{Enum.sum(rows)} over #{rebuilt} of #{length(rows)} executions, each with one startup and one teardown check"
      )

      assert Enum.sum(rows) > 0
    end

    test "control: without a declined credit nothing is rebuilt and the checks run once" do
      for seed <- @outcome_seeds do
        assert {{:ok, %{plans: 1} = report}, [execution]} =
                 run_logged(F.OutcomeModel, seed, %{}, max_steps: 8)

        assert rebuilds(report) == 0
        assert count(execution, &startup_check?/1) == 1
        assert count(execution, &teardown_check?/1) == 1
      end
    end
  end
end
