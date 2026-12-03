defmodule PropertyDamage.Next.CheckLifecycleFreshVmTest do
  # The journal of a startup or teardown failure, saved as a binary, must
  # replay in a VM that has loaded nothing yet, and fail there at the same
  # step with the same reason. The peer VM shares this VM's code paths, then
  # loads the wallet fixtures (`check_forms_fixtures.exs`) itself.
  use ExUnit.Case, async: false

  Code.require_file("check_forms_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal}
  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Fixtures, as: F

  @moduletag timeout: 300_000

  @seeds [1, 2, 3, 4, 5]
  @fixtures Path.expand("check_forms_fixtures.exs", __DIR__)

  setup do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: paths})

    on_exit(fn ->
      try do
        :peer.stop(peer)
      catch
        :exit, _ -> :ok
      end
    end)

    T.start_log()
    %{peer: peer}
  end

  # The code server that `Code.require_file/1` asks belongs to the elixir
  # application, which a bare peer has not started.
  defp load_fixtures(peer) do
    {:ok, _started} = :peer.call(peer, :application, :ensure_all_started, [:elixir], 60_000)
    :peer.call(peer, Code, :require_file, [@fixtures], 120_000)
  end

  defp replay_in(peer, model, binary, overrides) do
    opts = [model: model, adapter: T.Adapter, config: T.config(overrides), max_steps: 8]
    :peer.call(peer, Next, :replay, [binary, opts], 120_000)
  end

  defp saved(model, seed, overrides) do
    assert {:error, %Failure{} = failure} = T.run(model, seed, overrides)
    {failure, Journal.to_binary(failure.journal)}
  end

  test "a startup failure's journal fails at startup in a fresh VM, with the same reason", %{
    peer: peer
  } do
    saved = for seed <- @seeds, do: saved(F.StartupModel, seed, %{schema: 1})
    load_fixtures(peer)

    same =
      Enum.count(saved, fn {failure, binary} ->
        assert {:error, %Failure{} = replayed} =
                 replay_in(peer, F.StartupModel, binary, %{schema: 1})

        replayed.step == :startup and replayed.reason == failure.reason
      end)

    IO.puts("startup replay in a fresh VM: same step and reason #{same} of #{length(saved)}")
    assert same == length(saved)
  end

  test "a teardown failure's journal fails at teardown in a fresh VM, with the same reason", %{
    peer: peer
  } do
    saved = for seed <- @seeds, do: saved(F.TeardownModel, seed, %{lose: true})
    load_fixtures(peer)

    same =
      Enum.count(saved, fn {failure, binary} ->
        assert {:error, %Failure{} = replayed} =
                 replay_in(peer, F.TeardownModel, binary, %{lose: true})

        replayed.step == :teardown and replayed.reason == failure.reason
      end)

    IO.puts("teardown replay in a fresh VM: same step and reason #{same} of #{length(saved)}")
    assert same == length(saved)
  end

  test "control: the same journals replay clean in a fresh VM against a correct system", %{
    peer: peer
  } do
    saved = [
      {F.StartupModel, saved(F.StartupModel, 1, %{schema: 1})},
      {F.TeardownModel, saved(F.TeardownModel, 1, %{lose: true})}
    ]

    load_fixtures(peer)

    for {model, {_failure, binary}} <- saved do
      assert {:ok, %{plans: 1}} = replay_in(peer, model, binary, %{})
    end
  end
end
