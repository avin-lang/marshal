# Waiting for other jobs beside holding, pausing and the urgent band (merge of `depends` and `pause-resume`)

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

