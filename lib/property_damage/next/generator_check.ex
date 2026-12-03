defmodule PropertyDamage.Next.GeneratorCheck do
  @moduledoc false
  # The tests the values a model hands to PropertyDamage must pass.
  #
  # An assign must be a generator: StreamData's own test of a generator (a
  # %StreamData{}, an atom, or a tuple of generators), widened to PropertyDamage's
  # descriptions and delegated values, plus a mint marker.
  #
  # A value of a command's generator map, or of a shared: map, is either
  # drawn or plain. It is drawn when it is a generator, a from/2, a mint
  # marker, or a tuple whose elements are generators and atoms with at least
  # one generator among them. It is plain when it holds no generator at all,
  # and PropertyDamage uses it as it is. Anything else raises: a generator inside a map,
  # a list, a struct or a tuple that also holds a plain value, which PropertyDamage
  # would never draw, a range and a function.

  alias PropertyDamage.Mint
  alias PropertyDamage.Next.{From, Gen}

  @doc "Whether `value` is a generator or a mint marker."
  def accepted?(%Mint{}), do: true
  def accepted?(value), do: generator?(value)

  @doc "Whether `value` is a generator."
  def generator?(%StreamData{}), do: true
  def generator?(%Gen{}), do: true
  def generator?(atom) when is_atom(atom), do: true

  def generator?(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.all?(&generator?/1)

  def generator?(_other), do: false

  @doc "Raises `ArgumentError` for a value that is not accepted, saying where it was found."
  def refuse!(value, where) do
    raise ArgumentError,
          "#{where}: expected a generator, got: #{inspect(value)}. " <>
            "Wrap a constant in constant/1. A value computed from the drawn command is " <>
            "an assigns: function, and a field computed from other fields is from/2."
  end

  @doc """
  Whether PropertyDamage draws `value`, a value of a generator map or a shared: map, or
  uses it as it is: `:draw` or `:plain`. Raises `ArgumentError` for any
  other value, saying where it was found.
  """
  @spec classify!(term(), String.t()) :: :draw | :plain
  def classify!(%From{}, _where), do: :draw
  def classify!(%Mint{}, _where), do: :draw

  def classify!(value, where) do
    if drawn?(value) do
      :draw
    else
      plain!(value, where)
      :plain
    end
  end

  # A generator, or a tuple of generators and atoms that holds a generator.
  defp drawn?(%StreamData{}), do: true
  defp drawn?(%Gen{}), do: true

  defp drawn?(tuple) when is_tuple(tuple) do
    elements = Tuple.to_list(tuple)
    Enum.all?(elements, &(is_atom(&1) or drawn?(&1))) and Enum.any?(elements, &drawn?/1)
  end

  defp drawn?(_other), do: false

  defp plain!(value, where) do
    case refusal(value) do
      nil -> :ok
      reason -> raise ArgumentError, "#{where}: #{reason}, got: #{inspect(value)}"
    end
  end

  defp refusal(%Range{}),
    do:
      "a range is not a generator; write integer(range) to draw from it, " <>
        "or constant(range) for the range itself"

  defp refusal(fun) when is_function(fun), do: "a function is not a value a command can hold"

  defp refusal(%generator{}) when generator in [StreamData, Gen, From, Mint],
    do:
      "a generator inside a map, a list, a struct or a tuple that holds a plain value " <>
        "is never drawn; draw the whole value with one generator"

  defp refusal(%_{} = struct), do: struct |> Map.from_struct() |> Map.values() |> first_refusal()
  defp refusal(%{} = map), do: first_refusal(Map.keys(map) ++ Map.values(map))
  defp refusal(list) when is_list(list), do: list |> elements() |> first_refusal()
  defp refusal(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> first_refusal()
  defp refusal(_other), do: nil

  defp first_refusal(values), do: Enum.find_value(values, &refusal/1)

  # The elements of a list, its tail included when it is improper.
  defp elements([head | tail]), do: [head | elements(tail)]
  defp elements([]), do: []
  defp elements(tail), do: [tail]
end
