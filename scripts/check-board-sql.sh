#!/usr/bin/env bash
# Board sweep statement-count gate. ASCII only: this runs under Git Bash on a zh-CN Windows host.
#
# Why this exists: the public board used to read every room twice per sweep (the room row again, then
# that room's slots), and nothing reported it - the endpoint just got slower. It is now one room list
# plus one batched "room_id IN (...) AND slot_date = ?". That shape is what this gate defends: a
# future change that goes back to a query per room does not fail a test, does not log anything, and
# does not move a P95 row anyone looks at.
#
# The yardstick is MySQL's own statement digests, not a count I add to the code (an instrument that
# shares the code's blind spots proves nothing). Rules over the window of N non-folded sweeps:
#   1. the room-list digest grows exactly N times   - one list per sweep;
#   2. the batched slot digest grows exactly N times - one sweep per call, not one per room;
#   3. the per-room slot digest does not grow at all - the N+1 shape did not come back;
#   4. the room-by-id digest does not grow at all    - no per-room room read came back either.
#
# Sweeps are spaced past the snapshot window so each one really rebuilds; the gap is derived from the
# window in application.yml rather than hardcoded, so raising the window cannot quietly make this
# measure folded responses and pass on the old numbers.
#
# Needs the deployed stack (app + MySQL). BOARD_SWEEPS=N overrides the sample count; the whole check
# runs about N x (window + 5) seconds, so verify-release only calls it in the full tier.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

YML="src/main/resources/application.yml"
GATEWAY="${GATEWAY:-https://127.0.0.1:8081}"
SWEEPS="${BOARD_SWEEPS:-}"
SWEEPS_AUTOSET=0
if [ -z "$SWEEPS" ]; then
    SWEEPS=3
    SWEEPS_AUTOSET=1
fi
FAILED=0

fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "ok:   $1"; }

# Digest shapes as MySQL normalizes them. Spelled out rather than patterned loosely: these strings are
# also what a reader greps when this gate goes red.
D_ROOM_LIST='FROM `room` WHERE ( STATUS = ? ) ORDER BY `id` ASC'
D_BATCHED='FROM `time_slot` WHERE ( `room_id` IN (...) AND `slot_date` = ? ) ORDER BY `room_id` ASC , `start_time` ASC'
D_PER_ROOM='FROM `time_slot` WHERE ( `room_id` = ? AND `slot_date` = ? ) ORDER BY `start_time` ASC'
D_ROOM_BY_ID='FROM `room` WHERE `id` = ?'

# The window in force on the stack, not the one the file ships: Compose passes
# OVERVIEW_SNAPSHOT_SECONDS through, so a deployment - or a counterfactual run - can be serving a
# different value than the reviewed default, and spacing sweeps by the file would then quietly
# measure folded responses. The app publishes the number it is actually using.
WINDOW="$(docker exec -i seatflow-app sh -c 'wget -qO- http://127.0.0.1:8080/actuator/prometheus' </dev/null 2>/dev/null \
    | awk '/^seatflow_overview_snapshot_window_seconds[{ ]/ { printf "%d", $NF + 0; exit }')"
WINDOW_SOURCE="the running app's gauge"
if [ -z "$WINDOW" ]; then
    WINDOW="$(sed -n 's/^[[:space:]]*snapshot-seconds:[[:space:]]*\${OVERVIEW_SNAPSHOT_SECONDS:\([0-9][0-9]*\)}.*/\1/p' "$YML")"
    WINDOW_SOURCE="$YML (the app reported no window gauge - an image older than the gauge?)"
fi
case "$WINDOW" in
    '' | *[!0-9]*) fail "could not read an integer snapshot window from either the app or $YML, so the sweep spacing cannot be derived"; WINDOW=35 ;;
esac

# Sweeps spaced past the window so each one really rebuilds. The stage's wall clock grows with the
# window, so above 45 s the run drops to two sweeps instead of quietly becoming a three-minute stage:
# the rules are per-sweep deltas, and two samples still tell an N+1 from a batch. With folding off
# (window 0) nothing can be folded, so the spacing only has to separate the requests at all.
if [ "$WINDOW" -eq 0 ]; then
    GAP=5
else
    GAP=$((WINDOW + 5))
fi
[ "$GAP" -ge 5 ] || GAP=5
if [ "$SWEEPS_AUTOSET" -eq 1 ] && [ "$GAP" -gt 45 ]; then
    echo "note:   window ${WINDOW}s puts the sweeps ${GAP}s apart; using 2 instead of 3 to keep this near 90s (BOARD_SWEEPS overrides)"
    SWEEPS=2
fi

