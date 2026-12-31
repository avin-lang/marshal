# marshal 0.6.0 design record

marshal keeps one machine from running out of memory while many sessions share it, and lets the
important work go first. This record replaces every earlier decision record (0.3 to 0.5): 0.5's
commands, saved state, protocol and platform code were read only to know what exists and what must
migrate.

## 1. Purpose and invariants

A job is `command + directory + level + owner + label`. Level is one of `critical > urgent > normal
> low`. Owner and label describe; they never take part in a decision. **Order** is the total order
`(level descending, seq ascending)`, where `seq` is the number a job got when it was submitted. "A
is ahead of B" means A comes first in that order. A job is **eligible** while it is queued, not
held, and every job in its `--after` has ended as it requires; `eligibleSince` is when it last
became so.

Each rule below is testable against the scheduler core (section 3) with a fake platform and a fake
clock, and the e2e ones against a real daemon.

- **I1 Memory fit.** No job starts unless `counted(running) + Σ nominated + resv(J) ≤ budget` and the
  live check (3.3) passes. `counted` is what running jobs use and the pooled room for the rest of
  their holds (3.3b), and for a quiet job a quarter of that rest (3.3d), never more than `Σ held(running)`. `held(R) = max(hold(R), measured(R))`, where `hold(R)` is what R holds
  now: its reservation, or, once it has settled, twice its peak, 1.1 times for a well-known kind (at
  least 1G, and at most its `--mem` or learned reservation) (3.6), or its booking (3.6a).
- **I2 No pressure starts.** While the platform reports pressure `warn` or `critical`, nothing starts.
- **I3 Strict order.** A job J never waits on a job behind it that started after `J.eligibleSince`,
  for longer than one scheduler tick plus the preemption grace. (Such a job is a borrower of J and
  is preempted the moment J would fit without it.) Two waits are longer, and both bounded: J leaves a
  borrower of its own level that has run long alone until J has been eligible for `spareWait`, 30 minutes, not
  counting the time until another owner's reservation last kept it out (I6), and a
  job stopped `MaxStops` times is not stopped again, but starts past J only where J fits beside it (I7).
  Under a reservation the owner's jobs come first in the pass whatever their level, and "behind" keeps its
  meaning by level: a job of the owner may wait on others' borrowers of a higher level (3.4), and holds
  back no job of a higher level than its own.
  This binds while J **could fit**: while
  `J.resv ≤ room₀`, where `room₀` is the most any one job could reserve with every job marshal
  started gone and nothing nominated — the budget less what take-slot's runs hold, and the
  available memory plus what ending marshal's jobs would return (`returned`, I6), less the room kept for what
  take-slot's runs hold but have not touched (`pooled`, 3.3a) and less `mem_floor` (`sched.roomWithout`). A J that could not fit
  waits on memory marshal cannot free, so it holds back nothing: it blocks no job behind it (they
  start as non-borrowers), preempts nothing, holds no nomination, and its WHY reads
  `cannot fit now (needs 40G, at most 34G could be freed)`. The moment the memory outside marshal
  falls so that it could fit, it blocks and preempts as any job does, so its wait stays bounded by
  marshal's own work once the machine has the room. A J that the budget's side of `room₀` admits and
  the machine's reading falls short of by no more than `fitSlack` (a twentieth of `J.resv`, at
  least 1G; `sched.nearFit`) is between the two: the books are exact, only a reading swings. The jobs
  after it start only as borrowers, and a job stopped `MaxStops` times waits behind it rather than start
  (I7), but it preempts and nominates nothing until it could fit, and a job after it that could fit
  still preempts for itself, so it stalls nothing. Its WHY reads as blocked. Without it, readings
  two seconds apart swung `room₀` by 1–2G about a J at the edge: in each moment it read as unable
  to fit, a normal job started as a non-borrower, which is never preempted (only a low one may be, I6), and took its room (the
  0.6.15 incident, an urgent 22G train passed over for half an hour). No pass preempts a job it
  started itself. The one wait on something outside marshal that
  holds back the jobs behind it is a `--quiet-load` job at its quiet gate (3.4): it would start, but
  waits for the load average to settle, and starts nothing behind it meanwhile, since they would add
  the load it waits out. That wait is bounded by its `--quiet-wait` (10m by default), after which it
  starts whatever the load. The soft CPU check (3.2a) holds back every normal and low job alike
  while marshal's running jobs are counted using `cpu_limit` cores: it asks nothing of the job, so a
  normal or low J it holds has no job behind it start either (urgent and critical jobs are ahead of
  J and ignore it), and J starts first once cores free up. That wait is bounded by marshal's own
  running work.
- **I3a No standing nomination.** A nomination exists only for the first eligible job in order that
  could fit and does not fit (under a reservation also for the first one of a higher level than the
  owner's that waits), and only while it would fit once the jobs already stopping are gone.
  A job held, made unready, killed, started or ended, a job no longer first, and a job whose victims
  have gone while it still does not fit lose theirs in the next pass. A victim that has ended counts
  as gone with what it returns still counted (`reading.returning`, I6) until a machine reading taken
  after its end shows what it did return; that is at most one measurement, so a nomination is not
  lost to a stale reading, and none stands on memory that never came back. So no nomination outlives
  what it was for, and a head job that cannot fit never stalls the queue. A job the CPU check holds
  (3.2a) nominates nothing; a nomination it already had stands by the same rule, so the room its
  victims free is still its own when cores free up.
- **I4 First come, first served within a level.** If A is ahead of B, both eligible, neither
  borrows, and A could fit (I3), A starts no later than B. A waiting at its quiet gate keeps this:
  B waits behind it, for at most A's `--quiet-wait`. So does a normal or low A held by the CPU
  check: it holds B too (3.2a).
- **I5 No decision rests on an expected duration.** The admission function takes no expected duration,
  ETA or deadline as input. This is checked structurally: `decide` has no such parameter. How long a
  borrower has run and how long J has waited are facts, not guesses, and the choice of victims rests
  on them (I6); no start does, and no guess of how long a job has left is made. (The quiet gate's settle
  period and longest wait, 3.4, are the daemon's clock; `decide` sees only whether a job's gate is
  shut.) A quick job (3.3c) is one whose limit marshal enforces, not one expected to be short.
- **I6 Preemption is minimal, and loses the least work.** Preempting for J kills only borrowers of J
  and, where J is urgent or critical, low jobs, whether or not they borrow and whenever they started
  (`sched.outranks`); a job of another level that started normally is never killed to make room. It kills
  only when their removal makes J fit, and never a victim whose survival would still let J fit. A lower
  level goes before a higher one; within a level the victims are those that lose the least work
  (`stopLoss`, 3.2). A borrower of J's own level that has run at least 5 minutes is spared until J has been
  eligible for 30 since a reservation last kept it out (`spared`, `keptOut`); a J of a higher level spares none, nor does the reserving owner's J another
  owner's borrower. No J stops a job of a higher level than its own, the reserving owner's J included
  (`borrowsFrom`). Beside a share, J stops the owner's jobs only as far as the owner's others still fill
  the share (`insideShare`), and for room the share only lends it stops only jobs of a lower level than its own
  (`lentVictims`, 3.4).
  "Makes J fit" counts for the
  live check only what a kill returns to the machine, `returned(measured) = measured / 4`, never the
  victims' whole measured footprint: a footprint counts compressed pages at their whole size and
  memory the machine does not hand back to `available`, and on the owner's machine available rose
  by 0.29 to 0.86 of what the jobs ended were measured using (about 0.4 for large ones). Counting the
  whole of it preempted for jobs the machine then had no room for: in the 0.6.11 incident six
  borrowers measured at 20.5G were killed for a 37G urgent job, available rose by 8.1G, the job
  could still not fit, and its room went to the jobs behind it. The same quarter counts in `room₀`
  (I3) and for jobs that ended since the last reading (I3a), so a J at the boundary of what
  marshal could free does not preempt, and a J that preempts fits once its victims are gone.
- **I7 Preemption is bounded, and being stopped puts no job behind a lower level.** A job stopped
  before (preempted or evicted) starts, borrows and may be stopped again on the terms of one never
  stopped, until it has been stopped `MaxStops` (3) times (`spent`). From then on it is not preempted, by an
  urgent job either though it is low, so it starts as a non-borrower, and past a waiting job only where any
  one job that could have preempted it fits beside it: the largest charge of the eligible jobs earlier in the
  pass that could fit with marshal's work gone is taken from the room marshal could free (`roomWithout`),
  with what the running `spent` jobs hold, and it starts only in what is left (`roomBeside`). Where it fits
  but is held back by this, no job of a lower level starts in that pass. Under another
  owner's reservation it starts only beside all of that owner's waiting jobs of its level or a higher one (3.2).
- **I8 A kill is the whole job.** When marshal ends a job, no process of it remains: guaranteed on
  Linux with cgroups, and on macOS for every process in the job's tree and groups (6.2 says what
  can escape). And it is only the job: no process or group is signalled or measured that is not
  certainly its own at that moment.
- **I8a Nothing outlives its job (proposed).** A job has ended only once its command and every process
  marshal contains it by have; what the command left running is stopped, and measured as the job's
  until it is gone (5.1). Only `--keep-children` leaves it.
- **I9a Memory limits (proposed).** Every job has a limit from its submission, at most the budget. A
  measurement above it ends the job for good, whatever the machine's state (5.2). No start rests on it.
- **I9 Deadlines.** A job still running at its deadline gets SIGTERM within one tick and SIGKILL
  after `kill_grace`.
- **I10 A lost client loses nothing.** A `marshal run`, `wait` or `top` whose terminal or ssh
  connection dies leaves its job running; `marshal wait <id>` picks it up again.
- **I11 Learning is per key.** A job's reservation and deadline come from runs of its own key (4.1)
  or from the defaults; never from another key's runs.
- **I12 Description is inert.** Changing a job's label changes no decision. Owner and kind only
  choose the learning key (4.1); they never order or admit a job by themselves.
- **I13 A restart loses nothing.** No job that has taken time on the machine is lost or killed for
  marshal's own reasons, a new version included:
  - `marshal restart` (the new binary) first reads `state.v7.json` with its own reader. Where it
    cannot, it refuses, naming the field, exits 2 and leaves the daemon untouched; `--force` only
    overrides the critical/exclusive guard, never this. `restart --wait` then lets the running jobs
    end (nothing new starts), stops the daemon and starts the new version.
  - A daemon that takes over a state it cannot read strictly (resumed past the check, by a race or a
    bug, or started fresh by another version) recovers it field by field (`daemon/carry.avin`): a
    field that cannot be read is reported (stderr and a `state_recovered` event) and given its
    default; a job's identity (id, pid, process group, state, log, command, directory, owner,
    level) survives, so adopted jobs go on being measured and are ended and recorded as before. The
    file read is kept as `state.v7.json.bad`. Only a file that is not JSON at all is set aside.
  - One daemon runs on a home, whatever `sock`, `starting` and `daemon.pid` say: before it reads,
    binds or writes anything else there it locks `daemon.lock`, and holds the lock until its process
    is gone. One that cannot get the lock exits: at once where a daemon answers at `sock`, else after
    8 seconds, since a daemon that is stopping holds it to the end. The lock is a record lock
    (`lockf`), which belongs to the process: it stays through exec, no job inherits it, and
    `kill -9` frees it.
  - A client that comes while a daemon restarts waits for it. Before the exec the daemon puts its own
    pid in `starting`, and the new image removes that once it listens; a client that finds nobody at
    `sock` starts a daemon only where `starting` names no live process. This is chosen over handing
    the listening socket to the new image because clients of every version honour `starting`, and
    because the command that restarts can do it for a daemon that does not: `marshal restart` writes
    the daemon's pid there before it asks, so an upgrade from a version with neither the lock nor
    the mark is covered from before its socket goes until the new image, which takes the lock,
    listens. The pid is the daemon's, not the command's, so an interrupted command changes nothing.
  - A daemon that finds its `sock` gone, or not the socket it bound, binds it again at its next
    tick.
  - `marshal restart` waits for its connection to end, which the exec does, and succeeds only where
    the daemon that then answers has the pid it asked; otherwise it says which one answers, or that
    the daemon did not restart.
  - A request is carried out once. A client whose connection ends before its reply comes asks again,
    so the daemon restarts, or stops, only once every reply it owes is written or its client is gone.
    From the moment it agrees to, it carries out no further request and starts no job: a request that
    comes is left for the next image, whose answer its client gets by asking again (or for this one,
    where it cannot become the new program). A `wait`, `stop --wait` or `restart --wait` whose moment
    has not come is owed nothing yet, so it holds nothing up and is asked again of the next image. A
    client that does not take its reply holds a restart up for 5 seconds, looked at every tick, and
    is then cut off: it takes a reply cut short for none, and asks again.
  - A reply is sent only once what it tells of is in `state.v7.json`, so a daemon killed after it has
    answered has the job it answered with. For one killed between the two, `submit`, `rerun` and
    `amend` carry a key the client made (process and time), which is saved with the job: asked again
    with the same key, the daemon answers with that job and changes nothing. A request without a key,
    from an older client, is carried out each time it is asked; an older daemon skips the key. The
    other requests need none: asked again, `hold`, `pause`, `resume`, `polite` and `unreserve` set
    what is set already, `reserve` sets the same reservation from a moment later, and `kill` and
    `release` find their job ended or released and say so.
  - A job's exit status survives a restart: only the daemon's own thread reaps, when the system says
    a child has ended (`SIGCHLD`) and at every tick, and it records the end at once. A child not
    reaped when the daemon restarts is still the next image's child, which reads its status.
  - Job ids never go back: at start `nextId` is above the state's, the highest id in
    `events.v7.jsonl` and the highest `jobs/<id>.log`, so no job's log is ever overwritten.
- **I14 A hold tracks real use, and falls only once.** A running job that is not `--external` or
  `--exclusive` holds its reservation (its `--mem`, learned or default) until it settles, falls
  once to `max(peak × 2, 1G)` (at most its `--mem` or learned reservation), and from then on only
  rises with its peak. A job of a well-known kind with learned averages is booked below its peak
  instead (3.6a) and never holds less than 1.1 × what it uses now, or its `--mem` where that is less. A settled
  job that grows past what it held when it settled and is then preempted or evicted is counted by
  `marshal audit`; an evicted job is requeued holding its reservation all its next run.
- **I16 A runaway goes first (proposed).** On a machine short of memory a job far over what it is
  expected to need is stopped, for good, before anything is evicted: one, then the quiet instant and a
  fresh reading. On a machine with room none is (5.3).
