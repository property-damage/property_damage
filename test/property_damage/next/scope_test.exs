defmodule PropertyDamage.Next.ScopeTest do
  # The one argument every when:, fields: and shared: function receives: a
  # public struct with four fields, read by pattern or by field, and the two
  # functions that read an earlier named entry's predicted event from it.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.Command
  alias PropertyDamage.Next.Test.Terms

  @scope PropertyDamage.Next.Scope

  defmodule Authorized do
    @moduledoc false
    defstruct [:authorization, :amount]
  end

  defmodule Declined do
    @moduledoc false
    defstruct [:amount]
  end

  # Builds a scope at run time, so this file compiles before the struct exists.
  defp scope(fields) do
    assert Code.ensure_loaded?(@scope), "#{inspect(@scope)} is not defined"
    struct(@scope, fields)
  end

  defp predicted(predicted), do: scope(state: %{}, parent: nil, shared: %{}, predicted: predicted)

  # Calls `Command.fun/3`, once the function exists.
  defp read(fun, args) do
    Code.ensure_loaded!(Command)
    assert function_exported?(Command, fun, 3), "Command.#{fun}/3 is not defined"
    apply(Command, fun, args)
  end

  defp event(scope, name, module), do: read(:event, [scope, name, module])
  defp event?(scope, name, module), do: read(:event?, [scope, name, module])

  defp authorized, do: %Authorized{authorization: "auth-1", amount: 7}

  describe "the Scope struct" do
    test "is a module with documentation" do
      assert Code.ensure_loaded?(@scope), "#{inspect(@scope)} is not defined"

      assert {:docs_v1, _anno, _language, _format, moduledoc, _meta, _docs} =
               Code.fetch_docs(@scope)

      assert %{} = moduledoc, "#{inspect(@scope)} has no moduledoc: #{inspect(moduledoc)}"
    end

    test "has exactly the fields state, parent, shared and predicted" do
      fields = scope([]) |> Map.from_struct() |> Map.keys() |> Enum.sort()

      assert fields == [:parent, :predicted, :shared, :state]
    end

    test "does not implement Access" do
      value = scope(state: %{payments: 1}, parent: nil, shared: %{}, predicted: %{})

      error = Terms.raised(fn -> Access.get(value, :state) end)
      assert %UndefinedFunctionError{function: :fetch} = error
    end

    test "has no accessor functions for state, parent or shared" do
      assert Code.ensure_loaded?(@scope), "#{inspect(@scope)} is not defined"

      for name <- [:state, :parent, :shared] do
        refute function_exported?(@scope, name, 1), "#{inspect(@scope)}.#{name}/1 is defined"
      end
    end

    test "matches a map pattern on its fields" do
      value = scope(state: %{payments: 1}, parent: :pay, shared: %{tip: 4}, predicted: %{})

      assert %{state: state, parent: parent, shared: shared} = value
      assert {state, parent, shared} == {%{payments: 1}, :pay, %{tip: 4}}
    end
  end

  describe "event/3" do
    test "returns the one event of the module that the named entry predicted" do
      value = predicted(%{auth: [%Declined{amount: 1}, authorized()]})

      assert event(value, :auth, Authorized) == authorized()
    end

    test "raises, naming the module, when the named entry predicted none" do
      value = predicted(%{auth: [%Declined{amount: 1}]})

      error = Terms.raised(fn -> event(value, :auth, Authorized) end)
      assert %ArgumentError{} = error
      assert Exception.message(error) =~ inspect(Authorized)
    end

    test "raises, naming the module, when the named entry predicted several" do
      value = predicted(%{auth: [authorized(), authorized()]})

      error = Terms.raised(fn -> event(value, :auth, Authorized) end)
      assert %ArgumentError{} = error
      assert Exception.message(error) =~ inspect(Authorized)
    end

    test "raises, naming the name, when no earlier entry has that name" do
      value = predicted(%{auth: [authorized()]})

      for name <- [:capture, {:refund, 2}, "alice"] do
        error = Terms.raised(fn -> event(value, name, Authorized) end)
        assert %ArgumentError{} = error
        assert Exception.message(error) =~ inspect(name)
      end
    end

    test "event/2 no longer exists" do
      Code.ensure_loaded!(Command)
      refute function_exported?(Command, :event, 2)
    end
  end

  describe "event?/3" do
    test "is true when the named entry predicted exactly one event of the module" do
      value = predicted(%{auth: [%Declined{amount: 1}, authorized()]})

      assert event?(value, :auth, Authorized) == true
    end

    test "is false for none, several, or an unknown name, and raises for none of them" do
      value =
        predicted(%{
          declined: [%Declined{amount: 1}],
          empty: [],
          twice: [authorized(), authorized()]
        })

      for name <- [:declined, :empty, :twice, :unknown, {:refund, 2}] do
        assert event?(value, name, Authorized) == false, "event?/3 for #{inspect(name)}"
      end
    end
  end
end
