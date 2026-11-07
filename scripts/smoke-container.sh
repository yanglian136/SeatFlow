#!/usr/bin/env bash
# Minimal end-to-end smoke test against a RUNNING SeatFlow Compose stack.
#
# Scope: proves the runtime image (jlink module set), the gateway proxy and seven real paths -
# create/cancel, delay-queue wiring, waitlist promotion, reminder scan, check-in (including the
# duplicate guard), violation -> admin unban, and server-side logout revocation - plus two
# runtime-surface checks (gateway security headers, Prometheus scrape from inside the app
# container). It then removes every row and key it created.
# The 15-minute auto-cancel is deliberately NOT waited for here; that timing stays covered by
# the integration suite, and on demand via SMOKE_WAIT_EXPIRE=1 below. See the not-covered
# note in docs/test-reports/redis-persistence-and-release-verify-2026-11-01.md.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host, and curl would
# re-encode non-ASCII payload bytes to GBK, which the server reports as a generic 10001.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SECRETS="$ROOT/secrets"
ADMIN_STUDENT_NO="${ADMIN_STUDENT_NO:-admin}"
# This script drives the compose stack on 8081, so its admin credential lives in its own file -
# sharing secrets/admin_password.txt with the host IDE run is what made the two stacks overwrite
# each other's notion of "the" admin password.
ADMIN_PASSWORD_FILE="${ADMIN_PASSWORD_FILE:-admin_password.container.txt}"
# shellcheck source=scripts/lib-admin-auth.sh
. "$ROOT/scripts/lib-admin-auth.sh"
# shellcheck source=scripts/lib-slot-window.sh
. "$ROOT/scripts/lib-slot-window.sh"
# shellcheck source=scripts/lib-perf-uris.sh
. "$ROOT/scripts/lib-perf-uris.sh"
KEEP_DATA="${KEEP_DATA:-0}"
# SMOKE_FAST=1  - skip assertions that only prove a scheduler eventually fires (reminder scan).
#                 State assertions (booking, counters, waitlist promotion, check-in) all stay.
# SMOKE_WAIT_EXPIRE=1 - additionally wait for the real 15-minute-style auto-cancel by temporarily
#                 lowering reservation.checkin-after-minutes through the admin rule API, then
#                 restoring it. Several minutes long; meant for a nightly run.
SMOKE_FAST="${SMOKE_FAST:-0}"
SMOKE_WAIT_EXPIRE="${SMOKE_WAIT_EXPIRE:-0}"
TAG="$(date +%H%M%S)"
ROOM_MAIN="SmokeMain$TAG"
ROOM_WAIT="SmokeWait$TAG"
ROOM_REMIND="SmokeRemind$TAG"
# Fixed account names: registration is limited to 3/hour/IP, so re-running the smoke must
# not mint new students every time. Their reservations are deleted below, the accounts stay.
USER_A="SMOKEUSERA"
USER_B="SMOKEUSERB"
USER_C="SMOKEUSERC"
USER_PW="Smoke@123"
TOMORROW="$(date -d '+1 day' +%F 2>/dev/null || date -v+1d +%F)"
# The waitlist queue probe lives on its own date: the daily limit counts every reservation row for
# a slot date, so borrowing tomorrow's budget would make unrelated flows fail with 30006.
DAY_AFTER="$(date -d '+2 days' +%F 2>/dev/null || date -v+2d +%F)"

FAILURES=0
NOTES=""
SLOT_IDS=()
ROOM_WAIT_ID=""
USER_B_ID=""
BASE=""
CURL=""
API=""
ATOK=""
TOK_A=""
TOK_B=""
TOK_C=""
LOGOUT_DENY=""
PAIR_KEYS=()
SLOTS_PER_PAIR=0
# Deleting and re-checking in one script is what makes "the cache was empty when this probe read it"
# a checked fact rather than an assumption; see clear_probe_cache.
CLEAR_REMAIN_LUA="local d=0 for i=1,#KEYS do d=d+redis.call('DEL',KEYS[i]) end local r=0 for i=1,#KEYS do r=r+redis.call('EXISTS',KEYS[i]) end return tostring(d)..' '..tostring(r)"

step() { echo "[smoke] $1"; }

step_err() {
    # Same message, different stream: register_and_login / purge_smoke_account run inside $(...),
    # so anything they write to stdout becomes part of the captured token and silently produces an
    # Authorization header that the app refuses with 10002.
    echo "[smoke] $1" >&2
}
fail() {
    FAILURES=$((FAILURES + 1))
    # stderr, not stdout: several callers run inside $(...) and command substitution would swallow
    # the message - which is exactly when the reason matters. The counter still increments because
    # this runs in the parent shell for top-level steps.
    echo "[smoke] FAIL: $1" >&2
}

json_field() {
    printf '%s' "$2" | sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" | head -1
}

redis_cmd() {
    [ -f "$SECRETS/redis_password.txt" ] || { echo "missing secrets/redis_password.txt" >&2; return 1; }
    # </dev/null: these calls appear inside `while read` loops, and `docker exec -i` would
    # otherwise inherit and swallow the loop's stdin, silently skipping the remaining keys.
    # The password is read inside the container - `-e RPID="$(cat file)"` would leave it in the
    # host docker process' argv.
    docker exec -i seatflow-redis \
        sh -c "redis-cli -a \"\$(cat /run/secrets/redis_password)\" --no-auth-warning $*" </dev/null
}

mysql_sql() {
    [ -f "$SECRETS/mysql_root_password.txt" ] || { echo "missing secrets/mysql_root_password.txt" >&2; return 1; }
    docker exec -i seatflow-mysql \
        sh -c "mysql -uroot -p\"\$(cat /run/secrets/mysql_root_password)\" seatflow -Nse \"$1\"" 2>/dev/null </dev/null
}

pick_base() {
    if [ -f "$SECRETS/tls/fullchain.pem" ] && curl -sk --max-time 8 -o /dev/null "https://127.0.0.1:8081/healthz"; then
        BASE="https://127.0.0.1:8081"; CURL="curl -sk"; NOTES="tls"
    elif curl -s --max-time 8 -o /dev/null "http://127.0.0.1:8081/healthz"; then
        BASE="http://127.0.0.1:8081"; CURL="curl -s"; NOTES="http"
    else
        fail "gateway 127.0.0.1:8081 unreachable over http/https; is the stack up?"
        return 1
    fi
    API="$BASE/api"
    step "gateway reachable ($NOTES)"
}

require_running() {
    local name="$1" state
    state="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null || echo missing)"
    if [ "$state" != "running" ]; then
        fail "$name is $state; run: docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d"
        return 1
    fi
}

admin_token() {
    local tok
    tok="$(lib_admin_login)" || { fail "admin login failed (see admin-auth above)"; return 1; }
    ATOK="$tok"
    step "admin login ok"
}

make_room() {
    # make_room <name> <location> <open> <close>  -> prints room id
    # Cleanup is scoped by the 'Smoke' name prefix rather than a collected id list, because
    # this runs inside a command substitution and array updates would not reach the caller.
    local resp id
    resp="$($CURL -X POST "$API/admin/rooms" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' \
        -d "{\"name\":\"$1\",\"location\":\"$2\",\"openTime\":\"$3\",\"closeTime\":\"$4\"}")"
    id="$(json_field id "$resp")"
    [ -z "$id" ] && { fail "room create failed for $1: $(printf '%s' "$resp" | head -c 140)"; return 1; }
    printf '%s' "$id"
}

make_slots() {
    # make_slots <roomId> <date> <start> <end> <duration> <capacity> -> prints created count
    local resp
    resp="$($CURL -X POST "$API/admin/slots/batch" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' \
        -d "{\"roomId\":$1,\"startDate\":\"$2\",\"endDate\":\"$2\",\"weekdays\":[1,2,3,4,5,6,7],\"startTime\":\"$3\",\"endTime\":\"$4\",\"durationMinutes\":$5,\"capacity\":$6}")"
    json_field created "$resp"
}

slot_id_at() {
    # slot_id_at <roomId> <date> <startTime>
    local body
    body="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/slots?roomId=$1&date=$2")"
    printf '%s' "$body" | tr ',' '\n' | grep -B1 "\"startTime\":\"$3\"" | grep '"slotId"' | head -1 \
        | sed -n 's/.*"slotId":\([0-9]*\).*/\1/p'
}

first_slot_id() {
    local body
    body="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/slots?roomId=$1&date=$2")"
    printf '%s' "$body" | grep -o '"slotId":[0-9]*' | head -1 | sed 's/[^0-9]//g'
}

waitlist_status() {
    # waitlist_status <waitlistId> -> status column, or empty when the row is gone
    mysql_sql "SELECT status FROM waitlist WHERE id=$1"
}

promoted_messages() {
    # promoted_messages <studentNo> -> how many in-site messages this account received for a
    # released seat. Type 2 carries no reservation, so the room-scoped cleanup cannot reach it.
    mysql_sql "SELECT COUNT(*) FROM notification WHERE type=2 AND user_id=(SELECT id FROM user WHERE student_no='$1')"
}

