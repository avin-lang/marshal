# Decisions

Each choice the brief left open, with why, and what else was weighed. All are **settled on the user's
delegation 2026-11-06** (branch `stage1`). Review with the user: the landing lane ignoring both
budgets, and a job's leftover processes being sent TERM when its main process ends.

## The scheduler

- **Backfill: a later job starts ahead of a blocked head only if it fits now AND it is expected to
  end no later than the head could start.** The head's start is found by walking the running jobs
  in order of their expected end and freeing their units and memory until the head fits. A running
  job past its expected end is expected to end now, which stops all backfill behind it.
  Why: the head is never delayed by a job that overtook it, so a test needing 4 units cannot be
  starved by a stream of builds, while idle units are still used. Alternatives: strict FIFO (simple,
  wastes units whenever the head is large); any job that fits (starves large jobs); reserving units
  for the head (equivalent in effect, more state). Only the head is protected: jobs between the head
  and a backfilled one may wait longer than strict FIFO would give them.
- **Expected duration** is the median of the kind's history, or half the default deadline while
  fewer than `learn_min_runs` runs are known, and never more than the job's deadline. Why: the
  deadline is meant as a bound, the median as the typical run.
- **The landing lane holds one job, outside the unit budget, and its memory counts against
  development jobs.** (Since `project-header` a running landing job's units count too; see that
  entry.) Why: take-slot's `land.lock` is one reserved slot that nothing slows; counting
  its memory makes development jobs wait for it rather than risk swapping it. (It was first outside
  the memory budget too; see the next entry.)
- **A landing job starts only when its memory fits beside what runs, and while it waits for memory
  it drains the machine.** (Settled on the user's delegation 2026-11-09; the design is the user's.) It waits with the reason `draining`; every development job
  waits `behind` it (no backfill past it, even for a job that fits and would end at once), a second
  landing job waits `behind` it, and the daemon's take-slot ticket becomes the landing job's, dated
  just ahead of take-slot's earliest waiter, so take-slot admits none of its runs either. Why: a
  landing job started regardless of memory overcommitted the machine (a 36G landing beside 50G of
  development jobs in a 56G budget), swapping the one run everyone waits for; draining keeps the
  lane's promise — it goes next — without the overcommit. Alternatives: start it anyway (the old
  rule, the bug); wait for memory but let development jobs backfill (a stream of small jobs could
  keep it out for ever); kill or pause development jobs to make room (loses their work; pausing
  still holds their memory). The ticket's date moves ahead of take-slot's waiters rather than
  staying at the landing job's arrival because a waiter that arrived earlier would otherwise still
  be admitted ahead of it.
- **A landing job whose memory alone exceeds the budget is accepted, and starts when nothing else
  of marshal's runs.** (Settled on the user's delegation 2026-11-09. Review with the user.) It drains the machine as any landing job short of memory does,
  and starts once the running jobs have all ended. Why: the lane is for the job that must run, the
  budget is set below the machine's memory (8G less by default), and a reservation can be declared
  generously; refusing it at submit would turn a cautious `--mem` into a failed landing, and a
  budget lowered across a restart could not refuse a job already queued anyway. Alternative:
  refuse it at submit like a development job (consistent with the development lane, but strands
  queued jobs on a budget change and fails the run everyone is waiting for). Revisit if landing jobs
  are routinely declared larger than the budget: that would mean the budget is wrong.
- **A job whose units or memory exceed the budget is refused at submit**, rather than queued for
  ever or clamped. A job weighs at least 1 unit.

## Jobs

- **Default kind**: `test` when a word of the command is exactly `test`, otherwise `build` (as
  take-slot weighs a command with a `test` word). The kind can always be given.
- **A job's environment is the caller's**, sent with the request and set on the command over the
  daemon's own. Variables the daemon has and the caller does not are inherited by the job; Avin's
  `Command` has no way to start from an empty environment. Review: a `withoutEnv` or
  `clearEnv` in `avin.process` would make it exact.
- **`--deadline` takes minutes when bare, and `s`, `m`, `h` suffixes**, so tests can give seconds
  and the take-slot habit of minutes keeps working.
- **When a job's main process ends, a TERM goes to its process group**, so what it left running in
  the background does not hold the machine outside the budget. A job that means to leave a
  process behind starts it in a session of its own.
- **Exit statuses**: the code; 128 + signal; 124 timeout (take-slot's); 143 for a job cancelled while
  queued (as if TERMed); 125 for a lost job; 2 for marshal's own failures. Alternative for lost:
  reusing 124 (would read as a timeout).
- **A program that cannot be started exits 127**, with the reason in the job's log, whether it was
  started through `nice` or directly.

## Deadlines

- Learned from runs that **exited 0** only: a failure that stops early, a timeout or a kill says
  nothing about how long the work takes.
- Window 20, at least 3 runs, factor 2, floor 5 minutes; all but the factor are settings.
- A landing run of a kind has its own history (`<kind>+landing`), since a landing run usually does
  more than a development run of the same command.

## The daemon

- **One thread owns all state** and reads one channel of messages; client connections, process
  waiters, deadline sleepers and the TERM watcher each run on a thread of their own and only send
  messages. No locks, and nothing polls: a `wait` is answered from the message that the job ended.
- **Each running job has a thread sleeping until its deadline**, rather than a timer ticking:
  a sleeping lightweight thread costs a page, and the deadline is exact.
- **Auto-start lock**: the command that creates the directory `starting` (atomic) launches the
  daemon, writing its pid inside; others wait for the socket. A `starting` whose pid is dead is
  stale and replaced. The daemon removes it once it listens. Why: two commands started together,
  with a stale socket left behind, would otherwise start two daemons and one could unlink the
  other's socket.
- **SIGTERM is `stop --force`**: running jobs are killed, queued ones cancelled, all recorded, the
  socket removed. Alternative: leaving jobs running (they would be recorded as lost by the next
  daemon and run outside any budget).
- **`stop` without options is refused while jobs run or wait**; `--wait` drains (no new jobs, exits
  when the last ends); `--force` kills. The socket is removed before `stop` is answered, so a new
  daemon can start the moment the command returns.
- **Lost jobs are recorded, not killed**: the next daemon writes a `lost` event for each job the log
  left open, saying whether its process group is still alive. Killing it would risk a process
  group id the system has since reused.
- **A `wait` for a job an earlier daemon ran is answered from the event log.** Job ids continue from
  the highest id in the log.
- The event log carries the whole job in every event, so any one line describes its job.

## Sharing take-slot.zsh's directory (branch `take-slot-interop`)

Each of these is **settled on the user's delegation 2026-11-06**, made for the transition while
sysl's scripts move to marshal.

- **take-slot's waiters join marshal's queue by arrival time, under marshal's backfill rule.** A
  waiter that fits is counted as holding its units (take-slot will admit it within its next look); a
  blocked one is never overtaken by a job that could delay it; one behind a blocked head takes
  nothing, as take-slot will not admit it either. Why: take-slot is strict first come first served,
  and its waiters must not be starved by marshal's stream of jobs. Alternatives: strict FIFO against
  every take-slot waiter (simpler, and wastes units marshal's backfill now uses); ignoring waiters
  (starves take-slot's tests).
- **take-slot's holders are expected to end at once.** Their files say nothing about when they
  started or how long they run, so a head waiting on them has its start "now" and nothing backfills
  behind it. Alternative: estimating from the file's age and take-slot's deadlines (more guessing,
  for a few weeks of use).
- **The reverse needs no change to take-slot: marshal posts one ticket**, named as take-slot names
  one with the arrival of its first waiting development job and the daemon's pid, holding the units
  and a second line `marshal` (take-slot never reads a ticket). take-slot admits only its earliest
  ticket, so its later runs wait behind marshal's head; the ticket goes when the job starts or the
  daemon stops. Why one ticket and not one per job: take-slot only ever looks at the earliest.
- **Decisions and registrations are made under take-slot's mutex**, as take-slot makes its own, so
  neither side can admit into units the other has just taken. The mutex holder is the daemon; its
  stale rule (a dead holder's mutex is removed) is take-slot's.
- **A job is registered by its own pid** (the process group leader `nice` becomes), so take-slot's
  `kill -0` sees it live exactly while it runs, even if the daemon dies.
- **A 3-second look while jobs wait**: take-slot's runs end without telling marshal. The daemon reads
  nothing while its queue is empty. Alternative: watching the directory with kqueue (Avin has no file
  watching).
- **A daemon after one that died removes its lost jobs' registrations and landing lock, alive or
  not**, and its tickets (only those marked `marshal`, so a take-slot run since given the same pid
  keeps its own). Why: the next daemon no longer counts those jobs, and a pid reused by an unrelated
  process would otherwise hold units for ever. Alternative: keeping a lost job's file while its pid
  lives (it may still be running and using the machine). Review with the user.
- **Where**: `take_slot` in `config.json`, `""` for none, and `MARSHAL_TAKE_SLOT_DIR` over it; with
  neither, the sysl repository's `.git` when it exists. The brief named the key `takeSlot`; it is
  `take_slot` to match every other key of the file. A named directory that does not exist stops the
  daemon from starting, rather than silently sharing nothing.
- **take-slot's units are clamped to marshal's budget** when they ask for more, as take-slot clamps
  to its own; each side measures against its own budget, so the two must be set equal.
- **`status --json`** is one object: the budget fields of the protocol's status reply, `take_slot`,
  and `running` and `queued` arrays of jobs as the protocol writes them.

## Help and the module prefix

- **A bare `marshal` prints the usage to standard error and exits 2**: it is a command line that
  names no command, and a script that ran it by mistake must not read the usage as output. `--help`,
  `-h`, `help` and `<command> --help` are asked for, so they print to standard output and exit 0.
- **`submit` and `run` read `--help` only among their options**, up to `--` or the command's first
  word, so `marshal run -- prog --help` and `marshal run prog --help` run `prog`; an option's value
  is never help (`run --kind --help` is a kind, then no command). The other commands take `--help` or
  `-h` anywhere before a `--`.
- **The modules are `dev.avinlang.marshal`, `.cli` and `.daemon`**, laid out under
  `dev/avinlang/marshal/` as the package's directories require; the package is still named `marshal`.

## marshal top (branch `marshal-top`)

**Settled on the user's delegation 2026-11-06**; each says what else was weighed. Review with the
user: tui pinned by commit until it has a tag, and `top` never starting a daemon by itself.

- **One `snapshot` request** answers everything the view draws: the budget, uptime, running,
  queued and recent jobs, and each queued job's place and reason. Why: one reply is one consistent
  moment, where `status` then `ls` could disagree; `status` and `ls` keep their replies, so older
  clients are untouched. Alternatives: adding the fields to `status --json` (it is a script's
  interface, and the reasons are not a script's business) or to `ls`.
- **The reasons are computed by the scheduler's own walk** (`waits`, beside `schedule`, over one
  shared `decide`), so a reason can never contradict what the scheduler does; a test holds the
  jobs said to be `starting` equal to the jobs `schedule` starts. A job short of units only because
  of take-slot's runs or its admitted waiters is `take-slot`, not `units`.
- **`recent` includes jobs earlier daemons ended**, the lost ones among them, read from the event log
  at start; that is the only way `lost` ever shows. `ls` still lists only this daemon's.
- **top never starts a daemon by itself.** It shows "no daemon", looks again every second, and `s`
  starts one. Why: a viewer opened to see whether marshal is up should not change the answer, and
  a wrong `MARSHAL_HOME` would otherwise start a stray daemon silently. Alternative: starting one as
  every other command does.
- **The log pane reads the job's log file**, as `marshal tail` does, once a second and after each
  key: the log is a file the daemon does not hold open for clients, and routing it through the
  daemon's one thread would make a busy log slow everyone's requests. Everything else comes from
  the socket; nothing reads `events.jsonl` or take-slot's directory.
- **Keys with the log open**: Up and Down still select (the pane follows the selection); PgUp, PgDn,
  Home and End scroll the log, and End follows its end again. Alternative: a focused pane taking
  the arrows (one more mode to know).
- **tui is a git dependency pinned to a commit** (`rev`), since tui has no release yet; a path
  dependency cannot build from the brew formula's checkout. Review: pin to tui's first tag once it
  has one.
- **Colours**: running green, queued yellow, exit 0 green, a failure red, a timeout red reversed,
  killed magenta, lost magenta reversed, cancelled grey; time left yellow under a quarter or five
  minutes, red under a tenth or one minute.

## Measured memory (branch `top-columns`)

**Settled on the user's delegation 2026-11-07**; each says what else was weighed. Listing a group's
members with `pgrep -g` was temporary, until avin bound Sysl's `group_members`; it now does (see
"Avin 0.0.13 calls replace the workarounds", last section).

- **A job's tree is its process group**, listed by `pgrep -g` (the same listing the deadline's
  stack sampler already used) and each member's `residentBytes` summed; a member gone since it was
  listed counts 0. Why: every job runs in a group of its own that its programs join, the group is
  what `kill` stops, and avin has no call that lists a group's or a process's children. Review:
  replace `groupMembers` with avin's own listing once it has one; a program that leaves the group
  (`setsid`) is not counted, as it is not killed. Alternatives: the job's main process alone (a
  `sysl test` holds little itself; its workers hold the memory); walking parent ids from `ps`.
- **Measured every second on a thread of its own**, which sends the sizes back to the daemon's
  thread; one measurement at a time, and nothing measured while nothing runs. Why: a `pgrep` and a
  call per process cost little, a second is what top refreshes at, and the daemon's thread never
  waits on a child. Alternatives: measuring on each `snapshot` or `status` (no peak between
  requests, and the request waits); a configurable period (no one has needed one).
- **RSS is shown only while a job runs, PEAK always**: an ended job holds nothing; its peak is what
  a kind's memory can be learned from, so every event carries `peak_rss` and an ending event's is
  final. Sizes there are rounded (`812M`, `9.4G`), where RESV keeps the exact form `--mem` takes.
  Alternatives: one `RSS/PEAK` column (narrower, harder to read); keeping the last measurement of an
  ended job as its RSS.
- **`ls` calls the declared memory RESV too**, as top does, so one word means one thing.
- **The header's memory line adds `rss` and `machine`** after the reservation and budget, the
  machine's memory left out where it is unknown; its bar stays the reservation against the budget,
  since that is what the scheduler decides by.

## Restart (branch `exec-upgrade`)

**Settled on the user's delegation 2026-11-07**; each says why and what else was weighed. Review
with the user: the restart taking the program at the daemon's own path (so an install must replace
that file, built to `.new` and moved over it), and the test-only `$MARSHAL_TEST_VERSION`.

- **A restart replaces the daemon's program in place (`process.exec`), keeping its process.** Its
  jobs stay its children, so the new program waits for them by pid and gets their real exit status.
  Why: only a parent can learn how its child ended; a new process could only watch the old jobs'
  pids and would record each as lost. Alternatives: `stop --wait` then start (waits out every
  job, perhaps an hour of tests); a separate long-lived supervisor owning the jobs (a second
  daemon to install and upgrade).
- **Jobs are detached as they start and always waited for by pid**, in either program, so nothing
  about waiting for a job depends on which image started it.
- **The state goes through `<home>/state.json`, its path given as `daemon --resume <file>`.** The
  new program reads it, checks it was written by its own pid, and removes it. Why: a file can be
  read back and inspected when a restart goes wrong; Avin closes every descriptor on exec, so a pipe
  cannot be carried across. Alternatives: rebuilding from `events.jsonl` (has no deadline left,
  kill mark, queue order or take-slot ticket); the state in an environment variable (size-limited,
  and visible to the jobs started later).
- **Saved times are on the wall clock**, converted from the monotonic clock on save and back on
  load, so the file means the same to any reader. A clock step during the instant of a restart
  shifts deadlines by that step. Alternative: monotonic times (the process keeps its clock across
  exec, but a value in a file would then mean nothing outside it).
- **The program is the one the `restart` command was run from** (superseded the daemon's own path;
  see the end of this section). `$MARSHAL_RESTART_PROGRAM`, in the daemon's environment, names
  another (the tests use it).
- **While it hands over, the daemon carries out nothing new**: it starts no job, writes every reply
  it has given, records every job that has ended, and holds requests unanswered; their connections
  close at exec and their clients connect again for up to 30 seconds and ask again. Why: a client
  that saw no reply then knows its request was not carried out, so asking again never submits a
  job twice. Alternative: answering "restarting" and having clients retry on that (one more reply
  every client must know, and a `wait` would still need to reconnect).
- **A restart that cannot exec leaves the daemon as it was**: the state file is removed, held
  requests are carried out, and `restart` exits 2 saying why. A TERM arriving during the hand-over
  stops the daemon as TERM always does, instead of restarting.
- **`restart` is refused while the daemon is stopping or draining**; with no daemon it prints so
  and exits 0, starting none. `version` never starts a daemon either.
- **A job being killed or timed out when the daemon restarts is sent TERM again by the new program**,
  whose grace period then starts afresh, since the thread that would send the KILL went with the
  old image. So its KILL can come up to 5 seconds later than it would have.
- **`$MARSHAL_TEST_VERSION` sets the version the daemon reports and saves**, so the tests can
  restart into a "newer" marshal and check that `version` and `restart` report the change.
  Alternative: building a second marshal with another version inside the test (a minute of build
  per run, and a second copy of the build's rules in the test).
- **The test of a daemon killed outright now runs**: Avin closes descriptors on exec, so a killed
  daemon's socket no longer stays open in its jobs, and the next daemon records them as `lost`.

Known gaps in Avin, left for it to fix rather than worked around here:

- A job that ends in the milliseconds between the daemon's last look and its exec is reaped by the
  old image, so the new one cannot learn how it ended and records it `lost` (exit 125).
- (Closed: `state.json` is now written aside and renamed, see "Atomic writes and the step-cache
  digest".)

- **The client sends its own executable path in the restart request** (branch
  `restart-after-upgrade`; settled on the user's delegation 2026-11-08; review with the user: the
  accepted risk of a client from another install). The daemon
  restarts into, in order, `$MARSHAL_RESTART_PROGRAM`, the request's optional `program`, then its
  own `process.executable()`, after checking the file exists and is executable (otherwise it says
  so, exits the request with an error and carries on, as for any failed restart). The client's path
  is `process.executable()`, which resolves symbolic links, so under Homebrew it names the current
  Cellar directory. Why: after `brew upgrade` the daemon's own file is gone (cleanup removes the old
  Cellar directory) or is the old version, so restarting into it fails or defeats the upgrade; the
  command the user just ran is by definition the marshal installed now. An older client omits the
  field and keeps the old behaviour. Alternatives: resolving, in the daemon, the symlink the daemon
  was started as (`/opt/homebrew/bin/marshal`; needs the daemon to know that path, which it does not
  once started through the resolved one, and says nothing where there is no link); a fixed
  well-known install path (names a layout marshal must not assume). Risk accepted: a client from
  another install swaps the daemon for its own program; whoever can reach the socket can already stop
  the daemon and run jobs as its owner.

## Accounting: `history` and `stats` (branch `history`)

**Settled on the user's delegation 2026-11-07.** Review with the user: a bare number refused, and
`--limit` defaulting to 20. (Times and `--since` dates are local; see the last section.)

- **both commands read `events.jsonl` in the client, streamed line by line, and never ask
  the daemon.** Why: the log is the record, they work with no daemon (and after a crash), and a huge
  log never goes through the socket or into memory whole; only one small record per ended job is
  kept. Alternative: a daemon request (needs a running, new-enough daemon and a new reply shape).
- **a job that has several ending events is listed once, as its last one**, as the
  restart recovery does.
- **outcomes are listed as `ok`, `failed`, `signal`, `killed`, `timeout`, `cancelled`,
  `lost`; `--failed` means "did not exit 0", so a kill, a timeout, a cancel and a loss all count.**
  Why: one rule with no judgement about whose fault an end was, and it matches what learning
  counts as a success. Alternative: only `failed`, `signal` and `timeout`.
- **percentiles are nearest-rank** (the value at rank ceil(p*n/100)). Why: it always
  names a run that happened, and is defined for one sample (every percentile) and two (p50 is the
  lesser, p90 the greater). Alternative: interpolation, which invents durations.
- **durations in `stats` cover every job that started** (cancelled jobs have none);
  the success rate is over all of a kind's jobs, and `stats` rows are per history key, so landing
  runs are a separate `kind+landing` row. The deadline shown is the one the daemon would give the
  next job, learned from the whole log whatever `--kind`/`--since` select.
- **`--since` takes a length back from now (`s m h d w`) or a date or date and minute.** A bare
  number is refused, as it is ambiguous (the `--deadline` option reads it as minutes). How dates and
  printed times are read is in the last section.
- **`history` lists 20 jobs unless `--limit` says otherwise**; `--limit 0` is refused.
  `--json` is one object on one line, like `status --json`, not a line per job.
- **peak memory is read from `peak_rss` on ending events when it is present and above
  zero; otherwise `-` (null in JSON).** `history` does not show it.
- **lines that are not events (or ending events that do not describe a job) are
  skipped, counted in `unreadable`, and reported on standard error; the exit status stays 0.**

## Pausing jobs, holding and ordering the queue (branch `pause-resume`)

**Settled on the user's delegation 2026-11-07.** Review with the user: a paused job keeping its
units (freeing them is the alternative, for jobs that declare no memory). Pausing a job-types run
stops only the runner's group until avin can list a process's descendants.

- **`marshal pause <id>` sends STOP to a running job's whole process group, and `resume <id>`
  sends CONT** (`avin.signal.Stop` and `Continue`, numbered per platform). The group, not the main
  process, so a test runner's workers stop with it. Alternatives: the main process only (its
  children go on using the machine); TSTP (a program may catch it and refuse to stop).
- **A paused job keeps its units and its memory.** Why: a stopped process still holds its memory,
  so giving its share to another job could overcommit the machine, and it may be resumed at any
  moment. Alternative: freeing its units while it is paused and making `resume` wait until they
  fit again (lets other work use the processors, at the risk of memory pressure and of a resumed
  job queued behind what started meanwhile); worth revisiting for jobs that declare no memory.
- **A paused job's deadline clock stops**: the job keeps `pausedMs` (its earlier pauses) and
  `pausedAt` (when its current one began), its run time is its wall time less those, and the
  deadline counts run time. Its `elapsed_ms`, its run time in the event log and the history its
  kind's deadline is learned from leave pauses out too. The deadline's sleeper is re-armed on each
  resume, and one armed before a pause is made stale by a generation number rather than
  cancelled. Alternative: wall time (a long pause would end the job at its resume).
- **`kill` of a paused job, `stop --force` and a TERM to the daemon send CONT before TERM**, so
  the job can act on the TERM instead of waiting for the KILL 5 seconds later; the pause ends there.
  When a paused job's main process ends, whatever is left of its group gets TERM then CONT.
- **A paused job stays paused across `marshal restart`**, its processes stopped and its clock with
  them: `paused_ms` and `paused_at` (wall clock) are in `state.json`.
- **`pause` of a job that is queued, ended, being stopped or already paused, and `resume` of one
  not paused, are refused** (exit 2). `stop --wait` is refused while a job is paused, as while one
  is held: it would wait for ever.
- **`pause` and `resume` with an id act on that job, and without one on the queue.** Alternative:
  separate commands for the queue (two words for two kinds of the same act).

- **`marshal pause` and `resume` with no id hold and release the whole queue, both lanes.** Running
  jobs go on; nothing new starts, landing jobs included, until `resume`. Why: holding the machine
  for a moment (a benchmark, a hand-run release step) means nothing new at all, and the landing
  job is the heaviest. Alternatives: holding the development lane only (a landing job would still
  start under someone who asked for quiet); a separate `hold-queue` command (the words `pause` and
  `resume` are freed for one job by giving it an id).
- **A held queue keeps no take-slot ticket**, so take-slot's runs are not kept waiting behind jobs
  that cannot start. The queue's jobs keep their arrival times and take their places again on
  `resume`. Alternative: keeping the ticket (take-slot would wait on marshal for as long as the
  queue is held).
- **`pause` of a held queue and `resume` of one not held are refused** (exit 2), as are `hold` of a
  held job and `release` of one not held. Why: a script learns its view of the daemon was wrong.
  Alternative: both idempotent and silent (two people holding the queue would not learn that the
  first `resume` released it for both).
- **A held job keeps its place in the queue and the scheduler does not see it**: the jobs behind it
  start as if it were not there, and none waits behind it as the head. Alternative: a held job
  stays the head and blocks its lane (that is `pause`).
- **Holding and priority are for queued jobs only**; a running or ended job is refused, naming its
  state. `kill` cancels a held job like any other queued one.
- **Priority is an int, 0 by default; higher goes first in its lane, equal ones by arrival.** The
  queue is kept in that order, so `ls`, `top` and `status --json` list it as it will run. Why: a
  number covers "this one first" and "this one last" alike and is easy to script. Alternatives:
  moving a job to a position (positions shift as jobs start, so a script cannot name one reliably);
  a few named classes (no room between them).
