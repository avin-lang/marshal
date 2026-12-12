#!/bin/sh
# Builds the release tarball of marshal: scripts/release.sh <version> --out <dir>
#
# It refuses unless the working tree is clean and avin.hocon gives the package <version>. Then it
# builds marshal -O2 with $AVIN (default: `avin` on PATH), stages `bin/marshal` and,
# under `share/marshal`, the files of `share/marshal/` that git tracks (an ignored build cache or any other
# untracked file under `share/marshal/` is never staged), checks that the staged executable's
# `marshal version` begins `marshal <version>` and that the staged files are exactly the tracked
# shared files and `bin/marshal`, and writes <dir>/marshal-<version>-darwin-arm64.tar.gz, whose
# file list is checked the same way.
#
# It makes no tag, no GitHub release and no formula change: it ends by printing the tarball's
# sha256 and the commands that come next, as text. Each step prints one line with its name and exit
# code; a step's output is in <dir>/logs/<step>.log, and a failed step's last lines are printed.
repo=$(cd "$(dirname "$0")/.." && pwd) || exit 1
avin=${AVIN:-avin}

usage() {
    echo "usage: scripts/release.sh <version> --out <dir>" >&2
    exit 2
}

version=""
out=""
while [ $# -gt 0 ]; do
    case "$1" in
    --out)
        [ $# -ge 2 ] || usage
        out=$2
        shift 2
        ;;
    -*) usage ;;
    *)
        [ -z "$version" ] || usage
        version=$1
        shift
        ;;
    esac
done
[ -n "$version" ] && [ -n "$out" ] || usage

# <dir> is read from where the script was started. Inside the tree it must be one git ignores, or
# the script's own logs would make the tree it checks unclean.
case "$out" in
/*) ;;
*) out="$PWD/$out" ;;
esac
case "$out/" in
"$repo"/*)
    if ! git -C "$repo" check-ignore -q "$out"; then
        echo "release.sh: --out $out is inside the tree and not ignored: name a directory outside it" >&2
        exit 2
    fi
    ;;
esac
mkdir -p "$out/logs" || exit 1
out=$(cd "$out" && pwd) || exit 1
name="marshal-$version"
asset="$name-darwin-arm64.tar.gz"
tarball="$out/$asset"
work=$(mktemp -d "${TMPDIR:-/tmp}/marshal-release.XXXXXX") || exit 1
stage="$work/stage"
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# step NAME COMMAND...: runs one step with its output in <out>/logs/NAME.log, and prints its name
# and exit code. A step that fails ends the script with that code, after its last lines.
step() {
    step_name=$1
    shift
    "$@" > "$out/logs/$step_name.log" 2>&1
    code=$?
    echo "step $step_name: exit $code"
    if [ "$code" != 0 ]; then
        tail -20 "$out/logs/$step_name.log"
        echo "release.sh: $step_name failed; its output is in $out/logs/$step_name.log"
        exit "$code"
    fi
}

# The files a release holds, one per line and sorted: bin/marshal, and each tracked file of share/marshal/
# under share/marshal.
expected_files() {
    {
        echo "bin/marshal"
        git -C "$repo" -c core.quotePath=false ls-files share/marshal
    } | LC_ALL=C sort
}

# same_files WHAT FILE: FILE lists exactly the files a release holds, or the difference is printed
# (`<` a file missing, `>` a file that must not be there).
same_files() {
    expected_files > "$work/expected"
    if ! diff "$work/expected" "$2"; then
        echo "$1 does not hold exactly the tracked files of share/marshal/ and bin/marshal"
        return 1
    fi
    echo "$1 holds $(wc -l < "$2" | tr -d ' ') files, the tracked files of share/marshal/ and bin/marshal"
}

check_tree() {
    dirty=$(git -C "$repo" status --porcelain) || return 1
    if [ -n "$dirty" ]; then
        echo "the working tree is not clean:"
        echo "$dirty"
        return 1
    fi
    echo "the working tree is clean, at $(git -C "$repo" rev-parse HEAD)"
}

# The version of the manifest's `package` block.
manifest_version() {
    sed -n '/^package/,/}/s/.*version = "\([^"]*\)".*/\1/p' "$repo/avin.hocon" | sed -n 1p
}

