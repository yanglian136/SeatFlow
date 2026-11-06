#!/usr/bin/env bash
# Public-board cadence gate. ASCII only: this runs under Git Bash on a zh-CN Windows host.
#
# Why this exists: /api/public/overview answers from one shared TimedSnapshot whose window lives in
# src/main/resources/application.yml, while the page that reads it polls on a period hardcoded in
# web-admin/src. The two numbers decide together whether the snapshot buys anything, and the wrong
# pair fails silently in both directions:
#   window <= poll period -> the entry is already expired when the next poll arrives, so a single tab
#     rebuilds every time and the stale data costs the reader something for nothing;
#   window >> poll period -> the page keeps claiming a live board while serving minutes-old numbers.
# Both look completely healthy: no error, no failed request, no exit code.
#
# Four rules:
#   1. every BOARD_POLL_MS in web-admin/src is found (a renamed constant would stop this check from
#      seeing the client side at all, so the hook itself is asserted);
#   2. the shipped snapshot window sits in (shortest poll, 2 x shortest poll];
#   3. the integration profile keeps caching off (snapshot-seconds: 0), because those suites book a
#      seat and read the board on the next request;
#   4. docker-compose.yml may pass the window through so a deployment can retune it without a rebuild,
#      but if it restates a default, that default must equal the one being judged.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

YML="src/main/resources/application.yml"
IT_YML="src/test/resources/application-integration.yml"
FRONT="web-admin/src"
FAILED=0

fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "ok:   $1"; }

# Rule 1: client side. Reads the named constant, never a bare number, so moving the period to a
# config object later still lands here (or fails on "no BOARD_POLL_MS" instead of passing vacuously).
POLL_SECONDS="$(grep -rhoE 'BOARD_POLL_MS = [0-9_]+' "$FRONT" 2>/dev/null \
    | sed 's/.*= //; s/_//g' | sort -n | awk '$1 % 1000 == 0 { print $1 / 1000 }')"
POLL_COUNT="$(printf '%s\n' "$POLL_SECONDS" | grep -c . || true)"
if [ "${POLL_COUNT:-0}" -eq 0 ]; then
    fail "$FRONT: no 'BOARD_POLL_MS = <ms>' constant found - the board poll period was renamed or removed, and this check can no longer see the client side"
else
    pass "$FRONT: $POLL_COUNT board poll period(s): $(printf '%s' "$POLL_SECONDS" | tr '\n' ' ')s"
fi

# Rule 2: server side, the shipped default (not a developer's environment override - the file under
# review is what everyone else deploys).
WINDOW="$(sed -n 's/^[[:space:]]*snapshot-seconds:[[:space:]]*\${OVERVIEW_SNAPSHOT_SECONDS:\([0-9][0-9]*\)}.*/\1/p' "$YML")"
case "$WINDOW" in
    '' | *[!0-9]*)
        fail "$YML: could not read an integer default out of 'snapshot-seconds: \${OVERVIEW_SNAPSHOT_SECONDS:...}'"
        ;;
    *)
        if [ "${POLL_COUNT:-0}" -eq 0 ]; then
            fail "snapshot window is $WINDOW s but no client poll period could be read, so the pair cannot be judged"
        else
            POLL="$(printf '%s\n' "$POLL_SECONDS" | head -1)"
            if [ "$WINDOW" -le "$POLL" ]; then
                fail "snapshot window $WINDOW s is not longer than the $POLL s board poll: every poll arrives after the entry expired, so a single tab pays for a full sweep anyway and the only cost of the cache is staleness (measured on a 5 s window: 546 builds against 24 hits)"
            elif [ "$WINDOW" -gt $((2 * POLL)) ]; then
                fail "snapshot window $WINDOW s is more than twice the $POLL s poll: the page asks twice as often as the data can change, so it shows numbers minutes old while looking live"
            else
                pass "snapshot window $WINDOW s folds the $POLL s poll (builds once per $(( (WINDOW / POLL) + 1 )) polls) and stays under $((2 * POLL)) s of staleness"
            fi
        fi
        ;;
esac

# Rule 3: the integration profile must not share.
IT_WINDOW="$(sed -n 's/^[[:space:]]*snapshot-seconds:[[:space:]]*\([0-9][0-9]*\)[[:space:]]*$/\1/p' "$IT_YML")"
if [ "${IT_WINDOW:-x}" = "0" ]; then
    pass "$IT_YML: snapshot disabled (snapshot-seconds: 0)"
else
    fail "$IT_YML: expected 'snapshot-seconds: 0'; got '${IT_WINDOW:-unset}' - integration suites read the board right after booking and would be served the previous sweep"
fi

# Rule 4: the Compose copy of the number, if there is one. Read from the line rather than matched
# against one spelling, because "${X:-35}" and "${X}" are both legal and only the first has a default.
COMPOSE_LINE="$(grep -E '^[[:space:]]*OVERVIEW_SNAPSHOT_SECONDS:' docker-compose.yml 2>/dev/null | head -1)"
if [ -z "$COMPOSE_LINE" ]; then
    pass "docker-compose.yml does not set OVERVIEW_SNAPSHOT_SECONDS (application.yml is the only source)"
else
    COMPOSE_WINDOW="$(printf '%s' "$COMPOSE_LINE" | sed -e 's/.*:-//' -e 's/[^0-9].*//')"
    if [ -z "$COMPOSE_WINDOW" ]; then
        fail "docker-compose.yml sets OVERVIEW_SNAPSHOT_SECONDS with no numeric default - the check cannot tell what a plain 'up -d' deploys"
    elif [ "$COMPOSE_WINDOW" != "${WINDOW:-}" ]; then
        fail "docker-compose.yml defaults the window to $COMPOSE_WINDOW s while $YML says ${WINDOW:-unread} s - the deployed stack and the judged config disagree"
    else
        pass "docker-compose.yml defaults the window to $COMPOSE_WINDOW s, same as $YML"
    fi
fi

if [ "$FAILED" -ne 0 ]; then
    echo
    echo "Board cadence gate FAILED."
    exit 1
fi
echo "Board cadence gate OK."
