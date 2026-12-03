defmodule PropertyDamage.Next.FailureRaiseMessageTest do
  # A failure whose reason is `{:raise, exception}` prints the raise by its
  # message: `raised <exception module>: <message>`, not the inspected
  # struct. `failure.reason` keeps the exception struct. Every other reason
  # prints as it is inspected.
  #
  # The system raises a `KeyError`, as a lookup of a missing key does, when
  # a seeded fault is on. Each probe runs a saved list of seeds and prints
  # its counts.
  use ExUnit.Case, async: false

  Code.require_file("failure_names_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.FailureNames.{FaultAdapter, PayModel, Text}

  @moduletag timeout: 900_000

  @seeds Enum.to_list(1..20)
  @message "raised KeyError: key :id not found in: %{}"

  defp pay(seed, fault, opts \\ []) do
    [
      model: PayModel,
      adapter: FaultAdapter,
      config: %{fault: fault},
      seed: seed,
      max_steps: 12,
      max_plans: 1
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp first_line(failure), do: failure |> Failure.format() |> Text.lines() |> hd()

  # A message that spans lines prints on one line: each line trimmed, empty
  # lines dropped, the rest joined by a space.
  defp one_line(message) do
    message
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  describe "a raise inside the system under test" do
    test "fails the run, is shrunk, and keeps the exception struct as the reason" do
      failures =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:raise, %KeyError{key: :id}}} = failure} =
                   pay(seed, :missing_key)

          failure
        end

      shrunk = Enum.count(failures, &(&1.shrink_runs > 0))
      ended = Enum.count(failures, &(&1.shrink_ended != nil))

      IO.puts(
        "raise, shrink: failed #{length(failures)} of #{length(@seeds)}; shrink_runs above 0 " <>
          "#{shrunk}; shrink_ended set #{ended}"
      )

      assert length(failures) == length(@seeds)
      assert shrunk == length(failures)
    end

    test "the first line ends with `raised KeyError: ` and the message, with no struct" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:raise, exception}} = failure} =
                   pay(seed, :missing_key)

          {exception, failure.step, first_line(failure)}
        end

      expected =
        Enum.count(rows, fn {exception, step, line} ->
          line ==
            "Failed at step #{inspect(step)} (Refund): raised #{inspect(exception.__struct__)}: " <>
              one_line(Exception.message(exception))
        end)

      literal =
        Enum.count(rows, fn {_exception, _step, line} -> String.ends_with?(line, @message) end)

      bare = Enum.count(rows, fn {_exception, _step, line} -> not (line =~ "%KeyError{") end)

      IO.puts(
        "raise, first line: as `raised <module>: <message>` #{expected} of #{length(rows)}; " <>
          "ending with the pinned text #{literal} of #{length(rows)}; without a struct " <>
          "#{bare} of #{length(rows)}"
      )

      assert expected == length(rows)
      assert literal == length(rows)
      assert bare == length(rows)
    end

    test "the whole text holds no inspected exception struct" do
      texts =
        for seed <- @seeds do
          assert {:error, %Failure{} = failure} = pay(seed, :missing_key)
          Failure.format(failure)
        end

      inspected = Enum.count(texts, &(&1 =~ "%KeyError{"))
      IO.puts("raise, text: texts holding an inspected struct #{inspected} of #{length(texts)}")
      assert inspected == 0
    end

    test "a raise at a leaf is printed by its message after the leaf's name" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:raise, %KeyError{}}} = failure} =
                   pay(seed, :missing_key_capture, shrink: false)

          first_line(failure) ==
            "Failed at leaf #{inspect({failure.step, 1})} of step #{inspect(failure.step)} " <>
              "(Capture): #{@message}"
        end

      IO.puts("raise, leaf: first line as expected #{Enum.count(rows, & &1)} of #{length(rows)}")
      assert Enum.all?(rows)
    end

    test "control: the system without the fault fails no plan" do
      failed = for seed <- @seeds, match?({:error, _}, pay(seed, nil)), do: seed
      IO.puts("raise, correct system: failed #{length(failed)} of #{length(@seeds)}")
      assert failed == []
    end
  end

  describe "a reason that is not a raise" do
    test "prints as it is inspected" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:adapter_error, :refund_declined} = reason} = failure} =
                   pay(seed, :declined_refund, shrink: false)

          first_line(failure) ==
            "Failed at step #{inspect(failure.step)} (Refund): #{inspect(reason)}"
        end

      IO.puts(
        "raise, other reason: first line as inspected #{Enum.count(rows, & &1)} of #{length(rows)}"
      )

      assert Enum.all?(rows)
    end
  end
end