SQL_FILE="$(mktemp)"
cat >"$SQL_FILE" <<'SQL'
SELECT COUNT_STAR, DIGEST_TEXT
FROM performance_schema.events_statements_summary_by_digest
WHERE SCHEMA_NAME = 'seatflow' AND DIGEST_TEXT LIKE 'SELECT%';
SQL

digests() {
    docker exec -i seatflow-mysql \
        sh -c 'mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" seatflow -N -s' <"$SQL_FILE" 2>/dev/null
}

if ! docker exec -i seatflow-mysql sh -c 'mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" -e "SELECT 1"' >/dev/null 2>&1; then
    rm -f "$SQL_FILE"
    echo "note:   the stack's MySQL is not answering - this gate needs the deployed containers."
    echo "        start it with bash scripts/up-demo.sh, or run the tier that deploys it."
    exit 2
fi

count_for() {
    # count_for <file> <digest substring> -> the summed COUNT_STAR of rows containing it.
    # Summed, not head -1: two digests can share a long prefix and both belong to the same shape.
    awk -v want="$2" '
        { line = $0; sub(/^[0-9]+[ \t]+/, "", line); if (index(line, want)) total += $1 + 0 }
        END { printf "%d", total + 0 }
    ' "$1"
}

BEFORE="$(mktemp)"
AFTER="$(mktemp)"
digests >"$BEFORE" || { rm -f "$SQL_FILE" "$BEFORE" "$AFTER"; fail "cannot read performance_schema digests"; exit 1; }

echo "board SQL gate: $SWEEPS sweeps of /api/public/overview, ${GAP}s apart (window ${WINDOW}s from $WINDOW_SOURCE)"
i=1
while [ "$i" -le "$SWEEPS" ]; do
    if ! curl -sk --max-time 15 -o /dev/null "$GATEWAY/api/public/overview"; then
        rm -f "$SQL_FILE" "$BEFORE" "$AFTER"
        fail "the gateway did not answer sweep $i on $GATEWAY"
        echo "Board SQL gate FAILED."
        exit 1
    fi
    [ "$i" -lt "$SWEEPS" ] && sleep "$GAP"
    i=$((i + 1))
done
digests >"$AFTER" || { rm -f "$SQL_FILE" "$BEFORE" "$AFTER"; fail "cannot read performance_schema digests"; exit 1; }

delta() {
    # delta <digest substring> -> AFTER minus BEFORE.
    local want="$1" b a
    b="$(count_for "$BEFORE" "$want")"
    a="$(count_for "$AFTER" "$want")"
    printf '%d' "$((a - b))"
}

d_list="$(delta "$D_ROOM_LIST")"
d_batched="$(delta "$D_BATCHED")"
d_per_room="$(delta "$D_PER_ROOM")"
d_room_by_id="$(delta "$D_ROOM_BY_ID")"

if [ "$d_list" -eq "$SWEEPS" ]; then
    pass "room list read once per sweep ($d_list/$SWEEPS)"
else
    fail "the room-list digest moved $d_list times over $SWEEPS sweeps - expected exactly one per sweep; a board call that lists rooms twice (or not at all) changes what this gate is measuring"
fi

if [ "$d_batched" -eq "$SWEEPS" ]; then
    pass "slot rows read once per sweep, batched ($d_batched/$SWEEPS)"
else
    fail "the batched slot digest moved $d_batched times over $SWEEPS sweeps - expected exactly one per sweep. If it is 0 the sweep no longer issues 'room_id IN (...) AND slot_date = ?', which is the shape this gate exists to keep"
fi

if [ "$d_per_room" -eq 0 ]; then
    pass "no per-room slot read during the sweeps (0)"
else
    fail "N+1 came back: $d_per_room per-room slot reads ($D_PER_ROOM) during $SWEEPS board sweeps. One query per room is what cost 2 extra SELECTs per room before; see docs/test-reports/full-code-review-fixes-2026-11-03.md section 45"
fi

if [ "$d_room_by_id" -eq 0 ]; then
    pass "no per-room room read during the sweeps (0)"
else
    fail "N+1 came back on the room side too: $d_room_by_id reads of '$D_ROOM_BY_ID' during $SWEEPS board sweeps. The board already has the room rows from the list query - re-reading each one was half of the original cost"
fi

total=$((d_list + d_batched + d_per_room + d_room_by_id))
echo "board SELECTs per sweep: $((total / SWEEPS)) (budget ${BOARD_SQL_MAX:-2})"
if [ "$total" -gt $((SWEEPS * ${BOARD_SQL_MAX:-2})) ]; then
    fail "the sweep costs more than ${BOARD_SQL_MAX:-2} SELECTs per call even after the batched rewrite"
fi

rm -f "$SQL_FILE" "$BEFORE" "$AFTER"

if [ "$FAILED" -ne 0 ]; then
    echo
    echo "Board SQL gate FAILED."
    exit 1
fi
echo "Board SQL gate OK."
