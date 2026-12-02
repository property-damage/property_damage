defmodule PropertyDamage.Next.ExpandedStepGenerationTest do
  # Generation of a step whose spec holds alternatives. PD picks one
  # alternative by weight among those whose when: holds and records the pick
  # under the node's :path key. Each command PD would send is a leaf: the
  # entry at position p of the alternative picked at node n has the key
  # {n, p}, and a node that runs as it is, through parent(), is a leaf under
  # its own key. PD simulates every leaf in order, so a later leaf is drawn
  # from the state after the earlier ones, and a placeholder names its leaf.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Placeholder

  defmodule Opened do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    # The system mints the account's id.
    defstruct account: external()
  end

  defmodule Used do
    @moduledoc false
    defstruct [:account]
  end

  defmodule Paid do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..9)}, fields)
  end

  defmodule Open do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Use do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:account]
  end

  defmodule Note do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct text: nil
  end

  defmodule Left do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Right do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Inner do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct note: nil
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.ExpandedStepGenerationTest.{Open, Opened, Paid, Pay, Use, Used}

    @impl true
    def simulate(%Open{}, _state), do: [%Opened{}]
    def simulate(%Use{account: account}, _state), do: [%Used{account: account}]
    def simulate(%Pay{amount: amount}, _state), do: [%Paid{amount: amount}]
    def simulate(_command, _state), do: []
  end

  defmodule Accounts do
    @moduledoc false
    # The accounts opened so far, in order, and the total paid.
    use PropertyDamage.Model.Projection

    alias PropertyDamage.Next.ExpandedStepGenerationTest.{Opened, Paid}

    @impl true
    def init, do: %{accounts: [], paid: 0}

    @impl true
    def apply(state, %Opened{account: account}),
      do: %{state | accounts: state.accounts ++ [account]}

    def apply(state, %Paid{amount: amount}), do: %{state | paid: state.paid + amount}
    def apply(state, _event), do: state
  end

  defmodule ModelBase do
    @moduledoc false
    # What every model below shares: the simulator and the projection.
    defmacro __using__(_opts) do
      quote do
        use PropertyDamage.Next.Model

        import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1], warn: false
        import PropertyDamage.Next.Command, only: [event: 3], warn: false
        import PropertyDamage.Next.Gen, only: [integer: 1], warn: false

        alias PropertyDamage.Next.ExpandedStepGenerationTest.{
                Inner,
                Left,
                Note,
                Open,
                Opened,
                Pay,
                Right,
                Use
              },
              warn: false

        alias PropertyDamage.Next.StepSpec

        def simulator, do: PropertyDamage.Next.ExpandedStepGenerationTest.Simulator

        def command_sequence_projection,
          do: PropertyDamage.Next.ExpandedStepGenerationTest.Accounts
      end
    end
  end

  defmodule AsIsOrNote do
    @moduledoc false
    # Pay runs as it is or as a note.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [parent(), [Note]]
  end

  defmodule ThreeNotes do
    @moduledoc false
    # Pay always runs as three notes.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [[Note, Note, Note]]
  end

  defmodule Nested do
    @moduledoc false
    # Pay always runs as Left then Right, and Right always runs as two
    # Inner: three leaves on two levels.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps do
      [Pay]
      |> StepSpec.rewrite(once(&top/1))
      |> StepSpec.rewrite(once(&right/1))
    end

    defp top(%StepSpec{command: Pay}), do: [[Left, Right]]
    defp top(spec), do: spec

    defp right(%StepSpec{command: Right}), do: [[Inner, Inner]]
    defp right(spec), do: spec
  end

  defmodule OpenThenUse do
    @moduledoc false
    # A note runs as an account opened, then used twice: the first use reads
    # the opened account from the named entry's events, the second from the
    # predicted state.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps, do: StepSpec.rewrite([Note], once(&expand/1))

    defp expand(%StepSpec{command: Note}) do
      [
        [
          {Open, as: :opened},
          {Use,
           fields: fn scope ->
             account = event(scope, :opened, Opened).account
             send(self(), {:named_account, account})
             %{account: account}
           end},
          {Use,
           fields: fn %{state: state} ->
             send(self(), {:state_accounts, state.accounts})
             %{account: List.last(state.accounts)}
           end}
        ]
      ]
    end
  end

  defmodule GatedByState do
    @moduledoc false
    # A note runs as an account opened, then a Right whose expansion is
    # offered only once an account exists in the predicted state.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps do
      [Note]
      |> StepSpec.rewrite(once(&top/1))
      |> StepSpec.rewrite(once(&right/1))
    end

    defp top(%StepSpec{command: Note}), do: [[Open, Right]]
    defp top(spec), do: spec

    defp right(%StepSpec{command: Right}) do
      [
        {[Inner],
         when: fn pd ->
           send(self(), {:when_map, pd})
           pd.state.accounts != []
         end}
      ]
    end

    defp right(spec), do: spec
  end

  defmodule Shared do
    @moduledoc false
    # Pay always runs as two payments of one shared amount, and the second
    # always runs as an Inner whose own sequence has no shared:.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps do
      [Pay]
      |> StepSpec.rewrite(once(&top/1))
      |> StepSpec.rewrite(once(&second/1))
    end

    defp top(%StepSpec{command: Pay}) do
      [
        {[
           {Pay,
            fields: fn pd ->
              send(self(), {:first_entry_map, pd})
              %{amount: pd.shared.first}
            end},
           {Right, fields: fn %{shared: shared} -> %{note: shared.first} end}
         ],
         shared: fn pd ->
           send(self(), {:shared_map, pd})
           %{first: integer(1..1_000)}
         end}
      ]
    end

    defp top(spec), do: spec

    defp second(%StepSpec{command: Right}) do
      [
        [
          {Inner,
           fields: fn pd ->
             send(self(), {:inner_map, pd})
             %{}
           end}
        ]
      ]
    end

    defp second(spec), do: spec
  end

  defmodule StepFields do
    @moduledoc false
    # A step of steps/0 whose fields: function reports its scope.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps do
      StepSpec.normalize([
        {Note,
         fields: fn pd ->
           send(self(), {:step_map, pd})
           %{}
         end}
      ])
    end
  end

  defmodule NeverOffered do
    @moduledoc false
    # The note alternative is heavy but its when: never holds.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [parent(), {[Note], weight: 50, when: &never/1}]
    defp never(_pd), do: false
  end

  defmodule NoneOffered do
    @moduledoc false
    # Pay's only alternative is never offered.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [{[Note], when: &never/1}]
    defp never(_pd), do: false
  end

  defmodule Weighted do
    @moduledoc false
    # Pay runs as it is with weight 3, as a note with weight 1.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [{parent(), weight: 3}, {[Note], weight: 1}]
  end

  defmodule SentTwice do
    @moduledoc false
    # Pay is always sent twice, as it was drawn.
    use PropertyDamage.Next.ExpandedStepGenerationTest.ModelBase

    def steps, do: StepSpec.rewrite([Pay], once(&expand/1))
    defp expand(%StepSpec{command: Pay}), do: [[parent(), parent()]]
  end

  @step {0, 1}

  defp plan(model, seed, opts \\ []),
    do: Next.plan(model, seed, Keyword.put_new(opts, :max_steps, 1))

  defp one_step(model, seed) do
    assert [step] = plan(model, seed).steps
    step
  end

  defp leaf_keys(step), do: Enum.map(step.leaves, & &1.key)

  defp drain do
    receive do
      _message -> drain()
    after
      0 -> :ok
    end
  end

  # Whether a journal key belongs to `node` itself: its fields, assigns,
  # pick or shared values.
  defp node_key?(entry_key, node), do: is_tuple(entry_key) and elem(entry_key, 0) == node

  @scope_fields [:parent, :predicted, :shared, :state]

  describe "the pick and the leaves" do
    test "a step that runs as it is has one leaf, under the step's key" do
      as_is =
        1..40
        |> Enum.map(&one_step(AsIsOrNote, &1))
        |> Enum.filter(&(elem(&1.path, 0) == 0))

      assert as_is != []

      for step <- as_is do
        assert step.key == @step
        assert step.path == {0, [step.command]}
        assert step.leaves == [%{key: @step, command: step.command, assigns: step.assigns}]
      end
    end

    test "a picked sequence gives one leaf per entry, keyed by position from 0" do
      step = one_step(ThreeNotes, 1)

      assert %Pay{} = step.command
      assert leaf_keys(step) == [{@step, 0}, {@step, 1}, {@step, 2}]
      assert Enum.map(step.leaves, & &1.command) == [%Note{}, %Note{}, %Note{}]
      assert step.path == {0, [%Note{}, %Note{}, %Note{}]}
    end

    test "an entry expanded again nests its leaves one level down" do
      step = one_step(Nested, 1)

      assert leaf_keys(step) == [{@step, 0}, {{@step, 1}, 0}, {{@step, 1}, 1}]
      assert Enum.map(step.leaves, & &1.command) == [%Left{}, %Inner{}, %Inner{}]
      assert step.path == {0, [%Left{}, %Inner{}, %Inner{}]}
    end

    test "a step without alternatives has no path and no leaves" do
      [step] = plan(StepFields, 1).steps

      assert step.path == nil
      assert step.leaves == nil
    end

    test "the journal holds the pick of every node that has alternatives" do
      entries = plan(Nested, 1).journal.entries

      assert Map.has_key?(entries, {@step, :path})
      assert Map.has_key?(entries, {{@step, 1}, :path})
    end

    test "an alternative whose when: does not hold is never picked" do
      picks = for seed <- 1..100, do: elem(one_step(NeverOffered, seed).path, 0)

      assert Enum.uniq(picks) == [0]
    end

    test "with weights 3 and 1 the heavier alternative is picked more often" do
      picks = for seed <- 1..200, do: elem(one_step(Weighted, seed).path, 0)
      heavy = Enum.count(picks, &(&1 == 0))
      light = Enum.count(picks, &(&1 == 1))

      IO.puts("weights 3 and 1 over seeds 1..200: heavier picked #{heavy}, lighter #{light}")

      assert heavy + light == 200
      assert light > 0
      assert heavy >= 120
    end

    test "a node where no alternative is offered raises, naming the command" do
      error = assert_raise ArgumentError, fn -> plan(NoneOffered, 1) end
      assert Exception.message(error) =~ inspect(Pay)
    end

    test "a parent() entry sends the drawn parent unchanged and draws nothing" do
      plan = plan(SentTwice, 1)
      [step] = plan.steps

      assert %Pay{amount: amount} = step.command
      assert amount in 1..9
      assert Enum.map(step.leaves, & &1.command) == [step.command, step.command]
      assert leaf_keys(step) == [{@step, 0}, {@step, 1}]

      for node <- leaf_keys(step) do
        assert Enum.filter(Map.keys(plan.journal.entries), &node_key?(&1, node)) == []
      end
    end
  end

  describe "simulation per leaf" do
    test "the plan maps each leaf key to the events predicted for that leaf" do
      plan = plan(OpenThenUse, 1)
      account = %Placeholder{step: {@step, 0}, event_index: 0, path: [:account]}

      assert plan.predicted == %{
               {@step, 0} => [%Opened{account: account}],
               {@step, 1} => [%Used{account: account}],
               {@step, 2} => [%Used{account: account}]
             }
    end

    test "a step without alternatives is predicted under its own key" do
      plan = plan(StepFields, 1)

      assert plan.predicted == %{@step => []}
    end

    test "a placeholder minted by an earlier leaf names that leaf and reaches a later entry" do
      drain()
      [step] = plan(OpenThenUse, 1).steps
      account = %Placeholder{step: {@step, 0}, event_index: 0, path: [:account]}

      assert_received {:named_account, ^account}

      assert Enum.map(step.leaves, & &1.command) == [
               %Open{},
               %Use{account: account},
               %Use{account: account}
             ]
    end

    test "a later leaf's fields: function sees the state after the earlier leaves" do
      drain()
      plan(OpenThenUse, 1)
      account = %Placeholder{step: {@step, 0}, event_index: 0, path: [:account]}

      assert_received {:state_accounts, [^account]}
    end

    test "an alternative's when: gets the state after the earlier leaves and the node's parent" do
      drain()
      [step] = plan(GatedByState, 1).steps

      assert_received {:when_map, pd}
      assert pd |> Map.from_struct() |> Map.keys() |> Enum.sort() == @scope_fields
      assert pd.parent == %Right{}
      assert [%Placeholder{step: {@step, 0}}] = pd.state.accounts
      assert leaf_keys(step) == [{@step, 0}, {{@step, 1}, 0}]
    end
  end

  describe "the scope and shared values" do
    test "a fields: function of a step of steps/0 gets the state, no parent and no shared values" do
      drain()
      plan(StepFields, 1)

      assert_received {:step_map, pd}
      assert pd |> Map.from_struct() |> Map.keys() |> Enum.sort() == @scope_fields
      assert pd.parent == nil
      assert pd.shared == %{}
      assert pd.state == %{accounts: [], paid: 0}
    end

    test "a shared: value is drawn once under the node's key and every entry of the sequence sees it" do
      drain()
      plan = plan(Shared, 1)
      [step] = plan.steps

      assert_received {:shared_map, shared_map}
      assert shared_map |> Map.from_struct() |> Map.keys() |> Enum.sort() == @scope_fields
      assert shared_map.parent == step.command

      assert_received {:first_entry_map, entry_map}
      assert entry_map |> Map.from_struct() |> Map.keys() |> Enum.sort() == @scope_fields
      assert entry_map.parent == step.command
      first = entry_map.shared.first

      assert [%Pay{amount: ^first}, %Inner{}] = Enum.map(step.leaves, & &1.command)
      assert Map.has_key?(plan.journal.entries, {@step, :path, :first})
    end

    test "shared: values do not reach the entries of a deeper level" do
      drain()
      [step] = plan(Shared, 1).steps

      assert_received {:inner_map, pd}
      assert pd.shared == %{}
      assert %Right{note: note} = pd.parent
      assert is_integer(note)
      assert leaf_keys(step) == [{@step, 0}, {{@step, 1}, 0}]
    end
  end

  describe "two lanes" do
    test "expanded steps generate in each lane, with leaf keys under the lane's step keys" do
      plan = plan(ThreeNotes, 1, lanes: 2, lane_steps: 2, yields: 1)
      keys = Enum.map(plan.steps, & &1.key)

      assert keys == [{0, 1}, {1, 1}, {1, 2}, {2, 1}, {2, 2}]

      for step <- plan.steps do
        assert leaf_keys(step) == [{step.key, 0}, {step.key, 1}, {step.key, 2}]
      end

      all_leaves = Enum.flat_map(plan.steps, &leaf_keys/1)
      assert Enum.sort(Map.keys(plan.predicted)) == Enum.sort(all_leaves)
      assert plan.schedule |> Map.keys() |> Enum.sort() == [{1, 1}, {1, 2}]
      # A position per point of each leaf: three leaves, each with yields + 1 points.
      assert Enum.all?(Map.values(plan.schedule), &(length(&1) == 3 * 2))
    end
  end
end