- **Urgent is a band, not a priority number.** Settled on the user's delegation 2026-11-07. Each
  lane's queue begins with its urgent band, ahead of every job not urgent whatever its priority,
  and the band is first come, first served: a job joins it at the back, behind every urgent job
  already queued (held ones included), and is never in front of an earlier one. `submit --urgent`
  and `run --urgent` (as take-slot's `-u`) queue a job there; `priority <id> --urgent` moves a
  queued job to the back of the band, even from within it; `priority <id> <n>` takes a job out of
  the band and places it by `n`. It is still the normal queue: landing jobs have a lane of their
  own, which always goes first and has its own band. The band is kept as each job's mark of when
  it joined (`urgent_at`, wall-clock microseconds, 0 outside it; a mark is always later than every
  mark queued, so a clock stepping back cannot reorder the band), sorted before priority, and the
  mark is in `state.json`, so the band keeps its order across a restart. Why the mark over a
  reserved priority level: a level would need arrival order inside it, which arrival cannot give
  for a job moved into the band later, and it would take a range of priorities away from users.
  Alternatives: max + 1 over the priorities queued (the shape first built: a later urgent job went
  in front of an earlier one, and it ran out at the highest int); a fixed urgent level (two urgent
  jobs tie, and the tie falls back to arrival, not to when they became urgent).
- **Priority orders marshal's own jobs; take-slot's waiters keep their places by arrival.** An
  urgent job does not pass a take-slot run that arrived before it, and marshal's ticket in
  take-slot's directory is its first eligible job's arrival. Why: take-slot orders its waiters by
  arrival alone and cannot be told of a priority. Alternative: the ticket taking the earliest
  arrival of any queued job (take-slot's later runs would wait behind a job that is not first).
- **`stop --wait` is refused while the queue, or a queued job, is held** and anything is queued,
  since it would wait for ever; `--force` still stops. Holding a job while the daemon drains is
  refused for the same reason.
- **The held queue, held jobs and priorities go into `state.json`** (`queue_held`, and `held` and
  `priority` on each job), so a restart keeps them; a state from before reads as nothing held,
  every priority 0. Jobs carry `held`, `priority` and `urgent` in the protocol and the event log, and the
  log records `held`, `released` and `prioritized`. Holding the queue is not a job's event, and
  goes to the daemon's log.

## Job types and the train (branch `job-types`)

**Settled on the user's delegation 2026-11-07**; each says why and what else was weighed. Review
with the user: take-slot sharing off unless configured; a type's run being one job; a diverged
local target branch left with a warning. The user approved the design (types as
data, steps as any program, a line protocol, marshal core without git, stock steps in Avin) on
2026-11-07; these are the choices it left open. Review with the user: the take-slot default
(first), a type's run being one job, and the local target branch left behind as a warning.

- **Sharing take-slot's directory is off unless configured.** The default was the sysl
  repository's `.git` on this machine; marshal names no path of any machine now. A machine that
  shares it sets `"take_slot": "<dir>"` in `config.json` (or `$MARSHAL_TAKE_SLOT_DIR`). Why: the
  brief's "nothing names a path from this machine" and "off unless configured". Alternative: keep
  the default where the directory exists (a stranger's machine never has it, but the code would
  still name it).
- **A `.job` file is JSON, with `//` comment lines.** Why: a step's `run` is an exact argument
  list with no quoting rules to learn, marshal already reads and writes JSON, and a misspelt field
  is refused by name. Alternatives: HOCON (Avin has no reader for it), a line format of our own
  (quoting rules for arguments), TOML (no reader either). Comment lines read as empty lines so a
  parse error's line number is still the file's.
- **A type's run is one job, whose command is marshal's own `run-steps`**; the steps run inside it,
  one at a time, each in a process group of its own. Why: the lane, units and deadline hold for the
  whole run, so a train keeps the landing lane from merge to teardown; the daemon stays as it was,
  with no step state, no git and nothing new in `state.json` (a restart does not touch a running
  type: the runner is just a job's process). Alternatives: the daemon runs the steps itself (its
  state, and `state.json`, would carry every run's place in its steps and bisection); the command
  line submits each step as a job (the lane is let go between steps, and the run dies with the
  command line). So no job field was added, and the restart state is unchanged.
- **Every job gets `MARSHAL_JOB` and `MARSHAL_HOME`** in its environment, so a run keeps its files in
  `<home>/runs/<id>`, where `run-type` finds its report.
- **A step's group is its own, so the runner forwards a stop**: on TERM it sends TERM to the step's
  group, KILL 4 seconds later, and exits 143, inside the daemon's 5-second grace. A runner killed
  outright with KILL leaves the step's group running; `process.groupMembers`, coming in Avin, would
  let the daemon stop a job's whole tree, groups of its own included.
- **Fetching the base is the train's first step, not marshal's.** The brief lists "fetching the
  base at job start" among marshal's machinery, but fetching is git, and marshal core knows none;
  `stock:git merge` fetches as it starts. Alternative: a generic "run this before the job" hook (a
  second way to say what a step says).
- **Transitions:** `next` goes on (after a failure, the failure is let go); `land` is allowed only
  on success and only in the gate; `bisect` only on failure and only in the gate; `report` ends the
  steps as the step came out; `stop` ends the run. Defaults: `next` on success, `stop` on failure.
  A transition written as a reference is checked once the parameters are bound, before anything
  runs. Alternative: one more word for "fail but go on" (what `next` on failure already says).
- **The success test:** the exit code `exit` allows (`0` by default, a list, or `"any"`), no
  `RESULT red`, and a last `RESULT green` where `result` is set. `=== EXIT` overrides the process's
  code, the last one counting, for wrappers whose own status means nothing.
- **A malformed line of a kind marshal knows is not read, and the log says why; a kind it does not
  know is the step's own output.** Why: `=== RUN TestX` (a common test runner's) or a ruler of
  `=====` must not fail a step. Alternative: failing the step on a malformed line (stricter, but a
  step's output is not marshal's to police).
- **Bisection halves the values**, searches each half that fails alone, and blames a set whose
  halves both pass alone as failing together. Failures that all name a value blame those without
  bisecting; one that names none means a bisection. Then one last pass over the rest, which lands
  them; the run is red, since not everything landed. The bisection's passes never land. Why: few
  passes for the common case of one bad branch (four extra passes for three branches, one bad).
  Alternatives: each branch alone (N passes, and misses failures that need two branches); leaving
  each one out in turn (N passes of nearly the whole batch).
- **The first `land` step is the one that lands**: where a later land step fails (a teardown that
  keeps a branch), the run is red at that step but reports the values as landed. Alternative: a
  protocol line saying "landed" (one more kind for something the order already says).
- **`run-type`'s own options** (`--dir`, `--deadline`, `--units`, `--mem`, `--submit`, `--help`)
  may stand anywhere before `--`, so `marshal train --dir x …` works; a type's parameters may not
  take those names.
- **Types are looked for in the project's `.marshal/types`, then `<home>/types`, then marshal's
  own**, so a project overrides the stock train by copying it under the same name. marshal's own
  are `$MARSHAL_STOCK`, or `share/marshal` beside the executable's directory, as an install lays
  them out.
- **A stock step is an Avin package** (`stock/steps/git`, with its own `avin.hocon`), not a file:
  inside marshal's package, a lone `.avin` file is taken for one of marshal's modules. One program
  holds `merge`, `land`, `teardown` and `cleanup`, so they share their git helpers and compile once.
- **Compiled steps are cached at `<home>/steps/<name>-<hash>`**, the hash of the compiler's
  `--version` and the source (every file of a package, by path), so a new compiler or a changed
  source compiles again and old builds stay for runs that want them. Concurrent runs compile once:
  the one that makes `<program>.lock` (holding its pid) compiles; a lock whose pid is dead is taken
  over, with any half-built file. The hash is SHA-256, shortened (see "Atomic writes and the
  step-cache digest").
- **The train merges the remote's copy of each branch**, as pushed, never the local one: what was
  pushed is what lands, and a commit not pushed never lands. A branch that does not merge is
  blamed by name (`=== FAIL merge <branch>`): the later of the two that conflict.
- **The integration tree is a worktree in the pass's directory**, removed by `cleanup` by deleting
  the directory and `git worktree prune`, not `git worktree remove --force`: it is the run's own
  scratch, made by `merge`, and holds nobody's work; a user's worktree is never forced. Alternative:
  a shared clone (no worktree record in the repository, but its branches would have to be fetched
  across).
- **`land`** fetches the target, refuses unless the merged commit contains the remote's target as it
  is now (a fast-forward), pushes that very commit (`<sha>:refs/heads/<target>`), and checks with
  `ls-remote` that the remote has it. It then moves the repository's own target branch on, a
  fast-forward only (`merge --ff-only` in the worktree that has it checked out, `push .` where none
  does). **A local target that has diverged is left where it is, with a warning, and the land step
  passes**: the remote landed, and the teardown's checks do not depend on the local branch.
  Alternative: failing the land step (the run would then not tear down branches that did land).
- **`teardown`** fetches with `--prune` first, then for each branch: removes its worktree without
  `--force` (one with changes keeps the branch, remote copy and all); deletes the remote's copy only
  where the landed commit contains it (`merge-base --is-ancestor`), and that push must succeed;
  deletes the branch with `-d`. What it keeps it names (`=== FAIL teardown <branch>`), and the step
  fails. A branch pushed again between the fetch and the delete is the window this leaves;
  `--force-with-lease` on the delete would close it, and was left out because the rule is "never
  force" and a lease reads as one. Review with the user if that window matters.
- **Portable calls**: the machine's memory comes from `process.totalMemory()` rather than `sysctl
  hw.memsize`. What is left macOS-only is the stack sample of a job at its deadline (`sample`): where
  the program is missing the job is stopped unsampled. `pgrep -g` and `ps -o pid=,time=` are POSIX.

Gaps in Avin met here, left for Avin to close:

- (Closed: the library now has `avin.crypto` and `fs.rename`; the step cache and the files other
  processes read use them.)
- A process's descendants in groups of their own cannot be listed (`process.groupMembers`, coming):
  a runner killed outright leaves its step's group behind.

## Waiting on events (branch `wait-until`)

All **settled on the user's delegation 2026-11-07**. Review with the user: `--since` on `wait`
(added beyond the request), and `job=a,b` answering with one event rather than an aggregate. The
50 ms connection poll is an avin gap (no wait on a channel and a socket together).

- **the daemon subscribes, on its own thread; a client never tails the log.** A `watch`
  request is handled in the daemon's message loop, which is also the only code that appends to
  `events.jsonl`: it reads what the log holds (for `--since`) and registers the watcher with no
  append between, so an event is neither missed nor seen twice. Alternatives: tailing the file from
  the client (misses events written between a stat and the open; polls); an event id the client
  resumes from (needs ids on every line and a ring buffer in the daemon).
- **each watcher has a bounded stream (256 replies), and a reader that fills it is dropped.**
  The daemon uses `trySend`, never `send`: it must not block on a client. The dropped watcher's oldest
  reply is removed to make room for a last reply saying events were dropped, and its stream closes;
  the command prints that on standard error and exits 1, and `--since` recovers what was missed.
  Alternatives: an unbounded buffer (a stopped reader grows the daemon without limit); blocking the
  daemon (one stopped `events --follow` would freeze every job). `$MARSHAL_TEST_WATCH_BUFFER` sets the
  size so a test can make a reader fall behind with a handful of events.
- **a wait for an event condition sees only events after it asks, unless `--since` looks
  back.** `ended` means "the next job to end", while `job=<id>` and `idle` are about state and are met
  at once when already true. Why: otherwise `wait --until ended` would return immediately whenever
  anything had ever ended. Alternative: replaying the last event by default (answers a different
  question each time, depending on history).
- **`job=<id>,<id>` answers with the ending event of the job that ended last**, one line like
  the others, rather than an aggregate object. For jobs all ended before the wait, that is the latest
  of their ending events in the log. Unknown ids are refused (exit 2): a wait for a job that was never
  numbered would otherwise never end.
- **`idle` is answered with a synthetic event** `{"ts":...,"event":"idle","running":0,"queued":0}`,
  since no logged event says it. The daemon looks again after each job ends, once the scheduler has
  started whatever could start, so a job ending as the next starts does not answer it.
- **the outcome words** are `ok` (finished with exit 0), `failed` (finished with any other
  exit status, or by a signal that was not `kill`), `timeout`, `killed` and `lost`, as the event names
  say; `failed` as a condition is every ending but `ok`. `outcome=ok` with `failed` is refused as a
  contradiction, and an outcome filter on `started` or `submitted` is refused, since only an ending
  has an outcome.
- **a restart is survived by asking again with `since`.** The connection closes without a
  final reply when the daemon execs; the client connects again (never starting a daemon, unlike
  `wait <id>`: a watch has nothing to ask of a daemon that was stopped) and asks with `since` set to
  when the wait began, or to the time of the last event printed for `events --follow`, where a line
  already printed at that time is not printed twice. Alternatives: the daemon carrying watchers in
  `state.json` (a socket cannot be handed to the next image; the client has to reconnect anyway).
- **exit statuses of `wait --until`**: 0 met, 124 timeout, 2 for a bad condition or an
  unknown job, 1 for no daemon, a daemon that stopped, or a dropped reader. 124 is take-slot's and the
  job timeout's too, which reads the same for a caller: the wait gave up.
- **the stream's end of life is noticed by polling the connection.** A connection belongs
  to one thread, so the thread writing a watch's replies cannot also wait for the client to leave;
  it reads with a 50 ms timeout between writes, and a read that finds the end ends the watch. An
  event therefore reaches a client up to 50 ms after it is logged. Alternative: a second thread
  reading the connection, which Avin does not allow (see below).

Known gap in Avin, left for it to fix rather than worked around here:

- A thread cannot wait for a channel and a socket at once, and a connection cannot be read on one
  thread while another writes it, so a daemon cannot be told promptly that a streaming client has
  gone, nor can it sleep until either an event or that. `Channel` has no receive with a timeout and
  `UnixStream` no poll; a `select` over both would remove the 50 ms wakeups.

## A job's start time across a restart (branch `started-at-restart`)

**Settled on the user's delegation 2026-11-07.**

- **A job's wall-clock start (`started_at`) is stored once, when it starts, and saved and restored
  as that exact number.** The daemon used to save `wall(startedMs)`, re-deriving the wall time from
  its monotonic clock and an offset sampled at save time, so the value read back could differ by a
  millisecond from the one reported before the restart. Now the saved value is the stored one, and
  the monotonic `startedMs` (used only for elapsed time and the scheduler) is derived from it on
  restore. A job cancelled while queued has no start time (0), and restores its `startedMs` from its
  end. Why: a reported timestamp must not change because the daemon restarted. Alternatives: round
  the derived value to the second (hides the drift, still wrong); keep only the monotonic clock and
  report offsets (a restart loses the wall time).

## The STARTED column (branch `started-column`)

**Settled on the user's delegation 2026-11-07.** Review with the user: the year left out of
STARTED.

- **`top` and `ls` show a STARTED column, `MM-DD hh:mm` in the caller's local zone, between RESV (`ls`)
  or PEAK (`top`) and ELAPSED.** The zone is read once per rendering (`TZ`, else the system's), and
  the time comes from the job's recorded `started_at`; a job with none (queued, or cancelled before it
  ran) shows `-`. The year is left out, so a job from a year ago reads like one from today; the
  JSON has the full instant. Alternatives: an ISO date with the year (16 cells, too wide for top);
  a relative age (`3h ago`, which ELAPSED already half says and which changes every frame).
- **`top` leaves PEAK out under 90 columns, and always shows STARTED.** (Settled on the user's
  delegation 2026-11-07, replacing the first proposal, which dropped STARTED.) The user asked for
  STARTED, so it must show at 80. The fixed columns with everything take 85 cells; without PEAK
  they leave the command 1 cell, too little, so under 90 cells STARTED also narrows (the coordinator's
  fallback): a job that started today shows just `hh:mm`, any other day keeps `MM-DD hh:mm`, and the
  column is 7 wide (its heading) unless a shown job started on another day, when it is 11. At 80 the
  command then has 5 cells (the heading reads `COMM…`) against 7 before STARTED existed. PEAK is
  the column given up because the most a job held stays in the JSON, and RSS, the live figure,
  stays. Alternatives: drop STARTED (what was asked for); drop RSS and PEAK (a second column for no
  gain); shrink every column by a cell (the memory sizes need theirs).

## Waiting for other jobs, retries and rerun (branch `depends`)

**Settled on the user's delegation 2026-11-07**; each says why and what else was weighed. Review
with the user: `dependency-failed` exiting 126, and a failed dependency cancelling at once.

- **A dependency may name only a job that already exists, so waits cannot form a cycle.** A job's
  id is given when it is submitted, after the jobs it names, so every wait points to an older job.
  An id that is no job, or the id the job itself would get, is refused; no cycle check is needed.
  Alternative: allowing ids of jobs not yet submitted (a cycle check, and a job that may wait for
  ever on a mistyped id).
- **`--after` means `--after-ok`; one job waits one way, not both.** The ids of repeated options
  of the same way are joined. Alternative: a mode per id (`--after-ok 3 --after-any 4`): more to
  explain, for a case no one asked for.
- **A failed dependency cancels the waiting job at once**, even while its other dependencies still
  run, with the outcome `dependency-failed` naming the job that failed; the cancel ends that job,
  so it cascades to what waits for it. "Failed" is anything but exit 0: a nonzero exit, a signal,
  a timeout, a kill, a cancel, a loss. Alternative: waiting for every dependency before deciding
  (keeps in view a job that can no longer run).
- **`dependency-failed` exits 126**, apart from a plain cancel's 143, so a script can tell "it
  never ran because something before it failed" from "it was cancelled". Alternatives: 143, as
  for every cancel; or a code above 128 (those read as signals).
- **A job whose dependencies have ended arrives in the queue when it is ready**, not when it was
  submitted: it was not runnable before, and jumping ahead of jobs that were would be unfair to
  them. Alternative: its submission time (it would start ahead of jobs that queued while it
  waited).
- **A job waiting for one that already ended is decided at submit**: it queues at once, or is
  cancelled at once, and still gets an id, so a script's `marshal wait` works the same either way.
  A dependency an earlier daemon ended is read from the event log. Alternative: refusing the
  submit when a dependency already failed (a script would need two paths).
- **A retried job keeps its id.** Each attempt starts with the whole deadline, appends its output
  to the job's log after a `marshal: attempt N of M` line, and is recorded in the event log, its
  ending followed by `retry`; `wait` answers when the last attempt ends. Retried: a nonzero exit, a
  signal not sent by `kill`, a timeout, a command that could not start. Never retried: a kill, a
  cancel, a loss, or any attempt while the daemon stops with `--force` or TERM. Alternatives: a
  new job id per attempt (a `wait` on the first id would end at the first failure); one deadline
  across all attempts (a retry after a timeout would have no time left).
- **No backoff by default; `--retry-delay` is one fixed delay before each retry**, shown as
  `retrying` (`retry N` in `ls` and `top`). A job waiting out its delay holds no units. Alternative:
  exponential backoff (one more option to explain; a fixed delay covers waiting out a flaky
  resource).
- **Waiting jobs and jobs waiting to retry are carried across `marshal restart`** in the state's
  `waiting` list. A waiting job's remaining dependencies are not saved but worked out again from its `after`,
  so a dependency that ended during the hand-over makes it ready; a retry's time is saved on the wall
  clock like the other times.
- **`stop` counts waiting jobs as busy**: plain `stop` is refused while any waits, `--wait` waits
  for them, and `--force` cancels them first, before the queue, so none joins a queue that is being
  cancelled.
- **`rerun <id>` submits the ended job's spec again — command, directory, environment, kind,
  units, memory, lane, deadline (as given, or learned again) and retries — but not its dependencies**,
  which have all ended. It is refused for a job not yet ended. A job that is no longer in the
  daemon's memory is found in the event log, whose `submitted` event now carries the whole spec;
  a job logged before that has none, and is refused. Alternatives: a spec file per job under
  `jobs/` (another file per job to clean up); carrying the dependencies (they have ended, so the rerun
  would be decided at once by the old outcomes). A rerun keeps `--urgent`.

## Waiting for other jobs beside holding, pausing and the urgent band (merge of `depends` and `pause-resume`)

**Settled on the user's delegation 2026-11-07**; each says why and what else was weighed. Review
with the user: hold applying to waiting jobs, and priority staying for queued jobs only.

- **"Held" means held by hand and nothing else.** A job waiting for its dependencies has the state
  `waiting` and shows as `after 3,4` in `ls` and `top`; the state's and the snapshot's list of such
  jobs is `waiting`; the event of one joining the queue is `ready`; a job's pending dependencies
  are its `after` field. Why: the two branches each used "held" and "released" for a different
  thing, and a `released` event that meant either a hold lifted or a dependency ended could not be
  filtered on. Alternative: keeping `held` for dependencies and naming the hand hold otherwise (the
  hand hold is the one people type: `marshal hold`).
- **A waiting job, or one waiting to retry, can be held**, and keeps the hold when it joins the
  queue, so it starts only once it is released. `ls` shows it as `held after 3,4`. Why: holding a
  job is "do not start this yet", which applies just as much before its dependencies end.
  Alternative: refusing `hold` until it queues (a script would have to wait for `ready` to hold
  it, and could miss its start). Priority stays for queued jobs only.
- **An urgent job that waits joins the back of the urgent band when it becomes ready**, and a
  retry joins the back of the band again if its last attempt was urgent (a `priority` that took it
  out of the band is kept). Why: the band is first come, first served by when a job became
  runnable, as the queue is. Alternative: keeping its first place in the band (a job that waited
  an hour would jump every urgent job queued meanwhile).
- **A retry resets the pause bookkeeping**: each attempt's run time leaves out its own pauses, and
  a pause ends with the attempt.
- **The ending event of an attempt that will be retried adds `"retrying": true`**, and `job=`
  waits, `wait`, `history` and the lookups in the event log skip it: a job has ended only when its
  last attempt has. `ended` and `failed` still see every attempt's ending; `retry` follows it.
  Alternative: no ending event for an attempt that is retried (the log would not show how each
  attempt ended).
- **`idle` means nothing runs, is queued, waits for dependencies or waits to retry**, since any of
  those will run. `stop --wait` is refused while a waiting job is held, as for a held queued job.
- **`events` and `wait --until` take each new event name as a filter of its own**: `ready`,
  `retry`, `held`, `released`, `paused`, `resumed`, `prioritized`; and `cancelled` is an ending and
  an outcome.

## Local time in `history` and `stats` (branch `local-history`)

**Settled on the user's delegation 2026-11-07.** Review with the user: the fold and gap conventions.

- **`history` prints ENDED in the caller's local zone and `--since` dates are read
  there, the zone being `TZ`, else the host's, as the STARTED column does.** The heading is `ENDED`
  (it was `ENDED (UTC)`); the format is still `YYYY-MM-DD hh:mm:ss`. `--json` is unchanged: `ended_at`
  is an instant in milliseconds. Why: a person reading `ls`, `top` and `history` side by side should
  see one clock, and avin now has zones. Alternatives: keep UTC (the first proposal: the same text on
  every machine, but a different clock from `ls`); print an offset on every row (wide, and still
  two clocks).
- **a `--since` date without an offset is local; a date and minute ending in `Z` or
  `+hh:mm`/`-hh:mm` is taken as that instant.** Why: bare is what a person types, and an explicit
  offset is how a script or a pasted log timestamp stays exact whatever `TZ` is. A date-only form
  takes no offset (`2026-11-07Z` is refused): its offset would be ambiguous with the date's dashes.
  Alternatives: a `Z` for UTC only; no offsets at all.
- **a local reading that occurs twice (clocks going back) is the first occurrence, and one
  that never occurs (clocks going forward) is read with the offset in force before the change,
  so it falls just after the gap.** Why: a `--since` bound must be one instant, and these are the
  usual conventions. Alternative: refuse the date.

## Atomic writes and the step-cache digest (branch `step-cache-sha`)

**Settled on the user's delegation 2026-11-07.** Review with the user: the cache key's length (32 hex digits).

- **A file another process reads is written to a temporary name beside it and renamed into place**
  (`writeAtomic`, `atomic.avin`), so a reader sees the old file or the new one, never half. The
  temporary name is `<file>.tmp-<pid>`, removed if the write or the rename fails. Applied to:
  `state.json` (the restart handover), the pid files inside lock directories (`starting`, the
  take-slot mutex, `land.lock`, a step's build lock), take-slot's units registrations and the
  daemon's ticket. Why those: a reader that gets a torn pid can take it for a dead process and
  remove a live lock, and a torn ticket reads as a one-unit request. Registrations and tickets sit
  in directories whose every entry is a record, so their temporary file lives one level up
  (`.units-<pid>.tmp`, `.ticket-<pid>.tmp`). Alternative: leaving them, since the window is a few
  microseconds (a lock taken over wrongly corrupts a build, and nothing would say why).
- **Left as they are, because no reader can race them**: `report.json` and `report.txt` (written
  by the run's own process at its very end; `marshal report` reads them after the job has ended),
  the failure text in a job's log (the log is a stream readers follow, appended to, never
  replaced), and `config.json` (marshal never writes it; the user does).
- **A compiled step is built as `<name>.building` and renamed to `<name>`**, so the cache name
  holds a whole executable or nothing. A run killed while compiling leaves `.building`, its log
  and the lock; the next one to find the holder dead removes all three. The old takeover removed
  a possibly half-written executable at the cache name; there is none to remove now, and a
  complete one is kept. Alternative: compiling straight to the cache name under the lock (readers
  outside the lock protocol could run a half-written file).
- **The cache key is the first 32 hexadecimal digits (128 bits) of the SHA-256 of the compiler's
  `--version`, a newline and the source text** (`stepKey`), replacing 64-bit FNV-1a. A prefix keeps
  names short; 128 bits of a cryptographic digest do not collide by chance, which 64 bits of a
  non-cryptographic hash were never promised to. Alternatives: the full 64 digits (long names in
  every log line), the first 16 (the old width, with a birthday bound near four billion builds).
  Existing cache entries are simply not found again and rebuilt.

## `top` hides the selection highlight when idle (branch `top-idle-highlight`)

**Settled on the user's delegation 2026-11-07.** Review with the user: the 5 s delay, and the first key only revealing.

- **the selected row's highlight hides after 5 seconds without a key** (`IdleHideMs`),
  and `top` starts with it hidden. Why: `top` is mostly glanced at for progress, and the highlighted
  row reads as something to look at; it matters only when someone is about to act on a job.
  Alternatives: a longer or configurable delay (a knob to document for a cosmetic detail; the
  constant is one line to change), leaving it always on (the request this answers), dimming the
  row instead of hiding it (still draws the eye).
- **the selected job is kept while hidden, and the first selecting key (Up, Down, PgUp,
  PgDn, Home, End, Enter, `l`) only shows the highlight again, without moving or opening.**
  Why: the selection stays where the person left it, and a key pressed blind never moves to a job
  or opens a log they cannot see. Other keys (`q`, `h`, `f`, `k`, `s`, Esc) act at once and count as
  activity: they do not depend on seeing the row. Alternatives: every key only reveals (a `q` that
  needs two presses), the first key also moving (the highlight would reappear on a job the person
  did not choose).
- **the highlight never hides while the log pane, the kill confirmation or the help is
  showing.** Why: there the selection is the subject of what is on screen. When one closes, the
  delay counts from that key. A resize or a snapshot is not activity.
- **the clock is passed in** (`handle(e, now)`, `draw(g, since, now)`, milliseconds) so
  the state can be tested with no sleeps; `MARSHAL_TEST_TOP_IDLE_MS` sets the delay for the
  pseudo-terminal test and is not documented for users. The loop redraws at least once a second,
  so the highlight hides within a second after the delay.

## `top` goes back to the top when the highlight hides over a scrolled list (branch `top-scroll-reset`)

**Settled on the user's request 2026-11-17.** Review with the user: "scrolled" meaning the first visible line is not the first.

- **when the highlight hides (5 s without a key) and the table's first visible line is not the
  first, the table scrolls back to the top and the first line becomes the selection, following the
  newest jobs as a table at the top does.** A table not scrolled keeps its selected job as before.
  Why: a job scrolled out of sight would otherwise be the one the next key shows again, off screen.
  Alternatives: reset only when the selected row is out of view (the request says the list is
  scrolled, not the row), reset when any scroll happened since the highlight began (a scroll back
  to the top would then still clear the selection).
- **it applies whether or not the selected row is still in view; a list shorter than the screen is
  never scrolled, so it never resets; the log pane, the kill prompt and the help keep the highlight
  and so the scroll.** The reset is applied at the first draw or key at or after the hide, so a key
  arriving then finds the top already shown and, the highlight hidden, only reveals it.

## Retention and `marshal clean` (branch `clean-retention`)

**Settled on the user's delegation 2026-11-07.** Review with the user: the defaults (30d logs, 1000 jobs,
365d events, 30d steps), and that `clean` drops events by the configured age.

- **Only jobs that ended for good are cleaned.** A job counts as ended when its last event in the
  log is an ending that is not a retried attempt, and the daemon holds it as not active. Running,
  queued, waiting, paused and retrying jobs are never touched, whatever the rule. Alternative:
  trusting the daemon's memory alone (a job lost across a crash would never be cleaned).
- **`clean [--older-than <t>] [--keep <n>] [--dry-run]`: a job goes when it is older than `t` and
  not among the `n` newest ended jobs; with neither option, every ended job.** Why: `pueue clean`
  removes all finished jobs, and `--keep` is the safety most users want. Ages need a unit
  (`s m h d w`; a bare number is refused, since `--deadline`'s bare number means minutes and an age
  of "7" would be ambiguous). Options given twice, unknown options and arguments are errors.
  Alternatives: `--keep` and `--older-than` as alternatives (union: surprising, `--keep 5
  --older-than 30d` would remove a young job), a `--all` flag.
- **Removing a job removes `jobs/<id>.log`, `jobs/<id>.sample.txt` and `runs/<id>`, and the daemon
  forgets it** (it leaves `ls` and `top`). Later `wait`, `rerun` and dependency lookups answer from
  the event log, exactly as for a job an earlier daemon ran. No new job field: the end time is read
  from the event log, so the restart handover (`state.json`) is unchanged.
- **Run directories**: removed with their job, or when no job of the log has them and no active job
  does; a directory not named by a job id is left alone.
- **Compiled steps** record when they were last used in `<step>.used` (written atomically at every
  use); one unused for the age goes. Why a sidecar: avin's `fs` had no modification time, and
  access times are unreliable on many mounts. A step with no record (cached before this) is
  stamped by the first clean that sees it, so it ages from then. The age is `--older-than` when
  given, else `keep_steps`. A step being built (its lock exists) stays. **Superseded** by the
  executable's own modification time (see "Avin 0.0.13 calls replace the workarounds").
- **`events.jsonl` is trimmed, not rotated**: every event of an ended job whose ending is older than
  `keep_events` is dropped, rewritten with `writeAtomic` by the daemon (the only appender, so no
  append is lost). The job with the highest id is always kept so ids are never reused. Why: readers
  (`history`, `stats`, `rerun`, dependencies, recovery) keep reading one file and need no change;
  learning reads only each kind's last runs, so a year of history is ample. `rerun` of a job whose
  events are gone is refused ("its command is not in the event log"). Lines that are not events stay.
  Alternatives: rotating to `events.1.jsonl` (every reader must read both and the archive still
  grows), trimming by count. `clean` applies the configured `keep_events`; it has no option for it.
- **Automatic retention** runs in the daemon when it starts (also after `restart`) and every hour
  (`MARSHAL_TEST_SWEEP_MS` shortens it for the tests). Defaults: `keep_logs` 30 days, `keep_jobs`
  1000, `keep_events` 365 days, `keep_steps` 30 days; `"never"` turns one off. Why: a month of logs
  and a year of history are a useful record and small; the default must never surprise by deleting
  what a person looked at this week. Here a job goes when it is older than `keep_logs` OR beyond the
  newest `keep_jobs`. Alternatives: sweeping when each job ends (a rewrite of the log on the hot
  path), no automatic retention (the home grows for ever).

## Avin 0.0.13 calls replace the workarounds (branch `use-avin-0013`)

**Settled on the user's delegation 2026-11-07.** Review with the user: a `touch` or restore of a step
counts as a use. Avin 0.0.13 added `process.groupMembers`, `fs.metadata`/`size`/`modified` and
`fs.setModified`; each replaces something marshal did without them.

- **A job's process group is listed by `process.groupMembers(pgid)`, not `pgrep -g`.** An
  `Err` (or a `pgid` of zero or less) reads as no members, as `pgrep` failing did; a group nobody is
  in is `Ok([])`. Why: no subprocess per second per job, and no dependence on `pgrep`. Alternative:
  keeping `pgrep` (a process spawn for each measurement).
- **The `ps -o pid=,time=` query that picks the busiest process for the deadline's stack
  sample stays.** No avin call gives a process's processor time; the call is only made at a deadline.
  The test helper that reads each process's state letters (`ps -o stat=`, to see `T` for stopped)
  stays for the same reason. Revisit when avin can report either.
- **(Replaces "Compiled steps ... `<step>.used`" above.) A compiled step's use is the
  modification time of its executable.** Compiling sets it (the file is new); every later use calls
  `fs.setModified(program, now)`; a clean ages a step by `fs.modified`. No sidecar file is written or
  read. A `.used` file left by an older marshal is removed by the next clean (and the daemon's
  sweep), whatever the age setting, and is not reported. A step that cannot be stamped or read (it
  vanished, or a dangling link) is skipped. Why: one file instead of two, no atomic write on the
  hot path of every run, and nothing to keep in step with the executable. Alternatives: access
  time (unreliable on `noatime` mounts, and reading a file would change it), keeping the sidecar.
  Cost: anything else that rewrites the executable's mtime (a backup restore, `touch`) looks like a use.
- **`clean` reports the bytes it freed, and `--dry-run` the bytes it would free.** The
  sum of `fs.size` of what goes: job logs and samples, every file under a run directory, a step and
  its build log, plus how much the event log shrank when events were trimmed. Printed as
  `marshal: freed 1.5M` (or `would free`), `roundSize`'s units like the memory columns, `N bytes` under
  1K; the reply and the JSON carry the exact number as `bytes`, which an older daemon's reply omits
  (read as 0). Why: the point of cleaning is the space. Alternatives: only a count of files (says
  nothing about space), `du` of the home before and after (counts what other processes wrote meanwhile).

## The log pane's header (branch `top-log-header`)

**Settled on the user's delegation 2026-11-08**; each says why and what else was weighed. Review
with the user: character wrapping rather than word wrapping, and the header dropped in a pane under
four rows.

- **The log pane in `marshal top` opens with a fixed header of the job's kind and its whole
  command line.** Two labelled lines, `kind` and `command` (labels bold, values dim), then a rule across
  the pane in the pane's colour; the log's lines scroll below the rule and the header stays where it
  is. Why: the table elides both, and a job's log says nothing about what ran. The header's look (bold
  labels, dim values, a rule) differs from a log line's plain text, so it cannot be mistaken for
  something the job printed. Alternatives: the kind and command in the box's title (too long for a
  title, and cut off), printing them as the log's first lines (would scroll away and look like output),
  a separate pane (takes rows from the table).
- **A long command wraps by characters at the pane's width, not at spaces.** The wrapped
  lines have no label and sit under the first, and joined they are the command exactly, which can be
  copied back. Alternative: wrapping at spaces (reads better but a long word still needs a hard cut,
  and the lines no longer join to the original).
- **The header never takes the whole pane.** One row is always kept for the log, so in a
  short pane the command shows as many lines as fit and the last ends in `…`; in a pane too small for
  kind, a command row, rule and a log row (under four rows inside the box) there is no header. The rows the log
  has, and so how many lines top asks the daemon for, are the pane's rows less the header's.
  Alternative: always showing the whole command and letting the log vanish in a small terminal.

## Learned memory reservations and admission by measured memory (branch `mem-admission`)

**Settled on the user's delegation 2026-11-08**; each says why and what else was weighed. Review
with the user: the maximum of the last 5 peaks rather than a percentile, and two measured
runs as the least history. The memory budget did nothing in practice: admission counted only `--mem`, nobody
passes it, and two builds peaking at 25–35G each were admitted together on a 64G machine.

- **A job without `--mem` reserves its kind's learned peak: the most of its history key's last 5
  measured peaks, rounded up to a mebibyte.** The history key is the deadline's (kind,
  `+landing` for landing jobs). Why the maximum: memory is not like time, running short costs an
  out-of-memory kill or swapping for every job on the machine, while reserving a little too much
  only delays a start; builds of one kind peak within a narrow band, so the maximum is close to the
  typical case anyway. Alternatives:
  the median or p90 (under-reserves on the run that matters), p90 plus a larger margin (needs more
  history to mean anything), an exponentially weighted mean (slow to follow a kind that grew).
- **Every job that ran and was measured is history, whatever its outcome.** A failed or killed
  build held the memory it held; unlike a duration, a failure does not make the figure wrong. A peak
  of 0 (never measured) is not history. Alternative: successful runs only, as deadlines learn
  (would leave a kind that keeps failing unreserved, the very jobs most likely to be rerun at once).
- **Two measured peaks before it applies; none, 0 as before.** One run may be atypical, and two
  costs little when the daemon measures every job. Alternatives: one (learns sooner, but one
  cold-cache or cancelled run sets the reservation), three like deadlines (slower for no gain,
  since the statistic is a maximum).
- **`--mem 0` opts out.** The command line now says whether `--mem` was given (`mem_given` in the
  submit request), and a given memory, 0 among them, is the reservation. A `mem` above 0 counts as
  given whatever the flag says, so an older client's `--mem 29G` keeps its meaning; an older client's
  `--mem 0` reads as not given and learns. Alternatives: a separate `--no-learn` flag (one more
  option for what `--mem 0` already says), a negative size meaning "learn" (a sentinel on the wire).
- **A learned reservation above the whole budget is held to the budget.** It then fits only when
  nothing else holds memory, so the job starts once the machine is free of other jobs and runs
  alone, never waiting for ever and never refused (a given `--mem` above the budget is still
  refused at submit, as before, since the user asked for what cannot be had). Alternatives: refusing
  it (a kind that once peaked high could never run again), ignoring memory for it (runs beside
  others and swaps).
- **A running job counts as holding max(its reservation, its last measured RSS).** Admission adds
  that, per running job, to the waiting job's reservation and compares with the budget. A job that
  holds more than it reserved (no history yet, or `--mem` too small) is counted for what it really
  holds; one holding less keeps its reservation, for the peak it has not reached yet. Alternatives:
  the sum of reservations plus the sum of RSS (counts the same bytes twice), reservations alone (the
  bug), RSS alone (admits a second build before the first has grown).
- **The reservation is fixed at submit and handed over by restart.** Like the deadline, it is
  computed when the job is submitted (state.json carries `reserved` and `reserved_learned`; state
  saved without them is learned again from the event log's peaks). Alternative: recomputing at
  every schedule (a queued job's reservation would move under it as other jobs end).
- **Shown as RESV with `~`** (`~29G`) in `ls` and `top` where learned, and as `resv` /
  `resv_learned` in the JSON beside the declared `mem`; `status`'s `mem` is the reserved total and
  the new `mem_held` the admission figure.
- **The meter in `top` draws reserved memory in cyan and what the running jobs hold beyond it in
  blue**, the text unchanged; with nothing held beyond the reservations it is drawn exactly as
  before. Alternatives: a second bar (costs a header row), RSS alone (hides what is promised).

## Memory reservations learned per kind and directory (branch `mem-per-dir`)

**Settled on the user's delegation 2026-11-10.** Found when a small `sysl test .` suite (kind `test`) sat `queued (no memory)` with a
learned 27.8G, because kind `test` also covers a compiler's full suite peaking near 26G: 34.1G held
plus 27.8G came to more than the 60.1G budget while 20.9G was actually resident.

- **The learned peak is keyed by kind (with `+landing`) and the job's working directory, and falls
  back to the kind's peaks, every directory's, while the directory has fewer than two.** The
  estimate is unchanged: the most of the last 5 peaks, rounded up to a mebibyte; `--mem`
  overrides both. Why: the directory is what tells two suites of one kind apart without asking the
  user for a finer kind, and the kind's history is still the best guess for a directory not yet
  seen. Alternatives: the command line as part of the key (`sysl test .` and `sysl test . --fast`
  would learn apart, and an argument that changes every run would never learn); asking users to use
  finer kinds (every caller would have to know; the kind also keys deadlines and `stats`); the
  smaller of the two estimates (under-reserves a big directory's first run after a small one's).
- **Old history still teaches.** Ending events already record `dir`, so a log written before this
  change yields per-directory peaks at once; an event without `dir` teaches its kind only.
- **`status --json` (and every job listing) carries `resv_from`**: `given`, `kind+dir`, `kind` or
  `none`; state.json carries it as `reserved_from`, and state saved without it reads a learned
  reservation as `kind`. Why a word rather than a bool: four cases, and a script can tell `--mem`
  from nothing learned. Alternatives: `memFrom` (the protocol's names are snake case), a
  `resv_dir` bool (cannot say `given` from `none`).
- **`stats` stays per kind.** Its PEAK columns describe the kind across every directory; a row per
  directory would multiply its rows and split its duration statistics, which deadlines still learn
  per kind. Alternative: a `--by-dir` option (left for when someone needs it).

## Every action on a run reaches its step (branch `steps-pause-kill`)

**Settled on the user's delegation 2026-11-08.** Review with the user: the remaining race, in which a
step started but not yet recorded misses one STOP.

- **The runner records the running step's process group in `runs/<job>/step.pgid`, and the daemon
  signals and measures the job's group and that one.** A run-type job's step runs in a group of its
  own (so the runner can stop it on a deadline), which left it outside every signal the daemon sent
  the job's group: `pause` and `resume` did not reach it, `kill` and a deadline relied on the runner
  forwarding TERM (and nothing reached a runner that was itself killed), the KILL after the grace
  period went to the runner's group only, and the memory measurement and the deadline's stack sample
  never saw the step. The file is written whole (`writeAtomic`) when the step starts and removed when
  it ends; the daemon reads it at every signal and at every measurement. Alternatives: the runner
  forwards TERM/STOP/CONT (a stopped runner cannot forward anything, KILL cannot be forwarded, and
  the daemon would still not see the step's memory); the runner reports the pgid over the socket
  (a new request and state in the daemon for what a file says as well); steps kept in the job's group
  (the runner could no longer stop one step without itself, and a step's leftovers would be found by
  the job's TERM at the end only).
- **A file, not a job field.** The record lives under the run directory, so a daemon that took the
  job over in `marshal restart` reads it as the old one did, and `state.json` needs nothing new.
  Alternative: a `step_pgid` job field (needs the handover round trip and a message from the runner).
- **The step group is read at every signal, KILL after the grace period included.** A step started
  after a TERM is still reached by the KILL. TERM of a stop goes to the runner alone, whose handler
  stops its step: a step ended under the runner by the daemon's TERM could be read as a failed step
  (exit 1) before the runner knew it was being stopped. A runner killed hard leaves its record, so the daemon's TERM when the job ends
  (the leftovers rule) ends the step as well.
- **Residual race.** A step the runner has started but not yet recorded when STOP arrives is not
  stopped by that STOP (it is by the next signal, and by every TERM and KILL). Alternative: the
  runner blocks signals around the start and the record (not expressible in avin's process API
  today).
- **The stack sample takes the busiest process of all the job's groups**, so a run's sample is of
  the step's busy process, not of the idle runner.

## Job labels (branch `job-labels`)

**Settled on the user's delegation 2026-11-08.** Review with the user: the 80-character limit and the LABEL column's cap in `top`.

- **A label is free text of 1 to 80 characters, and a longer one is refused, not truncated.** The
  message says the length it had. Why: a silently cut label would no longer be the text the
  submitter chose to find the job by, and `history --label` could not find it again. Alternatives:
  truncate (loses text unseen), no limit (a screenful in one `ls` row).
- **Allowed characters: any printable text, Unicode included; control characters (newline, tab,
  escape, DEL and the C1 range) are refused, and so is a space at either end; an empty label is
  refused.** Why: a label is one line in every listing and a terminal escape in it would act on the
  reader's screen; an empty `--label ""` is more likely a shell mistake than a request for none (a
  job with no label simply omits the option). Alternatives: trim spaces silently, accept empty as
  none.
- **The label is part of the job's spec**, so it rides in `submitted`'s `spec`, every event's job
  fields (hence the ending event `history` reads), the saved state and `rerun`. In JSON the member is
  left out for no label, so nothing written for an unlabelled job differs from before and an old
  reader or file means no label. A label already in the log is read as found, whatever the limits are
  now. Alternative: always write `"label":""` (changes every line of every log).
- **`history --label` and `events` `label=` match a part of the label, case as written.** Why: labels
  are written as `train 209`, `release 0.2.4`, and the useful question is "every train"; an exact
  match would need the whole text. Alternatives: exact match, case-insensitive match (a label's case
  can carry meaning; a user can add a second filter). In an `events` filter `label=` takes the rest of
  the filter text, commas included, so it is written last; otherwise a label with a comma could not
  be searched for.
- **`ls` and `history` get a LABEL column only when some listed job has a label**, so listings of
  unlabelled jobs are byte for byte as before. In `ls` it stands before COMMAND (which is free text
  too and stays last); in `history` it is last. Neither elides: plain output is for reading and for
  pipes. Alternative: a column always (changes every existing listing).
- **`top` draws LABEL before COMMAND only when a shown job has a label and the screen leaves COMMAND
  at least 20 cells**; it is as wide as the longest shown label, at least 5 cells and at most 24, and
  a longer label ends in an ellipsis there. It is dropped on a narrower screen. The log pane's header
  shows the whole label after the kind on the kind's line (`kind    build   label  train 209`), wrapped
  under where it began, never elided, since the column often elides it; the line is the one there
  always was for a job without a label. Alternatives: a fixed column (costs every screen the cells),
  eliding in the header (hides what the column already hides).

## Quiet timeouts (branch `quiet-timeout`)

**Settled on the user's delegation 2026-11-09.** Review with the user: whether a learned per-kind
default is wanted, and whether `stats` should count quiet stops in TIMEOUTS.

- **Log growth is measured by the log file's size, not its mtime.** Any change of size, either way,
  is output and starts the clock again. Why: the size changes exactly when the job writes, and it
  is read with the same `stat` an mtime would be; an mtime has a coarse resolution on some
  filesystems (a second or more), can move without output (`touch`, a backup tool, an editor opening
  the file), and is wall-clock time, which jumps when the clock is set, while the quiet clock is the
  daemon's monotonic one. A job's log is only appended to (a retry appends after the earlier
  attempts), so a write never leaves the size as it was. Alternatives: mtime (above); reading the
  tail of the log for new lines (more I/O for the same answer).
- **The daemon looks once a second, on the tick that already measures memory (`Sample`), not with a
  sleeper per job as the deadline has.** Why: output moves the moment a quiet timeout is due, so a
  sleeper would have to be re-armed on every write, which the daemon only learns of by looking; one
  `stat` per job a second costs nothing. The cost is that a quiet job is stopped up to a second
  after its timeout. Alternatives: a sleeper per job woken to look (the same looking with more
  threads); kqueue/inotify on each log (platform code for a second's precision).
- **The kill is the deadline's: the same sample of the busiest process across the job's and its
  step's groups, then TERM to the job's group and KILL to both after the grace period** (`outOfTime`,
  shared by both). The job's `timedOut` mark is set as for a deadline, so everything that treats a
  job being stopped (kill and pause refused, the deadline's sleeper disarmed, a restart stopping it
  again) does so for both; `quietStopped` says which.
- **The outcome is its own, `{"how":"quiet","after_ms":Q}`, with the ending event `quiet`**, not
  `timeout` with a flag. Why: history, `ls`, `top`, `wait`'s line and events filters
  (`outcome=quiet`) then tell the two apart with no reader needing a second field, and a reader of
  the outcome alone knows the timeout. It exits 124 like a deadline (it is a timeout), and it is
  retried like one under `--retries`. `stats`' TIMEOUTS column still counts deadlines only.
  Alternatives: `timeout` plus `"quiet":true` (every existing reader would read a quiet stop as a
  deadline); exit 125 or another code (125 is a lost job; a script testing for 124 wants both).
- **The job's log ends with `marshal: killed after 10m00s without output (quiet timeout); stack
  sample in …`**, appended when the job's process has ended, so it follows everything the job and
  the runner wrote. The deadline's stop writes nothing into the log, as before.
- **A pause is not quiet: a paused job is not looked at, and `resume` starts its clock again** (from
  the log as it is then), rather than carrying the quiet before the pause over. Why: the job could
  not write while it was stopped, and what it does next after a long pause deserves a whole timeout.
  Alternative: subtract the pause, as the deadline does (lets a job that was nearly quiet when paused
  be stopped a moment after resuming).
- **`marshal restart` starts every running job's clock again; the clock is not saved.** The quiet
  timeout is in the spec, so it rides in the state's `spec` (`quiet_ms`, absent for none), and a stop
  under way is `quiet_stopped` beside `timed_out`, so the new image ends it as `quiet`. Why: the
  new image cannot know whether the job wrote during the handover except by its size, which it reads
  fresh; at worst a hung job lives one quiet timeout longer per restart. Alternatives: save the
  last size and its time on the wall clock (one more pair of fields for a second's accuracy).
- **No quiet timeout by default, and none in a job type's file; `run-type` and `train` take the
  option.** Why: some honest jobs are silent for a long time (a linker, a large compile), so a
  default would kill working jobs. A type's `quiet_timeout` key is a natural follow-up.
- **Considered, not built: a learned quiet timeout per kind**, as deadlines are learned (a multiple
  of the longest silence seen in the kind's successful runs). Why not now: learning it needs the
  longest gap between writes of every successful run, which the daemon would have to record per job
  in the event log first; and a learned quiet timeout would apply to jobs that never asked for one,
  the default this item avoids. Recording `max_quiet_ms` on each ending event is the first step,
  after which `stats` can show it and a learned default can be weighed against real numbers.
- **A parameter may not be named `quiet-timeout` or `label`**, run-type's own options. `label` was
  missing from that list, so a type with a `label` parameter had `--label` taken by run-type itself.

## `marshal grep` (branch `marshal-grep`)

**Settled on the user's delegation 2026-11-09.** Review with the user: the option set. A pattern
that backtracks past the regex budget traps today. That is avin's regex library trapping, and it is
fixed there: the budget becomes a failure the caller sees, and then `grep` exits 2.

- **`grep` reads the log file itself, as `tail` does, and asks the daemon nothing.** Why: a waiting
  agent wants the failures out of a log without reading it all; going through the daemon would add
  a request, a reply size limit and a need for a daemon, for a file the command line can already
  read. It works wherever `tail` does, running and ended jobs alike, and across `restart`.
  Alternatives: a daemon request that searches (the daemon's threads spent on a client's scan; the
  whole result in one reply); piping `tail -n 100000` into the system `grep` (needs the log read
  whole by `tail`, and no system `grep` option knows a job id).
- **The log is streamed a line at a time; only leading context is kept.** The state held is the
  last `-B` lines, never the log, so a log of gigabytes is searched in the same small space, and
  `-m` stops reading at once. Alternative: `readText` and split (simple, but holds the whole log).
- **The set is `-i -v -n -c -F -m -A -B -C --last`, and nothing more.** Short options are not
  combined (`-in` is not `-i -n`), `-e` and `-f` do not exist (one pattern, given after the id) and
  `-r` is meaningless for one file. Why: each is one word to read and to test; combining adds a
  parsing mode for a few keystrokes. `--` ends the options so a pattern may begin with `-`.
  Alternative: grep's full set (a long tail nobody waiting on a job uses).
- **Exit codes are grep's: 0 a line matched, 1 none did, 2 an error.** Why: `marshal grep id x &&
  …` reads as grep does. Marshal's own failures already exit 2 (`Trouble`), so nothing new is
  borrowed; a job's status is not involved. `-c` exits by the count too: 1 for a count of 0.
  An unknown job and a job with no log yet are the same error, `job N has no log`, because without
  a daemon the log's absence is all that is known; a queued job that has not started has none.
- **`-i` is `(?iu)`: Unicode's simple case mapping, not ASCII only.** Why: a log may hold any
  text, and `-i` that folds `e` but not `é` surprises. Alternative: plain `(?i)` (ASCII only, per
  the regex spec).
- **`-F` quotes the pattern with `Regex.quote` and goes through the same matcher**, so `-F -i`
  works and there is one code path. Alternative: a substring search (a second matcher for `-i`).
- **A pattern is found anywhere in the line** (an unanchored search), as grep does, not
  anchored to the whole line as `Regex.matches` is.
- **`-m N` still prints the trailing context of the last match**, as grep does; a line inside it
  that would match is context there and is not counted. `-m 0` reads nothing and exits 1.
  `-c` with `-m` counts up to the limit.
- **With `-c`, context options are accepted and have no effect.** `-n` also does nothing with `-c`.
  Alternative: refuse the combination (an error where grep prints a count).
- **`--last N` is two passes: one counts the lines, the second skips to the last N, so `-n` still
  gives the log's own line numbers.** Why: numbers that restart at 1 would not point into the log
  (`tail -n` and `grep -n` side by side would disagree). Cost: the file is read twice, still in
  constant space; for a running job lines written between the passes are searched too. Alternative:
  reading the end with `readTailLines` (one pass, but it holds N lines and cannot number them).
  Context before the first line searched is not printed: it is outside the window.
- **A final line with no newline is a line, as is a half-written one in a running job's log; a
  `\r` before the `\n` is dropped; bytes that are not UTF-8 read as U+FFFD.** All as the library's
  `readLine` does.
- **A pattern that exhausts the regex library's step budget is an error, exit 2** (superseded the
  earlier trap; see "Regex budget" below).

## The landing job's units on top's units line (branch `top-tui020`)

**Settled on the user's delegation 2026-11-09** (the request was the user's).

- **While a landing job runs, top's units line ends with `   landing N`, its units, in the landing
  job's cyan.** `0 + take-slot 0 / 12   landing 1`, or `0 / 12   landing 1` with nothing shared. Why:
  the landing lane sits outside the unit budget, so a landing job's units are in neither the bar nor
  the count, and a machine busy with one landing job read as idle on that line. They stay outside the
  `/ 12` and off the bar, which both describe the budget. Alternatives: counting them into the bar in a
  third colour (would read as part of the budget, and could overfill it), or only the header's
  `landing: job 7 (1 unit)` (already there, but on another line from the units it explains).
- **Nothing is added while no landing job runs**: a lane held by take-slot holds units take-slot
  already reports, and a lane whose job is not among the running ones has no units to show.
- **Where the whole of `   landing N` does not fit on the screen it is left out**, not cut. Why: a cut
  `landi…` or a bare `landing` without the number says less than nothing, and the header's first
  line still names the landing job. Alternative: cutting with `…`.

## `ls` and `status --json` say why a queued job waits

**Settled on the user's delegation 2026-11-09** (the request was the user's). Review with the user:
the reason in the state cell rather than a column.

- **In `ls` the reason follows `queued` in the state cell** (`queued (draining)`,
  `queued (behind 405)`), in the words `top` uses; running and ended rows are unchanged. Why: no new
  column, so nothing moves for listings without queued jobs. Alternatives: a WHY column (shifts every
  row's alignment whenever one job is queued, as LABEL does), or `top`'s `#position reason` (the
  position is not in `ls`'s order).
- **A job held by hand shows plain `held`, with no reason after it.** Why: the cell already
  says it. In `status --json` its `why` is `held`.
- **`status --json` adds `why` (the protocol word) and, for `behind`, `behind` (the id) to
  each queued job**, the encoding `snapshot` uses, minus `position`. Why: scripts can reuse the
  protocol's words. Alternative: `position` and `waits` as the snapshot has them (a second name for
  the same thing).
- **The command line reads the reasons with a second request, `snapshot`, only when some
  listed job is queued.** The reasons come from the one scheduler function `top` uses. Why: `ls` keeps
  its reply and its recent-jobs window. A job that starts between the two requests has no reason and
  lists as it is. Alternative: `ls` reply carrying the reasons (one atomic reply, but a new reply
  shape for every client of `ls`).

## `top`'s LABEL column is sized by display width

**Settled by the user 2026-11-09.**

- **`top` draws LABEL as a tui `Column` with `fit`, `min` 5 (its heading), `max` 24, with COMMAND
  `keep` 20, and the table sizes and cuts it, with `…`.** The width is measured in display cells, so a
  double-width character counts 2; the longest label drawn sets the column, and a screen that would
  leave COMMAND under 20 cells, or where no drawn job has a label, leaves it out. Why: the
  hand-rolled sizing counted characters, so a wide-character label overran its column and shifted
  the ones after it. Alternative: keeping `labelWidth` and counting display width by hand (a second
  copy of what the table already does).

## A pause that holds, and a restart that keeps its socket (branch `restart-flakes`)

**Settled on the user's delegation 2026-11-10.**

- **A paused job's groups are stopped again 10, 50 and 200 ms after the pause, at every sample
  (each second) while it stays paused, and at once by a restarted image.** Why: on macOS a STOP sent
  to a group misses a process that is between fork and exec as it arrives, so a job paused just
  after it started, or while its shell starts a command, ran on with `pause` having answered that it
  was paused. Sending STOP again does nothing to a stopped process and stops one that was missed or
  continued by hand. Alternatives: checking each member's state after the STOP (no portable call
  answers it, and `ps` per pause is a process per check), or refusing a pause until the job has run
  a moment (a job's shell forks for the whole of its life, so it narrows the window without closing
  it).
- **A restarted image takes over its socket's path, removing whatever is there, rather than asking
  whether a listener answers.** Why: a child the old image was starting, forked but not yet running
  its program, holds a copy of the old listener until it does, so under load the new image found
  the path answered, took it for another daemon, and exited, losing its jobs. The image that
  restarts is the daemon: the `starting` lock and its pid keep any other from starting meanwhile.
  Alternative: waiting in the old image for no start to be in flight before it execs (a start can
  be begun by any thread, and a missed one still loses everything).
- **`restart` asks the restarted daemon again when a connection closes unanswered,** until the
  usual 30 s. Why: a connection made in the same moment reaches the old listener's copy and is
  closed when that child's program starts; every other command already asks again this way.

## The LABEL column always shows

**Settled by the user 2026-11-10.** Replaces "only when some listed job has a label" in the label
entries above, and the clause of the entry just above that leaves the column out where no drawn job
has a label.

- **`ls`, `history` and `top`'s job table always have the LABEL column, with an empty cell for a job
  without a label.** Its place, heading and width and cut rules are unchanged (`ls` before COMMAND,
  `history` last, `top` as a fit column of 5 to 24 cells that a screen too narrow to leave COMMAND 20
  cells still drops). Why: a column that comes and goes shifts every other column the moment the
  first labelled job appears, and a reader cannot tell "no label" from "no such column". In `top` the
  column keeps its heading's width when every cell is empty (tui 0.2.2). `status --json` and the events are unchanged:
  they still leave `label` out for a job without one. Alternative: the old rule (listings of
  unlabelled jobs stayed byte for byte as before).

## ELAPSED counts from the start

**Settled by the user 2026-11-10.** Replaces "the time queued for a waiting or queued job" in the
ELAPSED entries above.

- **ELAPSED (`ls`, `top`) and `elapsed_ms` count from when the job started, and are `-` (0 in
  JSON) for a job that has not started: queued, held, waiting for `--after` jobs, or waiting to
  retry.** A running job's is its run time with its pauses left out, a paused job's stands still and
  an ended job's is its run time, all as before. Why: a queue wait ticking in the column that
  otherwise means "how long has it been going" made a long-queued job look long-running.
- **Settled on the user's delegation 2026-11-10: the wait is not lost.** It stays in the job's `queued_ms` (which already carried it, and
  stays in `ls --json`/`status --json`), and the STATE cell already says why it waits. `ls` and `top`
  show no wait time of their own. Alternative: a WAITED column or a figure in the STATE text (more
  width on every row for a number most jobs have no use for).

## Regex budget in `marshal grep` (branch `grep-exit2`)

**Settled on the user's delegation 2026-11-10.**

- **A line on which the pattern spends the regex step budget ends the whole search with exit 2.**
  The message on stderr is `marshal: grep: line N: pattern `P` backtracked too far …`; lines already
  printed stand, `-c` prints no count, and no later line is read. Why: a count or a match list
  that silently skipped a line would be wrong in a way the caller cannot see, and GNU grep ends a
  search the same way when its matcher gives up. Alternatives: skip the line, say so, and go on
  to exit 2 at the end (more output, still a partial answer); treat the line as not matching
  (a wrong answer with exit 0 or 1).
- **The test is avin's `tryMatches`**, so the budget is a value the search sees, not a trap.

## Jobs whose work runs outside their processes (branch `external-mem`)

**Settled on the user's delegation 2026-11-10.** Found running Linux checks in Docker under marshal: `docker run` leaves only the
small docker client in the job's tree, and the work runs in Docker Desktop's VM, under another
account, so marshal learned a near-zero peak and reserved almost nothing.

- **`--external` declares that a job's work runs outside its own process tree.** Such a job
  reserves exactly its `--mem`, is held at that by admission whatever its tree measures, and its
  peak is never learned: the daemon does not remember it, and a daemon recovering from the event
  log skips an ending event marked `"external": true` (`stats` leaves its peak out too). Its run
  time still teaches its kind's deadline, since how long it took is real. Why: a measurement of the
  wrong processes is worse than none; one external run would otherwise pull its kind's learned
  reservation down for every later job of the kind. Alternatives: `--mem-only` or `--unmeasured`
  (name the mechanism rather than the reason; `--external` says what the submitter knows);
  excluding the job's peak only when it looks small (a guess); reading the Docker VM's RSS (out of
  scope: the VM's memory is reserved up front for the whole VM and is not per job, so it says
  nothing about one container).
- **`--external` without `--mem` is refused**, by the command line and by the daemon (a raw
  `submit` with `"external": true` and no `mem_given`/`mem`), with a message saying the work runs
  outside the job's processes so marshal can neither measure nor learn it. `--mem 0` is accepted:
  it is an explicit choice to reserve nothing. Why: an external job has no other source for its
  reservation. Alternative: defaulting to the kind's learned peak (learned from other, non-external
  jobs of the kind, or from nothing).
