#!/usr/bin/env bash
# Time-of-day matrix for scripts/lib-slot-window.sh.
#
# The smoke flows build their slot windows relative to "now", which means that arithmetic used to be
# exercised exactly once per run, at whatever minute the gate happened to start. That is how a
# window straddling midnight (batch endpoint 30014, "expected >=10 five-minute slots, got '0'")
# survived until someone ran the full gate late enough in the evening. This replays the clock:
# every minute around midnight plus a fine band straight across it, for each flow's window shape.
#
# Pure arithmetic, no Docker, no network. Also deliberately fork-free - `date` costs ~200ms on this
# Git Bash host, and a few hundred cases through it made the matrix take minutes, so everything
# here uses bash builtins (printf %()T does strftime in-process).
#
# Usage:
#   bash scripts/test-slot-window.sh              # full matrix
#   SWEEP=fast bash scripts/test-slot-window.sh   # coarse, for the gate's static stage
#   bash scripts/test-slot-window.sh verbose      # print each passing case
#
# Exit codes: 0 = every case holds; 1 = at least one invariant broke.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib-slot-window.sh
. "$ROOT/scripts/lib-slot-window.sh"

VERBOSE="${1:-}"
SWEEP="${SWEEP:-full}"

FAILURES=0
CASES=0

# Only fork twice in the whole run: today's local midnight, and its offset-corrected successor.
TODAY_EPOCH="$(date -d "$(date +%F) 00:00" +%s)"
TOMORROW_EPOCH=$(( TODAY_EPOCH + 86400 ))

iso() {
    # iso <epoch> -> "YYYY-MM-DD HH:MM:SS" without spawning date(1)
    local d t
    printf -v d '%(%F)T' "$1"
    printf -v t '%(%H:%M:%S)T' "$1"
    printf '%s %s' "$d" "$t"
}

break_case() {
    FAILURES=$((FAILURES + 1))
    printf 'FAIL %s at %s: %s\n' "$4" "$(iso "$1")" "$5"
    printf '     window="%s"\n' "$2"
}

check_one() {
    # check_one <now_epoch> <step> <count> <min_points> <max_ahead> <label>
    # Fork-free: __future_grid_into assigns, `read` splits, printf %()T formats. A version that
    # used $(...) for all of this cost ~1500 forks and took two minutes for the fast sweep.
    local now="$1" step="$2" count="$3" minp="$4" max_ahead="$5" label="$6" w win_date _s _e head slots endp head_day end_day
    __future_grid_into w "$step" "$count" "$minp" "$now"
    CASES=$((CASES + 1))
    read -r win_date _s _e head slots <<<"$w"
    endp=$(( head + slots * step ))
    printf -v head_day '%(%F)T' "$head"
    printf -v end_day '%(%F)T' "$endp"

    # 1. head and endTime on one date. Everything between them is contiguous and shorter than a
    #    day, so pinning both ends pins the whole window.
    if [ "$head_day" != "$win_date" ] || [ "$end_day" != "$win_date" ]; then
        break_case "$now" "$w" "$step" "$label" "window straddles midnight (slots=$slots)"
        return 0
    fi
    # 2. at least 120s of slack, so a slot cannot start while the booking request is in flight.
    if [ $(( head - now )) -lt 120 ]; then
        break_case "$now" "$w" "$step" "$label" "head only $(( head - now ))s ahead, needs >= 120s"
        return 0
    fi
    # 3. grid aligned, because slots are generated in multiples of durationMinutes from startTime.
    if [ $(( head % step )) -ne 0 ]; then
        break_case "$now" "$w" "$step" "$label" "head $head is not on the ${step}s grid"
        return 0
    fi
    # 4. the flow gets the grid points it consumes.
    if [ "$slots" -lt "$minp" ]; then
        break_case "$now" "$w" "$step" "$label" "only $slots slots, flow needs $minp of $count"
        return 0
    fi
    # 5. bounded proximity, against the per-shape ceiling measured above. Without it a window could
    #    pass every check so far, land half an hour ahead at 23:50, and the reminder scan would
    #    never be due - a green gate describing a dead assertion.
    if [ $(( head - now )) -gt "$max_ahead" ]; then
        break_case "$now" "$w" "$step" "$label" "head is $(( head - now ))s ahead, ceiling ${max_ahead}s"
        return 0
    fi
    [ "$VERBOSE" = "verbose" ] && printf 'ok   %-22s %s -> %s\n' "$label" "$(iso "$now")" "$w"
    return 0
}

# step  count  min_points  max_ahead_seconds  label  source
# max_ahead is a measured ceiling, not a guess: swept over two full days at 13s granularity, the
# worst lead times were reminder 1320s (at 23:38), violation 1620s (at 23:33), expire 1020s (23:43)
# and single 720s (23:48). The reminder limit also has to stay under reminder.beforeMinutes=30, or
# the scan window passes without the reservation ever being reminded - which is exactly what a
# window pushed too far ahead would do.
#
# source=smoke means scripts/smoke-container.sh really calls future_grid with these three numbers,
# and check_call_sites() below enforces that in both directions. Hand-copying the call sites here
# would leave the matrix quietly testing shapes nobody uses any more.
SHAPES=(
    "300 10 4 1800 violation-late-cancel smoke"
    "300 6 2 1200 expire-auto-cancel smoke"
    "600 4 1 1800 reminder-scan smoke"
    "300 1 1 900 single-slot-head synthetic"
)

