defmodule PropertyDamage.Next.LanesDifferenceFreshVmTest do
  # A difference of events at a lane leaf, saved as a journal binary, must
  # replay in a VM that has loaded nothing yet, and fail there at the same
  # leaf with the same reason. The two lanes refund the same payment, and
  # the service books a refund of more than is left: the second refund is
  # predicted refused and answered booked. The model and the service are in
  # the test support, so the peer VM loads them from the shared code path.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal}
  alias PropertyDamage.Next.Test.ContendRefunds.{Adapter, Model, Remote}

  @moduletag timeout: 600_000

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]
  @double %{fault: :double_refund}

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

    %{peer: peer}
  end

  defp failure(seed, shrink) do
    [
      model: Model,
      adapter: Adapter,
      config: @double,
      seed: seed,
      max_plans: 200,
      max_shrink_runs: 1_000,
      shrink: shrink
    ]
    |> Keyword.merge(@lanes)
    |> Next.run()
  end

  test "a lane difference's journal replays in a fresh VM to the same leaf and reason", %{
    peer: peer
  } do
    rows =
      for seed <- 1..3, shrink <- [false, true] do
        assert {:error, %Failure{step: {lane, _slot}} = failure} = failure(seed, shrink)
        assert lane in [1, 2]
        assert {:events_differ, _key, _predicted, _real} = failure.reason

        binary = Journal.to_binary(failure.journal)
        remote = :peer.call(peer, Remote, :replay, [binary, @double], 120_000)
        remote == {:error, failure.step, failure.reason}
      end

    same = Enum.count(rows, & &1)
    IO.puts("lane difference, fresh VM replay: same leaf and reason #{same} of #{length(rows)}")
    assert same == length(rows)
  end
end
