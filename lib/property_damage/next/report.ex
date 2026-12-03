defmodule PropertyDamage.Next.Report do
  @moduledoc """
  The run report: what one run of `PropertyDamage.Next.run/1` saw, in one
  place, so that a reader can tell whether the run tested what the model
  meant it to test.

      report =
        case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1) do
          {:ok, report} -> report
          {:error, failure} -> failure.report
        end

      IO.puts(PropertyDamage.Next.Report.format(report))

  `run/1` returns it as `{:ok, report}` after a passing run and inside
  the failure of a failing one (`PropertyDamage.Next.Failure`), so a
  reader finds the same facts in both cases. [Run report](next_run_report.md)
  walks through every section. A report is a plain struct with these
  fields:

    * `plans` - the number of plans the search executed
    * `withdrawn` - the slots withdrawn while building the plans, each as
      `%{key: key, command: module}`. For a failing run it is the failure's
      own list. For a passing run it holds the slots of the plans built
      again while they ran, after a leaf's real events matched a listed
      outcome of the simulator that the plan did not assume (see
      [Run report](next_run_report.md#withdrawn)); it is empty when the
      simulator lists no outcomes
    * `kept` - the sites where PropertyDamage's engine drew a dependent
      StreamData generator it cannot fit (see `PropertyDamage.Next.Plan`)
    * `layers` - one `%{layer: name, specs_changed: n}` per function
      applied to the model's specs by `PropertyDamage.Next.StepSpec.rewrite/2`,
      in application order. A layer that matched nothing shows
      `specs_changed: 0`, which is how a misspelled layer shows up. The
      name is `"Mod.fun/arity"` for a captured function
    * `never_drawn` - one `%{spec: id, command: module, reason: reason}` for
      each spec no step of the search plans came from. The reason is
      `:never_eligible` when the spec's `when:` was false at every slot the
      search evaluated, and `:never_chosen` when it held at some slot but
      the draw never picked the spec
    * `assigns` - `%{target => rows}`, where the target is the adapter module
      and each row is `%{command: module, key: atom, set: n, acknowledged: n}`:
      how many executed leaves of the search plans set the assign, and how
      many times the adapter acknowledged it. A step without alternatives
      counts as one leaf. Only keys some leaf set have a row. The plans the
      shrink executes are not counted. The map is keyed by target, and a
      run has one target
    * `outcomes` - one `%{command: module, outcome: index, events: [module],
      count: n}` for each outcome listed with `PropertyDamage.Next.outcomes/1`
      at some compared leaf of the search plans, sorted by command, then by
      index. `outcome` counts from 1 in the listed order, `events` are the
      modules of that outcome's events as listed, and `count` is how many
      compared leaves of the search plans answered real events that matched
      it; it may be 0. A leaf whose real events matched no listed outcome
      counts nowhere. The plans the shrink executes are not counted. A model
      whose simulator lists no outcomes has `[]`
    * `skipped` - one `%{command: module, count: n}` per command, sorted by
      command: how many lane leaves of the search plans were skipped because
      their command or assigns named a value their own lane did not create
      (see `PropertyDamage.Next.plan/3`). A skipped leaf is not sent and not
      compared. The plans the shrink executes are not counted. A run without
      such a leaf has `[]`

  The counts exist to catch an assign that no port acts on: a fault the model
  draws and the adapter silently ignores, such as a misspelled clause. See
  `PropertyDamage.Next.Runtime.ack/2`.

  `format/1` renders a report as text.
  """

  alias PropertyDamage.Next.StepSpec

  defstruct plans: 0,
            withdrawn: [],
            kept: [],
            layers: [],
            never_drawn: [],
            assigns: %{},
            outcomes: [],
            skipped: []

  @type layer :: %{layer: String.t(), specs_changed: non_neg_integer()}
  @type never_drawn :: %{
          spec: pos_integer(),
          command: module(),
          reason: :never_eligible | :never_chosen
        }
  @type assign_row :: %{
          command: module(),
          key: atom(),
          set: non_neg_integer(),
          acknowledged: non_neg_integer()
        }

  @type outcome_row :: %{
          command: module(),
          outcome: pos_integer(),
          events: [module()],
          count: non_neg_integer()
        }

  @type skipped_row :: %{command: module(), count: pos_integer()}

  @type t :: %__MODULE__{
          plans: non_neg_integer(),
          withdrawn: [%{key: term(), command: module()}],
          kept: [map()],
          layers: [layer()],
          never_drawn: [never_drawn()],
          assigns: %{module() => [assign_row()]},
          outcomes: [outcome_row()],
          skipped: [skipped_row()]
        }

  @doc false
  # The layers `specs` went through, from the `history` each spec records:
  # the layer at each position of the history, with the number of specs
  # that layer changed.
  @spec layers([StepSpec.t()]) :: [layer()]
  def layers(specs) do
    histories = Enum.map(specs, & &1.history)
    longest = Enum.max_by(histories, &length/1, fn -> [] end)

    longest
    |> Enum.with_index()
    |> Enum.map(fn {{fun, _mark}, index} ->
      changed =
        Enum.count(histories, fn history ->
          match?({_fun, :changed}, Enum.at(history, index))
        end)

      %{layer: layer_name(fun), specs_changed: changed}
    end)
  end

  defp layer_name(fun) do
    info = Function.info(fun)
    name = Atom.to_string(info[:name])

    if String.starts_with?(name, "-") do
      "anonymous function in #{inspect(info[:module])} (#{name}/#{info[:arity]})"
    else
      "#{inspect(info[:module])}.#{name}/#{info[:arity]}"
    end
  end

  @doc """
  Renders `report` as text, the same lines for the same report, so that
  a run's report can be printed or compared in a test.

      IO.puts(PropertyDamage.Next.Report.format(report))

  A passing run of a model without alternatives or assigns prints:

      Run report
      plans: 100

      Layers
        none

      Withdrawn
        none

      Kept
        none

      Never drawn
        none

      Assigns
        every assign a port acts on must be acknowledged by that port at least once
        target Wallet.Adapter

      Outcomes
        none

      Skipped lane commands
        none

  The text opens with `Run report` and a line `plans: <n>`. Then it has
  one section per field, each with its header on a line of its own:
  `Layers`, `Withdrawn`, `Kept`, `Never drawn`, `Assigns`, `Outcomes` and
  `Skipped lane commands`. A layer line reads
  `<layer>: specs changed: <n>`, a withdrawn line
  `<command> at step <key>`, a kept line `<site> <command> <key>`, and a
  never-drawn line `<command> (spec <id>): never eligible` or
  `never chosen`. The `Assigns` section always opens with the line
  `every assign a port acts on must be acknowledged by that port at least
  once`, then has a line `target <adapter>` per target, each followed by
  one indented line per assign,
  `<command> <key>: set <n>, acknowledged <n>`. The outcomes section has
  a line `<command>` per command, then one indented line per listed
  outcome, `outcome <index> [<event>, ...]: matched <n>`. A skipped line
  reads `<command>: skipped <n>`. Any other empty section reads `none`,
  and so does `Assigns` when its map holds no target.

  [Run report](next_run_report.md) explains each section.
  """
  @spec format(t()) :: String.t()
  def format(%__MODULE__{} = report) do
    [
      ["Run report", "plans: #{report.plans}"],
      section("Layers", Enum.map(report.layers, &layer_line/1)),
      section("Withdrawn", Enum.map(report.withdrawn, &withdrawn_line/1)),
      section("Kept", Enum.map(report.kept, &kept_line/1)),
      section("Never drawn", Enum.map(report.never_drawn, &never_drawn_line/1)),
      assigns_section(report.assigns),
      section("Outcomes", outcome_lines(report.outcomes)),
      section("Skipped lane commands", Enum.map(report.skipped, &skipped_line/1))
    ]
    |> Enum.map_join("\n\n", &Enum.join(&1, "\n"))
    |> Kernel.<>("\n")
  end

  defp section(header, []), do: [header, "  none"]
  defp section(header, lines), do: [header | Enum.map(lines, &("  " <> &1))]

  defp layer_line(%{layer: layer, specs_changed: n}), do: "#{layer}: specs changed: #{n}"

  defp withdrawn_line(%{key: key, command: command}),
    do: "#{inspect(command)} at step #{inspect(key)}"

  defp kept_line(%{site: site, command: command, key: key}),
    do: "#{site} #{inspect(command)} #{key}"

  defp never_drawn_line(%{spec: id, command: command, reason: reason}),
    do: "#{inspect(command)} (spec #{id}): #{reason_text(reason)}"

  defp reason_text(:never_eligible), do: "never eligible"
  defp reason_text(:never_chosen), do: "never chosen"

  defp assigns_section(assigns) do
    header = [
      "Assigns",
      "  every assign a port acts on must be acknowledged by that port at least once"
    ]

    rows =
      assigns
      |> Enum.sort_by(fn {target, _rows} -> inspect(target) end)
      |> Enum.flat_map(fn {target, rows} ->
        ["  target #{inspect(target)}" | Enum.map(rows, &("    " <> assign_line(&1)))]
      end)

    case rows do
      [] -> header ++ ["  none"]
      rows -> header ++ rows
    end
  end

  defp assign_line(%{command: command, key: key, set: set, acknowledged: acknowledged}),
    do: "#{inspect(command)} #{key}: set #{set}, acknowledged #{acknowledged}"

  defp outcome_lines(rows) do
    rows
    |> Enum.chunk_by(& &1.command)
    |> Enum.flat_map(fn [%{command: command} | _] = command_rows ->
      [inspect(command) | Enum.map(command_rows, &("  " <> outcome_line(&1)))]
    end)
  end

  defp skipped_line(%{command: command, count: count}),
    do: "#{inspect(command)}: skipped #{count}"

  defp outcome_line(%{outcome: outcome, events: events, count: count}),
    do: "outcome #{outcome} [#{Enum.map_join(events, ", ", &inspect/1)}]: matched #{count}"
end
