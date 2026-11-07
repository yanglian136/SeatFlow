#!/usr/bin/env bash
# Keep the perf probes and the snapshot's uri list in step with each other, and keep both
# scripts/smoke-container.sh and scripts/perf-snapshot.sh reading scripts/lib-perf-uris.sh instead
# of their own copies. Fork-free and fast, so it belongs in the static stage.
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FAILED=0
fail() { printf 'FAIL: %s\n' "$1"; FAILED=1; }
pass() { printf 'ok:   %s\n' "$1"; }

# shellcheck source=scripts/lib-perf-uris.sh
. "$ROOT/scripts/lib-perf-uris.sh"

LIB="scripts/lib-perf-uris.sh"
SMOKE="scripts/smoke-container.sh"
SNAP="scripts/perf-snapshot.sh"

# 1. The list itself has to be well formed before anything can be compared with it.
entries=0
declare -A seen_patterns=()
for entry in "${PERF_PROBES[@]}"; do
    entries=$((entries + 1))
    case "$entry" in
        *"|"*"|") fail "$LIB: entry '$entry' has more than one '|' separator"; continue ;;
        *"|"*) : ;;
        *) fail "$LIB: entry '$entry' is missing the '<pattern>|<path>' separator"; continue ;;
    esac
    pattern="${entry%%|*}"
    path="${entry#*|}"
    case "$pattern" in
        /api/*) : ;;
        *) fail "$LIB: pattern '$pattern' must be an /api micrometer uri pattern" ;;
    esac
    case "$path" in
        /*) : ;;
        *) fail "$LIB: request path '$path' must start with / (it is appended to \$API)" ;;
    esac
    expected="$(derive_pattern "$path")"
    if [ "$expected" != "$pattern" ]; then
        fail "$LIB: '$path' records under '$expected', but the entry claims '$pattern'"
    fi
    if [ -n "${seen_patterns[$pattern]:-}" ]; then
        fail "$LIB: duplicate pattern '$pattern' - the snapshot would judge the same row twice"
    fi
    seen_patterns[$pattern]=1
done
[ "$entries" -gt 0 ] || fail "$LIB: PERF_PROBES is empty, nothing generates smoke-scale traffic"
[ "$FAILED" -eq 0 ] && pass "$LIB: $entries probe entr(y/ies) well formed, patterns match their paths"

# 2. Thin rows must not also be probed, or the same uri gets two contradictory rules.
for thin in "${PERF_THIN_URIS[@]}"; do
    if [ -n "${seen_patterns[$thin]:-}" ]; then
        fail "$LIB: '$thin' is listed as budget-only AND as a probe - pick one"
    fi
done

# 3. Both consumers must go through the shared list's accessors rather than keep their own copy.
for pair in "$SMOKE:perf_probe_paths" "$SNAP:perf_snapshot_uris"; do
    file="${pair%%:*}"; want="${pair#*:}"
    if ! grep -q "lib-perf-uris.sh" "$file"; then
        fail "$file does not source lib-perf-uris.sh; its list will drift"
    elif ! grep -q "$want" "$file"; then
        fail "$file sources the lib but never uses $want"
    else
        pass "$file reads the shared perf uri list"
    fi
done

# 4. A re-hardcoded literal array is exactly the drift this check exists to catch.
if grep -qE '^[[:space:]]*URIS_DEFAULT=\("' "$SNAP"; then
    fail "$SNAP hardcodes URIS_DEFAULT=(\"...\") again instead of deriving it from the shared list"
fi
if grep -qE '^[[:space:]]*PERF_URIS=\("/' "$SMOKE"; then
    fail "$SMOKE hardcodes PERF_URIS=(\"...\") again instead of deriving it from the shared list"
fi

# 5. Every probe path the smoke will fire must be reachable by the snapshot's rules, i.e. its
#    pattern is in the derived default set. Checked by comparing the two derivations.
snap_uris="$(perf_snapshot_uris | sort)"
while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    if ! printf '%s\n' "$snap_uris" | grep -qxF "$pattern"; then
        fail "probe pattern '$pattern' is fired by the smoke but missing from the snapshot's uri set"
    fi
done < <(perf_probe_patterns)

# 6. The cache-ratio note is attached to one specific row. Bind it to a declared pattern and keep
#    that declaration honest: exactly one "/slots" probe, it is the declared one, and the snapshot
#    compares against the variable rather than a copy of the string.
slots_count="$(perf_slots_pattern_count)"
if [ "$slots_count" -ne 1 ]; then
    fail "$LIB: expected exactly 1 slots probe for the cache note, found $slots_count"
fi
if ! printf '%s\n' "$(perf_probe_patterns)" | grep -qxF "$PERF_SLOTS_PATTERN"; then
    fail "$LIB: PERF_SLOTS_PATTERN='$PERF_SLOTS_PATTERN' is not among the probe patterns"
fi
if ! grep -q 'PERF_SLOTS_PATTERN' "$SNAP"; then
    fail "$SNAP binds the cache note to a literal instead of PERF_SLOTS_PATTERN"
fi

# 7. The board row carries its own note (built vs answered from the shared snapshot), so the same
#    three checks apply: it is probed exactly once, it is the declared pattern, and the snapshot
#    binds the variable. A board row without that note reads as "30 full sweeps".
overview_count=0
while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    [ "$pattern" = "$PERF_OVERVIEW_PATTERN" ] && overview_count=$((overview_count + 1))
done < <(perf_probe_patterns)
if [ "$overview_count" -ne 1 ]; then
    fail "$LIB: expected exactly 1 board probe for the snapshot note, found $overview_count"
fi
if ! printf '%s\n' "$(perf_probe_patterns)" | grep -qxF "$PERF_OVERVIEW_PATTERN"; then
    fail "$LIB: PERF_OVERVIEW_PATTERN='$PERF_OVERVIEW_PATTERN' is not among the probe patterns"
fi
if ! grep -q 'PERF_OVERVIEW_PATTERN' "$SNAP"; then
    fail "$SNAP binds the board note to a literal instead of PERF_OVERVIEW_PATTERN"
fi
if ! grep -q 'board_note_for_overview' "$SNAP"; then
    fail "$SNAP no longer builds the board snapshot note (board_note_for_overview) - the overview row would be judged without saying what it measures"
fi

if [ "$FAILED" -ne 0 ]; then
    printf '\nperf uri sync FAILED\n'
    exit 1
fi
printf '\nperf uri sync passed (%d probed, %d budget-only, cache note bound to %s, board note bound to %s)\n' \
    "${#PERF_PROBES[@]}" "${#PERF_THIN_URIS[@]}" "$PERF_SLOTS_PATTERN" "$PERF_OVERVIEW_PATTERN"
