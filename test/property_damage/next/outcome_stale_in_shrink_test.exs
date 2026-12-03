defmodule PropertyDamage.Next.OutcomeStaleInShrinkTest do
  # A shrink candidate is a journal too. Lowering a value can leave a leaf
  # fewer listed outcomes than the journal records for it: here a question
  # of 5 or more lists three outcomes and one below 5 lists two, and the
  # desk answers the third, `Maybe`, to a question of 5 or more. The
  # candidate's rebuild reads the stale index as the first outcome and
  # drops it, so the candidate runs, takes the outcome the desk answers, and
  # the failure still shrinks to the smallest question. A journal given to
  # `plan/3` with the same stale index raises `ModelChangedError`.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{ModelChangedError, StepSpec}
  alias PropertyDamage.Next.Test.Fixtures.EmptyProjection

  defmodule Yes do
    @moduledoc false
    defstruct [:n]
  end

  defmodule No do
    @moduledoc false
    defstruct [:n]
  end

  defmodule Maybe do
    @moduledoc false
    defstruct [:n]
  end

  defmodule Garbled do
    @moduledoc false
    defstruct [:n]
  end

  defmodule Ask do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: integer(1..9)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    # A question of 5 or more may also get `Maybe`.
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.OutcomeStaleInShrinkTest, as: T

    @impl true
    def simulate(%T.Ask{n: n}, _state) when n >= 5,
      do: PropertyDamage.Next.outcomes([[%T.Yes{n: n}], [%T.No{n: n}], [%T.Maybe{n: n}]])

    def simulate(%T.Ask{n: n}, _state),
      do: PropertyDamage.Next.outcomes([[%T.Yes{n: n}], [%T.No{n: n}]])
  end

  defmodule AskModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomeStaleInShrinkTest, as: T

    def steps, do: StepSpec.normalize([T.Ask])
    def simulator, do: T.Simulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule Desk do
    @moduledoc false
    # Answers `Maybe` to a question of 5 or more and `No` to a smaller one,
    # and garbles its answer to the second question of an execution.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.OutcomeStaleInShrinkTest, as: T

    @impl true
    def setup(_config, _runtime), do: Agent.start(fn -> 0 end)

    @impl true
    def execute(%T.Ask{n: n}, _assigns, calls) do
      case Agent.get_and_update(calls, &{&1 + 1, &1 + 1}) do
        2 -> {:ok, [%T.Garbled{n: n}]}
        _other when n >= 5 -> {:ok, [%T.Maybe{n: n}]}
        _other -> {:ok, [%T.No{n: n}]}
      end
    end

    @impl true
    def teardown(calls), do: Agent.stop(calls)
  end

  @opts [model: AskModel, adapter: Desk, max_steps: 3, max_plans: 1]

  # The failures whose first question is 5 or more, so that the journal of
  # the plan that failed first records outcome 3 for it.
  defp failures do
    for seed <- 1..40,
        {:error, failure} <- [Next.run([seed: seed] ++ @opts)],
        [%{leaves: nil, key: first, command: %Ask{n: n}} | _] <- [failure.original.plan.steps],
        n >= 5,
        do: {seed, first, failure}
  end

  test "an outcomes failure shrinks through candidates whose leaf lists fewer outcomes than recorded" do
    failures = failures()
    assert length(failures) >= 5

    for {seed, first, failure} <- failures do
      assert failure.original.journal.entries[{first, :outcome}] == 3, inspect(seed)

      assert [%{key: ^first, command: %Ask{n: 1}}, %{key: second, command: %Ask{n: 1}}] =
               failure.plan.steps,
             inspect(seed)

      assert failure.journal.entries[{first, :outcome}] == 2, inspect(seed)
      assert {:events_differ, ^second, [%Yes{n: 1}], [%Garbled{n: 1}]} = failure.reason
    end

    IO.puts(
      "stale outcome in a shrink: #{length(failures)} failures shrunk to two questions of 1"
    )
  end

  test "control: the same stale index in a journal given to plan/3 raises ModelChangedError" do
    [{_seed, first, failure} | _] = failures()
    journal = failure.original.journal

    lowered = %{
      journal
      | entries: Map.put(journal.entries, {first, :command, :n}, {:integer, 1, 1..9})
    }

    assert %{steps: [%{command: %Ask{n: 1}} | _]} =
             Next.plan(AskModel, %{
               lowered
               | entries: Map.delete(lowered.entries, {first, :outcome})
             })

    error = assert_raise ModelChangedError, fn -> Next.plan(AskModel, lowered) end
    assert error.leaf == first
    assert error.recorded == 3
    assert error.listed == 2
  end
end
