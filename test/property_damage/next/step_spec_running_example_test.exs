defmodule PropertyDamage.Next.StepSpecRunningExampleTest do
  # A payment model whose steps/0 uses every form at once: a payment that
  # may run as an authorization and a capture, a refund split in two at any
  # depth, a capture that may run twice, and a retry assign on every leaf.
  # It must load, with each spec's alternatives attached where they belong.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.{Model, StepSpec}
  alias PropertyDamage.Next.StepSpec.Alternative

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, _opts), do: %{amount: integer(1..100)}
  end

  defmodule Refund do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:payment, :amount]
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:authorization, :amount]
  end

  defmodule Authorized do
    @moduledoc false
    defstruct [:authorization, :amount]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    alias PropertyDamage.Next.StepSpecRunningExampleTest.{Authorize, Authorized}

    @impl true
    def simulate(%Authorize{amount: amount}, _state),
      do: [%Authorized{authorization: "auth", amount: amount}]

    def simulate(_command, _state), do: []
  end

  defmodule Payments do
    @moduledoc false
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1, recurse: 1]
    import PropertyDamage.Next.Command, only: [event: 3]
    import PropertyDamage.Next.Gen, only: [integer: 1, member_of: 1]

    alias PropertyDamage.Next.StepSpecRunningExampleTest.{
      Authorize,
      Authorized,
      Capture,
      Pay,
      Refund,
      Simulator
    }

    alias PropertyDamage.Next.Test.Fixtures.EmptyProjection

    def steps do
      [Pay, Refund]
      |> StepSpec.rewrite(once(&pay_in_two/1))
      |> StepSpec.rewrite(recurse(&split_refund/1))
      |> StepSpec.rewrite(once(&twice/1))
      |> StepSpec.rewrite(&add_retry/1)
    end

    def simulator, do: Simulator
    def command_sequence_projection, do: EmptyProjection

    defp pay_in_two(%StepSpec{command: Pay}),
      do: [
        parent(),
        [
          {Authorize, fields: fn %{parent: p} -> %{amount: p.amount} end, as: :auth},
          {Capture,
           fields: fn scope ->
             %{
               authorization: event(scope, :auth, Authorized).authorization,
               amount: event(scope, :auth, Authorized).amount
             }
           end}
        ]
      ]

    defp pay_in_two(spec), do: spec

    defp split_refund(%StepSpec{command: Refund}),
      do: [
        parent(),
        {[
           {Refund,
            fields: fn %{parent: p, shared: s} -> %{payment: p.payment, amount: s.first} end},
           {Refund,
            fields: fn %{parent: p, shared: s} ->
              %{payment: p.payment, amount: p.amount - s.first}
            end}
         ],
         when: fn %{parent: p} -> p.amount >= 2 end,
         shared: fn %{parent: p} -> %{first: integer(1..(p.amount - 1))} end}
      ]

    defp split_refund(spec), do: spec

    defp twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
    defp twice(spec), do: spec

    defp add_retry(spec), do: StepSpec.merge(spec, assigns: %{retry: member_of([false, true])})
  end

  defp shapes(%StepSpec{alternatives: alternatives}), do: Enum.map(alternatives, &shape/1)

  defp shape(%Alternative{entries: :parent}), do: :parent

  defp shape(%Alternative{entries: entries}) when is_list(entries),
    do: Enum.map(entries, &entry/1)

  defp entry(%StepSpec{command: command, parent_entry: true}), do: {:parent_entry, command}
  defp entry(%StepSpec{command: command, parent_entry: false}), do: command

  defp sequence(%StepSpec{alternatives: [_parent, %Alternative{entries: entries}]}), do: entries

  defp retry?(%StepSpec{assigns: assigns}), do: Map.has_key?(assigns, :retry)

  test "steps/0 returns the two specs, Pay then Refund" do
    assert [%StepSpec{command: Pay}, %StepSpec{command: Refund}] = Payments.steps()
  end

  test "the model loads, with each spec's id set" do
    assert [%StepSpec{command: Pay, id: 1}, %StepSpec{command: Refund, id: 2}] =
             Model.specs!(Payments)
  end

  test "Pay runs as it is or as an authorization named auth: followed by a capture" do
    [pay, _refund] = Payments.steps()

    assert shapes(pay) == [:parent, [Authorize, Capture]]
    assert [%StepSpec{as: :auth}, %StepSpec{as: nil}] = sequence(pay)
  end

  test "the capture entry carries the alternatives of the later function" do
    [pay, _refund] = Payments.steps()
    [_authorize, capture] = sequence(pay)

    assert shapes(capture) == [:parent, [{:parent_entry, Capture}, {:parent_entry, Capture}]]
  end

  test "Refund runs as it is or as two refunds, with when: and shared: on the split" do
    [_pay, refund] = Payments.steps()

    assert shapes(refund) == [:parent, [Refund, Refund]]

    assert [_parent, %Alternative{when: gate, shared: shared}] = refund.alternatives
    assert is_function(gate, 1)
    assert is_function(shared, 1)
  end

  test "resolving a split refund gives the same two alternatives again" do
    [_pay, refund] = Payments.steps()

    for entry <- sequence(refund) do
      resolved = StepSpec.resolve(entry)

      assert shapes(resolved) == [:parent, [Refund, Refund]]
      assert [_parent, %Alternative{when: gate, shared: shared}] = resolved.alternatives
      assert is_function(gate, 1)
      assert is_function(shared, 1)
    end
  end

  test "the retry assign is on Pay, Refund, the authorization and the capture" do
    [pay, refund] = Payments.steps()
    [authorize, capture] = sequence(pay)

    for spec <- [pay, refund, authorize, capture], do: assert(retry?(spec))
  end

  test "the retry assign is on the refunds that resolving a split creates" do
    [_pay, refund] = Payments.steps()

    for entry <- sequence(refund), created <- entry |> StepSpec.resolve() |> sequence() do
      assert retry?(entry)
      assert retry?(created)
    end
  end
end
