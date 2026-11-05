#!/usr/bin/env bash
# Count the tests a Maven run actually executed, so README and the docs never carry a hand-written
# number again. Surefire and Failsafe each drop one "<class>.txt" per test class whose first summary
# line is "Tests run: N, Failures: ...".
#
# Only reports written after the marker are summed: `mvn test` without `clean` reuses target/, so a
# test class deleted since the last run would otherwise still be counted.
#
# Usage:
#   . scripts/lib-test-counts.sh
#   tc_marker
#   <run the build>
#   tc_count target/surefire-reports      # -> 43
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.

tc_marker() {
    TC_MARKER="$(mktemp)"
    export TC_MARKER
    # find -newer compares with second granularity on this filesystem; without the pause a test
    # class finishing in the same second as the marker would be skipped.
    sleep 1
}

tc_count() {
    # tc_count <report-dir> -> total "Tests run:" over per-class reports newer than $TC_MARKER
    local dir="$1" total=0 file n
    [ -d "$dir" ] || { printf '0'; return 0; }
    if [ -z "${TC_MARKER:-}" ] || [ ! -f "$TC_MARKER" ]; then
        TC_MARKER="$(mktemp)"
        export TC_MARKER
    fi
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        n="$(sed -n 's/^Tests run: \([0-9][0-9]*\).*/\1/p' "$file" 2>/dev/null | head -1)"
        case "$n" in
            '' | *[!0-9]*) continue ;;
        esac
        total=$((total + n))
    done < <(find "$dir" -maxdepth 1 -name '*.txt' -newer "$TC_MARKER" 2>/dev/null)
    printf '%s' "$total"
}