check_version() {
    case "$version" in
    *[!0-9.]* | .* | *. | *..*)
        echo "\`$version\` is not a version: three numbers, such as 0.5.0"
        return 1
        ;;
    esac
    case "$version" in
    *.*.*.*) echo "\`$version\` is not a version: three numbers, such as 0.5.0"; return 1 ;;
    *.*.*) ;;
    *) echo "\`$version\` is not a version: three numbers, such as 0.5.0"; return 1 ;;
    esac
    have=$(manifest_version)
    if [ "$have" != "$version" ]; then
        echo "avin.hocon gives the package version \`$have\`, not $version: change it there (and Version in"
        echo "dev/avinlang/marshal/protocol/protocol.avin), commit, and run this again"
        return 1
    fi
    echo "avin.hocon gives the package version $version"
}

build() {
    mkdir -p "$stage/$name/bin" || return 1
    (cd "$repo" && "$avin" build . -O2 -o "$stage/$name/bin/marshal")
}

# share/marshal/ as the commit holds it, which is the working tree's tracked files since the tree is clean.
stage_share() {
    mkdir -p "$work/archive" "$stage/$name/share" || return 1
    git -C "$repo" archive HEAD share/marshal | tar -x -C "$work/archive" || return 1
    mv "$work/archive/share/marshal" "$stage/$name/share/marshal" || return 1
    echo "staged share/marshal/ at $(git -C "$repo" rev-parse HEAD) as share/marshal"
}

# The staged executable is the version being released: a home of its own keeps it from asking the
# machine's daemon, and `version` starts none.
check_executable() {
    mkdir -p "$work/home" || return 1
    first=$(MARSHAL_HOME="$work/home" "$stage/$name/bin/marshal" version | sed -n 1p)
    if [ "$first" != "marshal $version" ]; then
        echo "the staged executable says \`$first\`, not \`marshal $version\`: Version in"
        echo "dev/avinlang/marshal/protocol/protocol.avin is not avin.hocon's"
        return 1
    fi
    echo "the staged executable says: $first"
}

check_staged() {
    (cd "$stage/$name" && find . \( -type f -o -type l \) | sed 's|^\./||' | LC_ALL=C sort) > "$work/staged" || return 1
    same_files "the staging directory" "$work/staged"
}

package() {
    rm -f "$tarball"
    COPYFILE_DISABLE=1 tar -czf "$tarball" -C "$stage" "$name" || return 1
    tar -tzf "$tarball" | grep -v '/$' | sed "s|^$name/||" | LC_ALL=C sort > "$work/packed" || return 1
    same_files "$asset" "$work/packed"
}

step 01-tree check_tree
step 02-version check_version
step 03-build build
step 04-stage stage_share
step 05-executable check_executable
step 06-files check_staged
step 07-package package

sha=$(shasum -a 256 "$tarball" | sed 's/ .*//')
[ -n "$sha" ] || { echo "release.sh: cannot hash $tarball"; exit 1; }
cat <<EOF
tarball: $tarball
sha256: $sha

Nothing is tagged, released or changed in the formula. What comes next, by hand:

  gh release create v$version "$tarball" --repo avin-lang/marshal --target $(git -C "$repo" rev-parse HEAD) --title "marshal $version" --notes-file <notes>

in Formula/marshal.rb of the homebrew-tap repository, these two lines, then committed and pushed:

  version "$version"
  sha256 "$sha"

  sudo -n -u work -H /opt/homebrew/bin/brew update
  sudo -n -u work -H /opt/homebrew/bin/brew upgrade avin-lang/tap/marshal
  marshal restart
  marshal version
EOF