- **`ls` and `top` show its RESV with `@` before it (`@29G`); `status --json` and every event
  carry `"external": true`, absent for other jobs; `rerun` and `marshal restart` keep it.** Why: one
  character fits `top`'s 6-cell RESV column beside `~` (learned), so no column moves. Alternatives:
  `29G ext` (as the request suggested; does not fit `top`'s column without widening it for every
  job), a separate flag column.
- **A command that plainly runs its work in a container engine, submitted without `--external`,
  gets a warning on stderr, and is submitted all the same.** It is the first word, or the first
  after a leading `sudo`, being `docker` (or a path ending in `/docker`) with `run`, `compose`,
  `build` or `buildx` after it, or `docker-compose`. `dockerize` and `echo docker run` do not count.
  Why: the warning catches the common mistake without second-guessing a submitter who knows better
  (a `docker build` with a tiny context, a remote engine). Alternatives: refusing (blocks legitimate
  uses), marking such jobs external automatically (they still need a `--mem`, so it would turn into
  a refusal), no detection (the mistake is silent until the budget is overcommitted); recognising
  podman, nerdctl and the rest (left until someone needs them).

## Another account's work goes through your own marshal (branch `external-mem`)

**Settled on the user's delegation 2026-11-10.** Another account cannot submit: `~/.marshal/sock` is its owner's, under a home others
cannot enter.

