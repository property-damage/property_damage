defmodule PropertyDamage.Next.EntryGateAcceptanceTest do
  # A card model whose payment runs as an authorization and then a capture
  # that is sent only when the authorization is predicted to succeed. The
  # authorization draws whether it is declined, and the simulator predicts
  # Authorized or Declined from that field alone. Over a fixed list of
  # seeds, no plan sends a capture after a declined authorization, while
  # plans with a declined authorization do occur. The control is the same
  # model without the gate, whose capture reads the drawn payment instead of
  # the authorization: it sends such a capture. Each count is printed.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, StepSpec}

  @moduletag timeout: 600_000

  @seeds Enum.to_list(1..60)

  defmodule Paid do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Authorized do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Declined do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Captured do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount, :decline]
    def generator(_state, fields), do: Map.merge(%{decline: boolean()}, fields)
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.EntryGateAcceptanceTest, as: T

    @impl true
    def simulate(%T.Pay{amount: amount}, _state), do: [%T.Paid{amount: amount}]

    def simulate(%T.Authorize{decline: true, amount: amount}, _state),
      do: [%T.Declined{amount: amount}]

    def simulate(%T.Authorize{amount: amount}, _state), do: [%T.Authorized{amount: amount}]
    def simulate(%T.Capture{amount: amount}, _state), do: [%T.Captured{amount: amount}]
  end

  defmodule Count do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{events: 0}

    @impl true
    def apply(state, _event), do: %{state | events: state.events + 1}
  end

  defmodule GatedModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EntryGateAcceptanceTest, as: T

    def steps, do: StepSpec.rewrite([T.Pay], once(&T.gated/1))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Count
  end

  defmodule UngatedModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EntryGateAcceptanceTest, as: T

    def steps, do: StepSpec.rewrite([T.Pay], once(&T.ungated/1))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Count
  end

  defmodule Adapter do
    @moduledoc false
    # An in-memory card service that declines an authorization by the same
    # field the simulator reads, and tells the recorder of every call.
    @behaviour PropertyDamage.Next.Adapter

    alias PropertyDamage.Next.EntryGateAcceptanceTest, as: T

    @impl true
    def setup(config, _runtime), do: {:ok, %{recorder: Map.fetch!(config, :recorder)}}

    @impl true
    def execute(command, _assigns, %{recorder: recorder}) do
      send(recorder, {:card_call, command})
      {:ok, answer(command)}
    end

    defp answer(%T.Pay{amount: amount}), do: [%T.Paid{amount: amount}]
    defp answer(%T.Authorize{decline: true, amount: amount}), do: [%T.Declined{amount: amount}]
    defp answer(%T.Authorize{amount: amount}), do: [%T.Authorized{amount: amount}]
    defp answer(%T.Capture{amount: amount}), do: [%T.Captured{amount: amount}]
  end

  # Command.event?/3 and Command.event/3, called through apply/3 so that this
  # file compiles without a warning where they do not exist yet.
  defp event?(scope, name, module), do: read(:event?, [scope, name, module])
  defp event(scope, name, module), do: read(:event, [scope, name, module])
  defp read(fun, args), do: apply(Command, fun, args)

  @doc false
  def gated(%StepSpec{command: Pay}) do
    [
      parent(),
      [
        {Authorize, as: :auth, fields: fn %{parent: pay} -> %{amount: pay.amount} end},
        {Capture,
         when: fn scope -> event?(scope, :auth, Authorized) end,
         fields: fn scope -> %{amount: event(scope, :auth, Authorized).amount} end}
      ]
    ]
  end

  def gated(spec), do: spec

  @doc false
  def ungated(%StepSpec{command: Pay}) do
    [
      parent(),
      [
        {Authorize, as: :auth, fields: fn %{parent: pay} -> %{amount: pay.amount} end},
        {Capture, fields: fn %{parent: pay} -> %{amount: pay.amount} end}
      ]
    ]
  end

  def ungated(spec), do: spec

  defp plans(model) do
    for seed <- @seeds, do: Next.plan(model, seed, max_steps: 12)
  rescue
    error -> flunk("#{inspect(model)} did not load or plan: #{Exception.message(error)}")
  end

  defp leaf_commands(%{leaves: nil}), do: []
  defp leaf_commands(%{leaves: leaves}), do: Enum.map(leaves, & &1.command)

  defp declined?(command), do: match?(%Authorize{decline: true}, command)

  # Whether a capture follows a declined authorization among `commands`.
  defp captured_after_decline?(commands) do
    commands
    |> Enum.drop_while(&(not declined?(&1)))
    |> Enum.any?(&is_struct(&1, Capture))
  end

  defp count_plans(plans, test) do
    Enum.count(plans, fn plan -> Enum.any?(plan.steps, &test.(leaf_commands(&1))) end)
  end

  defp declined_plans(plans), do: count_plans(plans, &Enum.any?(&1, fn c -> declined?(c) end))

  defp captured_plans(plans), do: count_plans(plans, &captured_after_decline?/1)

  # Runs one plan per seed and returns the calls the service received, in
  # order, per seed.
  defp run_calls(model) do
    for seed <- @seeds do
      result =
        Next.run(
          model: model,
          adapter: Adapter,
          config: %{recorder: self()},
          seed: seed,
          max_steps: 12,
          max_plans: 1,
          compare_events: true,
          shrink: false
        )

      assert {:ok, _report} = result
      calls()
    end
  rescue
    error in [ArgumentError] ->
      flunk("#{inspect(model)} did not load or run: #{Exception.message(error)}")
  end

  defp calls(acc \\ []) do
    receive do
      {:card_call, command} -> calls([command | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # Calls where a capture comes right after a declined authorization.
  defp captures_after_decline(calls) do
    calls
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.count(fn [first, second] -> declined?(first) and is_struct(second, Capture) end)
  end

  test "no plan sends a capture after a declined authorization, and declined ones occur" do
    plans = plans(GatedModel)
    captured = captured_plans(plans)
    declined = declined_plans(plans)

    IO.puts(
      "gated capture: #{captured} of #{length(@seeds)} plans send a capture after a " <>
        "declined authorization; #{declined} hold a declined authorization"
    )

    assert captured == 0
    assert declined > 0
  end

  test "control: without the gate, plans send a capture after a declined authorization" do
    plans = plans(UngatedModel)
    captured = captured_plans(plans)

    IO.puts(
      "gate-free control: #{captured} of #{length(@seeds)} plans send a capture after a " <>
        "declined authorization"
    )

    assert captured > 0
  end

  test "run against the service, no capture follows a declined authorization" do
    calls = GatedModel |> run_calls() |> List.flatten()
    after_decline = captures_after_decline(calls)
    declined = Enum.count(calls, &declined?/1)

    IO.puts(
      "gated capture, run: #{after_decline} captures right after a declined authorization; " <>
        "#{declined} declined authorizations sent"
    )

    assert after_decline == 0
    assert declined > 0
  end

  test "control: run without the gate, captures follow declined authorizations" do
    calls = UngatedModel |> run_calls() |> List.flatten()
    after_decline = captures_after_decline(calls)

    IO.puts(
      "gate-free control, run: #{after_decline} captures right after a declined authorization"
    )

    assert after_decline > 0
  end
end