check_call_sites() {
    # Every future_grid call site in the smoke must have a shape here, and every smoke-tagged shape
    # here must still be called. A flow that changes its window without touching the matrix, or a
    # flow that disappears, both fail the gate instead of silently narrowing coverage.
    local smoke="$ROOT/scripts/smoke-container.sh" line triple used declared misses=0 stale=0
    local -A seen=() covered=()
    if [ ! -f "$smoke" ]; then
        printf 'FAIL cannot read %s to compare call sites\n' "$smoke"
        FAILURES=$((FAILURES + 1))
        return 0
    fi
    while IFS= read -r line; do
        case "$line" in
            [[:space:]]*\#*) continue ;;   # comments may name future_grid without calling it
        esac
        case "$line" in
            *future_grid*) : ;;
            *) continue ;;
        esac
        # The three numbers are step, count and min_points. A call that passes variables instead of
        # literals would match nothing here and the matrix would quietly stop covering that flow.
        if [[ $line =~ future_grid[[:space:]]+([0-9]+)[[:space:]]+([0-9]+)[[:space:]]+([0-9]+) ]]; then
            triple="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
            seen["$triple"]=1
        else
            printf 'FAIL the smoke calls future_grid with non-literal arguments, the matrix cannot bind it:\n     %s\n' "${line#"${line%%[![:space:]]*}"}"
            FAILURES=$((FAILURES + 1))
        fi
    done < "$smoke"

    for triple in "${!seen[@]}"; do
        covered["$triple"]=0
    done

    for shape in "${SHAPES[@]}"; do
        set -- $shape
        declared="$1 $2 $3"
        if [ "$6" = "smoke" ]; then
            if [ -z "${seen[$declared]+set}" ]; then
                printf 'FAIL matrix shape "%s" (%s) is no longer called by the smoke\n' "$5" "$declared"
                stale=$((stale + 1))
            else
                covered["$declared"]=1
            fi
        fi
    done

    for triple in "${!covered[@]}"; do
        if [ "${covered[$triple]}" != "1" ]; then
            printf 'FAIL the smoke calls future_grid %s, and no matrix shape covers it\n' "$triple"
            misses=$((misses + 1))
        fi
    done

    if [ "$misses" -gt 0 ] || [ "$stale" -gt 0 ]; then
        printf '     keep SHAPES and the smoke call sites in step, then re-run\n'
        FAILURES=$((FAILURES + misses + stale))
        return 0
    fi
    CALL_SITE_COUNT="${#seen[@]}"
    printf 'call-site sync: ok (%d distinct window shape(s) used by the smoke, all covered)\n' "$CALL_SITE_COUNT"
}

if [ "$SWEEP" = "fast" ]; then
    minute_from=$(( 22 * 60 + 40 )); minute_to=$(( 24 * 60 + 20 )); minute_by=5
    sec_from=$(( 23 * 3600 + 59 * 60 )); sec_to=$(( 24 * 3600 + 45 )); sec_by=15
else
    minute_from=$(( 22 * 60 )); minute_to=$(( 24 * 60 + 40 )); minute_by=1
    sec_from=$(( 23 * 3600 + 55 * 60 )); sec_to=$(( 24 * 3600 + 5 * 60 )); sec_by=5
fi

check_call_sites

for shape in "${SHAPES[@]}"; do
    set -- $shape
    step="$1" count="$2" minp="$3" max_ahead="$4" label="$5"
    for (( m = minute_from; m <= minute_to; m += minute_by )); do
        check_one "$(( TODAY_EPOCH + m * 60 ))" "$step" "$count" "$minp" "$max_ahead" "$label"
        # the same minute on the far side of midnight, so both day-length edges get covered
        check_one "$(( TODAY_EPOCH + m * 60 - 86400 ))" "$step" "$count" "$minp" "$max_ahead" "$label"
    done
    for (( s = sec_from; s <= sec_to; s += sec_by )); do
        check_one "$(( TODAY_EPOCH + s ))" "$step" "$count" "$minp" "$max_ahead" "$label"
    done
    # Control points in the middle of a normal day, plus the exact second boundaries.
    for ctrl in "$(( TODAY_EPOCH + 3 * 3600 ))" "$(( TODAY_EPOCH + 12 * 3600 ))" \
                "$(( TOMORROW_EPOCH - 1 ))" "$TOMORROW_EPOCH" "$(( TOMORROW_EPOCH + 1 ))"; do
        check_one "$ctrl" "$step" "$count" "$minp" "$max_ahead" "$label"
    done
done

printf 'slot-window matrix: %s (cases=%d, shapes=%d, sweep=%s, failures=%d)\n' \
    "$([ "$FAILURES" -eq 0 ] && echo PASS || echo FAIL)" "$CASES" "${#SHAPES[@]}" "$SWEEP" "$FAILURES"
if [ "$FAILURES" -gt 0 ]; then
    printf 'A window the smoke relies on can be built invalid: fix lib-slot-window.sh before\n'
    printf 'running scripts/smoke-container.sh late in the evening.\n'
    exit 1
fi
exit 0
