# The release script, and one place for the version

## What was decided

- **`avin.hocon` is where the version is changed.** `Version` in
  `dev/avinlang/marshal/protocol.avin` stays a literal that repeats it, and `tests/version.avin`
  fails while the two differ. No test holds the version as a literal of its own: they compare with
  `marshal.Version`.
- **`scripts/release.sh <version> --out <dir>` builds the tarball and nothing else.** It refuses
  unless the working tree is clean and `avin.hocon` gives the package `<version>`; builds `-O2` with
  `$AVIN`; stages `bin/marshal` and `share/marshal`; checks the staged executable's
  `marshal version` begins `marshal <version>`; checks the staged files, and then the tarball's
  listing, against the tracked files of `stock/` plus `bin/marshal`; writes
  `<dir>/marshal-<version>-darwin-arm64.tar.gz`; prints its sha256 and, as text, the commands that
  follow (`gh release create`, the formula's `version` and `sha256` lines, `brew upgrade` as the
  `work` account, `marshal restart`).
- **`share/marshal` is `git archive HEAD stock`**, not a copy of the directory. The tree is clean,
  so the commit's `stock/` is the working tree's tracked files.
- **One line per step, with its exit code** (`step 03-build: exit 0`); a step's output goes to
  `<dir>/logs/<step>.log`, and a failed step's last 20 lines are printed before the script exits
  with the step's code. A marshal log of the run shows how far it is.
- **`--out` inside the tree is refused unless git ignores it**, since the script's logs would make
  the tree it checks unclean.
- **`scripts/release_test.sh`** runs a copy of the script in a private git repository with a
  stand-in for the compiler (`scripts/release_stub.sh`), and `scripts/test.sh` runs it beside the
  exit-trap test, before the build. It plants ignored files under `stock/` and fails if the tarball
  lists them; it also covers every refusal.

## Why

Releasing by hand had two failures in 0.4.10. The version lived in three files, each edited by hand.
And the first tarball shipped `stock/steps/git/.avin/`, a 10 MB build cache: `cp -R stock` copies
whatever is in the directory, and an ignored file leaves `git status` clean, so nothing noticed.
Staging from the commit removes the cause, and the file-list check, made once on the staging
directory and once on the tarball, catches any other way a stray file could get in (the build
leaving something beside the executable, a tar that adds `._` files).

The check of `marshal version` on the staged executable is what ties `Version` in `protocol.avin`
to the release even if the unit test was not run: a tarball whose executable says another version
is never written.

The script stops at the tarball because everything after it is outward-facing and not undone by
rerunning: a tag, a GitHub release, a push to the tap, a brew upgrade under another account, a
restart of the machine's daemon. Those stay with the person releasing, who gets them as text.

## Alternatives rejected

- **`Version` read from `avin.hocon` at build time.** This is the design wanted, and Avin has no
  way to write it: see the gap below.
- **`Version` read from `avin.hocon` at run time.** An installed marshal has no manifest beside it.
- **The script writing the version into the three files.** It would have to commit, and a release
  script that changes the tree it is checking cannot also refuse an unclean tree. With one literal
  left and a test over it, the edit is two lines.
- **`cp -R stock` followed by deleting ignored files.** It names what to remove, and the next kind
  of stray file is not on the list. Tracked files are the list.
- **`git ls-files stock` and a copy of each file.** The same result as `git archive` for a clean
  tree, with more to get wrong (modes, links, names with spaces).
- **The script making the GitHub release and editing the formula**, as avin's does part of. marshal
  releases are small and frequent, and the brief for this script was that it creates nothing
  outside `<dir>`.
- **A check of the platform.** The tarball is named `darwin-arm64` whatever machine built it.
  marshal builds only on macOS (its C headers are `libproc.h` and `mach/*`), and every release so
  far was built on this machine.

## The Avin gap

What was wanted, in `protocol.avin`: `val Version: string = <the version of this package's
avin.hocon>`, fixed when the program is built. Avin's documentation (`docs/content/spec/packages.md`
on the manifest, `system-library.md`, and `avin --help`) describes no way for a program to read its
own package's name or version, no build-time constant set by the manifest or the command line, and
no way to include a file's text at build time. The literal with a test over it is what the language
allows without a workaround such as generating a source file before the build.

## Review with the user

- **The gap above**: whether Avin should give a program its package's version (a constant such as
  `package.version`, or a build-time file include), after which `Version` becomes that and
  `tests/version.avin`'s first test goes.
- **No platform check and a fixed `darwin-arm64` name**: right while there is one release machine;
  an Intel or Linux build would need the name to follow the machine.
- **The script does not check that HEAD is `origin/dev`** (avin's release script does, with
  `--expect`). It releases whatever clean commit it is run in, and prints that commit as the
  `--target` of the `gh release create` line.
- **The printed `gh release create` line** uses `--notes-file <notes>`, left for the releaser to
  fill; 0.4.10's notes were written by hand.
