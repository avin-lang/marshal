# An exclusive job waiting for the load (branches `exclusive-wait`, `excl-starve`)

**The stall first seen** (2026-11-13): job 2991, `--exclusive --quiet-load 2`, sat `queued (load
2.13 ≥ 2)` with no marshal job running, the load held at 2–2.5 by desktop apps (a container
runtime's renderer, an IDE, the terminal), and ten jobs behind it, 1–4 unit tests among them, sat
`queued (exclusive 2991)`. Two causes: a waiting exclusive job held the queue while it waited for a
load that marshal's own work was not making, and nothing bounded that wait.

- **Settled on the user's delegation 2026-11-15 (branch `excl-starve`): an exclusive job reserves
  the machine from the moment it queues, its load settled or not, so marshal empties for it; the
  load is waited out only once marshal is empty (`settling`, below).** This replaces the rule in the
  next bullet. The starvation it fixes: job 4361 (`--exclusive --quiet-load 4.5`) sat `queued (load
  15.48 ≥ 4.5)` for 78 minutes while marshal kept starting ordinary jobs submitted long after it
  (4391, 4394, 4395): the load was high largely because of marshal's own jobs, each new one kept it
  high, and the moment "nothing of marshal's runs" never came. Now, while marshal's jobs run, it is
  `queued (emptying)` whatever the load; every job queued after it waits `exclusive N`; ahead of it
  the queue is decided as usual, take-slot's waiters that arrived before it included, and landing
  jobs still go first. **Nothing backfills behind it**: it can start only once the machine is empty,
  so a job admitted behind it could only end before that if it ended before every running job, and
  the gain is not worth the risk of an estimate that overruns into the benchmark's turn. The
  concern behind the next bullet (job 2991: a benchmark holding the queue for an outside load
  marshal does not make) stays visible rather than being traded for starvation: that wait is the
  settling time, flagged overdue past `load_wait` (red in `top`, a line in the job's log naming the
  busiest processes outside marshal). The `claimed` flag is gone from the scheduler: reserving no
  longer depends on it; the daemon still keeps when the job began settling, for `load_wait`.
  Alternatives: keep reserving nothing while marshal's jobs run but stop admitting new ones once it
  had waited some time (a second clock beside `load_wait`, and the starvation would still last that
  long); count marshal's own share of the load out (the load average cannot be split by process).
- **(Replaced 2026-11-15 by the bullet above.) An exclusive job reserved the machine only once its load had settled.** While `--quiet-load`
  still holds it (`unsettled`), it holds nothing back: every job but the later exclusive ones is
  decided as if it were not there, take-slot's waiters included, and take-slot's ticket is never at
  it; `ls` says `load …` for it, not `emptying`. Once the load has stayed below the limit for the
  window, it reserves exactly as before (what is behind it waits, the running jobs drain, it starts
  with nothing beside it). Should the load rise again before it starts, it stops reserving until the
  load settles again. Why: exclusivity exists so that no marshal job runs during the timing run;
  holding the queue before the load is right serves nothing, since the jobs it holds are not what
  keeps the load up. Reserving once the load settles keeps the old guarantee — no stream of small
  jobs can keep the machine from emptying once it is ready to go. Alternatives: reserving only once
  the exclusive job is next and the machine idle (the same in effect, but a job let through at that
  moment can run long, so the reservation has to start earlier anyway, which is what the settled
  load gives); draining for a bounded time (a fixed drain window either wastes the machine or cuts
  a benchmark's turn short, and needs its own clock beside the load's).
- **Settled on the user's instruction 2026-11-15: the wait for the load is never cut short; once
  nothing of marshal's runs the job is `settling`, and past `load_wait` it is flagged overdue, not
  started.** This replaces the earlier bound, under which a job that had waited `load_wait` started
  anyway with its log saying `started after waiting …`. Job 4294 (`--exclusive --quiet-load 4.5`)
  spent most of its wait on marshal's own running jobs and then started under a load of 30.4. The
  user: *"that job was just waiting for other jobs to finish for most of that time. if a job is
  using load_wait, then it should wait and if it's going on past the 15 minutes there should be an
  indication in marshal top like the line going red (background), but it should still wait. it's up
  to the user to fix it"*, and, on the same job: *"even though it's waiting for the machine to be
  quiet, it holds its place as a 'running' job. maybe we need a new state for that."*
  - **Settling is its own state.** While marshal's own jobs run (or start, or wait ahead of it, or
    take-slot holds units), it is `queued (emptying)`, reserving the machine (since 2026-11-15; it
    was `queued (load …)` and reserved nothing until then). The first time the scheduler finds
    nothing of marshal's running, starting or waiting and the load still holding it, the job
    settles (sched.avin's `settles`) and waits for the load alone; the jobs queued after it,
    take-slot's later waiters among them, go on waiting for it; a landing job still goes first, and
    the job is then `emptying` again, settling again once that job ends. It reports `state:
    "settling"`: not running (no units, memory, CORES or ETA counted; `status` says `0 running, 1
    queued, 1 settling`; `status --json` lists it under `settling`), and not an ordinary queued
    entry. Its ELAPSED is the time it has settled (`settling_ms`), which is not run time: the
    deadline, the learned duration and the events' `run_ms`/`elapsed_ms` count only the run, which
    starts from 0.
  - **`load_wait` (15 minutes, `"never"` for no mark) measures the settling time only**, from when
    it first settled, so time spent waiting for marshal's own jobs never counts. Past it the job is overdue:
    `load_overdue: true`, `ls` adds `overdue`, `top` draws the whole row on red, and its log gets one
    line, `marshal exclusive: overdue: waited 15m00s for the load to fall below 4.5; the load is 30.4;
    still waiting`, followed by a sample line naming the busiest processes outside marshal. It still
    waits; the load settling for the window starts it, and the mark goes with it.
  - When it began settling and the overdue mark survive `marshal restart` (the quiet-load window, as
    before, is counted again). Holding a settling job by hand gives that up; a retry settles
    afresh. Why: a benchmark started under load is a wrong number reported as a right one, and the
    user would rather see the stall and fix it. Alternatives: keeping the bound but counting only the
    settling time (still a number measured on a busy machine); keeping the job `queued` with a flag
    (the user asked for a state, and a job that holds the machine is not an ordinary queued one).
- **`--quiet-load auto` is a quarter of the processors (`sysctl -n hw.ncpu`), at least 1**, resolved
  by the client at submit, so the job records the number (4.5 on an 18-core Mac). Where the count
  cannot be read, `auto` is refused and a number asked for. A number given is kept as given. Why:
  a fixed 2 is below an idle many-core desktop's ordinary load; a quarter of the cores is above it
  and still well below a machine doing real work. Alternatives: scaling every given number by the
  core count (a number would no longer mean what `uptime` shows); making `auto` the default for
  every exclusive job (a benchmark that never asked for a quiet load would start to wait for one).
  `$MARSHAL_TEST_NCPU` stands in for the count in the tests.

