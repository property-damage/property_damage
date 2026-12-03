defmodule PropertyDamage.Next.Plan do
  @moduledoc """
  A plan built by generation, not yet executed: the steps the new engine
  will send and the events it predicts for each. `PropertyDamage.Next.plan/3`
  returns one, so a test can read what a seed or a journal would send
  before anything runs.

      plan = PropertyDamage.Next.plan(Wallet.Model, journal)

      for step <- plan.steps do
        IO.puts("\#{inspect(step.key)} \#{inspect(step.command)}")
        IO.puts("  predicts \#{inspect(plan.predicted[step.key])}")
      end

  For a journal of two steps this prints:

      {0, 9} %Wallet.TopUp{amount: 10}
        predicts [%Wallet.ToppedUp{amount: 10, balance: 10}]
      {0, 10} %Wallet.Withdraw{amount: 10}
        predicts [%Wallet.Withdrawn{amount: 10, balance: 0}]

  `steps` are the drawn steps in slot order, `journal` the draws they were
  built from, and `withdrawn` the slots whose stored pick is no longer
  offered, each as `%{key: key, command: module}`. In a plan with two
  lanes, `steps` lists the prefix steps, then lane 1's, then lane 2's,
  each in slot order.

  `schedule` says how the two lanes interleave. Each leaf of a lane step,
  a step without leaves being its one leaf, has up to `yields + 1` points:
  its call to `execute/3`, then one per yield. For a plan with two lanes
  whose lanes both hold a step, `schedule` maps the key `{1, slot}` of each
  lane-1 step to one position per point of that step's leaves, in run
  order, `yields + 1` per leaf. A lane-1 point runs once lane 2 has no
  point left before its position, so a schedule of zeros runs lane 1 to
  its end, then lane 2. The other lane may run between two leaves of one
  step, and between a yield and the point that resumes it. Otherwise, and
  always for a plan with one lane, `schedule` is `%{}`.

  The positions take one of two forms, by model. For a model with a spec
  that has alternatives, a position is `{i, o}`: `i`, from 0 to `lane_steps`,
  names lane-2 slot `i + 1`, or after lane 2's last point when it is
  `lane_steps`; `o` is the offset among the points of the lane-2 step in
  that slot, point `j` (from 1) of its leaf `k` (from 0) sitting at offset
  `k * (yields + 1) + (j - 1)`, and is 0 for an empty slot or after lane 2.
  Pairs compare in order, slot first. For a model without alternatives,
  every lane step is one leaf, and a position is an integer counted flat
  by lane-2 slot: point `j` of the lane-2 step in slot `s` sits at
  `(s - 1) * (yields + 1) + (j - 1)`. Such an integer `v` names the same
  place as the pair `{div(v, yields + 1), rem(v, yields + 1)}`.

  `kept` lists the sites where a `from/2` function, a `fields:` function
  or a dependent assign returned a StreamData generator that
  PropertyDamage's engine drew without being able to fit it, each as
  `%{site: :field | :fields | :assign, command: module, key: atom, spec:
  id | nil}`, in the order first drawn (see `PropertyDamage.Next.Engine`).

  `eligible` lists the ids of the specs whose `when:` held at some slot the
  build evaluated, in id order. With the ids of `steps` it tells a spec
  that was never offered from one that was offered and never picked.

  `predicted` maps the key of each command the plan sends to the events
  the simulator predicted for it, placeholders included: the key of each
  leaf of a step with leaves (see `PropertyDamage.Next.Step`), and the
  step's own key for a step without. Its keys are the leaf keys of the
  plan. Execution stores each leaf's real events under the same key and
  compares them with these predicted events (see
  `PropertyDamage.Next.run/1`). In a plan with two lanes, the lane leaves
  are predicted in the order they complete when no leaf yields, from the
  predicted state after the prefix, and those are the events held here. A
  lane leaf that names a value its lane does not create in that order is
  skipped, and has no key here (see `PropertyDamage.Next.plan/3`).

  `outcomes` maps the key of each leaf whose simulator returned
  `PropertyDamage.Next.outcomes/1` to the outcomes it listed, in the listed
  order, each a map whose `events` are its events as `predicted` holds
  them. The leaf's entry in `predicted` is the outcome it
  assumes: the one the journal records under `{leaf_key, :outcome}`, the
  first listed when it records none. A leaf whose simulator returned a
  plain list has no key here.

  [Failures and replay](next_failures_and_replay.md#load-it-and-build-its-plan-without-running-it)
  builds a plan from a saved journal.
  """

  alias PropertyDamage.Next.{Engine.Dependent, Journal, Step}

  @enforce_keys [:journal]
  defstruct steps: [],
            journal: nil,
            withdrawn: [],
            kept: [],
            eligible: [],
            schedule: %{},
            predicted: %{},
            # The engine's own: the placeholders the system may answer nil
            # for, those generation put where the simulator's event held
            # maybe_external(). Documented nowhere and left out of t/0.
            nullable: MapSet.new(),
            outcomes: %{}

  @type t :: %__MODULE__{
          steps: [Step.t()],
          journal: Journal.t(),
          withdrawn: [%{key: term(), command: module()}],
          kept: [Dependent.site()],
          eligible: [pos_integer()],
          schedule: %{
            {1, pos_integer()} => [non_neg_integer()] | [{non_neg_integer(), non_neg_integer()}]
          },
          predicted: %{term() => [struct()]},
          outcomes: %{term() => [%{required(:events) => [struct()], optional(atom()) => term()}]}
        }
end
