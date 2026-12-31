# marshal

marshal runs the heavy commands of building, testing, benchmarking and releasing on one machine
without them fighting over it. Each command is a **job**. One daemon per user starts jobs while their
**memory** fits a budget (the machine's memory less 8G by default), keeps the rest in a queue ordered
by **level** and then by arrival, and stops a job that runs far past how long its work normally
takes. It **learns** each kind of work's memory and duration from its runs, so most jobs need no
sizing at all. marshal is written in [Avin](https://github.com/avin-lang/avin).

## Quick start for agents

Every heavy build, test or benchmark goes through marshal, under `caffeinate -dimsu` so the machine
does not sleep under it:

```
caffeinate -dimsu marshal run --dir ~/dev/sysl --owner sysl --kind compiler-gate --description "fix-x: parser tests" -- make test > ~/scratch/test.log 2>&1
```

- `--dir` is where the command runs (default: the current directory). Give it explicitly: an agent's
  shell may not be where it thinks.
- `--owner` is the project, `--kind` the type of work (the same kind for the same work every time),
  and `--description` says what this run is, for people. See [How marshal learns](#how-marshal-learns).
- Leave out `--mem` and `--deadline`: marshal learns them from the kind's earlier runs.
- After `--` comes the command, word for word; nothing after `--` is an option.

**Waiting for it.** `marshal run` waits: it prints `marshal: job 4384, log …/jobs/4384.log` on
standard error first, then, when the job ends, one result line, and exits with the job's own
status. Run it **in the background** with its output redirected, and let its exit be the one
notification; do not poll. An AI agent ends its turn after starting it: every poll (`marshal ls`,
`tail`, `sleep` loops) re-sends its whole context and learns nothing.

```
marshal: job 4384, log /Users/me/.marshal/jobs/4384.log
job 4384 exited 1 after 8.7s
```

A job queued with `marshal submit` (which prints just its id) is waited for with one `marshal wait
<id>`; `marshal wait --until job=3,4` waits for several. Killing a `marshal run` or `marshal wait`
does **not** stop the job: it belongs to the daemon. Stop a job with `marshal kill <id>`.

**Reading the result.** The job's output is in `~/.marshal/jobs/<id>.log`. A log can be megabytes;
read it by pattern, never whole:

```
marshal grep 4384 "FAIL|error|passed|failed" -n -m 40
marshal grep 4384 "error" -C 3 --last 500
marshal tail 4384 -n 30
```

**Seeing the machine.** `marshal ls` lists the jobs and why each queued one waits; `marshal status`
shows the memory in use and the machine's pressure; `marshal top` is the live view, for people.

## How marshal learns

marshal reserves each job's memory, and sets its deadline, from earlier runs of the same work. A job
is described by three names, each with one purpose:

| Name | What it is | Example |
| --- | --- | --- |
| `--owner` | the project or release the work is for; `kill --owner` and `reserve` act on it. Default: the first directory under `~/dev` (config `projects`) that the job's `--dir` is in | `sysl`, `fettle` |
| `--kind` | the type of work, **the same kind for the same work every time**. With the owner it is what marshal learns from | `compiler-gate`, `stage2-build`, `train` |
| `--description` | describes this one run for people. It may differ every run and is never learned from | `ip3 helpers, 4 files` |

- **One kind, one size.** `marshal --help` opens with this advice. A kind that mixes sizes reserves
  for its largest run every time; `marshal kinds` flags it (`varies 1.1G–71G: split it`), and the
  answer is a subcategory per size.
- **Start a new kind only when the size really differs.** A kind may have one subcategory level,
  `gate/full` and `gate/one-file`; a second `/` is refused. A new subcategory starts from the
  highest recent peak of its family (the parent's own runs and every subcategory's); after its first
  run it uses its own record. The parent learns only from jobs submitted with the bare parent kind.
- **Anything instance-specific (a ticket, a branch, a file list) goes in the description, never in the
  kind.** A kind that changes every run never learns anything.
- **Without `--kind`** a job learns under its exact command and its place: inside a git repository
  the repository and the path within the worktree (so every worktree of one repository shares it),
  outside one the directory.
- A kind the owner has never used prints one line on standard error, naming what the owner already
  has, so the next submission can reuse one:

  ```
  marshal: new kind "ip3-group" for owner sysl (reserving 8G until learned); known: compiler-gate 25G ~6m, gate 14G ~1m
    same work? reuse its kind; a different size? use kind/sub (marshal --help)
  ```

- `marshal kinds [--owner o]` lists each learned kind with its reservation, typical duration, run
  count and spread, its subcategories indented under it:

  ```
  KIND           RESV  TYPICAL  RUNS  SPREAD
  compiler-gate  25G   ~6m      3     -
  gate           14G   ~1m      6     1G–21G
    gate/full    32G   ~10m     1     -
  kind gate varies 1G–21G: split it (gate/…)?
  ```

  A kind whose recent peaks spread widely (over at least 5 of the last 10 runs, the highest at
  least 4× the lowest and at least 2G above it) is flagged there and on every submission of it.
  Until it is split, its reservation follows the high end and each run settles below it (see
  below), so a mixed kind wastes room only until a run settles, and is never unsafe.

**What is learned.** For each key, the last 20 runs' peak memory, average memory, peak cores (shown, and counted by the CPU check
until a run is measured) and successful durations. A run counts when it exited (at any status) after at least 10s. A run that was
killed, preempted, evicted or timed out counts only as a lower bound, when its peak is above the
reservation. The reservation, from the last 10 peaks:

```
no runs   : default_mem (8G)
1–2 runs  : max(peaks) × 1.5, at least max + 1G
3–4 runs  : max(peaks) × 1.25, at least max + 512M
5+ runs   : p90(peaks) × 1.25, at least p90 + 512M   (p90 interpolated: of ten, the ninth
            plus a tenth of the way to the highest)
then      : rounded up to 256M, capped at the budget; --mem replaces it for this job (below)
```

So one big run among ten adds a tenth of its excess (nine 1G runs and one 20G reserve 3.75G, not
25G), and a spike is forgotten after 10 runs. A peak above the reservation raises the next run's
reservation at once.

**Runs too short to count.** marshal measures every 2s, so a run of a formatter or a linter may end
before it is measured at all. A run that exited 0 in under 10s is a short run. Until its key has a peak
to go by, 5 short runs or more make it reserve 1G instead of `default_mem`, or, where one of the last 10
was measured using more, that peak × 1.25 and at least 512M more. `marshal kinds` shows such runs as
`6 short` and names a kind none of whose recent short runs was measured. The first run that counts
replaces them. After that a short run teaches only a peak above the reservation.

`--external` jobs reserve exactly `--mem` and are never learned. What is
learned is kept in `memory.v7.json`.

**What a running job holds.** A job holds its reservation (its `--mem`, learned, or `default_mem`)
only until its memory settles: after `settle_window` (30s), once its peak has grown under 10% over
the last three 2s samples. From then on it holds twice its peak so far (1.1 times for a well-known
kind: at least 5 counted runs, peaks not spread widely), at least 1G, following the peak upward and
never falling; a job never holds more than its `--mem` or learned reservation, and is charged what it
measures if it goes past that. So a broad kind's small runs free their room within
a minute. `marshal audit` counts settled jobs that grew past what they settled at and were then
stopped (`settled then grew`).

**`--mem` is a ceiling and a first estimate, not a fixed hold.** A job of a well-known kind is booked
as below with a `--mem` or without one, but never above it. Any other job holds its `--mem` until it
settles, so a size guessed too high costs room only until then. Only `--external` and
`--exclusive` jobs, and a job marshal evicted, hold exactly what they reserve all their run.

**A well-known kind is booked below its peak.** Most runs use far less on average than at their peak,
so once a well-known kind has also learned its runs' average memory (from its next counted run), its
jobs are admitted at, and hold, `average + (peak − average) / 2`: each figure the p90 of the last 10
runs, the result rounded up to 256M and never above the reservation. A kind averaging 0.8G with a
2.1G peak books 1.5G. While the job runs it holds at least 1.1 times what it uses now, so the hold
follows its use up, and back down to the booking. More jobs run at once this way, and now and then
their peaks coincide; **eviction** (below) is what protects the machine then. Jobs with `--external`
or `--exclusive`, and kinds with few runs or widely spread peaks, are never booked.

**Room for what running jobs have not used yet.** A job starts only where the machine's available
memory covers it, `mem_floor`, and room for what the running jobs hold and have not touched. Jobs
seldom all reach their holds at the same moment, so that room is pooled: the largest untouched hold
in full, and half of the others together. Whichever one job grows to its hold finds its room; if
several do at once, eviction protects the machine. The memory budget counts running jobs the same
way: what they are measured using, and that pooled room. A job not measured yet (its first seconds)
is counted at its whole hold, so jobs submitted together never start with more reserved than the
budget. `marshal status` shows both figures: `counted`, against the budget, and `reserved`.

**A job whose memory is quiet counts for less.** Once a job has gone 15 minutes without a new peak,
the budget counts what it uses and a quarter of the rest of its hold, whatever the other jobs hold. A
new peak is a measurement above the last one by more than 5% and more than 64M; it brings the full
count back at once, and the 15 minutes start again. A job is never counted below what it uses. Time in
which nothing was measured (the machine slept) does not count, and after a daemon restart each job is
watched for 15 minutes afresh. `--external` and `--exclusive` jobs are never quiet. What a job holds,
the room kept in the machine's real memory, eviction and the memory limit are the same for a quiet job
as for any other.

## Install

With Homebrew:

```
brew install avin-lang/tap/marshal
```

From source, with an Avin compiler on your `PATH`:

```
git clone https://github.com/avin-lang/marshal
cd marshal
avin build . -o marshal
```

## Commands

`marshal --help` opens with how marshal learns, then lists every command; `marshal help <command>`
(or `marshal <command> --help`) describes one. A bare `marshal` prints the usage on standard error
and exits 2. A removed or unknown option or command exits 2 with a pointer to `marshal --help`.

| Command | What it does |
| --- | --- |
| `submit [options] -- <command…>` | queues a job; prints its id |
| `run [options] -- <command…>` | submits and waits; exits with the job's status |
| `wait <id>` | waits for the job; prints its result line; exits with its status |
| `wait --until <condition> [--timeout t] [--since t]` | waits for an event ([Waking on events](#waking-on-events)) |
| `ls [--json] [--running] [--queued] [--ended] [--owner o] [--level l] [--kind k]` | the jobs, and why each queued one waits |
| `status [<id>] [--json]` | the memory budget, the machine and the queue; or one job |
| `kill <id>` / `kill --owner o` / `--description text` / `--all` `[--include-critical]` | ends a job's whole process tree, or every job selected; critical jobs only with `--include-critical` |
| `hold <id>`, `release <id>` | keeps a queued job from starting, in its place; lets it start again |
| `pause`, `resume` | holds the whole queue (running jobs go on), and releases it |
| `reserve --owner o --for t [--mem size \| --alone]`, `unreserve` | [a reservation](#reservations) for one owner's work, at most 24h: of the whole machine, of a share, or, with `--alone`, with no other owner's job starting |
| `amend <id> [options]` | changes a job in place ([Amending and rerunning](#amending-and-rerunning)) |
| `rerun <id> [--quick-anyway]` | submits an ended job again; prints the new id |
| `tail <id> [-f] [-n lines]`, `grep <id> <pattern> [options]` | read a job's log ([Reading logs](#reading-logs)) |
| `history`, `stats`, `kinds` | what ran, and what is learned ([Records](#records-history-stats-kinds)) |
| `events [--follow] [--since t] [<filter>]` | the event log as JSON lines |
| `polite [<fraction> \| off]` | [polite mode](#polite-mode) while you work on the machine |
| `clean [--older-than t] [--keep n] [--dry-run]` | removes ended jobs' logs ([Marshal's home](#marshals-home-and-configjson)) |
| `top` | the live view ([marshal top](#marshal-top)) |
| `stop [--wait \| --force]`, `restart [--wait \| --force]` | stops the daemon, or makes it the marshal installed now, keeping its jobs |
| `version`, `daemon` | the version, platform and containment; the daemon in the foreground |

### Options of submit and run

| Option | Meaning |
| --- | --- |
| `--critical`, `--urgent`, `--low` | the job's [level](#levels-borrowing-and-preemption); normal by default |
| `--owner <name>` | the project the work is for |
| `--kind <k>` | the type of work; with the owner, what marshal learns from |
| `--description <text>` | a note for people about this run: one line, at most 80 characters |
| `--mem <size>` | the most it holds (`20G`, `512M`): held until its memory settles, or, for a well-known kind, booked below it ([how](#how-marshal-learns)); still learned from |
| `--mem-limit <size>` | stops it for good once it uses more than this; books nothing (default: [set from what it is expected to need](#memory-limits)) |
| `--keep-children` | leaves alone what its command leaves running when it ends ([Leftover processes](#leftover-processes)) |
| `--quick` | for a job that ends within 2 minutes: it goes ahead of the other waiting jobs of its level and is stopped at 2m ([Quick jobs](#quick-jobs)) |
| `--quick-anyway` | `--quick`, though marshal has learned that the kind runs longer |
| `--exclusive` | reserves the whole budget: starts once nothing runs, and nothing starts beside it (benchmarks) |
| `--quiet-load auto\|<n>` | with `--exclusive`: once it would start, waits for the 1-minute load average to stay under `n` for 30s, and records the run's load (see Benchmarks) |
| `--quiet-wait <t>` | the longest `--quiet-load` waits (default `10m`); then it starts, marked noisy |
| `--external` | its work runs outside its own processes (`docker run`, a VM): it reserves exactly `--mem`, which it must give, and is never learned from |
| `--deadline <t>` | stops it after `t` (`90s`, `30m`, `2h`; a bare number is minutes) |
| `--quiet-timeout <t>` | stops it once its log has been silent for `t` |
| `--dir <d>` | the directory it runs in |
| `--after <ids>`, `--after-ok <ids>` | waits until jobs `ids` (`3,4`) have succeeded; cancelled if one did not |
| `--after-any <ids>` | waits until they have ended, however |

**What a job's environment holds.** The submitter's environment, plus three variables marshal sets
(and which replace any of the same name the submitter had): `MARSHAL_JOB` (the job's id),
`MARSHAL_HOME`, and `MARSHAL_MEM_BYTES`, the memory reservation the job was admitted with, in decimal
bytes: `--mem` where given, else what marshal learned for the kind, else `default_mem`. A tool that
runs parallel children (a build, a test suite) can cap them by it. It is the reservation at the job's
start; a job that is requeued or preempted and starts again gets the one it is readmitted with, and
`marshal amend` or settling afterwards does not change it.

### Exit statuses

`wait` and `run` exit with the job's own status; 128 + the signal for a job ended by a signal; 124
for a deadline or quiet timeout; 137 for a job evicted or out of memory for good, stopped at its
memory limit (`memlimit`) or as a `runaway`; 143 for a kill;
125 for a job lost with its daemon; 126 for a job cancelled because a job it waited for failed.
marshal's own failures (a bad command line, an unknown job, no daemon) exit 2.

## Levels, borrowing and preemption

Every job has a level, `critical > urgent > normal > low`. The queue's order is level first, then
arrival: **first come, first served within a level**. `--critical` is for merge trains and patch
releases; `--low` for work that may wait (it never ages into normal, and runs at nice 19) and that an
urgent or critical job may stop.

A job starts when its reservation fits the budget beside what running jobs are counted at
(their use and the pooled room for the rest of what they hold, above), and the machine's own free
memory has room for it plus `mem_floor`.
When the first job in order does not fit, later jobs that do fit may still start, as **borrowers**:
`ls` shows them `borrowing`. The moment the job they passed would fit without them, marshal
**preempts** borrowers to make room, a lower level's before a higher's, and within a level those whose
going throws away the least work (the time they have run, counted again for each time they were
stopped before). It ends each with SIGTERM to the whole job, SIGKILL after `preempt_grace`, and puts it
back in the queue in its original place. The room is held for the waiting job (`nominated`) so nothing
else takes it.

**An urgent or critical job that does not fit also stops low jobs**, borrowers or not, whenever they
started: only where that makes it fit, only as many as it needs, and those that lose the least work. They
are queued again and run from the start; while one waits its WHY ends `; preempted for #12`.

A borrower that has run for five minutes is left to finish by a job of its own level until that job has
waited 30 minutes; its WHY then ends `; lets #12 finish until it has waited 30m`. A job of a higher level
does not wait for that, nor does the reserving owner's job for another owner's borrower of its level. Where
another owner's reservation kept the job out, the 30 minutes count from when it last did, and the WHY ends
`until it has waited 30m since a reservation kept it out`.

A preempted job may use spare memory again on the same terms as a new one: it borrows past a job that
waits, and may be stopped again. A job stopped three times is stopped no more, so it starts only where the
largest job waiting ahead of it would still have room beside it. Where it fits but must wait for that, no
job of a lower level starts either.

**A normal, urgent or critical job that started normally is never killed to make room.** Only borrowers
and low jobs are preemptible, and a job is preempted at most three times: after that it starts as a job
that cannot be (under another owner's reservation, as [below](#reservations)). Nothing decides on a guessed duration: only on the
order, the memory, and how long a job has run or waited so far.

**Runaways.** The machine is short of memory when its pressure is above normal, when it is in danger
(below), or when marshal's running jobs are measured using more than the budget together. marshal then
first stops a job that two measurements in a row found using 2.5 times what it is expected to need
([Memory limits](#memory-limits)) and at least 5G more: the furthest over first, a critical one only
where no other is, one every `evict_interval`. It ends as `runaway` and is not requeued. On a machine
with room such a job is left alone, up to its memory limit.

**Eviction.** The machine is in danger when its memory pressure is critical, when free memory falls
below `kill_floor`, or when pressure is `warn` with free memory below `mem_floor`. marshal then evicts
its **youngest** jobs first (the least work lost), as many as it takes for their measured memory to
bring free memory back to `mem_floor`, and spares any that turn out not to be needed. A critical job
goes only when all the others together are not enough, and take-slot's runs never do. Each gets
SIGTERM, then SIGKILL after `preempt_grace` (at most 5s here). While evicted jobs are still stopping,
their memory counts as freed, and no new round begins within `evict_interval`.

An evicted job goes back in the queue in its place and waits until its whole reservation fits (not its
booking; raised to its peak × 1.25 where that is more), and holds it all its next run. Its WHY says
so. A fourth eviction ends it (`evicted`). `marshal audit` counts these evictions and the run time they
lost. While pressure is `warn` nothing starts.

**The CPU check.** Nothing reserves CPU, but a normal or low job does not start while marshal's
running jobs are measured using `cpu_limit` cores (by default the machine's logical cores): too many
busy cores only make every job slower. A job counts what it was last measured using; until its first
measurement (about 2s), its kind's learned peak cores, or the whole limit if nothing is learned, so
one pass never starts a burst of jobs nobody has measured. Urgent and critical jobs ignore the check,
and it never stops a running job. It holds every normal and low job alike, so the order is kept: the
first of them starts first once cores free up. Its WHY reads `blocked (cpu: 19.2 of 18 cores busy)`.

## Quick jobs

A job that ends within two minutes, such as one test file or a small build, is submitted with
`--quick`:

```
marshal run --quick --owner sysl --kind filtered-test -- sysl test compiler --file tests/lexer.sysl
```

- It goes ahead of the other waiting jobs of its level, and may start beside a large job that waits.
- Its memory counts like any other job's: it never starts where it does not fit.
- At most two quick jobs run at once, over all owners and levels (`quick_slots` in config.json). One
  beyond that waits, `both quick slots are taken`; it keeps its place and holds back no other job.
  Among those of one level the owners take turns.
- It is stopped at two minutes, whatever it is doing, exits 124, and says so: `job 12 after 2m was
  stopped at the 2m limit of a quick job; submit it again without --quick`. A longer `--deadline` is
  refused, as is `--exclusive`.
- It is never preempted. In danger it is evicted as any job is.
- It delays a waiting job by at most those two minutes. Once only quick jobs stand in the way of the
  first waiting job, of any level from theirs up, its room is held for it and no further quick job
  takes it.
- A kind that marshal knows runs longer (its last run was stopped at two minutes or later, or it
  typically takes longer over three clean runs or more) is refused; `--quick-anyway` insists.

`marshal amend <id> --quick` makes a job that has not started a quick one. `ls` shows a quick job's
LEVEL as `normal quick`, `top` its STATE as `quick`; `status` counts them
(`quick: 2 of 2, 5 waiting`); `stats` and `audit` give how long quick jobs waited.

## Benchmarks

`--exclusive` keeps marshal's other jobs away, but not a bare build, an IDE or Spotlight. Add
`--quiet-load auto` (or a number) and the job, once it would start, waits until the 1-minute load
average has stayed under the threshold for 30s (`quiet_settle`); `auto` is one load per performance
core. The jobs behind it wait too, since they would only add load, and the wait is bounded: after
`--quiet-wait` (10m) it starts anyway. Its WHY meanwhile reads `waiting for quiet (load 18.2 > 6, 3m
of 10m)`. During the run the load is sampled every 2s, less what the job itself keeps busy, and the
run is marked **noisy** where that other load went over the threshold, or where it started at the
end of its wait. The verdict is the ended job's WHY in `ls` (`noisy: other load mean 9.1 > 6`), the
end of `run`'s last line, `load` in `--json`, and the last line of its log:

```sh
marshal run --exclusive --quiet-load auto --owner sysl --kind bench -- ./bench.sh
```

## Reservations

`marshal reserve --owner o --for t` declares a window for one owner's work, such as a release (at
most 24h; it ends by itself, or with `unreserve`). While it stands, every job of another owner that
starts starts as a borrower, so the reserving owner's jobs preempt those of their own level or a lower
one when they need the room. **The levels hold under a reservation too:** the owner's low job never stops
another owner's urgent or normal job. It waits, its WHY says for which, and jobs of a higher level than
its own go on starting meanwhile. Work that must not wait for others' normal or urgent jobs is given that level. The
machine stays busy between a release's jobs. Jobs already running when the window opens finish normally,
unless they are low and an urgent or critical job of the owner needs their room. Another owner's job
stops none of the owner's jobs but a borrower that started past it.
A job the owner's work preempted borrows again wherever a new job would. A job
stopped three times starts once it fits with the room every waiting job of the owner of its level or a
higher one needs still free, and is not stopped again, so an owner's job may wait for it.

With `--mem`, only that much is reserved:

```sh
marshal reserve --owner rel --for 6h --mem 20G
```

The owner's jobs that fit in the 20G go first and stop what borrowed it, but nothing of a higher level
than their own. The rest of the budget is
shared as if nothing were reserved, by the owner's further jobs too. What the owner leaves unused is lent:
another owner's job that does not fit in the rest starts there as a borrower, stopping borrowers of a lower
level than its own where that makes it fit. The owner's jobs beyond the 20G are borrowers like any other, but no
job of another owner stops one of those that fill the share, as that would only give the share its room back. Give `reserve` again to
change the size or the time of a reservation in place; without `--mem` it is for the whole machine.
`status` and `ls` say which: `reserved for rel, 5h left` or `20G reserved for rel, 5h left`.

With `--alone`, no other owner's job starts at all while the reservation stands, not even as a borrower,
however much room there is:

```sh
marshal reserve --owner rel --for 3h --alone
```

That holds for every level, critical included, and for `--quick`. Other owners' queued and new jobs wait
in their places and start by the usual rules once the reservation ends: its time is over, `unreserve`, or
`reserve` given again without `--alone`. Jobs already running go on; none is stopped to clear the machine.
The owner's own jobs are admitted as under a plain reservation. A job that waits says so in its WHY, `the
machine is reserved for rel alone, 2h41m left`, and `run`, `submit` and `rerun` print it as they queue
one. `status`, `ls` and `top` read `reserved for rel alone`. `--alone` means the whole machine, so it is
refused with `--mem`. It is a rule for marshal's jobs: the runs of
[take-slot.zsh](#sharing-the-machine-with-take-slotzsh), which marshal does not start, are not held by it.

## Reading the queue

`marshal ls` lists the jobs queued and running, then every job that ended in the last hour (at least the last 10): ID, OWNER, KIND, LEVEL, STATE,
RESV (its reservation), MEM (measured now), ELAPSED, DESCRIPTION and WHY. A queued job's WHY says
why it has not started:

| WHY | Meaning |
| --- | --- |
| `blocked (needs 20G, 12G free)` | its reservation does not fit the budget beside what runs |
| `blocked (machine: 6G free)` | the budget has room, but the machine's free memory does not |
| `blocked (needs 20G, 12G free); lets #31 finish until it has waited 30m` | it could preempt #31, but #31 has run long and is left to finish until then |
| `blocked (needs 9.0G, 2.0G free); waits for #31 (sysl, urgent), of a higher level` | a job of the owner of a [reservation](#reservations): #31 borrows the room it needs, and it may not stop #31 |
| `blocked (cpu: 19.2 of 18 cores busy)` | a normal or low job: marshal's running jobs use `cpu_limit` cores; `; #12 not measured yet` names a job counted at the whole limit until it is measured |
| `behind #12` | a job ahead of it waits and holds it back |
| `nominated (preempting #31)` | room is held for it while the jobs it preempted stop |
| `preempted 3 times; waits while #12 (sysl) waits` | it was preempted (or `evicted`, or `stopped` where it was both) as often as a job may be and will not be stopped again; it would take room that a job waiting ahead of it needs, so it waits; #12 is the first of those |
| `…; preempted for #12` | it ran, and was stopped to make room for #12; what it waits for now comes first |
| `nominated (after quick #32, at most 2m)` | room is held for it until those [quick jobs](#quick-jobs) end; no other takes it |
| `both quick slots are taken` | a [quick job](#quick-jobs): as many quick jobs run as may at once; it holds back no other job (`all 3 quick slots are taken` where `quick_slots` is 3) |
| `preempted 3 times; starts once it fits beside sysl's 2 waiting jobs (31G)` | the machine is reserved for sysl; this job will not be stopped again, so it starts only once those jobs' room stays free beside it |
| `blocked (needs 12G, 6.0G free; 20G kept for sysl)` | the free room leaves out what a [reservation](#reservations) of 20G still keeps for sysl |
| `cannot fit beside the 20G reserved for sysl (needs 40G); borrows what sysl leaves unused` | it is larger than all the reservation leaves; it starts when sysl uses little enough of its share, stopping borrowers of a lower level for that where it can |
| `the machine is reserved for avin alone, 3h12m left` | a [reservation](#reservations) made with `--alone`: no other owner's job starts until it ends, whatever room there is |
| `pressure (warn)`, `pressure (critical)` | the machine's memory pressure holds every start |
| `evicted under memory pressure after 12s; waits until its 3.0G fits: blocked (machine: 2.5G free)` | it was evicted to protect the machine, and waits until its whole reservation fits; what blocks it now follows the colon |
| `disk low` | free disk is under `disk_min` |
| `exclusive #7 running`, `exclusive: 3 running` | an exclusive job runs, or this exclusive job waits for the machine to empty |
| `waiting for quiet (load 18.2 > 6, 3m of 10m)` | a `--quiet-load` job waits for the load to settle (Benchmarks) |
| `after #5` | it waits for job 5 (`--after`) |
| `held`, `queue paused` | held by hand, or the whole queue is paused |
| `polite: blocked (…)` | it does not fit the polite budget |
| `starting` | it starts on the next pass |

A running job shows `borrowing` where the job it passed may preempt it; a low job may be preempted for an
urgent or critical one whether it shows that or not. `ls --json` and `status --json` print the
protocol's own objects (`protocol/protocol.avin` documents every field).

## Deadlines

A job without `--deadline` gets one learned from its key's last 10 successful durations:

```
3+ runs   : max(10m, 3 × median, 1.5 × max)
1–2 runs  : max(30m, 4 × max)
no runs   : default_deadline (2h)
after a timeout: at least 1.5 × the deadline hit, until a success; at most 24h
```

At its deadline a job gets SIGTERM to its whole tree and SIGKILL after `kill_grace` (outcome
`timeout`, exit 124). `--quiet-timeout` stops a job the same way once its log has been silent that
long (outcome `quiet`). A duration only ever sets this limit and the ETA; it never orders or admits a
job.

## Memory limits

Every job has a memory limit too, whatever the machine's state:

```
expected : the most of its --mem, what its kind reserves and its kind's highest recent peak;
           --mem alone for a kind with no runs, default_mem (8G) with neither
limit    : --mem-limit, else 3 × expected and at least 10G more; never over the budget
```

A job measured using more, its children counted, gets SIGTERM and SIGKILL after `preempt_grace` (at
most 5s). It ends as `memlimit` (exit 137) and is not requeued, as it would do the same again. Its log
and its WHY in `ls` say what it used, what it had booked and which `--mem` to submit it with if it
really needs that much. Memory is measured about every two seconds, so a job that grows by 1G a second
can pass its limit by some gigabytes before it is stopped. The limit is set at the submission;
`marshal amend <id> --mem-limit <size>` changes it, on a running job too.

A run stopped for its memory (`memlimit`, `runaway`) teaches its kind at most twice what the kind
reserves now, and a kind with no peak yet nothing.

## Leftover processes

When a job's command ends, whatever it left running is stopped: SIGTERM, then SIGKILL after
`preempt_grace`. The job is `stopping` until those processes are gone, and their memory counts as its
own; it then ends with its command's exit status and run time. Its log and a `leftovers` event name
each one (pid, command, memory). `--keep-children` leaves them running, no longer measured or counted.

marshal knows a job's processes by pid and start time, as it last measured them (about every 2s), so a
process that has since taken the number of one of them, or of its group, is never measured or signalled.
A process that moved to a group of its own and lost its parent before a measurement found it is not
seen, and is left running.

## Polite mode

`marshal polite` makes marshal admit jobs against three quarters of its memory budget while you work
on the machine (`marshal polite 0.5`, `marshal polite 3/4`); `marshal polite off` gives it all back.
Running jobs go on; a job bigger than the polite budget waits (`polite: blocked …`). Each prints the
state it leaves: `marshal: polite ¾: 42G of 56G memory`. `status` shows it.

config.json's `polite_schedule` makes marshal polite by the clock, in local time:

```
"polite_schedule": [{"days": "mon-fri", "from": "08:00", "until": "16:05", "fraction": 0.75}]
```

`days` are names and ranges (`mon-fri`, `sat,sun`), every day where left out; a window whose
`until` is before its `from` runs overnight. A setting made by hand inside a window holds until the
window ends; one made outside every window holds until the next window begins.

## Reading logs

Every log begins with one line naming the job, its owner and its directory; the job's output follows.
`marshal tail <id>` prints the end (`-n <lines>`), and `-f` follows it until the job ends. `marshal
grep <id> <pattern>` prints only the matching lines, reading the log a line at a time. Both read the
file directly, on a running or an ended job, with no daemon needed.

| grep option | Meaning |
| --- | --- |
| `-i` | upper and lower case are the same |
| `-F` | the pattern is literal text, not a regular expression |
| `-v` | the lines that do not match |
| `-n` | each line's number: `N:` for a match, `N-` for context |
| `-c` | only the number of matching lines |
| `-m <n>` | stop after `n` matching lines |
| `-A <n>`, `-B <n>`, `-C <n>` | lines after, before and around each match |
| `--last <n>` | search only the last `n` lines |

`grep` exits 0 when a line matched, 1 when none did, 2 on an error. `--` ends the options, for a
pattern that begins with `-`. Patterns are extended: write `a|b`, not `a\|b`. A search that finds
nothing with an operator escaped that way says so in one line on standard error.

## Records: history, stats, kinds

`history` and `stats` read the event log (`events.v7.jsonl`) directly, so they need no daemon.

- `marshal history` lists ended jobs, newest first: ID, OWNER, KIND, LEVEL, OUTCOME (`ok`, `failed`,
  `signal`, `killed`, `timeout`, `quiet`, `evicted`, `oom`, `memlimit`, `runaway`, `cancelled`, `lost`), EXIT, DURATION,
  PEAK, ENDED and DESCRIPTION. `--failed` keeps the jobs that did not exit 0; `--limit n` (20).
- `marshal stats` has one row per learning key, `owner/kind` or the command for a job without a
  kind: RUNS, OK (the share that exited 0), P50, P90 and MAX of the run times, TIMEOUTS, and PEAK
  P50 and PEAK MAX; where any had [quick jobs](#quick-jobs), also QUICK (how many) and QUICK WAIT
  P50 and MAX.
- Both take `--owner`, `--kind`, `--level`, `--description <text>` (contained), `--since <t>` (`90m`,
  `2h`, `3d`, `1w`, or a local date `2026-11-07`, `2026-11-07T14:30`) and `--json`.
- `marshal kinds` lists what is learned ([How marshal learns](#how-marshal-learns)).

## Auditing the scheduler

`marshal audit [--since <t>] [--json]` judges how the daemon scheduled from the event log alone (no
daemon is needed): the order starts took, how long each level waited, how well reservations matched
peaks, what the daemon stopped itself, and how jobs ended. It reads `events.v7.jsonl` and, where one
exists, the rotated `events.v7.1.jsonl` before it; the window is since the daemon last started unless
`--since` says otherwise. A log from an older marshal reads too: a line the report would use that the
log does not carry falls back to what it said before.

What lets it name a cause, not only an outcome:

- **Machine waits.** The daemon writes a `sample` event every 10 seconds (about 200 bytes, a few MB a
  day): memory available, pressure, swap, compressed memory, what marshal's jobs hold and are measured
  using, memory used outside marshal, and each running job's bytes. For jobs that waited on the live
  reading (`machine`), audit uses the nearest sample to say whether memory used outside marshal or
  the room kept for marshal's own untouched holds kept them out (`machine waits: 3 (memory used outside
  marshal 2, ...)`). A `waiting` event carries the same admission numbers a `started` event does, `untouched`
  (all the running jobs hold and have not used), `kept` (the pooled room kept for it) and `counted`
  (what the budget counts the running jobs at) among them.
- **Kills.** A `killed` event says its `cause`: `kill` (`marshal kill <id>`), `kill_many` (`--owner`,
  `--description`, `--all`), `stop_force`, `terminated` (the daemon was told to end) or `restart` (the
  stop began under an earlier daemon image), with `by_pid` for the asking process and `was`, the state it
  was killed in. A kill of a job that never ran (`queued`, `held`, `waiting`) and one by `stop_force` or
  `terminated` end with code 0, which is what `code 0` kills in a log are; audit's `kills` section counts
  them apart. A job evicted to protect the machine says `cause` `protect` on its `stopping` event, and
  the section counts those with the run time they lost (`protect: 3 evicted in danger (jobs 12, 14, 15),
  1m lost`). A preempted job's event names the job it was preempted for (`by`); audit reports
  one that job had no right to stop.
- **Order.** A `started` event lists the jobs it passed over (`passed_over`: id and why-kind of each
  eligible job of a higher level or an earlier submission left queued), so a "fitted" inversion says
  what the daemon thought held that job back.
- **Rotation.** `events.v7.jsonl` is renamed to `events.v7.1.jsonl` (replacing an older one) when it
  passes 64 MB. `history`, `stats` and `events` read the current file only.

## Amending and rerunning

`marshal amend <id> [options]` changes a job in place, so a slip costs neither its place in the queue
nor, for a running job, its work:

```
$ marshal amend 4991 --deadline +60m
marshal: job 4991 amended:
  deadline 26m28s → 1h26m28s
```

| Option | Not started | Running |
| --- | --- | --- |
| `--level <l>` | yes, in its place by arrival | yes: it changes whom it is preempted before (a low job by any urgent one); critical is evicted last |
| `--deadline <t>`, `--deadline +<t>` | yes | yes, if still ahead of it (a quick job's: at most 2m) |
| `--quick`, `--quick-anyway` | yes | refused |
| `--description <text>` | yes | yes |
| `--mem <size>` | yes | lower only, and no less than it uses now |
| `--mem learned` | yes: drops a given `--mem` for the learned size | the same, where that lowers it |
| `--mem-limit <size>` | yes | yes, if more than it uses now |
| `--after`, `--after-ok`, `--after-any <ids>` | yes (`none` for none; not while held) | refused |

A running job that asked for far more memory than it uses can give some back: `marshal amend <id>
--mem 6G` lowers its reservation, and waiting jobs that now fit start at once. More than it has, or
less than it uses now, is refused with both figures, as is a job started seconds ago and not measured
yet. The memory limit it started with stays, unless `--mem-limit` is given. `--mem learned` is refused on a
running job when nothing is learned of its kind, and `--external` jobs keep their size.

Every value is checked before any is applied, so a refusal (exit 2) changes nothing. Each amend is
logged as an `amended` event with each change's `from` and `to`. An ended job is not amended:
`marshal rerun <id>` submits it again, with its command, directory, environment, level, owner,
kind, description, and the memory, memory limit and deadline it was given or amended to.

## Waking on events

A program that wants to resume when something happens runs one blocking command in the background:

```
$ marshal wait --until idle
$ marshal wait --until job=14,15
$ marshal wait --until ended:kind=gate,outcome=failed --timeout 30m
$ marshal events --follow critical-done
```

| Condition | Met when |
| --- | --- |
| `idle` | nothing runs or waits; at once if so (`wait` only) |
| `job=<id>[,<id>…]` | every one of those jobs has ended; at once if all have (`wait` only) |
| `ended`, `failed` | a job ended, however; or any way but exiting 0 |
| `critical-done` | a critical job ended |
| `submitted`, `started`, `ready`, `held`, `released`, `amended`, `stopping`, `preempted`, `requeued`, `evicted`, `oom`, `memlimit`, `runaway`, `timeout`, `quiet`, `killed`, `cancelled`, `lost`, `finished`, `leftovers` | that event |
| `any` | any event (`events` only) |

Filters follow a colon, joined by commas: `kind=<k>`, `level=<l>`, `outcome=<o>` (endings only), and
`description=<text>` (last; it takes the rest). `wait --until` prints the event that met the condition as
one JSON line and exits 0, or 124 at `--timeout`. `events` prints every logged event its filter
passes; `--follow` goes on until killed. `--since` looks back from a job id, a time ago (`10m`), or
`@<milliseconds>`.

## marshal top

`marshal top` is the live view for people: meters for the memory counted, reserved and available on
the machine, the jobs, and the selected job's log. `h` lists its keys: the arrows, PgUp/PgDn and
Home/End select a job; Enter or `l` opens its log; `k` kills it (after asking); `p` holds or
releases it; `+` adds 30 minutes to its deadline, and `d` asks how much to add (`45` or `45m`, `2h`,
`90s`); `f` and `o` filter by state and owner; `/` takes a filter one types; `q` quits. The DEADLINE
column is the time a running job has left. While the highlight is hidden, `+` only shows it, so press
it again. A job already being stopped at its deadline takes no more time, and marshal says so. Every
action has a plain key, so it works over ssh and inside tmux: the arrows are read in both the CSI
and the SS3 form, a lone Esc is taken after 50ms (tmux's `escape-time`), a resize redraws at the new
size, and Ctrl-C, SIGTERM and a dropped ssh session (SIGHUP) all put the terminal back.

`/` (or F4) opens a dialog for the filter, and the table narrows as you type. A job matches when
every word is found, upper and lower case alike, in its number, owner, kind, level, state,
description or command: `train marshal` lists the jobs that have both. Enter keeps the filter (an
empty one shows every job again); Esc puts back the one before. While it is in force the header says
so, `filter: train  3 of 12 jobs`, on top of what `f` and `o` choose, and with the dialog and the log
closed Esc drops it. PgDn on the last job goes on to the earlier jobs that match, looking through at
most 2,000 of them for the next match at each press; End looks through them all.

The listings (`ls`, `status`, `kinds`, `history`, `stats`, `events`) never write an escape sequence.
Piped, they print whole rows; on a terminal, a row wider than it is cut at its width with `…`. The
width is the terminal's, else `$COLUMNS`, else 80.

## Marshal's home and config.json

marshal keeps its files in `~/.marshal`, or `$MARSHAL_HOME`: the socket `sock`, `daemon.log`, the
state `state.v7.json` (written after every change; a `restart` takes it over), the event log
`events.v7.jsonl`, what is learned in `memory.v7.json`, and each job's log in `jobs/<id>.log`.
One daemon runs on a home at a time: it holds a lock on `daemon.lock` until its process ends, and a
second one exits, saying so in `daemon.log`. A daemon whose `sock` is removed makes it again within
seconds. A command given while the daemon restarts waits for it, and is carried out once: the daemon
restarts only when the replies it owes are written, waiting a few seconds at most for a client that
does not read its own. `restart` fails, naming both pids, if another daemon answers than the one it
asked.
`marshal clean` removes the logs of ended jobs (never one whose job has not ended; `--older-than t`,
`--keep n` newest, `--dry-run` lists them only) and the `runs/`, `steps/` and `typed/` directories
marshal 0.5 left.

`config.json` beside them is optional; every key is, and an unknown key is an error naming it:

| Key | Default | Meaning |
| --- | --- | --- |
| `memory` | the machine's memory less `reserve` | the memory budget (`"56G"` or bytes) |
| `reserve` | `"8G"` | what the default budget leaves the rest of the machine |
| `default_mem` | `"8G"` | the reservation of a key with nothing learned |
| `default_deadline` | `"2h"` | the deadline of a key with nothing learned |
| `kill_grace` | `"30s"` | SIGTERM to SIGKILL at a deadline or quiet timeout |
| `preempt_grace` | `"15s"` | SIGTERM to SIGKILL for a preempted, evicted (at most 5s) or killed job |
| `mem_floor` | `"2G"` | the free memory kept beside a starting job, and that evictions restore |
| `kill_floor` | `"1G"` | free memory below which jobs are evicted, youngest first |
| `evict_interval` | `"10s"` | the pause after a round of evictions before another |
| `disk_min` | `"20G"` | the least free disk new jobs start beside; `"0"` for no guard |
| `quiet_settle` | `"30s"` | how long the load must stay under a `--quiet-load` job's threshold before it starts |
| `cpu_limit` | the logical cores | the CPU check: normal and low jobs wait while marshal's running jobs use this many cores (`18`, `17.5`); `"off"` for no check |
| `quick_slots` | `2` | how many [quick jobs](#quick-jobs) run at once, at least 1 |
| `projects` | `"~/dev"` | the directory whose first level names a job's default owner |
| `nofile` | the hard limit | the soft limit on open files every job inherits |
| `polite_schedule` | none | windows of the week in which marshal is polite |
| `remote` | off | the read-only HTTP API: `{"enabled": true, "port": 7177, "bind": "127.0.0.1"}` |
| `take_slot` | off | the directory take-slot.zsh shares; marshal coordinates with it there |

## Merge trains

`share/marshal/train.zsh` merges a list of branches, gates the union as one `--critical` job of kind
`train`, bisects a red train to blame the branch that broke it, and lands the green ones with
`--ff-only`. It tears nothing down after a failed push. Usage and rules: `docs/train.md`.

## Remote API

A read-only HTTP API (status, jobs, a job's log) for a phone or a dashboard, behind a bearer token
(`marshal remote token`). It is off unless `remote.enabled` is set and listens on `127.0.0.1` unless
`remote.bind` names another address; from another machine, reach it with `ssh -L`. Endpoints and
fields: `docs/remote.md`.

## Sharing the machine with take-slot.zsh

With `take_slot` set in config.json (the directory take-slot.zsh uses), marshal charges each
running take-slot run its measured memory (at least `default_mem`), writes its own jobs' learned
cores where take-slot reads them, ranks take-slot's waiters with its normal jobs in one
first-come order, and holds `land.lock` while a critical job runs. Details: `docs/takeslot.md`.

## Building and testing

marshal's own builds and tests run outside marshal:

```
avin build . -o marshal
sh scripts/test.sh
```

`scripts/test.sh` builds marshal and runs the unit tests and the end-to-end tests (`avin test .`; an
argument filters the tests by name). The end-to-end tests start real daemons in temporary homes,
with a stand-in for `df` and the memory-pressure reading the tests set, and drive the executable
just built through `$MARSHAL_BIN`; however the script ends, it stops every daemon they left.
`avin check .` and `avin fmt --check .` are quick. The design is `docs/design-0.6.md`; the protocol
between the command line and the daemon is `protocol/protocol.avin`.