- **The socket stays its owner's alone.** Work that must run as another account (a Docker Desktop
  or a Homebrew owned by another user) is submitted to the owner's marshal as
  `marshal run --external --mem <size> -- sudo -n -u <account> -H <command>`, with a sudoers rule
  that names exactly that command; the README says so. Why: an account that can submit to a daemon
  can make it run any command as the daemon's owner, so opening the socket crosses a privilege
  boundary, while a sudoers rule grants one command and nothing more. Alternatives: a group-readable
  socket in a shared directory (the privilege hole above); a second daemon under the other account
  (two budgets, each admitting jobs as if the machine were its own: the overcommitment marshal
  exists to prevent); a daemon that runs jobs as the account that submitted them (needs root).

## `stats` sizes both peak columns with the rounded formatter (branch `stats-units`)

**Settled on the user's delegation 2026-11-10.**

- **PEAK P50 and PEAK MAX in `stats` use `roundSize`, the formatter `top` uses for PEAK.** Why: they
  used `formatSize`, which shows a size in the largest unit that divides it exactly, so a measured
  peak (never a round number) printed as raw kilobytes (`7320688K`) while another in the same row
  printed `9903M`. A measurement is shown rounded, one decimal under ten of a unit (`7.0G`, `756M`).
  `--json` is unchanged: `peak_p50`, `peak_max`, `peak_rss` and `rss` are bytes, now said in
  protocol.md. Alternatives: renaming the JSON keys with a `_bytes` suffix (breaks readers for a
  clearer name); keeping `formatSize` and rounding the peaks to a mebibyte first (a second rounding
  rule beside `roundSize`).

## The quick lane (branch `quick-lane`)

The request was the user's: a 20-second test sat queued for more than five minutes behind
20-minute builds, waiting for units like everything else.

**Settled by the user 2026-11-10:**

- **A quick job waits when its reservation does not fit in the budget's free memory**, as any job
  does (reason `memory`). Why: a quick job must not push the machine into swap; the lane is about
  units, not memory.
- **A running quick job's reservation counts against the memory budget**, so a development job (or
  a landing job) may wait for it. Why: the memory it uses is in use, however briefly.

**Settled on the user's delegation 2026-11-10:**

- **`--quick` on `submit`, `run`, `run-type` and `train`; the job starts outside the unit budget,
  as a landing job does, and is niced like a development job.** The scheduler decides the quick lane
  after the landing lane and before the development jobs, so it never delays a landing job (a
  landing job that drains the machine holds the quick lane as well) and goes ahead of development
  jobs. Take-slot is told it holds 0 units. Why: the delay was all units; a quick job is short by
  definition, so letting it beside the unit budget costs the long jobs little.
- **Two constants in quick.avin: `QuickSlots` 2 and `QuickCapMs` 2 minutes.** A quick job's deadline
  is the cap, or a shorter `--deadline`; a longer one is refused by the daemon with a message saying
  to drop `--quick`. A run-type's own deadline over the cap gives way to the cap. Past it, the job is
  stopped as any job past its deadline (outcome `timeout`). `--quick` with `--landing` is refused.
  Why: the cap is what keeps the lane quick, and two slots bound how far past the unit budget the
  lane can take the machine. Alternative: configurable values in the config (deferred until
  someone needs another number).
- **A third quick job waits in the quick lane (`quick-lane`, shown `quick lane full`), in queue
  order; the first quick job that waits for memory keeps that memory from development jobs, and the
  quick jobs behind it wait behind it.** Why: otherwise a stream of development jobs could take the
  memory a quick job waits for, and it would starve. Alternative: letting development jobs use the
  memory (fairer to them, but a quick job could wait indefinitely).
- **The hint**: when a job is submitted without `--quick` (and not `--landing`) and its kind's last
  `window` successful runs (at least `minRuns`, as learned deadlines use) took under the cap at the
  90th percentile, the daemon puts a one-line hint in the submit reply (`hint`) and the command line
  prints it on stderr. Why: the daemon already holds the durations; the command line would have to
  read the whole event log. Alternative: computing it in the command line from `events.jsonl` (no
  protocol change, but a full read on every submit).
- **Markers**: `ls` and `top` mark a quick job's kind `^` (a landing job's is `*`); `top` says
  `quick` for a running one and `quick: n/2` in its header while one runs; `status` names the lane
  only while one runs; the job JSON carries `"quick":true` only for a quick job, and `status` /
  `snapshot` carry `quick` (running quick jobs), `status --json` also `quick_slots`. Why: nothing
  changes for anyone not using the lane.
- **Alternatives weighed for the lane itself:**
  - *Auto-promotion by learned duration* (a job whose kind is known to be short goes quick on its
    own): rejected for now; a kind's history does not know this run (a test of a large package has
    the same kind), and a wrong promotion is killed at the cap. The hint offers it instead.
  - *A separate small unit pool* (say 2 units reserved for short jobs): reserved units sit idle when
    no short job comes, and a short job still waits when the pool is busy; the lane costs nothing
    while unused.
  - *Preemption* (pausing a long job to run a short one): a paused job keeps its memory, so it frees
    nothing the short job needs but CPU, and pausing a tool mid-write is unsafe for some; niced quick
    jobs beside the budget get the same effect.

## `top` scrolls back through every ended job (branch `top-history`)

The request was the user's: top's job list could not go back past the ten ended jobs the snapshot
carries.

**Settled on the user's delegation 2026-11-11:**

- **Where the earlier jobs come from: top reads `events.jsonl` itself**, as `marshal history` does
  (each job as its last ending event describes it, a retried attempt skipped, ordered by when it
  ended and then by id). Why: top already reads job logs from their files, so it is a client on the
  daemon's machine and home by design; `history` never asks the daemon; the daemon, which serves
  every job, is not made to read a growing log on a viewer's keypress; and there is no protocol
  change, so a top against an older daemon still scrolls back. Alternative: a `history` request with
  `before`/`limit` answered by the daemon (usable by other clients, but the daemon pays the read,
  and a new request an older daemon refuses).
- **Read once, paged from memory**: the first page reads the whole log and keeps its ended jobs;
  later pages are slices of it. Jobs that end after that come in the snapshots, so the pages before
  them never change. The read is synchronous: `marshal history --limit 5000`, which parses the same
  lines the same way, takes 75 ms on this machine's 5.4 MB, 1,057-job log. Alternatives: reading
  the log again per page (75 ms per page and growing), or a reader thread (no visible pause on a
  far larger log, but state shared with the drawing loop for a pause not yet seen).
- **A page is 100 jobs**, loaded when Down or PgDn is pressed on the last line, the selection put on
  the first job loaded (PgDn too, so a page never skips past jobs the user has not seen). A page whose
  jobs are all already listed is followed by the next. Why: a few screens per load, and every line
  is drawn each frame, so loading only what is scrolled to keeps the frame cheap.
- **End loads every page and goes to the very oldest job**, rather than jumping to the oldest page
  and leaving a hole. Why: End means the bottom of the list, and the list stays one contiguous
  sequence. Cost: on a log of tens of thousands of jobs every line is in the table afterwards.
- **The pages stay through every snapshot until the filter changes.** Once a page is loaded, a job
  that drops out of the snapshot's ten joins the loaded jobs, so the list has no hole; the selection
  stays on its job as before. Without pages loaded nothing changes from before. The running and
  queued filters list no ended jobs and load none; changing the filter drops the pages, as the
  request asked. Alternative: keeping pages across filters (cheaper to come back, but the request
  named the filter change as the end).
- **The position on the bottom line**: `jobs 41–60 of 1,234` at the right end, dim, where it fits
  beside the keys (a message is cut before it); shown while the lines overflow the table or earlier
  jobs may be loaded, so a table that fits with nothing more to load looks as before. `+` follows the
  count until the first page says how many are left; after it the count is exact. Alternative: in
  the header beside the filter (the header is full on a narrow screen).
- **The scroll bar** is tui 0.2.3's `Table.scrollbar`, on for the job table; it measures the lines
  loaded, while the position counts the whole history. It is not on for the log pane: the pane is
  given only the last lines it shows plus how far it is scrolled back, not the whole log, so a bar
  there would size its thumb against the lines read rather than the log.
- **An unreadable log** says `cannot read earlier jobs: <why>` on the bottom line, loads nothing,
  and is tried again on the next key.

## `wait <id> --timeout` (branch `wait-timeout`)

**Settled on the user's delegation 2026-11-11:**

- **`wait <id>` takes `--timeout <t>` before or after the id.** The help already listed it. When the
  job has not ended by then the command prints `marshal: timed out after <t> waiting for job <id>` and
  exits 124, as `wait --until` does; the job is left running. A job that ends first gives its own
  status, as before. Why: one exit code for "gave up waiting" across both forms. Alternative: a new
  code for the id form (a script would need to know which form it called).
- **`--since` is refused with an id** (`--since goes with wait --until, not with a job id`) rather than
  ignored. Why: a job id's wait is already answered at once for a job that has ended, so there is no
  past for `--since` to look back into; accepting it silently would suggest it did something.
  Alternative: ignoring it (a typo would pass unnoticed).
- **The timer runs for the whole command**, so a daemon that has to be started counts against it.

## `top` stays at the top as jobs arrive (branch `watch-scroll`)

**Settled on the user's delegation 2026-11-11:**

- **A table whose selection is on the first line keeps it there across snapshots.** Before, the
  selection followed its job's id, so each new job above it pushed the selected row down and the
  table scrolled to keep it visible: left open for hours, the running jobs crept out of view. Now a
  flag is set at the start and whenever a key (Home, Up, a filter change) leaves the selection on the
  first line, and cleared by any key that moves it elsewhere; while set, a snapshot leaves row 0
  selected, so the newest and running rows stay visible. Why: it needs no clock, and idle time alone
  would not tell a user parked on a job from one who never touched it. Alternatives: returning to the
  top once the highlight has hidden (the view would jump under a user who is reading a row); keeping
  the selected job on screen only while the highlight shows.
- **A user who moved the selection down keeps their job**, as before, including a job that ends and
  moves into the ended section and a job in loaded earlier pages. A filter change keeps the selected
  job where the new filter lists it, and follows the top if that is row 0. The look is unchanged.

## Waiting is bounded: the machine drains for a job that has waited too long (branch `no-starve`)

**Settled on the user's delegation 2026-11-11.** The bug: a 12-unit job waited indefinitely, `queued (no units)`, while urgent jobs
submitted after it started one after another; each took a unit or four as others ended, so the
units never all came free at once. The urgent band and priorities put later jobs ahead by design;
the unbounded wait was not.

- **The bound is a time, `drain_after` in `config.json`, 10 minutes by default (`"never"` turns it
  off).** Once the first development job in queue order has waited that long since it queued, it goes
  ahead of every other development job, urgent ones included (reversed by branch `urgent-drain`:
  the urgent band now goes ahead of the drain). If it fits, it starts and nothing else
  changes. If not, the machine drains for it: no other development job starts until it has started,
  except as backfill (the next section). Why time: it is what the user notices, is the same for a 1-unit and a 12-unit
  job, and survives `restart` with no new state (a job's arrival is already kept). Alternatives: a
  count of times passed over (needs a new counter kept across restarts, and "passed" is ill-defined
  when several jobs start in one look); a bound proportional to the job's deadline (a long job would
  wait longer to start, the opposite of what it needs; a learned deadline also moves); dropping
  backfill only (does not help: urgent jobs are not backfill, they are ahead in the queue).
- **Which job: the first in queue order past the bound**, so among several the urgent band and
  priorities still decide, and a job that queued earlier but sits further back (a lower priority)
  is bounded too. Two big jobs past the bound drain one after the other.
- **The wait is counted from when the job last queued** (`arrived`: submitted, ready after its
  `--after` jobs, or a retry). A job held by hand counts the time it was held; once released it may
  drain at once. Alternative: not counting held time (a new field; holding is rare and deliberate).
