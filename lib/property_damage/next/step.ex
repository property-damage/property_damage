defmodule PropertyDamage.Next.Step do
  @moduledoc """
  One drawn step of a plan: the command and the assigns for the ports.

  `key` is the step's `{lane, slot}`, and `spec_id` the id of the spec it
  was drawn from. A step of a plan with one lane, or of the prefix of a
  plan with two lanes, has key `{0, slot}`; a step in a lane has key
  `{1, slot}` or `{2, slot}`. The step is PD's own: the ports receive the command and
  the assigns, never the step.

  For a step whose spec has alternatives, `command` is the drawn command
  the alternatives run from, and `assigns` the assigns the step itself drew;
  the commands PD would send are the step's leaves. `path` and `leaves` are
  `nil` for a step whose spec has none.

  `path` is `{index, commands}`: the index of the alternative picked at the
  step, counted from 0 in the order the function given to
  `PropertyDamage.Next.StepSpec.rewrite/2` returned them, and the leaf
  commands in order.

  `leaves` lists the leaves in the order they run, each as `%{key: key,
  command: command, assigns: assigns}`. A leaf is a node that runs its
  command as it is: an entry with no alternatives, or a node that picked
  `parent()`. The entry at position `p` of the alternative picked at node
  `n` has key `{n, p}`, counted from 0, so the key of a leaf nests one
  level per expansion below the step's key, and the step's key itself is
  the key of the step's one leaf when it picks `parent()`. `assigns` is
  the map the leaf would be sent with: the assigns of the step and of each
  entry above the leaf, merged with `Map.merge/2` from the step down, the
  leaf's own last. A `parent()` entry adds none of its own.

  Execution does not run a step with leaves yet: `PropertyDamage.Next.run/1`
  and `PropertyDamage.Next.replay/2` refuse a model whose specs have
  alternatives.
  """

  @typedoc "A command PD would send for a step, with the assigns it would carry."
  @type leaf :: %{key: term(), command: struct(), assigns: map()}

  @enforce_keys [:key, :spec_id, :command]
  defstruct [:key, :spec_id, :command, assigns: %{}, path: nil, leaves: nil]

  @type t :: %__MODULE__{
          key: term(),
          spec_id: pos_integer(),
          command: struct(),
          assigns: map(),
          path: {non_neg_integer(), [struct(), ...]} | nil,
          leaves: [leaf()] | nil
        }
end
