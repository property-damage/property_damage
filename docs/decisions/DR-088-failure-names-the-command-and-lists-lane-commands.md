# DR-088: A Failure Names the Command That Was Sent, Lists the Lane Commands in Run Order, and Prints a Raise by Its Message

**Status:** Accepted. Amends DR-086: the first line of `Failure.format/1` names the failing command, and a raise prints by its message. Amends DR-070: a first argument of `Runtime.ack/2` that is no runtime joins the two acknowledgment errors that leave a run as a raise.
**Date:** 2026-12-03

## Context

In `PropertyDamage.Next`, a failed run names the failing step. A step can
send several commands (its leaves), and with two lanes the other lane can
run between two of them. The step key alone left three questions open:

- which command of a step failed: for an adapter error, a failed check or
  a raise, the first line named the step and nothing below it said which
  leaf was the last one sent;
- in what order the commands of the two lanes were sent: the step list
  prints lane 1's steps, then lane 2's, which hides how the lanes
  interleaved, and the interleaving is the cause of a race;
- what a raise was: the first line printed the inspected exception struct,
  which is a wall of struct syntax around one sentence.

A wrong first argument to `Runtime.ack/2`, such as the adapter's own
context, failed with a `FunctionClauseError`. The run treated that as a
failure of the system under test and shrank it, which hid a mistake in
the adapter.

Two examples of the guide state a rule about a spec's own `when:` used as
an entry of a sequence; the rule is built, and the examples now run.

## Decision

1. **`Failure.leaf` holds the key of the command that was sent when the
   run failed.** It is the failing leaf's key for a step with leaves, and
   the step's key for a step without leaves and for a step whose one leaf
   is its own command (a node that picked `parent()`, whose leaf key is
   the step key). It is `:startup` or `:teardown` for a failure of those
   checks, `nil` for a failing setup and for a failure with no plan. A
   leaf inside a lane has the key of the lane leaf. Execution answers the
   leaf with the step key; `run/1` and `replay/2` set it on the failure,
   and after a shrink it is the failing command of the shrunk plan.
   `original` keeps its shape. The shrinker's place rule keeps reading
   `step`.
2. **The first line names the command.** For a failure at a command of a
   plan step, the first line is `Failed at step <step> (<Command>): <reason>`
   when the leaf is the step's own command, and `Failed at leaf <leaf> of
   step <step> (<Command>): <reason>` otherwise. `<Command>` is the last
   segment of the module name of the command sent at the leaf. The startup
   and teardown lines, the line of a failing setup (`Failed at step nil:
   `) and the line of a failure with no plan keep their forms.
3. **A raise prints by its message.** For `{:raise, exception}` the text of
   the reason is `raised <exception module>: <message>`, the message of
   `Exception.message/1` on one line: each line trimmed, empty lines dropped,
   the rest joined by one space, so a first line stays one line. Every
   other reason prints as the inspected term. `failure.reason` keeps the
   exception struct.
4. **A plan with two lanes prints the lane commands in run order.** When
   both lanes hold a step, `Failure.format/1` prints, after the lines that
   follow the first line and before `Steps`, a header and one line per lane
   command, `  lane <n> <key> <Command>`, in the order `Schedule.order/4`
   gives for the plan's lanes, schedule and yields, up to the failing
   command, whose line ends with `  <- failed here`. A command with no key
   in `Plan.predicted` is a skipped one: it keeps its place and ends with
   `  (not sent: it uses a value that an earlier command of its lane did
   not create)`. A failure at teardown lists every command and marks none;
   a failure at startup, at setup or at a prefix command prints no list;
   a plan with one lane, or whose lane holds no step, prints what it
   printed before. When more than 50 lines would print, the list prints
   `  ... <n> earlier commands left out`, then the 20 lines before the
   failing command and its line. When `Failure.orders` is set, a line
   directly after the header says that the commands overlapped, how many
   orders could have explained the real events, that the list shows the
   order PropertyDamage sent the commands in, and that a command whose
   call began while the failing command was still running may be missing.
   The list is built from `Failure.plan`, `Failure.leaf` and
   `Failure.orders` only, with the yields read from the plan's journal;
   no key is added to `Failure` or to any other public struct.
5. **The list has two weak spots, both documented.** With yields, a command
   of the other lane whose call began while the failing command was open is
   not listed. A skip decided from the real events after an overlap, not
   from the prediction, is not marked.
6. **A first argument of `Runtime.ack/2` that is no runtime raises.** The
   new `PropertyDamage.Next.AcknowledgedWithoutRuntimeError` holds the
   received value and the key. `ack/2` raises it before any other check,
   also outside a step and whatever the key. Its message says what
   `ack/2` takes, shows the received value inspected with limits so that
   the message holds at most 600 characters for any value (a small value
   appears in full), and shows the call to make. Execution lets it out of
   the adapter call as it does the two other acknowledgment errors, so
   `run/1` and `replay/2` raise it, no `Failure` is built and nothing is
   shrunk.

## Rationale

- **Name the command, since a step can hold several.** An adapter error, a
  failed check and a raise give no leaf key in their reason, so the step
  key left the reader to guess which of a step's commands was sent last.
  The short module name is the word a reader looks for in the adapter; the
  leaf key is the word a reader looks for in the plan.
- **Print the run order, since the step list hides it.** The cause of a
  race is the order the commands of the two lanes ran in, and the plan
  already holds it: the schedule says which lane runs when, and
  `Schedule.order/4` is the rule execution follows. Building the list from
  the plan keeps the failure small and keeps the engine's one rule for the
  order, where a second record of the order sent would be one more thing to
  keep in step.
- **No new key, so two weak spots.** A record of the order of real calls
  would need a key on `Failure`. Without it, the list is the order of the
  commands' first points, which is the order of their calls. It stops at
  the failing command, so with yields a command of the other lane that
  began while the failing command was open is left out, and a skip decided
  from real events after an overlap looks like a sent command. The overlap
  line and the documentation say so, since a reader who relies on the list
  needs to know when it can be incomplete.
- **Bound the list, since a plan can send many commands.** The commands
  nearest the failure are the ones that explain it, so the list keeps the
  last 20 before the failing one and says how many it left out.
- **Raise a wrong `ack/2` argument, and do not shrink it.** Passing the
  adapter's context where the runtime belongs is a misuse of
  PropertyDamage, not a failure of the system under test. Treating it as a
  failure ran the shrinker on a mistake that no plan changes, and hid the
  mistake behind a failed run. A named error with the advice in its
  message tells the author what to do, and raising it out of `run/1` ends
  the run at the first call, as the two other acknowledgment errors do.
- **Print a raise by its message.** The exception struct is unreadable in
  a line, and its message holds the sentence the author needs. The struct
  stays in `failure.reason` for code that matches on it.

## Alternatives

- **Add the commands sent, in order, as a key of `Failure`.** Not built:
  it adds a public key for a convenience of the text, and the plan holds
  the order already, except for the two weak spots of decision 5.
- **Name the leaf only when it differs from the step.** Rejected: a step
  of a single command then prints a line without a command name, and a
  reader cannot tell the two forms apart without the plan.
- **Make a wrong `ack/2` argument a failure of the run.** Rejected: see the
  rationale; the shrinker would search for a smaller plan that repeats a
  mistake no plan removes.
