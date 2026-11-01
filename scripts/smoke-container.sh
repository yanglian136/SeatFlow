#!/usr/bin/env bash
# Minimal end-to-end smoke test against a RUNNING SeatFlow Compose stack.
#
# Scope: proves the runtime image (jlink module set), the gateway proxy and the four
# reservation paths (create/cancel, waitlist, reminder, delay-queue wiring), then removes
# every row and key it created. Timeouts that would need real clock time (the 15-minute
# auto-cancel) are deliberately NOT asserted here - see "not covered" in the header of
# docs/test-reports/redis-persistence-and-release-verify-2026-11-01.md.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host, and curl would
# re-encode non-ASCII payload bytes to GBK, which the server reports as a generic 10001.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SECRETS="$ROOT/secrets"
ADMIN_STUDENT_NO="${ADMIN_STUDENT_NO:-admin}"
KEEP_DATA="${KEEP_DATA:-0}"
TAG="$(date +%H%M%S)"
ROOM_MAIN="SmokeMain$TAG"
ROOM_WAIT="SmokeWait$TAG"
ROOM_REMIND="SmokeRemind$TAG"
# Fixed account names: registration is limited to 3/hour/IP, so re-running the smoke must
# not mint new students every time. Their reservations are deleted below, the accounts stay.
USER_A="SMOKEUSERA"
USER_B="SMOKEUSERB"
USER_PW="Smoke@123456"
TOMORROW="$(date -d '+1 day' +%F 2>/dev/null || date -v+1d +%F)"
TODAY="$(date +%F)"

FAILURES=0
NOTES=""
SLOT_IDS=()
BASE=""
CURL=""
API=""
ATOK=""
TOK_A=""
TOK_B=""

step() { echo "[smoke] $1"; }
fail() {
    FAILURES=$((FAILURES + 1))
    echo "[smoke] FAIL: $1"
}

json_field() {
    printf '%s' "$2" | sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" | head -1
}

redis_cmd() {
    local rp
    rp="$(cat "$SECRETS/redis_password.txt" 2>/dev/null || true)"
    [ -z "$rp" ] && { echo "missing secrets/redis_password.txt" >&2; return 1; }
    # </dev/null: these calls appear inside `while read` loops, and `docker exec -i` would
    # otherwise inherit and swallow the loop's stdin, silently skipping the remaining keys.
    docker exec -i -e RPID="$rp" seatflow-redis \
        sh -c "redis-cli -a \"\$RPID\" --no-auth-warning $*" </dev/null
}

