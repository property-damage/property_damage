defmodule PropertyDamage.Next.Skip do
  @moduledoc false
  # The rule that skips a lane leaf whose command or assigns name a value
  # its lane did not create. Each lane's commands are drawn from that lane's
  # own predicted state, so a later leaf of a lane can name a value that an
  # earlier leaf of the same lane creates only when the other lane does not
  # run first: a refund id, say, where the other lane's refund leaves too
  # little and the system refuses the refund without creating an id. Such a
  # leaf cannot be sent, so it is skipped: not sent, not compared, and it
  # predicts nothing. A leaf that names a value of a skipped leaf is skipped
  # by the same rule, since the skipped leaf holds no value.
  #
  # Generation and execution decide with the one function `skipped?/2`.
  # Generation asks it with `predicted?/2` on the events it predicted in run
  # order; execution asks it the same way while the run follows that order,
  # and with the real events otherwise.

  alias PropertyDamage.Next.Placeholder

  @doc """
  Whether `leaf` is skipped: its command or assigns hold a placeholder of a
  lane leaf for which `held?` answers false. Placeholders of prefix leaves
  never skip a leaf.
  """
  @spec skipped?(%{command: struct(), assigns: map()}, (Placeholder.t() -> boolean())) ::
          boolean()
  def skipped?(%{command: command, assigns: assigns}, held?) do
    [command, assigns]
    |> placeholders([])
    |> Enum.any?(&(lane(&1.step) in [1, 2] and not held?.(&1)))
  end

  @doc """
  Whether the events `predicted` holds for the placeholder's leaf hold the
  placeholder at its place: the event at its index, and the field at its
  path, is that placeholder.
  """
  @spec predicted?(%{term() => [struct()]}, Placeholder.t()) :: boolean()
  def predicted?(
        predicted,
        %Placeholder{step: step, event_index: index, path: path} = placeholder
      ) do
    with {:ok, events} <- Map.fetch(predicted, step),
         {:ok, event} <- Enum.fetch(events, index) do
      dig(event, path) == {:ok, placeholder}
    else
      _missing -> false
    end
  end

  @doc "The lane of a leaf key: 0 for the prefix, 1 or 2 inside the lanes."
  @spec lane(term()) :: non_neg_integer()
  def lane({node, _position}) when is_tuple(node), do: lane(node)
  def lane({lane, _slot}), do: lane

  defp placeholders(%Placeholder{} = placeholder, acc), do: [placeholder | acc]

  defp placeholders(%_{} = struct, acc),
    do: struct |> Map.from_struct() |> placeholders(acc)

  defp placeholders(%{} = map, acc),
    do:
      Enum.reduce(map, acc, fn {key, value}, acc ->
        placeholders(value, placeholders(key, acc))
      end)

  defp placeholders(list, acc) when is_list(list), do: Enum.reduce(list, acc, &placeholders/2)

  defp placeholders(tuple, acc) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> placeholders(acc)

  defp placeholders(_other, acc), do: acc

  defp dig(value, []), do: {:ok, value}

  defp dig(%{} = map, [field | rest]) do
    with {:ok, inner} <- Map.fetch(map, field), do: dig(inner, rest)
  end

  defp dig(list, [position | rest]) when is_list(list) and is_integer(position) do
    with {:ok, inner} <- Enum.fetch(list, position), do: dig(inner, rest)
  end

  defp dig(_value, _path), do: :error
end
