defmodule PropertyDamage.Next.ScopePlacesTest do
  # Every when:, fields: and shared: function receives one Scope, and each
  # field of it holds what that place reads: the predicted state at that
  # moment, the drawn command being expanded, the values the sequence drew
  # with shared:, and the events predicted for the earlier named entries of
  # the same sequence. One recording function sits at every place; it sends
  # what it receives to the test process, which reads the plans that
  # generation builds.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Gen, StepSpec}

  @scope PropertyDamage.Next.Scope

  defmodule Paid do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Authorized do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Captured do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Refunded do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Noted do
    @moduledoc false
    defstruct [:tag]
  end

  defmodule Receipted do
    @moduledoc false
    defstruct [:total]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..9)}, fields)
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Note do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:tag]
  end

  defmodule Receipt do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:total]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.ScopePlacesTest, as: T

    @impl true
    def simulate(%T.Pay{amount: amount}, _state), do: [%T.Paid{amount: amount}]
    def simulate(%T.Authorize{amount: amount}, _state), do: [%T.Authorized{amount: amount}]
    def simulate(%T.Capture{amount: amount}, _state), do: [%T.Captured{amount: amount}]
    def simulate(%T.Refund{amount: amount}, _state), do: [%T.Refunded{amount: amount}]
    def simulate(%T.Note{tag: tag}, _state), do: [%T.Noted{tag: tag}]
    def simulate(%T.Receipt{total: total}, _state), do: [%T.Receipted{total: total}]
  end

  defmodule Log do
    @moduledoc false
    # Every predicted event, in order, so the state at each place is known.
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{log: []}

    @impl true
    def apply(state, event), do: %{state | log: state.log ++ [event]}
  end

  defmodule StepModel do
    @moduledoc false
    # Pay with a recording when: and fields:, and no alternatives.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.ScopePlacesTest, as: T

    def steps do
      StepSpec.normalize([
        {T.Pay, when: T.record(:step_when, true), fields: T.record(:step_fields, %{amount: 5})}
      ])
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Log
  end

  defmodule PlacesModel do
    @moduledoc false
    # A recording function at every place: Pay's when: and fields:, the
    # alternative's when: and shared:, and each entry's when: and fields:.
    # Pay runs as Authorize, Capture, a withheld Refund and Receipt; Capture
    # runs as two Notes, a nested expansion.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.ScopePlacesTest, as: T

    def steps, do: T.places_steps(true)
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Log
  end

  defmodule UngatedPlacesModel do
    @moduledoc false
    # PlacesModel with no when: on any entry, and so no withheld Refund.
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.ScopePlacesTest, as: T

    def steps, do: T.places_steps(false)
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Log
  end

  @doc false
  # A function that sends the value it receives to the calling process,
  # tagged with its place, and returns `answer`.
  def record(place, answer) do
    fn scope ->
      send(self(), {:scope, place, scope})
      answer
    end
  end

  @doc false
  def places_steps(gated?) do
    [{Pay, when: record(:step_when, true), fields: record(:step_fields, %{amount: 5})}]
    |> StepSpec.rewrite(once(&expand_pay(&1, gated?)))
    |> StepSpec.rewrite(once(&expand_capture(&1, gated?)))
  end

  defp expand_pay(%StepSpec{command: Pay}, gated?) do
    withheld =
      if gated?,
        do: [
          {Refund,
           as: :withheld,
           when: record({:withheld, :when}, false),
           fields: record({:withheld, :fields}, %{amount: 1})}
        ],
        else: []

    [
      {[entry(Authorize, :auth, %{amount: 7}, gated?), entry(Capture, :cap, %{amount: 7}, gated?)] ++
         withheld ++ [entry(Receipt, nil, %{total: 7}, gated?)],
       when: record(:alternative_when, true),
       shared: record(:alternative_shared, %{tip: Gen.integer(4..4), label: :card})}
    ]
  end

  defp expand_pay(spec, _gated?), do: spec

  defp expand_capture(%StepSpec{command: Capture}, gated?) do
    [
      {[
         entry(Note, :noted, %{tag: :first}, gated?, :inner_first),
         entry(Note, nil, %{tag: :second}, gated?, :inner_second)
       ],
       when: record(:inner_alternative_when, true),
       shared: record(:inner_alternative_shared, %{mark: :inner})}
    ]
  end

  defp expand_capture(spec, _gated?), do: spec

  defp entry(module, name, fields, gated?, label \\ nil) do
    label = label || name || :receipt
    gate = if gated?, do: [when: record({label, :when}, true)], else: []
    {module, [as: name, fields: record({label, :fields}, fields)] ++ gate}
  end

  # Builds a plan, or fails the test with the reason the model did not load.
  defp plan!(model, opts) do
    Next.plan(model, 1, opts)
  rescue
    error -> flunk("#{inspect(model)} did not load or plan: #{Exception.message(error)}")
  end

  # Every {place, value} the recording functions sent, in order.
  defp received(acc \\ []) do
    receive do
      {:scope, place, value} -> received([{place, value} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp at(received, place), do: for({^place, value} <- received, do: value)

  # Each value received at `place` is a Scope whose four fields are `expected`.
  defp assert_place(received, place, expected) do
    values = at(received, place)
    assert values != [], "nothing was received at #{inspect(place)}"

    for value <- values do
      assert %{__struct__: @scope} = value
      assert {place, Map.from_struct(value)} == {place, Map.new(expected)}
    end
  end

  defp outer_shared, do: %{tip: 4, label: :card}

  defp authorized, do: %Authorized{amount: 7}

  defp noted, do: [%Noted{tag: :first}, %Noted{tag: :second}]

  test "a step's when: and fields: get the predicted state, no parent, nothing shared or predicted" do
    plan!(StepModel, max_steps: 2)
    received = received()

    first = [state: %{log: []}, parent: nil, shared: %{}, predicted: %{}]
    second = Keyword.put(first, :state, %{log: [%Paid{amount: 5}]})

    for place <- [:step_when, :step_fields] do
      values = at(received, place)

      for value <- values, do: assert(%{__struct__: @scope} = value)

      assert values |> Enum.uniq() |> Enum.map(&Map.from_struct/1) ==
               [Map.new(first), Map.new(second)]
    end
  end

  test "Pay's own when: and fields: in the expanded model get no parent and nothing shared" do
    plan!(PlacesModel, max_steps: 1)
    received = received()

    for place <- [:step_when, :step_fields] do
      assert_place(received, place, state: %{log: []}, parent: nil, shared: %{}, predicted: %{})
    end
  end

  test "an alternative's when: and shared: get the drawn command, nothing shared or predicted" do
    plan!(PlacesModel, max_steps: 1)
    received = received()

    for place <- [:alternative_when, :alternative_shared] do
      assert_place(received, place,
        state: %{log: []},
        parent: %Pay{amount: 5},
        shared: %{},
        predicted: %{}
      )
    end
  end

  test "an entry's when: and fields: get the state after the earlier leaves, the drawn command, " <>
         "the shared values and the predictions of the earlier named entries" do
    plan!(PlacesModel, max_steps: 1)
    received = received()

    for kind <- [:when, :fields] do
      assert_place(received, {:auth, kind},
        state: %{log: []},
        parent: %Pay{amount: 5},
        shared: outer_shared(),
        predicted: %{}
      )

      assert_place(received, {:cap, kind},
        state: %{log: [authorized()]},
        parent: %Pay{amount: 5},
        shared: outer_shared(),
        predicted: %{auth: [authorized()]}
      )

      assert_place(received, {:receipt, kind},
        state: %{log: [authorized() | noted()]},
        parent: %Pay{amount: 5},
        shared: outer_shared(),
        predicted: %{auth: [authorized()], cap: noted()}
      )
    end
  end

  test "inside a nested expansion an entry sees only its own sequence's names and shared values, " <>
         "and the nested alternative sees nothing predicted" do
    plan!(PlacesModel, max_steps: 1)
    received = received()

    for place <- [:inner_alternative_when, :inner_alternative_shared] do
      assert_place(received, place,
        state: %{log: [authorized()]},
        parent: %Capture{amount: 7},
        shared: %{},
        predicted: %{}
      )
    end

    for kind <- [:when, :fields] do
      assert_place(received, {:inner_first, kind},
        state: %{log: [authorized()]},
        parent: %Capture{amount: 7},
        shared: %{mark: :inner},
        predicted: %{}
      )

      assert_place(received, {:inner_second, kind},
        state: %{log: [authorized(), %Noted{tag: :first}]},
        parent: %Capture{amount: 7},
        shared: %{mark: :inner},
        predicted: %{noted: [%Noted{tag: :first}]}
      )
    end
  end

  test "a withheld entry's gate sees the earlier predictions, its fields: is never called, " <>
         "and a later entry's predicted has no key for it" do
    plan!(PlacesModel, max_steps: 1)
    received = received()

    assert_place(received, {:withheld, :when},
      state: %{log: [authorized() | noted()]},
      parent: %Pay{amount: 5},
      shared: outer_shared(),
      predicted: %{auth: [authorized()], cap: noted()}
    )

    assert at(received, {:withheld, :fields}) == []

    for %{predicted: predicted} <- at(received, {:receipt, :fields}),
        do: refute(Map.has_key?(predicted, :withheld))
  end

  test "one function receives a Scope at each of the six places" do
    plan!(PlacesModel, max_steps: 1)
    received = received()

    places =
      [:step_when, :step_fields, :alternative_when, :alternative_shared] ++
        for(label <- [:auth, :cap, :receipt], kind <- [:when, :fields], do: {label, kind})

    for place <- places do
      values = at(received, place)
      assert values != [], "nothing was received at #{inspect(place)}"
      for value <- values, do: assert(%{__struct__: @scope} = value)
    end
  end

  test "without an entry gate, the step, the alternatives and the entries still receive a Scope" do
    plan!(UngatedPlacesModel, max_steps: 1)
    received = received()

    assert Enum.map(received, &elem(&1, 0)) |> Enum.uniq() |> length() >= 8

    for {place, value} <- received do
      assert match?(%{__struct__: @scope}, value),
             "the value at #{inspect(place)} is not a Scope: #{inspect(value)}"
    end

    assert_place(received, {:receipt, :fields},
      state: %{log: [authorized() | noted()]},
      parent: %Pay{amount: 5},
      shared: outer_shared(),
      predicted: %{auth: [authorized()], cap: noted()}
    )
  end
end
