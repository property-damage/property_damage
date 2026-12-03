defmodule PropertyDamage.Next.OutcomesSentAssignsTest do
  # A failure at a leaf that runs after another leaf of the same plan took
  # a listed outcome other than the one assumed, so the plan was rebuilt
  # during the run, prints the assigns PD sent its own failing leaf, and
  # `Failure.sent_assigns` holds them, with and without a shrink.
  #
  # A payment runs as an authorization, then a capture sent only when the
  # authorization is predicted to be Authorized. The simulator lists
  # Authorized first and Declined second. Every leaf gets an assign of its
  # own: an authorization `auth_tag`, a capture `tag`. The faulty service
  # declines every amount divisible by 7 and books the next capture after a
  # decline for double its amount. The control service declines nothing and
  # books the next capture after an authorization of such an amount for
  # double, so the same kind of failure comes with no change of outcome.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Command, Failure, Gen, Runtime, StepSpec}

  @sent "PropertyDamage sent the leaf these assigns:"
  @seeds Enum.to_list(1..10)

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
    defstruct [:amount]
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.OutcomesSentAssignsTest, as: T

    @impl true
    def simulate(%T.Authorize{amount: amount}, _state),
      do: Next.outcomes([[%T.Authorized{amount: amount}], [%T.Declined{amount: amount}]])

    def simulate(%T.Capture{amount: amount}, _state), do: [%T.Captured{amount: amount}]
  end

  defmodule Nothing do
    @moduledoc false
    use PropertyDamage.Model.Projection

    @impl true
    def init, do: %{}

    @impl true
    def apply(state, _event), do: state
  end

  defmodule CardModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.OutcomesSentAssignsTest, as: T

    def steps, do: StepSpec.rewrite([T.Pay], once(&T.pay_by_card/1))
    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Nothing
  end

  defmodule CardService do
    @moduledoc false
    # `bug: :double_after_decline` declines an amount divisible by 7 and
    # doubles the next capture after a decline. `bug: :double_after_seven`
    # declines nothing and doubles the next capture after an authorization
    # of such an amount. Acknowledges every assign it receives.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.OutcomesSentAssignsTest, as: T

    @impl true
    def setup(config, runtime) do
      {:ok, pending} = Agent.start(fn -> false end)
      {:ok, Map.merge(config, %{pending: pending, runtime: runtime})}
    end

    @impl true
    def teardown(%{pending: pending}) do
      if Process.alive?(pending), do: Agent.stop(pending)
      :ok
    end

    @impl true
    def execute(command, assigns, context) do
      for {key, value} <- assigns,
          value not in [nil, false],
          do: Runtime.ack(context.runtime, key)

      {:ok, answer(command, context)}
    end

    defp answer(%T.Authorize{amount: amount}, context) do
      seven? = rem(amount, 7) == 0
      if seven?, do: Agent.update(context.pending, fn _ -> true end)

      if seven? and context.bug == :double_after_decline,
        do: [%T.Declined{amount: amount}],
        else: [%T.Authorized{amount: amount}]
    end

    defp answer(%T.Capture{amount: amount}, context) do
      doubled? = Agent.get_and_update(context.pending, &{&1, false})
      [%T.Captured{amount: if(doubled?, do: 2 * amount, else: amount)}]
    end
  end

  @doc false
  def pay_by_card(%StepSpec{command: Pay}) do
    [
      [
        {Authorize,
         as: :auth,
         fields: fn %{parent: pay} -> %{amount: pay.amount} end,
         assigns: %{auth_tag: Gen.integer(1..1000)}},
        {Capture,
         when: fn scope -> Command.event?(scope, :auth, Authorized) end,
         fields: fn scope -> %{amount: Command.event(scope, :auth, Authorized).amount} end,
         assigns: %{tag: Gen.integer(1..1000)}}
      ]
    ]
  end

  defp failure(bug, seed, shrink) do
    assert {:error, %Failure{} = failure} =
             Next.run(
               model: CardModel,
               adapter: CardService,
               config: %{bug: bug},
               seed: seed,
               max_plans: 200,
               shrink: shrink
             )

    failure
  end

  # The assigns generation drew for the failing leaf of the plan as run.
  defp own_assigns(%Failure{reason: {:events_differ, key, _predicted, _real}, plan: plan}) do
    %{command: %Capture{}, assigns: assigns} =
      plan.steps |> Enum.flat_map(& &1.leaves) |> Enum.find(&(&1.key == key))

    assigns
  end

  defp outcomes_taken(%Failure{journal: journal}),
    do: for({{_leaf, :outcome}, index} <- journal.entries, do: index)

  defp assert_prints_own_assigns(failure) do
    assigns = own_assigns(failure)
    assert %{tag: tag} = assigns
    assert failure.sent_assigns == assigns

    text = Failure.format(failure)
    assert text =~ @sent <> "\n  tag: #{tag}\n"
    refute text =~ "auth_tag"
  end

  for shrink <- [false, true] do
    test "a failure after a change of outcome prints its own leaf's assigns (shrink: #{shrink})" do
      for seed <- @seeds do
        failure = failure(:double_after_decline, seed, unquote(shrink))

        assert outcomes_taken(failure) != [], "seed #{seed}: no outcome other than the first"
        assert_prints_own_assigns(failure)
      end
    end

    test "control: the same failure with no change of outcome prints its own leaf's assigns " <>
           "(shrink: #{shrink})" do
      for seed <- @seeds do
        failure = failure(:double_after_seven, seed, unquote(shrink))

        assert outcomes_taken(failure) == [], "seed #{seed}"
        assert_prints_own_assigns(failure)
      end
    end
  end
end