- **I15 Eviction protects the machine, youngest first, and is minimal.** Only in danger (critical
  pressure, free memory below `kill_floor`, or warn pressure below `mem_floor`), never before the
  quiet instant after the last round, and only marshal's own jobs that are not stopping and are
  measured using something (never take-slot's runs). What the jobs already stopping use counts as
  freed, so no second round starts while they cover the shortfall below `mem_floor`. The victims
  cover what is left of it, or every candidate goes; a critical job goes only once every other
  candidate goes; within the level group taken last no victim could be spared, and no older job goes
  while the younger ones would cover what that group must (3.5).

## 2. Precedents

| Mechanism | Proven in | What made it work there | How marshal keeps that property |
| --- | --- | --- | --- |
| Priority levels, strict order | Slurm QOS, LSF queue priority, Kubernetes PriorityClass | A small fixed set of classes; class dominates every other factor | Four levels; order is level then seq, nothing else (no age, no fair share) |
| Preemption by kill and requeue | Borg (prod vs batch bands), Kubernetes scheduler preemption, Slurm `PreemptMode=REQUEUE` | Victims are strictly lower priority, the scheduler picks a minimal victim set, the freed room is held for the preemptor (Kubernetes "nominated node"), killed work is requeued | Victims are borrowers of the waiting job, and low jobs for an urgent or critical one (narrower than Kubernetes), minimal set, freed room nominated for the waiting job, victims requeued |
| Backfill | Slurm backfill | **Every job has an enforced time limit** and is killed at it, so "it will end before the big job can start" is a promise the scheduler keeps | marshal has no enforced short limit, so it does no time-based backfill. Borrowing is space-based and preemptible, which is safe without any duration |
| Reservation from history | Borg Autopilot, Kubernetes VPA | Per-job history, a high percentile of peaks plus a margin, an OOM raises the limit at once | Per exact command + directory, max of a short window times a margin, a measured overrun raises it at once (section 4) |
| Two-layer memory admission | Kubernetes: requests vs allocatable at scheduling, kubelet eviction on `memory.available` | Accounting alone misses what runs outside the scheduler; a live threshold catches it | Reservation accounting plus a live check of free memory and pressure (3.3) |
| Eviction under pressure | kubelet eviction ranking, systemd-oomd (PSI), earlyoom (MemAvailable) | Rank by usage over request, then priority; act on pressure before the kernel OOM killer picks blindly; one action then a pause | Youngest first until the shortfall is covered, critical last (3.5); then a pause of `evict_interval`. Decided against kubelet's usage-over-request rank: with jobs booked below their peak (3.6a) every job may be "over", and the youngest loses the least work |
| Overcommit | Borg (reclamation: reserve below the limit by observed usage), Kubernetes requests below limits | Admit on typical use, not on the worst case, and rely on eviction for the rare peak | A well-known kind is booked halfway from its typical average to its typical peak (3.6a); eviction in danger is the backstop |
| Containment | systemd scopes, cgroup v2 `memory.max`, `memory.oom.group`, `cgroup.kill` | The kernel accounts and kills the whole tree; nothing escapes by double-forking | Linux: a cgroup per job. macOS: process groups plus tree tracking, stated as weaker (5.2) |
| Hard time limits vs estimates | Slurm `--time`, LSF `-W` (limit) vs `-We` (estimate), Kubernetes `activeDeadlineSeconds` | The limit kills; the estimate only informs | The deadline kills (section 5); the learned duration only feeds the ETA |
| Dependencies | Slurm `--dependency=afterok/afterany` | Plain predicates on other jobs' ends | `--after`, `--after-ok`, `--after-any` kept as they are |
| Watching state | Kubernetes watch with `resourceVersion` | A stream that can resume from a mark after a disconnect | `events --follow --since`, `wait --until`, kept |
| Remote use | Slurm login nodes, tmux, htop | ssh is the authentication and transport; the tool is a plain terminal program | ssh to the host and run the CLI; the HTTP API is read-only (section 7) |

**What 0.5 copied without the property that makes it work.**

- *Backfill without enforced limits.* 0.5 let jobs start ahead of a waiting job when their learned
  duration said they would end first, but nothing ended them at that duration; their deadline was
  several times longer. The urgent 20G gate waited on three "7s" jobs that ran 210s.
- *Learning by a chain of fallback keys.* Borg Autopilot learns per job. 0.5 fell back to a kind in a
  project, or a command with its numbers made alike, so a never-seen command inherited a neighbour's
  7s / 0.8G / 2.5 units.
- *CPU as a hard admission resource.* Kubernetes treats CPU as compressible and memory as not. 0.5
  refused starts on units while memory sat free, and learned units from over-read samples. 0.6
  declares and reserves no CPU; its one CPU rule is the soft check of 3.2a, which reads only what
  marshal's running jobs are measured using (added after 0.6.5: marshal's jobs were measured at
  about 40 cores busy on an 18-core Mac, and every job ran about twice as slow).
- *Aging that reorders classes.* `drain_after` and `low_promote_after` turned waiting time into
  priority, so the order depended on a clock rather than the levels.
- *A second priority system.* The quick lane, and 0.5's `reserve --owner` (which stopped every other job), each bypassed the order by their
  own rule; the quick lane admitted by a guessed duration outside the budget. Quick jobs came back
  inside the budget and with an enforced limit (3.3c).
- *Pause as a way to make room.* SIGSTOP frees processors, not memory, and stopped the deadline's
  clock, so a paused job held its reservation indefinitely.

## 3. Admission and order

### 3.1 State the core sees

```
Job      { id, seq, level, resv, exclusive, held, after, eligibleSince,
           stops,                     // times preempted or evicted; spent at MaxStops (3.2)
           cores,                     // learned peak cores, -1 unknown (3.2a)
           state: queued | waiting | running | stopping | ended }
Running  { job, startedAt, measured, borrower: bool,
           cores }                    // measured now, else job.cores (3.2a)
Running  sizing: Fixed | Settling | Settled(peak, cap, wellKnown) | Booked(book)   // 3.6, 3.6a
Reading  { pressure: normal | warn | critical | unknown, available, swapGrowth }
Config   { budget (polite applied), memFloor, killFloor, evictInterval, cpuLimit }
```

`borrower` is recorded at start: true when some eligible job ahead was waiting. R is
**preemptible by J** iff R is not quick and either
`R.borrower && J ahead of R && J.eligibleSince <= R.startedAt`, or J outranks it (`sched.outranks`):
`R.level = low && J.level >= urgent && R.stops < MaxStops`, whenever R started. The reserving owner's
jobs may stop more, and other owners' jobs less (3.4).
`nominated` maps a waiting job to memory held for it from the moment it preempts until it starts.
The amount held is the waiting job's own reservation, not just its victims' memory. Holding only
the victims' memory would let a borrower take the remaining slack during the grace, so the job
would no longer fit, and that could repeat every grace with I3 unbounded. The scheduler core found
this and implements the job's own reservation. `decide` is the one place nominations are dropped
(I3a, action `unnominate`): a nomination left standing once its victims had gone, for a job that
then still did not fit, once held every job behind it for 40 minutes (0.6.3).

### 3.2 One pass

The daemon runs `decide` on every event (submit, end, release, amend, measurement) and every 2s.
`decide` is pure: it returns actions, the daemon carries them out.

```
decide(jobs, running, nominated, reading, cfg) -> actions:
  unnominate every job not eligible and queued     // I3a, even under pressure
  if danger(reading, cfg):                           // critical, < killFloor, or warn < memFloor
      return protectionVictims() if now >= evictAfter // 3.5, I15; nothing starts this pass
  if reading.pressure == warn: return []             // I2
  blockedAhead = false                               // some eligible job ahead does not fit
  aheadMost = 0                                      // the most any job passed over that could fit is charged (I7)
                                                     // both count only jobs of J's level or higher (`holdsBack`)
  passable = low                                     // the level below which nothing starts (I7)
  for J in eligible jobs, by pass order:             // the reserving owner's first (3.4)
      borrowing = blockedAhead or (reservation and J.owner != its owner)
      if waitsForOwner(J): continue                  // spent, under a reservation
      refused = spent(J) and borrowing and aheadMost > 0 and charge(J) > roomBeside(aheadMost)
      if refused or J.level < passable:
          if refused and fits(J): passable = max(passable, J.level)
          if couldFit(J): aheadMost = max(aheadMost, charge(J))
          continue                                   // it is not stopped again: see below
      if cpuHeld(J):                                 // 3.2a: every normal and low job alike
          keep J's nomination if it has one and fits(J, with the stopping jobs gone)
          if couldFit(J): aheadMost = max(aheadMost, charge(J))   // once cores free up it may preempt
          continue                                   // preempts nothing, nominates nothing
      if fits(J, room(excluding J's own nomination)):
          if J.quietGate: awaitQuiet(J); break       // 3.4: it and everything behind it wait
          start(J, borrower = borrowing and not spent(J))   // counted at J.cores until measured
          continue
      if blockedAhead:                               // only the first blocked job preempts
          if couldFit(J): aheadMost = max(aheadMost, charge(J))
          continue
      if not couldFit(J):                            // I3: more than marshal could free
          unnominate(J); continue                    // it blocks nothing
      V = minimalVictims(J)
      if V != none: preempt(V); nominate(J, J.resv); keep J's nomination
      elif J nominated and fits(J, with the stopping jobs gone): keep J's nomination
      else: unnominate(J)                            // stale: its victims are gone (I3a)
      blockedAhead = true                            // later jobs may still borrow what is left
      aheadMost = max(aheadMost, charge(J))
  unnominate every nomination not kept               // I3a: one at most stands
  return actions

fits(J, room) = accounting(J) and live(J) and diskOk and exclusiveOk(J)
  accounting(J) = counted(running) + Σ nominated(others) + J.resv ≤ cfg.budget      // counted: 3.3b
  exclusiveOk(J) = no exclusive job running and (not J.exclusive or nothing running)

minimalVictims(J):
  V = running R preemptible by J and not spared(R, J)
  if not fits(J) with V no longer counted: return none   // never preempt speculatively
      (for the live check, what their going returns is added back to available)
  for each level, highest first:
      of the subsets of V's jobs of that level that, with the rest of V, make J fit,
          keep the one with the least Σ stopLoss(R)      // so none in it could be spared: I6
  return V

stopLoss(R)  = (now - R.startedAt + 15s) × (R.stops + 1)
spared(R, J) = now - R.startedAt ≥ 5m and now - max(J.eligibleSince, J.keptOutAt) < 30m
               and J.level = R.level and not (J is the reserving owner's and R another's)
```

Only the first blocked job in order may preempt in a pass. A later blocked job waits for the next
pass, so two waiting jobs never kill on one another's behalf. Under a reservation a job of a higher
level than the owner's blocked one has its own turn in the same pass, beside any room nominated for that one.

**The choice of victims.** Level comes first, so a low probe goes before a normal build: a low job that
started normally goes before a normal borrower, however long it has run, as low work is what an urgent job
may stop. Within a level borrowers and low jobs that started normally are weighed alike, and
the set that throws away the least work goes: the time each has run, 15s for the stop itself (so that
two jobs just started are not preferred to one), once more for each time it was stopped before, so that
a job stopped already is the likelier to finish. Taking the newest first, until enough had gone, lost
more: it stopped a job that had run for an hour where two that had run for a minute made the room. The
search tries sparing the costliest first and stops after 1000 choices a level, with the best set it has.

**Sparing a long borrower.** Where the only room is that of a borrower of J's own level that has run 5 minutes
or more, J leaves it alone until J has been eligible for 30 minutes; it then preempts as above. A borrower
started after J became eligible, so J has always waited at least as long as it ran, and the bound is on
the whole of J's wait for borrowers. The 30 minutes count from when another owner's reservation last kept J out
(`Job.keptOutAt`, `sched.keptOut`): it was larger than all the share left, or it would have fitted with every
job it may stop gone but for the share, or, under one for the whole machine, a job of the owner's of its level
or a higher one waited. Counted from J's submission, a reservation's end had every normal job it had held back stop
borrowers at once: on 2026-12-24 two jobs stopped five that had run 25 to 78 minutes, in the same second. New borrowers may start meanwhile, and are stopped for J as soon
as that is enough. J's WHY says so: `blocked (needs 14G, 9.0G free); lets #31608 finish until it has
waited 30m`.

**What it is expected to save.** A replay of the 24 hours to 2026-12-22 23:15 through `decide`, over
twelve settings of what the replay cannot know (the share of a job's use that returns to the machine,
the phase of the ticks), lost 500 minutes of run time on average by the rules before and 348 by these:
less in 11 of the 12, with every level but critical sparing lower ones too. As built, a higher level
spares no lower one, so that `--urgent` never waits for normal work: 446 were lost that way. An urgent
job sparing a normal borrower for 30 minutes would save about 100 more, and is the owner's to choose. The replay sees far fewer preemptions than the log (200 against 557), and a small
change moves one run by a hundred minutes and more, so only the direction and rough size are to be trusted.

**Preempt** = SIGTERM to the whole job, SIGKILL after `preempt_grace`, then requeue with its seq
unchanged, one more stop counted, state `queued`, event `preempted` then `requeued`. Its nomination
holds the room until the waiting job starts, so no borrower refills it during the grace.

**A displaced job is on the terms of a new one, up to a bound (owner, 2026-12-31: "a displaced job can use
spare memory again on the same terms as a new one, up to a limit on how often it can be displaced").** A
job stopped fewer than `MaxStops` times starts, borrows and is stopped wherever a job never stopped, of its
level, owner, size and place in the queue, would be. Being stopped changes only which job goes first among
several that could be stopped: its loss is weighed once more for each stop (`stopLoss`). Holding displaced
jobs back while any large job waits idles the machine: a set of 2 to 3G jobs sat queued behind a big urgent
job, in free memory that new jobs were allowed to use.

It is protected from being stopped at once as any borrower is, and no better:

- In one pass, a job the pass started is never a victim.
- The job it was stopped for has its whole room nominated until it starts, and nothing starts in that
  room. So a displaced job is stopped twice for the same waiting job only where that job lost its
  nomination in between: it stopped fitting, by memory outside marshal, and came to fit again.
- A job that waits blocked did not fit when the borrower started, though the borrower was not there. So it
  stops the borrower only once something else has changed: a job ended, a reading moved, or its turn to stop jobs came.

At the fastest, with a reading that swings by gigabytes between passes, each stop takes the pass that starts
the job, the pass that stops it, and its end: three stops in about six passes. The runs lost are then as short
as that. Three long runs are lost only to three changes far apart, each of which would have stopped a new
job in its place too.

**The bound: `MaxStops` = 3.** Each stop throws away the run. Under a release reservation the owner
submits job after job, so a long borrower could otherwise be stopped each time a new one does not fit.
After three stops, preemptions and evictions together, a job is `spent`: no job preempts it, a low one
included, so it starts as a non-borrower, and it must be in the way of no job waiting ahead of it. It
could be in the way of those that could stop a borrower started now: a waiting job ahead of it
(`preemptible`: every job waiting now became eligible before the start) or, under a reservation, a
waiting job of the reserving owner of its level or a higher one (`preemptibleUnder`). Each comes earlier
in the pass order, and one that could not fit even with marshal's work gone preempts nothing (I3).

The rule asks whether a waiting job would actually need its room (`sched.mayPass`, `sched.roomBeside`). Of
the eligible jobs passed over earlier in the pass that could fit with marshal's work gone (blocked, held by
the CPU check, or itself held back by this rule; not one that sits out a reservation) the largest is
charged against `room₀` (`roomWithout`, with the same quarter-of-measured return), and so is what the
running `spent` jobs hold, which no waiting job can have back before they end. A running job stopped fewer
times is not charged, as one never stopped is not: the waiting job may stop it, or it ran before that job
came. A `spent` job starts only where its `charge` fits in what is left; with no such job waiting it
starts wherever it fits. The live check (`fits`) applies to it as to any job. So any one waiting job fits
beside it, and beside every running job that is not stopped again, once the rest of marshal's work is gone.

**The largest, not the sum.** The waiting jobs take their turns, so only the largest needs its room at once.
Charged all together, a queue of urgent jobs is more than the machine, and no `spent` job could start while
new jobs, low ones too, borrowed the room it was refused. And where a `spent` job is held back though it fits,
no job of a lower level starts in that pass (`passable`), so none passes it. Jobs of its own level may: a
smaller, newer one can start in room the held job was refused. Holding those back too idled the machine (in
a replay a normal job's mean wait went from 30s to 197s).

Under another owner's reservation for the whole machine, one more thing is asked of it, as the owner's
jobs cannot stop it: **a job stopped three times starts once it fits with the room every waiting job of
the owner needs still free, and is not stopped again** (`sched.waitsForOwner`). Only the owner's jobs of
its level or a higher one count, and the room is judged with the borrowers each of those may stop gone. So with none of the owner's jobs waiting it starts wherever it
fits, and the machine is not idle. And as none of its level or a lower one starts in the way of a waiting
job of the owner, that job waits only for those already running when it came. They run side by side, so it waits no longer than one
such job takes. The owner's waiting jobs are summed here, where `roomBeside` takes the largest:
with the largest alone, such jobs could follow one another and keep the owner's second job waiting.
While it waits so, the job is passed over as if not there, preempting nothing and holding nothing back.
Before 0.6.21 it waited for the window to end: on 2026-12-23, an hour into a 12-hour reservation, 25 of
77 waiting jobs were parked for the other 11 hours, with 29G of the machine available.

Outside a reservation the job is not kept behind every blocked job, which held a long low-level job for
hours. The cost: a
waiting job J cannot take that room, so it may wait for one more of the jobs that were running before it
to end; `roomBeside` keeps J's room beside all such jobs together. A held job's WHY names
what it waits on: `preempted 3 times; waits while #20167 (rel0201) waits`, or, under a reservation at the bound,
`preempted 3 times; starts once it fits beside rel0201's 2 waiting jobs (31G)` (WHY kind `preempted`).
While it waits to run again, the WHY of a preempted job ends with the job it was stopped for, unless it
names it already: `blocked (needs 4.0G, 2.0G free); preempted for #20167`.

