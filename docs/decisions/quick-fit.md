# Only jobs that fit the quick lane get into it (branch `quick-fit`)

## What was decided

**`--quick` is refused for a command marshal has learned will not finish within the cap.** The quick
lane has 2 slots and stops a job at 2 minutes. A command that cannot finish in 2 minutes holds a slot
for the whole cap and ends `timeout` every time; on 2026-12-11 one such command, submitted `--quick`
three times (jobs 18416, 18433, 18461), held a slot to the cap each time while other quick jobs
waited `queued (quick lane full)` for 28 minutes. So entry to the lane is checked against what
marshal has learned, by one pure rule (quick.avin's `quickUnfit`), on every way in: `submit`, `run`,
`run-type` and `train` with `--quick`, `rerun` of a quick job, and `amend <id> --quick` or
`--lane quick`. A refusal exits 2 and names what was learned and the override.

A command will not finish there when either holds:

1. **A run of it was stopped by its deadline after the cap or longer, and it has not finished
   cleanly since.** This is the overrun marshal already keeps for learned deadlines (the longest
   `timeout` since the command last exited 0, under its `cmd+dir`, `cmd` and `norm+project` keys; the
   most particular key that has one speaks). A quick run stopped at the cap is such a run; a quick
   run stopped at a shorter `--deadline` is not. One clean run of the command, in any lane, forgets
   it, exactly as it does for deadlines.
2. **Its clean runs are typically over the cap**: the most particular of its own keys (`cmd+dir`,
   `cmd`, `norm+project`) with at least `learn_min_runs` clean runs among its last `learn_window` has
   a median above 2 minutes. A key with enough runs whose median is within the cap ends the search:
   the command fits.

A command marshal knows nothing of, or too little, is admitted as before. The kind's runs in the
project (`kind+project`) and the kind's history never refuse: they cover other commands.

**`--quick-anyway` insists.** It is `--quick` with the check left out, on `submit`, `run`,
`run-type`, `train` and `amend`; `rerun <id> --quick-anyway` reruns a quick job so. The job's spec
keeps it (`quick_anyway`) while it is quick, so a `rerun` of a job that insisted insists again, and
it survives a restart; leaving the quick lane by `amend` drops it. The cap, the slots and the lane's
other refusals are unchanged: `--quick-anyway --deadline 5m` is still refused.

**A job type's own deadline gives way to the cap on `amend --quick`.** `run-type` now marks a
deadline that came from the type's file rather than `--deadline` (`deadline_of_type` in the spec, so
in `state.json` and the event log), and the job's `deadline_from` is `type` instead of `given`.
Moved into the quick lane, a type's deadline over the cap is dropped and the job gets the cap
(`deadline_from` `quick`), which is what `run-type --quick` already submits; one within the cap is
kept, and is `type` again on leaving the lane. A deadline given by `--deadline` (on `submit` or
`run-type`) or set by an earlier `amend` still refuses the move unless the same amend gives one
within the cap. This settles the "Review with the user" note of the decision "`marshal amend`
changes a job's lane".

## Why

- The lane's value is that a short job starts at once. A job that cannot finish there gets nothing
  from it (it is stopped) and takes a slot from jobs that can. Refusing at the door costs the
  submitter one message; admitting costs everyone 2 minutes a try.
- The rule reads only what marshal already learns and already persists (clean durations in
  `memory.json`, overruns recovered from the event log), so there is no new state to keep or to
  recover, and the refusal names the same numbers `ls`' FROM column and the learned deadline come
  from.
- It is the reverse of the existing hint (a kind whose p90 is under the cap is told of `--quick`),
  but stricter in what it reads: a hint may speak from a kind, a refusal only from the command's
  own keys.
- The median, not the p90: a refusal should mean "most runs would be stopped", not "one in ten
  might be".

## Alternatives rejected

- **Counting consecutive quick timeouts (refuse after N).** It needs new per-command state and its
  recovery across restarts; the overrun marshal already keeps says the same thing after one, and the
  override covers a single unlucky run.
- **Refusing only on clean runs.** A command that has never finished within 2 minutes has no clean
  quick runs at all, which is exactly the case in the evidence.
- **Moving an unfit job to the development lane silently.** The submitter asked for "at once";
  queueing it behind builds without saying so hides the change. A refusal with the reason lets them
  choose.
- **Refusing from the kind's history (`kind+project`).** A kind covers work of every size.
- **A `deadline_from` value alone, without a spec field, for the type's deadline.** `deadline_from`
  changes as a job moves through the quick lane, so the origin would be lost on the way back out.

## Review with the user

- **One stopped run is enough to refuse.** After a single `timeout` at or past 2 minutes, in any
  lane, `--quick` is refused for that command until it finishes cleanly once (anywhere) or
  `--quick-anyway` is given. A command that normally takes 30 s and hung once is therefore refused
  once its hang is the latest thing known. The alternative is to let enough clean runs within the
  cap outvote the overrun; it leaves a command that has grown slower admitted for ever, since its
  timeouts teach no duration.
- **The overrun does not outlive the event log's retention.** Overruns are recovered from
  `events.jsonl` at start; once retention has removed the `timeout` event, a restarted daemon no
  longer refuses on it (the learned deadline forgets it the same way). Clean durations are in
  `memory.json` and stay.
- **Leaving the quick lane, a type's deadline that gave way is not restored**: the job has a learned
  deadline, as a `run-type --quick` job amended out of the lane has.
- **The override's name**, `--quick-anyway`, and that `rerun` takes it as its only option.
