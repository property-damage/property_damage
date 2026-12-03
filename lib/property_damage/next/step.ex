defmodule PropertyDamage.Next.Step do
  @moduledoc """
  One drawn step of a plan: the command and the assigns for the ports. A
  plan's `steps` hold these structs, so a test or a failure reader can
  see what each step drew and which commands it sends.

  A step at slot 2 whose step spec picked the alternative
  `[Authorize, Capture]` of a drawn `Pay`:

      %PropertyDamage.Next.Step{
        key: {0, 2},
        spec_id: 1,
        command: %Pay{amount: 30},
        assigns: %{},
        path: {1, [%Authorize{amount: 30}, %Capture{amount: 30}]},
        leaves: [
          %{key: {{0, 2}, 0}, command: %Authorize{amount: 30}, assigns: %{}},
          %{key: {{0, 2}, 1}, command: %Capture{amount: 30}, assigns: %{}}
        ]
      }

  `key` is the step's `{lane, slot}`, and `spec_id` the id of the spec it
  was drawn from. A step of a plan with one lane, or of the prefix of a
  plan with two lanes, has key `{0, slot}`; a step in a lane has key
  `{1, slot}` or `{2, slot}`. The step itself never leaves
  PropertyDamage: the ports receive the command and the assigns, never
  the step.

  For a step whose spec has alternatives, `command` is the drawn command
  the alternatives run from, and `assigns` the assigns the step itself
  drew; the commands PropertyDamage sends are the step's leaves. `path`
  and `leaves` are `nil` for a step whose spec has none.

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
  the map the leaf is sent with: the assigns of the step and of each
  entry above the leaf, merged with `Map.merge/2` from the step down, the
  leaf's own last. A `parent()` entry adds none of its own.

  `PropertyDamage.Next.run/1` and `PropertyDamage.Next.replay/2` send each
  leaf in order, as its own call of `execute/3` with the leaf's command and
  assigns, and store the leaf's real events under its key, where a
  placeholder of a later leaf or step finds them. The drawn `command` of a
  step with leaves is sent only as a leaf, when a node picks `parent()`.
  A step without leaves sends its own command and assigns under its key.
  The checks run after each leaf, and a failing leaf fails the run at its
  step. [Steps with alternatives](expansions.md) teaches how a step gets
  leaves.
  """

  @typedoc "A command PropertyDamage sends for a step, with the assigns it carries."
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