### 3.2a The soft CPU check

Memory is the only resource a job reserves. CPU is compressible: too many busy cores make every job
slower, but none fail. So the one CPU rule declares nothing and reserves nothing; it reads only what
marshal's running jobs are measured using:

```
coresBusy = Σ_{R marshal's own, running or stopping} (R.cores if R.cores ≥ 0 else cfg.cpuLimit)
cpuHeld(J) = cfg.cpuLimit > 0 and J.level ∈ {normal, low} and coresBusy ≥ cfg.cpuLimit
```

- **What counts.** `R.cores` is the cores R was last measured using (the job meter's current
  window over its last two 2s samples, `CpuMeter.now`, not the peak the CORES column shows). Until
  R's first measurement it is R's key's learned peak cores (`learn.coresOf`, or R's own peak so far
  where more); with nothing learned it is -1 and counts as the whole limit, so no normal or low job
  starts beside a job of unknown weight until it has been measured once (one measurement, about
  2s). Take-slot's runs count nothing: they are not marshal's.
- **Who it holds.** Normal and low jobs. Urgent and critical jobs ignore it. It never preempts and
  never evicts: a job over the limit runs on, and the jobs behind it simply wait.
- **Order.** It asks nothing of the job it holds, so when it holds the first eligible normal job it
  holds every normal and low job after it (I3, I4): no job starts as a borrower past it, and it
  starts first once cores free up. It preempts and nominates nothing; a nomination it already has
  stands while it would fit once the jobs already stopping are gone (I3a).
- **The overshoot.** A job just started has no measurement, so each start in a pass is counted at
  its job's `cores` (learned peak, or the whole limit), and a pass stops starting normal and low
  jobs once the count reaches the limit. The machine can pass the limit by at most the last job
  started, by its learned peak (with nothing learned, by what that one job uses until its first
  measurement), plus however far running jobs outrun what they were last measured or learned using;
  never by several unknown jobs started together. The learned peak is the highest 2s window of the
  key's recent runs, so the count errs high, holding the next start a little long rather than
  letting a burst through.
- **WHY.** `blocked (cpu: 19.2 of 18 cores busy)`, whyKind `cpu`. It is named after every memory
  reason (nomination, cannot fit, budget, machine): memory is the hard limit, and a job held by both
  says memory, so a new job's unmeasured first seconds do not flip every queued job's WHY. Where jobs are counted at the
  whole limit for want of a measurement, the figure counts the others and names them: `blocked (cpu:
  3.2 of 18 cores busy; #12 not measured yet)`. `marshal audit` counts first starts by the kind of
  WHY they waited with, `cpu` among them.
- **Config.** `cpu_limit`: a number of cores (`18`, `17.5`), by default the machine's logical cores;
  `"off"` turns the check off.

### 3.3 The live check

Accounting counts only marshal's jobs. The live check counts the rest of the machine (sessions,
IDEs, VMs):

```
live(J) = reading.pressure == normal
      and reading.available + returned(reading.returning)
          - pooled(running) ≥ J.resv + cfg.memFloor
```

`pooled` (3.3a) keeps room for what running jobs hold but have not yet touched.
`reading.returning` is what the jobs that ended since the reading was taken were last measured
using; the daemon drops each once a reading taken after its end arrives. With running jobs counted
gone (preemption, I6), `returned` of their measured memory is added the same way. The live check
can only refuse what accounting allows, never the reverse. `unknown` pressure (a reading that
fails) counts as `normal` for this rule but is shown in `status` and `top`; a guard that cannot read
the machine never holds the queue on a guess, as in 0.5. Defaults: `memFloor` 2G, `killFloor` 1G.

macOS raises its `warn` pressure level readily, so before the rule is wired in (item 1) the level is
sampled on the owner's machine over a working day. If `warn` holds for more than a small fraction of
the time while free memory is ample, the live check uses `critical` and the available-memory sum
alone on macOS, and the record says so.

### 3.3a The pooled room for untouched holds (owner, 2026-12-22)

```
untouched(R)    = max(0, hold(R) - measured(R))
pooled(running) = largest + (Σ untouched(R) - largest) × poolPercent / 100
                  largest = max untouched(R);  poolPercent = 50
```

The live check first kept every untouched hold whole, which assumes that every running job reaches
its hold at the same moment. Over 24h of real load jobs held 562 GiB-hours and used 198; 617 of the
1001 waits on the machine were for marshal's own untouched holds, with no eviction and 8 minutes of
`warn`. At one moment 26G was available, six jobs held 47G and used 19G, and 19 jobs waited on
`machine: 0 free`. So the room is pooled: the largest untouched hold in full, so whichever one job
grows to its hold finds its room above `memFloor`, and a share of the others. Where several grow at
once, eviction in danger (3.5) is the backstop, as for the booking (3.6a).

- **One rule, `sched.pooled`,** wherever untouched holds are counted: `fits` (so preemption's victims
  and nominations too), `room₀` for take-slot's runs, the WHY `blocked (machine: …)`, and the `kept`
  the event log records (3.7).
- **Monotone.** A job leaving never makes `pooled` larger. Where the largest, m₁, leaves, the next, m₂,
  is counted whole instead of in part, which adds less than the m₁ ≥ m₂ taken away. So a fit still
  only grows as jobs go, which `minimalVictims` rests on (I6).
- **Not pooled.** Room nominated for a waiting job is promised to it, and stays whole. So does
  what `roomBeside` (I7) takes for the running jobs not stopped again: that room must still be left once they grow.
- **The share is a judgement, still to be tuned from the log.** The 2237 jobs of one day were replayed
  through `decide` with shares of 100, 75, 50, 25 and 0 percent. The replay did not reproduce the day:
  with the 0.6.16 rules it gave 446 to 2719 hours of waiting, by its assumptions about CPU and
  returned memory, where the log has 198, and it put the machine under the floor for 85 to 175
  seconds where the log has no eviction. So its figures cannot set the share. What it shows of the
  direction, without the CPU check: 50 percent cut the waiting to about a fifth, with more evictions
  than 0.6.16 (26 to 34 against 14 to 18), and 25 percent had more evictions again (35 to 47). Half
  is kept until the log of real use says otherwise: `marshal audit`'s `protect` evictions and machine
  waits are what to judge it by.

### 3.3b What the budget counts (owner, 2026-12-22)

```
whole           = the running jobs not measured yet, and take-slot's runs
quiet           = the other running jobs whose memory is quiet                    // 3.3d
shared          = the rest
counted(running) = Σ held(whole) + Σ quietCharge(quiet) + Σ measured(shared) + pooled(shared)
```

With only the live check pooled, the budget became the limit: a minute after 0.6.17 started, 57G was
held of the 56G budget and 18G used, the machine had 29G available at normal pressure, and 61 jobs
waited as `blocked (needs 2.8G, 0 free)`. So the budget counts holds as the live check does.

- **What the budget still protects against.** The live check trusts a reading of the machine. Jobs
  started since that reading have touched nothing of it, and the live check keeps only a share of
  their holds, so a burst of starts could reserve far more than the machine has: with 56G available
  and no budget, 20 jobs of 4G submitted at once all start, 80G of them. A job not measured yet uses
  an unknown amount, so the budget counts its whole hold, and 14 start. Once measured, their use is
  in both sums. The budget also keeps `reserve` for the rest of the machine at moments when the rest
  happens to use little, and it is what polite mode lowers.
- **What it no longer promises.** The holds together may pass the budget (`status` shows `reserved`
  above it). Then the live check has judged that the machine has the memory, and eviction in danger
  (3.5) is the backstop where many jobs grow at once.
- **Kept whole.** A take-slot run counts `max(measured, default_mem)` as before, since marshal does not
  size it. An exclusive job is charged the whole budget, and runs alone, so its hold is the largest
  and counts in full.
- **Monotone,** as `pooled` is: a job leaving takes its use or its whole hold with it and never raises
  the rest. What a victim's going frees is the difference, which may be less than its hold.
- **One rule, `sched.counted`:** `fits` (so preemption and nominations), `room₀`'s side of the books,
  the WHYs `blocked (needs …)` and `polite: blocked …`, `status` and `top`, and the `counted` that a
  `started` or `waiting` event records, by which `marshal audit` judges a fit. In an older log the
  audit uses `holds`.

### 3.3c Quick jobs (proposed, 2026-12-22; at most two at once, the user, 2026-12-23)

`--quick` marks a job marshal stops at two minutes (`deadlines.QuickLimitMs`). A longer `--deadline`,
and `--exclusive`, are refused with it. The limit is kept, not guessed, so it bounds what the job can
delay, as an enforced time limit does for backfill (section 2).

- **It fits like any job.** Its memory and cores count, the live check and pressure apply, and in
  danger it is evicted as any job is.
- **It goes ahead of the other waiting jobs of its level** (`sched.inOrder`), and may start beside a
  waiting job of its level or a higher one. It never starts as a borrower and is never preempted: it
  ends by itself. This bends I3 and I4 by at most the limit and the kill grace.
- **At most two run at once** (config `quick_slots`, at least 1), over all owners and levels. Decided by
  the user 2026-12-23: without a limit "it's a free for all. we don't know how much memory future quick
  jobs will need". One beyond the limit waits with the WHY `both quick slots are taken` and keeps its
  place, but the pass goes on as if it were not there (`sched.withSlots`): it has no room nominated or
  kept for it, under a reservation too, preempts nothing, and holds back no job. Among the
  quick jobs of a level the owners take turns (`sched.quickInTurn`): a freed slot goes first to an owner
  with none running, but one whose room is nominated is ahead of them all, so that what was stopped for
  it is not wasted. With more running than the limit (it was lowered, and the daemon
  restarted) all go on, and none starts until fewer than the limit run.
- **The bound.** Each pass asks what would start or preempt were no quick job there, running or waiting
  (`sched.goesWithoutQuick`). Where the first blocked job would, its room is nominated for it. It then
  goes ahead of the quick jobs of its level (`sched.passOrder`) and none can take its room, so it waits
  only for the quick jobs already running. While it waits for others, quick jobs pass freely, as they
  delay nothing. Streams of 2G to 15G quick jobs, one every 1 to 119 seconds, are tested to delay a
  40G job by no more than one limit.
- **Against higher levels** the same holds: a quick normal job delays an urgent or critical one by at
  most its limit, once, and no further quick job starts in its room. A quick job never goes ahead of a
  higher level in the order.
- **No job is killed for a job that waits only for quick jobs**: they end sooner than the work
  a kill throws away could be done again. A quick job that waits may itself preempt as any job of its level may,
  and leaves the first other job of its level its own turn, so there
  may be a nomination for each of the two (I3a). It stops jobs only where it then fits beside the other
  waiting jobs of its level that would start without it, as those go first: where it cannot, it stops none and
  leaves them their room. Before 2026-12-24 it stopped jobs for room that the same pass promised to such a
  job, and again in the next pass: seven in four seconds, and it did not start.
- **What is not bounded.** Only the first blocked job is promised its room. A job that could merely
  borrow behind a blocked one has no such promise, and quick jobs may take that room first.
- **A kind known to run longer is refused** at submit, amend and rerun (`deadlines.quickUnfit`): a run
  of it was stopped at a deadline of the limit or longer with no clean run since, or at least three
  clean runs have a median over the limit. `--quick-anyway` insists.

### 3.3d Quiet jobs count for less (user, 2026-12-25; the definition proposed)

```
newPeak(R, m)  = m > p + max(5% of p, 64M)      p = the last new peak; the first measurement is one
quiet(R)       = watched for 15 minutes since the last new peak
quietCharge(R) = measured(R) + untouched(R) / 4                          // never below its use
```

Jobs given far more than they use kept others out: 67G held under a 56G budget, 27G measured, 27G of the
machine free and 59 jobs waiting. The pool (3.3a) still counts the largest untouched hold whole and half
of the others, however long nothing has touched them. So after 15 minutes without growth a job's
untouched hold leaves the pool and a quarter of it is counted. Where it grows after all, eviction in
danger (3.5) is the backstop, as for the pool.

- **Its hold, not its `--mem`.** The quarter is of `hold(R) − measured(R)`, as everywhere (3.3a). A
  settled job already holds less than it reserved (3.6), and a quarter of the rest of its `--mem` could
  be more than it counted before.
- **A new peak ends it at once,** in the pass after the measurement, and the 15 minutes start again. The
  noise allowed is measured from the last new peak, not from the last measurement, so a slow climb is a
  new peak each time it has added up to 5%. Use that falls and comes back is none.