- **The landing lane and the quick lane go on beside a draining job.** A landing job (a train) takes
  the landing lane, which is outside the unit budget: it never holds the units the draining job waits
  for, so starting it delays nothing, and everyone waits on the train. Quick jobs are outside the
  budget too, at most 2 and 2 minutes each. Both still count memory, so a draining job short of
  memory can be delayed by them; that wait is bounded by the lanes' own limits (one train, two short
  quick jobs at a time). Alternative: holding them too (would stall landings behind a benchmark, and
  a train's reserved lane exists so that it is never stalled by development work).
- **`ls` and `top` say why.** The draining job shows `queued (draining)`, the word a landing job
  short of memory already uses for "nothing else starts until I do"; each development job it holds
  back shows `queued (draining for 1567)`. The protocol word is `draining-for`, with the job's id in
  `draining_for`, as `behind` carries `behind`. A job the drain makes wait for take-slot still says
  `take-slot`. Nothing else in either view changes.
- **Deadlines are untouched: a job's deadline counts from its start**, so an urgent job held by a
  drain loses none of it, however long it waited. The hold is never silent (`draining for N`), and it
  is bounded by the running jobs' own deadlines, since the draining job starts once they end. A
  `marshal wait --timeout` on a held job times out as it would for any queued one.
- **take-slot**: while a job drains, the daemon's ticket is that job's, at its own arrival, so
  take-slot runs that came after it wait; take-slot waiters that came before it keep their place.
  Alternative: the ticket ahead of every take-slot waiter, as a draining landing job takes (would let
  a late development job jump take-slot runs that waited longer).
- **Killing the draining job releases the hold at once**: the next look finds the next job past
  the bound, if any.

## An urgent job's kind is marked `!` (branch `urgent-mark`)

**Settled on the user's delegation 2026-11-11.**

- **Urgency is a kind suffix, not a state**: `test!`, as `*` marks landing and `^` quick. Why:
  urgency is where a job stands in the queue and it stays on the job while it runs and after it
  ends; the STATE column already says where a queued job waits and why, and a job that runs has no
  state left to carry it. Alternative: a state word (`urgent` in place of `queued`), which would
  hide the reason it waits and say nothing once it runs.
- **The marks combine, in a fixed order: the lane's, then `!`** (`test^!`, `test*!`). Why: urgent
  joins the urgent band of the job's own lane, and `submit` refuses only quick with landing, so
  quick+urgent and landing+urgent are both legal jobs; a job is never both quick and landing, so at
  most one lane mark precedes the `!`. Alternative: `!` instead of the lane mark, which would hide
  which lane a job runs in.
- **Everywhere the kind is shown**: `ls`, `top` (live rows and the earlier ones scrolled back to) and
  `history` use one function. `history` reads `urgent` and `quick` from the ended job's event; it did
  not show `^` for a quick job before, and now does, as `ls` and `top` do. The job JSON already
  carries `urgent`; no JSON spells the suffix.
- **A kind too long for `top`'s 8-cell KIND column is cut in its NAME, and the marks stay whole
  after the ellipsis** (`avin-g…*`, `funl-t…!`, `test-s…^!`), where the table's own cut at the right
  edge used to drop them (`avin-ga…`). Only a column narrower than the ellipsis and the marks cuts
  the marks, from the right (`…^!`, `…^`, `…`). `ls` pads its columns to the widest cell and never
  cuts, so its kinds are always whole. Why: the mark says how the job is treated, and the name is
  what can be spared. Alternative: widen the column to the longest marked kind, which moves every
  other column.
- **The mark follows the band**: `priority <id> --urgent` adds `!`; a number removes it; a job
  submitted `--urgent` keeps it to the end.

## A drain backfills (branch `drain-backfill`)

**Settled on the user's delegation 2026-11-11.** The bug (user, on 0.2.10): one 1-unit build ran with most of an hour to its deadline,
a 12-unit job drained for it, and seven 2–4-unit jobs waited `draining for` it on 11 idle units.
"If it's draining, then shouldn't it let queued jobs run if they can".

- **The drained job's expected start** is when enough running jobs are expected to have ended for
  it to fit (units and memory both). Each running job is counted by its kind's **learned** duration
  (the median `expected_ms`), or by its **deadline** when too few runs are known: the guess used
  elsewhere (half the default deadline) is not good enough to promise a drained job anything, and
  a deadline is a bound marshal enforces. Whether the duration was learned is a new job field,
  `duration_learned`, kept across `restart` (absent reads as not learned, the cautious side).
- **A job backfills** when it fits now and either (a) it too is expected to end by then, counted the
  same way, or (b) it takes only units and memory the drained job will leave spare at its expected
  start (0 when it needs the whole machine), whatever its length. Candidates are taken in queue
  order (urgent first), as before; one that may not start does not block those behind it. This is
  EASY backfilling, the rule the queue already uses for a blocked head, now applied to the drain.
- **Overrun is accepted, and bounded.** A learned duration is a median, so a backfilled job will
  sometimes run past it. A running job past its estimate is expected at any moment, so once the
  drain waits on it the expected start is "now", and nothing further backfills: the drained job is
  delayed by at most that one job's overrun, which its own deadline bounds, and delays never stack.
  A job of an unlearned kind is counted by its deadline and so can never overrun into the drain.
  Alternatives: backfilling only with a margin (e.g. twice the median; halves the idle units
  recovered for a risk already bounded by the deadline), only kinds with a learned duration (the
  screenshot's jobs would have run anyway by their deadlines, and the deadline form is exact), or
  only by deadlines (safe, but a learned 5-minute test with a 40-minute deadline would never fit).
  Revisit if drains are seen to run late.
- **Nothing backfills ahead of a drained job that waits for take-slot**, as nothing overtakes a
  job waiting on take-slot's runs elsewhere: they may end at any moment.
- **It says so.** A backfilled job's log begins `marshal: backfilled ahead of <id>`, and its
  `started` event adds `backfilled_ahead_of`. The jobs still held keep `draining for <id>`; `ls` and
  `top` are otherwise unchanged (no new column).

## A job running before the drain counts by its deadline once past its estimate (branch `backfill-live`)

**Revised 2026-11-19 (branch `marshal-040`, below):** a job running before the drain is now counted
by a realistic end, not its deadline. This entry is kept as the history of why the deadline was
chosen.

**Settled on the user's delegation 2026-11-11.** The bug (user, live on 0.2.11): 4 of 12 units free, a 12-unit job draining, and a
1-unit 40-minute build and a 4-unit 30-minute test waiting `draining for` it while the one job
holding the drain had two hours to its deadline. Cause: that job, an avin gate, had run past its
learned median (13 minutes), and the other running job, a test backfilled earlier, past its own (25
seconds). "A running job past its estimate is expected at any moment" made the drain's expected
start *now*, and nothing backfills ahead of a drain expected now. A median is passed by half of all
runs, so this stopped backfill on most drains, not only after an overrun. take-slot was idle and
not the cause.

- **A job that was already running when the drain began** (the job waited past `drain_after`) and
  has passed its estimate is counted by its **deadline** (with time paused added), the latest it can
  end: past the median nothing learned predicts it any more, and the deadline is the bound used for
  a kind with nothing learned. A deadline already passed counts as now (the job is being stopped).
- **A job started since the drain began** (one backfilled ahead of it, or a landing or quick job)
  and past its estimate is still expected at any moment, so the overrun rule keeps its purpose: an
  overrun delays the drain by at most that job's own deadline, and delays never stack, since the
  window for more backfill is fixed by deadlines of jobs older than the drain.
- **The cost**: when the old job ends early, the drained job may wait for jobs backfilled into a
  window as long as the old job's deadline. That is what backfill trades in every case; jobs that
  end as expected leave the drain starting no later than the old job's deadline.
- Alternatives: keep "past its estimate is expected now" (the bug); count an overdue job by twice
  its elapsed time or some quantile (no basis in what marshal enforces, and a promise to the drained
  job it cannot keep); mark backfilled jobs in the job's state (needs a persisted field; the start
  time against the drain's start says the same, stateless, and a restart keeps both).
- **The blocked head's rule before the bound is unchanged**: a running job past its estimate still
  stops backfill behind an ordinary head, since that head is not promised a start; once it has
  waited `drain_after`, the drain's rule above applies to it.
- **The daemon decides again every 3 seconds whatever take-slot is.** The ticker ran only where a
  take-slot directory was shared, so without one nothing reconsidered the queue as time passed (a job
  passing its estimate or its wait bound) until some job came or went.
- **`expected_ms`, `duration_learned`** are now on every job in `status --json`, the snapshot and
  events, and **`expected_start_at`** (wall-clock ms) on the job the machine drains for, so a drain
  can be read from outside. `ls`'s why-line is unchanged: a time would change its look.

## A typed job runs from its own copy of marshal and its type (branch `stable-step-path`)

**Settled on the user's delegation 2026-11-11.**

- **`run-type` copies what the run reads into `<home>/typed/<name>` and submits the job against the copy.** The job's command was marshal's own resolved path and the type file's, and `run-steps` resolves `stock:` steps from its own executable's directory at each step, so an upgrade that removes an installation (Homebrew deletes the old Cellar version) failed a running job at its next stock step and a queued job at its start. The copy holds `bin/marshal` (a hard link of the executable: no space, and the job runs the marshal it was submitted with), `share/marshal/steps` (marshal's stock steps, as an installation lays them out, so `MARSHAL_STOCK` for the job names it), and `type/<type>.job` with each literal `avin:<path>` step it names at its relative path. A queued job submitted before an upgrade starts correctly after it, and runs the type as it was submitted.
- **Where the copy cannot be made** (a step path with `..`, a `${}` reference or a missing source; no free disk) the job is submitted as before, from the installed files, with a note on stderr. Where only the hard link fails (another file system) the job runs the installed program through its stable path: Homebrew's `<prefix>/opt/<name>` for a path in `<prefix>/Cellar/<name>/<version>`, else the path itself, so a development build works unchanged.
- **The copy stays until the retention sweep**, which removes `typed/*` older than the step age (30 days by default, or `clean --older-than`), because `rerun` submits the same command. It is reported with the run directories. A copy cannot be tied to the job's run directory: the job id is not known when the command is built.
- Alternatives: only a stable path (Homebrew's `opt/marshal`; fixes brew but not other installs, and a queued job would run a newer marshal and type than it was submitted with); the runner moving the copy into the run directory at start (breaks `rerun`, and the executable's path then names the old place); copying the executable (35 MB a job); `avin:` steps that reach outside the type file's directory (cannot be placed relative to a copy without rewriting the file).

## Exclusive jobs, for benchmarks (branch `exclusive`)

**Settled by the user 2026-11-12** (the design): `marshal run --exclusive` starts a job only when no
marshal job runs in any lane, and nothing else starts while it runs; it never pauses or kills a
running job; `--quiet-load <n>` also waits for the one-minute load average to stay below `n` for a
minute; while it runs its log gets the load and the busiest processes outside marshal at intervals;
a landing job queued before the exclusive one starts goes first, and one arriving while it runs
waits; `--deadline` still applies.

**Settled on the user's delegation 2026-11-12** (choices the design left open). Reviewed with the user 2026-11-12 and kept:
an urgent job submitted later still starts ahead of a queued exclusive job.

- **What an exclusive job holds back while it waits (from the moment it queues, its load settled or
  not; see "An exclusive job waiting for the load" below): every job queued behind it, in queue order —
  development jobs, quick jobs and later exclusive jobs — but never a landing job.** The jobs ahead
  of it (and take-slot's waiters that arrived before it) are decided as if it and the jobs behind it
  were not there; it starts once nothing runs or starts, nothing ahead of it waits, and take-slot
  holds nothing. Why: without it a stream of short jobs (two quick slots refilling every few seconds,
  development backfill) could keep the machine from ever emptying; holding back from the moment it
  queues, not only once it heads the queue, bounds its wait by the jobs already ahead of it.
  Alternatives: hold back only once it is the queue's head (a stream of jobs ahead of it in the
  urgent band could still delay it, and the jobs between could start, then run long); let quick jobs
  through (the quick lane alone can keep the machine busy). An urgent job submitted later still goes
  ahead of it in the queue, since that is what `--urgent` means — the user may want to revisit this.
- **A waiting exclusive job never holds the landing lane; only a running one does.** A landing job
  queued at any time before the exclusive job starts goes first, even while other jobs still run.
  Why: a benchmark must never delay a release train, and the landing lane is outside the unit budget
  anyway. Alternative: holding landing jobs that arrive after the exclusive job queued (a train
  would wait for the machine to empty and a benchmark to run).
- **An exclusive job weighs the whole unit budget.** The daemon sets its units to the budget at
  submit, whatever `--units` said (no refusal: a script passing `--units` everywhere keeps working),
  and records that spec; `ls` and `status` show the budget in use, and take-slot is told it holds
  every unit, so take-slot's runs wait for it. Its memory is not limited by the budget, as a landing
  job's is not: it runs alone. Alternatives: refusing `--units` with `--exclusive`; keeping its own
  units (misleading `status`, and take-slot would start runs beside it).
- **Not niced**, as a landing job is not: a benchmark measures the machine, and nothing of marshal's
  runs beside it. Alternative: niced like a development job (it would lose to background work
  outside marshal, which is what it measures against).
- **`--quiet-load`: the load is read once a second** (on the daemon's existing one-second tick,
  `sysctl -n vm.loadavg`, the first figure), for every exclusive job waiting with one — queued, or
  still waiting for others or to retry, so its clock is never stale. The clock starts when a reading
  falls below `n` and stops at any reading at or above it; the job may start once it has run for the
  window (60 s). A reading is taken at submit, so the first decision has one. The clock is not
  carried across `marshal restart` (the window starts again, as the quiet-timeout clock does). A
  load that cannot be read holds nothing back. Why: the one-minute average is already smoothed, so a
  second's resolution loses nothing; a missing `sysctl` must not hold a job for ever. `ls` shows
  `settling (load 7.9 ≥ 4)` while it is at or above, and `settling (load 3.5 < 4 for 20.0s)` while the
  window runs; `emptying` comes first while jobs still run, and the load is shown only once it is
  settling (below), as `settling (load …)`. Alternatives: sampling on the 3-second
  scheduling tick (coarser `ls`), or counting the window only once the machine has emptied (a load
  that is low while marshal's jobs drain counts toward it here, which is what was asked: the load,
  whoever makes it).
- **The sample line: `marshal exclusive: load <1m> <5m> <15m>; busiest outside marshal: <name>
  <pid> <cpu>%, …`**, written as the job starts (before its own output) and then every 30 s (looked
  at on the one-second tick), naming the 5 busiest processes with any processor use. The job's log is
  opened for appending, so the lines and the job's output interleave whole. Why: the `marshal
  exclusive:` prefix is what a result-reading script greps; the load figures and the process names
  are enough to tell a disturbed run from a quiet one; 30 s is often enough for a multi-minute
  benchmark and adds nothing measurable. Alternatives: a separate `<id>.samples` file (one more file
  to find and clean), or `top`-style per-second sampling (noise in the log).
- **"Outside marshal" is every process except the daemon, its descendants (every job's tree), and
  the members of the job's own process groups** (its step group among them, which catches a process
  the job started that left its parent). `ps -A -o pid=,ppid=,pgid=,%cpu=,comm=` is read once a
  sample; descent is followed by parent pid. Why: jobs are the daemon's children, so descent covers
  marshal's own work; the group check covers a daemonised child. Take-slot's runs are outside
  marshal and do show. Alternatives: excluding by process group alone (misses a job that makes new
  groups); naming every process (unreadable).
- **`--exclusive` with `--landing` or `--quick` is refused**, and so is `--quiet-load` without
  `--exclusive` or not above 0. `ls` and `top` mark an exclusive job's kind `#` (before the urgent
  `!`; `history` does not, as the event log's ended jobs do not carry it); `top` says `exclusive` for it running; `status` adds `; exclusive job N owns the
  machine: nothing else starts`; the job JSON has `"exclusive":true` and `quiet_load`, `status` and
  the snapshot `exclusive` (the running one's id, or null). New reasons to wait: `emptying`, `load`
  (with `load`, `load_limit`, `calm_ms`) and `exclusive` (with `exclusive_id`), shown `emptying`,
  `load …` and `exclusive N`. The quick hint is never given to an exclusive job.
- **The test hooks**: `$MARSHAL_TEST_LOAD_FILE` (the load read from a file), `$MARSHAL_TEST_PS_FILE`
  (the process table from a file), `$MARSHAL_TEST_QUIET_LOAD_MS` (the window) and
  `$MARSHAL_TEST_EXCLUSIVE_SAMPLE_MS` (the interval), as the existing `$MARSHAL_TEST_*` hooks.

## `history` marks an exclusive job's kind `#` (branch `exclusive-mark`)

- **`history` and `top`'s history view mark an exclusive job's kind `#`, as `ls` and `top` do**, `!`
  after it for an urgent one (`bench#!`), and `top`'s help lists `#` beside `^`, `*` and `!`.
  Why: a job's kind reads the same wherever it is listed. Alternative: leaving ended jobs unmarked,
  which hides after the fact that a result was measured on an owned machine.

## An exclusive job waiting for the load (branches `exclusive-wait`, `excl-starve`)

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

## Memory learned per command, adapting, and kept in memory.json (branch `mem-learning`)

**The user's direction, 2026-11-13**, given in three steps while this was built: *"the amount of
memory that a job needs should be tied more specifically to which kind of job it is. it can't be
something generic like 'test'"*; *"it should also be able to adapt to changes in memory
requirements"*; *"the information shouldn't just be stored in memory. it needs to be persisted"*.
Found when the machine ran one job at a time: nearly every queued job reserved about 37G of a 56G
budget. Kind `build` covered compiler gates and trains peaking at 33G, run from a fresh scratch or
worktree directory each time, so almost every job fell back from its (empty) directory to the kind's
history, and the kind's maximum was the heaviest gate anyone had run lately. A 1-unit build and a
plugin build each inherited it. This replaces the per-kind and per-directory rules of `mem-per-dir`
and `mem-admission` where they differ; the margin, the hold to the budget, `--mem` and admission by
max(reservation, measured) are unchanged.

- **Learned memory is keyed by what the job runs: kind, lane and command signature, refined by
  directory.** The signature is the program's basename, then its subcommand and its target (the
  first two later words that are not options or numbers, each as its last path component):
  `sysl test compiler` and `sysl test .` are different work, and worktrees of one repository share.
  A shell is its script's name (`zsh gate.zsh`), without arguments, which in a train are branch
  names that change every run. A `-c` is the command it runs, past `cd`/`export` steps. Wrappers
  (`env`, `nice`, `caffeinate`, `nohup`, `time`, `timeout`, `sudo`, `exec`, `command`) and
  `NAME=value` settings are passed over. Lookup: the signature in the job's directory (`cmd+dir`)
  once it has a run there, else the signature anywhere (`cmd`), else nothing. Why: the user's
  first direction, and the data. The heavy jobs were declared as 1 unit (shell scripts that run a
  suite at `--jobs 4` inside), so the per-unit scaling the director first proposed would have given
  a 1-unit build 33.8G per unit: still poisoned. The kind stays in the key so a landing gate learns
  apart from a development run of the same command, and two kinds that happen to share a command
  (`avin-gate`, `test`) never teach each other. Alternatives: the whole command line (an argument
  that changes every run, such as a branch or a file list, would never learn); the kind with
  per-unit scaling (above); finer kinds (every caller has to choose well, and kinds also key
  deadlines and `stats`).
- **No fallback to the kind, and a command never seen reserves 0.** The user's direction. Admission
  counts a running job at max(reservation, measured RSS), so a first run that grows holds back every
  later start as soon as it is measured (once a second). What that does not cover is several new
  heavy commands admitted in the same moment, before any of them is measured. A small fixed default
  was weighed for this and rejected: a default small enough not to recreate the collapse (2–4G)
  does not stop two 33G gates starting together, and one large enough to (16G+) is the collapse
  again. The remedy is the caller's, and the README's "Using marshal well" now says it: give `--mem`
  on the first run of new heavy work, and keep recurring script names stable. One run is enough to
  learn from (`minRuns` 1, was 2): with a specific key one run says what the work needs, and waiting
  for a second would leave the second run unreserved too.
- **The estimate is the most of the last 3 peaks, rounded up to a mebibyte (window 10 before).**
  Settled on the user's choice 2026-11-15: 3 runs, so one heavy run stops holding the queue sooner;
  the reservation still covers the heaviest recent run.
  This is the user's second direction: it must follow the work up and down. Up at once: the newest
  peak is always in the window, so the next reservation is at least that peak. When a peak is learned,
  every job still queued or waiting reserves again, so queued jobs of that command take the higher
  figure before they start (the reservation was fixed at submit before). Down steadily: once the
  work needs less, the old peaks leave the window one run at a time and the reservation reaches the
  new level on the 3rd run; one spike is forgotten the same way. Work that varies
  run to run reserves the top of its last 3 runs, which covers its range and moves only between the
  levels the top peaks take. In a test of fifteen peaks wandering between 8G and 10G, the reservation
  stays at 9G or 10G. A job running above its reservation is still counted at what it measures.
  Alternatives: a decaying maximum (est = max(peak, est × d)) moves on every run while the peaks
  are noisy, which is the thrashing the user ruled out; the second-highest of a longer window
  forgets a spike sooner but follows a real step down more slowly, and is harder to explain; an
  exponentially weighted mean or percentile under-reserves the run that matters, and memory, unlike
  time, costs every job on the machine when it runs short.
- **There is no margin on a learned reservation: the peak measured once a second is the
  reservation.** Settled on the user's request 2026-11-15: no margin; the peak measured once a
  second is the reservation, since reserving more than work uses blocked the queue. This replaces
  the 10% the entries above once named; the estimate stays rounded up to a mebibyte, and a
  `MemoryLearning` with a `marginPercent` above 0 still adds it.
- **The learned peaks are kept in `<home>/memory.json`, written after every job that ends.** This is
  the user's third direction. Format: `{"version": 1, "peaks": {"<key>": [bytes...]}}`, the last 20
  peaks of each key, oldest first (more than the window, so a later wider window has history). The
  write goes to a temporary file whose name holds the pid and a per-process counter, then a rename,
  so two writers never share a temporary file, and a reader sees one whole write or another, never
  a mixture. The daemon writes from its own loop, so its writes are also in order. At startup the
  daemon reads it. A missing, unreadable or other-version file (older or newer) is set aside with a
  line on stderr, and the peaks are learned again from `events.jsonl` and written at once. Why a
  file of its own: the event log is trimmed by `marshal clean` and the daemon's sweep (`keep_events`,
  365 days by default), so a command run only now and then would lose what it taught. Replaying a
  large log also costs time at every start, and the log's peaks are keyed by whatever the code of
  the day derives. Alternatives: only the event log (the trimming); keeping the model in
  `state.json` (that file is only for handing over across `restart` and is removed after);
  rewriting the file on a timer (a crash would lose the last few jobs' peaks for no saving that
  matters, since a job ends at most a few times a minute).
- **Old events still teach.** Every ending event already records `cmd` and `dir`, so the signature
  of a log written before this change is derived from the recorded command. An event without a
  command, which no marshal ever wrote, teaches nothing; one without a directory teaches its
  command only.
- **`resv_from` says `cmd+dir`, `cmd`, `given` or `none`**, and `ls`/`top` keep `~` for a learned
  reservation. A state saved by an earlier daemon, mid-restart, keeps the `kind+dir` or `kind` it
  recorded until its job ends, so readers accept both old words.

## An urgent job is not niced, and a script is learned by its path (branch `urgent-nice`)

Reported by the sysl session during a release: an `--urgent` gate without `--units` ran its whole
process tree at nice 15, backfilled ahead of a draining job, while a landing job's processes ran at
nice 0; and it reserved 34G and expected 10 minutes learned from five other scripts that were all
called `gate2.zsh`, each in a scratch directory of its own.

- **An urgent job runs un-niced, as a landing and an exclusive job do, however it starts** (in its
  turn, or backfilled). What decides is the urgent band as it starts, so `priority <id> --urgent`
  un-nices a job too, and `priority <id> <n>`, which takes a job out of the band, leaves it niced.
  Why: `--urgent` is for a release's critical path, the work every other session is waiting on; at
  nice 15 its compilers lost the processors to every development job beside it, which defeats the
  band. Alternatives: un-nice only a job submitted with `--urgent` (the band, not the flag, is what
  `ls` and the queue show as urgent); a level between (it would still lose to un-niced work).
- **A script keeps its path in the command signature.** A shell running a script is the shell and
  the script's path as written (a leading `./` left out), an interpreter (`python3`, `perl`,
  `ruby`, `node`, ...) the script's path and its first argument, and a program that is itself a
  script (by its ending: `.sh`, `.zsh`, `.py`, ...) its path and first argument. Why: a script's
  name says little: sessions write `gate2.zsh` into a scratch directory per item, and each is
  different work. A relative path stays relative, so `zsh scripts/test.sh` in every worktree of a
  repository is still one command. Alternatives: the path resolved against `--dir` (worktrees would
  stop sharing a relative script's history); the label in the signature (a label names the run,
  `rel0110 gate2`, so the same script run under a new label would never learn); hashing the
  script's contents (an edit to a gate would forget its history).
- **memory.json is version 4; an older file drops its scripts' keys and keeps the rest.** A key
  under the old form could hold several scripts' runs mixed, so it cannot be split; every other key
  is the same under both forms and is kept. A key is a script's when its signature begins with a
  shell or an interpreter followed by a script, or with a script. The scripts' runs the event log
  still has are learned again under their new keys at the daemon's start, and the file is written
  as version 4 at once; what the event log has trimmed of them is gone. Alternatives: drop the
  whole file and learn everything from the event log (it would lose every command's history the log
  has trimmed); keep the old keys as a fallback (it is the mixing being removed).
- **Not changed: an urgent job's default units.** A job without `--units` and without learned
  cores weighs its kind's default, 4 for a `test` and 1 for anything else, urgent or not; the
  reported job's 1 unit was that default (none of the `gate2.zsh` runs had cores learned), not a
  learned value. Urgency orders the queue; it does not size a job, and a job that knows it is big
  says so with `--units`, or learns it after its first measured run.

## A learned deadline is never tight against a real run (branch `deadline-margin`)

Reported by the nex session: job 3470, a `train` (`--test "sysl test . --jobs 4"`) in
`/Users/ed/dev/sysl-lang/nex`, was stopped at its learned deadline of 13m11s after 13m17s, green and
still running (591 passed). Its deadline came from the history key `train+landing`, the kind with its
lane, which held the 19 successful trains in the log: 18 of nex (5m36s to 21m37s) and one 1.6s probe
train in a scratch directory. Their median was 6m36s (395938 ms), and twice it, 791876 ms, was the
deadline, below two of the runs the key itself held (12m58s and 21m37s). Durations had been learned
per command since 0.3.5; deadlines were still learned per kind.

- **A deadline is learned from the most particular runs there are**: the job's command in its
  directory (`memoryDirKey`), else its command anywhere (`memoryKey`), else its kind
  (`historyKey`), each only with at least `learn_min_runs` (3) of the last `learn_window` (20)
  successful runs; else the kind's default. The command is the signature durations, memory and
  cores are already learned under. Why: a kind covers work of every size (every train of every
  repository, every `test`), so its median says little of one command; nex's trains would have
  shared their key with every other repository's. Alternatives: the command only (a new command
  would have only the default, 45 minutes or 2 hours, where its kind's runs say more); the median
  window of durations, 5 (a deadline wants the longer memory: one slow run in 20 is a real one).
- **The deadline is the later of twice the median and 1.5 times the longest recent run, never under
  the floor.** Why: twice the median alone can sit below runs that really happened (job 3470's key
  held one of 21m37s under a deadline of 13m11s), and a suite that grows by a few tests between
  runs runs past its longest; 1.5 times the longest leaves half a run's room over anything seen. A
  hung job is still stopped, at most 1.5 times its slowest real run. Alternatives: a percentile
  (p90) times a factor (too few runs make p90 the longest anyway, and it forgets the run that most
  needs room); 1.25 times the longest (too little for a suite that grew 30% since); 2 times the
  longest (a single outlier would hold a hung job for twice the slowest run for 20 runs); a larger
  factor on the median (it moves the deadline of every job, fast or slow, to fix the slow tail).
  The margin is `Learning.marginPct` (150); it is not a setting in config.json until someone needs
  one.
- **A single outlier raises the deadline until it leaves the window.** A 60-minute run among
  10-minute ones gives 90 minutes for the next 20 runs. Why: the outlier happened, and the cost of
  a loose deadline (a hung run holds its units longer) is less than that of a tight one (a green
  run is killed and its whole time is lost). Alternatives: discarding the longest run (that is the
  run the deadline most needs to allow for).
- **A run its deadline stopped is a lower bound: until the command next succeeds, its deadline is
  at least 1.5 times how long that run ran.** It is kept per command key (in its directory and
  anywhere), the longest such run since the key's last success, and a success clears it. The
  daemon learns it as it stops a job, and a starting daemon recovers it from the event log's
  `timeout` events, so memory.json is unchanged. A job retried after a timeout has its learned
  deadline learned again, so its next attempt does not stop where the last one did; a given
  `--deadline` (and a quick job's cap) is never changed. Why: a timeout says the work takes at
  least that long; without it, a command that outgrew its history (a new suite with three short
  runs that then doubles) would be stopped at the same point on every repeat until someone passed
  `--deadline`. Alternatives: not adopting it (job 3470's own repeat would have passed with the
  rest of this change, but the short-history case would not); counting the stopped run as a
  successful one (it never finished, and its time would lower the median of a long command); a
  fixed allowance over the stopped run (a deadline that grows by half on each repeat finds a long
  suite's length in a few runs). The cost: a command that hangs every time is given half again as
  long on each repeat until it succeeds; `--quiet-timeout` is what stops a hang early. A `quiet` stop is not counted: it says the job had
  stopped writing, not that its work was long.
- **`--deadline` overrides everything**, as before. `stats`' DEADLINE is still per kind: the
  deadline a job of the kind gets while its command has too few runs of its own, now with the same
  margin over the longest run.

## The daemon raises its jobs' limit on open files (branch `nofile-limit`)

**Settled on the user's delegation 2026-11-14.** Reported by the slate session: every job ran with
the soft `RLIMIT_NOFILE` 256 (hard unlimited), launchd's default, inherited by the daemon, while a
login shell has 1048576; slate's test spawning 1024 actors, a libuv loop each, failed with `EMFILE`
under marshal and passed outside it.

- **The daemon raises its soft limit at start-up, before any job starts, and every job inherits
  it.** A restarted image raises it again (it is already raised: nothing changes). The start line
  names it (`open files 10240`), `status` ends with it and `status --json` has `nofile`. Why: the
  limit is a process attribute a child inherits, so the one place that sets it covers every job,
  however it is started. Alternatives: setting it in each job's child before `exec` (the daemon
  starts jobs through `Command`, which has no hook there, and a limit on the daemon itself is what
  its own sockets and logs want too); a `ulimit` wrapper around each command (a shell between
  marshal and every job, for one setting).
- **Raised to the hard limit where it is a number; to `OPEN_MAX` (10240) where the hard limit is
  unlimited; a soft limit already higher is kept.** Why: on macOS 27 `setrlimit` accepts an
  unlimited soft limit for open files and `getrlimit` reports it, so `ulimit -n` says `unlimited`,
  while the kernel still opens no more than `kern.maxfilesperproc`; a program sizing a table or a
  close-every-descriptor loop by that limit is then misled. The setrlimit manual's answer is
  `min(OPEN_MAX, rlim_max)`, which is also what is asked where the system refuses the target.
  Alternatives: `kern.maxfilesperproc` (245760 here), as Go's runtime uses: it needs
  `sysctlbyname`, whose `void *` result Avin's C bindings refuse (a `void *` other than a callback's
  `userdata`); reported as a gap for Avin to close, after which the fallback can become
  `min(hard, kern.maxfilesperproc)`. Review with the user if 10240 by default is too few: the
  `nofile` setting below asks for more today.
- **`nofile` in config.json asks for a soft limit of its own**, a whole number at least 1, held to
  the hard limit, lower than the inherited one too. Why: a machine whose work needs more than
  OPEN_MAX (or wants less) says so once. Alternatives: no setting (10240 would be the most any job
  could have under an unlimited hard limit).
- **The limits are reached through `@c` bindings of `getrlimit` and `setrlimit`** with `struct
  rlimit` mirrored and `RLIMIT_NOFILE`, `RLIM_INFINITY` and `OPEN_MAX` bound as constants, checked
  against `<sys/resource.h>` and `<limits.h>` (`nofile.avin`); libc needs no `pkg-config`.
  `OPEN_MAX` is a macOS header's (glibc defines none), so this ties the build to macOS, as the
  `sample` at a deadline already ties that behaviour.

## The limit on open files follows the kernel's per-process ceiling (branch `nofile-sysctl`)

**Settled on the user's delegation 2026-11-15.** This replaces the entry above that raised to
`OPEN_MAX` (10240) where the hard limit is unlimited, the one the user was asked to review.

- **Where the hard limit is unlimited the soft limit is raised to `kern.maxfilesperproc`; where it
  is a number, to the hard limit held to that ceiling; a soft limit already higher is kept; the
  config's `nofile` still wins, held to the hard limit.** Why: the kernel opens no more than
  `kern.maxfilesperproc` files in a process (245760 here) whatever the limit says, so it is the real
  limit and 10240 was an arbitrary fraction of it; a test spawning thousands of event loops needed
  more. `OPEN_MAX` stays the answer where `sysctlbyname` fails, and `min(OPEN_MAX, hard)` the one
  where `setrlimit` refuses the target. Alternatives: keep 10240 and tell users to set `nofile` (a
  setting everyone with a large suite must discover); unlimited (misleads programs that size a table
  by the limit).
- **The setting is read through an `@c` binding of `sysctlbyname`** whose result buffer is an
  `Array[int]` (`length(oldp)` and `inout size_t *`, now accepted by the C bindings); only a
  four-byte answer counts, so an unknown name or a wider setting is None (`sysctlInt`).

## A job is its whole process tree, and units are learned from the level it held (branch `units`)

**Settled on the user's delegation 2026-11-14.** The user's `marshal top` showed an avin gate at
`CORES 0` while the machine's other CPU was 3.2, and full avin gates' USED at 0.2–1.2 cores though a
run did 2 h of test time in 17 min: avin's test runner starts each test binary in a process group of
its own, which a job's two groups (its own and its step's) did not hold. And: "the learned units may
be too high. they don't seem to match the load and higher units per job tends to block things from
running."

- **A job's processes are its groups' members and every descendant of them by parent pid, with the
  groups those descendants lead; measurement, pause, resume, kill, a deadline and the job's end all
  reach that one set.** One `ps -A -o pid=,ppid=,pgid=,time=` per sample serves every job. A
  descendant in a group someone else leads is the job's alone and is signalled by pid. Why: process
  groups are how a program says "these belong together", so following the groups its descendants
  lead keeps that, and the parent pid is the one link every child has. Alternatives: following
  parent pids alone (misses a group's members whose parent has gone); sessions (a test runner that
  calls `setsid` would escape again, and a session holds more than one job's work for an
  interactive shell); a kqueue `NOTE_TRACK` on each job (follows forks as they happen, but needs
  bindings Avin does not have, for little that a listing each second misses).
- **The groups a job was found in are remembered while anyone is in them, and saved across a
  restart.** Why: a process whose parent has ended is reparented to process 1 and cannot be reached
  by parent pid, yet is still the job's work (the job's end must still reach it). A group with
  nobody left in it is forgotten at once, because its number may then be given to a new process
  that is not the job's. Alternatives: remembering pids (reused far more often than an empty
  group's number is, and a process that forks again leaves its pid behind).
- **Memory is still each process's resident bytes asked of the system**, now over the tree's
  processes; where `ps` cannot be run, over the groups' members as before. Why: exact, and what
  memory learning has always measured. Alternative: `ps`'s `rss` (kibibytes, and one more column to
  trust).
- **Units are learned from the 75th percentile of a run's two-second levels (`held_cores`), not its
  highest one.** The meter keeps a count of each level it measured, in hundredths of a core (at most
  a few thousand entries however long the run), and an ending event records the percentile beside
  `peak_cores`; history written before `held_cores` existed teaches its peak, so the change takes
  effect run by run. Why p75: a gate that bursts to 8 cores while compiling and then runs at 2 for
  most of its time held 2, and reserving 8 for its whole run kept everything else off the machine;
  the median would under-count work that is busy a little over half its time, and three quarters
  still reserve what the job usually needs. Over-committing processors only slows niced jobs, which
  share the cores the scheduler gives them. Alternatives: the mean (dragged down by idle stretches
  at start and end, and up by a burst); the median (too low for a job busy just over half its time);
  a time-weighted peak with decay (a parameter to tune, and harder to explain in `ls`). Review with
  the user if p75 still reads high or low against `top`.