login_with() {
    # Retries on 10005: login is limited per IP per minute, and a seed-demo run or a previous
    # verification minutes earlier can consume that budget. Without the retry the whole gate
    # fails for a reason unrelated to the code under test.
    local no="$1" attempt resp tok
    for attempt in 1 2 3 4; do
        resp="$($CURL -X POST "$API/auth/login" -H 'Content-Type: application/json' \
            -d "{\"studentNo\":\"$no\",\"password\":\"$USER_PW\"}")"
        tok="$(printf '%s' "$resp" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
        if [ ${#tok} -ge 40 ]; then
            printf '%s' "$tok"
            return 0
        fi
        if printf '%s' "$resp" | grep -q '"code":10005'; then
            [ $attempt -lt 4 ] && { echo "[smoke] login rate-limited for $no, waiting 20s (attempt $attempt)" >&2; sleep 20; }
        else
            printf ''
            return 1
        fi
    done
    printf ''
    return 1
}

purge_smoke_account() {
    # purge_smoke_account <studentNo> - drop a leftover fixture account and everything hanging off
    # it, so a fresh register can recreate it with today's $USER_PW. The row cannot be repaired in
    # place: `password` is a BCrypt hash, so only the application can write a value that matches the
    # constant - which is why this deletes instead of UPDATE-ing (the MySQL app-user re-assert in
    # up-demo.sh could use ALTER USER because that password is not a hash).
    local no="$1" uid k
    uid="$(mysql_sql "SELECT id FROM user WHERE student_no='$no'")"
    [ -z "$uid" ] && return 0
    case "$uid" in *[!0-9]*) fail "refusing to purge $no: unexpected user id '$uid'"; return 1 ;; esac
    for k in daily dup; do
        redis_cmd "--scan --pattern \"seatflow:user:$k:$uid:*\"" | tr -d '\r' | while read -r key; do
            [ -n "$key" ] && redis_cmd "del \"$key\"" >/dev/null
        done
    done
    redis_cmd "del seatflow:user:pending:$uid" >/dev/null
    mysql_sql "
DELETE n FROM notification n LEFT JOIN reservation r ON r.id=n.reservation_id WHERE n.user_id=$uid OR r.user_id=$uid;
DELETE c FROM check_in c JOIN reservation r ON r.id=c.reservation_id WHERE r.user_id=$uid;
DELETE v FROM violation v LEFT JOIN reservation r ON r.id=v.reservation_id WHERE v.user_id=$uid OR r.user_id=$uid;
DELETE FROM waitlist WHERE user_id=$uid;
DELETE FROM reservation WHERE user_id=$uid;
DELETE FROM user WHERE id=$uid;" >/dev/null
    [ -z "$(mysql_sql "SELECT id FROM user WHERE student_no='$no'")" ] || { fail "purge $no: the account row is still there"; return 1; }
    return 0
}

token_ok() {
    # token_ok <value> -> 0 when the value could be one JWT and nothing else. The length check alone
    # is not enough: a diagnostic written to stdout inside $(register_and_login …) is captured with
    # the token, and that two-line "token" then fails every later call with 10002.
    case "$1" in
        '') return 1 ;;
        *[!A-Za-z0-9._-]*) return 1 ;;
    esac
    [ "${#1}" -ge 40 ]
}

register_and_login() {
    # register_and_login <studentNo> -> prints token.
    # Login is attempted first so repeated runs do not burn the 3/hour/IP register quota.
    local no="$1" tok resp attempt
    tok="$(login_with "$no")"
    if token_ok "$tok"; then
        printf '%s' "$tok"
        return 0
    fi
    for attempt in 1 2; do
        resp="$($CURL -X POST "$API/auth/register" -H 'Content-Type: application/json' \
            -d "{\"studentNo\":\"$no\",\"password\":\"$USER_PW\",\"nickname\":\"smoke-$no\"}")"
        if printf '%s' "$resp" | grep -q '"code":0'; then
            tok="$(login_with "$no")"
            token_ok "$tok" || { fail "login $no returned no usable token"; return 1; }
            printf '%s' "$tok"
            return 0
        fi
        if printf '%s' "$resp" | grep -q '"code":20001' && [ "$attempt" = "1" ]; then
            # 20001 = already registered, and the login above failed: the row comes from an earlier
            # run whose password constant no longer matches $USER_PW. Reset the fixture now instead
            # of failing deep inside a flow later; the accounts hold no history worth keeping.
            step_err "student $no rejects \$USER_PW (leftover from a run with the old password constant) - resetting it"
            # The register limiter is per IP per hour and this path needs 3 fresh slots; a run that
            # aborted before cleanup_redis_counters would otherwise block the re-register.
            redis_cmd "--scan --pattern \"seatflow:limit:register:*\"" | tr -d '\r' | while read -r key; do
                [ -n "$key" ] && redis_cmd "del \"$key\"" >/dev/null
            done
            purge_smoke_account "$no" || return 1
            continue
        fi
        fail "register $no: $(printf '%s' "$resp" | head -c 140)"
        return 1
    done
    printf ''
    return 1
}

reserve() {
    # reserve <token> <slotId> -> prints reservation id
    printf '%s' "$(reserve_json "$1" "$2" | sed -n 's/.*"reservationId":\([0-9]*\).*/\1/p')"
}

reserve_json() {
    # reserve_json <token> <slotId> -> prints the raw response body
    $CURL -X POST "$API/reservations" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "{\"slotId\":$2}"
}

checkin() {
    # checkin <token> <reservationId> <code> -> prints raw response body
    $CURL -X POST "$API/reservations/$2/checkin" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "{\"checkinCode\":\"$3\"}"
}

cancel_reservation() {
    local resp
    resp="$($CURL -X POST "$API/reservations/$2/cancel" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d '{}')"
    printf '%s' "$resp" | grep -q '"code":0' || { fail "cancel $2: $(printf '%s' "$resp" | head -c 140)"; return 1; }
}

flow_basic() {
    local rid slot remain rows browse fours fives
    rid="$(make_room "$ROOM_MAIN" "SMOKE-A-$TAG" "08:00" "22:00")" || return 1
    [ "$(make_slots "$rid" "$TOMORROW" "09:00" "21:00" 120 5)" = "6" ] || { fail "basic room: expected 6 slots"; return 1; }
    slot="$(first_slot_id "$rid" "$TOMORROW")"
    [ -z "$slot" ] && { fail "basic room: no slot id"; return 1; }
    SLOT_IDS+=("$slot")
    RES_BASIC="$(reserve "$TOK_A" "$slot")"
    [ -z "$RES_BASIC" ] && { fail "basic reservation not created"; return 1; }
    remain="$(redis_cmd "get seatflow:slot:remain:$slot")"
    [ "$remain" = "4" ] || fail "basic: Redis remain expected 4, got '$remain'"
    rows="$(mysql_sql "SELECT COUNT(*) FROM reservation WHERE id=$RES_BASIC")"
    [ "$rows" = "1" ] || fail "basic: MySQL row missing (count=$rows)"
    # Delay-queue wiring: the expire poller reads exactly this member.
    if [ -z "$(redis_cmd "zscore seatflow:reserve:expire:queue $RES_BASIC")" ]; then
        fail "basic: reservation $RES_BASIC absent from seatflow:reserve:expire:queue"
    fi
    step "basic: reservation $RES_BASIC created (Redis 5->4, DB row, expire queue member)"
    # The user-facing capacity browse is the read path the P95 budget talks about, and until now it
    # was only ever exercised by MockMvc - the snapshot row for /api/rooms/{id}/slots was therefore
    # permanently SKIP. Assert the booked slot really shows one seat fewer than its neighbours.
    browse="$($CURL -H "Authorization: Bearer $TOK_A" "$API/rooms/$rid/slots?date=$TOMORROW")"
    printf '%s' "$browse" | grep -q '"code":0' || fail "basic: slots browse did not return code=0"
    fours="$(printf '%s' "$browse" | grep -o '"remaining":4' | wc -l | tr -d ' ')"
    fives="$(printf '%s' "$browse" | grep -o '"remaining":5' | wc -l | tr -d ' ')"
    [ "$fours" = "1" ] || fail "basic: slots browse expected one slot with remaining=4, got '$fours'"
    [ "$fives" = "5" ] || fail "basic: slots browse expected five slots with remaining=5, got '$fives'"
    step "basic: slots browse shows remaining=4 on the booked slot, remaining=5 on the other five"
    cancel_reservation "$TOK_A" "$RES_BASIC"
    remain="$(redis_cmd "get seatflow:slot:remain:$slot")"
    [ "$remain" = "5" ] || fail "basic: Redis remain expected 5 after cancel, got '$remain'"
    step "basic: cancelled and Redis back to 5"
}

flow_waitlist() {
    local rid slot w res_b wid
    rid="$(make_room "$ROOM_WAIT" "SMOKE-W-$TAG" "08:00" "22:00")" || return 1
    ROOM_WAIT_ID="$rid"
    [ "$(make_slots "$rid" "$TOMORROW" "09:00" "21:00" 120 1)" = "6" ] || { fail "waitlist room: expected 6 slots"; return 1; }
    slot="$(first_slot_id "$rid" "$TOMORROW")"
    SLOT_IDS+=("$slot")
    w="$(reserve "$TOK_A" "$slot")"
    [ -z "$w" ] && { fail "waitlist: seat A not reserved"; return 1; }
    res_b="$($CURL -X POST "$API/waitlist" -H "Authorization: Bearer $TOK_B" -H 'Content-Type: application/json' -d "{\"slotId\":$slot}")"
    wid="$(json_field id "$res_b")"
    [ -z "$wid" ] && { fail "waitlist: B could not join: $(printf '%s' "$res_b" | head -c 140)"; return 1; }
    step "waitlist: seat taken by A, B joined entry $wid"
    cancel_reservation "$TOK_A" "$w"
    local my
    my="$($CURL -H "Authorization: Bearer $TOK_B" "$API/waitlist/my")"
    if ! printf '%s' "$my" | grep -q '"status":1'; then
        fail "waitlist: B was not notified after the seat was released: $(printf '%s' "$my" | head -c 200)"
        return 1
    fi
    step "waitlist: B notified when A released the seat"
    # The promotion must also reach the user as a message. On a volume created before the
    # notification type check was widened, the type=2 insert is rejected by the CHECK constraint,
    # the queue status still flips and only this assertion notices.
    local noti
    noti="$($CURL -H "Authorization: Bearer $TOK_B" "$API/notifications/my")"
    if ! printf '%s' "$noti" | grep -q '"type":2'; then
        fail "waitlist: B was promoted but no in-site message exists (run scripts/migrate-db.sh): $(printf '%s' "$noti" | head -c 200)"
        return 1
    fi
    step "waitlist: B received the promotion message (type=2)"
    local confirmed
    confirmed="$($CURL -X POST "$API/waitlist/$wid/confirm" -H "Authorization: Bearer $TOK_B" -H 'Content-Type: application/json')"
    local rid2
    rid2="$(printf '%s' "$confirmed" | sed -n 's/.*"reservationId":\([0-9]*\).*/\1/p')"
    if [ -z "$rid2" ]; then
        fail "waitlist: confirm did not create a reservation: $(printf '%s' "$confirmed" | head -c 160)"
        return 1
    fi
    step "waitlist: B confirmed into reservation $rid2"
    cancel_reservation "$TOK_B" "$rid2"

    # Prove the rule that keeps a failed confirm from walking the queue: nobody may be promised a
    # seat that does not exist. Its own date keeps the daily limit of the other flows untouched.
    local s2 hold wid2 wid3 steal back
    [ "$(make_slots "$rid" "$DAY_AFTER" "09:00" "21:00" 120 1)" = "6" ] \
        || { fail "waitlist probe: expected 6 slots on the probe date"; return 1; }
    s2="$(first_slot_id "$rid" "$DAY_AFTER")"
    SLOT_IDS+=("$s2")
    hold="$(reserve "$TOK_A" "$s2")"
    [ -z "$hold" ] && { fail "waitlist probe: A could not take the seat"; return 1; }
    wid2="$(json_field id "$($CURL -X POST "$API/waitlist" -H "Authorization: Bearer $TOK_B" -H 'Content-Type: application/json' -d "{\"slotId\":$s2}")")"
    wid3="$(json_field id "$($CURL -X POST "$API/waitlist" -H "Authorization: Bearer $TOK_C" -H 'Content-Type: application/json' -d "{\"slotId\":$s2}")")"
    if [ -z "$wid2" ] || [ -z "$wid3" ]; then
        fail "waitlist probe: B and C could not both queue (B=$wid2 C=$wid3)"
        return 1
    fi
    cancel_reservation "$TOK_A" "$hold"
    [ "$(waitlist_status "$wid2")" = "1" ] \
        || { fail "waitlist probe: B was not promoted while a seat was free"; return 1; }

    # C takes the seat before B confirms, so B must lose it - and C must not be promoted into an
    # empty slot, which is the cascade that used to burn the whole queue one person at a time.
    steal="$(reserve "$TOK_C" "$s2")"
    [ -z "$steal" ] && { fail "waitlist probe: C could not take the seat before B confirmed"; return 1; }
    back="$($CURL -X POST "$API/waitlist/$wid2/confirm" -H "Authorization: Bearer $TOK_B" -H 'Content-Type: application/json')"
    printf '%s' "$back" | grep -q '"code":30004' \
        || { fail "waitlist probe: B's confirm should fail with 30004: $(printf '%s' "$back" | head -c 160)"; return 1; }
    [ "$(waitlist_status "$wid2")" = "3" ] \
        || { fail "waitlist probe: B should be expired after losing the seat"; return 1; }
    if [ "$(waitlist_status "$wid3")" != "0" ] || [ "$(promoted_messages "$USER_C")" != "0" ]; then
        fail "waitlist probe: C was promoted for an empty slot (status=$(waitlist_status "$wid3") messages=$(promoted_messages "$USER_C"))"
        return 1
    fi
    step "waitlist probe: an empty slot promotes nobody - C stays queued with no message"

    cancel_reservation "$TOK_C" "$steal"
    [ "$(waitlist_status "$wid3")" = "1" ] \
        || { fail "waitlist probe: C was not promoted once the seat came back"; return 1; }
    [ "$(promoted_messages "$USER_C")" = "1" ] \
        || { fail "waitlist probe: C's promotion produced no message (run scripts/migrate-db.sh): $(promoted_messages "$USER_C")"; return 1; }
    step "waitlist probe: C promoted when the seat returned, with its own message"
    # C's promotion message has no reservation to hang from, so the room-scoped cleanup below
    # cannot reach it; delete it here so the next run's counts start at zero.
    mysql_sql "DELETE FROM notification WHERE type=2 AND user_id=(SELECT id FROM user WHERE student_no='$USER_C');" >/dev/null
}

