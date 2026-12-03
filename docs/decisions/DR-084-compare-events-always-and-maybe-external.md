# DR-084: The New Engine Always Compares Each Leaf's Events, and a Field Marked `external()` Must Be Minted

**Status:** Accepted. Amends DR-078: decisions 6 and 7 are replaced, decision 8 gains the nil rule, and the alternative "Compare by default" is no longer rejected. Amended by DR-085: the always-on comparison tries each listed outcome in order, and a leaf that matches none fails with the assumed outcome as its prediction. Amended by DR-087: the leaves inside the lanes are compared too, each with its prediction in the order the lane leaves run, and `Plan.nullable` leaves the public documentation.
**Date:** 2026-12-02

## Context

DR-078 gave `PropertyDamage.Next.run/1` and `replay/2` the boolean option
`compare_events:`, `false` by default. With it on, each completed leaf
outside the lanes had its real events compared with the events the
simulator predicted for it. With it off, a system could answer anything a
check did not look at, so a model found only the faults its checks named.

A model of the new engine always has a simulator, and the simulator always
predicts the events of every leaf. The predictions were drawn and stored in
`Plan.predicted` whether or not the run looked at them, so the option chose
between using that work and throwing it away. Each model that kept the
option off left a class of wrong answers undetected, and a journal saved
from a difference replayed to it only when the option was given again.

A field the system mints is marked `PropertyDamage.external()` in the event
struct. Generation puts a placeholder there, and the strict rule of DR-078
lets the placeholder equal only the value the system answered at its place.
At the leaf that mints the value, that value is the real field itself, so a
system that answered `nil` for a value it must mint passed the comparison.
A later command that picked the value was then sent `nil`, and the run
failed there, if at all, far from the leaf at fault. In today's engine
(`PropertyDamage.run/1`) DR-067 decided that an answer of `nil` resolves to
`nil`; that engine keeps its rule.

Some fields are minted for some requests only, such as a ticket a service
issues when it has one. A model of such a system needs a way to say that
`nil` is a valid answer there.

## Decision

1. **The comparison is always on.** `run/1` and `replay/2` no longer take
   `compare_events:`; passing it raises `ArgumentError` as any unknown key
   does. Every leaf outside the lanes is compared with its prediction by
   the rule of DR-078: the count, the module at each position, then every
   field, with the strict rule for placeholders and mint markers. A leaf
   whose call fails is not compared. Leaves inside the lanes are not
   compared yet. The shrink's executions and `replay/2` compare as a run
   does, and the journal records nothing about the comparison.
2. **A field marked `external()` must be minted.** A placeholder that
   resolves to `nil` differs from the real value unless it accepts a real
   `nil`. A placeholder from `external()` does not, so a system that
   answers `nil` there fails the leaf that should have minted it with
   `{:events_differ, leaf_key, predicted, real}`. There is no separate
   check and no separate reason, and the shrinker classes the difference as
   one of the fields.
3. **`maybe_external()` marks a field the system may leave `nil`.**
   `PropertyDamage.maybe_external/0` returns `%PropertyDamage.External.Maybe{}`,
   defined beside `PropertyDamage.External`. In the new engine it behaves
   as `external()` in every respect except one: a real `nil` passes, and a
   later command that picks the value is sent `nil`. A real value follows
   the strict rule, the journal holds the same entries, and the failure
   prints the same text as for `external()`.
4. **The nil rule lives in one place.** One private function of execution,
   `accepts_nil?/2`, answers whether a placeholder accepts a real `nil`. It
   reads `Plan.nullable`, the set of placeholders that generation put where
   the simulator's event held `maybe_external()`. The placeholder struct
   holds nothing new.
5. **Today's engine reads both markers alike.** `External.external?/1`,
   `external?/2`, `external_paths/1,2`, `contains_external?/1,2` and the
   `PropertyDamage.ExternalMarker` protocol recognize `maybe_external()` as
   `external()`. Today's engine resolves a real `nil` to `nil` for either
   marker, as DR-067 decided. Since `external?/1` answers true for both
   markers, the public `External.maybe_external?/1` answers true for
   `maybe_external()` alone; generation uses it to fill `Plan.nullable`.
6. **A difference names who may be wrong.** `Failure.format/1` adds, after
   its first line for a difference of events, "Either the system under test
   or the simulator is wrong; PD cannot tell which." When the leaf was sent
   assigns, it lists them as the adapter received them, one line each,
   between "PD sent the leaf these assigns:" and "If a correct system hides
   this data, the system is wrong; if not, the data belongs in the
   command." `Failure.sent_assigns` holds that map; it is `nil` for a
   failure other than a completed leaf whose events differ or whose check
   fails. No other reason prints these lines.

## Rationale

- **The predictions already exist.** Every leaf's prediction is drawn and
  stored to build the plan. Comparing it costs one walk of the events per
  leaf, and it finds a wrong answer that no check names. A model whose
  simulator predicts less than the system answers fails at the first such
  leaf, which tells its author where the simulator and the system part.
- **One behavior, one replay.** Without the option, a journal saved from a
  difference replays to it with no extra argument, and a shrink cannot run
  under a different rule than the run that found the failure.
- **The leaf at fault is the one that answered `nil`.** Failing at the
  minting leaf names that leaf; failing at the later command that received
  `nil` names a leaf that did nothing wrong, and a shrink may drop the
  minting leaf's evidence on the way.
- **A difference, not a new reason.** A `nil` where a value was due is a
  field that differs from its prediction. One reason keeps one shrink rule
  and one printed form, and a model that predicts the field as `nil`
  without a marker gets the same reason it gets today.
- **The flag lives beside the placeholder, not in it.** Placeholders are
  stored in the journal's member draws and printed in failures. A field in
  the struct would make the journal and the text of a `maybe_external()`
  model differ from those of an `external()` model for the same real
  values, which decision 3 rules out. A set in the plan keeps both equal
  and gives the rule one input that a later change can redefine.
- **The text names both suspects.** The simulator and the system under test
  are both code the user wrote, and a difference alone cannot tell which is
  wrong. Assigns reach the system but not the simulator's command, so a
  system that acts on an assign answers events the simulator cannot
  predict; listing the assigns points at that case.

## Consequences

- Models whose simulator predicts less than the system answers fail at the
  first such leaf. Their simulators predict the full events, or their
  checks give way to the difference, which runs before them.
- A check that fired at a leaf whose events also differ now reports the
  difference instead, so tests that expected the check change.
- Shrinks of models whose candidates now fail with a difference may take
  other paths and other numbers of runs.
- A system that answers `nil` for a field marked `external()` fails the run
  in the new engine and passes in today's engine.
- The journal format is unchanged.
