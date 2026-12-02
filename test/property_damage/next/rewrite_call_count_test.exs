defmodule PropertyDamage.Next.RewriteCallCountTest do
  # How often rewrite/2 calls the function it is given, per spec the
  # function receives. A side effect of the function repeats exactly as
  # often, so the counts are part of the contract.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1, recurse: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.StepSpec.Alternative

  defmodule Pay do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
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

  # `body` wrapped so that each call reports the command of the spec it
  # received to the test process.
  defp counted(body) do
    test = self()

    fn spec ->
      send(test, {:called, spec.command})
      body.(spec)
    end
  end

  # The calls reported so far, as a map from command to count.
  defp calls(counts \\ %{}) do
    receive do
      {:called, command} -> calls(Map.update(counts, command, 1, &(&1 + 1)))
    after
      0 -> counts
    end
  end

  defp shapes(%StepSpec{alternatives: alternatives}) do
    Enum.map(alternatives, fn
      %Alternative{entries: :parent} -> :parent
      %Alternative{entries: entries} -> Enum.map(entries, & &1.command)
    end)
  end

  defp entries(%StepSpec{alternatives: alternatives}),
    do: for(%Alternative{entries: [_ | _] = entries} <- alternatives, e <- entries, do: e)

  describe "a function that expands a spec into sequences of three entries in all" do
    defp pay_in_parts do
      counted(fn
        %StepSpec{command: Pay} -> [parent(), [{Authorize, []}, {Capture, []}], [{Refund, []}]]
        spec -> spec
      end)
    end

    test "bare, is called on the spec and once more on each entry it returned" do
      [pay] = StepSpec.rewrite([Pay], pay_in_parts())

      assert shapes(pay) == [:parent, [Authorize, Capture], [Refund]]
      assert calls() == %{Pay => 1, Authorize => 1, Capture => 1, Refund => 1}
    end

    test "under once/1, is called on the spec only" do
      [_pay] = StepSpec.rewrite([Pay], once(pay_in_parts()))
      assert calls() == %{Pay => 1}
    end

    test "under recurse/1, is called on the spec only until an entry is resolved" do
      [pay] = StepSpec.rewrite([Pay], recurse(pay_in_parts()))
      assert calls() == %{Pay => 1}

      Enum.each(entries(pay), &StepSpec.resolve/1)
      assert calls() == %{Authorize => 1, Capture => 1, Refund => 1}
    end
  end

  describe "a later function on a spec whose alternatives hold no parent()" do
    # Pay always runs as an authorization and a capture, never as it is.
    defp split_pay do
      once(fn
        %StepSpec{command: Pay} -> [[{Authorize, []}, {Capture, []}]]
        spec -> spec
      end)
    end

    # Expands Pay and Capture alike: each may be followed by a refund.
    defp then_refund do
      counted(fn
        %StepSpec{command: command} when command in [Pay, Capture] ->
          [parent(), [{Refund, []}]]

        spec ->
          spec
      end)
    end

    test "under once/1, is called once on that spec and once on each of its leaves" do
      [pay] = [Pay] |> StepSpec.rewrite(split_pay()) |> StepSpec.rewrite(once(then_refund()))

      assert calls() == %{Pay => 1, Authorize => 1, Capture => 1}

      # The list it returned for Pay expands nothing, since Pay never runs as
      # it is; the one for Capture does.
      assert shapes(pay) == [[Authorize, Capture]]
      [authorize, capture] = entries(pay)
      assert shapes(authorize) == []
      assert shapes(capture) == [:parent, [Refund]]
    end

    test "bare, is also called once on each entry it returned for a leaf" do
      [_pay] = [Pay] |> StepSpec.rewrite(split_pay()) |> StepSpec.rewrite(then_refund())

      assert calls() == %{Pay => 1, Authorize => 1, Capture => 1, Refund => 1}
    end
  end
end
