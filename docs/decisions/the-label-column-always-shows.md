# The LABEL column always shows

**Settled by the user 2026-11-10.** Replaces "only when some listed job has a label" in the label
entries above, and the clause of the entry just above that leaves the column out where no drawn job
has a label.

- **`ls`, `history` and `top`'s job table always have the LABEL column, with an empty cell for a job
  without a label.** Its place, heading and width and cut rules are unchanged (`ls` before COMMAND,
  `history` last, `top` as a fit column of 5 to 24 cells that a screen too narrow to leave COMMAND 20
  cells still drops). Why: a column that comes and goes shifts every other column the moment the
  first labelled job appears, and a reader cannot tell "no label" from "no such column". In `top` the
  column keeps its heading's width when every cell is empty (tui 0.2.2). `status --json` and the events are unchanged:
  they still leave `label` out for a job without one. Alternative: the old rule (listings of
  unlabelled jobs stayed byte for byte as before).

