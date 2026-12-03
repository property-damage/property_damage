defmodule PropertyDamage.Next.OutcomeOutOfRangeTest do
  # A journal records, for a leaf whose simulator lists outcomes, the index
  # of the outcome the leaf took. An index outside the outcomes the model's
  # simulator now lists means the model changed since the journal was
  # written, so PD refuses the journal with `ModelChangedError` when it
  # builds a plan from it, rather than reading the index as the first
  # outcome. An index inside the listing replays.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{ModelChangedError, StepSpec}

  defmodule Yes do
    @moduledoc false
    defstruct [:n]
  end

  defmodule No do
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
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.OutcomeOutOfRangeTest, as: T

    @impl true
    def simulate(%T.Ask{n: n}, _state),
      do: PropertyDamage.Next.outcomes([[%T.Yes{n: n}], [%T.No{n: n}]])
  end

  defmodule Answers do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state
  end

  defmodule AskModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomeOutOfRangeTest, as: T

    def steps, do: StepSpec.normalize([T.Ask])
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Answers
  end

  defmodule Desk do
    @moduledoc false
    # Answers No to every question.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.OutcomeOutOfRangeTest, as: T

    @impl true
    def setup(_config, _runtime), do: {:ok, %{}}

    @impl true
    def execute(%T.Ask{n: n}, _assigns, _context), do: {:ok, [%T.No{n: n}]}
  end

  # The journal of plan 1 of seed 1 with outcome `index` recorded at its
  # first leaf, and that leaf's key.
  defp journal_with(index) do
    plan = Next.plan(AskModel, 1, max_steps: 3)
    [%{key: leaf} | _] = plan.steps
    {%{plan.journal | entries: Map.put(plan.journal.entries, {leaf, :outcome}, index)}, leaf}
  end

  test "a journal recording an outcome index above the listed outcomes raises ModelChangedError in plan/3 and replay/2" do
    {journal, _leaf} = journal_with(5)

    assert_raise ModelChangedError, fn -> Next.plan(AskModel, journal) end
    assert_raise ModelChangedError, fn -> Next.replay(journal, model: AskModel, adapter: Desk) end
  end

  test "control: an index inside the listed outcomes predicts that outcome and replays" do
    {journal, leaf} = journal_with(2)

    plan = Next.plan(AskModel, journal)
    [%{key: ^leaf, command: %Ask{n: n}} | _] = plan.steps
    assert plan.predicted[leaf] == [%No{n: n}]

    assert {:ok, %{plans: 1}} = Next.replay(journal, model: AskModel, adapter: Desk)
  end
end
