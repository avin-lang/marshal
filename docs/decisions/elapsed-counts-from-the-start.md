# ELAPSED counts from the start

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

