defmodule PropertyDamage.Next.Model do
  @moduledoc """
  The behaviour of a model for the new engine. A model says which
  commands a plan may hold and how to predict their events, so that the
  new engine can draw plans and judge the system's answers.

  A model lists its step specs in `c:steps/0`, built with
  `PropertyDamage.Next.StepSpec.normalize/1` and changed by layers or by
  `PropertyDamage.Next.StepSpec.rewrite/2`. It names the simulator that
  predicts each command's events (a module implementing
  `PropertyDamage.Model.Simulator`), the projection that folds the
  predicted events into the state generation reads, whose checks run
  during execution, and further projections whose checks run (none by
  default). A `when:` function receives a `PropertyDamage.Next.Scope`,
  whose `state` field holds the predicted state.

      defmodule PaymentsModel do
        use PropertyDamage.Next.Model

        alias PropertyDamage.Next.StepSpec

        def steps do
          StepSpec.normalize([
            {Pay, weight: 2},
            {Refund, when: fn %{state: state} -> Refund.possible?(state) end}
          ])
        end
        def simulator, do: PaymentsSimulator
        def command_sequence_projection, do: Payments
        def check_projections, do: [Payments]
      end

  [Getting started with the new engine](next_getting_started.md#4-the-model-and-its-step-specs)
  builds a model step by step.
  """

  alias PropertyDamage.Next.StepSpec

  @doc """
  The step specs, in the order that gives each spec its id. The new
  engine draws every step of a plan from one of these specs.

      def steps, do: StepSpec.normalize([{TopUp, weight: 3}, Withdraw])
  """
  @callback steps() :: [StepSpec.t()]

  @doc """
  The module that predicts the events of a command from the predicted
  state, so that the new engine can compare them with the real events.

      def simulator, do: Wallet.Simulator
  """
  @callback simulator() :: module()

  @doc """
  The projection that folds predicted events into the state generation
  reads. During execution it also folds the real events, and its checks
  run as those of a check projection do.

      def command_sequence_projection, do: Wallet.Balance
  """
  @callback command_sequence_projection() :: module()

  @doc """
  Further projections whose checks run during execution, so that a model
  can add checks without folding them into the command-sequence
  projection. Naming the command-sequence projection here too runs its
  checks once, not twice. `use PropertyDamage.Next.Model` defines it as
  `[]`.

      def check_projections, do: [Wallet.Balance, Wallet.Audit]
  """
  @callback check_projections() :: [module()]

  defmacro __using__(_opts) do
    quote do
      @behaviour PropertyDamage.Next.Model

      def check_projections, do: []
      defoverridable check_projections: 0
    end
  end

  @doc """
  Returns the model's specs with their ids set, each spec's id being its
  position in the list, counted from 1. The new engine reads a model
  through this function, so a test can call it to see the specs as the
  engine sees them.

      PropertyDamage.Next.Model.specs!(Wallet.Model)
      #=> [
      #=>   %StepSpec{command: Wallet.TopUp, id: 1, ...},
      #=>   %StepSpec{command: Wallet.Withdraw, id: 2, ...}
      #=> ]

  Raises `ArgumentError` if `steps/0` returns anything but a list of
  specs.
  """
  @spec specs!(module()) :: [StepSpec.t()]
  def specs!(model) when is_atom(model) do
    case model.steps() do
      specs when is_list(specs) ->
        specs |> Enum.map(&spec!(&1, model)) |> Enum.with_index(1) |> Enum.map(&with_id/1)

      other ->
        raise ArgumentError,
              "#{inspect(model)}.steps/0 must return a list, got: #{inspect(other)}"
    end
  end

  defp spec!(%StepSpec{} = spec, _model), do: spec

  defp spec!(other, model) do
    raise ArgumentError,
          "#{inspect(model)}.steps/0 must return %StepSpec{} structs (build them with " <>
            "StepSpec.normalize/1), got: #{inspect(other)}"
  end

  defp with_id({spec, position}), do: %{spec | id: position}
end
