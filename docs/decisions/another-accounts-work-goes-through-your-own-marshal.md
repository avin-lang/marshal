# Another account's work goes through your own marshal (branch `external-mem`)

**Settled on the user's delegation 2026-11-10.** Another account cannot submit: `~/.marshal/sock` is its owner's, under a home others
cannot enter.

- **The socket stays its owner's alone.** Work that must run as another account (a Docker Desktop
  or a Homebrew owned by another user) is submitted to the owner's marshal as
  `marshal run --external --mem <size> -- sudo -n -u <account> -H <command>`, with a sudoers rule
  that names exactly that command; the README says so. Why: an account that can submit to a daemon
  can make it run any command as the daemon's owner, so opening the socket crosses a privilege
  boundary, while a sudoers rule grants one command and nothing more. Alternatives: a group-readable
  socket in a shared directory (the privilege hole above); a second daemon under the other account
  (two budgets, each admitting jobs as if the machine were its own: the overcommitment marshal
  exists to prevent); a daemon that runs jobs as the account that submitted them (needs root).

