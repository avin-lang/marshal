# A deadline learned from other commands never stops a job sooner than its kind's default (branch `deadline-load`)

Settled on the user's delegation 2026-12-12. The report was that healthy jobs overrun their learned
deadline "often"; 0.4.10 answered with a tenth more on what is learned. The hypothesis this item
tested was that the deadline is wall-clock time learned on a quieter machine and that a loaded
machine makes a healthy job slower. The machine's own records do not support it; they point at
where the deadline was learned from.

## What was measured

From `~/.marshal/events.jsonl` on 2026-12-11 (18 processors; 18,773 jobs submitted, 144 `timeout`
events). `deadline_from`, `cpu_ms`, `run_ms`, `expected_ms` and `peak_cores` are in the ending
events from job 4,991 on; the 51 earlier timeouts carry no `deadline_from` and are left out.

Timeouts by where the deadline came from, against every ended job with that source:

| `deadline_from` | ended | timeouts | rate |
|---|---|---|---|
| `kind+project` | 1,254 | 26 | 2.07% |
| `norm+project` | 51 | 1 | 1.96% |
| `quick` | 3,117 | 34 | 1.09% |
| `given` | 4,862 | 22 | 0.45% |
| `none` (the kind's default) | 253 | 1 | 0.40% |
| `cmd` | 3,289 | 8 | 0.24% |
| `cmd+dir` | 906 | 1 | 0.11% |
| `overrun` | 17 | 0 | 0 |

Of the 36 timeouts on a learned deadline, 26 were learned from `kind+project`: the runs of other
commands of the job's kind in its project. In none of the 26 was the job's own command among the
runs it was learned from.

- **How far over.** The 36 ran from 2.3 to over 3,000 times the duration expected of them
  (`run_ms` over `expected_ms`); the smallest is 2.27. None is a near miss: a learned deadline is
  enforced at no less than 3.3 times the median of its runs.
- **CPU time against the runs learned from.** For the 29 whose history could be rebuilt from the
  log, the job had used from 1.7 to 1,840 times the median CPU time of those runs when it was
  stopped (median 19 times; none at or under 1.5). A starved job would show the same CPU time over
  more wall time. These were doing more work than the runs their deadline came from.
- **CPU share while running.** 35 of the 36 held at least 0.6 of a core for their whole run
  (`cpu_ms` over `run_ms`), and 17 held more than 2. The one below (0.15, an `sbt publishSigned
  sonatypeCentralRelease`) was waiting on the network, not on the processor.
- **Load.** The CPU time of marshal's other jobs over each run's span came to between 0 and 13.9
  cores; with the job's own, never over the 18 processors. Five of the 36 ran with nothing else of
  marshal's running. What ran outside marshal is not recorded.
- **Killed below the kind's default.** 20 of the 26 `kind+project` timeouts were stopped sooner
  than the default of their kind (20 minutes for a build, 45 for a test), most of them at 7.5 to 19
  minutes; three at 7.5 minutes, the floor enforced, having been taught by runs of seconds.
- **What they needed.** Nine of the 26 later succeeded as the same command in the same directory,
  each time under a `--deadline` given by hand, in 249 to 4,279 seconds.
- **How much a healthy job does slow down.** Among the commands with at least 5 successful runs in
  one directory and a median of 10 seconds or more (524 runs), a run's duration over its command's
  median is 1.42 at the 90th percentile and 2.91 at the 99th; 2 runs are over 3.3. Of the 24 such
  runs over 1.5 times the median that have CPU figures, 21 also used over 1.2 times the median CPU
  time, and 3 look starved (same CPU, 1.6 to 1.75 times the wall time). Load does slow a job, and
  by far less than the room a learned deadline already has.

## What was decided

- **`kind+project` never stops a job sooner than its kind's default.** Where the deadline that key
  teaches, as enforced (`deadline_margin`), is under the kind's default, the job has the default:
  `deadline_from` is `none` and it is enforced as it is, exactly as if nothing were learned. Where
  it is at or over the default, it stands as before, learned and widened. It is one comparison in
  `enforcedDeadline` (deadline.avin), the only place the daemon takes a job's deadline from.
- **Everything else is as it was**: the keys of the job's own work (`cmd+dir`, `cmd`,
  `norm+project`) shorten a deadline as before; a given `--deadline`, an amended one, the quick
  lane's cap, the 5-minute floor, the tenth, the margin and the rule for a run its deadline stopped
  are untouched. The expected duration and the ETA still read `kind+project` (`duration_from`), as
  a guess.
- **No clock that stops while a job is starved, and no stretch by load.** The records show no
  starved job among the timeouts.

## Why

A job's kind in its project is every script and gate of that kind there, work of every size: a
project whose builds are mostly seconds long taught a 7.5-minute deadline to a 30-minute gate
script the first time it ran. That is the same objection that already keeps a kind alone from
being learned from, one level down. The key still has a use, which is why it is kept: a project
whose work of a kind is long (a 50-minute gate in a kind whose default is 20 minutes) should not
stop its next new script at 20.

## Alternatives rejected

- *Stop a learned deadline's clock while the job is starved*, or *stretch it by the machine's
  slowdown.* Both answer a cause the records do not show, and both need a notion of the CPU a
  command normally holds, a second learned quantity beside the duration.
- *Learn the margin from the spread of the command's own runs.* The own-command keys time out at
  0.11% and 0.24%, below a given deadline's 0.45%; there is nothing there to fix, and the spread of
  `kind+project` is the spread of different work, which no margin describes.
- *Drop `kind+project` from the deadline chain.* It would also remove the case where it lengthens.
- *Hold `norm+project` to the default too.* It is the same script under another number (a train,
  a release gate), 51 jobs and one timeout, which ran 51 minutes against a 20-minute default; the
  default would have stopped it sooner.

## Review with the user

- **A hung job whose deadline would have come from `kind+project` is now stopped at its kind's
  default** (20, 45 or 30 minutes; 120 for a landing job) where it was stopped as early as 7.5
  minutes. That is when a job of a kind with nothing learned is stopped today; `--quiet-timeout`
  and `--deadline` are the tools for sooner. A hung job whose own command has run before is stopped
  when it is today.
- **Whether the "often" of the report is this.** 26 of the 36 learned timeouts are; the remaining
  ten (`cmd`, `cmd+dir`, `norm+project`) each ran at least 2.3 times what was expected of them, with
  more CPU time than their history, and read as jobs that grew or hung, not as a slow machine.
- **The defaults themselves.** Nine of the 26 are known to have succeeded later; four of those
  needed longer than their kind's default (1,751 to 4,279 seconds against a build's 1,200), and
  would still have been stopped, once, before the overrun rule gave the next run 1.5 times as long.
  Most were gate scripts that defaulted to kind `build`; a longer default for a build, or a kind
  for gates, is a separate question.
