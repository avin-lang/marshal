# Atomic writes and the step-cache digest (branch `step-cache-sha`)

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

