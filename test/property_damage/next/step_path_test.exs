defmodule PropertyDamage.Next.StepPathTest do
  # The step's `path` field and the journal's `{step, :path}` and
  # `{step, :path, name}` entries stay part of the formats, though
  # generation writes none. A step holds a path when one is set, and a
  # journal with such entries saves and loads in this VM and in a fresh one.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.{Generation, Journal, Step}

  @moduletag timeout: 120_000

  defmodule Refund do
    @moduledoc false
    defstruct [:amount]
  end

  defp journal do
    %Journal{
      seed: 7,
      max_steps: 2,
      entries: %{
        {{0, 1}, :pick} => {:member, 1, 1},
        {{0, 1}, :path} => {:member, 1, 1},
        {{0, 1}, :path, :first} => {:integer, 3, 1..9},
        {{0, 2}, :path} => {:member, 0, 0}
      },
      fingerprint: nil
    }
  end

  describe "the step" do
    test "has a path that defaults to nil" do
      step = %Step{key: {0, 1}, spec_id: 1, command: %Refund{amount: 2}}

      assert Map.has_key?(step, :path)
      assert step.path == nil
    end

    test "keeps the path it is built with" do
      commands = [%Refund{amount: 1}, %Refund{amount: 1}]
      step = %Step{key: {0, 1}, spec_id: 1, command: %Refund{amount: 2}, path: {1, commands}}

      assert step.path == {1, commands}
    end
  end

  describe "a journal with path entries" do
    test "saves and loads equal to the original in this VM" do
      original = journal()

      assert original |> Journal.to_binary() |> Journal.from_binary() == original
    end

    test "loads equal to the original in a fresh VM that has loaded only the journal's own modules" do
      paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
      {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: paths})
      original = journal()

      try do
        refute :peer.call(peer, :code, :is_loaded, [Generation])

        assert :peer.call(peer, Journal, :from_binary, [Journal.to_binary(original)], 60_000) ==
                 original
      after
        :peer.stop(peer)
      end
    end
  end
end
