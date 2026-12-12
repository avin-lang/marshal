#!/bin/sh
# A stand-in for the avin compiler, used only by release_test.sh to drive scripts/release.sh.
# `build . -O2 -o OUT` writes, as OUT, a script whose `version` prints `marshal $STUB_VERSION` and a
# second line, as marshal's does; any other build is refused, so a release built without -O2 fails.
# $STUB_MODE says what else the build does: `extra` leaves a second file beside OUT, `fail` exits 4
# having written nothing.
if [ "$1" != build ] || [ "$2" != . ] || [ "$3" != -O2 ] || [ "$4" != -o ] || [ -z "$5" ]; then
    echo "stub: not the release build: $*" >&2
    exit 5
fi
case "$STUB_MODE" in
fail)
    echo "stub: the build failed"
    exit 4
    ;;
extra)
    printf 'left by the build\n' > "$(dirname "$5")/marshal.dSYM"
    ;;
esac
printf '#!/bin/sh\necho "marshal %s"\necho "no daemon is running"\n' "$STUB_VERSION" > "$5"
chmod +x "$5"
