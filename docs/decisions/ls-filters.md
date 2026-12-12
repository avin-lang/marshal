# `marshal ls`: filters, and rows fitted to the terminal

## What was decided

**Filters.** `marshal ls` takes `--running`, `--queued`, `--ended`, `--owner <name>`,
`--lane <dev|quick|landing|exclusive>` and `--kind <kind>`, in any order, beside `--compact` or
without it. A job is listed when it passes every filter given.

- The three state filters are one filter: more than one lists their union, none lists every state.
  `--running` is a job that has started and not ended (a paused one included); `--queued` is every
  job still to run (queued, settling, held, waiting for others, waiting to retry), which is
  `notRunYet`, the same set `kill --queued` stops; `--ended` is a job with an outcome.
- `--owner` compares with the OWNER cell as `ls` shows it, so `--owner -` lists the jobs with no
  owner. The match is exact and case-sensitive, as `kill --owner` is.
- `--lane` takes the four names `amend --lane` takes and refuses any other with the same words.
- `--kind` is the kind's name without the lane and band marks the KIND cell carries (`test`, not
  `test*`).
- A filter given twice keeps its last value. A missing value, an unknown lane or a word `ls` does
  not take is exit 2 with a message naming it.
- The header is printed even when no job passes, and the exit status is 0: the listing is a table,
  and an empty table is not a failure.
- The filters are applied by the command line to the daemon's `ls` reply. The protocol does not
  change, so a newer `marshal` filters the listing of any older daemon.

**Width.** Where standard output is a terminal that reports its width, `ls` without `--compact`
puts each job on one line fitted to that width: COMMAND is cut at the right with `…`, down to 24
cells, then LABEL, down to 24 cells. No column is left out and no line is cut: on a terminal too
narrow for every column with LABEL and COMMAND at 24, the row runs past the edge, as every row did
before. The queued jobs' reasons stay in full. A newline, tab or carriage return in a command or
label shows as a space, as in `--compact`.

Where standard output is not a terminal, `ls` prints what it printed before: every row whole,
however wide, whatever `$COLUMNS` says. Tests pin this both for the function (`listingFor` with no
terminal) and for the built program.

`--compact` is unchanged.

## Why

- With thirty jobs the listing is rows of 250 cells and more, because COMMAND is printed whole; the
  wrapped lines hide the table. On a terminal nobody parses the output, so fitting loses nothing a
  reader used, and the whole command is still in `marshal status <id>`.
- Scripts and agents read the piped form, so it does not move. `$COLUMNS` is deliberately not read
  by plain `ls`: an environment variable left set by a shell would otherwise change what a script
  parses.
- Filtering in the command line needs no new request, no reply for an older daemon and no second
  place that knows what "queued" means: `listed` uses `notRunYet`, `ownerText` and the lane names
  that the rest of the program already uses.
- One fitting routine (`fittedRows` in `compact.avin`) serves both forms; `--compact` passes its
  column order and its minima, plain `ls` passes no columns to drop and larger minima.

## The premise about `--compact`

The item reported that `--compact` cuts LABEL to a fixed 16 cells and COMMAND to a fixed 9. It does
not: those were the cells left at 80 columns, the width `--compact` works to where standard output
is not a terminal and `$COLUMNS` is not set (the listing was read by an agent, through a pipe).
On a terminal `--compact` already gave LABEL and COMMAND all the width left, and with
`COLUMNS=200 marshal ls -c` a pipe gets the same. So `--compact` was left as it is, and a test now
pins that it uses the whole width.

## Alternatives rejected

- **Filtering in the daemon** (members on the `ls` request): a protocol change, and an older daemon
  would ignore the members and list everything, which the command line would then have to detect.
  The reply is at most the live jobs and ten ended ones, so there is nothing to save by sending less.
- **`--state <name>`** instead of three flags: `kill` and `hold` already spell these as `--queued`
  and `--running`.
- **Leaving columns out on a narrow terminal** in plain `ls`: that is what `--compact` is for, and
  the item keeps plain `ls`'s columns as they are.
- **Cutting the line at the terminal's edge** where even the minima do not fit: it would hide
  COMMAND altogether; running over shows it, as before.
- **Reading `$COLUMNS` for plain `ls` through a pipe**: changes what scripts read.
- **Exit 1 when no job passes the filters** (as `kill` with a selector does): `kill` then did
  nothing, which is worth a status; a listing with no rows is still the answer asked for.

## Review with the user

- **The minima, 24 cells each for COMMAND and LABEL.** Chosen as enough to tell one job from its
  neighbours (`sysl test compiler --fi…`); a different number is a one-line change
  (`ListCommandMin`, `ListLabelMin`).
- **`--compact` through a pipe still works to 80 columns** unless `$COLUMNS` is set, which is where
  the short LABEL and COMMAND in the report came from. An agent that wants more sets `COLUMNS`, or
  uses plain `ls` with a filter. Raising the default of 80 would change what scripts get today, so
  it was not done here.
- **`--queued` includes held jobs and jobs waiting for others or to retry**, as the item asked and
  as `kill --queued` has it; there is no filter for held jobs alone.
- **An empty result exits 0** and prints the header.