- **Only watched time counts.** The time between two measurements is added up, and none of a gap over a
  minute, so a machine that slept has no quiet jobs by it. The watch is not in the state file: a
  restarted daemon starts from the run's highest measurement with no time watched, so no job is quiet
  for its first 15 minutes.
- **Only the budget.** The live check keeps `pooled` over every untouched hold, a quiet job's too. The
  eviction in danger, the memory limit and the runaway rule read what is measured, and `ls`, `held` and
  `reserved` show the same hold. Where the budget passes a job that the machine has no room for, it
  waits as `blocked (machine: …)`.
- **Never quiet:** an `--external` job, whose use cannot be measured; an `--exclusive` one, which is
  charged the whole budget; a job not measured yet and a take-slot run, counted whole (3.3b).
- **Still monotone,** as each quiet job is counted by itself: one leaving takes its charge with it. A job
  turning quiet never raises the count, as the pool counts at least half of what it holds untouched.
- **In a share** (reserve.avin) the owner's quiet jobs fill less of it, as its use is `counted` too.

### 3.4 Cases

- **Larger than the machine.** `--mem` above the budget is refused at submit (exit 2). A learned
  peak above the budget is capped at the budget: the job ran once, so it can run alone.
- **Larger than marshal could free now.** A `--mem` within the budget but above `room₀` (I3) at
  submit is accepted, and the client prints one line to stderr: `marshal: warning: --mem 40G is
  more than marshal could free now (at most 34G); job 21 waits until it fits`. The job waits with
  the WHY `cannot fit now (…)`, holding nothing back, until the memory outside marshal falls.
- **Critical needing the whole machine.** It heads the order. Nothing behind it starts except as a
  borrower. When the jobs above low that started before it end, the borrowers and the low jobs are
  preempted and it starts. Its wait is bounded by the deadlines of those jobs, and of the low ones already
  stopped `MaxStops` times, plus `preempt_grace`.
- **Two critical jobs.** First come, first served. The second may borrow room the first cannot use
  yet. If the first then needs that room, the second is preempted and starts again as soon as it
  fits beside the first, or beside what else runs while the first still waits.
- **Low jobs.** Low jobs borrow like any level. They are first among preemption victims, and an urgent or
  critical job that does not fit stops those it needs to, though they started normally and before it was
  submitted (I6). Each is stopped at most `MaxStops` times (I7), and only where the job then fits. They
  run at nice 19 (Linux: `cpu.weight` 1), and never age into normal. A low job may wait forever on a
  busy machine. That is its meaning, as with Slurm's scavenger QOS.
- **Reservations (owner, 2026-12-12).** `marshal reserve --owner o --for t` declares a window for
  one owner's work, such as a release. While it stands, every job of another owner that *starts*
  starts as a borrower: preemptible, marked so from its start, and shown as borrowing in `ls` and
  `top`. The reserving owner's jobs then preempt those of their own level or a lower one, whichever
  came first. So the
  machine stays busy in the gaps between a release's jobs, and a release job waits on another owner's
  job only where that one is of a higher level, ran before the window opened, or has been stopped
  `MaxStops` times already (3.2, I7). Jobs already running when the window opens are not borrowers and finish normally, but that an
  urgent or critical job of the owner stops low ones as it does outside a window. Another owner's job stops
  none of the owner's jobs but a borrower that started past it.
  A job the owner's work preempted borrows again wherever a new one would, until stopped `MaxStops` times. Precedent: Slurm reservations, made preemptible rather than
  exclusive. **No job that started normally is killed to make room, but a low one for an urgent or
  critical job** (open point 6): work that has taken time on the machine is worth keeping, and `--low`
  is how a job says it may be stopped.
- **Levels hold under a reservation (owner, 2026-12-24).** A job of the reserving owner stops no job of a
  higher level than its own (`borrowsFrom`), under one for the whole machine or for a share: critical,
  urgent, normal, low, as with none. The reservation decides between jobs of one level, and who takes free
  room first. An owner's job that such a borrower keeps out waits. It is nominated nothing, and stops no
  lower borrower either where that would not make it fit. Its WHY names whom it waits for
  (`sched.heldAbove`): `blocked (needs 9.0G, 2.0G free); waits for #42224 (sysl, urgent), of a higher level`.
  It holds back only jobs of its own level and lower ones (`holdsBack`, `keepingFrom`): one of a higher
  level takes its turn, borrows the unused share, and starts again after a stop as if the owner's job
  were not there. That is so also where the owner's job waits for cores or for a job from before the
  window, since it could not take the room back.

  **Proposed: higher-level borrowers keep entering while an owner's job waits.** So the wait of the
  owner's normal job has no bound while others keep the room full of urgent jobs, just as a normal job's has
  none behind urgent ones with no reservation. It starts the moment its room is free at once, before any
  other job is asked, so what can keep it out is a run of urgent borrowers that overlap. An owner whose work
  must not wait submits it `--urgent`, and then waits for critical borrowers alone. The alternative is to
  keep a waiting normal job's room from new urgent borrowers: its wait would be bounded by the longest
  borrower running when it came, but an urgent job would then stand behind a normal one, with room idle.
- **A share reserved (`reserve --mem`, 2026-12-23; `sched/reserve.avin`).** `--mem 20G` keeps 20G of the
  budget, and of the machine's memory, for the owner; the rest is scheduled as though there were no
  reservation. The pass has two parts. First come the owner's jobs that fit together, in their order, in
  what its running jobs leave of the share (`takenFirst`); they stop borrowers of no higher level than
  their own, as under a whole-machine reservation. Then every other job, the owner's further ones among them, by the plain rules: a share
  job that waits makes no borrower of them and takes no turn. What the share still keeps is charged to
  other owners' jobs (`keptFrom`). One that does not fit in the rest starts in what the owner leaves
  unused, as a borrower the owner's share jobs of its level or a higher one may stop; the room of the
  owner's waiting jobs of those levels is not lent to it. Another owner's urgent job stops a low
  job of the owner only where it then fits beside the room the share gets back (`victimsOn`). One larger
  than the whole rest (`pastRest`) can
  start only so, and holds back nothing while it waits, but that a job of a lower level stopped `MaxStops` times leaves it
  the room it needs beside the share (`lentNeed`, I7). That is judged with every job outside the share
  gone, by the budget less the share and by the machine's memory (`besideShare`):

  ```
  used = min(share, Σ measured(the owner's running jobs))
  room = available + returned(measured of marshal's jobs) - returned(used) - (share - used) - memFloor
  ```

  `available` is already short of what the owner's jobs use, so only the rest of the share is taken off
  it. What they hold and have not touched is still available, and is part of that rest. What they use
  stays the owner's when they end, so none of it is counted as coming back; what they use beyond the
  share is, like any other job's. The live check of a start needs no such term: it keeps the pooled room
  of the owner's jobs, and `keptFrom` adds only what the share has left once they are `counted`, which
  is what they use and that same room. A job stopped `MaxStops` times that starts in
  the unused share is not stopped again, so the owner may wait for it, as above. `reserve` given again
  for the same owner changes the reservation in place; without `--mem`, or with the whole budget or
  more, it is for the whole machine.
- **Another owner's job makes itself room in what a share lends (2026-12-24).** One that nothing it may stop
  makes fit in the rest, one larger than the rest included, stops the borrowers of a lower level than its own (and,
  urgent or critical, low jobs) that are in its way in what the owner leaves unused, and starts there as a
  borrower (`lentVictims`); one such job larger than the rest does so a pass, the first in the order that can. While the jobs it stopped end,
  the room nominated for it is partly the share's: it leaves free what the owner's waiting jobs of its level or a
  higher one need, and an owner's job of a lower level that comes then waits for it as for any borrower above it. So
  `--urgent` waits for no normal work that borrowed after it came, but the owner's that fills the share. Before, a job larger
  than the rest had no turn at all, and which jobs those were changed with every reading of the machine.
  The owner's jobs beyond its share are borrowers like any other: they may be stopped, the least work lost first,
  while its others are still counted at the whole share (`insideShare`). Those that fill the share are not, as
  their room would go back to the share. Nor are jobs, borrowers or not, that ran before the job was submitted.
- **The machine for one owner alone (`reserve --alone`, owner, 2026-12-24).** While such a reservation
  stands no job of another owner starts, not even as a borrower and not even with room free
  (`sched.barred`). A borrower gives its memory back when it is stopped, but takes processors from the
  owner's work until then. A reservation without `--alone` is unaffected.
  - *The pass.* `decide` goes as if no other owner's job waited, critical, urgent and `--quick` ones
    included. None starts, preempts, keeps a nomination or holds back a job of the owner. They stay
    queued in their places, so the first pass after the end (`--for` over, `unreserve`, or `reserve` again
    without `--alone`) takes them by the usual rules. Nothing is stopped to clear the machine; the owner's
    jobs are admitted, and may preempt, as under a plain reservation of the whole machine.
  - *Beside other rules.* `hold`, `pause` and `--after` keep a job as ever, and its WHY names them first.
    Another owner's `--exclusive` job that already runs has the machine until it ends; one that waits
    holds up nothing. `amend` changes a waiting job in its place, and no level it is given starts it. The
    time a job is kept out does not count toward the 30 minutes after which it may stop a borrower that
    has run long (`keptOut`, `spared`), so the queue does not stop long work the moment the reservation ends.
  - *What is said.* The WHY is `the machine is reserved for avin alone, 3h12m left`, of the kind
    `reserved`. It comes before pressure and room, as neither would start the job. It counts whole
    minutes, so the saved state changes for it once a minute at most. The submitter is told the same on
    standard error. The audit takes a start past such a job as by design, not as an order problem.
  - *Refused with `--mem`,* as the whole machine is what it means. It is saved with the reservation and
    stands after a restart. take-slot's runs are not marshal's to start, so it does not hold them;
    marshal's ticket in take-slot's queue stays that of its first waiting job (`wantedTicket`), whoever
    owns it.
- **Exclusive.** `--exclusive` reserves the whole budget and starts only when nothing runs; while
  it runs nothing starts. It is ordered like any job of its level, so a normal exclusive job waits
  behind urgent work and ahead of later normal work.
