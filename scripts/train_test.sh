#!/bin/sh
# Tests share/marshal/train.zsh in throwaway repositories (the README's train), with a stub in place
# of `marshal` (train_stub.sh) that runs the gate command directly, so no daemon is involved:
# green lands every branch and tears each down; a red branch is bisected and blamed while the others
# land; a branch that does not merge is blamed by name, without a gate for it; a red gate with
# `--on-red report` lands nothing; and nothing is torn down when the push is refused.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
train="$root/share/marshal/train.zsh"
work=$(mktemp -d "${TMPDIR:-/tmp}/marshal-train-test.XXXXXX") || exit 1
work=$(cd "$work" && pwd)
failed=0
trap 'rm -rf "$work"' EXIT

fail() {
    echo "FAIL: $1"
    failed=1
}

printf '[user]\n\tname = test\n\temail = test@example.invalid\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' > "$work/gitconfig"
export GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_CONFIG_NOSYSTEM=1

# setup NAME: a bare remote and a clone of it holding main; $repo and $remote name them.
setup() {
    remote="$work/$1/remote.git"
    repo="$work/$1/repo"
    mkdir -p "$work/$1"
    git init -q --bare -b main "$remote"
    git clone -q "$remote" "$repo" 2> /dev/null
    printf 'start\n' > "$repo/clash.txt"
    git -C "$repo" add clash.txt
    git -C "$repo" commit -q -m start
    git -C "$repo" push -q origin main
}

# branch NAME FILE CONTENT: a branch off main, pushed, with one commit writing FILE.
branch() {
    git -C "$repo" switch -q -c "$1" main
    printf '%s\n' "$3" > "$repo/$2"
    git -C "$repo" add "$2"
    git -C "$repo" commit -q -m "$1"
    git -C "$repo" push -q -u origin "$1" 2> /dev/null
    git -C "$repo" switch -q main
}

# train NAME [OPTION...] BRANCH...: runs the script; $got is its status, the output is in
# $work/NAME/said and the stub's log of each gate in $work/NAME/gates.
train() {
    name=$1
    shift
    : > "$work/$name/gates"
    STUB_LOG="$work/$name/gates" zsh "$train" --repo "$repo" --marshal "$here/train_stub.sh" \
        --test 'test ! -e broken' --owner tester "$@" > "$work/$name/said" 2>&1
    got=$?
    [ -z "$TRAIN_TEST_VERBOSE" ] || cat "$work/$name/said"
}

said() { grep -q -- "$2" "$work/$1/said" || fail "$1: the output has no line \`$2\`"; }
gates() { [ "$(wc -l < "$work/$1/gates" | tr -d ' ')" = "$2" ] || fail "$1: $(wc -l < "$work/$1/gates" | tr -d ' ') gates, wanted $2"; }
remote_has() { git -C "$remote" rev-parse --verify --quiet "refs/heads/$1" > /dev/null; }
local_has() { git -C "$repo" rev-parse --verify --quiet "refs/heads/$1" > /dev/null; }
on_main() { git -C "$remote" cat-file -e "main:$1" 2> /dev/null; }

# Green: both land, in one gate that is a critical train job; the branches are gone everywhere, a
# branch's worktree with them, and the repository's own main has followed.
setup green
branch one one.txt 1
branch two two.txt 2
git -C "$repo" worktree add -q "$work/green/wt-one" one
train green one two
[ "$got" = 0 ] || fail "green: exit status $got, wanted 0"
said green "^train green"
said green "landed one two as "
gates green 1
grep -q -- '--critical' "$work/green/gates" || fail "green: the gate was not critical"
grep -q -- '--kind train' "$work/green/gates" || fail "green: the gate was not of kind train"
grep -q -- '--owner tester' "$work/green/gates" || fail "green: the gate had no owner"
grep -q -- "--dir " "$work/green/gates" || fail "green: the gate had no --dir"
on_main one.txt || fail "green: one.txt is not on the remote's main"
on_main two.txt || fail "green: two.txt is not on the remote's main"
remote_has one && fail "green: remote branch one is still there"
remote_has two && fail "green: remote branch two is still there"
local_has one && fail "green: local branch one is still there"
local_has two && fail "green: local branch two is still there"
[ ! -e "$work/green/wt-one" ] || fail "green: the worktree of one is still there"
[ "$(git -C "$repo" rev-parse main)" = "$(git -C "$remote" rev-parse main)" ] || fail "green: the local main did not follow"
[ "$(git -C "$repo" worktree list | wc -l | tr -d ' ')" = 1 ] || fail "green: a worktree is left behind"

# Red with bisect: the branch that breaks the gate is blamed by name and stays; the others land.
setup bisect
branch a a.txt 1
branch bad broken 1
branch c c.txt 3
train bisect --on-red bisect a bad c
[ "$got" = 1 ] || fail "bisect: exit status $got, wanted 1"
said bisect "blamed bad"
on_main a.txt || fail "bisect: a.txt did not land"
on_main c.txt || fail "bisect: c.txt did not land"
on_main broken && fail "bisect: the broken branch landed"
remote_has bad || fail "bisect: the blamed branch was torn down on the remote"
local_has bad || fail "bisect: the blamed branch was deleted locally"
remote_has a && fail "bisect: remote branch a is still there"
local_has c && fail "bisect: local branch c is still there"
[ "$(wc -l < "$work/bisect/gates" | tr -d ' ')" -gt 2 ] || fail "bisect: the red batch was not bisected"

