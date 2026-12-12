#!/bin/sh
# Tests scripts/release.sh: a copy of it runs in a private git repository holding this tree's
# avin.hocon, .gitignore and tracked share/marshal files, with a stub in place of the compiler
# (release_stub.sh), so nothing is built and no daemon, tag, release or formula is involved.
# A file under share/marshal/ that git does not track is never in the tarball: an ignored one (a build
# cache, which leaves the tree clean) is left out, and one git would report makes the script refuse.
# The script also refuses a version that is not avin.hocon's, an executable that says another
# version, a build that fails, a staging directory with a file too many, and an --out inside the
# tree; what it writes is the tarball and its logs, and it makes no tag.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/marshal-release-test.XXXXXX") || exit 1
work=$(cd "$work" && pwd)
failed=0
trap 'rm -rf "$work"' EXIT

fail() {
    echo "FAIL: $1"
    failed=1
}

g() { git -c user.name=test -c user.email=test@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }

version=$(grep -o 'version = "[^"]*"' "$root/avin.hocon" | sed -n 1p | sed 's/.*"\(.*\)"/\1/')
[ -n "$version" ] || fail "cannot read the version of $root/avin.hocon"

# tree NAME: a committed copy of what a release reads, as $work/NAME/tree.
tree() {
    tree="$work/$1/tree"
    out="$work/$1/out"
    mkdir -p "$tree/scripts"
    cp "$root/avin.hocon" "$root/.gitignore" "$tree/"
    cp "$here/release.sh" "$tree/scripts/release.sh"
    cp "$here/release_stub.sh" "$work/$1/stub.sh"
    chmod +x "$work/$1/stub.sh"
    (cd "$root" && git ls-files -z share/marshal | xargs -0 tar -cf -) | tar -xf - -C "$tree"
    g -C "$tree" init -q
    g -C "$tree" add -A
    g -C "$tree" commit -q -m tree
}

# release NAME VERSION [MODE [SAYS]]: runs the copied script in the tree of that name, with a build
# whose executable says the version SAYS (VERSION when left out); $got is its status.
release() {
    STUB_VERSION=${4:-$2} STUB_MODE=${3:-} AVIN="$work/$1/stub.sh" \
        sh "$work/$1/tree/scripts/release.sh" "$2" --out "$out" > "$work/$1/said" 2>&1
    got=$?
}

said() { grep -q -- "$2" "$work/$1/said" || fail "$1: the output has no line \`$2\`"; }

# refused NAME STEP: the run failed at that step and wrote no tarball.
refused() {
    [ "$got" != 0 ] || fail "$1: exit status 0, wanted a refusal"
    said "$1" "^step $2: exit [1-9]"
    [ -z "$(ls "$out"/*.tar.gz 2>/dev/null)" ] || fail "$1: a tarball was written"
}

# What the tarball of the tree NAME must list: bin/marshal and its tracked share/marshal files.
wanted() {
    {
        echo "marshal-$2/bin/marshal"
        g -C "$work/$1/tree" ls-files share/marshal | sed "s|^share/marshal/|marshal-$2/share/marshal/|"
    } | LC_ALL=C sort
}

# An ignored build cache under share/marshal/, in a subdirectory and at the top, is left out.
tree ignored
mkdir -p "$tree/share/marshal/sub/.avin/build" "$tree/share/marshal/.avin"
printf 'a build cache\n' > "$tree/share/marshal/sub/.avin/build/main.o"
printf 'a build cache\n' > "$tree/share/marshal/.avin/index"
release ignored "$version"
[ "$got" = 0 ] || fail "ignored: exit status $got, wanted 0"
tarball="$out/marshal-$version-darwin-arm64.tar.gz"
if [ -f "$tarball" ]; then
    tar -tzf "$tarball" | grep -v '/$' | LC_ALL=C sort > "$work/ignored/listed"
    wanted ignored "$version" > "$work/ignored/wanted"
    diff "$work/ignored/wanted" "$work/ignored/listed" || fail "ignored: the tarball's files are not the tracked share/marshal files and bin/marshal"
    grep -q '/\.avin/' "$work/ignored/listed" && fail "ignored: an untracked file under share/marshal/ is in the tarball"
    grep -q "share/marshal/train.zsh" "$work/ignored/listed" || fail "ignored: a tracked share file is missing"
    sha=$(shasum -a 256 "$tarball" | sed 's/ .*//')
    said ignored "^sha256: $sha\$"
    said ignored "sha256 \"$sha\""