flow_reminder() {
    local window wdate start_hhmm rid slots_json slot resp rows waited created body checkin_code
    # reminder.beforeMinutes is 30 and the scan runs every 60s, so the slot has to start within the
    # next half hour: the first grid point of future_grid is at most one step (10 min) ahead.
    window="$(future_grid 600 4 1)"
    wdate="$(window_date "$window")"
    start_hhmm="$(window_start_hhmm "$window")"
    rid="$(make_room "$ROOM_REMIND" "SMOKE-R-$TAG" "00:00" "23:59")" || return 1
    created="$(make_slots_on "$rid" "$window" 10 3)"
    [ "${created:-0}" -ge 1 ] || { fail "reminder room: no slots created (window: $window)"; return 1; }
    slots_json="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/slots?roomId=$rid&date=$wdate")"
    slot="$(slot_date_at "$slots_json" "$window" 0 600)"
    [ -z "$slot" ] && { fail "reminder: no slot at $start_hhmm on $wdate (window: $window)"; return 1; }
    body="$(reserve_json "$TOK_A" "$slot")"
    resp="$(printf '%s' "$body" | sed -n 's/.*"reservationId":\([0-9]*\).*/\1/p')"
    if [ -z "$resp" ]; then
        fail "reminder: reservation for the $start_hhmm slot not created: $(printf '%s' "$body" | head -c 140)"
        return 1
    fi
    checkin_code="$(printf '%s' "$body" | sed -n 's/.*"checkinCode":"\([^"]*\)".*/\1/p')"
    step "reminder: A reserved the $start_hhmm slot$([ "$SMOKE_FAST" = "1" ] && echo ' (fast mode: scan wait skipped)' || echo ', waiting for the scan (<=100s)')"
    if [ "$SMOKE_FAST" = "1" ]; then
        # Only the scheduler timing is skipped here. The row may or may not exist yet, and
        # reporting that as a pass would be a fake green, so it is labelled as not asserted.
        rows="$(mysql_sql "SELECT COUNT(*) FROM notification WHERE reservation_id=$resp")"
        if [ "${rows:-0}" -ge 1 ]; then
            step "reminder: scan had already dispatched (not asserted in fast mode)"
        else
            step "reminder: dispatch not asserted (fast mode)"
        fi
    else
        waited=0
        while [ $waited -lt 100 ]; do
            rows="$(mysql_sql "SELECT COUNT(*) FROM notification WHERE reservation_id=$resp")"
            [ "${rows:-0}" -ge 1 ] && break
            sleep 5
            waited=$(( waited + 5 ))
        done
        if [ "${rows:-0}" -lt 1 ]; then
            fail "reminder: no in-site notification row after ${waited}s for reservation $resp"
            return 1
        fi
        step "reminder: dispatched after ${waited}s"
    fi
    local mine
    mine="$($CURL -H "Authorization: Bearer $TOK_A" "$API/notifications/my?unreadOnly=true")"
    printf '%s' "$mine" | grep -q '"code":0' || fail "reminder: /api/notifications/my did not return code=0"
    step "reminder: the read API answers with the reservation's own token"

    # This same reservation is inside the check-in window (start within 15 minutes), so it also
    # exercises check_in, its unique key, and the duplicate guard.
    if [ -z "$checkin_code" ]; then
        fail "checkin: the reservation response carried no checkinCode"
        return 1
    fi
    local ci ci_rows
    ci="$(checkin "$TOK_A" "$resp" "$checkin_code")"
    printf '%s' "$ci" | grep -q '"code":0' || { fail "checkin: valid code refused: $(printf '%s' "$ci" | head -c 140)"; return 1; }
    ci_rows="$(mysql_sql "SELECT COUNT(*) FROM check_in WHERE reservation_id=$resp")"
    [ "${ci_rows:-0}" = "1" ] || fail "checkin: expected 1 check_in row, got '$ci_rows'"
    if printf '%s' "$(checkin "$TOK_A" "$resp" "WRONGCODE1234")" | grep -q '"code":0'; then
        fail "checkin: a wrong code was accepted"
    fi
    if printf '%s' "$(checkin "$TOK_A" "$resp" "$checkin_code")" | grep -q '"code":0'; then
        fail "checkin: duplicate check-in succeeded, uk_check_in_reservation not enforced"
    fi
    ci_rows="$(mysql_sql "SELECT COUNT(*) FROM check_in WHERE reservation_id=$resp")"
    [ "${ci_rows:-0}" = "1" ] || fail "checkin: the two refused attempts produced $ci_rows rows"
    step "checkin: valid code accepted, wrong code and duplicate refused, still one check_in row"
    # Deliberately NOT cancelled through the API: this slot starts within the free-cancel
    # window, so a cancel would record a late-cancel violation and, after three runs, ban the
    # account for 7 days. SQL cleanup removes the row.
    SLOT_IDS+=("$slot")
}

make_slots_on() {
    # make_slots_on <roomId> <window> <duration_minutes> <capacity> -> prints the created count.
    # The date comes from the window (future_grid in lib-slot-window.sh), never from $TODAY, so the
    # batch call cannot be handed a window that ends on the next date.
    local resp
    resp="$($CURL -X POST "$API/admin/slots/batch" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' \
        -d "{\"roomId\":$1,\"startDate\":\"$(window_date "$2")\",\"endDate\":\"$(window_date "$2")\",\"weekdays\":[1,2,3,4,5,6,7],\"startTime\":\"$(window_start_hhmm "$2")\",\"endTime\":\"$(window_end_hhmm "$2")\",\"durationMinutes\":$3,\"capacity\":$4}")"
    json_field created "$resp"
}

slot_date_at() {
    # slot_date_at <slots_json> <window> <grid_point> <step_seconds> -> the slotId starting at
    # window head + point*step. The list is flattened one field per line first so the id can be
    # read from the neighbouring field, which is how the other slot lookups here work.
    local want
    want="$(grid_hhmm_at "$2" "$3" "$4")"
    printf '%s' "$1" | tr ',' '\n' | grep -B1 "\"startTime\":\"$want\"" | grep '"slotId"' | head -1 \
        | sed -n 's/.*"slotId":\([0-9]*\).*/\1/p'
}

flow_expire_nightly() {
    # Real timeout cancellation, not a faked clock: the admin rule API temporarily lowers
    # reservation.checkin-after-minutes, the scheduler does the rest, and the value is restored.
    local cfg before rid window created slots_json s rid3 status waited vrow remain restored_cfg
    cfg="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/config")"
    before="$(printf '%s' "$cfg" | sed -n 's/.*"checkinAfterMinutes":\([0-9]*\).*/\1/p')"
    [ -z "$before" ] && { fail "expire: could not read the current checkinAfterMinutes"; return 1; }
    step "expire: current checkinAfterMinutes=$before, temporarily setting it to 1"

    if ! printf '%s' "$($CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d '{"checkinAfterMinutes":1}')" | grep -q '"checkinAfterMinutes":1'; then
        fail "expire: could not lower checkinAfterMinutes to 1"
        return 1
    fi

    rid="$(make_room "SmokeExpire$TAG" "SMOKE-E-$TAG" "00:00" "23:59")" || {
        $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"checkinAfterMinutes\":$before}" >/dev/null
        return 1
    }
    window="$(future_grid 300 6 2)"
    created="$(make_slots_on "$rid" "$window" 5 1)"
    [ "${created:-0}" -ge 2 ] || {
        fail "expire: expected >=2 five-minute slots, got '${created:-0}' (window: $window)"
        $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"checkinAfterMinutes\":$before}" >/dev/null
        return 1
    }
    slots_json="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/slots?roomId=$rid&date=$(window_date "$window")")"
    # Take the grid point one step ahead so the slot has not started yet by the time the booking
    # request lands.
    s="$(slot_date_at "$slots_json" "$window" 1 300)"
    [ -z "$s" ] && {
        fail "expire: no slot at the first grid point after $(window_start_hhmm "$window") (window: $window)"
        $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"checkinAfterMinutes\":$before}" >/dev/null
        return 1
    }
    SLOT_IDS+=("$s")
    rid3="$(reserve "$TOK_A" "$s")"
    if [ -z "$rid3" ]; then
        fail "expire: could not book the probe slot"
        $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"checkinAfterMinutes\":$before}" >/dev/null
        return 1
    fi
    step "expire: reservation $rid3 on slot $s, waiting for the scheduler (<=480s)"

    waited=0
    status="$(mysql_sql "SELECT status FROM reservation WHERE id=$rid3")"
    while [ "$status" != "3" ] && [ $waited -lt 480 ]; do
        sleep 10
        waited=$(( waited + 10 ))
        status="$(mysql_sql "SELECT status FROM reservation WHERE id=$rid3")"
    done
    # Always put the rule back, whatever the wait produced.
    restored_cfg="$($CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"checkinAfterMinutes\":$before}")"

    if [ "$status" != "3" ]; then
        fail "expire: reservation still status='$status' after ${waited}s"
    else
        vrow="$(mysql_sql "SELECT COUNT(*) FROM violation WHERE reservation_id=$rid3")"
        [ "${vrow:-0}" = "1" ] || fail "expire: expected one violation row for $rid3, got '$vrow'"
        remain="$(redis_cmd "get seatflow:slot:remain:$s")"
        [ "$remain" = "1" ] || fail "expire: expected Redis remain back to 1, got '$remain'"
        step "expire: auto-cancelled after ${waited}s, violation recorded, seat released"
    fi
    printf '%s' "$restored_cfg" | grep -q "\"checkinAfterMinutes\":$before" \
        && step "expire: rule restored to $before" \
        || fail "expire: could not restore checkinAfterMinutes to $before"
}

