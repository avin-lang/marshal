# Regex budget in `marshal grep` (branch `grep-exit2`)

**Settled on the user's delegation 2026-11-10.**

- **A line on which the pattern spends the regex step budget ends the whole search with exit 2.**
  The message on stderr is `marshal: grep: line N: pattern `P` backtracked too far …`; lines already
  printed stand, `-c` prints no count, and no later line is read. Why: a count or a match list
  that silently skipped a line would be wrong in a way the caller cannot see, and GNU grep ends a
  search the same way when its matcher gives up. Alternatives: skip the line, say so, and go on
  to exit 2 at the end (more output, still a partial answer); treat the line as not matching
  (a wrong answer with exit 0 or 1).
- **The test is avin's `tryMatches`**, so the budget is a value the search sees, not a trap.

