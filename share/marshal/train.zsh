#!/bin/zsh
# The merge train: gates a batch of branches together and lands them.
#
# usage: train.zsh [--remote R] [--target B] [--build CMD] --test CMD [--on-red report|bisect]
#                  [--owner NAME] [--description TEXT] [--step-deadline T] [--repo DIR]
#                  [--marshal BIN] <branch>...
#
# It merges the branches, as the remote has them, onto the target branch as the remote has it, in
# the order given, in a throwaway worktree; submits the gate (the build command and the test
# command) as a critical `marshal run` in that worktree; and when the gate is green pushes the
# merged commit to the target (a fast-forward only), moves the repository's own target branch on to
# it, and tears each landed branch down. Exit status: 0 when everything landed, 1 when anything was
# blamed, refused or kept, 2 for a usage error.
#
# A branch that does not merge is blamed by name, without a gate. On a red gate, `--on-red report`
# (the default) lands nothing; `--on-red bisect` runs the gate over halves of the batch to blame the
# branches that fail, then gates the rest again and lands them.
#
# The safety rules: only a fast-forward of the target as the remote has it at that moment is pushed,
# and that very commit; nothing is torn down unless the push succeeded and the remote now says so;
# branches are deleted with `git branch -d`, never `-D`; a branch's worktree is removed without
# `--force`, so one with changes is kept; and the remote's copy of a branch is deleted only where
# what landed contains it. Whatever is kept is said, and the run is then red.

usage() {
    print -u2 -- "usage: train.zsh [--remote R] [--target B] [--build CMD] --test CMD [--on-red report|bisect]"
    print -u2 -- "                 [--owner NAME] [--description TEXT] [--step-deadline T] [--repo DIR]"
    print -u2 -- "                 [--marshal BIN] <branch>..."
}

die() {
    print -u2 -- "train.zsh: $*"
    usage
    exit 2
}

remote=origin
target=
build=
gatetest=
onred=report
owner=${USER:-train}
description=
deadline=12h
repo=.
mbin=${MARSHAL:-marshal}
branches=()

while (( $# )); do
    case $1 in
    --help|-h) usage; exit 0 ;;
    --remote|--target|--build|--test|--on-red|--owner|--description|--step-deadline|--repo|--marshal)
        (( $# >= 2 )) || die "$1 needs a value"
        case $1 in
        --remote) remote=$2 ;;
        --target) target=$2 ;;
        --build) build=$2 ;;
        --test) gatetest=$2 ;;
        --on-red) onred=$2 ;;
        --owner) owner=$2 ;;
        --description) description=$2 ;;
        --step-deadline) deadline=$2 ;;
        --repo) repo=$2 ;;
        --marshal) mbin=$2 ;;
        esac
        shift 2
        ;;
    --) shift; branches+=("$@"); break ;;
    --*) die "no option \`$1\`" ;;
    *) branches+=("$1"); shift ;;
    esac
done

