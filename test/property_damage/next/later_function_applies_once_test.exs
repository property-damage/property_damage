defmodule PropertyDamage.Next.LaterFunctionAppliesOnceTest do
  # A function given to a later rewrite/2 applies exactly once to every spec
  # of an expanded step: the step itself, every entry and every parent()
  # entry copy, at every level that resolving the step creates. Generation
  # resolves an expanded step one level at a time, so the tests resolve the
  # tree the same way, a few levels deep, and count the function in each
  # spec's history.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1, recurse: 1]

  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.StepSpec.Alternative

  defmodule Capture do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Authorize do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Functions do
    @moduledoc false
    import PropertyDamage.Next.StepSpec, only: [parent: 0]

    alias PropertyDamage.Next.Gen
    alias PropertyDamage.Next.LaterFunctionAppliesOnceTest.{Authorize, Capture}
    alias PropertyDamage.Next.StepSpec

    # A capture is sent once or twice.
    def twice(%StepSpec{command: Capture}), do: [parent(), [parent(), parent()]]
    def twice(spec), do: spec

    # A capture runs as it is, or after an authorization.
    def authorize_first(%StepSpec{command: Capture}),
      do: [parent(), [{Authorize, []}, parent()]]

    def authorize_first(spec), do: spec

    # Changes every spec it is given, and expands none.
    def tag(spec), do: StepSpec.merge(spec, assigns: %{tag: Gen.member_of([:a, :b])})
  end

  @levels 4

  @firsts [
    {"recurse", quote(do: recurse(&Functions.twice/1))},
    {"once", quote(do: once(&Functions.twice/1))}
  ]

  @middles [
    {"no middle function", nil},
    {"a middle function under once/1", quote(do: once(&Functions.authorize_first/1))},
    {"a middle function under recurse/1", quote(do: recurse(&Functions.authorize_first/1))}
  ]

  defp entries(%StepSpec{alternatives: alternatives}) do
    for %Alternative{entries: [_ | _] = entries} <- alternatives, entry <- entries, do: entry
  end

  # Every spec of the tree under `spec`, each resolved, down to `levels`
  # levels below it, the way generation reaches them.
  defp resolved_tree(spec, 0), do: [StepSpec.resolve(spec)]

  defp resolved_tree(spec, levels) do
    resolved = StepSpec.resolve(spec)
    [resolved | Enum.flat_map(entries(resolved), &resolved_tree(&1, levels - 1))]
  end

  defp times_applied(%StepSpec{history: history}, fun),
    do: Enum.count(history, fn {applied, _outcome} -> applied == fun end)

  defp shape(%StepSpec{} = spec, fun),
    do: {inspect(spec.command), spec.parent_entry, times_applied(spec, fun)}

  for {first_name, first} <- @firsts, {middle_name, middle} <- @middles do
    test "after #{first_name} of a function that sends a capture twice and #{middle_name}, " <>
           "a later function applies once to the step and to every spec below it" do
      tag = &Functions.tag/1

      earlier = unquote(Enum.reject([first, middle], &is_nil/1))

      [step] =
        earlier |> Enum.reduce([Capture], &StepSpec.rewrite(&2, &1)) |> StepSpec.rewrite(tag)

      tree = resolved_tree(step, @levels)

      assert length(tree) > 1
      assert Enum.any?(tree, & &1.parent_entry)

      wrong = Enum.reject(tree, &(times_applied(&1, tag) == 1))

      assert wrong == [],
             "the later function was not applied exactly once to " <>
               "#{length(wrong)} of #{length(tree)} specs: " <>
               inspect(Enum.map(tree, &shape(&1, tag)), limit: :infinity)
    end
  end

  test "the step itself records the later function once when its parent() moved a level down" do
    tag = &Functions.tag/1

    [step] =
      [Capture]
      |> StepSpec.rewrite(once(&Functions.twice/1))
      |> StepSpec.rewrite(once(&Functions.authorize_first/1))
      |> StepSpec.rewrite(tag)

    refute Enum.any?(step.alternatives, &(&1.entries == :parent))
    assert times_applied(step, tag) == 1
  end
end
