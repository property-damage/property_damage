defmodule PropertyDamage.Next.ExpandedStepNotExecutedTest do
  # Plans with expanded steps are generated, but run/1 and replay/2 do not
  # execute them yet: each refuses a model whose specs hold alternatives,
  # after the fingerprint check and before the adapter is set up, naming the
  # command. A model whose steps set fields: and hold no alternatives runs.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Journal, Model, ModelChangedError}
  alias PropertyDamage.Next.Test.Terms

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..9)}, fields)
  end

  defmodule Note do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:text]
  end

  defmodule Adapter do
    @moduledoc false
    # Accepts every command; tells the test process when it is set up.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(config, _runtime) do
      if pid = Map.get(config, :test), do: send(pid, :adapter_set_up)
      {:ok, config}
    end

    @impl true
    def execute(_command, _assigns, _context), do: {:ok, []}
  end

  defmodule ExpandedModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

    alias PropertyDamage.Next.ExpandedStepNotExecutedTest.{Note, Pay}
    alias PropertyDamage.Next.StepSpec
    alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [parent(), [Note, parent()]]

    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule OtherExpandedModel do
    @moduledoc false
    # The same steps with the sequence weighted 2: another fingerprint.
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

    alias PropertyDamage.Next.ExpandedStepNotExecutedTest.{Note, Pay}
    alias PropertyDamage.Next.StepSpec
    alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [parent(), {[Note, parent()], weight: 2}]

    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule FieldsModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.ExpandedStepNotExecutedTest.{Note, Pay}
    alias PropertyDamage.Next.{Gen, StepSpec}
    alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

    def steps do
      StepSpec.normalize([
        {Pay, fields: %{amount: Gen.integer(1..3)}},
        {Note, fields: fn %{state: _state} -> %{text: "fixed"} end}
      ])
    end

    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defp refused(fun) do
    error = Terms.raised(fun)

    assert %ArgumentError{} = error
    assert Exception.message(error) =~ inspect(Pay)
    refute_received :adapter_set_up
  end

  defp journal(model) do
    %Journal{
      seed: 1,
      max_steps: 3,
      entries: %{},
      fingerprint: Journal.fingerprint(Model.specs!(model))
    }
  end

  test "plan/3 builds a plan of a model with an expanded step" do
    assert [_ | _] = Next.plan(ExpandedModel, 1, max_steps: 3).steps
  end

  test "run/1 refuses a model with an expanded step before the adapter is set up" do
    refused(fn ->
      Next.run(
        model: ExpandedModel,
        adapter: Adapter,
        config: %{test: self()},
        seed: 1,
        max_steps: 3,
        max_plans: 1
      )
    end)
  end

  test "replay/2 refuses a journal of a model with an expanded step before the adapter is set up" do
    refused(fn ->
      Next.replay(journal(ExpandedModel),
        model: ExpandedModel,
        adapter: Adapter,
        config: %{test: self()}
      )
    end)
  end

  test "replay/2 of a journal saved on another model is refused by the fingerprint first" do
    assert_raise ModelChangedError, fn ->
      Next.replay(journal(OtherExpandedModel),
        model: ExpandedModel,
        adapter: Adapter,
        config: %{test: self()}
      )
    end

    refute_received :adapter_set_up
  end

  test "run/1 runs a model whose steps set fields: and hold no alternatives" do
    assert {:ok, report} =
             Next.run(model: FieldsModel, adapter: Adapter, seed: 1, max_steps: 3, max_plans: 2)

    assert report.plans == 2
  end
end