flow_violation_unban() {
    local rid created window slots_json s res_i vrow n banned refused probe after unban uname cfg before_free restored_free off
    local shift_rid sim_hhmm sim_now sim_window sim_created
    [ -n "$ROOM_WAIT_ID" ] || { fail "violation: waitlist room id unavailable for the post-unban probe"; return 1; }
    [ -n "$USER_B_ID" ] || { fail "violation: student B id unavailable"; return 1; }
    rid="$(make_room "SmokeBan$TAG" "SMOKE-B-$TAG" "00:00" "23:59")" || return 1
    window="$(future_grid 300 10 4)"
    # A cancel is late when it lands inside freeCancelBeforeMinutes of the slot start. The default
    # of 30 only holds while the slots sit 10-25 minutes ahead, and past ~23:10 the grid has to move
    # a whole day forward to stay on one date - so the window is borrowed for the length of this
    # flow and restored immediately, the same way flow_expire_nightly borrows checkinAfterMinutes.
    cfg="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/config")"
    before_free="$(printf '%s' "$cfg" | sed -n 's/.*"freeCancelBeforeMinutes":\([0-9]*\).*/\1/p')"
    [ -z "$before_free" ] && { fail "violation: could not read the current freeCancelBeforeMinutes"; return 1; }
    if ! printf '%s' "$($CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d '{"freeCancelBeforeMinutes":1440}')" | grep -q '"freeCancelBeforeMinutes":1440'; then
        fail "violation: could not widen freeCancelBeforeMinutes to 1440"
        return 1
    fi

    created="$(make_slots_on "$rid" "$window" 5 1)"
    if [ "${created:-0}" -lt 4 ]; then
        fail "violation room: expected >=4 five-minute slots, got '${created:-0}' (window: $window)"
        $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"freeCancelBeforeMinutes\":$before_free}" >/dev/null
        return 1
    fi
    slots_json="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/slots?roomId=$rid&date=$(window_date "$window")")"

    # The two shapes that used to break, asserted against the real endpoint because 30014 only ever
    # shows up in its response: a window trimmed to fit what is left of today, and one pushed past
    # midnight. The clock is faked because a release run cannot wait until 23:50 to find out.
    shift_rid="$(make_room "SmokeShift$TAG" "SMOKE-SH-$TAG" "00:00" "23:59")" || {
        $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"freeCancelBeforeMinutes\":$before_free}" >/dev/null
        return 1
    }
    for sim_hhmm in "23:20" "23:50"; do
        sim_now="$(date -d "$(date +%F) $sim_hhmm" +%s)"
        # Keep the simulated clock in the future: once the real run itself happens after 23:20,
        # "late tonight" would otherwise mean this morning.
        [ "$sim_now" -le "$(printf '%(%s)T' -1)" ] && sim_now=$(( sim_now + 86400 ))
        sim_window="$(future_grid 300 10 4 "$sim_now")"
        sim_created="$(make_slots_on "$shift_rid" "$sim_window" 5 1)"
        if [ "${sim_created:-0}" -lt 4 ]; then
            fail "violation: the window a simulated $sim_hhmm clock produces was rejected (created='${sim_created:-0}', window: $sim_window)"
            $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"freeCancelBeforeMinutes\":$before_free}" >/dev/null
            return 1
        fi
        step "violation: simulated $sim_hhmm window accepted: $(window_date "$sim_window") $(window_start_hhmm "$sim_window")..$(window_end_hhmm "$sim_window"), $sim_created slots"
    done

    # Three late cancels hit the violation threshold and ban the account - this ban state is
    # precisely what leaked between runs earlier.
    n=0
    for off in 1 2 3; do
        s="$(slot_date_at "$slots_json" "$window" "$off" 300)"
        if [ -z "$s" ]; then
            fail "violation: no slot at grid point $off of window $window"
            $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"freeCancelBeforeMinutes\":$before_free}" >/dev/null
            return 1
        fi
        SLOT_IDS+=("$s")
        res_i="$(reserve "$TOK_B" "$s")"
        if [ -z "$res_i" ]; then
            fail "violation: could not reserve slot $s (window $window, point $off)"
            $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"freeCancelBeforeMinutes\":$before_free}" >/dev/null
            return 1
        fi
        if ! cancel_reservation "$TOK_B" "$res_i"; then
            $CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"freeCancelBeforeMinutes\":$before_free}" >/dev/null
            return 1
        fi
        vrow="$(mysql_sql "SELECT COUNT(*) FROM violation WHERE reservation_id=$res_i")"
        [ "${vrow:-0}" = "1" ] || fail "violation: expected a violation row for reservation $res_i, got '$vrow'"
        n=$(( n + 1 ))
    done
    restored_free="$($CURL -X PUT "$API/admin/config" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "{\"freeCancelBeforeMinutes\":$before_free}")"
    if printf '%s' "$restored_free" | grep -q "\"freeCancelBeforeMinutes\":$before_free"; then
        step "violation: late-cancel window restored to $before_free"
    else
        fail "violation: could not restore freeCancelBeforeMinutes to $before_free"
    fi
    step "violation: $n late cancels each recorded a violation"

    banned="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/users?keyword=$USER_B")"
    printf '%s' "$banned" | grep -q '"code":0' || fail "violation: admin user query failed: $(printf '%s' "$banned" | head -c 140)"
    # Documented semantics, verified against ViolationService.record: the third violation bans
    # the account and RESETS violation_count to 0 (the counter rolls over when a ban is issued).
    # Asserting violationCount>=3 here would be asserting behaviour the code never had.
    local vrows dbstate
    vrows="$(mysql_sql "SELECT COUNT(*) FROM violation WHERE user_id=$USER_B_ID")"
    dbstate="$(mysql_sql "SELECT CONCAT('vc=', violation_count, ' banned=', IF(ban_until IS NULL,'no','yes')) FROM user WHERE id=$USER_B_ID")"
    [ "${vrows:-0}" -ge 3 ] || fail "violation: expected >=3 violation rows for B, got '$vrows'"
    printf '%s' "$dbstate" | grep -q 'banned=yes' || fail "violation: expected the account banned, database says: $dbstate"
    printf '%s' "$dbstate" | grep -q 'vc=0' || fail "violation: expected violation_count to roll over to 0, database says: $dbstate"
    if printf '%s' "$banned" | grep -q '"banUntil":null'; then
        fail "violation: the admin view still reports banUntil=null: $dbstate"
    fi
    step "violation: $vrows rows recorded, account banned, counter rolled over ($dbstate)"

    # The refusal must come from the ban, not from the daily limit, so probe a different date.
    probe="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/slots?roomId=$ROOM_WAIT_ID&date=$TOMORROW" \
        | grep -o '"slotId":[0-9]*' | head -1 | sed 's/[^0-9]//g')"
    [ -z "$probe" ] && { fail "violation: no probe slot available for tomorrow"; return 1; }
    refused="$($CURL -X POST "$API/reservations" -H "Authorization: Bearer $TOK_B" -H 'Content-Type: application/json' -d "{\"slotId\":$probe}")"
    printf '%s' "$refused" | grep -q '"code":30008' \
        || fail "violation: banned booking did not return 30008: $(printf '%s' "$refused" | head -c 140)"
    step "violation: banned booking refused with 30008"

    unban="$($CURL -X PUT "$API/admin/users/$USER_B_ID/unban" -H "Authorization: Bearer $ATOK")"
    printf '%s' "$unban" | grep -q '"code":0' || { fail "unban: endpoint did not return code=0: $(printf '%s' "$unban" | head -c 140)"; return 1; }
    printf '%s' "$unban" | grep -q '"violationCount":0' || fail "unban: violationCount not reset in the response"
    printf '%s' "$unban" | grep -q '"banUntil":null' || fail "unban: banUntil still set in the response"
    uname="$(mysql_sql "SELECT CONCAT('vc=', violation_count, ' ban=', IFNULL(ban_until,'null')) FROM user WHERE id=$USER_B_ID")"
    printf '%s' "$uname" | grep -q 'vc=0 ban=null' || fail "unban: database state wrong: $uname"
    # Unban clears the ban and the counter but must NOT erase audit history: the violation rows
