# The merge train

`share/marshal/train.zsh` merges a batch of branches onto a target branch, gates them together, and
lands the green ones. It is a plain zsh script installed with the formula (the Homebrew prefix's
`share/marshal/train.zsh`); it does the git work itself and asks marshal for one thing, the gate.

```
train.zsh [--remote R] [--target B] [--build CMD] --test CMD [--on-red report|bisect]
          [--owner NAME] [--description TEXT] [--step-deadline T] [--repo DIR] [--marshal BIN] <branch>...
```

| Option | Meaning |
| --- | --- |
| `<branch>...` | the branches to batch, in order, as the remote has them |
| `--test CMD` | the test command, run by `sh` in the merged tree (required) |
| `--build CMD` | a build command run before it (none by default) |
| `--remote R` | the remote (default `origin`) |
| `--target B` | the branch to land on (default: the one the remote's HEAD names) |
| `--on-red` | `report` (default): a red gate lands nothing; `bisect`: blame the failing branches and land the rest |
| `--owner NAME` | the owner of the gate job (default `$USER`) |
| `--description TEXT` | the gate job's description (default `train <target> <branches>`) |
| `--step-deadline T` | the gate's deadline (default `12h`) |
| `--repo DIR` | the repository (default: the current directory) |
| `--marshal BIN` | the marshal executable (default `$MARSHAL`, else `marshal`) |

Exit status: 0 when everything landed and was torn down, 1 when anything was blamed, refused or
kept, 2 for a usage error.

## What it does

1. Fetches the remote and makes a throwaway worktree on the target as the remote has it.
2. Merges each branch, as the remote has it, in the order given. A branch that does not merge is
   blamed by name; it is not gated, and with `--on-red bisect` the rest go on without it.
3. Submits the gate as `marshal run --critical --owner <o> --kind train --description <l> --deadline <t>
   --dir <worktree> -- sh -c "<build> && <test>"`. The command is the same on every train and its
   place maps to the repository, so marshal learns the gate's real peak memory and run time.
4. On green, pushes the merged commit to the target, moves the repository's own target branch on to
   it, and tears each landed branch down.
5. On red with `--on-red bisect`, gates halves of the batch to find the failing branches (the whole
   batch is blamed together where neither half fails alone), then gates the rest once more and
   lands them. A red final gate lands nothing.

## Safety rules

- Only a fast-forward of the target as the remote has it at that moment is pushed, and that very
  commit. If the target moved on, the train refuses and pushes nothing.
- Nothing is torn down unless the push succeeded and the remote now names the pushed commit. A
  refused push says so, and every branch and worktree stays.
- Branches are deleted with `git branch -d`, never `-D`; a branch's worktree is removed without
  `--force`, so a worktree with changes is kept.
- The remote's copy of a branch is deleted only where what landed contains it, so a branch amended
  or pushed again after the merge is kept.
- Whatever is kept is said, and the run is then red. Blamed branches are never torn down.

## A first train

```
git init -q --bare -b main /tmp/demo.git
git clone -q /tmp/demo.git /tmp/demo
cd /tmp/demo
printf 'test:\n\ttest ! -e broken\n' > Makefile
git add Makefile
git commit -q -m start
git push -q origin main
git switch -q -c one
echo 1 > one.txt
git add one.txt
git commit -q -m one
git push -q -u origin one
git switch -q -c two main
echo 2 > two.txt
git add two.txt
git commit -q -m two
git push -q -u origin two
git switch -q main
zsh /opt/homebrew/share/marshal/train.zsh --test "make test" one two
```

`main` on the remote is now the merge of both branches, your own `main` has followed it, and both
branches are gone, locally and on the remote. Had `make test` failed, nothing would have landed and
nothing would have been torn down; with `--on-red bisect` the branch that broke it would have been
named and kept while the other landed.

The tests are `scripts/train_test.sh`, which run the script in throwaway repositories against a stub
of `marshal` (`scripts/train_stub.sh`) that runs the gate command directly.