[[ -n $gatetest ]] || die "--test is required"
(( $#branches )) || die "name at least one branch"
[[ $onred == report || $onred == bisect ]] || die "--on-red is report or bisect, not \`$onred\`"

repo=$(command git -C "$repo" rev-parse --show-toplevel) || die "$repo is not a git repository"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/marshal-train.XXXXXX") || exit 1
tree=$scratch/tree

g() {
    print -- "+ git $*"
    command git -C "$repo" "$@"
}

gq() { command git -C "$repo" "$@" }

drop_tree() {
    [[ -e $tree ]] && rm -rf "$tree"
    gq worktree prune
}

finish() {
    drop_tree
    rm -rf "$scratch"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ -z $target ]]; then
    target=$(gq ls-remote --symref "$remote" HEAD | sed -n 's|^ref: refs/heads/\([^[:space:]]*\)[[:space:]]HEAD$|\1|p' | sed -n 1p)
    if [[ -z $target ]]; then
        print -- "train: no --target given, and the remote \`$remote\` names no HEAD branch"
        exit 1
    fi
fi

print -- "=== STEP fetch"
g fetch "$remote" || { print -- "train: cannot fetch \`$remote\`"; exit 1 }
base=$(gq rev-parse --verify --quiet "refs/remotes/$remote/$target^{commit}")
if [[ -z $base ]]; then
    print -- "train: the remote \`$remote\` has no branch \`$target\`"
    exit 1
fi

missing=()
for b in "${branches[@]}"; do
    gq rev-parse --verify --quiet "refs/remotes/$remote/$b^{commit}" > /dev/null || missing+=("$b")
done
if (( $#missing )); then
    print -- "train: red: the remote \`$remote\` has no branch: $missing"
    print -- "  blamed: $missing"
    exit 1
fi

[[ -n $description ]] || description="train $target ${(j: :)branches}"

blamed=
headsha=
culprits=()

# make_tree BRANCH...: a fresh worktree on the target with each branch merged in turn. Returns 2
# and sets $blamed when a branch does not merge.
make_tree() {
    blamed=
    drop_tree
    g worktree add --detach "$tree" "$base" || return 3
    local b
    for b in "$@"; do
        print -- "=== STEP merge $b"
        if ! command git -C "$tree" merge --no-edit "refs/remotes/$remote/$b"; then
            command git -C "$tree" merge --abort
            print -- "=== FAIL merge $b"
            print -- "train: \`$b\` does not merge onto $target and the branches before it"
            blamed=$b
            return 2
        fi
    done
    return 0
}

# gate: the build and the test, as one critical job of kind train. The command is the same on every
# train, so marshal learns its real peak memory and deadline.
gate() {
    local cmd=$gatetest
    [[ -n $build ]] && cmd="$build && $gatetest"
    print -- "=== STEP gate"
    "$mbin" run --critical --owner "$owner" --kind train --description "$description" --deadline "$deadline" \
        --dir "$tree" -- sh -c "$cmd"
}

# attempt BRANCH...: merges and gates them. 0 green (the merged commit in $headsha), 1 red, 2 a
# branch does not merge ($blamed).
attempt() {
    local rc
    make_tree "$@"
    rc=$?
    if (( rc == 3 )); then
        print -- "train: cannot make the worktree $tree"
        exit 1
    fi
    (( rc == 2 )) && return 2
    gate
    rc=$?
    if (( rc == 0 )); then
        headsha=$(command git -C "$tree" rev-parse HEAD)
    fi
    drop_tree
    (( rc == 0 )) && return 0
    return 1
}

# search BRANCH...: a list known to be red: adds to $culprits the branches that fail, by gating
# halves of it, and the whole list together where neither half fails alone.
search() {
    local -a list=("$@")
    if (( $#list == 1 )); then
        culprits+=("$list[1]")
        return
    fi
    local half=$(( $#list / 2 ))
    local -a first=("${(@)list[1,half]}") second=("${(@)list[half+1,-1]}") part
    local found=0 rc side
    for side in first second; do
        part=("${(@P)side}")
        attempt "${part[@]}"
        rc=$?
        if (( rc == 2 )); then
            culprits+=("$blamed")
            found=1
        elif (( rc == 1 )); then
            found=1
            search "${part[@]}"
        fi
    done
    (( found )) || culprits+=("${list[@]}")
}

# without BRANCH...: sets $kept to $remaining minus the culprits, in order.
remaining_after() {
    kept=()
    local b
    for b in "${remaining[@]}"; do
        (( ${culprits[(Ie)$b]} )) || kept+=("$b")
    done
}

report_red() {
    print -- "train: red"
    (( $#culprits )) && print -- "  blamed: $culprits"
    print -- "  nothing landed, nothing torn down"
    exit 1
}

remaining=("${branches[@]}")
while true; do
    attempt "${remaining[@]}"
    rc=$?
    if (( rc == 0 )); then
        break
    elif (( rc == 2 )); then
        culprits+=("$blamed")
        [[ $onred == bisect ]] || report_red
    else
        [[ $onred == bisect ]] || { culprits=(); report_red }
        search "${remaining[@]}"
    fi
    remaining_after
    remaining=("${kept[@]}")
    (( $#remaining )) || report_red
done

# Landing: the commit that was gated, only as a fast-forward of the target as the remote has it now.
print -- "=== STEP check"
g fetch "$remote" "$target" || { print -- "train: cannot fetch \`$target\` from \`$remote\`"; exit 1 }
tip=$(gq rev-parse --verify --quiet "refs/remotes/$remote/$target^{commit}")
if [[ -z $tip ]] || ! gq merge-base --is-ancestor "$tip" "$headsha"; then
    print -- "train: refused: $target on $remote is now $tip, which $headsha does not contain, so landing it would not be a fast-forward; nothing was pushed, nothing is torn down"
    exit 1
fi
print -- "=== STEP push"
if ! g push "$remote" "${headsha}:refs/heads/$target"; then
    print -- "train: the push was refused: nothing landed, and nothing is torn down"
    exit 1
fi
now=$(gq ls-remote "$remote" "refs/heads/$target" | cut -f1)
if [[ $now != $headsha ]]; then
    print -- "train: after the push, $target on $remote is \`$now\`, not $headsha; nothing is torn down"
    exit 1
fi
print -- "landed $headsha on $target"

typeset -A wt
maindir=
cur=
count=0
for line in "${(@f)$(gq worktree list --porcelain)}"; do
    if [[ $line == "worktree "* ]]; then
        cur=${line#worktree }
        count=$(( count + 1 ))
        (( count == 1 )) && maindir=$cur
    elif [[ $line == "branch refs/heads/"* ]]; then
        wt[${line#branch refs/heads/}]=$cur
    fi
done

print -- "=== STEP fast-forward"
if [[ -n ${wt[$target]} ]]; then
    command git -C "${wt[$target]}" merge --ff-only "$headsha" ||
        print -- "warning: the local \`$target\` is not an ancestor of $headsha and was left where it is"
elif gq rev-parse --verify --quiet "refs/heads/$target" > /dev/null; then
    g push . "${headsha}:refs/heads/$target" ||
        print -- "warning: the local \`$target\` is not an ancestor of $headsha and was left where it is"
fi

print -- "=== STEP teardown"
g fetch --prune "$remote"
kept=()
for b in "${remaining[@]}"; do
    if [[ -n ${wt[$b]} && ${wt[$b]} != $maindir ]]; then
        if ! g worktree remove "${wt[$b]}"; then
            kept+=("$b")
            print -- "kept $b: its worktree ${wt[$b]} could not be removed"
            continue
        fi
    fi
    if gq rev-parse --verify --quiet "refs/remotes/$remote/$b^{commit}" > /dev/null; then
        if ! gq merge-base --is-ancestor "refs/remotes/$remote/$b" "$headsha"; then
            kept+=("$b")
            print -- "kept $b: $remote/$b has commits that did not land (amended, or pushed again after the merge)"
            continue
        fi
        if ! g push "$remote" --delete "$b"; then
            kept+=("$b")
            print -- "kept $b: the remote refused to delete it"
            continue
        fi
    fi
    if gq rev-parse --verify --quiet "refs/heads/$b" > /dev/null && ! g branch -d "$b"; then
        kept+=("$b")
        print -- "kept $b: git would not delete the branch with -d"
        continue
    fi
    print -- "tore down $b"
done

if (( $#culprits )); then
    print -- "train: landed ${remaining} as $headsha; blamed ${culprits}"
    (( $#kept )) && print -- "  kept: $kept"
    exit 1
fi
if (( $#kept )); then
    print -- "train: red: landed ${remaining} as $headsha, but kept $kept"
    exit 1
fi
print -- "train green"
print -- "  landed ${remaining} as $headsha"
exit 0
