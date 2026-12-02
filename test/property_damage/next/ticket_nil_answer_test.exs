defmodule PropertyDamage.Next.TicketNilAnswerTest do
  # A ticket service issues tickets and redeems them. `Issue` makes a
  # ticket the service mints, and `Redeem` picks one of the tickets the
  # predicted state holds. The service answers `nil` for the ticket of every
  # issue whose `n` is a multiple of 3, so a seed reproduces which tickets
  # come back `nil`.
  #
  # With the ticket marked `external()`, every plan in which the service
  # answered `nil` fails at that issue, and no redeem is ever sent `nil`.
  # The control marks the ticket `maybe_external()`: a `nil` ticket passes,
  # and later redeems are sent `nil`.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure

  @seeds Enum.to_list(1..60)

  # The issue event whose ticket is marked maybe_external(). It is compiled
  # when a test first needs it, so this file compiles without the marker.
  @maybe_issued PropertyDamage.Next.TicketNilAnswerTest.MaybeIssued

  defmodule Issued do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:n, ticket: external()]
  end

  defmodule Redeemed do
    @moduledoc false
    defstruct [:ticket]
  end

  defmodule Issue do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: integer(1..9)}, fields)
  end

  defmodule Redeem do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:ticket]

    def possible?(%{state: state}), do: state.tickets != []

    def generator(state, fields), do: Map.merge(%{ticket: member_of(state.tickets)}, fields)
  end

  defmodule Tickets do
    @moduledoc false
    # The tickets issued, in order. A redeemed ticket stays redeemable.
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.TicketNilAnswerTest.Redeemed

    @impl true
    def init, do: %{tickets: []}

    @impl true
    def apply(state, %Redeemed{}), do: state
    def apply(state, %{ticket: ticket}), do: %{state | tickets: state.tickets ++ [ticket]}
  end

  for {name, issued} <- [
        {Marked, PropertyDamage.Next.TicketNilAnswerTest.Issued},
        {Maybe, PropertyDamage.Next.TicketNilAnswerTest.MaybeIssued}
      ] do
    defmodule Module.concat([PropertyDamage.Next.TicketNilAnswerTest, name, Simulator]) do
      @moduledoc false
      @behaviour PropertyDamage.Model.Simulator
      alias PropertyDamage.Next.TicketNilAnswerTest.{Issue, Redeem, Redeemed}

      @issued issued

      @impl true
      def simulate(%Issue{n: n}, _state), do: [struct(@issued, n: n)]
      def simulate(%Redeem{ticket: ticket}, _state), do: [%Redeemed{ticket: ticket}]
    end

    defmodule Module.concat([PropertyDamage.Next.TicketNilAnswerTest, name, Model]) do
      @moduledoc false
      use PropertyDamage.Next.Model
      alias PropertyDamage.Next.StepSpec
      alias PropertyDamage.Next.TicketNilAnswerTest.{Issue, Redeem, Tickets}

      @simulator Module.concat([PropertyDamage.Next.TicketNilAnswerTest, name, Simulator])

      def steps, do: StepSpec.normalize([Issue, {Redeem, when: &Redeem.possible?/1}])
      def simulator, do: @simulator
      def command_sequence_projection, do: Tickets
    end
  end

  defmodule Service do
    @moduledoc false
    # Mints tickets counted from 1 per execution, answering `nil` for the
    # ticket of an issue whose `n` is a multiple of 3. Sends the recorder
    # `{:issue, n, ticket}` and `{:redeem, ticket}` for each call.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.TicketNilAnswerTest.{Issue, Redeem, Redeemed}

    @impl true
    def setup(config, _runtime) do
      {:ok, counter} = Agent.start(fn -> 0 end)
      {:ok, Map.put(config, :counter, counter)}
    end

    @impl true
    def teardown(%{counter: counter}) do
      if Process.alive?(counter), do: Agent.stop(counter)
      :ok
    end

    @impl true
    def execute(%Issue{n: n}, _assigns, context) do
      count = Agent.get_and_update(context.counter, &{&1 + 1, &1 + 1})
      ticket = if rem(n, 3) == 0, do: nil, else: "ticket-#{count}"
      send(context.recorder, {:issue, n, ticket})
      {:ok, [struct(context.issued, n: n, ticket: ticket)]}
    end

    def execute(%Redeem{ticket: ticket}, _assigns, context) do
      send(context.recorder, {:redeem, ticket})
      {:ok, [%Redeemed{ticket: ticket}]}
    end
  end

  defp marked_model, do: PropertyDamage.Next.TicketNilAnswerTest.Marked.Model
  defp maybe_model, do: PropertyDamage.Next.TicketNilAnswerTest.Maybe.Model

  # Compiles the issue event marked maybe_external(), or fails the test
  # when PropertyDamage does not define the marker.
  defp define_maybe_issued! do
    Code.ensure_loaded!(PropertyDamage)

    assert function_exported?(PropertyDamage, :maybe_external, 0),
           "PropertyDamage.maybe_external/0 is not defined"

    unless Code.ensure_loaded?(@maybe_issued) do
      Code.compile_string("""
      defmodule #{inspect(@maybe_issued)} do
        import PropertyDamage, only: [maybe_external: 0]
        defstruct [:n, ticket: maybe_external()]
      end
      """)
    end

    :ok
  end

  defp run(model, issued, seed) do
    Next.run(
      model: model,
      adapter: Service,
      config: %{recorder: self(), issued: issued},
      seed: seed,
      max_steps: 10,
      max_plans: 1,
      shrink: false
    )
  end

  defp calls(acc \\ []) do
    receive do
      {:issue, _n, _ticket} = call -> calls([call | acc])
      {:redeem, _ticket} = call -> calls([call | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # The key of the first issue step of `plan` the service answers nil for.
  defp first_nil_issue(plan) do
    Enum.find_value(plan.steps, fn
      %{key: key, command: %Issue{n: n}} when rem(n, 3) == 0 -> key
      _step -> nil
    end)
  end

  # Runs every seed; per seed the result and the calls the service got.
  defp rows(model, issued) do
    for seed <- @seeds do
      result = run(model, issued, seed)
      {seed, result, calls()}
    end
  end

  defp answered_nil?(calls), do: Enum.any?(calls, &match?({:issue, _n, nil}, &1))
  defp redeemed_nil(calls), do: Enum.count(calls, &match?({:redeem, nil}, &1))

  describe "a ticket marked external()" do
    test "every plan with a nil ticket fails at that issue, and no redeem is sent nil" do
      rows = rows(marked_model(), Issued)
      with_nil = for {seed, result, calls} <- rows, answered_nil?(calls), do: {seed, result}
      without_nil = for {_seed, result, calls} <- rows, not answered_nil?(calls), do: result

      at_issue =
        Enum.count(with_nil, fn
          {_seed, {:error, %Failure{step: step, reason: {:events_differ, step, _, real}} = f}} ->
            step == first_nil_issue(f.plan) and match?([%Issued{ticket: nil}], real)

          _other ->
            false
        end)

      redeemed = rows |> Enum.map(fn {_seed, _result, calls} -> redeemed_nil(calls) end)
      redeemed = Enum.sum(redeemed)

      redeems =
        Enum.sum(for {_, _, calls} <- rows, do: Enum.count(calls, &match?({:redeem, _}, &1)))

      passed = Enum.count(without_nil, &match?({:ok, _}, &1))

      IO.puts(
        "ticket marked external(): plans with a nil ticket #{length(with_nil)} of 60, " <>
          "failed at that issue #{at_issue} of #{length(with_nil)}; " <>
          "redeems sent nil #{redeemed} of #{redeems}; " <>
          "plans without a nil ticket that passed #{passed} of #{length(without_nil)}"
      )

      assert with_nil != []
      assert at_issue == length(with_nil)
      assert redeemed == 0
      assert passed == length(without_nil)
    end
  end

  describe "a ticket marked maybe_external()" do
    test "control: no plan fails, and redeems are sent nil" do
      define_maybe_issued!()
      rows = rows(maybe_model(), @maybe_issued)
      failed = Enum.count(rows, &match?({_seed, {:error, _}, _calls}, &1))
      with_nil = Enum.count(rows, fn {_seed, _result, calls} -> answered_nil?(calls) end)
      redeemed = Enum.sum(for {_, _, calls} <- rows, do: redeemed_nil(calls))

      redeems =
        Enum.sum(for {_, _, calls} <- rows, do: Enum.count(calls, &match?({:redeem, _}, &1)))

      IO.puts(
        "ticket marked maybe_external(): failed #{failed} of 60; " <>
          "plans with a nil ticket #{with_nil} of 60; redeems sent nil #{redeemed} of #{redeems}"
      )

      assert failed == 0
      assert with_nil > 0
      assert redeemed > 0
    end
  end
end
