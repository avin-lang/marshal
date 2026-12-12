# Waiting for other jobs, retries and rerun (branch `depends`)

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

