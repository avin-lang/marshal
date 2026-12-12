# Accounting: `history` and `stats` (branch `history`)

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