- **Memory learning stays on peaks.** Why: memory over-committed is dangerous (the machine swaps,
  or a job is killed), while processor time over-committed only slows niced jobs. `show` and `top`'s
  PEAK stay the peak: it is what the job reached, and the learned units say what it held.

## A given `--units` is a ceiling; `--units-exact` keeps it (branch `units-ceiling`)

**Settled on the user's delegation 2026-11-15** (the user agreed to the ceiling). The user's queue of
25 jobs: almost every one was submitted with `--units 8`, the running one held 8 units while it kept
one core busy, nothing else fitted, and 11 cores idled. Learned units sized only the jobs that gave
none.

- **A job that gives `--units N` weighs min(N, learned) once its command has `learn_min_runs`
  measured runs; with fewer it weighs N.** Learned is what `learnedUnits` teaches a job that gives
  none: the most of the last 5 runs' held levels (p75), rounded up to a quarter, at least a quarter.
  Why a ceiling: a submitter's `--units` is written once into a script and copied, while what the
  command uses is measured on every run, so the measurement is the better guide where it is lower;
  where it is higher the submitter's figure stands, because a job weighing more than it asked for
  would push out work the submitter planned around. Why the same held p75 and not something more
  cautious: it is already what jobs without `--units` weigh, so one rule sizes both, and
  over-committing processors only slows niced jobs. Why `learn_min_runs` (default 3) and not one
  run: overriding a figure the submitter gave deserves more evidence than filling in a missing one,
  and it is the threshold learned deadlines already trust. Alternatives: a hint alone (what 0.3.11
  did; the user's queue shows it is ignored); a ceiling with headroom (`1.5 × learned`: one more
  parameter, and the queue fills less); trusting one run (a single light run, a cache hit, would cap
  a heavy job).
- **`--units-exact` keeps N exactly** (on `run`, `submit`, `run-type` and `train`; `rerun` keeps
  it). Why: some work needs its units whatever it was measured using: a benchmark that must not
  share, a job whose measured level is low because its work runs elsewhere. On `run` and `submit`,
  `--units-exact` without `--units` is refused naming both, since there is nothing to keep; on
  `run-type` and `train` it keeps the type's own units, which count as given. `--exclusive` and
  `--quick` jobs keep what they have, as before.
- **What was asked for is kept beside what is weighed.** The spec gains `units_asked` and
  `units_capped` (the event log, the saved state and `status --json`), and `units_exact`. Why: a
  re-sizing (a run teaching a new level, a restart) starts again from what was asked, so a cap can
  rise back to N and never above it; and `ls` and `top` can say `8→~1.5`. `top`'s UNITS keeps its 5
  cells, so the arrow form is shown only where it fits and `~1.5` otherwise: widening the column
  would take cells from COMMAND on every screen for a rare row. `run` and `submit` say
  `marshal: units 1.5, learned (asked 8); --units-exact keeps 8` on stderr; there is no per-job
  `show` command, so that line, `ls` and `status --json` are where it is told.
- **A capped job that uses more than it weighs is left alone.** No preemption: it keeps running at
  the weight it started with, and its command's next runs learn the higher level. Why: processors
  over-committed only slow niced jobs, and stopping work to re-weigh it costs more than it saves.
- **Memory is unchanged.** A given `--mem` still wins, and memory is still learned from peaks. Why:
  memory over-committed swaps or kills, processors over-committed only slow.
- **Queued and waiting jobs that gave units as a ceiling weigh again** when a run teaches a new
  level and on a restart, under the same rule, starting from what they asked for. A rerun asks for
  what the job asked for, weighed again.

## Memory is the physical footprint, not the resident size (branch `mem-footprint`)

- **A job's memory is the physical footprint of its processes, as `proc_pid_rusage` reports it
  (the figure Activity Monitor's Memory column shows), summed over the job's process group.** The
  names and JSON fields (`rss`, `peak_rss`, `resv`) are unchanged, so the wire format and every
  screen look as before. A process that ended, or that may not be asked, counts 0 as before. Settled
  on the user's choice 2026-11-15: footprint, not RSS (RSS counted shared and droppable pages and
  missed compressed ones: 24.8G vs 21.5G on a sysl test job); peaks recorded as RSS age out of the
  three-run window.

## Processor use from the kernel's counters (branch `cpu-accuracy`)

- **The machine's processor use is read from the kernel's tick counters, and a job's from
  `proc_pid_rusage` with its reaped children's time.** The machine: `host_statistics`'s
  `HOST_CPU_LOAD_INFO` (user, system, idle and nice ticks of all processors together, 32-bit
  counters that wrap) read with each measurement; the busy cores over the last two intervals are
  Δ(user + system + nice) / Δ(all) × `hw.ncpu`, the window a job's level covers, so `cpu` and
  `jobs` describe the same seconds. A job: each process in its tree (still found by one `ps`
  listing) counts its own user + system time and its reaped children's; a process seen and then
  reaped has what it was last seen using taken off its nearest live ancestor's reaped growth, so it
  is not counted twice; and when the job's own process is reaped (`waitPidCpu`), its whole time is
  the job's total where that is more than the samples counted. Times are Mach absolute time,
  converted with `mach_timebase_info`. `ps %cpu` stays only for naming the busiest processes outside
  marshal in an exclusive job's log, and a test's stand-in for `ps` still sets what jobs used. Settled
  on the user's choice 2026-11-15: CPU from tick counters and rusage including reaped children (ps
  %cpu lagged and missed short processes: marshal read 11 cores while all 18 were busy).
  Alternatives: `host_processor_info` per processor (the same total, with an out array the kernel
  allocates and `vm_deallocate` frees, for nothing the total does not say); a kqueue
  `NOTE_EXIT` on every process to catch its final time (bindings for little the reaped times miss).
  What is still not counted: a process whose parent ended first is reaped by process 1, and what it
  used after the last sample is lost.

## Polite mode, while the user works on the machine (branch `polite`)

