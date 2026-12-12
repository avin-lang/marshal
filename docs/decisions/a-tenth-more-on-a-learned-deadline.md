# A tenth more on a learned deadline (branch `deadline-margin`)

Settled on the user's delegation 2026-12-11 (the user, 2026-12-07: "this happens often. we should
add 10% to the learned deadline."). The case: sysl's gate job had a learned deadline of about 15
minutes and needed about 15.5.

- **The learned deadline is a tenth larger**: `max(1.1 x max(2 x median, 1.5 x longest), floor)`,
  the later of twice the median and 1.5 times the longest of the last 20 successful runs, then 10%
  more, rounded up to the millisecond so it is never less than exactly 1.1 times. It is computed in
  one place, `taught` in deadline.avin, which `deadlineMs` and `jobDeadline` both use; the enforced
  deadline (`deadline_margin`, 1.5 by default) is applied on top of it, as before, and the ETA, the
  expectation's cap, the time left, `ls`, `status --json`, `stats` and the timeout all read the
  deadline the daemon gave the job, so they follow with no second copy of the formula.
- **The floor stays 5 minutes.** It is a minimum, not something learned from runs, so it gets no
  tenth: runs whose 1.1 times is still under 5 minutes keep exactly 5; runs just over it get the
  10%.
- **A run its deadline stopped is not given a tenth.** Its rule (at least 1.5 times the stopped
  run, then enforced at 1.5 times that) is already beyond any run that happened, and is unchanged.
- **Why not**, alternatives weighed:
  - *Raise `deadline_margin` instead* (1.5 to 1.65). It moves the enforcement of every learned
    deadline and is a config the user may have set; the number shown as the learned deadline would
    stay the same while the job is stopped later, and a margin of 1 (the learned deadline itself)
    would still have no room. The tenth belongs to what is learned.
  - *A fixed +N minutes* (say 1 or 2). Too much for a 5-minute job and too little for a 2-hour one;
    the miss that prompted this was proportional (3% over), and a percentage scales with the work.
  - *A bigger factor on the median or longest* (2.2 or 1.65). The same arithmetic, but it would
    change two constants in the explanation of what is learned for what is one decision: a tenth
    on top of whatever the runs teach.