# stay, which is the documented "unban keeps violation history" rule.
    vrow="$(mysql_sql "SELECT COUNT(*) FROM violation WHERE user_id=$USER_B_ID")"
    [ "${vrow:-0}" -ge 3 ] || fail "unban: violation history lost ($vrow rows) - unban should not delete them"
    step "unban: response and database reset both; $vrow violation rows retained as history"

    after="$(reserve "$TOK_B" "$probe")"
    [ -z "$after" ] && { fail "unban: booking still refused after unban"; return 1; }
    cancel_reservation "$TOK_B" "$after" || return 1
    step "unban: the same account can book again afterwards (then cancelled for free)"
}

jwt_jti() {
    # jwt_jti <token> -> prints the "jti" claim. Base64url needs its alphabet translated and
    # its padding restored before Git Bash's base64 will decode it.
    local payload
    payload="$(printf '%s' "$1" | cut -d. -f2 | tr '_-' '/+')"
    case $(( ${#payload} % 4 )) in
        2) payload="$payload==" ;;
        3) payload="$payload=" ;;
    esac
    printf '%s' "$payload" | base64 -d 2>/dev/null | sed -n 's/.*"jti":"\([^"]*\)".*/\1/p'
}

flow_logout() {
    # Runs last on purpose: it kills $TOK_B, and $TOK_A has to keep working afterwards to show
    # the deny entry pins one token rather than the whole account.
    local jti resp deny ttl me again me_a
    jti="$(jwt_jti "$TOK_B")"
    [ -z "$jti" ] && { fail "logout: no jti claim in the token"; return 1; }
    resp="$($CURL -X POST "$API/auth/logout" -H "Authorization: Bearer $TOK_B")"
    printf '%s' "$resp" | grep -q '"code":0' || { fail "logout: $(printf '%s' "$resp" | head -c 140)"; return 1; }
    deny="seatflow:token:blacklist:$jti"
    LOGOUT_DENY="$deny"
    ttl="$(redis_cmd "ttl $deny" | tr -d '\r')"
    case "$ttl" in
        ''|*[!0-9]*) fail "logout: deny entry $deny has no TTL (got '$ttl')" ;;
        *) [ "$ttl" -gt 0 ] || fail "logout: deny entry $deny expires immediately (ttl=$ttl)" ;;
    esac
    me="$($CURL "$API/users/me" -H "Authorization: Bearer $TOK_B")"
    printf '%s' "$me" | grep -q '"code":10002' || fail "logout: revoked token still accepted: $(printf '%s' "$me" | head -c 140)"
    again="$($CURL -X POST "$API/auth/logout" -H "Authorization: Bearer $TOK_B")"
    printf '%s' "$again" | grep -q '"code":10002' || fail "logout: a revoked token was not refused on replay"
    me_a="$($CURL "$API/users/me" -H "Authorization: Bearer $TOK_A")"
    printf '%s' "$me_a" | grep -q '"code":0' || fail "logout: the other session was revoked too"
    step "logout: deny entry $deny TTL=${ttl}s, revoked token refused, other session still valid"
}

flow_metrics() {
    # Proves the shipped jlink runtime (25 modules) can actually serve the Prometheus text
    # format; a missing module would only show up here, not in the JVM test suite.
    # NOTE: the searches use herestrings, not `printf | grep -q`. Under `set -o pipefail`
    # `grep -q` exits at the first match and kills the writer with SIGPIPE, so the pipeline
    # reports 141 and a *successful* match reads as a failure whenever the hit sits late in a
    # large body - which a 350KB scrape always is.
    local body families
    body="$(docker exec -i seatflow-app sh -c 'wget -qO- http://127.0.0.1:8080/actuator/prometheus' </dev/null)" \
        || { fail "metrics: the shipped image cannot serve /actuator/prometheus"; return 1; }
    families="$(grep -c '^# HELP' <<<"$body" || true)"
    if [ "${families:-0}" -le 20 ]; then
        fail "metrics: scrape returned ${families:-0} metric families, expected a full exposition"
        return 1
    fi
    grep -q 'seatflow_slot_remain_cache_hits' <<<"$body" \
        || fail "metrics: seatflow_slot_remain_cache_hits missing from the scrape"
    # The README hands out histogram_quantile() queries; they return nothing without the buckets.
    grep -q '^http_server_requests_seconds_bucket' <<<"$body" \
        || fail "metrics: http_server_requests_seconds_bucket missing, so P95 cannot be computed"
    step "metrics: prometheus scrape served $families metric families from the runtime image"
}

gateway_headers() {
    local headers
    headers="$($CURL -o /dev/null -D - "$API/auth/captcha")"
    printf '%s' "$headers" | grep -qi 'content-security-policy' || fail "CSP header missing on /api responses"
    printf '%s' "$headers" | grep -qi 'x-frame-options' || fail "X-Frame-Options header missing on /api responses"
    step "gateway security headers present"
}

probe_slot() {
    # probe_slot <probe-index> -> which rotation entry this probe reads. One function owns the rule,
    # so a probe path and the cache keys cleared in front of it cannot drift onto different rooms.
    printf '%s' "$(( $1 % ${#ROOM_PAIRS[@]} ))"
}

render_probe_path() {
    # render_probe_path <template> <index> -> a concrete request path, cycling ROOM_PAIRS for
    # templates that carry PROBE_ROOM so consecutive probes walk different rooms.
    # Diagnostics go to stderr and the caller does the counting: this runs inside $( ), where a
    # fail() would print its reason but lose the FAILURES increment, i.e. the run still passes.
    local tpl="$1" k="$2" pair
    case "$tpl" in
        *PROBE_*)
            if [ "${#ROOM_PAIRS[@]}" -eq 0 ]; then
                echo "perf traffic: '$tpl' needs a room to probe, but none was found" >&2
                return 1
            fi
            pair="${ROOM_PAIRS[$(probe_slot "$k")]}"
            tpl="${tpl//PROBE_ROOM/${pair%% *}}"
            tpl="${tpl//PROBE_DATE/${pair##* }}"
            ;;
    esac
    case "$tpl" in
        *PROBE_*)
            echo "perf traffic: placeholder left unresolved in probe path '$tpl'" >&2
            return 1
            ;;
    esac
    printf '%s' "$tpl"
}

