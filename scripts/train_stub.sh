#!/bin/sh
# A stand-in for `marshal` in the train's tests: `run [options] -- <command>` logs its options and
# runs the command in --dir, with the command's own exit status.
dir=.
line="$*"
while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    [ "$1" = "--dir" ] && dir=$2
    shift
done
shift
echo "$line" >> "$STUB_LOG"
cd "$dir" || exit 1
exec "$@"