# Branches that fail only together, split across the halves: the batch is blamed together and nothing lands.
setup together
branch x x.txt 1
branch y y.txt 1
branch z z.txt 1
train together --test 'test ! \( -e x.txt -a -e y.txt \)' --on-red bisect x y z
[ "$got" = 1 ] || fail "together: exit status $got, wanted 1"
said together "blamed: x y z"
on_main z.txt && fail "together: z.txt landed"
on_main x.txt && fail "together: x.txt landed"

# Red with the default report: nothing lands, nothing is torn down.
setup report
branch a a.txt 1
branch bad broken 1
before=$(git -C "$remote" rev-parse main)
train report a bad
[ "$got" = 1 ] || fail "report: exit status $got, wanted 1"
said report "nothing landed"
gates report 1
[ "$(git -C "$remote" rev-parse main)" = "$before" ] || fail "report: the remote's main moved"
remote_has a || fail "report: branch a was torn down"
local_has a || fail "report: local branch a was deleted"

# A branch that does not merge is blamed by name with no bisection: it is never gated, and the one
# gate that runs is over the others, which land.
setup conflict
branch c1 clash.txt one
branch ok ok.txt 1
branch c2 clash.txt two
train conflict --on-red bisect c1 ok c2
[ "$got" = 1 ] || fail "conflict: exit status $got, wanted 1"
said conflict "\`c2\` does not merge"
said conflict "blamed c2"
gates conflict 1
on_main ok.txt || fail "conflict: ok.txt did not land"
git -C "$remote" show main:clash.txt | grep -q one || fail "conflict: c1 did not land"
remote_has c2 || fail "conflict: the unmerged branch was torn down on the remote"
local_has c2 || fail "conflict: the unmerged branch was deleted locally"

# A branch the remote does not have is blamed by name before anything is built.
setup absent
branch a a.txt 1
train absent a nothere
[ "$got" = 1 ] || fail "absent: exit status $got, wanted 1"
said absent "blamed: nothere"
gates absent 0
remote_has a || fail "absent: branch a was torn down"

# The remote's main moved after the branches were cut but before landing: the merged commit was
# built on the old main, so the push would not be a fast-forward. It is refused, nothing is torn down.
setup moved
branch a a.txt 1
git clone -q "$remote" "$work/moved/other" 2> /dev/null
printf 'later\n' > "$work/moved/other/later.txt"
git -C "$work/moved/other" add later.txt
git -C "$work/moved/other" commit -q -m later
mkdir -p "$work/moved/bin"
printf '#!/bin/sh\ngit -C "%s" push -q origin main\nexec sh "%s" "$@"\n' "$work/moved/other" "$here/train_stub.sh" > "$work/moved/bin/marshal"
chmod +x "$work/moved/bin/marshal"
STUB_LOG="$work/moved/gates" zsh "$train" --repo "$repo" --marshal "$work/moved/bin/marshal" --test 'true' a > "$work/moved/said" 2>&1
got=$?
[ "$got" = 1 ] || fail "moved: exit status $got, wanted 1"
said moved "refused"
said moved "nothing is torn down"
remote_has a || fail "moved: branch a was torn down"
on_main a.txt && fail "moved: a.txt landed on a moved main"

# A refused push: nothing is torn down, the worktree and both copies of every branch stay.
setup push
branch one one.txt 1
branch two two.txt 2
git -C "$repo" worktree add -q "$work/push/wt-one" one
printf '#!/bin/sh\necho "no pushes" >&2\nexit 1\n' > "$remote/hooks/pre-receive"
chmod +x "$remote/hooks/pre-receive"
train push one two
[ "$got" = 1 ] || fail "push: exit status $got, wanted 1"
said push "the push was refused: nothing landed, and nothing is torn down"
for b in one two; do
    remote_has "$b" || fail "push: remote branch $b was torn down"
    local_has "$b" || fail "push: local branch $b was deleted"
done
[ -d "$work/push/wt-one" ] || fail "push: the worktree of one was removed"
on_main one.txt && fail "push: one.txt is on the remote's main"

# Usage: no test command, no branch, and an unknown option are refused with 2.
zsh "$train" --repo "$repo" one > "$work/usage1" 2>&1
[ $? = 2 ] || fail "usage: no --test was not refused with 2"
zsh "$train" --repo "$repo" --test true > "$work/usage2" 2>&1
[ $? = 2 ] || fail "usage: no branch was not refused with 2"
zsh "$train" --repo "$repo" --test true --bogus one > "$work/usage3" 2>&1
[ $? = 2 ] || fail "usage: an unknown option was not refused with 2"
grep -q "no option .--bogus" "$work/usage3" || fail "usage: the unknown option was not named"

if [ "$failed" = 0 ]; then
    echo "train script: ok"
fi
exit "$failed"
