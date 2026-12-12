# Avin 0.0.13 calls replace the workarounds (branch `use-avin-0013`)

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