build_pair_keys() {
    # One mysql read per rotation entry: the remain-cache keys a probe of that entry touches.
    # SLOTS_PER_PAIR is what a fully cold probe owes in back-to-source reads, so the cold line can
    # state an expectation instead of just an observation.
    PAIR_KEYS=()
    local pair room day sid keys total=0
    for pair in "${ROOM_PAIRS[@]}"; do
        room="${pair%% *}"
        day="${pair#* }"
        keys=""
        for sid in $(mysql_sql "SELECT id FROM time_slot WHERE room_id=$room AND slot_date='$day'"); do
            case "$sid" in
                '' | *[!0-9]*) continue ;;
            esac
            keys="$keys seatflow:slot:remain:$sid"
        done
        if [ -z "${keys// /}" ]; then
            echo "perf traffic: room $room on $day has no slot rows, so there is nothing to clear" >&2
            return 1
        fi
        PAIR_KEYS+=("${keys# }")
        for sid in $keys; do
            total=$((total + 1))
        done
    done
    SLOTS_PER_PAIR=$((total / ${#PAIR_KEYS[@]}))
    return 0
}

prom_scrape() {
    # prom_scrape -> the raw /actuator/prometheus body. Callers that need more than one number take
    # them all out of the same body: a docker exec costs more than the awk, and two scrapes of the
    # same instant would not describe the same moment anyway.
    local body
    body="$(docker exec -i seatflow-app sh -c 'wget -qO- http://127.0.0.1:8080/actuator/prometheus' </dev/null 2>/dev/null)" || {
        echo "perf traffic: cannot scrape /actuator/prometheus" >&2
        return 1
    }
    printf '%s' "$body"
}

remain_counters() {
    # remain_counters -> "<hits> <misses>" straight from the app, one scrape. The counters are
    # per slot, not per request: a slots response asks for every slot of that room and day, and the
    # app increments misses for each it has to read out of MySQL. That is the only number which can
    # show the cold phase really went to the database instead of asserting it did.
    local body
    body="$(prom_scrape)" || return 1
    awk '
        /^seatflow_slot_remain_cache_hits_total[{ ]/   { h = $NF }
        /^seatflow_slot_remain_cache_misses_total[{ ]/ { m = $NF }
        END { printf "%d %d", int(h), int(m) }
    ' <<<"$body"
}

clear_batch_cache() {
    # clear_batch_cache <probe-index>... -> how many remain keys were removed, rc 1 if any survived.
    # One round trip per batch of four instead of one per probe: the batch fires together, so all four
    # reads see the same empty cache, and the per-probe version cost ~15 extra docker execs (~15s)
    # every run for no extra certainty.
    # DEL and EXISTS live in one Lua script because Redis runs a script without interleaving another
    # client: deleting key by key from the shell left a window of ~40s in which any other reader
    # repopulated the cache and the verification failed for a reason that was not a bug.
    local k keys="" sid cnt=0 res del rem
    for k in "$@"; do
        keys="$keys ${PAIR_KEYS[$(probe_slot "$k")]}"
    done
    keys="$(printf '%s\n' $keys | sort -u | tr '\n' ' ')"
    for sid in $keys; do
        cnt=$((cnt + 1))
    done
    res="$(redis_cmd "eval \"$CLEAR_REMAIN_LUA\" $cnt $keys" | tr -d '\r')"
    set -- $res
    del="${1:-}"; rem="${2:-}"
    case "$del" in '' | *[!0-9]*) del="" ;; esac
    case "$rem" in '' | *[!0-9]*) rem="" ;; esac
    if [ -z "$del" ] || [ -z "$rem" ]; then
        echo "perf traffic: the remain-cache clear answered '$res', expected '<deleted> <left>'" >&2
        return 1
    fi
    [ "${rem:-x}" = "0" ] || {
        echo "perf traffic: $rem of $cnt remain keys were still there right after DEL, so the cold read would have been a cache hit" >&2
        return 1
    }
    printf '%s' "$del"
}

burst() {
    # burst <template> <count> <label> [clear-batch] -> fire <count> probes 4 at a time, appending the
    # HTTP status to $PERF_CODES and "<label> <seconds>" to $PERF_TIMES. Globals rather than stdout
    # because this is called from a loop whose members run in the background.
    # clear-batch empties every room/date this batch is about to read, in one atomic round trip,
    # before any of its requests go out - so every sample of that phase is a read that had to go back
    # to the database. The clear runs in the parent, so a failure stops the burst instead of vanishing
    # into a background subshell whose exit code nobody reads.
    local tpl="$1" count="$2" label="$3" mode="${4:-}" left="$2" i k idxs rendered line removed
    local -a batch=()
    while [ "$left" -gt 0 ]; do
        batch=()
        for i in 1 2 3 4; do
            [ "$left" -gt 0 ] || break
            left=$((left - 1))
            batch+=("$PERF_INDEX")
            PERF_INDEX=$((PERF_INDEX + 1))
        done
        if [ "$mode" = "clear-batch" ]; then
            removed="$(clear_batch_cache "${batch[@]}")" || return 1
            CLEARED_KEYS=$((CLEARED_KEYS + removed))
        fi
        for k in "${batch[@]}"; do
            rendered="$(render_probe_path "$tpl" "$k")" || return 1
            {
                line="$($CURL -o /dev/null -s -w '%{http_code} %{time_total}' "$API$rendered" \
                    -H "Authorization: Bearer $TOK_A")"
                printf '%s\n' "${line%% *}" >>"$PERF_CODES"
                printf '%s %s\n' "$label" "${line#* }" >>"$PERF_TIMES"
            } &
        done
        wait
    done
    return 0
}

uri_request_count() {
    # uri_request_count <body-file> <uri pattern> -> that uri's request count, summed over the
    # status/method labels micrometer attaches. The uri label is matched as a quoted whole value, so
    # no other endpoint can be counted into it.
    awk -v pat="uri=\"$2\"" '
        /^http_server_requests_seconds_count/ && index($0, pat) { total += $NF }
        END { printf "%d", total + 0 }
    ' "$1"
}

no_foreign_traffic() {
    # no_foreign_traffic <before what> -> rc 1 unless every probed read uri stayed untouched for
    # PERF_SILENCE_WINDOW_S seconds. Without it the phases measure whatever a browser left behind, and
    # the honest answer to "why do these two rows look alike" used to be a guess between two
    # explanations. Now the interference is measured where it happens.
    #
    # All four uris, not only the slots one: the other three rows are P95 samples the snapshot compares
    # with last run's median, so a client reading its reservations during the burst blends its traffic
    # into the same window - it does not move the remain cache, but it does make that row another
    # workload. Splitting one scrape by uri costs nothing extra, so watching them is free.
    local when="$1" window="${PERF_SILENCE_WINDOW_S:-5}" f0 f1 pattern c0 c1 noisy=0
    f0="$(mktemp)"
    f1="$(mktemp)"
    prom_scrape >"$f0" || {
        rm -f "$f0" "$f1"
        return 1
    }
    sleep "$window"
    prom_scrape >"$f1" || {
        rm -f "$f0" "$f1"
        return 1
    }
    while IFS= read -r pattern; do
        [ -n "$pattern" ] || continue
        c0="$(uri_request_count "$f0" "$pattern")"
        c1="$(uri_request_count "$f1" "$pattern")"
        if [ "$c1" -ne "$c0" ]; then
            echo "perf traffic: $((c1 - c0)) request(s) to $pattern arrived during the ${window}s silence window before $when" >&2
            noisy=1
        fi
    done < <(perf_probe_patterns)
    rm -f "$f0" "$f1"
    if [ "$noisy" -ne 0 ]; then
        {
            echo "            someone is browsing while this gate runs - close the page (or stop the polling tab)" >&2
            echo "            and re-run; the cache-read/back-to-source rows and the P95 samples are not comparable otherwise." >&2
        }
        return 1
    fi
    return 0
}

overview_cache_quiet() {
    # One /api/public/overview call must leave both remain-cache counters exactly where it found them.
    # The board loops every room and used to read them through the cached path, so a login page open
    # for 30 seconds re-warmed the whole cache and a "back-to-source read" could not be measured at
    # all. Checked right before the two phases, because a regression here breaks nothing else - it
    # just turns the cold numbers back into warm ones, which is the failure mode being defended.
    local pair code c0 c1 c2 h0 m0 h1 m1 h2 m2
    pair="${ROOM_PAIRS[0]}"
    c0="$(remain_counters)" || return 1
    # A cached slots read of the same room first: if that cannot move a counter, the quiet check below
    # would pass on a dead endpoint or a disabled cache and prove nothing.
    code="$($CURL -o /dev/null -s -w '%{http_code}' "$API/rooms/${pair%% *}/slots?date=${pair##* }" \
        -H "Authorization: Bearer $TOK_A")"
    if [ "$code" != "200" ]; then
        echo "perf traffic: the reference slots read answered $code, not 200" >&2
        return 1
    fi
    c1="$(remain_counters)" || return 1
    read -r h0 m0 <<<"$c0"
    read -r h1 m1 <<<"$c1"
    if [ "$((h1 + m1))" -le "$((h0 + m0))" ]; then
        echo "perf traffic: a cached slots read moved neither counter, so checking the board against them would prove nothing" >&2
        return 1
    fi
    if ! $CURL -o /dev/null -s "$API/public/overview"; then
        echo "perf traffic: /api/public/overview is not reachable" >&2
        return 1
    fi
    c2="$(remain_counters)" || return 1
    read -r h2 m2 <<<"$c2"
    if [ "$h2" -ne "$h1" ] || [ "$m2" -ne "$m1" ]; then
        {
            echo "perf traffic: one /api/public/overview call moved the remain counters by $((h2 - h1)) hits / $((m2 - m1)) back-to-source reads" >&2
            echo "            the only writers are slot reads. The silence window above passed, so this is either" >&2
            echo "            the board being back on the cached path, or a client that started reading room pages" >&2
            echo "            mid-burst - close it and re-run before changing code." >&2
        }
        return 1
    fi
    return 0
}

overview_snapshot_counters() {
    # overview_snapshot_counters -> "<loads> <hits>" from the app. A hit is a board request answered
    # from the shared snapshot; a load is a sweep that went to MySQL.
    local body
    body="$(prom_scrape)" || return 1
    awk '
        /^seatflow_overview_snapshot_loads_total[{ ]/ { l = $NF }
        /^seatflow_overview_snapshot_hits_total[{ ]/  { h = $NF }
        END { printf "%d %d", int(l), int(h) }
    ' <<<"$body"
}

overview_snapshot_serves() {
    # Two board requests a moment apart must not both sweep the database. This is the runtime half of
    # scripts/check-board-cadence.sh: that one proves the window is longer than the page's poll period,
    # this one proves the snapshot is actually serving - "hits stayed 0" was the exact symptom §41
    # recorded and never gated, and on a machine slow enough to push the polls past the window it is
    # the only way to notice. loads may move by one (the first request is allowed to build); hits must
    # move by at least one.
    local g0 g1 l0 h0 l1 h1
    g0="$(overview_snapshot_counters)" || return 1
    if ! $CURL -o /dev/null -s "$API/public/overview"; then
        echo "perf traffic: /api/public/overview is not reachable for the folding check" >&2
        return 1
    fi
    if ! $CURL -o /dev/null -s "$API/public/overview"; then
        echo "perf traffic: the second /api/public/overview call failed" >&2
        return 1
    fi
    g1="$(overview_snapshot_counters)" || return 1
    read -r l0 h0 <<<"$g0"
    read -r l1 h1 <<<"$g1"
    if [ "$((l1 - l0))" -gt 1 ]; then
        {
            echo "perf traffic: two back-to-back board requests built $((l1 - l0)) snapshots and served 0 from them," >&2
            echo "            so the shared window is not folding anything (OVERVIEW_SNAPSHOT_SECONDS=0 on this stack?)." >&2
            echo "            Every tab then sweeps every room on every poll, which is what the snapshot exists to stop." >&2
        }
        return 1
    fi
    if [ "$((h1 - h0))" -lt 1 ]; then
        echo "perf traffic: two back-to-back board requests served $((h1 - h0)) from the shared snapshot; nothing folded" >&2
        return 1
    fi
    printf '%s %s' "$((l1 - l0))" "$((h1 - h0))"
}

phase_stat() {
    # phase_stat <label> -> "n=15 median 12.1ms max 14.0ms" from the client-side timings.
    # Deliberately not a p95: with 15 samples the 95th percentile IS the slowest one, and calling it
    # p95 would suggest more resolution than the burst has.
    awk -v lab="$1" '
        $1 == lab { a[++k] = $2 * 1000 }
        END {
            if (k == 0) { printf "no samples"; exit }
            for (i = 1; i <= k; i++)
                for (j = i + 1; j <= k; j++)
                    if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
            med = (k % 2) ? a[(k + 1) / 2] : (a[k / 2] + a[k / 2 + 1]) / 2
            printf "n=%d median %.1fms max %.1fms", k, med, a[k]
        }' "$PERF_TIMES"
}

perf_traffic() {
    # scripts/perf-snapshot.sh only compares P95 with the previous snapshot once the window held
    # MIN_SAMPLES (20) requests for that uri; one smoke run left 1-10, so the light judged the
    # absolute budget and printed "regression check skipped" for every row. Fire a fixed burst so
    # the reads that carry no rate-limit rule become comparable run to run.
    # /api/auth/login (5/min per IP) and POST /api/reservations (10/min plus the per-day seat rules)
    # are deliberately NOT forced to 20: reaching that count would mean routing around a security
    # limit or inventing bookings. Those two rows stay budget-only.
    # 30 per uri, not 20: `increase()` can only count what Prometheus has already scraped (15s), and
    # the gate snapshots ~2s after the smoke ends, so the last batches of the burst can fall outside
    # the visible delta. Measured at 20 the rows landed 14~32 - under the bar for the uri fired third.
    local n="${PERF_PROBE_COUNT:-30}" row idx tpl half min_rooms primed=0
    local tmp times fired bad warm_stat cold_stat
    local cnt0="" cnt1="" cnt2="" h0=0 m0=0 h1=0 m1=0 h2=0 m2=0
    local warm_hits warm_misses cold_hits cold_misses cold_probes expected_misses miss_pct miss_bar
    local expected_hits hit_pct hit_bar
    local -a ROOM_PAIRS=() PAIR_KEYS=() PERF_TPL=()
    [ "$n" -gt 0 ] || return 0
    # Rooms to rotate the slots probe over, each with a date that actually has slots. `date` is a
    # required parameter, and the Smoke rooms created earlier in this run still exist because
    # cleanup has not run yet.
    # Rotation matters for what the number means: 30 probes against one room warm the Redis remain
    # cache on the first request and the rest are cache hits, so the row measured "hot cache read",
    # not the mixed load the endpoint actually serves. Cycling 2-3 rooms keeps a miss in every pass.
    if [ -n "${PERF_PROBE_ROOM:-}" ]; then
        ROOM_PAIRS=("$PERF_PROBE_ROOM")
    else
        while IFS= read -r row; do
            [ -n "$row" ] && ROOM_PAIRS+=("$row")
        done < <(mysql_sql "SELECT room_date FROM (SELECT CONCAT(s.room_id, ' ', DATE_FORMAT(s.slot_date, '%Y-%m-%d')) AS room_date FROM time_slot s JOIN room r ON r.id = s.room_id WHERE r.status = 1 AND s.slot_date >= CURDATE() GROUP BY s.room_id, s.slot_date ORDER BY s.slot_date, s.room_id LIMIT ${PERF_PROBE_ROOMS:-3}) t")
    fi
    if [ "${#ROOM_PAIRS[@]}" -eq 0 ]; then
        fail "perf traffic: no bookable room/date to probe, the snapshot cannot judge /api/rooms/{id}/slots"
        return 1
    fi
    # Rotation over a single room is the thing this burst exists to avoid: the first probe warms
    # that room's remain cache and the other 29 are hits, so the row silently stops being
    # representative. Today the pool is exactly the rooms this run created, so a flow losing its
    # room would shrink it without any other assertion noticing.
    min_rooms="${PERF_PROBE_MIN_ROOMS:-2}"
    if [ "${#ROOM_PAIRS[@]}" -lt "$min_rooms" ]; then
        if [ -n "${PERF_PROBE_ROOM:-}" ]; then
            step "perf traffic: PERF_PROBE_ROOM pins one room, the slots row is a single-room warm-cache read by choice"
        else
            fail "perf traffic: rotation pool is ${#ROOM_PAIRS[@]} room(s) but needs $min_rooms - /api/rooms/{id}/slots would measure one room's warm cache, not a representative read"
            return 1
        fi
    fi
    # The reads are listed in scripts/lib-perf-uris.sh - the same list scripts/perf-snapshot.sh
    # judges, so a probe can no longer fire at an endpoint nobody reads. Plain GETs with a student
    # token, none of them covered by RateLimitInterceptor, so firing 30 of each violates no limit.
    if ! no_foreign_traffic "the phases"; then
        fail "perf traffic: the run is not quiet - see the line above"
        return 1
    fi
    step "perf traffic: ${PERF_SILENCE_WINDOW_S:-5}s silence window passed, no other reader on any of the ${#PERF_PROBES[@]} probed reads"
    if ! overview_cache_quiet; then
        fail "perf traffic: the public board is not remain-cache-quiet - see the line above; a back-to-source row is only worth reading when nothing re-warms the cache behind the probes"
        return 1
    fi
    step "perf traffic: one /api/public/overview call left both remain-cache counters untouched (the board reads the time_slot row)"
    # The window being long enough is checked statically; this checks it is doing its job.
    local folded
    if ! folded="$(overview_snapshot_serves)"; then
        fail "perf traffic: the shared board snapshot did not fold two back-to-back requests - see the line above"
        return 1
    fi
    step "perf traffic: two back-to-back board requests = ${folded%% *} build(s) and ${folded##* } served from the shared snapshot"
    while IFS= read -r row; do
        [ -n "$row" ] && PERF_TPL+=("$row")
    done < <(perf_probe_paths)
    tmp="$(mktemp)"
    times="$(mktemp)"
    PERF_CODES="$tmp"
    PERF_TIMES="$times"
    PERF_INDEX=0
    half=$(( (n + 1) / 2 ))
    idx=0
    while [ "$idx" -lt "${#PERF_TPL[@]}" ]; do
        tpl="${PERF_TPL[$idx]}"
        case "$tpl" in
            *PROBE_ROOM*)
                # Two numbers for the slots read, because one blended figure hides the thing that
                # actually varies: a remain-cache hit is a MGET, a miss is that read plus the query.
                build_pair_keys || {
                    fail "perf traffic: the rotation pool does not map onto slot ids, so nothing can be cleared"
                    return 1
                }
                CLEARED_KEYS=0
                # Reads that are not counted as samples: they put the remain cache into the state the
                # cache-read row claims to measure. Without them that row of a freshly created
                # container is partly a back-to-source read (measured 6 of 100 slot reads), which is
                # the same label problem the cold half of the burst was fixed for.
                primed="${PERF_PRIME_COUNT:-3}"
                burst "$tpl" "$primed" prime || {
                    fail "perf traffic: could not render the priming probe path '$tpl'"
                    return 1
                }
                cnt0="$(remain_counters)" || {
                    fail "perf traffic: the remain-cache counters are not readable, so cache-read and back-to-source cannot be told apart"
                    return 1
                }
                burst "$tpl" "$half" warm || {
                    fail "perf traffic: could not render the probe path '$tpl'"
                    return 1
                }
                cnt1="$(remain_counters)" || {
                    fail "perf traffic: the remain-cache counters are not readable mid-burst"
                    return 1
                }
                # Each batch of cold probes clears every room+date it is about to read, atomically and
                # immediately before it fires. One clear for the whole phase would only make the first
                # read per room go back to the database and would then label the remaining ~14 hits as
                # cold too.
                # A second window here, in the middle of the run: the one above only proves the page was
                # closed when the phase started. "Someone opened a room page between the two halves" is
                # exactly the case that used to make the cold row quietly become a warm one, and the
                # warm/cold pair is the number this whole burst exists to produce.
                # No false alarm from our own warm burst: `burst` waits for every curl, and the first
                # scrape lands at least two docker execs (cnt1) after the last response, so the requests
                # we just fired are already inside the baseline.
                if ! no_foreign_traffic "the back-to-source phase"; then
                    fail "perf traffic: the run stopped being quiet mid-burst - see the line above"
                    return 1
                fi
                step "perf traffic: still quiet after the cache-read phase, so the back-to-source row starts from an empty cache by our own doing"
                burst "$tpl" "$((n - half))" cold clear-batch || {
                    fail "perf traffic: the remain cache was not empty in front of the cold reads, so they would have measured a warm read"
                    return 1
                }
                cnt2="$(remain_counters)" || {
                    fail "perf traffic: the remain-cache counters are not readable after the cold phase"
                    return 1
                }
                ;;
            *)
                burst "$tpl" "$n" plain || {
                    fail "perf traffic: could not render the probe path '$tpl'"
                    return 1
                }
                ;;
        esac
        idx=$((idx + 1))
    done
    bad="$(grep -cv '^200$' "$tmp" 2>/dev/null)"
    bad="${bad:-0}"
    fired="$(wc -l <"$tmp" | tr -d ' ')"
    warm_stat="$(phase_stat warm)"
    cold_stat="$(phase_stat cold)"
    rm -f "$tmp" "$times"
    if [ "$bad" -gt 0 ]; then
        fail "perf traffic: $bad of $fired probe requests did not answer HTTP 200"
        return 1
    fi
    step "perf traffic: $n probes each (4 at a time) for ${#PERF_TPL[@]} read uris over ${#ROOM_PAIRS[@]} room(s), $fired requests in total ($primed of them priming reads, not counted as samples)"
    # Client-side numbers: every curl here opens its own TLS connection through the gateway, so the
    # absolute values sit well above the Prometheus p95 and are NOT comparable with it. What is
    # comparable is cache-read vs back-to-source inside this one run, which is the point of the split.
    # The counters make that comparable rather than asserted: the app counts every slot read that
    # found nothing cached, so the cold line states how many of its probes really went to the database.
    read -r h0 m0 <<<"${cnt0:-0 0}"
    read -r h1 m1 <<<"${cnt1:-0 0}"
    read -r h2 m2 <<<"${cnt2:-0 0}"
    warm_hits=$((h1 - h0)); warm_misses=$((m1 - m0))
    cold_hits=$((h2 - h1)); cold_misses=$((m2 - m1))
    cold_probes=$((n - half))
    expected_misses=$((cold_probes * SLOTS_PER_PAIR))
    miss_pct="${PERF_COLD_MISS_PCT:-80}"
    miss_bar=$((expected_misses * miss_pct / 100))
    expected_hits=$((half * SLOTS_PER_PAIR))
    hit_pct="${PERF_WARM_HIT_PCT:-80}"
    hit_bar=$((expected_hits * hit_pct / 100))
    step "perf traffic: slots cache-read $warm_stat ($warm_hits cache reads, $warm_misses went to the database) after $primed uncounted priming reads"
    step "perf traffic: slots back-to-source read $cold_stat ($cold_misses uncached slot reads of ~$expected_misses, $CLEARED_KEYS keys deleted, one batch at a time)"
    if [ "$warm_hits" -lt "$hit_bar" ]; then
        fail "perf traffic: the cache-read phase answered only $warm_hits of ~$expected_hits slot reads from the cache, under ${hit_pct}% even after $primed priming reads - that row is not a cache read, and the gap between the two rows then measures nothing"
        return 1
    fi
    if [ "$cold_misses" -lt "$miss_bar" ]; then
        fail "perf traffic: the cold phase counted $cold_misses uncached slot reads, under ${miss_pct}% of the ~$expected_misses an all-cold burst owes ($cold_probes probes x $SLOTS_PER_PAIR slot(s)) - something re-warmed the cache in front of the probes, so that number is a cache read wearing a cold label; close any open room page (its 30s board poll used to be the culprit) or set PERF_COLD_MISS_PCT lower on purpose"
        return 1
    fi
    step "perf traffic: (client-timed, one fresh TLS connection per request through the gateway - use the cache-read/back-to-source gap, not the absolute ms)"
}

reset_smoke_account_state() {
    # Put the three fixture accounts back into the state the assertions assume: no daily/pending/
    # duplicate counters in Redis, no violation count, no ban.
    # Why this also runs at the START: a run that aborted before cleanup leaves a banned account
    # behind, and a ban does not block login - it blocks booking with 30008. So the next run fails
    # inside flow_basic looking like a broken endpoint. Same reasoning as the password-constant
    # self-heal: reset the fixture up front instead of only tidying up at the end.
    local uids uid left
    uids="$(mysql_sql "SELECT id FROM user WHERE student_no IN ('$USER_A','$USER_B','$USER_C')")"
    [ -z "$uids" ] && return 0
    for uid in $uids; do
        case "$uid" in
            '' | *[!0-9]*) continue ;;
        esac
        redis_cmd "--scan --pattern \"seatflow:user:daily:$uid:*\"" | tr -d '\r' | while read -r k; do
            [ -n "$k" ] && redis_cmd "del \"$k\"" >/dev/null
        done
        redis_cmd "--scan --pattern \"seatflow:user:dup:$uid:*\"" | tr -d '\r' | while read -r k; do
            [ -n "$k" ] && redis_cmd "del \"$k\"" >/dev/null
        done
        redis_cmd "del seatflow:user:pending:$uid" >/dev/null
        # Deleting the Redis keys above is NOT enough on its own: the daily limit is counted from the
        # reservation rows (ensureCounter recomputes with countDailyBySlotDate whenever the key is
        # gone), so any row left behind - a manual verification, a demo, a smoke that died outside the
        # 'Smoke%' room scope - makes the very next run fail with 30006 and it reads like a broken
        # booking endpoint. These three accounts exist only for this script, so their rows are test
        # residue by definition; drop them in foreign-key order.
        mysql_sql "
DELETE FROM notification WHERE user_id=$uid;
DELETE FROM waitlist WHERE user_id=$uid;
DELETE c FROM check_in c JOIN reservation r ON r.id=c.reservation_id WHERE r.user_id=$uid;
DELETE FROM violation WHERE user_id=$uid;
DELETE FROM reservation WHERE user_id=$uid;" >/dev/null
    done
    # A late cancel inside the free-cancel window records a violation, and three violations ban the
    # account for 7 days. Clearing the violation rows alone left `ban_until` set, which made the
    # very next run fail with 30008 - reset the account state, not just the audit rows.
    mysql_sql "UPDATE user SET violation_count=0, ban_until=NULL WHERE student_no IN ('$USER_A','$USER_B','$USER_C');" >/dev/null
    left="$(mysql_sql "SELECT COUNT(*) FROM user WHERE student_no IN ('$USER_A','$USER_B','$USER_C') AND (ban_until IS NOT NULL OR violation_count>0)")"
    if [ "${left:-0}" != "0" ]; then
        fail "smoke accounts still flagged after reset: $left row(s) banned or carrying violations"
        return 1
    fi
    left="$(mysql_sql "SELECT COUNT(*) FROM reservation WHERE user_id IN (SELECT id FROM user WHERE student_no IN ('$USER_A','$USER_B','$USER_C'))")"
    if [ "${left:-0}" != "0" ]; then
        fail "smoke accounts still hold $left reservation row(s) after reset - the daily limit would be recomputed from them and the first booking fails with 30006"
        return 1
    fi
    return 0
}

