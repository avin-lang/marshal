# Item 7: the 0.6 daemon — plan

Written from `docs/design-0.6.md` (sections 1, 3, 7, 8, 9, 11 item 7). Nothing of 0.5 is read.

## Modules written
- `sched/core.avin` (changed): `Job.owner`, and `decide(…, reservation)`: under a standing
  reservation the reserving owner's jobs are taken first, every other owner's job starts only as a
  borrower, and such a borrower (started inside the window) is preemptible by the reserving owner.
- `protocol/protocol.avin` (new module `dev.avinlang.marshal.protocol`): `Spec`, `JobView`,
  `StatusView`, `Request`, `Reply`, all with derived JSON codecs; one line each way.
- `daemon/daemon.avin` (new): one thread owns every job; a loop that measures (every 2s),
  reads pressure, calls `sched.decide`, carries out Start / Preempt / Nominate / Evict; spawns each
  job in its own group at its level's nice; stops jobs (preempt and kill: TERM, KILL after a grace;
  deadline and quiet: `deadlines.stopNow`); learns each ending through `learn`; writes
  `events.v7.jsonl` (with `learn_key` on endings) and `state.v7.json` atomically after each change.
  `restart` execs the daemon in place (`daemon --resume`), keeping its children; a fresh daemon
  adopts the saved running jobs by pid. A dropped client never touches its job (I10).
- `config.avin` (rewritten): memory, reserve, default_mem, default_deadline, kill_grace,
  preempt_grace, mem_floor, kill_floor, evict_interval, disk_min, projects, nofile. Unknown key = error.
- `cli/cli.avin` (rewritten): daemon, run, submit, ls, status [--json], kill (id, --owner, --description,
  --all, --include-critical), wait, tail, stop, restart, reserve/unreserve, hold/release <id>,
  pause/resume (whole queue), top, version, help. Flags: --critical --urgent --low --exclusive
  --external --owner --kind --description --mem --deadline --quiet-timeout --dir --after/--after-ok/--after-any.
- `top`: data source moved to the new protocol; the units line replaced by memory figures.

## Modules deleted
amend, clean, compact, control, deadline, eta, events, exclusive (load wait), history, holdmany,
jobtype, killmany, learning, low, lsfilter, protocol (0.5), quick, remote, sched (0.5), snapshot,
state, steps, takeslot, watch, polite, runner/, cli/types, cli/history, daemon/remote, the 0.5 parts
of memory/cores/show, the rebuild in `learn` — with their tests and golden files.

## Left for later items (out of the CLI for now)
history, stats, amend, grep, watch/events, rerun, clean, polite (item 8); remote API (item 10);
take-slot (item 12); train/run-type are gone for good (item 11 ships the script).
Also item 8: `marshal kinds`, the "new kind" line, the "How marshal learns" help, and the README
(still 0.5's; its help tests, `tests/help.avin`, went with it). top's golden and pty tests went with
the 0.5 view; `tests/top.avin` tests the 0.6 view without a terminal.

## State
Done: every step below. Full suite 160 passed, 0 failed.

## Order of work
1. This plan. 2. Core reservation input + tests. 3. Protocol. 4. Config. 5. Daemon. 6. CLI.
7. Delete 0.5 modules and tests; adapt top. 8. e2e tests (preemption, eviction, restart, I10,
reservation, deadline, learning, unknown option, the incident). 9. Full suite; merge dev; push.
