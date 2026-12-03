defmodule PropertyDamage.Next.Runtime do
  @moduledoc """
  The runtime: the second argument of the adapter's `setup/2`. The
  adapter keeps it so that it can call `ack/2`, which tells
  PropertyDamage that the adapter acted on an assign.

      def setup(_config, runtime) do
        {:ok, wallet} = Wallet.Service.start()
        {:ok, %{wallet: wallet, runtime: runtime}}
      end

      def execute(%Wallet.Withdraw{amount: amount}, assigns, context) do
        if assigns[:peek], do: Runtime.ack(context.runtime, :peek)
        ...
      end

  The adapter uses PropertyDamage's services through the runtime; its
  contents belong to PropertyDamage and may change, so the adapter never
  reads its fields.
  """

  alias PropertyDamage.Next.{
    AcknowledgedIgnoredAssignError,
    AcknowledgedUnsetAssignError,
    AcknowledgedWithoutRuntimeError,
    AssignCounts
  }

  defstruct []

  @opaque t :: %__MODULE__{}

  @running_key {__MODULE__, :running_step}

  @doc """
  Acknowledges that the adapter acted on the assign `key` of the command
  it is executing, and returns `:ok`. The run report counts these calls,
  so that a run can catch an assign the model draws and the adapter
  silently ignores.

      if assigns[:retry], do: Runtime.ack(context.runtime, :retry)

  A step spec sets an assign beside a command for a port to act on, and
  an adapter calls this wherever it takes an assign into account;
  PropertyDamage counts the calls per command module and key. `runtime`
  is the runtime `setup/2` received. The command is the one `execute/3`
  is running: for a step with alternatives, a leaf, and the assigns are
  the leaf's merged ones (see `PropertyDamage.Next.Step`).

  PropertyDamage finds the running command from the process that called
  `execute/3`, or from a process that lists it in `$callers`, as a `Task`
  started there does. PropertyDamage makes the command running around
  every call it makes into the adapter for it, `execute/3` and each
  continuation, so while two leaves
  of a plan with lanes are open at once, an acknowledgment counts for the
  leaf whose part made it. A process the adapter starts during one part of
  a leaf, such as a `Task`, must acknowledge before that part returns or
  yields: afterwards the running leaf may be another. The call raises:

    * `ArgumentError` outside a call into the adapter
    * `PropertyDamage.Next.AcknowledgedUnsetAssignError` when the command
      did not set `key`: the key is absent, `nil` or `false`
    * `PropertyDamage.Next.AcknowledgedIgnoredAssignError` when the target
      lists `key` in `ignored_assigns:`
    * `PropertyDamage.Next.AcknowledgedWithoutRuntimeError` when the first
      argument is not the runtime

  [Run report](next_run_report.md#assigns) shows the counts this call
  feeds.
  """
  @spec ack(t(), atom()) :: :ok
  def ack(%__MODULE__{}, key) when is_atom(key), do: do_ack(key)

  def ack(value, key) when not is_struct(value, __MODULE__),
    do: raise(AcknowledgedWithoutRuntimeError, value: value, key: key)

  defp do_ack(key) do
    case find_running() do
      nil ->
        raise ArgumentError,
              "Runtime.ack/2 was called outside a step: acknowledge an assign " <>
                "from the adapter's execute/3, or from a process it started with a Task"

      %{ignored: ignored, target: target} = running ->
        cond do
          key in ignored ->
            raise AcknowledgedIgnoredAssignError, key: key, target: target

          key not in running.set ->
            raise AcknowledgedUnsetAssignError, key: key, assigns: running.set

          true ->
            if running.counts,
              do: AssignCounts.record_acknowledged(running.counts, target, running.command, key)

            :ok
        end
    end
  end

  @doc false
  # Makes `running` the running step of the calling process for the length
  # of `fun`. A running step is `%{target:, command:, set:, ignored:,
  # counts:}`.
  def with_step(running, fun) do
    Process.put(@running_key, running)

    try do
      fun.()
    after
      Process.delete(@running_key)
    end
  end

  defp find_running do
    [self() | Process.get(:"$callers", [])]
    |> Enum.find_value(fn
      pid when pid == self() -> Process.get(@running_key)
      pid when is_pid(pid) and node(pid) == node() -> running_of(pid)
      _ -> nil
    end)
  end

  defp running_of(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dictionary} ->
        case List.keyfind(dictionary, @running_key, 0) do
          {_, running} -> running
          nil -> nil
        end

      nil ->
        nil
    end
  end
end