cleanup_redis_counters() {
    # The Lua fast-path enforces daily/pending/duplicate counters in Redis, and cancelling a
    # reservation does NOT return those counts. Remove the smoke accounts' own counters so the
    # next run starts from the same state, otherwise the gate would fail only on a re-run.
    reset_smoke_account_state || return 1
    # The smoke registers two students on its first run; registration is limited per hour per
    # IP, so without clearing its own window the gate could only run once an hour. This only
    # affects the local demo stack and runs after every assertion has already passed.
    redis_cmd "--scan --pattern \"seatflow:limit:register:*\"" | tr -d '\r' | while read -r k; do
        [ -n "$k" ] && redis_cmd "del \"$k\"" >/dev/null
    done
    # Drop the per-slot remain counters for slots this run deleted, so no dead keys accumulate.
    local sid
    for sid in "${SLOT_IDS[@]}"; do
        [ -n "$sid" ] && redis_cmd "del seatflow:slot:remain:$sid" >/dev/null
    done
    # The logout flow's deny entry is scoped to that token's jti and would expire on its own,
    # but this script promises to leave nothing behind, so remove it explicitly.
    if [ -n "$LOGOUT_DENY" ]; then
        redis_cmd "del \"$LOGOUT_DENY\"" >/dev/null
    fi
    step "smoke users' counters, ban state, logout entry and per-slot remain keys cleared"
}