else
    fail "ignored: no tarball $tarball"
fi
for s in 01-tree 02-version 03-build 04-stage 05-executable 06-files 07-package; do
    said ignored "^step $s: exit 0\$"
done
said ignored "gh release create v$version "
said ignored "version \"$version\""
said ignored "sudo -n -u work -H /opt/homebrew/bin/brew upgrade"
said ignored "marshal restart"
[ -z "$(g -C "$tree" tag)" ] || fail "ignored: a tag was made"
[ -z "$(g -C "$tree" status --porcelain)" ] || fail "ignored: the tree was changed"
[ -f "$out/logs/03-build.log" ] || fail "ignored: no log of the build step"

# An untracked file git reports makes the tree unclean: refused before anything is built.
tree untracked
printf 'not committed\n' > "$tree/share/marshal/extra.zsh"
release untracked "$version"
refused untracked 01-tree
said untracked "share/marshal/extra.zsh"
grep -q "^step 03-build" "$work/untracked/said" && fail "untracked: it built an unclean tree"

# So does a tracked share file that was changed.
tree changed
printf '\n' >> "$tree/share/marshal/train.zsh"
release changed "$version"
refused changed 01-tree

# A version that is not avin.hocon's, or not a version at all.
tree version
release version 99.0.1
refused version 02-version
release version "$version.1"
refused version 02-version
release version v"$version"
refused version 02-version

# The package's version is its block's, on one line or several, wherever a dependency's is.
tree manifest
printf 'dependencies {\n  tui { git = "g", version = "99.0.1" }\n}\n\npackage {\n  name = "marshal"\n  version = "7.8.9"\n}\n' > "$tree/avin.hocon"
g -C "$tree" commit -q -a -m manifest
release manifest 99.0.1
refused manifest 02-version
release manifest 7.8.9
[ "$got" = 0 ] || fail "manifest: exit status $got, wanted 0"
[ -f "$out/marshal-7.8.9-darwin-arm64.tar.gz" ] || fail "manifest: no tarball"

# An executable that says another version (Version in protocol.avin left behind).
tree stale
release stale "$version" plain 0.0.1
refused stale 05-executable
said stale "marshal 0.0.1"

# A build that fails keeps its exit status, and its last lines are shown.
tree build
release build "$version" fail
[ "$got" = 4 ] || fail "build: exit status $got, wanted 4"
refused build 03-build
said build "stub: the build failed"

# A file in the staging directory that is neither bin/marshal nor a tracked share file.
tree extra
release extra "$version" extra
refused extra 06-files
said extra "bin/marshal.dSYM"

# --out inside the tree, where the logs would make it unclean; and no --out, or no version.
tree inside
out="$tree/dist"
release inside "$version"
[ "$got" = 2 ] || fail "inside: exit status $got, wanted 2"
[ ! -e "$tree/dist" ] || fail "inside: it wrote into the tree"
sh "$tree/scripts/release.sh" "$version" > "$work/inside/said" 2>&1
[ $? = 2 ] || fail "usage: no --out was not refused with 2"
said inside "^usage: scripts/release.sh <version> --out <dir>"
sh "$tree/scripts/release.sh" --out "$work/inside/out" > "$work/inside/said" 2>&1
[ $? = 2 ] || fail "usage: no version was not refused with 2"

if [ "$failed" = 0 ]; then
    echo "release script: ok"
fi
exit "$failed"
