# `marshal restart` protects running landing and exclusive jobs (branch `restart-guard`)

**Proposed 2026-12-12; review with the user** the points marked below.

## What a restart does to a running job

Read from the code (`daemon.avin`: `restart`, `settle`, `state`, `restore`, `run`) and the restart
tests:

- **Kept exactly**: the job's processes (the daemon keeps its process, so they stay its children
  and are waited for by pid), its deadline clock (saved on the wall clock, counted from its start),
  its pauses, its measured memory peak, cores and CPU time, its reservation and units, its lane
  (landing, exclusive, quick), a drain or a settling claim, the queue's order. A `run-type` or
  `train` job is one process tree of the job's own; the daemon plays no part between its steps.
  Nothing starts during the handover (`restarting`), so no job starts beside a landing or exclusive
  one.
- **Changed, harmlessly**: the quiet-timeout clock and an exclusive job's quiet-load window start
  again; a job being stopped is sent TERM again, so its KILL can come 5 seconds later.
- **Can be lost, case 1**: a job that ends between the daemon's last look (`settle`) and `exec` is
  reaped by a thread of the old image, its exit status goes with that image, and the new one
  records it `lost` (exit 125). The window is the few file writes before `exec`: milliseconds. It
  is the gap in Avin already recorded in `decisions.md` under Restart ("Known gaps in Avin").
- **Can be lost, case 2**: once `exec` has succeeded there is no way back. A new program that
  exits while starting (`run`: a `config.json` it refuses, a take-slot directory that is not one, a
  socket it cannot bind) or that crashes ends the daemon, and every running job is then orphaned
  and recorded `lost` by the next daemon. The command line already has words for it ("daemon N
  ended instead of restarting … its jobs were lost").

So the hand rule ("restart only while no landing job runs") is not superstition: it bounds the
cost of the two loss cases to jobs that are cheap to run again.

## Decided

- **`restart` is refused while a landing or an exclusive job runs**, with a message naming each
  (`job 41 (landing) is running, and a restart can lose a running job: …`) and exit 2, marshal's
  status for every refusal. The check is the daemon's, made in the same step as the restart, so
  there is no gap between looking and restarting, and a client from before the guard is refused
  too. **Review with the user**: whether the refusal deserves an exit status of its own.
- **Protected: landing and exclusive jobs, running (paused or being stopped included).** They are
  the jobs whose loss costs most: a merge train's gate, and a run the machine was emptied for.
  Development and quick jobs take the small risk, as they always have: protecting every running
  job would make a restart all but impossible on a busy machine without `--wait`, and `--wait`
  would then have to stop every start. A queued, held, waiting or settling job is in `state.json`
  only and cannot be lost; a settling job waits one more quiet-load window. **Review with the
  user**: whether development jobs past some age should be protected too.
- **`--wait`** keeps the request in the daemon and restarts as soon as no protected job runs (at
  once when none does). **While a restart waits, no queued landing or exclusive job starts**: it is
  left out of what the scheduler weighs, as a held job is, shows `queued (restart waiting)` (the
  reason `restart`), and starts right after the restart. So the wait is bounded by the protected
  jobs running when it was asked; every other job starts as usual. Several waiting restarts are
  carried out as one, into the program the last one named. The request stands when its command is
  interrupted, as `stop --wait`'s does; a `stop` ends it (`the daemon is stopping`).
- **`--force`** restarts now, as `restart` did before, and with it any restart that waits.
- **An older daemon ignores `force` and `wait`** (it reads only `program`) and restarts unguarded:
  the first upgrade to a guarding marshal is still made by the hand rule.

## Alternatives rejected

- *No guard, document that a restart is safe*: false while the two loss cases stand.
- *Waiting in the command line* (ask, sleep, ask again): cannot keep the next landing job from
  starting the moment the last ends, so on a day of trains it may never restart.
- *Letting landing jobs start while a restart waits*: the same starvation.
- *Closing case 1 in marshal* (a wrapper process per job writing its exit status to a file): a
  second mechanism beside waiting by pid; the gap belongs to Avin (a wait for a child that another
  thread can be made to give up before `exec`).
- *Checking `config.json` in the old image before `exec`*: the old program would refuse a setting
  only the new one knows, blocking the very upgrade the restart is for.

## Left open (reported, not done here)

- Case 2 can be narrowed: a resumed image could go on with the settings it can read rather than
  exit, or the new program could be asked to check the home (`daemon --check`) before `exec`.
  **Review with the user.**
- The pending restart is visible in `daemon.log` and in the reason of the jobs it keeps back, not
  in `marshal status`.
