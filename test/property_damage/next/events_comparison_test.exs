defmodule PropertyDamage.Next.EventsComparisonTest do
  # With the run option on, PD compares the events predicted for each leaf
  # with the events the adapter answered for it, after the leaf completes
  # and before the checks run: the count, then the module at each position,
  # then every field with ==. A field whose prediction holds a placeholder
  # equals only the real value the placeholder stands for. A difference
  # fails the run at the step, and the reason names the leaf's key, the
  # predicted events and the real ones. With the option off, or left out,
  # nothing is compared.
  #
  # Each row is one model of one step, run once against a system that
  # answers a scripted variation of the prediction.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Placeholder}

  # The option and the failure reason, as this file names them.
  @option :compare_events
  @differ :events_differ

  defmodule Item do
    @moduledoc false
    defstruct n: 1, items: [%{n: 1}], meta: %{a: %{b: 1}}
  end

  defmodule Other do
    @moduledoc false
    defstruct n: 1
  end

  defmodule Opened do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct id: external()
  end

  defmodule Used do
    @moduledoc false
    defstruct [:id]
  end

  defmodule Sent do
    @moduledoc false
    defstruct [:key]
  end

  defmodule Got do
    @moduledoc false
    defstruct [:ref]
  end

  defmodule Cases do
    @moduledoc false
    # The predicted and the real events of each scripted case of `Act`.
    alias PropertyDamage.Next.EventsComparisonTest.{Got, Item, Other}
    alias PropertyDamage.Next.Placeholder

    def act(:equal), do: {[%Item{}], [%Item{}]}
    def act(:one_more), do: {[%Item{}], [%Item{}, %Item{}]}
    def act(:one_fewer), do: {[%Item{}, %Item{}], [%Item{}]}
    def act(:none_against_one), do: {[], [%Item{}]}
    def act(:one_against_none), do: {[%Item{}], []}
    def act(:other_module), do: {[%Item{}, %Item{}], [%Item{}, %Other{}]}
    def act(:field), do: {[%Item{n: 1}], [%Item{n: 2}]}
    def act(:in_list), do: {[%Item{items: [%{n: 1}]}], [%Item{items: [%{n: 2}]}]}
    def act(:in_map), do: {[%Item{meta: %{a: %{b: 1}}}], [%Item{meta: %{a: %{b: 2}}}]}
    def act(:integer_float), do: {[%Item{n: 1}], [%Item{n: 1.0}]}

    # A prediction that names a value of a step that never ran.
    def act(:unresolvable),
      do:
        {[%Got{ref: %Placeholder{step: {0, 99}, event_index: 0, path: [:id]}}],
         [%Got{ref: "r-1"}]}

    def act(:adapter_error), do: {[%Item{}], {:error, :act_refused}}
  end

  defmodule Lead do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct []
  end

  defmodule Act do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:case]
  end

  defmodule Open do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:case]
  end

  defmodule Use do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:case, :id]
  end

  defmodule Send do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:case, :key]

    def generator(_state, fields), do: Map.merge(%{key: mint_per_run(:uuid)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.EventsComparisonTest.{
      Act,
      Cases,
      Lead,
      Open,
      Opened,
      Send,
      Sent,
      Use,
      Used
    }

    @impl true
    def simulate(%Lead{}, _state), do: []
    def simulate(%Act{case: c}, _state), do: c |> Cases.act() |> elem(0)
    def simulate(%Open{}, _state), do: [%Opened{}]
    def simulate(%Use{id: id}, _state), do: [%Used{id: id}]
    def simulate(%Send{case: :stamped, key: key}, _state), do: [%Sent{key: key}]

    # A marker made here was never drawn, so it carries no stamp.
    def simulate(%Send{case: :unstamped}, _state),
      do: [%Sent{key: PropertyDamage.mint_per_run(:uuid)}]
  end

  defmodule Adapter do
    @moduledoc false
    # Answers each command as its case scripts.
    @behaviour PropertyDamage.Next.Adapter

    alias PropertyDamage.Next.EventsComparisonTest.{
      Act,
      Cases,
      Lead,
      Open,
      Opened,
      Send,
      Sent,
      Use,
      Used
    }

    @impl true
    def setup(config, _runtime), do: {:ok, config}

    @impl true
    def execute(%Lead{}, _assigns, _context), do: {:ok, []}

    def execute(%Act{case: c}, _assigns, _context) do
      case Cases.act(c) do
        {_predicted, {:error, reason}} -> {:error, reason}
        {_predicted, real} -> {:ok, real}
      end
    end

    def execute(%Open{}, _assigns, _context), do: {:ok, [%Opened{id: "open-1"}]}
    def execute(%Use{case: :same_id, id: id}, _assigns, _context), do: {:ok, [%Used{id: id}]}
    def execute(%Use{case: :other_id}, _assigns, _context), do: {:ok, [%Used{id: "open-0"}]}
    def execute(%Send{key: key}, _assigns, _context), do: {:ok, [%Sent{key: key}]}
  end

  defmodule ActCheck do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state

    @check every: PropertyDamage.Next.EventsComparisonTest.Act
    def act_checked(_state, _command), do: PropertyDamage.fail!("an act ran")
  end

  defmodule Shapes do
    @moduledoc false
    # The one step of each row's model.
    import PropertyDamage.Next.StepSpec, only: [once: 1, parent: 0]
    import PropertyDamage.Next.Command, only: [event: 3]

    alias PropertyDamage.Next.EventsComparisonTest.{Act, Lead, Open, Opened, Send, Use}
    alias PropertyDamage.Next.StepSpec

    # `Act` sent after a `Lead`, as the second leaf of its step.
    def steps(shape, c) when shape in [:leaf, :checked_leaf],
      do: StepSpec.rewrite([{Act, fields: %{case: c}}], once(&lead_first/1))

    # `Act` as a step without alternatives.
    def steps(:step, c), do: StepSpec.normalize([{Act, fields: %{case: c}}])

    # An `Open` leaf, then a `Use` leaf of the id it minted.
    def steps(:open_use, c),
      do: StepSpec.rewrite([{Open, fields: %{case: c}}], once(&open_then_use/1))

    def steps(:open, c), do: StepSpec.normalize([{Open, fields: %{case: c}}])
    def steps(:send, c), do: StepSpec.normalize([{Send, fields: %{case: c}}])

    def checks(:checked_leaf), do: [PropertyDamage.Next.EventsComparisonTest.ActCheck]
    def checks(_shape), do: []

    defp lead_first(%StepSpec{command: Act}), do: [[Lead, parent()]]
    defp lead_first(spec), do: spec

    defp open_then_use(%StepSpec{command: Open}) do
      [
        [
          {Open, fields: fn %{parent: p} -> %{case: p.case} end, as: :opened},
          {Use,
           fields: fn %{parent: p} = scope ->
             %{case: p.case, id: event(scope, :opened, Opened).id}
           end}
        ]
      ]
    end

    defp open_then_use(spec), do: spec
  end

  # Each row: its name, the model's shape, the case, and what the run gives
  # with the option on and with it off. `:differs` is a difference at the
  # row's leaf.
  @rows [
    {"equal events pass", :leaf, :equal, :passes, :passes},
    {"one event more differs", :leaf, :one_more, :differs, :passes},
    {"one event fewer differs", :leaf, :one_fewer, :differs, :passes},
    {"no event predicted against one real event differs", :leaf, :none_against_one, :differs,
     :passes},
    {"one event predicted against none differs", :leaf, :one_against_none, :differs, :passes},
    {"another module at a position differs", :leaf, :other_module, :differs, :passes},
    {"one field with another value differs", :leaf, :field, :differs, :passes},
    {"a field inside a list in an event differs", :leaf, :in_list, :differs, :passes},
    {"a field inside a map in an event differs", :leaf, :in_map, :differs, :passes},
    {"1 against 1.0 passes, as == says", :leaf, :integer_float, :passes, :passes},
    {"a placeholder of an earlier leaf equals the value it stands for", :open_use, :same_id,
     :passes, :passes},
    {"a placeholder of an earlier leaf against another value differs", :open_use, :other_id,
     :differs, :passes},
    {"a placeholder minted by the leaf itself passes", :open, :self_minted, :passes, :passes},
    {"a placeholder that cannot be resolved differs without raising", :leaf, :unresolvable,
     :differs, :passes},
    {"a stamped mint marker equals the value sent for it", :send, :stamped, :passes, :passes},
    {"an unstamped mint marker differs", :send, :unstamped, :differs, :passes},
    {"a difference at a leaf whose check also fails is reported as the difference", :checked_leaf,
     :field, :differs, {:check, :act_checked}},
    {"an adapter error at a leaf is reported as the adapter error", :leaf, :adapter_error,
     {:adapter_error, :act_refused}, {:adapter_error, :act_refused}},
    {"a difference at a step without alternatives names the step's key", :step, :field, :differs,
     :passes}
  ]

  for {_name, shape, c, _on, _off} <- @rows do
    defmodule Module.concat(
                PropertyDamage.Next.EventsComparisonTest.Rows,
                Macro.camelize("#{shape}_#{c}")
              ) do
      @moduledoc false
      use PropertyDamage.Next.Model

      alias PropertyDamage.Next.EventsComparisonTest.{Shapes, Simulator}
      alias PropertyDamage.Next.Test.Fixtures.EmptyProjection

      @shape shape
      @case c

      def steps, do: Shapes.steps(@shape, @case)
      def simulator, do: Simulator
      def command_sequence_projection, do: EmptyProjection
      def check_projections, do: Shapes.checks(@shape)
    end
  end

  @step {0, 1}

  defp model(shape, c),
    do:
      Module.concat(
        PropertyDamage.Next.EventsComparisonTest.Rows,
        Macro.camelize("#{shape}_#{c}")
      )

  defp run(model, opts) do
    [model: model, adapter: Adapter, seed: 1, max_steps: 1, max_plans: 1, shrink: false]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  # The key of the leaf a row's difference sits at.
  defp leaf_key(shape) when shape in [:leaf, :checked_leaf, :open_use], do: {@step, 1}
  defp leaf_key(_shape), do: @step

  # The real events a row's system answers at its leaf.
  defp real(:open_use, :other_id), do: [%Used{id: "open-0"}]
  defp real(_shape, c), do: c |> Cases.act() |> elem(1)

  defp assert_outcome(result, :passes, _shape, _c, _plan),
    do: assert({:ok, %{plans: 1}} = result)

  defp assert_outcome(result, :differs, shape, c, plan) do
    key = leaf_key(shape)
    predicted = Map.fetch!(plan.predicted, key)

    assert {:error, %Failure{step: @step, reason: reason}} = result
    assert {@differ, ^key, ^predicted, real} = reason

    case {shape, c} do
      {:send, :unstamped} ->
        assert [%Sent{key: sent}] = real
        assert is_binary(sent)

      _row ->
        assert real == real(shape, c)
    end
  end

  defp assert_outcome(result, {:check, name}, _shape, _c, _plan),
    do: assert({:error, %Failure{step: @step, reason: {:check, ^name, _message}}} = result)

  defp assert_outcome(result, {:adapter_error, _} = reason, _shape, _c, _plan),
    do: assert({:error, %Failure{step: @step, reason: ^reason}} = result)

  describe "the comparison table" do
    for {name, shape, c, on, off} <- @rows do
      test name do
        shape = unquote(shape)
        c = unquote(c)
        model = model(shape, c)
        plan = Next.plan(model, 1, max_steps: 1)
        assert_prediction(shape, c, plan)

        assert_outcome(run(model, [{@option, true}]), unquote(Macro.escape(on)), shape, c, plan)

        omitted = run(model, [])
        assert_outcome(omitted, unquote(Macro.escape(off)), shape, c, plan)
        assert run(model, [{@option, false}]) == omitted
      end
    end
  end

  # A row about placeholders or mint markers holds them in its prediction.
  defp assert_prediction(:open_use, _c, plan),
    do:
      assert(
        [%Used{id: %Placeholder{step: {@step, 0}, event_index: 0, path: [:id]}}] =
          Map.fetch!(plan.predicted, {@step, 1})
      )

  defp assert_prediction(:send, :stamped, plan) do
    assert [%Sent{key: %PropertyDamage.Mint{position: position}}] = plan.predicted[@step]
    assert position != nil
  end

  defp assert_prediction(:send, :unstamped, plan),
    do: assert([%Sent{key: %PropertyDamage.Mint{position: nil}}] = plan.predicted[@step])

  defp assert_prediction(_shape, _c, _plan), do: :ok
end