- **Quiet load, for benchmarks.** `--exclusive` keeps marshal's other jobs away but cannot see load
  from outside marshal: benchmarks taken at load averages of 16 to 26 were worthless. `--quiet-load
  auto|<n>` (with `--exclusive` only; without it the job is refused, since only an exclusive job
  keeps marshal's own jobs from adding the load it waited out) puts a **quiet gate** before the
  start:
  - *When.* The gate is reached in the pass where the job would otherwise start: for an exclusive
    job, once marshal's other jobs and take-slot's runs have drained and it fits. `decide` then
    answers `awaitQuiet(J)` instead of `start(J)` and starts nothing after J in that pass (3.2): the
    jobs behind it **are held back**, as they would only add load. A job ahead of it in the order
    still starts first, as always; J then no longer fits, leaves the gate, and its wait starts afresh
    when it comes back, so each stretch of waiting is bounded. A held job, a paused queue or a job
    that starts beside it also take J off the gate.
  - *Quiet.* The gate opens once the 1-minute load average, read at every measurement (2s), has
    stayed under the threshold for `quiet_settle` (30s; config). The load average is already an
    exponential average over about a minute, so half of that below the line means the machine has
    gone quiet, not that a gap between two compile steps went past; more would only stall the queue
    longer. `auto` is one load per performance core (`hw.perflevel0.physicalcpu`; half the logical
    processors where there are no performance levels; at least 2): benchmarks run on the performance
    cores, macOS keeps background work on the efficiency cores, and an idle Mac's load sits at about
    2 to 4, so the line is well above an idle machine and well below the loads that spoiled the
    benchmarks. An explicit number is allowed.
  - *The bound.* `--quiet-wait` (10m by default) is the longest J waits. After it J starts anyway,
    and its run is noisy. A load that cannot be read opens the gate at once (a guard that cannot read
    the machine never holds the queue on a guess, 3.3), and a run whose load is never read is noisy.
  - *WHY.* While it waits: `waiting for quiet (load 18.2 > 6, 3m of 10m)`, or, while it settles,
    `waiting for quiet (load 4.2 < 6 for 12s of 30s, 1m12s of 10m)`. The jobs behind it read
    `behind #J`.
  - *The run's load.* At every measurement of the run the load is sampled; the job keeps min, mean
    and max on its record (`load` in `ls --json`, `status <id> --json` and the ended event). What the
    job adds itself is taken away by damping its own busy cores with the load average's own
    one-minute time constant, so a benchmark that keeps eight cores busy is not judged by its own
    eight; what is left is the **other load**. The run is **noisy** where the other load's mean or
    maximum went over the threshold (the maximum of a damped average is at least its mean, so the
    rule is the maximum; the mean is named where it is over too), where it started at the end of its
    wait, or where the load was never read. Otherwise it is quiet. The verdict is an ended job's WHY
    (`noisy: other load mean 9.1 > 6`, `quiet: other load max 2.1, at most 6`), the end of `run`'s and
    `status <id>`'s line, and the last line of its log: `marshal: load during run min/mean/max =
    3.1/7.9/11.2 (other load mean/max 1.2/2.0, threshold 6); quiet`. A job that runs more threads
    than it has cores counts the excess as other load.
  - *Restarts.* The run's record is in the saved state and survives a restart; the wait at the gate
    does not, and starts afresh.
- **Pressure versus reservations.** Accounting may say yes while the live check says no, when
  something outside marshal holds memory. The job then waits as `blocked (machine: 6G free)`.
  Preemption for it counts a quarter of its victims' measured memory as freed (`returned`, I6).

### 3.5 A running job over its reservation; eviction

A job may use more than it holds. Admission charges it `held = max(hold, measured)` at once, so
new starts see the real figure; `hold` is its reservation, or, for a job sizing itself in its run
(given a `--mem`, learned or defaulted), less once it has settled (3.6). Kubernetes behaves the same
way for a pod over its request. What happens next depends on the platform:

- **Linux with cgroups.** Each job has `memory.max = min(budget, max(2 × resv, resv + 8G))` once its
  reservation is learned (just `budget` while it is a default or given), and `memory.oom.group = 1`.
  marshal's own subtree has `memory.max = budget`. A runaway job is OOM-killed whole by the kernel;
  its `memory.events` `oom_kill` count makes the outcome `oom`. Inside marshal's subtree the kernel
  picks its victim, which `oom_score_adj` steers: low 1000, normal 500, urgent 200, critical 0.
- **Every platform, by marshal: eviction in danger (owner, 2026-12-14).** The machine is in
  danger when pressure is `critical`, available memory is below `kill_floor`, or pressure is `warn`
  with available memory below `mem_floor`. Each pass in danger (marshal samples every second or
  two) works out the shortfall, `max(mem_floor − available, 1 byte)`, less what the jobs already
  stopping are measured using (they are on their way out; while they cover it, nothing more goes).
  `protectionVictims` then takes marshal's own jobs that are not stopping and are measured using
  something, **youngest first** (the latest start: the least work lost), the shortest run of them
  whose measured use covers the rest, then spares again, in reverse, each whose survival still
  leaves it covered. Critical jobs are taken (the same way) only where every other candidate together
  cannot cover it, and then every other candidate goes; where even all of marshal's jobs cannot
  cover it, all go. take-slot's runs are never taken. Level does not order the others: a young urgent
  job goes before an old low one, since the old one has more work to lose. After a round nothing
  more is evicted for `evict_interval` (10s), so the kernel can reclaim and the reading catch up.
  systemd-oomd waits the same way after acting. The rule replaced 0.6's over-reservation-first
  ranking (`evictOne`), which could not hold once jobs are booked below their peaks (3.6a): every
  booked job is "over" in its busy moments. An eviction's grace (SIGTERM to SIGKILL) is
  `preempt_grace`, at most 5s: in danger the machine cannot wait 15s, and a young victim has little
  to save. Its `stopping` event says `cause: protect` (3.7).
- **macOS** has only the second layer. Jetsam may kill a process outside marshal before marshal's
  next 2s sample, and nothing stops a job between samples.

An evicted job is requeued in its place, with the stop counted and its reservation raised to
`peak × 1.25` where that is more, up to `MaxStops` (3) evictions; the next ends it for good (outcome
`evicted`). It was evicted to protect the machine, not for a fault of its own, so one eviction is
not the end of it. A job that sized itself in its run (3.6, 3.6a) is `Fixed` from then on (`resvFrom`
`evicted`): its next run is admitted at its whole reservation, not at a booking, so it does not
restart straight back into the squeeze but waits until its whole reservation (its learned figure,
at least its peak and a quarter) passes the live check. While it waits for memory its WHY says so:
`evicted under memory pressure after 12s; waits until its 3.0G fits: blocked (machine: 2.5G free)`.
An `oom` job is requeued once the same way; a second OOM ends it (outcome `oom`).

### 3.6 In-run sizing: what a running job holds

Added after 0.6.0 shipped (owner, 2026-12-12). With nothing learned yet, every job reserved
`default_mem` (8G) for its whole run. On the owner's machine an hour after a fresh start, jobs that
had peaked at 8.5M to 1.9G each held 8G, the books (and polite's 17G cap) were full at 16G held
against 1.6G measured, and six jobs queued beside 36G of free memory. So the amount a running job
holds in the books, `hold(R)`, is no longer fixed at its start. This is Borg Autopilot's approach:
size a running task from what it is measured using, not from its request.

**Learned jobs too (owner, 2026-12-12).** At first only unlearned jobs settled; a learned job held
`max(resv, measured)` all its run. Live, two sysl `filtered-test` jobs then held 24G + 20G against
0.9G measured while 21 jobs waited: a learned reservation is sized for the key's big runs, and most
runs of a broad kind are far smaller. So a learned job settles the same way, and its learned
reservation becomes what it holds before it settles and the most it holds after.

```
sizing(R) = Fixed            --external, --exclusive, evicted before
          | Settling         reserved its --mem, default_mem or what its key learned (own or
                             family); not yet settled
          | Settled(p, cap)  settled with peak p; cap = its --mem or learned reservation, 0 (none)
                             for a defaulted one
hold(R)   = Fixed, Settling  : resv(R)                     // the given, default or learned figure
            Settled(_, cap)  : min(max(peak(R) × 2, 1G), cap if cap > 0)   // peak so far: only rises
basis(R)  = Settled(p, cap)  : min(max(p × 2, 1G), cap if cap > 0)   // what it held when it settled
            otherwise        : resv(R)
held(R)   = max(hold(R), measured(R))                       // what I1 charges
```

- **Settling.** A job settles at the first 2s sample when it has run for the settle window
  (`settle_window`, 30s), has at least four samples, and its peak so far is above zero and no more
  than 10% above its peak three samples earlier. Until then it holds its reservation (the default,
  or what its key learned); a job whose peak is still rising keeps holding it.
- **Settled.** From the settle point it holds twice its peak so far, at least 1G; for a well-known
  kind (its own record counts at least 5 runs and its peaks are not spread-flagged, 3.5) it holds 1.1
  times its peak, nothing added. That figure follows the peak upward and never falls; the settle
  point is the only time a hold falls. A job given a `--mem` never holds more than it: the size is a
  ceiling and a first estimate (owner, 2026-12-22; it was held as given all the run, and 5 of 6
  running jobs had one). A learned job's hold never goes above its learned
  reservation: its key's runs say it may need that much, so past it the job is charged what it
  measures (`held`), as any job over its reservation is. A defaulted job's hold has no cap: the
  default says nothing of its size. Freed room lets queued jobs
  start on the next pass (a measurement runs one), with I1, I2, I4 and the live check unchanged:
  admission still asks for live available memory plus `memFloor`, the live check keeps
  `hold(R) − measured(R)` for each running job, and nothing starts under pressure.
- **Fixed.** An external reservation, whose work marshal cannot measure, and that of a job evicted
  before hold exactly what they reserved at start, and a job over its reservation is charged
  `measured` as in 3.5 (`held = max(resv, measured)`). An
  exclusive job is charged the whole budget as before.
- **Polite** (`marshal polite`) is the budget in `accounting`, so it caps what running jobs are
  counted at (3.3b), not the start-time placeholders. Its WHY reads `polite: blocked (needs 8.0G; 12G
  of the 17G polite budget in use)`.
- **Shown.** `ls` and `top` show a running job's hold as RESV, with `?` after it while a defaulted
  job settles (`8.0G?`); the protocol's `resvFrom` is `settling` while a defaulted job settles,
  stays `given`, `learned` or `family` while such a one does (it holds that size), and is `settled`
  once either has. `status`'s `held`
  is `Σ held(R)`, its `reserved` `Σ hold(R)`, and its `counted` what counts against the budget (3.3b). The settle point is an event, `settled`.
- **Safety net.** The one 3.5 already has. A settled job that outgrows memory brings danger, and
  eviction (youngest first) handles it. A settled job "grew after settling" when it measures more
  than it held at its settle point (`basis`). A defaulted job that had settled is requeued with `peak × 1.25` (at least 1G, even below the default:
  its size was measured); one evicted before it settled, and a given or learned one, with the larger of that and
  its reservation, since evictions take the young, whose peak so far says little. All
  are `Fixed` from then on. Each preemption or eviction of a settled job that had grown past its
  `basis` is marked on its `stopping` event (`grew_after_settling`), and `marshal audit` counts
  them under disruption (`settled then grew: preempted N, evicted M`; JSON
  `settled_grew_preempted`, `settled_grew_evicted`): the cost of settling, visible.
- **Trade-off.** A job that is small for a long time and spikes late can cause an eviction while its
  key is unlearned: it is admitted beside others on its small figure, and the spike lands on a full
  machine. Eviction takes the youngest jobs that cover the shortfall, the spiker among them only
  where it is young enough or needed; once requeued it reserves the spike, and its run teaches its
  key. Holding 8G for every
  unlearned job for its whole run cost an idle machine every day. For a learned job the same late
  spike can recur on every big run of a broad kind (the cap bounds what it holds, not what it uses);
  the audit count says how often, and a kind that pays it often is one the spread flag (4.1)
  suggests splitting.

### 3.6a Booking below the peak: well-known kinds (owner, 2026-12-14)

Over 48h of real load jobs held 684 GiB-hours of memory and used 175 (measured). A `fettle/test` run
held about 4.2G all its 8 minutes against a 2.1G peak and a 0.8G average; 516 starts waited on the
live check, which keeps every running job's held-but-untouched memory, while one 18s pressure
period and no eviction came in the same 48h. So a job of a well-known kind is admitted, and held,
below its peak, and eviction in danger (3.5) is the backstop. There is no dry run.

```
learned per key: avgs   each counted run's average use: its measured memory over the time it was
                        measured (none where a daemon restart lost over half the run)   (4.2)
book(key) = avg + (peak − avg) / 2,   avg = p90 of the last 10 averages,
                                      peak = p90 of the last 10 peaks (an avg above it counts as it)
            rounded up to 256M, at most the key's reservation
sizing(R) = Booked(book)   a well-known kind (its own record: >= 5 counted runs, peaks not
                           spread-flagged) with at least one average learned, not --external
                           or --exclusive, reserving from its own record or its --mem
admitted at: book          (the queued job's resv the core sees; accounting and live check)
            with a --mem, at most the --mem
hold(R)   = max(book, measured(R) × 1.1)   // never below what it uses now; follows it up and down
            with a --mem, at most the --mem; over that it is charged what it measures (`held`)
```

- **Who is booked.** Only a job reserving from its own key's record (`resvFrom` `learned`) or its
  `--mem` (`given`) whose key is well known (`learn.wellKnown`, the same test as the 1.1× settled hold of 3.6) and has averages.
  Unlearned, defaulted, family's, `--external`, `--exclusive`, spread-flagged and evicted
  jobs keep the sizing of 3.6 exactly. A well-known kind without averages yet (its record predates
  them) settles at 1.1× its peak (3.6) until a counted run teaches one.
- **No settling.** A booked job does not settle: its kind's runs already say what it uses. The
  booking supersedes the 1.1× settled hold for the kinds that have it.
- **Accounting.** `fits` and `held` take `hold(R)`, so the live check's untouched memory for a
  booked job is `hold − measured`, at least a tenth of its use and at most `book`. I1, I3, I4, I6
  and the nominations are unchanged: they read `held` and the queued job's `resv`, which for a
  booked job is its booking. A nomination is the booking of the job it is for.
- **Statistic.** The p90 over the last 10 runs, as the reservation already uses (4.2), for both
  figures: one heavy run in ten moves each a tenth of its excess, and a kind whose runs vary keeps
  more of its peak. Halfway between them is the owner's rule: the job usually uses well under the
  booking, and its busy minutes take the rest from the floor and from other jobs' untouched holds.
- **Shown.** `resvFrom` is `booked` for a booked job, queued or running; RESV is its booking or its
  hold. `marshal audit` counts what the bet costs: the evictions in danger (kill cause `protect`),
  their jobs and the run time they lost (3.7).
- **Saved state.** `Job.book` (0 none) and `Job.evictedRanMs` default when absent, so a state file
  from before reads strictly; a queued job given a `--mem` by a version that did not book it is
  booked as it is taken over (`resumedBook`), and a running one settles; the learned file keeps version 7 and reads a key without `avgs` as
  none learned.

### 3.6b Lowering a running job (user, 2026-12-25; the details proposed)

`amend <id> --mem <size>` on a running job lowers its reservation, so a size guessed too high is given
back without losing the work. The pass after it offers the room to the waiting jobs.

- **Only down, and not below its use.** What it has is `max(resv(R), hold(R))`: a job with no `--mem` may
  hold more than it reserved. More than that, or less than its last measurement, is refused with both
  figures and changes nothing. So is any size before the first measurement (after a daemon restart too),
  as its use is not known.
- **What it does.** The size becomes its `--mem`: the most it holds from then on (3.6), and a booking
  (3.6a) above it comes down to it. No figure of its hold rises. A job that already holds less frees
  nothing now, but can no longer grow into the rest.
- **`--mem learned`** is the same with the learned size: refused where that is more, or less than it
  uses. It is refused too where nothing is learned of the kind: without a `--mem` such a job holds twice
  its peak with no ceiling, so dropping it could raise the hold.
- **`--external`** keeps its size, as its use cannot be measured. A job already being stopped for good is
  refused, as for a new deadline.
- **Its next run** (after a preemption) and `rerun` take the lowered size, as they take any amended one.
- *Alternative.* Letting it go below the present use: the job would be charged its use anyway (`held`), so
  the size would say nothing true.

### 3.7 What the event log records for the audit

The audit (`marshal audit`) can explain a wait, a kill or an order problem only from what the log
says, so the daemon logs the numbers it decided by and who caused each end, not only the outcomes.

- **`sample`**, every 10 seconds (at the first measurement after the interval): `available`,
  `pressure`, `swap`, `compressed` and `file_cache` (the part of `available` that is file cache the
  kernel would drop, 6.2) (bytes; -1 unread), `holds` (what marshal's running jobs hold in
  the books), `used` (what they are measured using), `outside` (the machine's memory less
  `available` and less `used`, never negative; -1 where it cannot be told) and `jobs`, `[[id, bytes],
  …]` for each running job. About 200 bytes and 20 per job: some 2 MB a day. Swap is
  `vm.swapusage`; compressed memory is `compressor_page_count` of `vm_statistics64`.
- **`waiting`**, written when the WHY's kind changes, carries the members a `started` event carries
  for admission (`budget`, `holds`, `counted` (3.3b), `untouched`, `kept` (3.3a), `nominated`, `available`, `pressure`, `mem_floor`,
  `disk_ok`) beside `why_kind`.
- **`preempted`**, and the `stopping` before it (whose `why` is `preempted`), has `by`, the id of the job the
  pass preempted it for. Audit reports a `stopping` that no rule allows (`may not stop it`, I6; JSON
  `wrong_stops`): of a quick job, or of one that started normally unless it is low and `by` urgent or
  critical. **`killed`** has `cause`
  (`kill`: `marshal kill <id>` or `top`; `kill_many`: `--owner`, `--description`, `--all`; `stop_force`:
  `stop --force`; `terminated`: the daemon told to end; `restart`: a stop begun before a restart),
  `was` (the state it was killed in: `queued`, `held`, `waiting`, `running`, `stopping`) and `by_pid`,
  the pid of the asking `marshal` process for the first two (the requests carry it as `by`). A job
  that never ran, or that `stop --force` or a TERM ended, has code 0 because there was no process
  status to report; one killed while running takes its process's status. Killing a `marshal run`
  client does not kill its job, so there is no such cause.
- **`stopping`** of a job evicted in danger (3.5) has `why: evicted` and `cause: protect`. The
  audit's kills section counts these protection kills, their jobs and the run time they lost (the
  stop's time less the run's `startedAt`): `protect: 3 evicted in danger (jobs 12, 14, 15), 1m lost`
  (JSON `kills.protect`: `count`, `jobs`, `lost_ms`). A requeued victim's `evicted` event carries
  its run's `mem_seconds` and `hold_seconds` as before.
- **`started`** has `passed_over`: `[{id, why_kind}]` for each job that was eligible, came ahead of
  the starter (a higher level, or the same level and an earlier submission) and stayed queued in the
  same pass, earliest first, at most 50; `why_kind` is that of the WHY the job showed when the pass
  began, `none` if it had none. The list is present (possibly empty) on every start of this daemon, so
  an audit can tell "not passed over" from an older log.
- **Rotation.** When `events.v7.jsonl` reaches 64 MB it is renamed to `events.v7.1.jsonl`, replacing
  any older one, and a new file starts. Only `marshal audit` reads the rotated file.

The audit falls back to what it said before for any event without these members.

## 4. Learning

### 4.1 Key

**Final (owner, 2026-12-12): learning is keyed on owner + kind.** A job is described by three names,
each with one purpose:

- **owner**: the project or release the work is for (`sysl`, `fettle`). It is what `kill --owner`
  and `reserve` act on, and it scopes kinds: `sysl/compiler-gate` and `fettle/compiler-gate` are
  different things.
- **kind**: a fine-grained, free-form category of work, chosen by the submitter and stable across
  runs (`compiler-gate`, `stage2-build`, `train`, `emit-tests`). It is what marshal learns from. It
  is not a fixed list, and it carries no built-in defaults. 0.5's kinds failed by being a handful of
  coarse names (`test`, `build`) with one average each.
- **label**: a readable description of this one run (`ip3 helpers, 4 files`). It may differ every
  run, and it is never learned from.

The key is `owner + "/" + kind` when a kind is given. Otherwise it is `signature + "\n" + place`,
where:

Precedents: LSF application profiles (a named category per type of work, carrying its resource
needs), Borg Autopilot (resources learned per named job), and the Slurm prediction tools that key
on account and job name. Neither the exact command nor a coarse category works. Agents' throwaway
scripts make every command new, and a coarse category averages unlike work together.

Helping submitters converge (the names only help if they are reused):

- Submitting a kind marshal has not seen for that owner prints, on stderr, `new kind "ip3-group"
  for owner sysl (reserving 8G until learned); known: compiler-gate 21G ~6m, train 17G ~25m, …`, and a second line: same work? reuse its kind; a different size? use kind/sub.
- `marshal kinds [--owner o]` lists each learned kind with its reservation, typical duration, run
  count and spread.
- A kind whose recent peaks spread widely (over at least 5 of the last 10 runs, the highest at
  least 4× the lowest and at least 2G above it) is flagged in both places: `kind gate varies 1–21G:
  split it?`. Until it is split, its reservation follows the high end (4.2) and its runs settle
  below it (3.6), so a mixed kind wastes room only until each run settles, and is never unsafe.
  The rule was first "the highest more than 3× the median", and it never fired on the owner's
  machine: a broad kind's small runs are the minority, so its median sits near its high end.
  avin/filtered-test's last ten peaks ran from 0.7G to 6.9G (10×) with a median of 2.6G, so
  max/median was 2.7. Against the lowest it fires on such a kind; the 2G gap keeps it quiet for a
  small kind (turbine/test, 0.2G to 1.6G), whose high end costs too little room to split for.
- `marshal --help` opens with "How to submit a job so marshal learns it": one kind, one size, and a
  kind flagged `varies … split it?` is split into subcategories; `--owner` is the project; `--kind` names the
  type of work, the same kind for the same work every time; start a new kind only when the size
  really differs (`gate-full` versus `gate-one-file`); `--label` describes this run for people,
  and anything instance-specific (a ticket, a branch, a file list) goes there, never in the kind.

**Subcategories (owner, 2026-12-12).** A kind may have one `/` level: `gate/full`, `gate/one-file`.
There is no new flag, and deeper levels are refused.

- Each subcategory learns on its own key (`sysl/gate/one-file`), and only there. The parent's own
  record (`sysl/gate`) holds only the runs submitted with the bare parent kind, so its reservation,
  deadline, typical duration, run count, spread flag and well-known status come from those runs
  alone (owner, 2026-12-16): one heavy subcategory run no longer raises every bare-parent job.
- A parent and its subcategories are a **family**. A member with nothing of its own learned (a
  subcategory not seen before, or a parent only ever run as its subcategories) starts from the
  family's high end: the highest recent peak among the parent's own runs and every subcategory's,
  × 1.25 and at least 512M more, and the family's longest recent successful duration for the
  deadline, not from `default_mem`. It is the family's work, so the family's high end is a safe
  upper bound: it can over-reserve, and it settles below it in its run (3.6). After its first
  counted run it uses its own record, and from then on no other member's record decides its own
  reservation. It never takes an average.
- With no family record at all, it starts from the defaults.
- The spread flag on a parent suggests a subcategory: `kind gate varies 1–21G: split it (gate/…)?`.
  `marshal kinds` lists subcategories indented under their parent.

For a job without a kind:

- **signature** is the argv exactly, joined with NUL. There is no normalising of numbers, and no
  script stripping.
- **place** is where the job ran. Inside a git repository it is the repository's identity (the
  absolute path of `git rev-parse --git-common-dir`) plus the path within the worktree. Outside one
  it is the absolute canonical directory. So `~/dev/sysl-lang/sysl-fix-x/compiler` and
  `~/dev/sysl-lang/sysl/compiler` share a key. The same command at the same place in the same
  repository is the same work, and agents work in fresh worktrees. Keyed on the raw directory,
  nearly every agent job would be never-seen. This is the one deliberate widening of "exact
  directory", and it is listed in section 10.

### 4.2 What is learned, and for what

| Learned | From | Used for |
| --- | --- | --- |
| peak memory | each run's measured peak (5.1) | the reservation: admission |
| peak cores (p90 of 2s samples) | CPU time deltas | display (`top`, `ls`), and what the soft CPU check counts a job using until its first measurement (3.2a) |
| average memory | counted runs' measured memory over their run time | with the peaks, the booking of a well-known kind (3.6a) |
| duration | successful runs' wall time | ETA display and the learned deadline only |

At most 20 entries are kept per key. A run counts if it ended by exiting, at any exit status, after
at least 10s. A run that was killed, preempted, evicted or timed out gives only a lower bound: its
peak is recorded only when it is above the current reservation.

**Short runs (2026-12-23).** The daemon measures every 2s, and a run under 10s did not count, so a kind
whose runs all end in a moment (`avin fmt`, about 100ms) learned nothing and reserved `default_mem` for
ever. A run that exited 0 in under 10s is now a short run. While its key has no peak, its measured peak
is kept, 0 for a run that ended within 4s (two measuring intervals) unmeasured; a longer run without a
measurement is one marshal could not measure, and teaches nothing. A short run that failed teaches
nothing either.

- **5 short runs reserve 1G**, or `default_mem` where that is less. Five is what makes a kind well
  known: one unmeasured run is weak evidence. 1G is what a single measured run of next to nothing
  reserves (max + 1G) and the least a settled job holds, so it claims no more than a measurement would.
- **A measured short run raises that**: of the last 10, the highest × 1.25 and at least 512M more, from
  the first such run where it is above what the key would reserve.
- **One measured run outweighs them.** The first counted peak (or a stopped run's above the reservation)
  replaces the short runs, keeping before it the highest of them if that is higher. From then on a
  short run is recorded only as a peak above the reservation, so a kind that is sometimes long is never
  sized down by its short runs. Until that first peak, a long run over its 1G is charged what it
  measures (3.5).
- **Better, and not possible yet:** the resident high-water mark `wait4` reports for a reaped child
  (`ru_maxrss`). avin's `process.waitPidCpu` calls `wait4` but answers with the CPU time only.

**Reservation.** For `n` usable peaks among the last 10:

```
n = 0      : default_mem (8G)                     // never borrowed from another key; or from short runs, above
n in 1..2  : max(peaks) × 1.5, at least max + 1G
n in 3..4  : max(peaks) × 1.25, at least max + 512M
n ≥ 5      : p90(peaks) × 1.25, at least p90 + 512M
then       : rounded up to 256M, capped at budget; --mem replaces it for this job

p90(xs)    : sorted s, position 0.9 × (n − 1), linear between the two closest ranks
```

**Why p90 of the last 10, from five runs (owner, 2026-12-12).** The rule was the max of the last
ten, on the ground that an under-reservation costs far more than an over-reservation. Live, one big
run then set a broad kind's reservation for ten runs: avin/filtered-test learned 6.9G and held 8.3G
for runs whose median peak was 2.6G (p90 below reserves 6.5G; settling, 3.6, does the rest). Two
things changed what an under-reservation costs. A learned job now settles in its run (3.6), so its
reservation is what it holds for its first 30s and the most it holds after, not what it holds all
run; and a job over its hold is charged what it measures (3.5), and what
it brings in the worst case is an eviction in danger (3.5), which the audit counts. So the reservation is a high
percentile, as Autopilot's is, with the same 1.25 margin:

- p90 by linear interpolation over the last 10 (the same window as before, so a real change in a
  kind's size takes effect as fast). Of ten peaks it is the ninth plus a tenth of the way to the
  highest: one outlier in ten adds a tenth of its excess (nine 1G runs and one 20G reserve 3.75G,
  not 25G); two outliers in ten set it near their size, since two in ten is the kind's real high
  end, not an accident.
- Nearest-rank p90 was rejected: of ten values it is just the ninth, and below ten it is the max,
  so it would change nothing for most kinds and then fall off a step at the tenth run.
- A key with fewer than five peaks stays on its highest: of three or four values a percentile is
  mostly one run's figure anyway, and a new key's few runs are where an under-reservation is likeliest.
  Of five, p90 is the fourth plus 60% of the way to the highest, still close to it.

**Self-correction.** A measured peak above the reservation does three things at once: it raises
the live charge (3.5), it is recorded as a lower bound even if the run is later killed, and so the
next run of the key reserves more (with fewer than five peaks at least `peak × 1.25`; from five,
as the peak moves the 90th percentile). **Within a run** (3.6), a job holds its
reservation (its `--mem`, `default_mem`, or what its key learned) only until its peak settles (30s, and under
10% growth over the last three samples), then `max(peak × 2, 1G)`, following the peak upward and,
for a given or learned job, at most its reservation; external reservations are held unchanged. Downward, the reservation falls as old peaks leave the 10-run window. Among ten runs a
single spike counts a tenth of its excess, and it is forgotten after 10 runs; a real drop takes
effect after 10 runs. `--external` jobs reserve exactly `--mem` and are never learned.

## 5. Deadlines

```
deadline(J) = J.given                                       // --deadline
           ?: n ≥ 3: max(10m, 3 × median(d), 1.5 × max(d))  // d: last 10 successful durations
           ?: n in 1..2: max(30m, 4 × max(d))
           ?: default_deadline (2h)
after a timeout of this key: next deadline ≥ 1.5 × the deadline hit, until a success; at most 24h
```

The duration only ever sets this limit and the ETA. Nothing else reads it (I5).

**What kills, and when.** The daemon's deadline timer is the only time-based killer. At the
deadline it takes a stack sample (6.1), sends SIGTERM to the whole job, and sends SIGKILL after
`kill_grace` (30s). The outcome is `timeout`. `--quiet-timeout` kills the same way when the log has
been silent for that long (outcome `quiet`). The other killers are preemption (3.2), eviction and
OOM (3.5), the memory limit (5.2), a runaway's stop (5.3) and `marshal kill`. Each is a distinct
outcome in events and history.

### 5.1 What a command leaves running (proposed)

When the command's process has been reaped, the processes it is known to have had are looked for;
with none there, the job ends at once. Otherwise the job is `stopping`, its exit status and end kept in the state
file (a restart goes on with it), and a sweep on a thread of its own waits 300ms for what is ending
anyway, lists the processes, and sends SIGTERM and, `preempt_grace` later, SIGKILL. A job marshal is
stopping itself gets no second SIGTERM, only the SIGKILL when it was due. What is still there 5s after
the SIGKILL is named in the log and given up. The run's duration, for learning and `history`, ends with
the command.

*Whose group is it?* The command's number is free once it is reaped, so the members of its group are
remembered at that moment, and from then on they are what holds the group for the job (6.2).

*Not seen:* what 6.2 says can escape.

*Alternatives.* Reporting without stopping leaves the memory in use, which is the harm. Stopping them
after the job has ended would count their memory as outside marshal. An allow-list by kind is a
setting nobody would find; `--keep-children` stands on the command line of the job that needs it.

### 5.2 The memory limit (proposed)

```
expected(J) = max(--mem, reservation(kind), highest recent peak(kind))   // --mem or default_mem alone
limit(J)    = --mem-limit ?: min(budget, max(3 × expected, expected + 10G))
```

It is set at the submission, as a deadline is, and follows a `--mem` amended before the start. A running
job whose `--mem` is lowered keeps both its limit and its `expected` (5.3): it gives room back and is not
stopped any sooner for it. One measurement
above it stops the job, with an eviction's grace, since it goes on growing meanwhile. `--mem` is no
limit itself: it is a ceiling on what the job *holds* (3.6), and jobs pass it daily (sysl's gate parts,
given 6G, peak at 20G). Hence a second flag. An `--external` job's limit is of its own processes, an
`--exclusive` job's is as any other's.

*The margin.* Over 4052 recorded runs (2026-12-23 16:34 to 12-24 06:14) the limit would have stopped
three, all of one kind running a compiler that would not end (expected 2.0G, limit 12G, peaks 13G, 17.7G
and 67G; the last after about 2.5 minutes instead of 8.5). The closest others were at 10.5G of about 14G
and 11.3G of 15G. With 6G of room instead of 10G it would also have stopped two honest runs.

*What it teaches.* A run stopped for its memory counts for at most twice its kind's reservation, and
nothing for a kind without a peak. One such run hardly moves a kind of many runs; a kind that really
grew has its reservation and limit follow over a few.

*Alternatives.* Raising the next limit after a stop, as a timeout does a deadline, gives a runaway more
memory each time it is tried. A limit as a share of the machine is loose for a 1G job and tight for a 30G one.

### 5.3 Runaways on a machine short of memory (proposed)

```
short      = pressure above normal, or danger (3.5), or Σ measured(marshal's running jobs) > budget
runaway(R) = the last two measurements of R ≥ max(2.5 × expected, expected + 5G)
```

The budget here is the whole one, not polite mode's share, and unread pressure is not short. The
runaway furthest over goes first, a critical one only where no other is; then nothing for
`evict_interval`. The outcome is `runaway`, with no requeue. Any level, a quick job and a job under
a reservation are judged alike; an exclusive job, which has the machine to itself, and take-slot's runs
are not. Two measurements, so that a spike of one sample (a large process forking) is none; a
restarted daemon starts counting them afresh. The threshold lies below every limit marshal sets.

In the same record the machine was short in 121 of 4640 samples; the rule would have stopped one job, the 67G
one. One other run passed the line while there was room (10.0G, expected about 3.8G) and is left alone.

## 6. Platforms

### 6.1 The interface

One module, `dev.avinlang.marshal.platform`. The shared types live in `platform.avin`, and each OS
supplies the functions in `platform.macos.avin` and `platform.linux.avin` (avin reads a file named
`<name>.<symbol>.avin` only on that system). The manifest's `package.targets` lists `aarch64-macos`,
`x86_64-linux` and `aarch64-linux`. The libproc/mach `c-libraries` entry carries `if = "macos"`.
`avin check` then checks every target from one machine.

```
machine() -> Machine(cpus, memTotal)
memoryNow() -> Reading(pressure, available, swapUsed, compressed, fileCache)
spawn(spec: Spawn{argv, dir, env, log, nice, cpuWeight, memMax, oomScoreAdj}) -> Result[Handle, IoError]
usage(h) -> Usage(memNow, memPeak, cpuNanos, pids)      // the whole tree
signal(h, sig)                                         // every process of the job
kill(h)                                                // SIGKILL to all; returns when none is left or after 5s
reap(h)                                                // releases what spawn made (cgroup, records)
sample(h, file)                                        // stack sample for timeout and quiet
containment() -> "cgroup" | "systemd-scope" | "process-group"   // shown in status and version
noFileLimit(), loadAverage(), diskFree(dir)
```

Everything above the interface (scheduler, learning, deadlines, protocol) is OS-free, and its tests
run on a fake platform on every OS. Today's OS-specific code moves behind it: `memory.avin`
(`proc_pid_rusage` phys_footprint), `cpu.avin` (`host_statistics`, `mach_timebase_info`,
`proc_pid_rusage` times, `hw.ncpu`), `pressure.avin` (`kern.memorystatus_vm_pressure_level`,
`vm.swapusage`), `nofile.avin` (`kern.maxfilesperproc`), `exclusive.avin` (`sysctl -n vm.loadavg`,
`ps -A`) and `stepgroup.avin` (`ps -A -o pid,ppid,pgid,time` for the job tree, killing by group).

### 6.2 macOS (aarch64-macos)

- **Memory**: `ri_phys_footprint` from `proc_pid_rusage` summed over the job's tree. The tree is
  found by pid/ppid/pgid from one process listing per sample (every 2s), from the job's own group and
  the processes remembered (below). *Approximate:* spikes between samples are missed.
- **Whose process is it?** Pids and group numbers are given out again within minutes, so a number alone
  is never taken for the job's. Each sample remembers the job's processes by pid and start time
  (`ri_proc_start_abstime`, which survives `exec` and which no two processes of a pid share), and
  forgets those that have ended. The state file keeps them, so a restarted daemon checks the same. A
  process is the job's if it is remembered or descends from one that is. A group is the job's while a
  remembered process is in it (its number is not given out while anyone is), if a process of the job
  leads it, or, for the job's own, until its command is reaped. Each signal takes a fresh listing and
  asks each process's start again before it is sent; what is not certain is not signalled. A job taken
  over after a crash whose command's pid is another process's by then is `lost`.
- **CPU**: `proc_pid_rusage` user and system time; machine ticks from `host_statistics`.
- **Pressure**: `kern.memorystatus_vm_pressure_level` (1 normal, 2 warn, 4 critical) and swap growth
  over 60s from `vm.swapusage`. Available memory is free + inactive + purgeable + speculative pages
  from `host_statistics64`, plus the file cache the kernel would drop that those do not already
  count: `max(0, external − filecache_min − inactive − speculative)` pages, where `external` is
  `vm.page_pageable_external_count` (every file-backed page on the active, inactive and speculative
  queues) and `filecache_min` is `vm.vm_page_filecache_min`, the file cache the kernel keeps by
  compressing anonymous pages instead. Only `external − filecache_min` is the kernel's to drop; of
  that, the speculative pages (all file-backed) and up to all the inactive ones are counted already,
  and the kernel does not say how the inactive queue divides, so the least the uncounted part can be
  is what is added. Nothing is counted twice, and no file cache counts while either sysctl is
  unread. This is deliberately not `memory_pressure`'s "free percentage" (`kern.memorystatus_level`,
  free + active + inactive + speculative over the machine), which counts every anonymous page as
  if compressing it cost nothing. The `sample` event's `file_cache` is the part added (3.7).
- **Containment and kill**: each job leads its own process group. Signals go to every group of the job's
  and every tree member. *Guaranteed:* all processes that stay in the tree or its groups.
  *Approximate:* a process that leaves the job's groups (`setsid`, a group of its own) escapes if its
  parent ends before a sample or a signal has found it, and so does what such a group holds if every
  process of it that was found has ended since. So do another user's processes (`sudo`) once their
  parent has ended, which may not be asked when they were started, and could not be signalled either.
- **Enforcement**: none by the kernel. marshal's samples and the pressure guard are the only limit.
  CPU share by `nice` only.
- **Stack sample**: `/usr/bin/sample`.

### 6.3 Linux (x86_64-linux, aarch64-linux)

Three modes, picked at daemon start, best first, and shown by `marshal status`:

1. **cgroup**: the daemon runs in a cgroup v2 subtree delegated to it. It starts itself through
   `systemd-run --user --scope -p Delegate=yes`, or runs as a user unit with `Delegate=yes`. It
   moves itself into `<subtree>/daemon` (the no-internal-process rule) and makes `<subtree>/job-<id>`
   per job. The child joins the cgroup before exec, by writing its pid to `cgroup.procs` in the spawn
   helper.
2. **systemd-scope**: no delegation, but a user systemd is present. Each job runs under
   `systemd-run --user --scope --unit=marshal-<id> -p MemoryMax=… -p CPUWeight=… --`, and marshal
   reads that scope's cgroup files.
3. **process-group**: no cgroup v2 or no user systemd (containers, WSL1, minimal hosts). Same
   approach as macOS.

| | cgroup / systemd-scope | process-group |
| --- | --- | --- |
| Memory | `memory.stat` anon + shmem + kernel sampled every 2s for learning; `memory.peak` (kernel ≥ 5.19) as an upper bound and for display. `memory.current` includes page cache, so it is not learned | PSS from `/proc/<pid>/smaps_rollup` summed over the tree |
| CPU | `cpu.stat` `usage_usec` | `/proc/<pid>/stat` utime + stime |
| Pressure | `/proc/pressure/memory`: warn when `some avg10 ≥ 10`, critical when `full avg10 ≥ 20`; available from `MemAvailable` in `/proc/meminfo` | the same |
| Kill | `cgroup.kill` (kernel ≥ 5.14), else `cgroup.freeze` then SIGKILL every pid in `cgroup.procs`. *Guaranteed:* nothing escapes an unprivileged cgroup | process groups and tree, as on macOS |
| Enforcement | `memory.max` per job and subtree, `memory.oom.group`, `cpu.weight` by level (1000/500/100/1), `oom_score_adj` by level. *Guaranteed:* marshal's jobs together never exceed the budget | `oom_score_adj` and `nice` only |
| Stack sample | `eu-stack -p` or `gdb -batch` if installed, else `/proc/<pid>/wchan` and `stack` where readable | the same |

The same `memory.max` rule applies in systemd-scope mode, except that the subtree-wide limit is
missing; marshal then puts its jobs under one `marshal.slice` with `MemoryMax=budget`.
`loginctl enable-linger` is required for a user systemd to outlive the ssh session that started it.
`marshal daemon` says so when it detects a lingerless session.

### 6.4 What all platforms share

Unix socket, process groups, signals, `nice`, `RLIMIT_NOFILE` (raised to the hard limit; the macOS
cap is `kern.maxfilesperproc`, the Linux cap `/proc/sys/fs/nr_open`), `statvfs` for the disk guard,
and terminal handling through `tui`. Work on marshal itself (its tests, its builds, its Linux CI)
runs outside marshal.

## 7. Remote use

**The daemon is per machine and per user, on a Unix socket in `$MARSHAL_HOME`. A user elsewhere
ssh-es into the host and runs the CLI there.** This is how Slurm users reach a cluster. ssh already
supplies authentication, encryption and the account, so marshal adds none of its own for writes.
There is no remote submit over HTTP.

What makes the CLI good over ssh:

- **No TTY, sane output.** Colour only when stdout is a TTY, `TERM` is not `dumb` and `NO_COLOR` is
  unset. Width comes from `TIOCGWINSZ`, else `$COLUMNS`, else 80. A pipe gets whole rows. Every
  listing has `--json`. Progress goes to stderr, results to stdout.
- **`top`** uses the alternate screen and redraws only changed cells, so it stays usable on a slow
  link. It handles SIGWINCH (as `tui` does now) and restores the terminal on SIGINT, SIGTERM,
  SIGHUP and exit.
  - Keys: arrows as both CSI (`ESC [ A`) and SS3 (`ESC O A`, application-cursor mode, which tmux
    and screen send); Home/End as `ESC [ H`, `ESC [ 1~`, `ESC [ 7~` and `ESC O H` (and the matching
    End forms); PgUp/PgDn as `ESC [ 5~` and `ESC [ 6~`.
  - A lone ESC is recognised after 50ms, matching tmux's `escape-time`. Every action also has a
    plain-letter key; no mouse, function key or Alt chord is required.
  - `+` adds 30 minutes to the selected job's deadline and `d` asks how much to add: both send
    `amend <id> --deadline +<t>`. No key takes time away, so a slip never ends a job. The daemon
    refuses a new deadline for a job already being stopped, unless it is preempted or evicted and
    will run again.
  - Colour is 16- or 256-colour, never 24-bit-only, and readable under `TERM=screen` or
    `tmux-256color`.
- **Disconnects** never touch jobs (I10). `run` is submit plus wait; `wait <id>` resumes.
- **The daemon outlives the login.** macOS: the CLI starts it with `setsid`, detached from the
  session. Linux: see the lingering note in 6.3.

**HTTP API.** It stays read-only (status, jobs, logs) for a phone or a dashboard. It changes in one
way: by default it listens on `127.0.0.1`. From another machine you reach it with
`ssh -L 7177:localhost:7177 host`. `"bind": "0.0.0.0"` in config.json opts back into the LAN, which
is plain HTTP with a bearer token, as in 0.5. Bonjour is advertised only on a LAN bind: `dns-sd` on
macOS, `avahi-publish` on Linux where it is installed, otherwise not at all.

## 8. Every existing command and flag

Job types are dropped. Kinds are kept, as fine-grained free-form categories that key learning
(4.1). The reasons are below the table.

| Command / flag | Verdict | Reason |
| --- | --- | --- |
| `submit`, `run` | keep | the core |
| `--critical` | **new** | the top level (merge trains, patch releases) |
| `--urgent`, `--low` | keep, as levels | `--low` no longer ages into normal |
| `--landing` | drop: unknown option (section 9) | replaced by `--critical`; the CLAUDE.md lines are updated with the release |
| `--quick`, `--quick-anyway` | **new form** (after 0.6.18) | 0.5's lane admitted by a guessed duration outside the budget, so 0.6.0 dropped it. The new form counts a quick job's memory as any job's, stops it at 2 minutes, and bounds what a stream of them can delay (3.3c). At most two run at once (`quick_slots`), as in 0.3 to 0.5: decided by the user 2026-12-23 |
| `--exclusive` | keep | reserves the whole budget, nothing beside it (3.4) |
| `--quiet-load`, `--quiet-wait` | **new form** (after 0.6.4), with `--exclusive` only | 0.5's open-ended wait on outside load blocked every job behind it for a reason marshal cannot control, so 0.6.0 dropped it. The new form bounds that wait (`--quiet-wait`, 10m) and then starts the job marked noisy, and it records the run's load so a benchmark says whether it can be trusted (3.4, I3, I4) |
| `--kind` | change: a free-form, fine-grained category; with `--owner` it is the learning key (4.1) | 0.5's few coarse kinds averaged unlike work; a fine-grained kind names one type of work |
| `--units`, `--units-exact` | drop: unknown option (section 9) | CPU is never declared or reserved: a soft share by level, and the soft CPU check (after 0.6.5, 3.2a), which reads only measured use and never holds an urgent or critical job |
| `--mem` | keep: a ceiling and a first estimate | exact from 0.6.0 to 0.6.16, which held 65% of the memory it reserved idle (3.3a, 3.6); still learned from |
| `--mem-limit` | **new** (proposed) | what the job is stopped at, the deadline's counterpart; `--mem` only bounds what it holds (5.2) |
| `--keep-children` | **new** (proposed) | leaves what the command left running (5.1) |
| `--mem-exact` | drop: unknown option (section 9) | only `--external` and `--exclusive` need an exact hold |
| `--external` | keep | work outside the tree reserves exactly `--mem` |
| `--dir`, `--label`, `--owner` | keep | owner and label stay description only |
| `--deadline`, `--quiet-timeout` | keep | measured limits, not guesses |
| `--after`, `--after-ok`, `--after-any` | keep | plain dependencies (Slurm `--dependency`) |
| `--retries`, `--retry-delay` | drop: refused (exit 2) | retrying on failure is the caller's policy; marshal requeues only what it killed itself. Drops the waiting-to-retry state |
| `run-type`, `train` | drop: print the replacement, exit 2 | see below |
| `wait`, `events` | keep | `landing-done` becomes `critical-done`; filter `kind=` keeps its name (the new kind) and `level=` is added; new events `preempted`, `requeued`, `evicted`, `oom` |
| `ls` | keep | `--lane` becomes `--level`; `--kind` filters by the new kind; columns lose UNITS and FROM; KIND shows the kind; gain LEVEL and a WHY for each queued job (`blocked (needs 20G, 12G free)`, `cannot fit now (needs 40G, at most 34G could be freed)`, `behind #12`, `pressure (warn)`, `nominated (preempting #31)`, `after #5`, `held`) |
| `kill` (+ `--owner`, `--label`, `--all`) | keep | `--include-landing` becomes `--include-critical` |
| `rerun` | keep | |
| `clean` | keep | also removes the `runs/`, `steps/` and `typed/` directories 0.5 left behind |
| `hold <id>`, `release <id>` | keep | cheap, keeps the job's place |
| `hold`/`release` with filters, `groups` | drop | they existed to clear the way for urgent work; levels do that |
| `priority <id> <n>` / `--up` / `--down` | drop | first come, first served within a level; numbers were a third ordering |
| `priority --urgent` / `--low` | change to `amend <id> --level <l>` | one way to change a level; `top`'s u/w/n keys call it, and `c` is added for critical |
| `amend` | keep, narrower | queued: `--level`, `--mem` (or `--mem learned`, which drops a given size for the learned one, as if submitted without `--mem`; `--external` refuses), `--deadline`, `--label`, `--after`; running: `--deadline`, `--label`, `--mem` lowered (3.6b), `--level` (it changes the job's preemption rank, and critical is evicted last) |
| `pause` / `resume` with no id | keep | holds or releases the whole queue, for maintenance |
| `pause <id>` / `resume <id>` | drop | SIGSTOP frees no memory; preemption is the honest form |
| `polite` | keep | now scales only the memory budget; `polite_schedule` kept |
| `reserve`, `unreserve` | keep, changed | while a reservation stands, other owners' jobs start only as preemptible borrowers (3.4), instead of not at all, unless it is given `--alone`; `--mem` reserves only a share |
| `tail`, `grep` | keep | |
| `status` | keep | drops units; adds pressure, available, containment mode, nominations |
| `history`, `stats` | keep | `--level` added, `--kind` filters by the new kind; `stats` groups by learning key (owner/kind, or the command when there is no kind) |
| `top` | keep | section 7; meters for memory held, reserved and machine available instead of units |
| `stop`, `restart` (+ `--wait`, `--force`) | keep | guard: refused while a critical or exclusive job runs; `restart` is also refused, `--force` or not, where the new binary cannot read the daemon's state (I13) |
| `remote token` / `rotate` | keep | |
| `version`, `daemon` | keep | `version` also shows the platform and containment mode |
| take-slot sharing | keep, adapted | take-slot runs are measured live (their pids are in `slot-units/`) and charged `max(measured, default_mem)`; marshal's jobs write their learned cores as units; waiters rank as normal by arrival; critical jobs take `land.lock` |
| config `units`, `raise_after`, `drain_after`, `low_promote_after`, `load_wait`, `deadline_margin` | drop | an unknown key is a config error (section 9) |
| config new keys | add | `default_mem` 8G, `default_deadline` 2h, `kill_grace` 30s, `preempt_grace` 15s, `mem_floor` 2G, `kill_floor` 1G, `evict_interval` 10s, `remote.bind`; `quiet_settle` 30s (after 0.6.4, 3.4); `cpu_limit`, the logical cores or `"off"` (after 0.6.5, 3.2a); `quick_slots` 2 (after 0.6.21, 3.3c) |

**Kinds kept and redefined; job types dropped.**

- *Kinds*, as 0.5 had them, did three jobs: they keyed a fallback chain of learning, chose default
  deadlines, and grouped `stats`. Each went wrong because there were a handful of coarse kinds.
  0.6's kind has one job: with the owner, it names a type of work to learn from (4.1). It has no
  built-in defaults and no fallback, and a never-seen kind gets the conservative defaults. `stats`,
  `history` and `ls` show it, and `--kind` filters by it.
- *Job types and the runner*: `jobtype`, `runner`, `steps`, `stepgroup`, `snapshot`, the step
  protocol and the compiled-step cache are a second program inside marshal. They exist to run steps
  that a shell script runs equally well, and scheduling never needed to know steps. The train
  becomes `share/marshal/train.zsh`, installed with the formula. It does the git work itself (which
  is light) and submits its build and test as `marshal run --critical --dir <integration worktree>
  -- <test command>`. The test command is stable, and its place maps to the repository (4.1), so
  the gate learns its real peak and deadline on every train, which a train job keyed on its varying
  branch arguments never could. The train's safety rules (fast-forward only, `-d` never `-D`, no
  forced worktree removal, deletion only of what landed) move into the script unchanged, along with
  its tests.

**Reasons that outlived the older decision records** (for behaviour 0.6 kept as it was):

- *`restart` execs in place* (`process.exec`, `daemon --resume`): only a parent learns how its
  child ended, so the new program must be the same process to wait for the jobs by pid and record
  their real exit status. A new process could only watch pids and would record every job as lost;
  `stop --wait` then start waits out every job, and a separate supervisor is a second daemon to
  install and upgrade.
- *`grep`, `tail`, `history` and `stats` read the log files themselves* and ask the daemon nothing,
  so they work with no daemon, after a crash and across `restart`, and a large log never goes
  through the socket or memory whole. A line on which the regex spends its step budget ends the
  search with exit 2: a count or match list that silently skipped a line would be wrong in a way
  the caller cannot see.
- *The quiet clock watches the log's size, not its mtime*: size changes exactly when the job
  writes; an mtime can move without output (`touch`, a backup tool) and is wall-clock time, while
  the quiet clock is monotonic.
- *Files another process reads are written to a temporary name and renamed into place*
  (`atomic.avin`), so a reader sees the old file or the new one, never half. A torn pid file would
  read as a dead process and a live lock would be removed.
- *Memory is the physical footprint* (`proc_pid_rusage`, the figure Activity Monitor shows), not
  the resident size, which counts shared and droppable pages and misses compressed ones.
- *The daemon raises its soft open-files limit at start*, and every job inherits it: launchd's
  default of 256 made tests that pass in a login shell fail with `EMFILE` under marshal. One
  place sets it, however a job is started.
- *`wait <id> --timeout` exits 124 as `wait --until` does*, so a script has one code for "gave up
  waiting"; `--since` with a job id is refused, not ignored, since an ended job is answered at once
  and a silently accepted option would suggest it did something.
- *`clean` removes only jobs that ended for good*, never a running, queued or held one, and refuses
  an age with no unit (`--deadline`'s bare number means minutes, so "7" would be ambiguous).
- *`top` hides the selection highlight after 5 seconds without a key and keeps the first line
  selected as jobs arrive*, so a screen left open for hours shows the newest work, not whichever
  job was selected when the highlight last mattered.
- *Times in `ls`, `top`, `history` and `stats` are in the caller's local zone* (`TZ`, else the
  host's); `--json` carries instants in milliseconds.

## 9. No migration: 0.6 starts fresh

**Decided by the owner 2026-12-12: 0.6 is a rewrite and is not backward compatible.** Nothing of
0.5 is read or kept working:

- **State.** 0.6 does not read 0.5's `state.json`, queue, holds or running jobs. It is installed
  and started when no job is running (the release waits for an idle moment, as 0.5's restart guard
  already allows). Its own state file has a new name, so a 0.5 file is simply not there to it.
- **Learning.** 0.6 does not read `memory.json` v6, and does not relearn from 0.5's `events.jsonl`.
  It starts with an empty record and learns under owner + kind from its first runs. The 0.5 rebuild
  in `learn.avin` (`rebuilt`, `openLearned`'s v6 handling) is deleted with item 7.
- **Events.** 0.6 writes a new `events.jsonl` under a new name. The 0.5 log is left on disk,
  unread.
- **CLI.** A removed option or command (`--landing`, `--units`,
  `--units-exact`, `--exclusive`'s lane, `--retries`, `train`, `run-type`, the job types) is an
  ordinary unknown option or command: exit 2 and a pointer to `marshal --help`. There
  are no aliases, no accepted-and-ignored flags, and no removal messages. Where a 0.5 option kept
  its name with a new meaning (`--kind`), only the new meaning exists. `--quiet-load` came back after
  0.6.4 in a new, bounded form (3.4), and 0.5's form of it is not accepted. So did `--quick` and
  `--quick-anyway` after 0.6.18 (3.3c).
- **Config.** An unknown key in `config.json` is an error naming the key, as any bad config is.
- **Code and tests.** The old daemon and every module only it used are deleted when the new daemon
  lands, with their tests. Kept modules (logs, `grep`, `tail`, `top`'s rendering, the remote API,
  take-slot) keep their tests, adapted to the new daemon. The new daemon and commands get new tests
  written from this design. No old test is kept merely because it exists.
- **The machine's CLAUDE.md files** are updated at the 0.6 release, with no transition period.

## 10. Open points for the owner

**Approved by the owner 2026-12-12 ("yes, go ahead"): every recommendation below is accepted, with
`--landing` refused rather than aliased (section 8) and the two `tui` items in the plan (section 11).**

1. **Do requeued jobs keep their place?** Recommend **yes**: same seq. A
   preempted job did nothing wrong. Sending it to the back would punish it twice. It may borrow again on
   the terms of a new job, and be stopped again, up to `MaxStops` stops in all (owner, 2026-12-31). After
   them it starts only where the largest job waiting ahead fits beside it, and is not stopped again (3.2).
2. **Default reservation for a never-seen command.** Recommend **8G** (`default_mem`, about a
   seventh of 56G). It is roomy enough for most builds. A larger unknown job is caught by the live
   charge (3.5) and corrected on its first run, and `--mem` states a known need.
3. **Preemption grace.** Recommend **15s** before SIGKILL. A borrower loses its work either way, so
   waiting longer only delays the waiting job and the memory it needs. Deadlines keep 30s, for the
   sample and the job's own cleanup.
4. **Job types and kinds.** Job types are dropped, and the train ships as a script that runs its
   gate as a critical marshal job. **Kinds: final, owner, 2026-12-12**: kept as fine-grained
   free-form categories, which with the owner are the learning key (4.1).
5. **Multi-machine scheduling.** Recommend **not in 0.6**. HTCondor flocking and Slurm need a
   shared view of every host, plus file systems and credentials 0.6 does not have. A later
   step-wise path: a client-side `marshal hosts` that reads each host's read-only `/v1/status` and
   picks one, with the job then submitted there over ssh. That is one queue per machine, chosen by
   the client.
6. **Should critical preempt low jobs that are not its borrowers?** **Yes, and so does urgent (owner,
   2026-12-24)**, losing the least work possible (I6) and each low job at most `MaxStops` times (I7). A
   job of any other level is preempted only where it started as a borrower.
7. **Repository identity as "directory" in the key (4.1).** Recommend **yes**. Without it every
   fresh worktree is never-seen and gets the default.
8. **A cap on concurrent jobs for throughput** (not safety). Recommend **none in 0.6**. Watch
   `top`'s machine CPU and add `max_running` only if oversubscription proves costly. (It did:
   about 40 cores busy on 18. The answer is the soft CPU check of 3.2a, not a job count.)

## 11. Implementation plan

Each item is one agent's work, on its own branch off dev, gated outside marshal. Items 1–4 come
first, so the scheduler is tested on both systems before the daemon depends on it. 1 and 4 may run
in parallel.

1. **Platform interface + macOS implementation.** Add `platform.avin` and `platform.macos.avin`.
   Move the libproc, mach, sysctl and `ps` code of `memory`, `cpu`, `pressure`, `nofile`,
   `exclusive` and `stepgroup` behind the interface, with no behaviour change. Add a fake platform
   for tests. Add `package.targets` and `if = "macos"` on the C library. Tests: the existing
   measurement tests through the interface; a child that allocates N MB is measured within 10%; a
   tree of three is killed whole; `avin check` passes for all three targets.
2. **Linux platform, process-group mode, and Linux CI.** `platform.linux.avin`: `/proc` tree walk,
   `smaps_rollup` PSS, `/proc/<pid>/stat`, `MemAvailable`, PSI, `nr_open`. CI on x86_64 and aarch64
   Linux, plus macOS, running the suite outside marshal. Tests: `/proc` and PSI parsing from fixture
   files; the same allocate, measure and kill e2e as item 1 on Linux.
3. **Linux cgroup and systemd-scope modes.** Delegated subtree, per-job cgroups joined before exec,
   `cgroup.kill` with the freeze fallback, `memory.max`, `memory.oom.group`, `cpu.weight`,
   `oom_score_adj`, the `memory.events` OOM outcome, mode detection and the linger warning. Tests: a
   double-forking `setsid` child is killed; a job over its `memory.max` ends `oom`; the subtree
   limit holds with two jobs; detection falls back cleanly when not delegated.
4. **Scheduler core.** The pure `decide` of section 3: order, fit, live check, borrowing,
   preemption with minimal victims and nomination, the bound on stops, exclusive, eviction order. Tests: one
   per invariant I1–I7 and per case in 3.4; a randomized property test over event sequences checking
   I1, I3, I4, I6 and I7; the 0.5 incident replayed (an urgent 20G gate and three small normal
   jobs) where the gate starts as soon as memory allows.
5. **Learning v7.** The owner + kind key, and the exact-command key with repository identity for a
   job without a kind; the window, margin and defaults of section 4; lower-bound recording; the
   spread flag; and `memory.json` v7 rebuilt from `events.jsonl` with v6 set aside. Tests:
   - never-seen gets `default_mem` while a neighbour key is known, and a new kind under a known
     owner gets nothing from the owner's other kinds;
   - an overrun raises the next reservation, and a spike decays after 10 runs;
   - two worktrees share a command key, and the same kind from two owners is two keys;
   - a kind spread past 3× is flagged; a new subcategory (or a parent never run bare) starts from its family's highest recent peak, then its own; a subcategory's run never moves its parent's own record; a second `/` is refused;
   - (the rebuild from a 0.5 event log was built, then dropped by section 9; item 7 deletes it.)
6. **Deadlines.** The formula of section 5, the after-timeout widening, and the kill sequence with
   sample and grace through the platform. Tests: each branch of the formula; SIGTERM then SIGKILL
   timing on a job that ignores TERM; `quiet` the same.
7. **A new daemon.** Written from this design on the landed parts (`sched/core`, `learn`,
   `deadlines`, `platform`), not adapted from 0.5's `daemon.avin`. It keeps the owner reservation
   as 3.4 redefines it (the core takes it as an input). It has preempt/requeue/evict/oom actions and
   events, its own state file and event log (section 9), and writes `learn_key` on ending events. It
   deletes 0.5's daemon, lanes, bands, backfill, drain, units, retries, priorities and pause-by-id,
   every module only they used, their tests, and the 0.5 rebuild in `learn.avin`. Kept modules'
   tests are adapted. Tests: e2e for preemption, eviction under `MARSHAL_TEST_PRESSURE`, restart of
   the new daemon across its own state, I10 (kill the client, the job survives), and a reservation
   (another owner's job runs as a borrower and is preempted by the reserving owner's job; a job
   above low running before the window opened is never preempted).
8. **CLI and protocol surface.** Every row of section 8, removed options as unknown options
   (section 9), the `ls`/`status`/`history`/`stats` columns and WHY texts, and rewrites of
   `protocol.md` and the README. Also `marshal kinds [--owner o]`, the "new kind" line on
   submission, and "How marshal learns" at the head of `marshal --help` (4.1). Tests: the usage
   tests for every option, and that each removed one is an unknown option; `--json` shapes; the new-kind line with
   the owner's known kinds; `--help` begins with the learning section.
9. **Terminal over ssh.** Colour and width rules for non-TTY output, `top` key decoding (CSI, SS3,
   tilde forms, ESC timeout), resize, terminal restore on signals, and memory meters. Tests: decoder
   tables; a pty-driven `top` session under `TERM=screen` and `xterm`, resize included; piped `ls`
   output carries no escapes.
10. **Remote API.** Loopback by default, `remote.bind`, level and preemption fields in `Job`, and
    Bonjour per platform. Tests: refused off loopback by default; a LAN bind answers; fields
    present.
11. **Train as a script; job types removed.** `share/marshal/train.zsh` with the train's safety
    rules, its gate run as `marshal run --critical`. Delete `jobtype`, `runner`, `steps`,
    `snapshot`, the step protocol and `stock/types`, and keep the tree code that moved to the
    platform. `clean` removes `runs/`, `steps/` and `typed/`. Tests: the README's throwaway-repo
    train turned green and red, bisect included, and nothing torn down on a failed push.
12. **take-slot adaptation.** Measured take-slot runs, units written from learned cores, `land.lock`
    for critical. Tests: the existing take-slot tests reworked against memory.
13. **`tui`: works just about anywhere** (in `avin-lang/tui`, which `top` uses). Colour from
    `$TERM`, `$COLORTERM` and `NO_COLOR`, stepping down to none, nothing shown by colour alone; ASCII
    borders and marks when the locale is not UTF-8; a plain-letter key for every action and no Esc
    lag inside tmux; usable at 80×24 and below; no-TTY start refuses cleanly; the terminal restored
    on Ctrl-C, a dropped ssh session or a crash. Tests: pty sessions under `TERM=xterm`, `screen`,
    `dumb` and `LANG=C`.
14. **`tui`: efficient like ncurses.** Its renderer already draws by difference (remembered screen,
    shortest cursor moves, minimal SGR, an identical frame is no bytes). Add scrolling by
    scroll-region or insert/delete line when rows shift (ncurses' hash scrolling), and synchronized
    output (DEC mode 2026) around each frame. Tests count the bytes of a frame: a list scrolled by
    one row costs about one row.
15. **Release 0.6.0** (director): one full gate on the release tree, the Homebrew formula with
    `train.zsh`, the `brew upgrade` and `marshal restart` from a live 0.5 daemon, then the CLAUDE.md
    lines.
