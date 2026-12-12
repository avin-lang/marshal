# Units that match what a job holds

Branch `units-truth`.

## What was found

`marshal ls` showed jobs weighing under a unit beside USED figures above the machine's 18 cores
(`~0.75` and 25.4; 3 and 31.9). The event log of this machine settled what each figure was:

- **USED over-read.** Of 7014 recorded runs of 30 seconds or more, 1441 had a `peak_cores` above 18,
  the largest 20278. The processor time counted (`cpu_ms`) and the level held were inflated by the
  same samples, so learned units were too. Three causes, all in how one sample is compared with the
  one before:
  1. A process that replaces its program (`exec`) keeps its own processor time but has its reaped
     children's time start again from 0 (measured on this machine with `proc_pid_rusage`). The meter
     took any time going down for a new process with an old pid and counted **all** the process had
     ever used again in one second.
  2. `ps` lists the processes, then each is asked its times. A process that ended in between was
     kept at its listed time, as live, while its parent's reaped time already held all it ever used;
     nothing was taken off, so its whole life counted twice.
  3. A child that ended just after its parent was read had its credit applied to a sample in which
     the parent had not grown yet, where it was dropped; the next sample counted the child's whole
     life through the parent.
- **The marshal suite does not keep many cores busy.** `sh scripts/test.sh` uses 110 to 380 seconds
  of processor time over 17 to 24 minutes: 0.1 to 0.35 cores on average, with a build of a minute or
  so at the start. Its 25.4 was an over-read peak; its `~0.75` a live raise from a learned 0.25.
- **The level held did under-weigh skewed runs.** The 75th percentile of a run's levels falls below
  its mean when it is busy for under a quarter of its time: 1059 of the 7014 runs averaged a unit or
  more above what they held (a mean of 4 cores, held 1).
- **Admission does charge real use**: every sum admission takes goes through `chargeOf`, the more of
  what a job weighs and its level now. With the over-read, that charge was at times the whole
  budget for a job using one core.

## What was decided

1. **The two times of a process are compared apart.** Own time going down is a new process with an
   old pid (the old one is credited to its reaper as ended); reaped time alone going down is an
   `exec`, and counts only what was reaped since.
2. **A process that ended after the listing is left out of the sample** (`ESRCH`), so it is credited
   as the ended process it is. One that may not be asked (another user's) keeps its listed time.
3. **A parent is asked before its children**, and **credit the parent's growth has not matched is
   carried one sample**, then lapses.
4. **An interval counts no more than every processor busy for all of it**, so no level, peak or
   `cpu_ms` can exceed the machine whatever a sample reports. Not applied where a test's stand-in
   for `ps` gives the times.
5. **A run holds the more of its 75th-percentile level and its mean level.** Units are still learned
   from the 80th percentile of the last 10 runs' held levels, in quarters.
6. **`!` after USED (`ls`) and CORES (`top`)** where a job uses far more than it weighs: 2 units or
   more above and at least twice, the threshold the declared-units hint already uses. A running job
   is judged by its cores now, an ended one by the level it held. No column moves or widens.

7. **A recorded run that is over-read teaches no units.** A record is over-read when its
   `peak_cores` is above the machine's processors, or its `cpu_ms` is more than all of them busy for
   its whole `run_ms`. Its `held_cores` is left out of every key's cores when they are learned from
   the event log; its memory peak and duration still count. A key left under `learn_min_runs` is
   passed over as any untrusted key is, down to the class default. `memory.json` kept the levels
   without the fields that show the over-read, so it becomes version 6 and a file before that has
   all its cores learned again from the event log at the daemon's next start. A record written
   since cannot be over-read: decision 4 holds every interval, and so the peak and `cpu_ms`, to the
   machine. The test is of the machine the daemon runs on; under a test's stand-in for `ps` nothing
   is left out.

## Why

Weights exist so that the sum admitted is about what the machine will be asked for. A level no run
could have reached makes admission refuse work for nothing and teaches units from noise; a weight
below a run's own average makes the jobs admitted together ask for several times the budget, with
live charging only able to hold back the next start. The mean is the least a weight can be and
still add up; the percentile stays for steady runs, where it sits a little above the mean.

## Alternatives rejected

- **Only capping levels at the machine's cores.** It hides the over-read above 18 and leaves every
  double count below it, and the inflated `cpu_ms`.
- **Carrying credit until it is matched.** A child whose parent ended first is reaped by process 1;
  its credit would be taken off growth it has no part in for the rest of the run.
- **Learning from the peak, or from a high percentile (90th or more).** A suite that builds for a
  minute and waits for twenty would hold its build's cores for the whole run; live charging already
  covers the build while it lasts.
- **Learning from the busiest sustained window** (the highest level kept for `raise_after`). Same
  cost for runs that burst at the start, and one more quantity to record and carry over a restart.
- **Showing an ended job's held level in USED instead of its peak.** It would make UNITS and USED
  comparable at a glance, but changes what a documented column means.

## Review with the user

- Whether an ended job's USED should show the level held rather than the peak (the peak beside
  units learned from the held level is what made a 0.75-unit job look as if it used 25 cores; `!`
  now marks the real cases instead).
- A shell script's signature leaves its arguments out, so `sh scripts/test.sh cores` (2 minutes, one
  core) and the whole suite (20 minutes, a fifth of a core) learn units, memory and durations as one
  command. Not changed here.
- An over-read record below the machine's cores (a double count that stayed under 18) is not
  told apart and still teaches; it leaves as 10 new runs replace it. Commands whose runs `marshal
  clean` has trimmed from the event log start again from their class default.
- The suite's test daemons detach from the job (reparented to process 1 in sessions of their own),
  so what they and their jobs use is counted only where a sample caught them first. Not measured
  here how much that is.