mysql_sql() {
    local mp
    mp="$(cat "$SECRETS/mysql_root_password.txt" 2>/dev/null || true)"
    [ -z "$mp" ] && { echo "missing secrets/mysql_root_password.txt" >&2; return 1; }
    docker exec -i -e MP="$mp" seatflow-mysql \
        sh -c "mysql -uroot -p\"\$MP\" seatflow -Nse \"$1\"" 2>/dev/null </dev/null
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
    local cap cid code pw
    cap="$($CURL "$API/auth/captcha")"
    cid="$(json_field captchaId "$cap")"
    [ -z "$cid" ] && { fail "captcha returned no captchaId: $(printf '%s' "$cap" | head -c 120)"; return 1; }
    code="$(redis_cmd "get seatflow:captcha:$cid")"
    [ -z "$code" ] && { fail "captcha code missing in Redis for $cid"; return 1; }
    pw="$(cat "$SECRETS/admin_password.txt" 2>/dev/null || true)"
    [ -z "$pw" ] && { fail "missing secrets/admin_password.txt"; return 1; }
    ATOK="$($CURL -X POST "$API/auth/admin/login" -H 'Content-Type: application/json' \
        -d "{\"studentNo\":\"$ADMIN_STUDENT_NO\",\"password\":\"$pw\",\"captchaId\":\"$cid\",\"captchaCode\":\"$code\"}" \
        | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
    [ ${#ATOK} -lt 40 ] && { fail "admin login returned no token"; return 1; }
    step "admin login ok (captcha + secret password)"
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

login_with() {
    printf '%s' "$($CURL -X POST "$API/auth/login" -H 'Content-Type: application/json' \
        -d "{\"studentNo\":\"$1\",\"password\":\"$USER_PW\"}" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
}

register_and_login() {
    # register_and_login <studentNo> -> prints token.
    # Login is attempted first so repeated runs do not burn the 3/hour/IP register quota.
    local no="$1" tok resp
    tok="$(login_with "$no")"
    if [ ${#tok} -ge 40 ]; then
        printf '%s' "$tok"
        return 0
    fi
    resp="$($CURL -X POST "$API/auth/register" -H 'Content-Type: application/json' \
        -d "{\"studentNo\":\"$no\",\"password\":\"$USER_PW\",\"nickname\":\"smoke-$no\"}")"
    if ! printf '%s' "$resp" | grep -q '"code":0'; then
        fail "register $no: $(printf '%s' "$resp" | head -c 140)"
        return 1
    fi
    tok="$(login_with "$no")"
    [ ${#tok} -lt 40 ] && { fail "login $no returned no token"; return 1; }
    printf '%s' "$tok"
}

reserve() {
    # reserve <token> <slotId> -> prints reservation id
    local resp
    resp="$($CURL -X POST "$API/reservations" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "{\"slotId\":$2}")"
    printf '%s' "$resp" | sed -n 's/.*"reservationId":\([0-9]*\).*/\1/p'
}

cancel_reservation() {
    local resp
    resp="$($CURL -X POST "$API/reservations/$2/cancel" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d '{}')"
    printf '%s' "$resp" | grep -q '"code":0' || { fail "cancel $2: $(printf '%s' "$resp" | head -c 140)"; return 1; }
}

flow_basic() {
    local rid slot remain rows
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
    cancel_reservation "$TOK_A" "$RES_BASIC"
    remain="$(redis_cmd "get seatflow:slot:remain:$slot")"
    [ "$remain" = "5" ] || fail "basic: Redis remain expected 5 after cancel, got '$remain'"
    step "basic: cancelled and Redis back to 5"
}

flow_waitlist() {
    local rid slot w res_b wid
    rid="$(make_room "$ROOM_WAIT" "SMOKE-W-$TAG" "08:00" "22:00")" || return 1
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
}

flow_reminder() {
    local now_epoch base_epoch i start_hhmm rid slot resp rows waited created_slots
    now_epoch="$(date +%s)"
    base_epoch=$(( (now_epoch / 600) * 600 - 600 ))
    i=1
    while [ $(( base_epoch + i * 600 )) -le $(( now_epoch + 120 )) ]; do i=$(( i + 1 )); done
    [ $i -gt 3 ] && i=3
    start_hhmm="$(date -d "@$(( base_epoch + i * 600 ))" +%H:%M)"
    rid="$(make_room "$ROOM_REMIND" "SMOKE-R-$TAG" "00:00" "23:59")" || return 1
    created_slots="$(make_slots "$rid" "$TODAY" "$(date -d "@$base_epoch" +%H:%M)" "$(date -d "@$(( base_epoch + 2400 ))" +%H:%M)" 10 3)"
    [ "${created_slots:-0}" -ge 4 ] || { fail "reminder room: fewer than 4 slots (got $created_slots)"; return 1; }
    slot="$(slot_id_at "$rid" "$TODAY" "$start_hhmm")"
    [ -z "$slot" ] && { fail "reminder: no slot starting at $start_hhmm"; return 1; }
    resp="$(reserve "$TOK_A" "$slot")"
    if [ -z "$resp" ]; then
        fail "reminder: reservation for the $start_hhmm slot not created"
        return 1
    fi
    step "reminder: A reserved the $start_hhmm slot, waiting for the scan (<=100s)"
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
    local mine
    mine="$($CURL -H "Authorization: Bearer $TOK_A" "$API/notifications/my?unreadOnly=true")"
    printf '%s' "$mine" | grep -q '"code":0' || fail "reminder: /api/notifications/my did not return code=0"
    step "reminder: dispatched after ${waited}s and the read API answers"
    # Deliberately NOT cancelled through the API: this slot starts within the free-cancel
    # window, so cancelling would record a late-cancel violation and, after three runs, ban
    # the smoke account for 7 days. SQL cleanup removes the row without touching violations.
    SLOT_IDS+=("$slot")
}

gateway_headers() {
    local headers
    headers="$($CURL -o /dev/null -D - "$API/auth/captcha")"
    printf '%s' "$headers" | grep -qi 'content-security-policy' || fail "CSP header missing on /api responses"
    printf '%s' "$headers" | grep -qi 'x-frame-options' || fail "X-Frame-Options header missing on /api responses"
    step "gateway security headers present"
}

cleanup_redis_counters() {
    # The Lua fast-path enforces daily/pending/duplicate counters in Redis, and cancelling a
    # reservation does NOT return those counts. Remove the smoke accounts' own counters so the
    # next run starts from the same state, otherwise the gate would fail only on a re-run.
    local uids uid
    uids="$(mysql_sql "SELECT id FROM user WHERE student_no IN ('$USER_A','$USER_B')")"
    [ -z "$uids" ] && return 0
    for uid in $uids; do
        redis_cmd "--scan --pattern \"seatflow:user:daily:$uid:*\"" | tr -d '\r' | while read -r k; do
            [ -n "$k" ] && redis_cmd "del \"$k\"" >/dev/null
        done
        redis_cmd "--scan --pattern \"seatflow:user:dup:$uid:*\"" | tr -d '\r' | while read -r k; do
            [ -n "$k" ] && redis_cmd "del \"$k\"" >/dev/null
        done
        redis_cmd "del seatflow:user:pending:$uid" >/dev/null
    done
    # The smoke registers two students on its first run; registration is limited per hour per
    # IP, so without clearing its own window the gate could only run once an hour. This only
    # affects the local demo stack and runs after every assertion has already passed.
    redis_cmd "--scan --pattern \"seatflow:limit:register:*\"" | tr -d '\r' | while read -r k; do
        [ -n "$k" ] && redis_cmd "del \"$k\"" >/dev/null
    done
    # A late cancel inside the free-cancel window records a violation, and three violations ban
    # the account for 7 days. Clearing the violation rows alone left `ban_until` set, which made
    # the very next run fail with 30008 - reset the account state, not just the audit rows.
    mysql_sql "UPDATE user SET violation_count=0, ban_until=NULL WHERE student_no IN ('$USER_A','$USER_B');" >/dev/null
    # Drop the per-slot remain counters for slots this run deleted, so no dead keys accumulate.
    local sid
    for sid in "${SLOT_IDS[@]}"; do
        [ -n "$sid" ] && redis_cmd "del seatflow:slot:remain:$sid" >/dev/null
    done
    step "smoke users' counters, ban state and per-slot remain keys cleared"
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
    cleanup_redis_counters

    # Verify instead of asserting: a cleanup that silently no-ops is worse than no cleanup.
    # Orphan counts are used so legitimate demo data elsewhere is never flagged.
    local left_rooms left_slots left_res left_wl left_noti left_banned
    left_rooms="$(mysql_sql "SELECT COUNT(*) FROM room WHERE name LIKE 'Smoke%'")"
    left_slots="$(mysql_sql "SELECT COUNT(*) FROM time_slot WHERE room_id NOT IN (SELECT id FROM room)")"
    left_res="$(mysql_sql "SELECT COUNT(*) FROM reservation WHERE slot_id NOT IN (SELECT id FROM time_slot)")"
    left_wl="$(mysql_sql "SELECT COUNT(*) FROM waitlist WHERE slot_id NOT IN (SELECT id FROM time_slot)")"
    left_noti="$(mysql_sql "SELECT COUNT(*) FROM notification WHERE reservation_id NOT IN (SELECT id FROM reservation)")"
    left_banned="$(mysql_sql "SELECT COUNT(*) FROM user WHERE student_no IN ('$USER_A','$USER_B') AND (ban_until IS NOT NULL OR violation_count>0)")"
    if [ "${left_rooms:-?}" != "0" ] || [ "${left_slots:-?}" != "0" ] || [ "${left_res:-?}" != "0" ] \
       || [ "${left_wl:-?}" != "0" ] || [ "${left_noti:-?}" != "0" ] || [ "${left_banned:-?}" != "0" ]; then
        fail "cleanup left residue: rooms=$left_rooms orphan_slots=$left_slots orphan_reservations=$left_res orphan_waitlist=$left_wl orphan_notifications=$left_noti banned_or_flagged_users=$left_banned"
        return 1
    fi
    step "smoke data removed and verified (0 Smoke rooms, no orphan rows, smoke accounts unrestricted)"
}

pick_base || { echo "SMOKE FAIL (stack unreachable)"; exit 1; }
for c in seatflow-app seatflow-redis seatflow-mysql seatflow-admin; do
    require_running "$c" || { echo "SMOKE FAIL"; exit 1; }
done

if admin_token; then
    TOK_A="$(register_and_login "$USER_A")" || TOK_A=""
    TOK_B="$(register_and_login "$USER_B")" || TOK_B=""
    if [ ${#TOK_A} -lt 40 ] || [ ${#TOK_B} -lt 40 ]; then
        fail "student tokens unavailable; skipping flows"
    else
        flow_basic
        flow_waitlist
        flow_reminder
    fi
    gateway_headers
fi

cleanup

if [ "$FAILURES" -gt 0 ]; then
    echo "SMOKE FAIL ($FAILURES step(s) failed)"
    exit 1
fi
echo "SMOKE PASS ($NOTES gateway; basic + waitlist + reminder + expire-queue)"
