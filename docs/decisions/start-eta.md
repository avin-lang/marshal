# A drain that converges, and an expected start that says how sure it is

## What was observed (2026-12-11, read-only, from `marshal ls` and `~/.marshal/events.jsonl`)

- Job 18414 (12.75 of 18 units, 27G of 56G) became ready at 21:40 and was still queued at 23:57,
  `w2h38m`, showing `in ~8m`. In that time 308 jobs outside the quick lane started and ended, most
  of them with `backfilled_ahead_of: 18414`; 145 of them ran past their estimates, by 5h37m in total (jobs
  expected to take 11 s ran 400 s; one expected to take 3 s ran 36 minutes).
- At 23:57 three jobs weighing 1.25 units each, expected to run 8 minutes, had just been backfilled
  ahead of it while the drain was due within 2 minutes: they could only have gone into spare room.
  Each was then measured using 5.2 cores and charged 5.25 units, so the drain read
  `needs 12.75 units, 0 free; waits for 18762, ~00:05`: a job let in as costing the drain nothing
  had become the job the drain waited for, and its 8 minutes had become time for others to backfill
  in.
- Later, job 18791 (3 units, 28G) read `draining: ... waits for 18845, ~now` for over 1h37m while
  jobs submitted minutes before started at once. With the drain expected "now" no job can backfill
  as ending first, so every one of them went into spare room.
- The expected start itself is not recorded in the event log, so predicted against actual starts
  could not be recovered beyond what the listings showed.

## The cause

The expected start slid because the drain itself never closed; the ETA column reported the
scheduler's belief faithfully. Three things kept the drain open, all in `sched.avin`'s backfill:

1. **Spare room was given out more than once.** The room the draining job leaves spare was worked
   out as what is free at its expected start, less what it needs, with every job expected to have
   ended by then counted as gone. A job past its estimate is expected "now", so a job that had
   taken spare room and then overrun was counted as gone while it still ran, and its room was spare
   again for the next job. Each real end was taken by a new job before the draining job could
   gather what it needed.
2. **A spare job's end could open time to backfill in.** A job in spare room is let in whatever its
   length, on the reckoning that the drain never waits for it. When the drain came to wait for it
   after all (it was charged more units than it weighs; a landing job took the room), the drain's
   expected start moved out to that job's end, up to its whole deadline, and every job shorter than
   that could backfill as "ending first".
3. **Nothing bounded the whole.** Backfill is a bet that jobs end when expected and weigh what they
   say. Half of them lose it, and no rule said when to stop betting.

## What was decided

Scheduling (this changes which jobs start; the cause of the error was here):

- **Room taken as spare stays taken until the job has really ended.** The scheduler is told which
  running jobs were backfilled into spare room (`Started.spare`; the daemon keeps it per job and
  across a restart as `spare_room` in the state file; `spareStarts` names them as they start). In
  working out spare room, such a job never counts as gone.
- **A spare job's end opens no time to backfill in.** The time until which a job may backfill as
  ending first is worked out as if every spare job ended now. The drain's expected start, as
  reported, still counts them honestly.
- **No backfill once a drain has gone on longer than `drain_after` again** (the job past the bound
  has waited more than twice the bound: 20 minutes by default). From then on the draining job waits only for
  the jobs running by then; low jobs wait too. The landing and quick lanes go on beside it as
  before. No new setting. **Review with the user**: this idles units late in a long drain even when
  every estimate would have held (`drainerStartsOnTime` now backfills 11 jobs where it backfilled
  18); the alternative is a separate setting, or a multiple other than 2.

Display:

- **A guessed start is marked `?`** (`in ~3m?`), as a running job's guessed ETA is: a start is a
  guess when it would not hold without the end of a running job that is past its estimate or runs
  on a guessed one, or when it follows a queued job whose own start or duration is a guess
  (`StartEta.guess`, `starts_guess` in the protocol).
- **One expected start everywhere.** The wait text (`waits for 7263, ~16:30`) and
  `expected_start_at` now say the start the ETA column reckons, which counts a job past its
  estimate by how long its ETA says it will go on, instead of the scheduler's `~now`. Where there
  is no reckoned start and the scheduler's is already due, the wait says no time rather than `~now`.
- **The jobs that wait for a draining job are reckoned after it**, wherever the queue has them. The
  job past the bound goes first whatever its place, so jobs ahead of it in the queue were shown
  starting `in <1m` while they in fact waited for it.

## Alternatives rejected

- **Only marking the estimate a guess.** The estimate was wrong because the drain never ended; a
  `?` on a start that never comes is not honest either.
- **Simulating backfill in the estimate** (counting the queued jobs that will start ahead). Jobs
  that backfill are, by the rule that admits them, expected to end before the drain starts, so on
  paper they change nothing; what delayed the drain was overruns and jobs not yet submitted, which
  no simulation of the present queue contains.
- **Latching the first expected start and never backfilling past it.** It needs state the pure
  scheduler does not have, and it stops backfill when a landing job legitimately moves the start.
- **Counting every overdue job as still holding its room.** Jobs that backfilled as ending first
  and overran are still counted as expected now for spare room: when they end the draining job
  fits, provided the spare jobs weigh what they say; the twenty-minute stop covers the cases where
  they do not.

## Not changed, for the user to consider (Review with the user)

- **Landing jobs can still put a drain off.** A landing job starts whenever its lane is free, and
  one holding 26G beside a draining job that needs 27G of 56G delays it for its whole run; trains
  back to back can do so repeatedly. The drain stops backfill, not the landing lane.
- **A job charged more than it weighs** (1.25 units weighed, 5.25 charged) still takes room the
  draining job counted on; these rules bound the harm but admission by weight is unchanged.
- **Estimates are often far too short** (145 of 308 overran). Backfill trusts a learned median;
  a margin or a higher percentile for backfill would lose fewer bets.