Settled on the user's design 2026-11-15: *"a new marshal feature to help me when i'm in my day job
… when in that mode, marshal won't try to make best use of the machine but rather only schedule say
3/4 of it. for jobs that need more, it just lets those go through single file. that way when i'm
working, the machine doesn't get jammed."* The name is the user's, **polite**, and so is the command:
*"it could just be `marshal polite 0.75` (without the "on") for turning it on."* What follows are the
choices the design left open (settled on the user's delegation 2026-11-15).

- **The polite budget is the fraction of both budgets, units rounded down to a quarter and memory
  down to a mebibyte, at least one of each.** Down, so polite never admits more than the fraction;
  12 units at 0.6 is 7 units, not 7.25. An unlimited memory budget stays unlimited. A fraction is
  above 0 and at most 1 (1 changes no size, so no job runs alone, but the landing and quick lanes
  still count against the units, below); `marshal polite` alone is 0.75, and `3/4` is
  read as well as `0.75`. Alternative: rounding to the nearest quarter (could admit slightly more
  than asked).
- **Every lane counts against the polite budget.** A landing or quick job's units, which the full
  budget leaves outside the unit count, are counted beside the development jobs' while it runs, so
  a train started while the user works does not jam the machine on top of what is already running.
  The lanes keep their own rules otherwise: a landing job still goes first and starts when the lane
  is free and its memory fits, and now also when its units fit; when they do not, it drains the
  machine exactly as it does for memory (nothing else starts until they have freed), so it is never
  starved, and one bigger than the polite budget starts once nothing else runs. A quick job still
  starts outside the units, at most two at a time, but its units then count against what
  development jobs may start. **Review with the user:** whether a landing job should keep its
  outside-the-units lane even while polite (a release train would then start at once beside a
  full polite budget, as it does today).
- **A development or quick job bigger than the polite budget (units or memory) runs alone through
  the exclusive machinery.** The scheduler marks it `alone` and treats it as an exclusive job that
  reserves the machine at once: it starts only when nothing of marshal's runs or starts and
  take-slot holds nothing, nothing starts beside it while it runs (no development, quick, landing,
  exclusive or backfilled job), and the jobs queued behind it wait for it, so no stream of small
  jobs starves it. Unlike an exclusive job it keeps its niceness, waits for no load, is not sampled,
  and does not weigh the whole budget: it runs at its own size. A landing job is never marked alone
  (it has its own single-file rule above), and an exclusive job is unchanged. Whether a job runs
  alone is decided at each look from the polite budget then in force, so switching polite off lets
  a waiting big job start beside others at once, and a job already running past the polite budget
  when polite is switched on is counted as running alone: nothing starts beside it, and it is never
  stopped. Alternatives: a separate single-file queue (a second copy of the drain logic the
  exclusive one already proves), or refusing big jobs while polite (the user said they go through).
- **Why a job waits says polite.** `polite budget` (it would fit beside what runs in the full
  budget, not in the polite one), `polite: runs alone` and `polite: N runs alone`; in `top`'s
  14-cell STATE column `polite`, `runs alone`, `alone N`; in the protocol `polite`, `alone` and
  `for-alone` with `alone_id`.
- **The display.** `status`: `units 3.25/9 of 12, memory 12G/42G of 56G, polite ¾, …`; `top`'s
  header `polite ¾` after the queued count, and its units and memory meters drawn against the polite
  budget with the full one after `of`; the CPU meter keeps the full budget, since it measures the
  machine. A vulgar fraction for halves, thirds and quarters, the number otherwise (`polite 0.6`).
  `status --json` and the snapshot carry `polite` (`fraction`, `units`, `memory`, and `until` while
  the schedule sets it) or null; `unit_budget` and `mem_budget` stay the full budget, so readers that
  know nothing of polite mode read what they always did.
- **The setting is daemon state, kept across `marshal restart`** in `state.json`, like a held queue.
  A daemon stopped and started again begins not polite (the schedule, if any, still applies).
  Alternative: a file of its own that survives a stop (left for when it is wanted).
- **The schedule (`polite_schedule` in config.json) is off unless given.** Windows in local time,
  the zone read once as the daemon starts. `days` lists days and ranges (`mon-fri`, `sat,sun`,
  `fri-mon` wraps), every day when absent; `until` may be `24:00`; **an overnight window is
  supported**: one whose `until` is before its `from` belongs to the day it begins on and runs into
  the next; `from` equal to `until` is refused. Where windows overlap, the first listed holds. A
  window's end is exclusive (at 16:05 a 08:00–16:05 window is over). A window is looked at whenever
  the daemon schedules (each tick while anything is queued), so a window's start or end takes effect
  within a tick.
- **What the user says by hand wins for as long as it was said for.** A setting made inside a window
  (`off`, or another fraction) is tied to that occurrence of the window and holds until it ends;
  after it marshal is not polite, and the next window is polite again. A setting made outside every
  window holds outside them, and each window that begins after it overrides it while that window
  lasts, then the setting applies again. **Review with the user:** whether a fraction set outside the
  windows (say on a Saturday) should still be in force on Monday evening after the window, as it is
  now, or end with the next window.

## The unit budget is the machine's core count (branch `units-cores`)

**Settled on the user's decision 2026-11-15:** *"since marshal is a single workstation job scheduler,
it could choose the maximum number of units to be the number of cores of the machine it's running
on"*.

- **The default budget is `hw.ncpu`, the logical processor count**, read by the daemon when it
  starts (18 on the development machine). A unit has meant a core since 0.3.11, so one unit per
  logical core is the whole machine. Before, the default was a hard-coded 12.
- **config.json's `units` still overrides it**, and a count that cannot be read falls back to 12.
- **Everything else follows the budget, not the number.** `--units` is held to the budget, an
  exclusive job weighs all of it, polite mode takes a fraction of it (¾ of 18 is 13.5 units), and
  `status` and `top` draw it. `$MARSHAL_TEST_NCPU` names the count for a test (the e2e helpers set 12).
- **The budget is read once, at daemon start**: a change needs `marshal restart`, as `units` in
  config.json always did.

## Learning by a chain of keys, and live charging (branch `units-by-kind`)

**The cause (finding of the sysl session, 2026-11-15).** Units, memory and durations were learned
per command signature, and a script's signature is its path as written. A release gate or a train
is a script whose path is new every time (`…/release-0115/gate.zsh`, `…/train/train314.zsh`), so it
was always a command never run before: job 4621 (`zsh …/release-0115/gate.zsh`, kind `build`)
weighed the default 1 unit and held 15.24 cores (USED 12.4), and job 4611 (`zsh …/train314.zsh`)
weighed 1 and peaked at 16.7, while the load average stood at 39–50 against an 18-unit budget. Its
expected duration came from the kind alone (2 minutes, for a 54-minute gate).

**The design (decided with the user).** A key chain, most particular first: `cmd+dir`, `cmd`,
`norm+project` (the command made alike, in the job's project), `kind+project`; never a kind alone,
a label or an owner; each key trusted from 3 runs (`learn_min_runs`); a fallback key whose runs
spread widely not trusted; only clean runs learned from; a cautious default by class where no key
is trusted; and live charging as the backstop, which never preempts. Deadlines and memory move to
the same chain, and `ls` (FROM) and `status --json` (`units_from`, `resv_from`, `deadline_from`)
say which key each came from.

The constants below are **settled on the user's delegation 2026-11-15**. **Review with the user**,
each of them:

- **The raise window is 90 seconds** (`RaiseAfterMs`, config.json's `raise_after`; `"never"` only
  charges). Long past a burst of linking or a test's parallel moment, short beside the runs that
  matter. The raise is to the *least* level seen during the window, the level it sustained, not its
  peak, and a job that dips to what it weighs starts the clock again. Weighed 60 s (bursts of a
  parallel link raise too readily) and 120 s (a 20-minute train spends a tenth of its run
  under-weighed). Charging itself is immediate: admission counts the more of the weighed units and
  the last measured level from the first sample.
- **A raise is registered with take-slot; a charge is not.** When a job is raised, its file in
  take-slot's `slot-units` is rewritten (under the mutex) to the units it weighs now, and a restarted
  daemon rewrites every running job's, mending one an image before this rule left at its submitted
  weight. A landing job (which holds `land.lock`) and a quick one (which holds none of take-slot's
  units) are left as they are. The unraised live charge is not written: it moves sample by sample,
  and take-slot would then see the budget flicker; the raise is the level the job has sustained.
  Weighed: registering the charge every sample (more exact, many writes under take-slot's mutex,
  and a figure that falls back as soon as a burst ends).
- **Commands are made alike by digits and opaque ids.** In each path component and word, a run of
  digits, with the `.` or `_` between digits of a version, becomes `#` (`0.11.5`, `0115`, `314`); a
  component of at least 8 hex digits and dashes with a decimal digit and a letter among them (a
  session UUID, a hash) becomes `*`. The UUID rule is needed: the sysl session's scripts live under a
  scratch directory named by its session id, so without it no train of one session would learn from
  another's. Weighed: making only the last component alike (misses `release-0115/`), and dropping the
  script's directory altogether (merges unrelated scripts of one name).
- **The project is the main repository of the job's `--dir`**, a worktree resolved through its git
  directory's `commondir` (read from the files, not by running git); a directory outside git is its
  own project. For the event log's older runs, whose worktrees are often torn down, a directory that
  no longer exists is the repository beside it whose name its own begins with and a dash follows
  (`sysl-rel-0115` → `sysl`), the longest such; failing that, its nearest existing ancestor's
  repository, else itself. Every event now records `project`, so the guess is needed only for
  history written before this.
- **Spread: the 90th percentile of a key's last 10 runs more than 3 times its 10th** rejects a key
  below `cmd+dir`. Each run counts at least a floor (1 core for units, 1 GiB for memory, 1 minute for
  durations), so idle or tiny runs that differ by fractions are not spread. `cmd+dir` is trusted
  however it spreads (it is the work itself in its own tree). Deadlines take any key's runs however
  they spread, because what they teach is already at least 1.5 times the longest run, and rejecting a
  spread key would drop a gate to the 20-minute build default. Weighed: a coefficient of variation
  (needs more runs to mean anything), max/min (one outlier rejects a key).
- **Units are the 80th percentile, by nearest rank, of the last 10 clean runs' held levels**
  (`CoresWindow` 10, was the most of the last 5). Memory stays the most of the last 3 clean peaks.
  A single busy run among five or more no longer sets the units of every run after it; live charging
  covers the run that needs more.
- **A run is clean** when its ending event is `finished`, it exited (no signal), and marshal did not
  kill it; timeouts, quiet timeouts and kills are not. **Abnormally short** is under a quarter of the
  median of the work's earlier successful runs, read from its most particular key with 3 of them;
  work with fewer has nothing to be short against, so nothing is short (a command that always takes
  a second still learns). Weighed: an absolute floor (2 s), which would have kept every short command
  from ever learning. A failure that ran its course is clean: a failed build holds the memory it
  holds. Durations are still learned only from runs that exited 0.
- **The cautious default by class**, as a share of the budget: a quarter for a gate, train, release
  or landing job (the kind or a dash- or underscore-separated word of it is `gate`, `train`,
  `release` or `landing`, or it runs in the landing lane), a sixth for a test, a ninth for a build,
  and 1 unit for anything else; never under 1 unit nor over the budget. On the 18-unit machine: 4.5,
  3, 2 and 1. Before it was 4 for a `test` and 1 for anything else.
- **Three runs a key, for memory too.** Memory reservations were learned from one run; they now wait
  for 3 like everything else, admission still counting a running job's measured memory meanwhile.
- **A given `--units` is lowered (the ceiling) only by the command's own keys** (`cmd+dir`, `cmd`),
  never by a project key: work that only looks alike does not override what a job asked for. A given
  `--units` is the floor of live charging: a raise only ever goes up.
- **Expected durations (ETAs, drains)** take the project keys after the command's own (which still
  teach from one run, as before), with the same spread check (floor 1 minute), and the kind's history
  only after them all.
- **The external, exclusive and quick cases.** An external job's tree is not where its work runs, so
  it is charged its weighed units and never raised; an exclusive job already weighs the budget; a
  quick job weighs no units in the development budget. Each keeps its semantics, and so does the
  landing lane, whose units count against the budget only where they did before.
- **Overruns** (a run its deadline stopped) are remembered under the chain's keys but
  `kind+project`, which covers other work.
- **memory.json is version 5**; a file before it takes every project key from the event log and
  keeps its command keys.

## A running landing job's units count; every log names its project (branch `project-header`)

**The finding (sysl's train315, job 4697, 2026-11-15).** A landing job of kind `sysl-train` weighed
the class default of 4.5 units and was seen at 31.2 cores, yet `ls` showed UNITS 4.5 throughout.
Neither live charging nor the raise exempts a landing job: it was measured and charged like any
other. It was never raised because it never sustained more than 4.5 cores for the 90 s window: its
peak was 31.2 but it averaged 2.31 cores (3308 s of processor time in 1430 s) and held 1.01, so its
bursts ended before the window did. `ls` shows what a job weighs now (raised: FROM says `live`), and
USED beside it showed the bursts. What did exempt it was admission: the landing lane sat outside
the unit budget, so whatever it was charged held back nothing, and development jobs were admitted
beside its 31-core bursts.

- **A running landing job's units count against the budget, as every running job's do**: its
  charge (`charged`: what it weighs, or what it was last measured using where that is more, raised
  after `raise_after`) is in the development jobs' sum, in `status`'s units and in the start
  estimates. Its own start is unchanged: it starts whatever units the others hold, once its memory
  fits, so a release train is never queued behind development work; a landing job starting takes its
  units from the development jobs decided after it in the same pass. Take-slot registration stays
  as 0.3.23 decided: a landing job holds `land.lock`, never units in `slot-units`. A quick job still
  counts only against a polite budget. **REVISIT with the user**: this reverses the first entry of
  this file ("outside the unit budget"); weighed: counting only what it uses beyond what it weighs
  (keeps the lane's reserved slot free of development jobs' arithmetic, but a train that idles at
  1 core would still cost nothing and one that bursts would cost its whole burst), and leaving the
  lane outside (the finding).
- **Every job's log begins with `marshal: job <id>, project <project>, dir <dir>`**, the project
  being the one 0.3.22 works out (a worktree's main repository; a directory outside git is its own).
  Written as the first attempt starts, ahead of a line an overdue exclusive job was told while it
  waited; a retry's `marshal: attempt` line and the job's output follow it. Weighed: writing it at
  submit (a job cancelled while queued would leave a log of one line), and a header on every attempt
  (repeats what the first says). There is no `show` command; `status --json` already carries
  `project`, and `ls` keeps its columns.

## A learned deadline is enforced with a margin (branch `deadline-margin`)

**Settled on the user's delegation 2026-11-16.** The user asked for "say 50%" added to the learned
running time. Bench job 4991 ran with no `--deadline` and was stopped at a learned 26m28s when the
bench had grown to need about 90 minutes; the margin is for ordinary run-to-run variance, not for
that case, which still wants a `--deadline`.

- **A learned deadline is enforced at `deadline_margin` times itself** (`config.json`, default
  `1.5`). Learning itself is unchanged (twice the median or 1.5 times the longest, at least the
  floor); the margin is applied after it, to the deadline the job is stopped at. `status --json`'s
  `deadline_ms`, `top`'s DEADLINE, the event log's `deadline_ms` and the timeout line give the
  enforced deadline, and `stats`' DEADLINE does the same for a key with enough runs.
- **What it does not touch**: a given `--deadline` (enforced exactly as given), a `--quick` job's
  cap, a kind's default when nothing is learned (20m build, 45m test, 30m else, 120m landing:
  already chosen to be generous), and the expected duration and ETA, which estimate the run and
  not the stop.
- **A deadline learned from an overrun is widened too.** It is learned from history as the others
  are (1.5 times how long the stopped run ran), so it gets the same margin; a repeat of a stopped
  run therefore grows by 2.25 times per stop rather than 1.5, which reaches a run that has really
  outgrown its history in fewer kills. Weighed: leaving the overrun bound unwidened (but then a run
  stopped at an enforced deadline would be given less room next time than the one that stopped it).
- **The setting is a number from 1 to 100**, read to the nearest hundredth; `1` enforces the
  learned deadline itself. Anything else (below 1, above 100, a string such as `"1.5"`, `true`,
  `null`) keeps the daemon from starting with `` config.json: `deadline_margin` is a number from 1
  to 100, such as 1.5 ``. The upper bound only keeps the arithmetic in range. Weighed: a percentage
  (`50`, "add 50%"), which reads as the request did but is ambiguous beside the other factors; a
  margin added in minutes, which a 30-second job and a 2-hour one cannot share.

## Admission charges the peak, nothing reserves 0, and a memory-pressure guard (branch `mem-peak`)

**Settled on the user's delegation 2026-11-18.** The user: *"Marshal should be keeping this from
happening."* At about 16:00 the 64G machine went 5.6G into swap while marshal saw `rss` 37.5G and
`mem_held` 49.5G against a 56G budget, and kept admitting. Seven of the eight running jobs had
`resv 0`, `resv_from "none"`; six of them had peaked at 22.4, 18.6, 18.0, 16.3, 6.2 and 6.2G (about
88G together) but were charged what they held at the moment, 2.0, 1.6, 3.0, 16.3, 4.4 and 4.6G. A
job in a trough freed "room" the next admission took, and then the peaks coincided. They were
unlearned because the sysl session runs a fresh scratch script per job (`zsh …/scratchpad/<x>/run.zsh`,
`env FILES=… zsh …`), so neither `cmd+dir` nor `cmd` had 3 runs, and `kind+project` held every kind
of test in the repository (1G to 22G), which `consistent` refuses as spread (its 90th percentile over
3 times its 10th); `choose` then found nothing and `reservationFor` gave 0.

- **A running job is charged the more of its reservation and the PEAK it has reached in this run**
  (`holding(reserved, peak)`), not its last measurement. Memory a job has used once it is likely to
  use again before it ends: a test suite's big file, a link, a second compile. The peak survives
  `marshal restart` (state.json's `peak_rss`), so a restarted daemon charges what the old one did.
  `mem_held` in `status --json` is this figure. **Review with the user**: a long job whose one early
  spike never recurs holds that much until it ends. Weighed: the current footprint (the bug); a
  decaying peak (the most of the last few minutes), which frees room sooner but brings back exactly
  the trough-then-peak overlap the incident was, at whatever the decay is.
- **A job with no trusted history reserves something, never 0** (`unlearnedMemory`), in this
  order: given memory (`--mem`, 0 among them, still opts out); the learned peak of the first trusted
  key, as before; else **the most of the last 10 peaks of every key of its chain, trusted or not**
  (`resv_from` `max`), rounded up to a mebibyte; else, with nothing seen at all, **its class's share
  of the memory budget** (`default`): a quarter for a gate, train, release or landing job, a sixth for
  a test, a ninth for a build (the divisors units already use, `classDivisor`), and 1G for anything
  else. Either is held to the budget, so it still starts once nothing else holds memory and runs
  alone. Why the untrusted most first: the keys were refused for having too few runs or runs that
  spread, not for being wrong; the work has been seen to reach that much, and, as the mem-admission
  entry argues, running short costs every job on the machine while reserving too much only delays a
  start. `kind+project` holds every run of the kind in the project, so the most is at least its most.
  Why a class share after it rather than 0 or one fixed size: it matches how units treat unknown
  work, and scales with the machine. **Review with the user**: on this machine (56G budget) an
  unlearned sysl `test` job of a repository whose tests reached 22G reserves 22G, so at most two such
  jobs run together until their scripts are learned; and a fresh `test` with no history reserves
  9.3G. Weighed: the class default alone (ignores that a 22G suite was seen), the untrusted most of
  `kind+project` only (misses a command's own one or two runs where the project key is empty), a
  config option per kind (one more knob nobody sets).
- **A job queued under an image before this rule, with `resv_from` `none`, reserves again** when
  the new image restores it; a running one keeps what it started with (peak charging covers it).
- **The memory-pressure guard** (pressure.avin). Every tick (3 s) the daemon reads
  `kern.memorystatus_vm_pressure_level` and `vm.swapusage` through `sysctlbyname` (as nofile.avin
  already does; no avin gap). While the kernel's level is `warn` or `critical`, or the swap in use
  has grown by 512M or more within the last minute, no new job starts in any lane, whatever the
  accounting says, exactly as the disk guard holds the queue: queued jobs show `queued (memory
  pressure: warn)` in `ls` (`mem pressure` in `top`'s STATE, and a red `mem pressure (warn): nothing
  starts` in its header), `why` `memory-pressure` with `pressure` in `status --json`, and `status`
  adds `; memory pressure (warn): nothing new starts`. `status --json` always has `mem_pressure`
  (`normal`, `warn`, `critical`, `unknown`), `swap_growth`, `mem_pressure_holds` and, where read,
  `swap_used`, with `mem_pressure_cause` while it holds. The daemon's log says when it starts holding
  and when it eases. A reading that cannot be made never holds (as the disk guard). Tests name a file
  holding the reading (`$MARSHAL_TEST_PRESSURE`); the e2e homes always do, so the real machine's
  pressure never reaches a test daemon. **Review with the user**: the swap threshold (512M a minute)
  and holding on `warn` rather than only `critical`. Why growth and not the swap's size: macOS keeps
  swap used long after the pressure has gone (this machine stood at 4.3G used and level `normal`
  while this was written), so a size threshold would hold for hours after a spike. Weighed: holding
  only at `critical` (the kernel is already killing and compressing hard by then), and
  `kern.memorystatus_level` (the free percentage, which moves with the file cache and says little).
- **The guard holds even with nothing of marshal's running.** It covers memory used outside marshal
  (a VM, an IDE, the sessions), which marshal cannot free; a job started into that pressure swaps.
  This is not a deadlock: the queue moves when the machine has room, as under a low disk. A lone job
  bigger than the budget still starts alone once the guard is clear, as before.
- **Critical pressure does not pause a running job.** Weighed: pausing the most recently started job
  (SIGSTOP). A paused job keeps every page it holds (as the pause entry says), so pausing frees
  nothing marshal can count; the kernel can already compress or swap out a stopped process's pages
  as readily as a running one's; and a paused job's deadline and quiet clocks, its sessions' waits and
  its partial work all suffer. Holding new starts is what marshal can do that the kernel cannot.
  **Review with the user**: whether, on critical, the user would rather have the newest job paused
  (or killed and requeued) than ride it out.

## `marshal amend <id>`: a job's settings changed in place (branch `amend`)

**The design is the user's (agreed 2026-11-18); the details below were settled by the agent that
built it, by the design's direction.** Fixing a job's settings used to mean kill and resubmit,
which lost its queue place or, running, its work: bench job 4991 (2026-11-16) was submitted without
`--deadline` and stopped at 26 minutes by its learned deadline when it needed about 90.

- **What may change.** Not started (queued, held, waiting for others, waiting to retry): `--deadline`,
  `--units`, `--mem`, `--label`, `--retries`, `--quiet-timeout`, `--after`/`--after-ok`/`--after-any`
  (not `--after` on a job waiting to retry, whose jobs have ended). Running: `--deadline`, `--label`,
  `--retries`, `--quiet-timeout`; `--units`/`--mem`/`--after` are refused, exit 2, saying it was
  admitted on them. Never: command, directory, environment, and the lane (`--landing`,
  `--exclusive`, `--quick`, `--urgent`, refused at the command line, exit 2, pointing to kill and
  resubmit or `priority --urgent`). Also refused as "not amended": `--kind`, `--owner`,
  `--external`, `--quiet-load`, `--units-exact`, `--retry-delay`, since they change what the job is
  or how it is weighed and run. **Review with the user:** whether `--retry-delay` should be
  amendable (harmless, left out because the brief did not list it).
- **Checked as submit checks.** The amended spec goes through the same sizing (`--units` is a
  ceiling, units learned may lower it, with the same stderr hint), `neverFits`, `externalRefusal`
  and `quickRefusal` (a quick job's deadline stays within 2m). `--units` on an exclusive job is
  refused rather than ignored as `submit` ignores it, so an amend never reports a change that is not
  made.
- **Deadline arithmetic.** `t` is measured from the job's start, pauses left out (the clock
  `ran` keeps); `+t` adds to the deadline the job has, queued or running. A running job's deadline is
  re-armed at once; a paused one's waits for `resume`, as a pause already does.
- **A deadline already passed is refused**, exit 2, naming how long the job has run and pointing to
  `+t` and `kill`. Weighed: allowing it, stopping the job at once as a timeout (then retried if it
  has retries). Refused because amend exists to keep work, and the likely cause is a slip
  (`--deadline 30` meant as `+30`); `kill` stops a job on purpose. **Review with the user.**
- **A quiet timeout amended on a running job counts from the amend**, as `resume` and `restart`
  start it again. Weighed: keeping the silence already seen (a shortened timeout could then stop the
  job at once, the same loss as above).
- **The queue place.** Amending touches neither `arrived`, `priority` nor `urgentAt`. A queued job
  given a new `--after` leaves the queue to wait and, once its jobs have ended, rejoins it where it
  was (`keepsPlace`, saved across `restart`), logging `ready` as any waiting job does; a held job
  stays held. A cycle (a new wait that comes back to the job through jobs that wait), an unknown id
  and the job itself are refused; only waiting jobs can close a cycle, so the walk follows them.
- **Learning.** A run whose deadline was amended (`deadline_from` = `amended`, FROM `amend`) teaches
  no deadline: its duration is not learned (`durations`, a kind's `histories`, memory.json), a
  timeout of it records no overrun, and the log's recovery and `stats` skip it the same way. Its
  memory peak and cores are still learned when the run was clean (`cleanRun`): the deadline says
  nothing about what the work uses. An amend that leaves the deadline alone changes no learning.
  Weighed: teaching nothing from an amended run (loses good memory and units data for no reason).
  **Review with the user:** whether an amended run's real duration should teach after all; it is
  as true a measure as any run's, and was excluded because the design asked.
- **Bookkeeping.** `amended` event with `changes` (`{"<setting>":{"from","to"}}`) and the amended
  `spec`; `rerun` submits the last `amended` spec (from the log too). `status --json` and every job
  event carry `"amended":true` and `retries` (left out at false and 0); `history` shows `ok
  (amended)` and its JSON `"amended":true`. `amended` is an event filter of `events` and `wait
  --until`. Restart state saves `amended` and `keeps_place`.
- **Who.** Anyone who may `kill` may amend: the daemon asks nothing more, as for `kill`.
- **Exit 1 for an ended job.** The daemon answers `{"ok":false,...,"ended":true}` (reply `Over`), so
  the command line can tell it from the refusals that exit 2; an older command line reads it as a
  refusal. Every other refusal (bad value, unknown job, running-job limits) exits 2 as `submit`'s do.

## `marshal kill --owner/--label/--all`: many jobs stopped in one step, scoped (branch `kill-many`)

**The design is the user's (agreed 2026-11-18); the details below were settled by the agent that
built it, by the design's direction.** A session cleaning up after its agents (sysl, with 20 agents'
jobs) had to kill them one at a time, and a bare "kill everything" would destroy other sessions'
work, so the selectors say whose jobs, and landing jobs are left alone unless asked for.

- **Selectors.** `--owner <name>` (the OWNER column, exactly), `--label <text>` (the label contains
  it), both together (AND), `--queued` or `--running` to narrow (neither: both; `queued` is queued,
  held, waiting for others and waiting to retry, `running` includes a paused job), and `--all`.
  `--all` takes no `--owner` or `--label`, and nothing but `--all`, `--owner` or `--label` selects
  (`kill --queued` alone is refused, exit 2). Output is a line a job (`6512 killed  label`,
  `6520 cancelled  label`) and a count; no match prints `marshal: no jobs match` and exits 1.
- **Label matching ignores case**, as the design says: each character of the label and of the text is
  mapped to its lower case, one for one, before the contains test (`--label train` stops `Train 2`
  and `bench the TRAIN`). `history --label` and `events` `label=` still match case as written, so
  the two differ. **Review with the user:** whether `history --label` and `events label=` should
  ignore case too.
- **`--all` asks on a terminal.** It lists the jobs (an exclusive job first, marked `exclusive`) and
  asks `[y/N]`; only `y` or `yes` goes on. Without a terminal on standard input and output it is
  refused (exit 2) unless `--yes` is given; `--yes` is also accepted, and not needed, on the scoped
  forms. The listing is the daemon's own dry run (`dry_run`), so it is the selection the daemon
  would make; a job that starts between the listing and the answer is still killed by the `--all`
  that follows, as the question was about every job. Weighed: asking on every selector (the scoped
  forms are what a session runs unattended, so they must not ask).
- **Landing jobs are skipped unless `--include-landing`**, and how many were skipped is printed (in
  the count line, or after `no jobs match`). An exclusive job is not skipped. **Review with the
  user:** whether `--all --yes` from a script should also need `--include-landing` to stop a train
  mid-landing (it does, as designed).
- **Atomic selection.** One `kill_many` request: the daemon makes the whole selection, and stops the
  jobs, in one step of its single request loop, so a job starting while the command runs is
  classified once, as it was then. Weighed: the command line listing jobs and sending one `kill`
  each (a job can start between the two, and be missed or be cancelled instead of killed).
- **Order, and dependants.** The jobs that have not started go first, newest first, then the running
  ones. A selected job waiting for another selected one is therefore killed itself (event `killed`,
  line `cancelled`) rather than cancelled for the other's failure; one not selected is cancelled
  as a single `kill` cancels its dependants (`dep N failed`, exit 126). Each job gets its usual
  `killed` event, its process group stopped as `kill` stops it (a paused job is continued first).
- **A job already being stopped** is named again and not stopped twice, as `kill <id>` answers it;
  a job that has ended is never named.
- **`kill <id> <id>…` is not added.** The selectors cover cleaning up; an id list would need its own
  answer for an id that is unknown or ended, which `kill <id>` gives as an error and a list would
  have to report per id. An id beside a selector is refused (exit 2).
- **Wire.** Request `kill_many` (`owner`, `label`, `queued`, `running`, `all`, `include_landing`,
  `dry_run`; a selector that selects nothing, or `all` with `owner` or `label`, is refused by the
  daemon as by the command line), reply `{"ok":true,"stopped":[{"id","how","label","landing",
  "exclusive"}...],"skipped_landing":N}`. An older daemon answers `no such request`, which the
  command line shows as it shows any refusal.

## The urgent band goes ahead of a drain; `status <id>` answers for any job (branch `urgent-drain`)

2026-11-19. Reported by the sysl session on 0.3.28: an `--urgent` job waited `queued (draining for
N)` behind an ordinary job N that had begun draining before it was submitted (6743 behind 6650 and
6652, 6760 behind 6655), until the ordinary ones were held by hand. And `marshal status <id>`
errored (`status takes --json or nothing`), while `ls -c` drops ended jobs after the last 10, so a
script polling for a job's exit never saw it.

- **Cause of the first.** The scheduler (`sched.avin`) never knew a job was urgent: the daemon
  ordered the band first, but the bound on waiting put the first job past `drain_after` ahead of
  every development job, the band included, as the `no-starve` entry above decided ("urgent ones
  included"). **This entry reverses that clause**, on the director's brief from the sysl report.
- **The urgent band goes ahead of the drain.** `Waiting` carries `urgent` (the daemon's
  `urgentAt > 0`). Once a job has waited past the bound, the jobs that go first are the band's
  development jobs in queue order, then that job (`drainOrder`); the first of them that does not
  fit is the one the machine drains for. So an urgent job that fits starts at once; one that does
  not takes the drain over (`queued (draining)`), the job past the bound waiting `draining for` it
  with the other jobs not in the band, keeping its place among them; two urgent jobs drain first
  come, first served; and when the urgent job starts, the drain is the job past the bound's again
  in the same look. Backfill ahead of an urgent drain works as for any drain. The drain's start
  (`began`, which decides how running jobs past their estimate are counted) stays when the job past
  the bound passed it. Alternatives: urgent jobs that fit start but one that does not waits behind
  the ordinary drain (still leaves the reported 2-unit urgent job stuck); moving the urgent job to
  the front only after it too has waited the bound (the report is exactly that wait).
- **A job started ahead of the drainer in the same look is counted by the drain.** Before, only
  take-slot waiters could start ahead of the drained job, and the jobs started in the main pass were
  not in the drain's reckoning (`sure`); with urgent jobs ahead of it they are, so the drained job's
  expected start is known the same look rather than the next.
- **Unchanged:** a landing job keeps its lane, and its own memory drain holds the urgent band
  (`behind N`); a running exclusive job holds an urgent one; an urgent job, queued ahead of a waiting
  exclusive one, is decided before it; an urgent quick job stays in the quick lane and takes no drain
  over; before the bound nothing drains for an urgent job (it is the head of the queue as before).
- **Review with the user:** the starvation `no-starve` fixed can come back through the band: a
  steady stream of urgent jobs keeps a big ordinary job waiting past `drain_after` for as long as it
  lasts. The bound still holds among the jobs not urgent, and `--urgent` is meant for a release's
  critical path, so the stream is bounded by how it is used. Alternative if that proves wrong: a
  second, longer bound past which even the band waits for the starved job.
- **`status <id> [--json]`.** It did not exist: `status` took `--json` or nothing. Now `status <id>`
  asks the daemon (`{"op":"job","id":N}`, reply `{"ok":true,"found":{job…,"waits"…}}`) for the job
  as it is: one it holds, running, queued (with why it waits), waiting or ended; else one an earlier
  daemon ran or `clean` forgot, from its ending in the event log (as `wait` already did). It prints
  `marshal: job 12 is queued (draining for 7); log …`, or for an ended job the line `wait` prints,
  and exits 0 for any job known, whatever its outcome (2 for an id no job has had); `--json` (before
  or after the id) is the job as `status --json` lists it, with `exit` (null until ended) and `why`
  while queued. Alternatives: exiting with the job's own status (that is `wait`'s, and a script
  could not tell "failed" from "unknown"); keeping more ended jobs in `ls` (still drops some).
  **Review with the user:** whether `status <id>` should say anything for a job whose events
  retention removed (it says `job N has no ending in the log`, exit 2).
- **`wait <id>` on an ended job** already answered at once, from memory or the log; tests now cover
  it after `ls` lets the job go, after `clean`, after a restart and from a new daemon.

## 0.4.0: `--low`, honest backfill and reservations, a queue that says why, readable colours (branch `marshal-040`)

2026-11-19. Each item was observed live on 2026-11-19 and is **settled by the user 2026-11-19**;
the sub-choices under them are **settled on the user's delegation 2026-11-19**.

### `--low` (low.avin)

**Settled by the user 2026-11-19.** A low job queues behind every normal and urgent job whatever it
arrived, starts only when it fits now and delays no waiting job not low, never drains, nothing waits
on its behalf, runs at nice 19, is marked `~` in KIND and `"low": true`, is refused with `--urgent`,
`--landing`, `--exclusive`, and becomes normal after `low_promote_after` (4h). Sub-choices:

- **"Delays no waiting job" is: it ends, by `drainMs`, before the blocked head or the draining job
  can start**, or it fits while no job not low waits at all. Low jobs are decided last, after every
  take-slot ticket too, so every job not low has been decided first; the head's or drain's expected
  start bounds every job behind it, since those start no earlier. Alternative: protect every waiting
  job individually (each one's own expected start; more reckoning for the same answer in practice).
- **No spare-room rule for a low job.** A job not low may backfill a drain when it takes only what
  the drained job leaves spare at its start, whatever its length; a low job may not, since a waiting
  job not low might take that room next. **Review with the user.**
- **`--quick` is refused with `--low`** as well as the three the brief named: the quick lane starts
  a job at once outside the budget, the opposite of waiting for spare room.
- **A low job that cannot start waits `low` (`low: no spare room`)**, never `behind` or `no units`:
  it is never the head, so no other job waits behind it, and it keeps no take-slot ticket.
- **Promotion counts from when the job last queued** (`arrived`, as `drain_after` does), is checked
  on the daemon's 3-second tick, logs a line in the job's log (kept when it starts) and a `promoted`
  event (a `wait --until promoted` filter), and puts the job in the queue by its priority and
  arrival, so a promoted job that has waited past `drain_after` may drain at once. That is the bound
  doing its job: 4 hours of waiting. **Review with the user:** whether a promoted job should restart
  `drain_after` instead.
- **`priority <id> --low`** moves a queued development job into the band (and out of the urgent
  band); a number or `--urgent` takes it out. A landing, exclusive or quick job is refused. `amend
  --low` is refused, pointing at `priority`. The band is kept across `restart` (`low` in state.json,
  the spec's when absent) and across retries.

### Backfill trusts only learned durations

**Settled by the user 2026-11-19.** The daemon's `drainMs` is a job's expected duration only when it
was learned from the job's own work: `cmd+dir`, `cmd`, or `norm+project` (`trustedDuration`); a
duration from `kind+project`, `kind` or a guess counts as the job's deadline. Every overtaking
counts a job by `drainMs`: ahead of a drain (as before) and now ahead of a blocked head before any
drain, which counted the raw estimate. Sub-choice: `norm+project` is trusted, since it is the same
script made alike (a train's or a release gate's numbered siblings), the work itself; `kind+project`
is not, since a kind in a project spans work of every length (`udr-test`, a bisect). **Review with
the user:** `norm+project`.

### A running job past its estimate counts by a realistic end, for every drain

**Settled by the user 2026-11-19; revises `backfill-live`.** A job already running when the drain
began is expected to end at max(end of its estimate, now + elapsed / 2), held to its deadline (a
deadline already passed counts as now). Why half the elapsed time: a job's remaining time is
unknown once its estimate is past, and a run that has gone on for `t` is about as likely to need
`t/2` more as to end at once (the median remaining life of work whose length is spread), so it
neither promises the drained job "now" (the bug `backfill-live` fixed) nor a whole deadline (this
bug: `im-targeted3` made an urgent job wait 23 minutes for a backfilled job). For all drains, not
only urgent ones: an ordinary drain was just as wrongly reckoned, and one rule is easier to read.
A job started since the drain began keeps "past its estimate is now", so overruns still never
compound. The same max applies to a job not yet past its estimate, so one near its estimate's end
is not expected to end the very moment it reaches it. Alternatives: the deadline (the old rule);
twice the estimate (no basis once the estimate is wrong); a quantile of the key's runs (most
drained-on jobs have few runs).

### `--mem` is a ceiling once the command's peak is learned

**Settled by the user 2026-11-19.** A given `--mem` reserves the fewer of it and the command's own
learned peak plus a margin, once `cmd+dir` or `cmd` has `learn_min_runs` clean peaks; `--mem-exact`
keeps it; RESV shows `20G→~7.5G`, FROM the key, `resv_from` the key, and `submit` says it on stderr.
Sub-choices: **the margin is a quarter of the peak, at least 1 GiB**, rounded up to a mebibyte (the
peak is already the most of the last 3 clean runs; a run that needs more is charged what it holds,
and the memory-pressure guard is unchanged). **Only the command's own keys**, as for `--units`,
never a project key. **An external job keeps its `--mem`**: its tree is not where its work runs.
**Review with the user:** the margin.

### A waiting job says what it waits for

**Settled by the user 2026-11-19.** `ls` and `status <id>` say a queued job's reason in full, from
the scheduler's own reckoning (`Need`): `queued (needs 3 units, 1 free; waits for 7263, ~16:30)`,
`queued (draining: needs 30G, 24G free; waits for 7263, ~16:30)`, `queued (behind 7278)`, `queued
(low: no spare room)`; `status --json` and `status <id> --json` give it as `wait_text` beside the
word `why`. Sub-choices: the job waited for is the running job whose expected end lets it fit (0,
and not said, for take-slot's runs); the time is the local clock, `~now` for an end already due; a
draining job's is reckoned as the drain counts jobs. `ls --compact` keeps the short words, so its
line still fits the terminal; `top`'s table too, its log header saying it in full. A landing job's
drain and the quick lane say their words alone (no `Need` is reckoned for them), and so does
`polite budget`. Alternative: new `Why` constructors carrying the numbers (every reader of the
protocol word would change).

### A default label from the command

**Settled by the user 2026-11-19.** A job without `--label` is shown with one derived from its
command, `label_from: "cmd"`. Sub-choices: it is derived when shown, never stored in the spec, so
`rerun` and `amend --label` behave as before and an older event log reads the same; the derivation
passes over wrappers and settings as learning does, and a shell's `-c` is its first real step;
**`kill --label` matches only given labels**, so a derived `sysl test` never kills another session's
run (`history --label` and `events label=` do match derived ones). **Review with the user:** the
`kill` exception.

### The log header says the job's state (item 7)

**Settled by the user 2026-11-19.** `top`'s log pane header gains a `state` row: `fullState`, the
state with the reason in full and then the job's band and lane in words (`; urgent`, `; low`,
`; landing`), and the kind row shows the kind with its marks. It follows the snapshot, so it is
live. `marshal tail` gets no header: it prints the log's own lines, works without the daemon and is
read by scripts; the log's first line is already the job's header, and `status <id>` gives the
state. **Review with the user:** a header for `tail -f` on a terminal only.

### A job not running yet shows how long it has waited (item 9)

**Settled by the user 2026-11-19.** ELAPSED of a queued, held, waiting (`--after`) or retrying job is
its wait, marked with a leading `w` (`w12m03s` in `ls`, `w12:03` in `top`, counting on between
snapshots); `status <id>` and top's log header add `, waited 12m03s` after the state and reason.
Sub-choices: **the `w` prefix** rather than dim or italic text in `top` (dim fails the contrast bar
of item 8, italic is not drawn by every terminal, and a prefix reads the same in `ls`, a pipe and
`top`). **The wait counts from when the job last began to wait** (`waitSince`: its submission, or
the end of the attempt a retry follows), kept across `restart` (`wait_since` in state.json); a
waiting job's wait includes the time it waited for the jobs it runs after, which is time the user
waited. `queued_ms` in `--json` is that wait. **`, waited …` trails the reason** rather than standing
between the state and it (`queued (behind 3), waited 12m03s`), so `queued (<reason>)` stays one
phrase that scripts and the docs match. A settling job keeps its wait for the load. **Review with
the user:** the trailing form.

### Readable colours in `top` (item 8)

**Settled by the user 2026-11-19.** The kill prompt was the theme's black (rendered dim grey) on the
theme's red. Now: the prompt and an overdue row are bold white on marshal's own `#a00000` (about
8:1; 7.4:1 at the 256-colour `#af0000`), the bottom line's keys black on `#00afaf` (about 7.8:1), and
every grey (bright black) value — the log header's values, `-` cells, cancelled jobs, hints — is the
terminal's own foreground. Colours given as RGB set both foreground and background, so they read
alike on a dark and a light theme; the 4.5:1 bar is checked by a test. An overdue row takes the
alert's foreground too, since a cell's own colour may not read on red. The prompt cuts each long path
in the command to `…/` and its last two parts, and the line to the terminal's width. Kept: the
selected row's reverse video (the theme's own pair, swapped), the meters' coloured bars (blocks,
not text), and the coloured state words (green, yellow, red, from the theme's palette, which a
theme sets for its own background). **Review with the user:** yellow state text on light themes
whose yellow is pale; a fixed RGB yellow cannot reach 4.5:1 on both black and white by much.

## 0.4.1: hold by filter, and release a group (branch `marshal-041`)

2026-11-20. The queue was stuck: normal jobs waited behind a draining exclusive job (a held
benchmark, 7753), the user held it by hand, and a batch started at once. Holding the exclusive jobs
is now one command, and putting them back another. The items are **settled by the user
2026-11-20**; the sub-choices under them are **settled on the user's delegation 2026-11-20**.

### `hold` takes filters (holdmany.avin)

**Settled by the user 2026-11-20.** `marshal hold --exclusive | --draining | --kind <k> | --label
<glob>`, combined as an AND, holds in one step every job not started (queued, waiting for others,
waiting to retry) that matches, prints the ids it held, and says so when none matches (exit 0).
Running jobs are never touched. Sub-choices:

- **`--exclusive` does not cover the jobs waiting `--after` a held exclusive job.** They cannot start
  before it ends anyway, so holding them adds nothing, and releasing the group would have to know to
  let them go too. A waiting exclusive job is itself held (holding applies to waiting jobs, as by
  id). Alternative: holding the chain (a release of the exclusive job would leave its dependents
  held, or the group would grow jobs the filter never named). **Review with the user.**
- **`--draining` is what the queue waits behind now**: the job whose own reason is `draining` (the
  job past `drain_after` or the urgent job that took the drain over, or a landing job draining for
  memory), and an exclusive job or one that runs alone that the queue waits behind (`emptying`,
  `load`, `polite: runs alone`). Read once, from the same reckoning `ls` shows, before any job is
  held. Never the jobs that wait behind it (`draining for N`, `exclusive N`). With nothing draining
  it says `the queue drains for no job now: nothing held` and exits 0.
- **Landing jobs are skipped unless `--include-landing`, and counted**, as `kill`'s selectors do; so
  `--draining` alone never holds a landing train. `--exclusive` with `--include-landing` is refused
  (an exclusive job is never a landing job). Urgent and low jobs are held like any other: the filter
  says which.
- **`--label` is a glob over the whole given label** (`*`, `?`), case ignored as `kill --label`'s
  text is; a derived label never matches, as for `kill`. Why a glob rather than `kill`'s "contains":
  the brief asked for one, and a glob says both (`*bench*`) and an exact name. **Review with the
  user:** two label matchers in one CLI.
- **A job already held is left as it is**, in its group; it is not moved to the new group.
- **Permission is unchanged: whoever can reach the daemon's socket may hold any job by id today, so
  a filter may name any job too.** The socket is the user's own and only the user may write to it.
  No per-owner check was added: a filtered hold that skipped another session's jobs would leave the
  queue stuck, which is what it is for.
- **Bad command lines exit 2 before the daemon is asked**: an id beside filters, an option given
  twice, a missing value, an empty `--kind` or `--label`, an unknown option, `--group` on a hold with
  no filter.

### Groups

**Settled by the user 2026-11-20.** A filtered hold records a group; `release --group <name>`
releases exactly what that group still holds; `release` with filters releases by filter; `ls` and
`status` show a held job's group, and `status --json` has `held_group`. Sub-choices:

- **A group is a mark on each held job (`held_group`), not a list of its own.** "Minus jobs since
  released or removed" then needs no bookkeeping: a job released by id or ended leaves it. Saved in
  state.json, so a restart keeps it.
- **The default name is the filters joined by `+` and the daemon's next group number**:
  `exclusive-1`, `draining+kind=bench-2`, `label=sysl*-3`; the number counts only default names, and
  survives a restart (`next_group`). `--group <name>` names it: one word of at most 80 characters.
  A name that still holds jobs is refused for another hold (it would merge two holds into one
  release). The hold prints the release command to paste, the name single-quoted, since a glob's
  `*` would otherwise meet zsh's `NOMATCH`.
- **`release --group` of a group that holds no job exits 1** (`no held jobs in group`): a script
  learns its view was wrong, as `release <id>` of a job not held is refused. Release by filters that
  match nothing exits 0, as hold's does. `--group` with filters releases that group's jobs that
  match.
- **`marshal groups`, a command of its own, rather than `ls --held`.** `ls` takes only `--compact`
  today and its rows already show the group; a list of groups is a different shape (one line a group:
  name, count, ids). It is computed by the command line from `ls`'s own jobs, so it needs no new
  request.
- **The `held` event carries `held_group`**; the `released` event, written once the job is let go,
  does not.

### Fairness

**Settled by the user 2026-11-20.** A held job keeps its submit time and its arrival, so on release it
returns to its queue position; the time held is not counted as waiting. Sub-choices:

- **The wait is split into held and waiting.** While a job is held its ELAPSED shows `h` and the
  time held (`h5m00s` in `ls`, `h5:00` in `top`), and its `w` wait stops counting; released, `w`
  resumes, leaving the hold out. `queued_ms` leaves the hold out, `held_ms` gives it, and `status
  <id>` says `, waited 12s, held 5m00s`. Why: "held for 5 minutes" is what someone looking at a held
  job wants to see, and a `w` that kept counting would read as the job being starved. Alternative:
  `w` going on counting (simplest, but it puts held time into the wait the user is shown and the
  bound reads). **Review with the user.**
- **The drain bound (`drain_after`) and low promotion leave the time held out too**, counting from
  `arrived` plus the time held since: a benchmark held for an hour does not drain the machine the
  moment it is released. Held time before the job last joined the queue (while it waited `--after`)
  is not subtracted from a wait that only began at `arrived`.
- **A retry starts the held clock again**, as it starts the wait again.
- **A hold saved by an older daemon** (no `held_at`) counts as held from the restart.

## 0.4.2: ETAs that say when they are late or guessed (branch `eta-accuracy`)

2026-11-20. The user asked whether ETA accuracy could be improved. Three faults: a job past its
expected duration showed `<1m` for ever (a sysl gate expected at 52 minutes, at 56 showing `<1m`), and
every queued start behind it `in <1m`; a brand-new command took its kind's median in its project as
its own and showed a confident ETA (a 30-run loop of kill tests: 41s expected, about 40 minutes
real); and the deadline every job carries was never read as a signal. **Settled on the user's
delegation 2026-11-20**, by the numbers below.

### The study

Every job in the machine's event log (`~/.marshal/events.jsonl`, jobs 1 to 8070) was replayed in
order, each estimated from the runs before it alone, by the chain of keys and rules marshal uses
(the command signature approximated: settings and wrappers skipped, the program and two named
words, a script by its path). 7,776 jobs ran to an end (finished, timed out, quiet; killed and
amended ones left out); 6,061 had a learned duration; 1,775 ran 5 minutes or more, where an ETA
matters, 893 of those past their expectation. Errors are |reckoned - real| / real run time.

At submission, the ETA shown today (own keys and `kind+project`): median 0.36, p90 8.33, 15% of jobs
taking more than twice it, 48% over it (n=6,061); 5 minutes or more: 0.29 / 0.93 / 25% / 70%.

**Time left once past the expectation** (5 minutes or more; median and p90 of the error, then in
minutes):

| rule | error | minutes |
|---|---|---|
| today: count down to `<1m` and stay | 0.20 / 0.67 | 2 / 10 |
| **median of the key's runs longer than elapsed, else elapsed × 1.5; deadline cap** | **0.16 / 0.50** | **1 / 8** |
| the same, its factor learned (came to 1.54) | 0.15 / 0.54 | 1 / 8 |
| elapsed × 1.5, deadline cap | 0.33 / 0.50 | 3 / 10 |
| elapsed × 1.25, deadline cap | 0.17 / 0.58 | 2 / 8 |
| to the deadline | 3.56 / 8.41 | 37 / 108 |
| halfway to the deadline | 1.64 / 4.10 | 17 / 53 |

Across the whole run (sampled at 0, 25, 50, 75 and 90% of it; 5 minutes or more): today 0.20 / 0.75,
chosen 0.17 / 0.66. Over every job, short ones included, the chosen rule's p90 is worse (0.25 / 1.09
against 0.17 / 0.64 past the expectation) but the error in minutes is the same (0 / 4): a job of
seconds shows `<1m` either way.

**Queued starts** (780 jobs that waited a minute or more and started within 5 s of one job's end,
taken as their blocker; their start reckoned as its end, at submission and halfway through the wait,
1,428 samples, each blocker's runs taken only up to its start): today 0.58 / 1.12, chosen 0.42 / 1.88.
The chosen rule's worse p90 is the metric, not the reckoning. On the 1,094 samples whose blocker was
still on time the two rules are the same (0.36 / 1.59). On the 334 whose blocker was late, today
shows `in <1m` every time, which scores exactly 1.00 however long the wait (median and p90 1.00,
real wait more than twice the shown one 100%); |err|/real cannot go past 1 for a reckoning of 0, so
the never-right `<1m` caps the tail while any reckoning above 0 can exceed it (chosen 0.57 / 3.04).
Every other measure of the same samples favours the chosen rule: minutes off 2.7 / 10.1 against
1.9 / 8.3 (all samples 1.6 / 7.9 against 1.5 / 7.4), |log(shown/real)| 5.08 / 6.41 against
0.66 / 1.89 (all samples 0.64 / 5.27 against 0.45 / 1.64), `in <1m` shown 36% of all samples against
16%, real wait more than twice the shown 37% against 19%. Kept as chosen.

**A command with no runs of its own** (its duration from its kind in its project, or none; with a
deadline; n=2,556, 700 of 5 minutes or more). Shown is the share given an ETA:

| rule | shown | error | > 2× | over | 5 min+: error, > 2× |
|---|---|---|---|---|---|
| today: the kind's median in the project | 33% | 0.83 | 27% | 46% | 0.51, 46% |
| **larger of that and deadline × the kind's median deadline share in the project** | 33% | 0.84 | **16%** | **34%** | **0.37, 33%** |
| the same with the project's share, or the owner's | 33% | 0.81, 0.87 | 16%, 15% | 33% | 0.37, 0.47 |
| geometric mean of the kind's median and deadline × share | 33% | 0.77 | 24% | 44% | 0.42, 43% |
| deadline × project share alone | 86% | 0.74 | 24% | 46% | 0.49, 45% |
| max(kind's median, deadline / 4) | 33% | 6.00 | 3% | 9% | 0.61, 9% |
| no ETA | 0% | | | | |

### What was chosen (eta.avin)

- **A job past its expected duration is late** (`timeLeft`): its time left is the median of its
  key's runs that went on longer than it has run, less what it has run; where none did, half what
  it has run (× 1.5 in all; the learned factor came to 1.54 and added nothing, so it is fixed). Never
  more than its deadline leaves, which stops it. Shown `+~4m`. Running jobs' ends feed queued starts
  as before, so a queue behind a late job is no longer `in <1m`.
- **A command with no runs of its own is a guess** (`etaBasis`): from `kind+project`, the larger of
  that median and its deadline times the median of the last 20 deadline shares (thousandths of its
  deadline a run that exited 0 took) of its kind in its project, once there are `learn_min_runs`;
  never past its deadline. Shown with `?` (`~6m?`, `+~4m?` late). It cuts the long jobs taking more
  than twice their ETA from 46% to 33%, still a third, so it stays marked. From a kind alone or nothing,
  no ETA, as before. Shares are learned live and recovered from the event log at start, as overruns
  are; `memory.json` is unchanged.
- **The scheduler is untouched**: `expected_ms`, backfill and drains read what they read before. A
  queued job's own run in the start reckoning is its ETA basis (so a `kind+project` job counts by its
  guess), capped by its deadline.
- **The daemon reckons the time left** and sends it (`eta_ms`, `eta_late`, `eta_guess`), since the
  key's runs live in the daemon; `ls` and `top` show it. A reply without it (an older daemon) is
  reckoned from `expected_ms` and `duration_from` alone.

Alternatives: elapsed × a factor alone (simpler, no runs needed; worse median past the expectation,
0.33 or 0.17 against 0.16, and worse starts); the deadline as the end (honest as a bound, but 37
minutes out at the median); no ETA for a new command (honest, but loses a third of the ETAs shown,
and the guess, marked, is closer). Not done: marking a queued start `?` when an end it waits on is
a guess, and giving a start behind a running job with no ETA its deadline as a bound.

**Review with the user:** the display: `+~4m` for late (the time left, `+` marking it is past its
expected end) and `?` for a guess; alternatives were `late`, `+4m?`, or colour alone in `top`.

### A draining job always says what it waits for

Asked by the director 2026-11-20: a queued job showed bare `draining` while the job it waited on was
past its expected end. A landing job draining the machine was given no need, so its reason was the
bare word, and `top`'s and `ls --compact`'s short words never named a job. Now a draining landing
job's need is reckoned as a development drain's is (memory, and units only when polite, against the
running jobs' drain ends; a late job is expected now, `~now`); a draining job's reason in full always
ends with what it waits for (`waits for 7263, ~now`, `waits for take-slot`, or `no running job's end
frees enough`), even when it is short of nothing now; and the daemon sends the job it waits on
(`waits_on`), which the short words show as `draining on 7263`. Alternative: carrying the id in the
`Draining` reason itself (a wire change to `why` every client reads). **Review with the user:** the
short words `draining on <id>`.

## 0.4.2: reserving marshal for one owner (branch `owner-reserve`)

2026-11-20. For sysl's 0.12.0 release the machine had to be kept for the release's jobs: 14 jobs were
held one by one, and jobs submitted after the holds slipped past them. The user asked for "a mode
where only jobs from a given owner will run. That way submitted jobs don't need a hold and other
sessions can continue submitting." The surface below was agreed with the user; the sub-choices are
**settled on the user's delegation 2026-11-20**.

`marshal reserve --owner <name> --for <t>` and `marshal unreserve`. While a reservation stands, only
the owner's jobs and quick jobs are admitted; every other queued job keeps its place and waits
`reserved for <name>` (`why`/`waits` `reserved`, `reserved_for` in JSON). `status`, `status --json`
(`reserve: {owner, until, left_ms}`), `ls` (a first line) and `top`'s header say
`reserved for rel0120 (2h left)`. The owner's jobs are admitted against the budget as ever.

- **Owners are matched exactly against a job's OWNER**, the `--owner` it was submitted with or its
  default owner (owner.avin), as `ls` shows it; no glob, no case folding. A release passes an
  explicit `--owner`, so the match is the name it chose.
- **A reserved-out job is weighed as a held job is** (`eligible()` leaves it out): the scheduler does
  not see it, so it starts nothing, drains nothing, is never the head the owner's jobs wait behind,
  takes no take-slot ticket, and an exclusive one gives up its settling claim. Alternative: gating at
  start only, which would let a reserved-out job drain the machine for nothing.
- **`--for` is required, and at most 24h.** A dead agent or a forgotten reservation must never keep
  the machine; a release runs for hours, not days, and reserving again before the end goes on. The
  end is on the wall clock and is checked at every request and every tick (3 s), so it ends at most
  a tick late. **Review with the user:** the 24h cap.
- **A second `reserve` replaces the first** (owner and end), whoever it was for, and its `reserved`
  event names the owner it `replaced`. Why: extending a release's reservation is then the same
  command, and a refusal would need an `unreserve` first, a window in which other jobs start.
  Alternative: refusing while one stands, to keep two sessions from taking it from each other.
  **Review with the user.**
- **`unreserve` with nothing reserved succeeds** and logs nothing: a release's clean-up step must not
  fail because the reservation already expired.
- **The quick lane bypasses it; landing, urgent and exclusive jobs of other owners wait.** A held job
  still says `held`, and a held queue (`marshal pause`) still holds everything, the owner's jobs
  included: the hold is the stronger, explicit act. While the disk or memory guard holds, a
  reserved-out job still says `reserved` (it would wait for that too once the guard lifts).
- **Running jobs of other owners go on**: only admission is gated. A job waiting `--after` others is
  gated when it joins the queue.
- **Polite mode is unchanged**: the owner's jobs are admitted against the polite budget while it is on.
- **`stop --wait` does not refuse because of a reserved-out job**, as it does for a held one: the
  reservation ends by itself, so the wait is bounded.
- **The time reserved out counts as waiting**, unlike the time held (0.4.1's Fairness): after the
  reservation a job that waited past `drain_after` may drain the machine at once. Why: the jobs a
  reservation keeps waiting really did wait, and draining for the oldest is what the bound is for.
  Alternative: leaving reserved time out as held time is. **Review with the user.**
- **On unreserve or expiry nothing is done to any job**: they were never moved, so they start in their
  queue order.
- **It survives `marshal restart`**: state.json's `reserve` holds the owner and the end on the wall
  clock, so the end stays where it was; one that ended during the handover ends at once. A daemon
  started afresh (after `stop`) is not reserved, as it does not keep a held queue either.
- **Three events of marshal's own, `reserved` (`owner`, `until`, `for_ms`, `replaced`), `unreserved`
  and `reserve-expired` (`owner`)**, with `id` 0: no job has it, so a reader that looks each event's
  job up by id finds none rather than failing on a missing member. A daemon starting over the log
  skips them (no lost job, no unreadable line); `events` and `wait --until` filter them by name.
  Alternative: no `id` at all (a reader indexing `id` would fail).

## 0.4.6: a read-only remote API for a phone (branch `remote-api`)

2026-11-23. A phone app on the LAN shows what marshal runs. The contract (endpoints, field names,
status codes, the token, Bonjour) is fixed by the sysl director session, which owns it and builds
the phone side against it; marshal implements it exactly. Agreed with the contract's owner: `units`
is a JSON number that may be fractional; the `state` mapping (held → `queued`; exit code →
`exited`; signalled, cancelled or killed by the user → `killed`; deadline → `timeout`; lost → `killed`;
dependency failed → `killed`); a `detail` field always present, marshal's own word or null; the
setting `remote: {"enabled": true, "port": 7177}` in config.json; 50 recently ended jobs.

**Settled on the user's delegation 2026-11-23:**

- **Enabling: config.json's `remote`** (`enabled`, `port` 7177 by default), read as the daemon starts,
  so a change holds from the next start or `marshal restart`. An unknown `remote.*` key or a port out
  of 1–65535 keeps the daemon from starting, as every config.json mistake does. No daemon flag: the
  daemon is started by the command line, never by hand, so a flag would have no one to pass it.
- **Discovery: an owned `dns-sd -R <computer name> _marshal._tcp local <port> v=1`**, the name from
  `scutil --get ComputerName` (then `hostname`). It runs under a small shell that holds a pipe only
  the daemon writes and ends `dns-sd` when the pipe reaches its end. The daemon closes the pipe on
  `stop` and TERM, and before `restart` replaces its program (the next image advertises itself, so
  the two registrations never meet under one name); a daemon killed outright closes it by dying,
  so no exit path leaves an orphan, KILL included. Why a pipe rather than an exit hook: a hook runs
  for none of KILL, a signal not watched, or a stack overflow. Alternatives: the `dns_sd.h` C API (a
  binding and a run loop of its own for one registration); polling the daemon's pid from the shell
  (a restart keeps the pid, so the old registration would outlive it). A `dns-sd` that ends by
  itself is logged in daemon.log, and the listener goes on unadvertised; so does one that cannot be
  found (exit 127). `$MARSHAL_TEST_DNS_SD` names a stand-in for the tests.
- **The token: re-read from `remote-token` at every request**, so `marshal remote rotate` holds from
  the next request with or without a daemon, and needs no message to it. Cost: one small file read a
  request. Alternative: telling the daemon, which would fail while none runs. `remote token` and
  `remote rotate` touch only the file and never start a daemon. The file is written under a
  temporary name created 0600, then renamed, so it is never readable by others nor half-written; a
  file loosened by hand is put back to 0600 by `remote token` and at the daemon's start. With no
  token file every request is 401. The `Bearer` scheme is matched in any case (HTTP's schemes are
  case-insensitive); the token itself is compared in constant time.
- **The listener never holds the scheduler up.** Each connection runs on a lightweight thread of the
  server's own (at most 32 at once); what it needs from the daemon it asks by one message
  (`RemoteList`, `RemoteFind`) whose reply channel has room for the answer, so the daemon's thread
  never waits on a client. A log, and a job the daemon no longer holds, are read on the connection's
  thread from the job's log and `events.jsonl`. Limits: a request's line and headers within 8 KiB,
  64 headers and 5 s; the whole request 15 s; a body 1 KiB. Every error, the server's own (400, 408,
  413, 431, …) included, is `{"error": "…"}`: the server's are the status's reason in lower case.
- **Order of checks:** the token first, for every path and method (an unauthorized client learns
  nothing, not even which paths exist); then a path not the API's is 404 `not found`; then a method
  other than GET or HEAD is 405 `method not allowed`, with `Allow: GET, HEAD`. A job id that is not a
  positive whole number is 404 `no such job`, as an id no job has had. A bad `from` or `max` is 400.
- **A removed log is 404 `log removed`, not an empty log.** A phone cannot tell an empty 200 from a
  job that printed nothing. For a job marshal still knows (running, ended, or held in the event log)
  that has started, a log file that is gone is 404 `{"error":"log removed"}`; a job that has not
  started (queued, never run) has no log yet and still answers 200, empty, `done:false` (`done:true`
  if it ended without starting). An unknown id stays 404 `no such job`.
- **Kept ended jobs: 50** (`Kept`, the contract's number), from the event log at start and across a
  restart's handover; `ls` and `top` still show their last 10 (`Recent`). `/v1/jobs` orders the ended
  ones by when they ended, newest first.
- **Job fields marshal has in another form:** `label` is null for a job with none (a job submitted
  without one has the label derived from its command, so this is rare); `mem_bytes` is the memory the
  scheduler counts for it (its reservation, learned or declared, whichever is more); `elapsed_s` and
  `deadline_s` are whole seconds, rounded down, `deadline_s` null for no deadline; `exit` is the
  status `marshal wait` exits with (124 for a timeout, 125 lost, 126 dependency failed, 143
  cancelled). `started` is null for a job queued again to retry. A job that ended before this daemon
  started gives `submitted` as its start less its wait (its end less its wait where it never
  started): the ending event records no submission time. **Review with the user:** null rather than
  "" for no label.
- **`detail` words**: `held`, `waiting` (for other jobs), `retrying`, `settling`, `paused`, `killed`
  (by `marshal kill`), `signalled`, `cancelled`, `lost`, `dependency failed`, `quiet` (its quiet
  timeout; a deadline's `timeout` needs none).
- **Logs:** `from` past the end answers from the end (`from` = `next` = the log's size), so a client
  whose log shrank under it (retention) carries on rather than waiting at an offset that never
  comes. `max` is held to 1 MiB, so one answer never holds more. A character cut by `max`, or by the
  end of a log still being written, is left whole for the next piece; where `max` is too small to
  hold one character, its bytes are given (as U+FFFD) so polling moves on; once the job has ended a
  cut character at the very end is U+FFFD, and `done` comes. A log not there (a queued job's, or one
  retention removed) reads as empty, `done` once the job has ended. **Review with the user:** an
  empty answer rather than an error for a removed log (the contract has no error for it).
- **The version stays one** (`/v1/`): nothing in the contract is marshal's own extension.

## 0.4.8: priorities from `top`, and moving a job one place (branch `top-priority`)

Settled on the user's delegation 2026-11-27 (the user: "there should be a way for a user to change
job priorities using marshal top. any new keys should show at the bottom").

- **The keys.** On the selected queued job: `u` urgent, `w` low, `n` normal again, `+` and `-` one
  place up or down. `l` was taken (the log), so low is `w` ("wait"). `n` sends the job's own number
  (`priority <id> <its priority>`), which takes it out of the urgent and the low band and changes
  nothing else. None asks first: each is undone by another. On a job that is not queued the key asks
  the daemon nothing and the bottom line says why, in the daemon's words.
- **On the bottom line** (the user, 2026-11-28: "the new keys should be on the bottom line, after
  the ones that are already there, separated by a space. of course, they only appear when
  appropriate"). While a queued job is selected and highlighted, the bottom line is its own keys
  followed by `uUrgent wLow nNormal +-Move`, 75 cells and a space; otherwise it is its own keys alone.
  There is one bottom line always: the list and the log pane have the same rows whichever job is
  selected. The line is cut at the screen's width, the placing keys first (at 60 columns it ends
  `uUrgent wLow`; at 48 and under none of them shows). The scroll position and the message share
  what is left as they do without these keys: the position stands at the right end where it fits
  whole with two cells after the keys, and the message is cut to the room between. So at 80
  columns, with the keys named, the position does not show and the message has three cells; under
  any other job both have the room they had. **Review with the user:** at 80 columns the answer to
  a placing key (`7289 urgent`) is cut to three cells while the job stays selected, and reads whole
  from 90 columns or so.
- **Moving one place needs a request of its own.** A priority number cannot say it: jobs of equal
  priority are ordered by arrival, so among three jobs at 0 no number puts the third between the
  first two; a number also takes a job out of the urgent and the low band. Alternatives weighed:
  renumbering the other jobs from the client (several requests, not atomic, changes priorities the
  user did not touch); `+`/`-` as priority plus or minus one (jumps every job of that priority, not
  one). Chosen: `priority <id> --up | --down` (`"priority": "up"` or `"down"` on the wire, the same
  request), which the daemon does in one step (control.avin's `moveOne`).
- **What a move is.** The job passes the nearest queued job of its own lane and band before (after)
  it, held ones counted, and stands directly before (after) it. It never leaves its band (urgent,
  low, or the jobs between): the first of a band is refused `--up`, the last `--down`, a band of one
  both. In the urgent band the band's marks (`urgentAt`) are dealt again in the new order. Elsewhere
  the job takes the priority of the job it passes, and that priority's jobs are dealt their marks
  again in the new order, so no other job's priority changes and no other pair of jobs changes
  order. The alternative, swapping two jobs' priorities, would lower the passed job's priority
  behind the user's back.
- **`placed`.** Jobs of equal priority were ordered by `arrived`, which is also the clock of the
  drain bound and of low promotion, so a move must not touch it. Each job now has `placed`, what
  orders it among its equals: its arrival until a move deals it another mark. It is saved in
  state.json only where it differs from `arrived` (absent reads as `arrived`), so the order survives
  `restart`, and a state from before reads as it did. A job given a number afterwards keeps its
  mark: equal priorities are in arrival order but where moves have placed them otherwise.
- **Landing, quick and exclusive jobs** move as `priority` places them: a landing or quick job among
  its own lane's jobs, an exclusive one among the development jobs.
- **An older daemon** reads `"up"` as a priority it does not know and refuses it; the client puts
  that refusal in words (`moveRefusal`): the daemon is older than this marshal, `marshal restart`.
- **A waiting job** (for others, or to retry) given a priority was refused as "has already ended";
  it is now refused as "not queued yet", for `priority` and the move alike.

## A tenth more on a learned deadline (branch `deadline-margin`)

Settled on the user's delegation 2026-12-11 (the user, 2026-12-07: "this happens often. we should
add 10% to the learned deadline."). The case: sysl's gate job had a learned deadline of about 15
minutes and needed about 15.5.

- **The learned deadline is a tenth larger**: `max(1.1 x max(2 x median, 1.5 x longest), floor)`,
  the later of twice the median and 1.5 times the longest of the last 20 successful runs, then 10%
  more, rounded up to the millisecond so it is never less than exactly 1.1 times. It is computed in
  one place, `taught` in deadline.avin, which `deadlineMs` and `jobDeadline` both use; the enforced
  deadline (`deadline_margin`, 1.5 by default) is applied on top of it, as before, and the ETA, the
  expectation's cap, the time left, `ls`, `status --json`, `stats` and the timeout all read the
  deadline the daemon gave the job, so they follow with no second copy of the formula.
- **The floor stays 5 minutes.** It is a minimum, not something learned from runs, so it gets no
  tenth: runs whose 1.1 times is still under 5 minutes keep exactly 5; runs just over it get the
  10%.
- **A run its deadline stopped is not given a tenth.** Its rule (at least 1.5 times the stopped
  run, then enforced at 1.5 times that) is already beyond any run that happened, and is unchanged.
- **Why not**, alternatives weighed:
  - *Raise `deadline_margin` instead* (1.5 to 1.65). It moves the enforcement of every learned
    deadline and is a config the user may have set; the number shown as the learned deadline would
    stay the same while the job is stopped later, and a margin of 1 (the learned deadline itself)
    would still have no room. The tenth belongs to what is learned.
  - *A fixed +N minutes* (say 1 or 2). Too much for a 5-minute job and too little for a 2-hour one;
    the miss that prompted this was proportional (3% over), and a percentage scales with the work.
  - *A bigger factor on the median or longest* (2.2 or 1.65). The same arithmetic, but it would
    change two constants in the explanation of what is learned for what is one decision: a tenth
    on top of whatever the runs teach.

## `marshal amend` changes a job's lane (branch `amend-lane`)

**The design was settled by the director on the user's delegation** (user: "it should be possible
to amend a marshal job to make it a 'quick' job, and in general to switch a job's lane"). `amend`
refused the lane outright (above, "What may change"); that refusal is lifted for `--quick`,
`--landing` and `--exclusive`. `--urgent` stays refused: it is a band, which `priority --urgent`
already moves.

- **The options.** `--quick`, `--landing`, `--exclusive`, and `--dev` for the development lane (none
  of the three: a lane `submit` has no flag for, since it is the default), or `--lane
  <dev|quick|landing|exclusive>`; the wire carries `"lane":"<name>"`. Two lanes in one amend are
  refused at the command line, even the same one twice, as two values of one setting. The lane the
  job already has is no change, not an error, as any unchanged value: it prints "nothing changed" and
  logs an `amended` event with no `changes`, as an amend to an unchanged label does. Weighed: a
  toggle (`--no-quick`), which needs one negation a lane and still cannot say "landing to quick" in
  one step.
- **Only a job that has not started moves.** Queued, held, settling (an exclusive job waiting for
  a quiet load holds no slot), waiting for others and waiting to retry all may move; a running job,
  paused or not, is refused (exit 2) with "kill it and submit it again": its quick slot or units
  charge and its niceness were fixed at its start. The brief named "queued (incl. held/settling)";
  the waiting states were added because none of them holds anything a lane decides, and amend
  already treats them as not started for `--units` and `--mem`. **Review with the user.**
- **Its place.** `arrived`, `priority`, `urgentAt` and `placed` are untouched; the job takes its
  place in the new lane's queue by them, as any job of that lane does (the scheduler reads the lane
  from the spec at every pass, so nothing else is moved).
- **Low.** A low job is a development job (`lowRefusal`): moving it elsewhere is refused, saying
  `priority <id> <n>` takes it out of the band first. The band checked is the job's (`job.low`), so a
  job prioritized out of low, or promoted, may move; its spec's `low` is cleared when it leaves the
  development lane, so `rerun` does not resubmit an impossible pair. Weighed: dropping the job out of
  low silently on the move (an amend would then change a band, which amend leaves to `priority`).
- **Deadline.** Entering quick, a deadline the job was given (at submit, by a job type's file, or by
  an earlier amend: all are the spec's `deadlineMs`, which the daemon cannot tell apart) over the 2m
  cap is refused unless the same amend gives `--deadline` within it; a learned one becomes the cap,
  `deadline_from` `quick`, as `submit` has it. Leaving quick, and on every move, a deadline the lane
  or learning gave is worked out again exactly as `submit` would for the new lane; a given one stays
  (FROM `given`), and an amended one stays amended. A type file's deadline over the cap is refused
  rather than dropped as `run-type --quick` drops it, since the daemon cannot know it came from a
  type. **Review with the user.**
- **Units.** Into exclusive, the job weighs the whole budget (`exclusiveSpec`), and `--units` with
  the move is refused as on an exclusive job. Leaving exclusive, `submit` never kept the units given
  beside `--exclusive` (it weighs the budget "whatever it said"), so the job weighs `--units` given
  with the move, or what a job that gave none weighs: its command's learned units, else its kind's
  default (`unitsGiven` false). Weighed: keeping the asked units in `unitsAsked` on an exclusive job
  (changes how `ls` shows every exclusive job's units, for a rare case); reading the submitted spec
  from the log (it is the exclusive spec, so it holds the budget too). **Review with the user.**
  Into or out of quick, units are sized as `submit` sizes them for that lane.
- **Quiet load.** `--quiet-load` is a condition of the exclusive lane alone, and amend cannot change
  it, so leaving exclusive drops it (a `quiet_load` change in the event and the printout) rather
  than refusing the move for ever. Weighed: refusing, as `submit` refuses `--quiet-load` without
  `--exclusive`; the job could then never leave the lane. **Review with the user.**
- **Checked as submit checks.** The amended spec goes through `exclusiveRefusal`, `lowRefusal`,
  `quickRefusal`, `neverFits` (a landing or exclusive job of any memory can start) and
  `externalRefusal`, then is sized, its memory reserved again (the landing lane changes what an
  unlearned job reserves) and its expected duration estimated again.
- **Bookkeeping.** `changes` gets `"lane":{"from","to"}`; `spec` carries the lane flags, so `rerun`
  keeps the lane, as restart state does (the flags are the spec's). ls/top kind marks, `status
  --json`'s `quick`/`exclusive` and FROM follow the spec. A lane change alone marks the job
  `amended` (its settings changed) but leaves its learning alone: only an amended deadline keeps a
  run from teaching one, as before.
