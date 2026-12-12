# `marshal amend` changes a job's lane (branch `amend-lane`)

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
