## Sharing the machine with take-slot.zsh

marshal can share the machine with `take-slot.zsh`, a lock-directory script some projects use for
the same purpose, through take-slot's own directory and with no change to take-slot. It is off
unless configured: `take_slot` in `config.json` names the directory, and `$MARSHAL_TAKE_SLOT_DIR`
overrides it (empty for none).

- **marshal measures take-slot's runs.** Every 2 seconds the daemon reads `slot-units/`: each file
  is named by a run's pid. A live run's whole process tree (it, its descendants, and the groups they
  lead) is measured, and the run is charged `max(measured, default_mem)` against the memory budget,
  as a running job of level normal by its arrival. marshal cannot stop a take-slot run, so it is
  never preempted or evicted; an `--exclusive` job waits for it as for any running job. A file whose
  pid is dead is ignored (take-slot removes it).
- **take-slot counts marshal's jobs.** Each running job that is not critical is written as
  `slot-units/<its pid>`, holding its weight in take-slot's whole units, under take-slot's
  `slot-units.mutex`, and removed when it ends however it ends. The weight is the job's peak cores
  as learned for its kind (the highest of its last 10 runs; a new subcategory uses its parent's), or
  the cores it has used so far where more, rounded up, and at least 1.
- **One landing lane.** A critical job takes `land.lock` before it starts, as take-slot's `LANDING`
  runs do, and holds it, in its pid, until it ends: on success, failure, a kill, or after a daemon
  restart has taken it over. While several critical jobs run, the lock names one of them and passes
  to another when that one ends. While a take-slot landing holds the lock, critical jobs wait, and
  their WHY says `land.lock held by take-slot`; other jobs are not held.

`ls` and `status` show take-slot's share in one line, `take-slot: 2 runs charged 16G (measured
3.1G); land.lock free`, and `status --json` has it under `takeSlot` (`holders` with each run's pid,
`measured` and `charged`; `charged` in all; `landing`, the lock holder's pid, and `landingJob`, the
marshal job holding it). A job held back by take-slot's memory says so in its WHY: `blocked (needs
3.0G, 2.0G free; take-slot holds 8.0G)`.

take-slot's waiters (`slot-waiting/`) are not read, and marshal writes no ticket there: take-slot
counts units, not memory, so it waits for marshal's running jobs only by their units.
