# One priority scale: the landing lane becomes `critical` (branch `priority-scale`)

**Decided by the owner 2026-12-12; the points under "Review with the user" are proposed.**

## What was wrong

Marshal had four lanes (dev, quick, landing, exclusive) and two bands inside a lane (urgent, low).
A landing job went ahead of development jobs, the machine drained for it, it weighed a larger
default and it held the quick lane while it drained. Nothing in that is about landing anything: it
is a priority. And it was a second way to say "sooner" beside the urgent band, so a job could be
both, in a lane *and* a band, with rules for each pair.

## What is decided

A lane says **how** a job runs; a priority says **when**. The lanes are dev, quick and exclusive.
There is **one priority scale**, and a job has one level of it:

| level | option | meaning |
|---|---|---|
| low | `--low` | only in spare room, behind everything (the low band, unchanged) |
| normal | none | queue order, by priority number and arrival |
| urgent | `--urgent` | ahead of normal jobs (the urgent band, unchanged) |
| critical | `--critical` | ahead of everything, and the machine drains for it (the landing lane's rules) |

- **The landing lane is gone, with no alias.** Each old spelling is refused with exit 2 and one
  line that names what replaced it, so an agent typing it from memory corrects itself from that
  line alone (`amend.avin`: `goneOption` and its neighbours):

  | typed | answer |
  |---|---|
  | `submit`/`run --landing` | `--landing is gone: use --critical` |
  | `run-type`/`train --landing` | `--landing is gone: a type is critical where its file says "priority": "critical"` |
  | `rerun <id> --landing` | `--landing is gone: a rerun keeps its job's priority (submit and run take --critical)` |
  | `amend <id> --landing` | ``--landing is gone: use `marshal priority <id> --critical` `` |
  | `amend <id> --lane landing` | ``the landing lane is gone: use `marshal priority <id> --critical` `` |
  | `ls --lane landing` | ``the landing lane is gone: use `marshal ls --critical` `` |
  | `kill`/`hold`/`release --include-landing` | `--include-landing is gone: use --include-critical` |
  | `wait --until landing-done`, `events landing-done` | `landing-done is gone: use critical-done` |
  | a type's `"lane": "landing"` | `` `"lane": "landing"` is gone: use `"priority": "critical"` `` |

- **Old saved state is read.** Wherever a job is read, a `landing` member is its `critical`
  (`protocol.avin`: `criticalOf`, `LegacyCritical`): the restart state, so a queued or running
  landing job crosses the 0.4.10 → 0.5.0 restart as a critical job of the dev lane; the event log,
  so history, stats, `critical-done` and what is learned from the log take 0.4's records; and a
  `memory.json` key with `+landing` is the same key with `+critical` (`memory.avin`: `currentKey`),
  so what was learned of a merge train is kept. Nothing writes the old form.
- **The restart guard** protects critical and exclusive jobs (`job 3 (critical) is running, …`).
- **`stock/types/train.job`** says `"priority": "critical"`. A type's `lane` may still say `"dev"`.

## How it is built

Inside, a critical job is still what a landing job was: `JobSpec.critical` (the old `landing`
flag), the scheduler's separate queue of critical jobs, one at a time, sharing take-slot's
`land.lock`. Only what is *said* changed, and two things that follow from "it is a priority":

- `laneOf` a critical job is `dev`; `ls --lane dev` lists it; `amend --lane` knows three lanes.
- **`marshal priority <id> --critical`** makes a queued development job critical, and a number,
  `--urgent` or `--low` makes a critical job that instead. The daemon's `prioritize` does it through
  `amend`'s own path (`setCritical`), so the job is sized, reserved and given a deadline as `submit`
  gives a job of that priority (a critical job with nothing learned: a quarter of the budget, two
  hours), and an `amended` event with the change `critical` precedes the `prioritized` one. A
  refusal puts the job's band back as it was.
- `amend` does not change a priority, as it never changed urgency: `amend --critical` is refused
  naming `priority`, and a critical job is refused another lane until `priority` makes it normal.
- Critical with urgent is refused at submit (`a job is critical or urgent, not both`), as critical
  with low, quick or exclusive already was under the old name.

## What shows

- KIND: the lane's mark (`^` quick, `#` exclusive), then the priority's: `*` critical, `!` urgent,
  `~` low. `*` is the mark a landing job had.
- `top`'s STATE for a running critical job is `running` (it said `landing`); its header says
  `critical: job 7 (4 units)` or `critical: none`, its units line `critical 4`.
- `status`: `…, 2 queued, critical job 7` or `no critical job` (it said `landing lane job 7`/`free`).
- A critical job waiting for the running one: `queued (critical busy)` (it said `lane busy`).
- `stats` rows and learned keys: `train+critical`.
- JSON: `docs/protocol.md` § The critical priority, and what marshal 0.4 wrote, has the table.

## Older clients and daemons

The command line and the daemon are one executable, so they differ only between an upgrade and
`marshal restart`, and for a client that was already running (a `marshal run` waiting, a `top`).

- **A 0.4 client, this daemon.** Its `submit` with `landing: true` is taken as critical. A `wait`
  already waiting gets its job's exit as before. What it reads that lists jobs (`ls`, `status
  <id>`, `top`) fails to decode, since 0.4 requires `landing` on a job: it says the reply is bad
  until it is started again. Its `amend --landing` and `--include-landing` are not understood by
  the daemon (refused, and skipped: critical jobs are left alone, the safe side).
- **This client, a 0.4 daemon** (after `brew upgrade`, before `marshal restart`). Jobs, status and
  wait reasons read: `landing` is read as `critical`, `lane` as `critical-busy`. A `submit
  --critical` is run by the old daemon as a **normal** job, since it ignores the member it does not
  know: restart before the first train. `priority --critical` is refused by the old daemon, and
  the command line says the daemon is older and to restart.

## Review with the user

1. **The name `critical`.** Not `top`, which is a command. It is also the name of a memory-pressure
   level (`mem_pressure: critical`, `queued (mem pressure)`), in a different place; no output puts
   the two side by side, but the word now has two meanings in marshal.
2. **Critical keeps the landing lane's extras**, so the merge train behaves as before: the larger
   default weight and memory share, the two-hour default deadline, not niced, one at a time,
   holding the quick lane while it drains, and `kill`/`hold` by selector skipping it unless
   `--include-critical`.
3. **How it shows**: the dev lane with `*` in KIND, as urgent shows `!`; `running` in `top`'s STATE.
   At exactly 80 columns `top`'s header is one cell tighter (`critical: job 4 (4 units)` now touches
   `filter: all` where one space stood); the units line's `critical N` needs one column more
   before it is dropped (30, and 45 beside take-slot, where 29 and 43 did).
4. **`amend` does not make a job critical; `priority` does**, since `amend` never changed urgent or
   low either. The brief asked for `amend` to follow urgent: it does, by refusing and naming
   `priority`.
5. **Moving along the scale is free in both directions**: `priority --low` on a critical job makes
   it low (0.4 refused low on a landing job). Only a quick or an exclusive job cannot be critical.
6. **`ls --critical` is new**, the replacement `ls --lane landing` needed. There is no `ls --urgent`
   or `--low` beside it.
7. **A job 0.4 left both landing and urgent** (the landing lane's own urgent band) loads as
   critical and keeps its place among critical jobs; it shows `*`, not `*!`.
8. **The kind word `landing` no longer sizes a job.** 0.4 gave a quarter of the budget to a kind
   named `gate`, `train`, `release` or `landing`; the last is dropped with the lane, so a job of
   `--kind landing` that is not critical weighs 1 unit until its runs teach more.
9. **`top` has no key for critical** (`u` urgent, `w` low, `n` normal exist). Not added.
10. **The remote API's `Job`** says `critical` where it said `landing`; a phone client reading
    `landing` must follow.
11. **Job types** take `"priority": "normal" | "critical"` only; urgent and low stay options of the
    run.