cleanup() {
    if [ "$KEEP_DATA" = "1" ]; then
        step "KEEP_DATA=1, smoke data left in place"
        return 0
    fi
    # Scoped by the 'Smoke' name prefix, so an aborted earlier run is cleaned up too.
    mysql_sql "
DELETE n FROM notification n JOIN reservation r ON r.id=n.reservation_id JOIN time_slot s ON s.id=r.slot_id JOIN room rm ON rm.id=s.room_id WHERE rm.name LIKE 'Smoke%';
DELETE c FROM check_in c JOIN reservation r ON r.id=c.reservation_id JOIN time_slot s ON s.id=r.slot_id JOIN room rm ON rm.id=s.room_id WHERE rm.name LIKE 'Smoke%';
DELETE v FROM violation v JOIN reservation r ON r.id=v.reservation_id JOIN time_slot s ON s.id=r.slot_id JOIN room rm ON rm.id=s.room_id WHERE rm.name LIKE 'Smoke%';
DELETE w FROM waitlist w JOIN time_slot s ON s.id=w.slot_id JOIN room rm ON rm.id=s.room_id WHERE rm.name LIKE 'Smoke%';
DELETE r FROM reservation r JOIN time_slot s ON s.id=r.slot_id JOIN room rm ON rm.id=s.room_id WHERE rm.name LIKE 'Smoke%';
DELETE s FROM time_slot s JOIN room rm ON rm.id=s.room_id WHERE rm.name LIKE 'Smoke%';
DELETE FROM room WHERE name LIKE 'Smoke%';" >/dev/null
    # Promotion messages carry no reservation, so the join above can never reach them. Delete the
    # smoke accounts' own copies, otherwise a run that aborted mid-flow leaves messages behind and
    # the next run's "exactly one message" assertion fails for a reason unrelated to the code.
    mysql_sql "DELETE n FROM notification n JOIN user u ON u.id=n.user_id WHERE u.student_no IN ('$USER_A','$USER_B','$USER_C') AND n.reservation_id IS NULL;" >/dev/null
    cleanup_redis_counters

    # Verify instead of asserting: a cleanup that silently no-ops is worse than no cleanup.
    # Orphan counts are used so legitimate demo data elsewhere is never flagged.
    local left_rooms left_slots left_res left_wl left_noti left_banned left_promo
    left_rooms="$(mysql_sql "SELECT COUNT(*) FROM room WHERE name LIKE 'Smoke%'")"
    left_slots="$(mysql_sql "SELECT COUNT(*) FROM time_slot WHERE room_id NOT IN (SELECT id FROM room)")"
    left_res="$(mysql_sql "SELECT COUNT(*) FROM reservation WHERE slot_id NOT IN (SELECT id FROM time_slot)")"
    left_wl="$(mysql_sql "SELECT COUNT(*) FROM waitlist WHERE slot_id NOT IN (SELECT id FROM time_slot)")"
    left_noti="$(mysql_sql "SELECT COUNT(*) FROM notification WHERE reservation_id NOT IN (SELECT id FROM reservation)")"
    # The orphan query above cannot see promotion messages: their reservation_id is NULL, and
    # NULL NOT IN (...) is never true. Count them per account instead.
    left_promo="$(mysql_sql "SELECT COUNT(*) FROM notification n JOIN user u ON u.id=n.user_id WHERE u.student_no IN ('$USER_A','$USER_B','$USER_C') AND n.reservation_id IS NULL")"
    left_banned="$(mysql_sql "SELECT COUNT(*) FROM user WHERE student_no IN ('$USER_A','$USER_B','$USER_C') AND (ban_until IS NOT NULL OR violation_count>0)")"
    if [ "${left_rooms:-?}" != "0" ] || [ "${left_slots:-?}" != "0" ] || [ "${left_res:-?}" != "0" ] \
       || [ "${left_wl:-?}" != "0" ] || [ "${left_noti:-?}" != "0" ] || [ "${left_promo:-?}" != "0" ] \
       || [ "${left_banned:-?}" != "0" ]; then
        fail "cleanup left residue: rooms=$left_rooms orphan_slots=$left_slots orphan_reservations=$left_res orphan_waitlist=$left_wl orphan_notifications=$left_noti promotion_messages=$left_promo banned_or_flagged_users=$left_banned"
        return 1
    fi
    step "smoke data removed and verified (0 Smoke rooms, no orphan rows, smoke accounts unrestricted)"
}

pick_base || { echo "SMOKE FAIL (stack unreachable)"; exit 1; }
for c in seatflow-app seatflow-redis seatflow-mysql seatflow-admin; do
    require_running "$c" || { echo "SMOKE FAIL"; exit 1; }
done

# Up front, next to the password-constant self-heal: an aborted earlier run can leave these
# accounts banned, and a ban surfaces as 30008 on the first booking - not as a login error - so
# without this the next gate reads like the reservation endpoint broke overnight. Failing here is
# deliberate: every later assertion assumes an unflagged account.
reset_smoke_account_state || { echo "SMOKE FAIL (fixture accounts could not be reset)"; exit 1; }
step "smoke accounts' counters, violations, bans and leftover reservations reset before the flows"

if admin_token; then
    TOK_A="$(register_and_login "$USER_A")" || TOK_A=""
    TOK_B="$(register_and_login "$USER_B")" || TOK_B=""
    TOK_C="$(register_and_login "$USER_C")" || TOK_C=""
    if ! token_ok "$TOK_A" || ! token_ok "$TOK_B" || ! token_ok "$TOK_C"; then
        fail "student tokens unavailable; skipping flows"
    else
        USER_B_ID="$(mysql_sql "SELECT id FROM user WHERE student_no='$USER_B'")"
        flow_basic
        flow_waitlist
        flow_reminder
        flow_violation_unban
        flow_logout
        if [ "$SMOKE_WAIT_EXPIRE" = "1" ]; then
            flow_expire_nightly
        else
            step "expire: real auto-cancel not asserted (run with SMOKE_WAIT_EXPIRE=1)"
        fi
        # Last, so these samples sit closest to the perf snapshot the gate takes right after.
        perf_traffic
    fi
    gateway_headers
    flow_metrics
fi

cleanup

if [ "$FAILURES" -gt 0 ]; then
    echo "SMOKE FAIL ($FAILURES step(s) failed)"
    exit 1
fi
echo "SMOKE PASS ($NOTES gateway; mode=$([ "$SMOKE_FAST" = "1" ] && echo fast || echo full)$([ "$SMOKE_WAIT_EXPIRE" = "1" ] && echo ' +expire' || echo ''); booking, waitlist, reminder, check-in, violation+unban, logout revocation, prometheus scrape, expire queue)"
