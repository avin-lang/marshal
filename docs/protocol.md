# The protocols

Two protocols: the one between the command line and the daemon, and [the step
protocol](#the-step-protocol), between a job type's steps and marshal.

## The daemon's protocol

The command line talks to the daemon over the Unix socket `sock` in marshal's home. Each message is
one JSON object on one line, ended by a line feed. A client writes a request and reads its reply; it
may send another request on the same connection afterwards. The daemon serves each connection on a
thread of its own, so a client blocked in `wait` holds up nobody else.

## Requests

| `op` | Fields | Reply |
| --- | --- | --- |
| `submit` | `kind` (string), `units` (a number above 0 in steps of 0.25, such as `1` or `1.25`; every `units` in requests and replies is written so), `units_given` (bool, absent for true: false lets the daemon weigh the job by what runs of its command used, its `units` being the kind's default until there are any; given units are a ceiling, which the daemon lowers to what runs of its command teach once there are `learn_min_runs` of them), `units_exact` (bool, absent for false: the given `units` are weighed exactly, never lowered), `units_asked` and `units_capped` (absent in a request; the daemon writes them in the `submitted` event's spec of a job whose given `units` it lowered, `units_asked` being what was given), `mem` (bytes), `critical` (bool, default false: the critical priority; refused with `urgent`. A `landing` member, which marshal 0.4 wrote here, is read as `critical`), `dir` (absolute path), `deadline_ms` (number or null: learned), `cmd` (array of strings, not empty), `env` (object of strings, default `{}`), `urgent` (bool, default false: the back of the lane's urgent band; a job in the band as it starts runs un-niced), `after` (array of job ids it waits for, default `[]`), `after_any` (bool, default false: it runs only if each of them exited 0), `retries` (int, default 0), `retry_delay_ms` (number, default 0), `mem_given` (bool, default false: `mem` was given, so a `mem` of 0 reserves nothing rather than the kind's learned peak; a `mem` above 0 is given either way), `label` (string, absent or null for none: one line of 1 to 80 characters, no control characters, no space at either end; a bad one is refused), `quiet_ms` (number above 0, absent or null for none: the job is sampled and stopped, outcome `quiet`, once its log has had no new output for that long, paused time left out), `external` (bool, absent for false: the job's work runs outside its process tree, so it reserves `mem` and holds it whatever its tree measures, and its peak is never learned; refused unless `mem_given` is true or `mem` is above 0), `quick` (bool, default false: the quick lane; refused with `critical` or a `deadline_ms` above 120000, and for a command learned not to finish within the cap: a run of it stopped by its deadline after 120000 ms or more with no clean run since, or `learn_min_runs` clean runs of its most particular own key with a median above 120000), `quick_anyway` (bool, absent for false: with `quick`, admits it whatever was learned of the command), `deadline_of_type` (bool, absent for false: `deadline_ms` is the job type's own, which `run-type` sends when no `--deadline` was given; the job's `deadline_from` is then `type`, and the deadline gives way to the cap when `amend` moves the job into the quick lane), `exclusive` (bool, absent for false: the job owns the machine; refused with `critical` or `quick`; its `units` become the whole budget), `quiet_load` (number above 0, absent or null for none: an exclusive job also waits for the one-minute load average to stay below it for a minute; refused without `exclusive`), `low` (bool, absent for false: the low band, started only in spare room, never draining, at nice 19; refused with `urgent`, `critical`, `exclusive` or `quick`), `mem_exact` (bool, absent for false: a given `mem` is reserved exactly, never lowered to the command's learned peak; refused without a given `mem`) | `{"ok":true,"id":N,"log":"<path>"}`, with `"hint":"<text>"` when there is advice for the submitter (a job not `quick` whose kind's p90 duration is under the quick lane's cap; the command line prints it on stderr); refused for an `after` id that is no job or is the id this job would get |
| `rerun` | `id`, `quick_anyway` (bool, absent for false: the new job is `quick_anyway`; refused for a job that was not quick) | `{"ok":true,"id":N,"log":"<path>"}`, the new job: the ended job's spec but `after`, submitted again and checked as `submit` checks it (a quick job learned not to finish within the cap is refused unless its spec or the request is `quick_anyway`); refused for no such job, one not ended, or one whose `submitted` event holds no spec |
| `clean` | `older_ms` (number >= 1 or null), `keep` (number >= 0 or null), `dry_run` (bool, default false) | `{"ok":true,"cleaned":{"dry_run":bool,"jobs":[ids],"runs":[names],"steps":[names],"events":N,"event_jobs":M,"bytes":B}}`: the jobs whose logs went (none when `dry_run`: what would), the run directories and compiled steps removed, the events and jobs dropped from the event log, and `bytes`, how many bytes all of it held (what a dry run would free); a reply from an older daemon has no `bytes`, read as 0; only ended jobs are touched |
| `wait` | `id` | `{"ok":true,"job":JOB}` once the job has ended (its last attempt); at once for a job already ended, including one an earlier daemon ran |
| `kill` | `id` | `{"ok":true}`; the job's end is what `wait` answers |
| `kill_many` | at least one of `owner` (string), `label` (string, not empty: the job's label contains it, case ignored), or `all` (bool, then neither of the others); optionally `queued` and `running` (bool: only the jobs that have not started, only the running; neither, both), `include_critical` (bool: critical jobs are skipped otherwise), `dry_run` (bool: stop nothing) | `{"ok":true,"stopped":[{"id","how","label","critical","exclusive"}...],"skipped_critical":N}`, by id; `how` is `killed` for a job that ran, `cancelled` for one that had not started (`would kill` and `would cancel` with `dry_run`). The daemon selects and stops the jobs in one step; each job ends as `kill` ends it, queued and waiting jobs first, newest first. A request that selects nothing, or `all` with `owner` or `label`, is refused |
| `ls` | | `{"ok":true,"jobs":[JOB...]}`: running, then queued, then waiting (for other jobs or to retry), then the last ten ended. The request takes no members: the filters of `marshal ls` (`--running`, `--owner` and the rest) are applied by the command line to this reply, so they need nothing of the daemon |
| `status` | | `{"ok":true,"units":U,"unit_budget":B,"mem":M,"mem_budget":MB,"rss":RSS,"mem_held":H,"machine_mem":MM,"running":R,"queued":Q,"critical":id or null,"take_slot":{"dir":D,"units":TU,"waiting":TW,"land":bool} or null,"queue_held":bool,"quick":QR,"exclusive":id or null,"settling":S,"polite":{"fraction":F,"units":PU,"memory":PM,"until":"16:05"} or null}`; `unit_budget` is config.json's `units`, by default the machine's logical processor count (12 where it cannot be read); `polite` is the polite budget jobs are admitted against while the daemon is polite (`unit_budget` and `mem_budget` stay the full ones), with `until`, the end of the window that set it, only while `polite_schedule` sets it (absent from an older daemon: not polite); `exclusive` is the exclusive job that runs, if one does; `settling` how many jobs are settling, counted in neither `running` nor `queued` (absent from an older daemon: 0), and `marshal status --json` lists them under `settling`, beside `running` and `queued`; `mem` is what the running jobs reserve (declared or learned), `mem_held` what admission counts them holding (each job's reservation or its `rss`, whichever is more); `quick` how many quick jobs run (their units are not in `units`, their memory is in `mem`); a reply without `queue_held`, `mem_held` or `quick` (an older daemon's) reads as false, 0 and 0. `marshal status --json` adds `quick_slots`, how many quick jobs may run at once |
| `snapshot` | | `{"ok":true,"snapshot":{...}}`: the fields of the `status` reply but `running` and `queued`, then `uptime_ms` (how long the daemon has run), `running` (jobs), `queued` (jobs in queue order, each with `position` and `waits`, below), `recent` (the last ten jobs that ended, earlier daemons' included, the latest first) and `waiting` (jobs waiting for others or waiting to retry, oldest first; a reader takes a missing one as `[]`) |
| `stop` | `force` (bool), `wait` (bool) | `{"ok":true}` once the daemon has removed its socket; refused while jobs run unless one of the two is true |
| `version` | | `{"ok":true,"version":"<marshal's version>","pid":P}`, the daemon's process |
| `pause` | (no `id`) | `{"ok":true}`; the queue is held: nothing new starts in either lane. Refused when it is already held or the daemon is stopping |
| `resume` | (no `id`) | `{"ok":true}`; the queue is released and what fits starts. Refused when it is not held |
| `pause` | `id` | `{"ok":true}`; the running job's process group is sent STOP: it keeps its units, and its deadline's clock stops. Refused for a job that is queued, has ended, is being stopped or is already paused |
| `resume` | `id` | `{"ok":true}`; the paused job's group is sent CONT and its deadline's clock runs again. Refused for a job that is not paused |
| `hold` | `id` | `{"ok":true}`; the queued job is kept from starting and keeps its place; a job waiting for others or waiting to retry keeps the hold when it queues. Refused for a job that runs or has ended, or is already held, or while the daemon drains |
| `release` | `id` | `{"ok":true}`; the held job may start again. Refused for a job that is not held |
| `hold_many` | at least one of `exclusive` (bool), `draining` (bool: the jobs the queue drains for now, whose `why` is `draining`, `emptying`, `load` or `alone`), `kind` (string, not empty: exactly), `label` (string, not empty: a glob the job's given label matches as a whole, `*` and `?`, case ignored); optionally `group` (string, one word of at most 80 characters: the group's name; by default the filters and the daemon's next group number, `exclusive-3`) and `include_critical` (bool: critical jobs are skipped otherwise; refused with `exclusive`) | `{"ok":true,"held_ids":[N...],"group":"<name>","skipped_critical":N}`: every job not started and not held that matches all the filters is held in one step, in the group (`held_ids` empty and `group` "" when none matches). Refused while the daemon drains, and for a `group` that already holds jobs. A job keeps its arrival; its time held is not waiting (`queued_ms`, the drain bound and low promotion leave it out) |
| `release_many` | `group`, or any of `hold_many`'s filters, or both | `{"ok":true,"held_ids":[N...],"group":"","skipped_critical":N}`: every held job that matches (in `group` when it is given) may start again, in its place |
| `polite` | `fraction` (a number above 0 and at most 1), or `off` (`true`) | the `status` reply, after the change: the daemon admits jobs against `fraction` of its units (rounded down to a quarter) and of its memory (to a mebibyte), or with `off` against all of it again, until it is told otherwise; said inside a window of `polite_schedule`, until that window ends. Running jobs are untouched. A fraction outside (0, 1] is refused. The setting survives `restart` |
| `reserve` | `owner` (one word), `for_ms` (above 0, at most a day) | the `status` reply, after the change, with `reserve` (`owner`, `until`, `left_ms`): from now until `for_ms` has passed only the owner's jobs and quick jobs are admitted; every other queued job keeps its place and waits `reserved`. Replaces any reservation that stands. Running jobs are untouched. Survives `restart`, its end unchanged. Logged as the event `reserved` (`id` 0) |
| `unreserve` | | the `status` reply, after the change: the reservation ends, and the jobs it kept waiting start in their queue order (event `unreserved`); with none standing, the same reply and no event. A reservation that reaches its end ends by itself (event `reserve-expired`) |
| `priority` | `id`, `priority` (an int, `"critical"`, `"urgent"`, `"low"`, `"up"` or `"down"`) | `{"ok":true}`; the queued job is placed in its lane. `"critical"` makes a development job critical (a quick or exclusive one is refused), and an int, `"urgent"` or `"low"` makes a critical job that instead: either way it is sized, reserved and given a deadline again as `submit` would, and an `amended` event with the change `critical` goes before the `prioritized` one. A number takes it out of the urgent and low bands and places it among the jobs not urgent: higher first, equal ones by arrival. `"urgent"` moves it to the back of the lane's urgent band, which goes ahead of every job not urgent and keeps its jobs in the order they joined it. `"low"` moves a development job into the low band, behind every job not low. `"up"` and `"down"` move it one place: past the nearest queued job of its lane and band (urgent, low, or the jobs between) before or after it, taking that job's priority where they differ; the first job of a band is refused `"up"` and the last `"down"`, and a daemon from before 0.4.8 refuses both as a priority it does not know. Refused for a job that runs, is not queued yet or has ended, and `"low"` for an exclusive or quick job |
| `amend` | `id`, and at least one of `deadline_ms` (number above 0) with `extend` (bool, absent for false: add it to the deadline the job has rather than replace it), `units` (as `submit`'s), `mem` (bytes, 0 or more), `label`, `retries` (0 or more), `quiet_ms` (above 0), `after` (array of job ids, not empty) with `after_any` (bool), `lane` (`"dev"`, `"quick"` or `"exclusive"`: the lane to move it into; its own lane changes nothing; a critical job, a development job, is refused any other lane), `quick_anyway` (bool, absent for false, only with the lane `quick`: move it there whatever was learned of its command) | `{"ok":true,"amended":"<the changes, a line a setting: name old → new>"}`, with `"hint"` as `submit`'s; the job's settings are changed in place and it keeps its queue place (in a new lane, by its arrival, priority and band). Refused (`{"ok":false,"error":...}`) for a value `submit` would refuse (a lane included: `submit`'s lane refusals hold for the amended job), an `after` id that is no job, the job itself or a wait that comes back to it, `units`, `mem`, `after` or another `lane` on a running job, `after` on a job waiting to retry, `units` on an exclusive job or one moving into that lane, a `lane` other than `dev` for a low job, `quick` for a job given a deadline over the cap without a `deadline_ms` within it (a deadline that is its job type's own gives way to the cap instead), `quick` without `quick_anyway` for a job whose command is learned not to finish within the cap, a running job's deadline already passed, or a job being stopped; a job that has ended is refused with `{"ok":false,"error":...,"ended":true}`, on which the command line exits 1 |
| `restart` | optional `program`: the path of the executable the command line was run from; an older client sends none. Optional `force` and `wait` (bools, absent for false) | while a critical or exclusive job runs and `force` is not true: without `wait`, `{"ok":false,"error":...}` naming each such job, and the daemon goes on; with `wait`, no reply until no such job runs, when the daemon restarts as below, and until then no queued critical or exclusive job starts (each `waits` `restart`); a daemon that stops first answers `{"ok":false,"error":"the daemon is stopping"}`. Otherwise no reply when the daemon restarts (into `$MARSHAL_RESTART_PROGRAM`, else `program`, else its own program): the connection closes as it replaces its program, and the client connects again and asks `version`, whose `pid` is the same; `{"ok":false,"error":...}` when it could not, including a `program` that is not an executable file, and it goes on as it was |
| `watch` | `cond` (string, the grammar below), `mode` (`once`, `past` or `follow`), `since` (milliseconds since 1970 or null), `since_id` (job id or null) | a stream: see below |

`history` and `stats` are not requests: the command line reads `events.jsonl` itself (below).
`grep` is not one either: like `tail` without `-f`, it reads the job's log, `jobs/<id>.log` in marshal's
home, itself, a line at a time, so it works on a running job and an ended one and with no daemon. It
exits 0 when a line matched, 1 when none did, 2 when it could not search (an unknown job or no log,
a pattern that is not a regular expression, a bad option); `-c` prints the number of matching lines
and nothing else. No state, field or message is added.

Any request may be refused: `{"ok":false,"error":"<a sentence>"}`, for a request that is not JSON,
lacks a field or has one of the wrong type, names no job, or asks for a job that can never fit.

## A job

```json
{"id":7,"kind":"test","units":4,"mem":0,"critical":false,"dir":"/work","cmd":["sysl","test","."],
 "state":"done","outcome":{"how":"exit","code":0},"killed":false,"queued_ms":12,
 "elapsed_ms":4200,"deadline_ms":2700000,"log":"/home/.marshal/jobs/7.log","sample":null,
 "rss":0,"peak_rss":1879048192,"started_at":1762521060000,"held":false,"priority":0,"urgent":false,
 "paused":false,"after":[],"attempt":1,"resv":0,"resv_learned":false,"resv_from":"none"}
```

`mem` is the memory the job declared; `resv` the memory the scheduler counts for it, its effective
reservation: `mem`, or with `resv_learned` true its learned peak (the most of the last 3 measured
peaks of the same command, by kind and command signature, in its `dir` once it has run there and
in every directory before that, rounded up to a mebibyte; held to the budget). A job without `resv` (from an
older daemon or log) reserves its `mem`, not learned. `resv_from` says where the reservation came
from: `given` (`mem` was given, `0` among them), `cmd+dir` (its command's peaks in its directory),
`cmd` (its command's peaks in every directory), `norm+project` (its command made alike, in its
project), `kind+project` (its kind in its project) or `none` (nothing learned yet); `kind+dir` and
`kind` from a daemon that learned per kind; absent from an older daemon or log. `external` is present, and true, only for a job submitted with it: its `resv` is its `mem`, admission counts it as holding that whatever its
`rss`, and its ending event's `peak_rss` is never learned from (nor counted by `stats`).

`units` is what the job weighs (`1.25`). `units_learned` is present, and true, only where the units
were learned from the cores earlier runs of the same work held (the 80th percentile of the last 10
clean runs' held levels of the first trusted key, rounded up to a quarter). `units_from` says where
the units came from: a key (`cmd+dir`, `cmd`, `norm+project`, `kind+project`), `given`, `default`
(its class's share of the budget), `live` (raised while it ran, having used more than it weighed for
`raise_after`), `exclusive` or `quick`; `deadline_from` where its deadline did: a key, `given`,
`type` (its job type's own), `quick`, `overrun`, `amended` or `none` (the kind's default, which a
job also has where `kind+project` would stop it sooner than that); `project` the project its `dir` is in, which it
learns under. All three are absent from an older daemon or log. `units_asked` (a number of units) and `units_capped` (true) are
present only on a job that gave units and weighs the fewer its command's runs teach: `units_asked`
is what it gave. `cores` is how many cores a running job kept busy over the last two
seconds, `peak_cores` the most it has, `held_cores` the level three quarters of its samples were at
or below, or their mean where that is more, and `cpu_ms` the processor time measured; `cores` is present only on a running job that has
been measured, `peak_cores`, `held_cores` and `cpu_ms` on any job that has (an ending event's
`held_cores` is what units are learned from, and its `peak_cores` where an event written before held
levels has no `held_cores`).

`expected_ms` is how long the job is expected to run: the median of the last 5 successful runs of
its command in its directory, or anywhere; else the median of its kind's recent runs, or half its
kind's default deadline while too few are known; never more than its deadline. `duration_learned`
says whether it is learned (true for either median), and `duration_from` where it came from:
`cmd+dir`, `cmd`, `kind` or `none`. A drain counts a job by `expected_ms` when it is learned and by
`deadline_ms` otherwise. `eta_ms` is present on a running job whose duration is its command's
(`cmd+dir`, `cmd` or `norm+project`) or its kind's in its project (`kind+project`): its expected
time left, never past its deadline; `eta_late` (true, absent for false) says it is past its expected
duration, its time left then reckoned from its command's longer runs, and `eta_guess` (true, absent
for false) that its duration was its kind's in its project, raised by its deadline share, not its
command's own. `starts_in_ms` is present on a
queued job whose start can be reckoned from the running jobs' expected ends: how long after the
reply it is expected to start; `starts_guess` (true, absent for false) says that is a guess: it
would not hold without the end of a running job that is past its expected duration or has a guessed
one, or it follows a queued job whose own start or duration is a guess. `expected_start_at` is
present only on the queued job the machine drains for (`waits` `draining`): when it is expected to
start, in milliseconds since 1970 (the same start as `starts_in_ms` where that is reckoned, else the
scheduler's own), absent while that is not known (it waits for take-slot). All of these are absent from an older daemon's
replies and events, and read as 0, false, "", -1 and 0. `owner` is who the job is for (its spec's
`owner`, given by `--owner`, else its project or its label), absent for none.

A spec's `owner` is present only where `--owner` named one: one word of letters, digits, `-`, `_`
and `.`.

The `status` reply and the snapshot also carry the machine's processors and disk: `cpu` and
`job_cpu`, the cores every process and the running jobs kept busy over the last two seconds (absent
before the first measurement), `disk_free`, the least free bytes of the volumes holding marshal's
home and the jobs' directories (absent before it is measured), `disk_min`, the guard's threshold (0
for none), and `disk_low`, whether new jobs are held for it. A queued job held for the disk `waits`
`disk-low`, with `disk_free` beside it. `nofile` is the soft limit on open files every job inherits
from the daemon (absent where it could not be read). The memory-pressure guard: `mem_pressure`, the
kernel's level (`normal`, `warn`, `critical`, or `unknown` where it was not read), `swap_used`, the
bytes of swap in use (absent where not read), `swap_growth`, how much it grew within the last
minute, `mem_pressure_holds`, whether new jobs are held for it, and while they are,
`mem_pressure_cause` (`warn`, `critical` or `swapping`). A queued job held for it `waits`
`memory-pressure`, with that cause beside it as `pressure`.

`state` is `waiting` (for the jobs in `after` to end), `queued`, `settling` (an exclusive job with
`quiet_load` that has the machine to itself and waits only for the load outside marshal; not
running), `running`, `retrying` (waiting out its retry delay) or `done`. A settling job also has
`settling_ms`, how long it has settled (not run time: its `elapsed_ms` stays 0), and
`load_overdue`, true once that is past config.json's `load_wait`; both are absent on every other
job. `after` is what a waiting job still waits for; `attempt` counts its runs
from 1. `outcome` is null until
the job ends, then one of `{"how":"exit","code":C}`, `{"how":"signal","signal":S}`,
`{"how":"timeout"}` (its deadline), `{"how":"quiet","after_ms":Q}` (stopped because its log had no
new output for `Q` milliseconds, its quiet timeout), `{"how":"cancelled"}`, `{"how":"lost"}` and
`{"how":"dependency-failed","after":D}`, a job cancelled because job `D`, which it waited for, did
not exit 0. `quiet_ms` is the job's quiet timeout, present only for a job that has one. A reader takes a missing `after` as `[]` and a missing `attempt` as 1. `label` is the
text the job was submitted with, or for a job submitted without one a label derived from its
command, with `label_from` `"cmd"` (at most 40 characters: a shell's script as its last two path
parts, else the program and its first argument); it is absent only where neither gives one (an
older daemon's replies and events have none). A derived label is never in the `spec`. `low` (true,
absent for false) says the job is in the low band now. `wait_text` (absent but on a queued job) is
why it waits, in full, as `ls` and `status <id>` say it: what it needs and what is free, and the
running job whose end is expected to let it start, with when on the local clock
(`needs 3 units, 1 free; waits for 7263, ~16:30`); a draining job always names what it waits for.
`waits_on` (absent for none) is that running job's id. `held_group` (absent but on a held job a
`hold_many` put in a group) is that group's name, and `held_ms` (absent for 0) how long a job not
started has been held since it last began to wait, its current hold included: time `queued_ms`
leaves out. Every event of a job carries it, the
`submitted` event's `spec` too, and a reader of the log takes a label as it finds it, whatever the
limits are now. `elapsed_ms` is
the time run, with pauses left out, and 0 for a job that has not started (waiting, queued, held or
retrying; `queued_ms` is how long it has waited);
`killed` says `marshal kill` or a forced stop ended it; `sample` names the stack sample of a job
stopped at its deadline or its quiet timeout. `rss` is the physical footprint, in bytes, of the job's whole process tree (its process group, and the
group of the step a job type's run is executing) at the daemon's last measurement, made every second, and 0 unless it runs; `peak_rss` the
most any measurement found, kept once it ends; `started_at` when it started, in milliseconds since
1970, 0 while it waits. The three are absent from what older daemons wrote and read as 0. In
`status` and `snapshot`, `rss` is the running jobs' sum and `machine_mem` the machine's memory, 0
where it is not known. `held` says a waiting or queued job is kept from starting by hand, `priority` places it among
its lane's jobs that are not urgent, and `urgent` says it is in the lane's urgent band, ahead of
them all; a job without them (from an older daemon or log) is not held, at priority 0, not urgent.
`paused` says a running job's processes are stopped by `pause`; a running job's `elapsed_ms` is
its run time with its pauses left out, which is what its deadline counts.
`quick` is present, and true, only for a job in the quick lane (and in its `spec`); a reader takes
a missing one as false. So is `exclusive`, for an exclusive job, with `quiet_load` (a number) when
it has one.

A queued job in a snapshot is the job object with two fields more, and a third for one behind
another job (`behind`) or held while another drains the machine (`draining_for`): `position`, its place in its lane's queue counted from 1 (critical jobs, quick jobs and
development jobs queue apart), and `waits`, why it has not started:

| `waits` | |
| --- | --- |
| `units` | its units do not fit beside what runs |
| `memory` | its units fit and its memory does not (for a quick job: its memory does not fit in the budget's free memory) |
| `critical-busy` | a critical job, and another critical job runs: one at a time (a daemon of marshal 0.4 said `lane`, which a client reads as this) |
| `draining` | a critical job whose memory does not fit beside what runs (or, over the whole budget, one that waits for nothing else to run); nothing else starts until the running jobs have freed it. Or a development job that has waited past `drain_after` and does not fit: no other development job starts until it has, but one that backfills (expected to end before it can start, or fitting in what it leaves spare) |
| `take-slot` | it waits for what take-slot holds: its runs' units or land lock, or a take-slot run that arrived before it |
| `behind` | it fits, but starting it would delay the job at the head of the queue, whose id is `behind`; or a critical job, whose id is `behind`, is `draining`; or, for a quick job, the quick job `behind` ahead of it waits for memory |
| `draining-for` | a development job that would otherwise be decided as usual, held while the development job whose id is `draining_for` has waited past `drain_after` and is `draining` |
| `quick-lane` | a quick job, and the quick lane's 2 slots are taken |
| `emptying` | an exclusive job, waiting for every running or starting job (and what take-slot holds or admits before it) to end |
| `load` | an exclusive job with a quiet load, the machine empty: the load average last read is `load`, its quiet load `load_limit`, and it has been below it for `calm_ms` (0 while at or above it); it starts once that reaches a minute |
| `exclusive` | exclusive job `exclusive_id` runs, so nothing starts; or it waits, queued ahead of this job, which is held back for it (a critical job is never held back by a waiting one) |
| `polite` | marshal is polite: it would fit beside what runs in the full budget, but not in the polite one (a critical or quick job's units count against it too) |
| `alone` | marshal is polite and the job is bigger than the polite budget: it runs alone, starting once nothing else of marshal's runs or starts, and holds back what is queued behind it meanwhile |
| `for-alone` | the job `alone_id`, bigger than the polite budget, runs alone, so nothing starts; or it waits to, queued ahead of this job, which is held back for it |
| `reserved` | marshal is reserved for the owner `reserved_for`, and this job is another owner's and not quick: it keeps its place, and is weighed as a held job is until the reservation ends |
| `low` | a low job (`--low`) that does not fit, or would not end before a waiting job not low could start: it waits for spare room and holds nothing back |
| `restart` | a critical or exclusive job, while a `restart` with `wait` waits for the running critical and exclusive jobs to end: it starts once the daemon has restarted |
| `starting` | it starts at the daemon's next look |
| `held` | it is held (`hold`) |
| `queue-held` | the whole queue is held (`pause`) |

`marshal status --json` gives a queued job the same reason as `why` (the words in the table, with
`behind` when `why` is `behind` and `draining_for` when it is `draining-for`); `ls` and `status --json` read it from a `snapshot` request, and a
job that started in between has none.

**Across a restart.** The daemon writes every reply it has given before it restarts, and carries
out no request that arrives while it hands over: those connections close unanswered. So a
connection that closes before its reply means the request was not carried out, and the client
connects again and asks again; marshal's command line does so for up to 30 seconds. A `wait` goes on
waiting across a restart that way, and is answered by the new program.

A client asks for a snapshot without knowing the daemon's age: a daemon older than the request
refuses it with `no such request: `snapshot``.

## The critical priority, and what marshal 0.4 wrote

A job has one priority: low (`"low":true`), normal, urgent (`"urgent":true`) or critical
(`"critical":true`). A critical job is a development job: nothing says a lane for it. Marshal 0.4
had a landing lane where the critical priority is now, and these members replaced its own:

| marshal 0.4 | now | where |
|---|---|---|
| `"landing":bool` | `"critical":bool` | a job (`submit`, every listed job, every event, `history --json`, the remote API's `Job`) |
| `"landing":id or null` | `"critical":id or null` | `status`, a snapshot's `usage` |
| `"landing":bool` in `take_slot` | `"land":bool` | `status`: a take-slot run holds `land.lock` |
| `"why":"lane"` | `"why":"critical-busy"` | a queued critical job waiting for the running one |
| `"include_landing"`, `"skipped_landing"` | `"include_critical"`, `"skipped_critical"` | `kill_many`, `hold_many`, `release_many` |
| `"lane":"landing"` in `amend` | `"priority":"critical"` in `priority` | making a queued job critical |
| `landing-done` | `critical-done` | a watch's condition |
| a key's `+landing` | `+critical` | `memory.json`, `stats` |

Nothing writes the old members. They are **read**, so that an upgrade loses nothing: a job's
`landing`, wherever a job is read (the restart state, the event log, a `submit` from a 0.4 client, a
reply from a 0.4 daemon), is its `critical`; a status's `landing` is its `critical`; `lane` as a
reason is `critical-busy`; and a `memory.json` key with `+landing` is the same key with `+critical`.
A 0.4 client reading this daemon's replies finds no `landing` on a job, which it requires, and says
so (`marshal restart` ends that: the command line and the daemon are then one version); its
`amend` with `"lane":"landing"` and its `include_landing` are not taken. A 0.4 daemon ignores a new
client's `critical` and runs the job as a normal one, and refuses `"priority":"critical"`.

## The event log

`events.jsonl` holds one line per step, the job object above preceded by `ts` (milliseconds since
1970) and `event`: `submitted` (adds `spec`, the fields of the `submit` request but `op`, and for a
`rerun` `rerun_of`, the job run again), `ready` (a job that waited for others joins the queue),
`held`, `released` and `prioritized` (a hold by hand begins or ends, a queued job is given a
priority), `promoted` (a low job that waited `low_promote_after` became a normal job), `amended` (the job's settings were changed by `amend`; adds `changes`, an object with a
member per changed setting, `deadline_ms`, `units`, `mem`, `label`, `retries`, `quiet_ms`, `after`
(`{"ids":[...],"any":bool}`), `lane` (`"dev"`, `"quick"` or `"exclusive"`), `critical` (bool) or `quiet_load`
(dropped on leaving the exclusive lane), each `{"from":OLD,"to":NEW}`, and `spec`, the job's spec as amended,
which `rerun` submits), `paused` and `resumed` (a running job's), `raised` (a running job that used more than
it weighed for `raise_after` weighs what it used, in its `units`), `started` (adds `pgid` and `pid`, the job's
main process, and `backfilled_ahead_of`, the id of the draining job it started ahead of, when it
backfilled during a drain), and one ending, `finished`, `timeout` (its deadline), `quiet` (its quiet timeout),
`killed`, `cancelled` (a job whose dependency failed) or `lost`, which adds `run_ms` and `exit`, the status `wait` exits with. `lost`
also adds `pgid` and `group_alive`, whether the job's processes were still running when the new
daemon looked. A job that is retried ends each attempt with its ending event, which adds
`"retrying":true`, and then records `retry` (adds `delay_ms`), with `attempt` the attempt to come;
so its last event is an ending only once the job has ended. An ending event may also carry
`peak_rss`, the most memory the job's process tree was measured holding, in bytes; `stats` reads it
where present.

`marshal history --json` prints `{"jobs":[{"id","kind","critical","outcome","exit","duration_ms",
"ended_at","peak_rss"}...],"unreadable":N}` (with `label` for a job that has one and `"amended":true`
for one `amend` changed), newest first (`ended_at` is `ts` of the ending event,
an instant in milliseconds whatever the caller's time zone; the table `history` prints shows it in
local time; `peak_rss` null where unknown, `outcome` one of `ok`, `failed`, `signal`, `killed`,
`timeout`, `quiet`, `cancelled`, `lost`). `marshal stats --json` prints `{"kinds":[{"kind","count","ok","success_pct",
"timeouts","p50_ms","p90_ms","max_ms","deadline_ms","peak_p50","peak_max"}...],"unreadable":N}`;
the percentiles and peaks are null where no job has one; `peak_p50` and `peak_max` are bytes
(as are `peak_rss` in `history --json` and `rss` and `peak_rss` in `status --json`), where the table shows them rounded. `unreadable` counts the log lines skipped.

## Watching events

`watch` is the one request answered by a stream: the daemon writes lines until the watch ends and
then closes the connection, which serves nothing else. A line is `{"ok":true,"event":EVENT}` (one
event, as the log holds it), `{"ok":true,"events":[EVENT...]}` (the events already logged that the
request asked for, together), or `{"ok":false,"error":"..."}`, the last line of a stream that ends
badly. `mode` says how it goes:

| `mode` | Answers |
| --- | --- |
| `once` | the first event the condition is met by, one `event` line, then the end; the end of a `since` that finds one at once |
| `past` | one `events` line with every logged event the condition lets through (from `since` and `since_id` on), then the end |
| `follow` | the same `events` line when `since` or `since_id` asks for one, then an `event` line for each matching event as it is logged, until the client leaves |

`since` is inclusive; `since_id` keeps the events of jobs numbered from it on. Without either, `once`
and `follow` see only events logged after the daemon registers them, and `past` all of them.

A condition `cond` is one of

```
idle
job=<id>[,<id>...]
<name>[:<filter>[,<filter>...]]
```

where `<name>` is `ended` (any ending event: `finished`, `timeout`, `quiet`, `killed`, `cancelled`,
`lost`), `failed` (an ending whose outcome is not `ok`), `critical-done` (an ending of a critical
job), `started`, `submitted`, `ready`, `retry`, `held`, `released`, `paused`, `resumed`,
`prioritized`, `amended`, `promoted` (each the event of that name) or `any`, and a `<filter>` is `kind=<k>`,
`outcome=<o>` (for `ended`, `failed`, `critical-done` and `any`) or `label=<text>` (the job's label
contains `text`; it takes the rest of the filter, commas included, so it is written last), each at
most once. An event's
outcome is `ok` for `finished` with `exit` 0, `failed` for `finished` with any other `exit`, and the
event's name for `timeout`, `quiet`, `killed`, `cancelled` and `lost`; other events have none. `idle` and
`job=` are conditions of state and so only for `once`: `idle` is met when nothing runs, is queued,
waits for other jobs or waits to retry,
at once when it already is, and answered with `{"ts":T,"event":"idle","running":0,"queued":0}`;
`job=` when every job has ended (an attempt that is retried does not end it), at once when all have, and answered with the ending event of the
job that ended last. A job id the daemon has not numbered is refused (`no job N`), and so is a
condition that does not parse (`bad condition: ...`).

The daemon never waits for a reader. Each stream holds 256 replies; a reader that lets it fill is
dropped: its oldest reply is removed, its last line is `{"ok":false,"error":"events were dropped:
..."}` and the connection closes. A daemon that stops ends its streams with `"the daemon stopped"`;
one that restarts closes them without a last line, and the client connects again and asks with `since`
(the time the wait began, or of the last event it saw), which finds what happened while the daemon
handed over.

## The restart state

`state.json` in marshal's home is what a restarting daemon hands to the program it becomes, which
reads and removes it. It is one JSON object: `version` and `pid` of the daemon that wrote it,
`saved_at`, `began_at` (when the daemon first started), `next_id`, `queue` (in order), `running`,
`ended` (the last ten, oldest first), `ticket` (its waiting ticket in take-slot's directory, or
null), `queue_held` (false when absent), `waiting` (jobs waiting for others or waiting to retry;
missing reads as `[]`) and `polite` (what the user last set polite mode to by hand:
`{"fraction":F,"window":"<key>"}`, `fraction` 0 for off and `window` the window of
`polite_schedule` it was said in, `""` for none; null or absent for no setting) and `reserve` (the
reservation that stood: `{"owner":O,"until":<ms since 1970>}`; null or absent for none). Each job holds `id`, `spec` (the fields of a `submit` request but `op`),
`state`, `submitted_at`, `arrived` (microseconds, take-slot's order), `started_at`, `ended_at`,
`deadline_ms`, `expected_ms`, `log`, `pid`, `pgid`, `outcome`, `killed`, `timed_out`, `sample`,
`rss` (bytes the job's processes hold as last measured), `peak_rss` (the most it has held), `held`,
`priority` and `urgent_at` (when it joined the urgent band, in microseconds since 1970, which
orders the band; 0 outside it), `placed` (what orders a queued job among those of its priority,
present only once a move, `priority --up` or `--down`, gave it a mark other than `arrived`; absent
reads as `arrived`), `paused_ms` (how long the job's earlier pauses lasted),
`paused_at` (when its current pause began, 0 while it is not paused; a job saved with one stays
paused), `attempt` and `retry_at` (when a job waiting to retry queues again), `reserved` and
`reserved_learned` (its effective reservation, and whether learned peaks taught it; a job saved
without them reads as -1 and false, and the new program learns its reservation again from the
peaks it read from `memory.json` or the event log), `reserved_from` (where the reservation came from, as `resv_from`
in a listing; absent or `""` reads as `kind` for a learned one, else `given` or `none`), `quiet_stopped` (a job being stopped, `timed_out`, is stopped
for its quiet timeout rather than its deadline; false when absent), and `duration_learned` (whether
`expected_ms` was learned from its kind's runs; false when absent, so a drain counts the job by its
deadline). A job's label is the `label`
member of its saved `spec`, absent for none, so state saved before labels reads with no label; its
quiet timeout is the spec's `quiet_ms` the same way. The quiet clock is not saved: the new program
starts every running job's again, from its log as it finds it. State written
without `rss`, `peak_rss` or `retry_at` reads them as 0, so the measured memory of a running job
carries across a restart; without `held`, `priority`, `urgent_at`, `paused_ms` or `paused_at` as
false and 0; and without `attempt` as 1. A waiting job's pending dependencies are not saved: the
new program looks again at each job in its `after`. Times are
milliseconds since 1970, and a time that has not come yet is 0. A file written by another process
than the one reading it is not taken over.

## The step protocol

A step of a [job type](jobs.md) is any program. Besides its exit status, it tells marshal things by
printing lines on its standard output, each a line of its own that begins `=== `, then a kind in
capitals and its words, separated by spaces:

| Line | Meaning |
| --- | --- |
| `=== STEP <part>` | The step has reached a part of its work (any words). Only for the log. |
| `=== EXIT <code>` | The code the step's success test reads in place of its process's exit code; the last one counts. For a wrapper whose own status means nothing. |
| `=== HEAD <sha>` | The commit this pass built: 4 to 64 lowercase hexadecimal digits. Later steps of the pass see it as `${head}` and `$MARSHAL_HEAD`; the last one counts. |
| `=== FAIL <test> [<branch>]` | A test failed (one word: a name, a path), and where the step knows, the value of the bisected parameter, a branch, to blame. Later steps of the pass see the failing tests in `$MARSHAL_FAILS`. |
| `=== RESULT green` / `=== RESULT red` | The step's verdict. `red` fails the step whatever its code; a step whose `result` is set needs a last `green` to pass. |

A line that does not begin `=== ` followed by one of these kinds is the step's own output and is
left alone, so `=== RUN TestThing` and `==========` mean nothing to marshal. A line of one of these
kinds written wrong (`=== HEAD xyz`, `=== RESULT maybe`, `=== EXIT many`) is not read, and the run's
log says so. A `\r` before the line's end is ignored, and so are spaces around the words.

A program reporting through these lines need not know it runs under marshal: a test runner that
prints `=== FAIL <file>` for each failing file, say, lets a train blame branches by its failures. A
`fail_map` step turns failures that name no branch into ones that do: it runs after a red gate with
the failing tests in `$MARSHAL_FAILS` and prints `=== FAIL <test> <branch>` for those it can place.
