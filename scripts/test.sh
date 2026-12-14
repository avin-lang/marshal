#!/bin/sh
# Builds marshal and runs every test: the unit tests, and the end-to-end tests, which drive the
# executable just built through $MARSHAL_BIN. $AVIN names the avin compiler (default: `avin` on
# PATH); arguments are passed to `avin test` (a filter, for one).
cd "$(dirname "$0")/.."
avin=${AVIN:-avin}
mkdir -p .avin/test
# Never the real take-slot directory: each end-to-end test gives its daemon one of its own.
export MARSHAL_TAKE_SLOT_DIR=
export AVIN="$avin"

# The end-to-end tests record each home they make in .avin/test/homes. However this script ends
# (finished, interrupted, terminated), a daemon still running under one of those homes is ended
# here: first TERM, then KILL, and only when the process really is this tree's marshal. Then the
# home itself is removed (the home of a test that failed before its own clean-up, logs and all),
# unless its pid file still names a live process, which is then not this tree's to remove.
bin="$PWD/.avin/test/marshal"
reap() {
    [ -z "$follower" ] || kill "$follower" 2>/dev/null
    for entry in .avin/test/homes/*; do
        [ -f "$entry" ] || continue
        home=$(sed -n 1p "$entry")
        [ -n "$home" ] && [ -d "$home" ] || continue
        pid=$(cat "$home/daemon.pid" 2>/dev/null)
        case "$pid" in
        ''|*[!0-9]*) ;;
        *)
            case "$(ps -p "$pid" -o command= 2>/dev/null)" in
            "$bin daemon"*)
                kill -TERM "$pid" 2>/dev/null
                for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
                kill -KILL "$pid" 2>/dev/null
                for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
                ;;
            esac
            kill -0 "$pid" 2>/dev/null && continue
            ;;
        esac
        rm -rf "$home"
    done
    rm -rf .avin/test/homes
}
trap 'reap' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# The trap above is itself tested (by running a copy of this script, which must not recurse).
[ -n "$STUB_ROOT" ] || sh scripts/exit_trap_test.sh || exit $?
# So is scripts/release.sh, against a stub of the compiler: what it stages and what it refuses.
[ -n "$STUB_ROOT" ] || sh scripts/release_test.sh || exit $?
# And the merge train, against a stub of marshal, in throwaway repositories.
[ -n "$STUB_ROOT" ] || sh scripts/train_test.sh || exit $?
"$avin" build . -o .avin/test/marshal || exit $?
# The whole report is kept in .avin/test/last.log, and each failing test (its FAIL line, with the
# reason and output the compiler prints under it) is shown again at the end, so a single failure in
# a long run is never lost in the scroll.
log=.avin/test/last.log
: > "$log"
# A follower shows the report as it grows; it is a child of this script, ended before the summary.
tail -f "$log" &
follower=$!
MARSHAL_BIN="$bin" "$avin" test . "$@" > "$log" 2>&1
code=$?
sleep 1
kill "$follower" 2>/dev/null
failing=$(grep -c '^  FAIL' "$log")
if [ "$failing" != 0 ]; then
    echo "--- $failing failing test(s), from $log:"
    grep -A8 '^  FAIL' "$log"
fi
exit "$code"
