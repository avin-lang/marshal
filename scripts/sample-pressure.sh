#!/bin/sh
# Samples macOS's memory pressure level with free and available memory, for
# deciding which level the live check waits on (design 0.6, section 3.3).
#
# Run bare, never through marshal:
#   sh scripts/sample-pressure.sh OUT.tsv [INTERVAL_SECONDS] [COUNT]
#   sh scripts/sample-pressure.sh --summary OUT.tsv
#
# Each line of OUT.tsv: epoch seconds, level (1 normal, 2 warn, 4 critical),
# free MB, available MB (free + inactive + purgeable + speculative pages),
# swap used MB.  COUNT 0 (the default) samples until killed.

set -u

if [ "${1:-}" = "--summary" ]; then
    awk -F'\t' '
        { n++; lvl[$2]++; if ($2 != 1) { s[$2] += $4; if (!($2 in lo) || $4 < lo[$2]) lo[$2] = $4 } ; all += $4 }
        END {
            if (n == 0) { print "no samples"; exit 1 }
            printf "samples %d, mean available %d MB\n", n, all / n
            split("1 2 4", ks, " "); split("normal warn critical", names, " ")
            for (i = 1; i <= 3; i++) {
                k = ks[i]; c = (k in lvl) ? lvl[k] : 0
                line = sprintf("%-8s %5d  %5.1f%%", names[i], c, 100 * c / n)
                if (k != 1 && c > 0) line = line sprintf("  available mean %d MB, min %d MB", s[k] / c, lo[k])
                print line
            }
        }' "$2"
    exit $?
fi

out=${1:?usage: sample-pressure.sh OUT.tsv [INTERVAL] [COUNT]}
interval=${2:-10}
count=${3:-0}
taken=0

while [ "$count" -eq 0 ] || [ "$taken" -lt "$count" ]; do
    level=$(sysctl -n kern.memorystatus_vm_pressure_level)
    swap=$(sysctl -n vm.swapusage | awk '{ for (i = 1; i <= NF; i++) if ($i == "used") { v = $(i + 2); sub(/M$/, "", v); print int(v) } }')
    vm_stat | awk -v t="$(date +%s)" -v lv="$level" -v sw="$swap" '
        /page size of/ { for (i = 1; i <= NF; i++) if ($i == "of") ps = $(i + 1) }
        /^Pages free:/        { f = $3 + 0 }
        /^Pages inactive:/    { in_ = $3 + 0 }
        /^Pages speculative:/ { sp = $3 + 0 }
        /^Pages purgeable:/   { pu = $3 + 0 }
        END {
            mb = ps / 1048576
            printf "%s\t%s\t%d\t%d\t%s\n", t, lv, f * mb, (f + in_ + sp + pu) * mb, sw
        }' >> "$out"
    taken=$((taken + 1))
    sleep "$interval"
done
