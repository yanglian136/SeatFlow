#!/usr/bin/env bash
# Minimal end-to-end smoke test against a RUNNING SeatFlow Compose stack.
# Proves the runtime image (jlink module set), the gateway proxy and the reservation
# path still work, then removes every row and key it created.
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host, and payloads
# with non-ASCII would be re-encoded by curl argument handling.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SECRETS="$ROOT/secrets"
ADMIN_STUDENT_NO="${ADMIN_STUDENT_NO:-admin}"
KEEP_DATA="${KEEP_DATA:-0}"
DATE_TAG="$(date +%Y%m%d%H%M%S)"
ROOM_NAME="SmokeRoom$DATE_TAG"
STUDENT_NO="SMK$DATE_TAG"
STUDENT_PASSWORD="Smoke@123456"
SLOT_DATE="$(date -d '+1 day' +%F 2>/dev/null || date -v+1d +%F)"

FAILURES=0
NOTE=""

step() { echo "[smoke] $1"; }
fail() {
    FAILURES=$((FAILURES + 1))
    echo "[smoke] FAIL: $1"
}

json_field() {
    # json_field <key> <text>  -> first scalar value for that key
    printf '%s' "$2" | sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" | head -1
}

redis_cmd() {
    local rp
    rp="$(cat "$SECRETS/redis_password.txt" 2>/dev/null || true)"
    if [ -z "$rp" ]; then
        echo "missing secrets/redis_password.txt" >&2
        return 1
    fi
    docker exec -i -e RPID="$rp" seatflow-redis \
        sh -c "redis-cli -a \"\$RPID\" --no-auth-warning $*"
}

mysql_sql() {
    local mp
    mp="$(cat "$SECRETS/mysql_root_password.txt" 2>/dev/null || true)"
    if [ -z "$mp" ]; then
        echo "missing secrets/mysql_root_password.txt" >&2
        return 1
    fi
    docker exec -i -e MP="$mp" seatflow-mysql \
        sh -c "mysql -uroot -p\"\$MP\" seatflow -Nse \"$1\"" 2>/dev/null
}

pick_base() {
    if [ -f "$SECRETS/tls/fullchain.pem" ] && curl -sk --max-time 8 -o /dev/null "https://127.0.0.1:8081/healthz"; then
        BASE="https://127.0.0.1:8081"
        CURL="curl -sk"
        NOTE="tls"
    elif curl -s --max-time 8 -o /dev/null "http://127.0.0.1:8081/healthz"; then
        BASE="http://127.0.0.1:8081"
        CURL="curl -s"
        NOTE="http"
    else
        fail "gateway 127.0.0.1:8081 not reachable over http or https; is the stack up?"
        return 1
    fi
    API="$BASE/api"
    step "gateway reachable ($NOTE)"
    return 0
}

require_container() {
    local name="$1" state
    state="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null || echo missing)"
    if [ "$state" != "running" ]; then
        fail "$name is $state; run: docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d"
        return 1
    fi
}

admin_token() {
    local cap cid code
    cap="$($CURL "$API/auth/captcha")"
    cid="$(json_field captchaId "$cap")"
    if [ -z "$cid" ]; then
        fail "captcha endpoint returned no captchaId: $(printf '%s' "$cap" | head -c 120)"
        return 1
    fi
    code="$(redis_cmd "get seatflow:captcha:$cid")"
    if [ -z "$code" ]; then
        fail "captcha code not found in Redis for id $cid"
        return 1
    fi
    ADMIN_PW="$(cat "$SECRETS/admin_password.txt" 2>/dev/null || true)"
    if [ -z "$ADMIN_PW" ]; then
        fail "missing secrets/admin_password.txt"
        return 1
    fi
    ATOK="$($CURL -X POST "$API/auth/admin/login" -H 'Content-Type: application/json' \
        -d "{\"studentNo\":\"$ADMIN_STUDENT_NO\",\"password\":\"$ADMIN_PW\",\"captchaId\":\"$cid\",\"captchaCode\":\"$code\"}" \
        | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
    if [ ${#ATOK} -lt 40 ]; then
        fail "admin login did not return a token"
        return 1
    fi
    step "admin login ok (captcha + secret password)"
    return 0
}

create_room_and_slots() {
    local body resp
    body="{\"name\":\"$ROOM_NAME\",\"location\":\"SMOKE-$DATE_TAG\",\"openTime\":\"08:00\",\"closeTime\":\"22:00\"}"
    resp="$($CURL -X POST "$API/admin/rooms" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' -d "$body")"
    ROOM_ID="$(json_field id "$resp")"
    if [ -z "$ROOM_ID" ]; then
        fail "room create failed: $(printf '%s' "$resp" | head -c 160)"
        return 1
    fi
    resp="$($CURL -X POST "$API/admin/slots/batch" -H "Authorization: Bearer $ATOK" -H 'Content-Type: application/json' \
        -d "{\"roomId\":$ROOM_ID,\"startDate\":\"$SLOT_DATE\",\"endDate\":\"$SLOT_DATE\",\"weekdays\":[1,2,3,4,5,6,7],\"startTime\":\"09:00\",\"endTime\":\"21:00\",\"durationMinutes\":120,\"capacity\":5}")"
    CREATED="$(json_field created "$resp")"
    if [ "${CREATED:-0}" != "6" ]; then
        fail "expected 6 slots created, got: $(printf '%s' "$resp" | head -c 160)"
        return 1
    fi
    step "room $ROOM_ID with 6 slots on $SLOT_DATE"
    return 0
}

student_token() {
    local resp
    resp="$($CURL -X POST "$API/auth/register" -H 'Content-Type: application/json' \
        -d "{\"studentNo\":\"$STUDENT_NO\",\"password\":\"$STUDENT_PASSWORD\",\"nickname\":\"smoke-user\"}")"
    if ! printf '%s' "$resp" | grep -q '"code":0'; then
        fail "student register failed: $(printf '%s' "$resp" | head -c 160)"
        return 1
    fi
    STOK="$($CURL -X POST "$API/auth/login" -H 'Content-Type: application/json' \
        -d "{\"studentNo\":\"$STUDENT_NO\",\"password\":\"$STUDENT_PASSWORD\"}" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
    if [ ${#STOK} -lt 40 ]; then
        fail "student login did not return a token"
        return 1
    fi
    step "student $STUDENT_NO registered and logged in"
    return 0
}

reserve_and_cancel() {
    local resp remain rows slots_json
    slots_json="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/slots?roomId=$ROOM_ID&date=$SLOT_DATE")"
    SLOT_ID="$(printf '%s' "$slots_json" | sed -n 's/.*"slotId":\([0-9]*\).*/\1/p' | head -1 | tr -d '[:space:]')"
    if [ -z "$SLOT_ID" ]; then
        fail "no slotId returned for room $ROOM_ID on $SLOT_DATE"
        return 1
    fi
    resp="$($CURL -X POST "$API/reservations" -H "Authorization: Bearer $STOK" -H 'Content-Type: application/json' -d "{\"slotId\":$SLOT_ID}")"
    RES_ID="$(printf '%s' "$resp" | sed -n 's/.*"reservationId":\([0-9]*\).*/\1/p')"
    if [ -z "$RES_ID" ]; then
        fail "reservation create failed: $(printf '%s' "$resp" | head -c 160)"
        return 1
    fi
    remain="$(redis_cmd "get seatflow:slot:remain:$SLOT_ID")"
    if [ "$remain" != "4" ]; then
        fail "Redis remain expected 4 after booking, got '$remain'"
        return 1
    fi
    rows="$(mysql_sql "SELECT COUNT(*) FROM reservation WHERE id=$RES_ID")"
    if [ "$rows" != "1" ]; then
        fail "MySQL reservation row missing (count=$rows)"
        return 1
    fi
    step "reservation $RES_ID created: Redis 5->4, MySQL row present"
    resp="$($CURL -X POST "$API/reservations/$RES_ID/cancel" -H "Authorization: Bearer $STOK" -H 'Content-Type: application/json' -d '{}')"
    if ! printf '%s' "$resp" | grep -q '"code":0'; then
        fail "reservation cancel failed: $(printf '%s' "$resp" | head -c 160)"
        return 1
    fi
    remain="$(redis_cmd "get seatflow:slot:remain:$SLOT_ID")"
    if [ "$remain" != "5" ]; then
        fail "Redis remain expected 5 after cancel, got '$remain'"
        return 1
    fi
    step "reservation cancelled: Redis back to 5"
    return 0
}

gateway_headers() {
    local headers
    headers="$($CURL -o /dev/null -D - "$API/auth/captcha")"
    printf '%s' "$headers" | grep -qi 'content-security-policy' || fail "CSP header missing on /api responses"
    printf '%s' "$headers" | grep -qi 'x-frame-options' || fail "X-Frame-Options header missing on /api responses"
    step "gateway security headers present"
}

cleanup() {
    [ "$KEEP_DATA" = "1" ] && { step "KEEP_DATA=1, skipping cleanup"; return 0; }
    if [ -n "${ROOM_ID:-}" ]; then
        mysql_sql "
DELETE n FROM notification n JOIN reservation r ON r.id=n.reservation_id JOIN time_slot s ON s.id=r.slot_id WHERE s.room_id=$ROOM_ID;
DELETE c FROM check_in c JOIN reservation r ON r.id=c.reservation_id JOIN time_slot s ON s.id=r.slot_id WHERE s.room_id=$ROOM_ID;
DELETE v FROM violation v JOIN reservation r ON r.id=v.reservation_id JOIN time_slot s ON s.id=r.slot_id WHERE s.room_id=$ROOM_ID;
DELETE FROM waitlist WHERE slot_id IN (SELECT id FROM time_slot WHERE room_id=$ROOM_ID);
DELETE FROM reservation WHERE slot_id IN (SELECT id FROM time_slot WHERE room_id=$ROOM_ID);
DELETE FROM time_slot WHERE room_id=$ROOM_ID;
DELETE FROM room WHERE id=$ROOM_ID;" >/dev/null
    fi
    if [ -n "${STUDENT_NO:-}" ]; then
        mysql_sql "DELETE FROM user WHERE student_no='$STUDENT_NO';" >/dev/null
    fi
    if [ -n "${SLOT_ID:-}" ]; then
        redis_cmd "del seatflow:slot:remain:$SLOT_ID seatflow:slot:init:lock:$SLOT_ID" >/dev/null
    fi
    step "smoke data removed (user:daily/rate-limit keys expire on their own TTL)"
}

pick_base || { echo "SMOKE FAIL (stack unreachable)"; exit 1; }
require_container seatflow-app || { echo "SMOKE FAIL"; exit 1; }
require_container seatflow-redis || { echo "SMOKE FAIL"; exit 1; }
require_container seatflow-mysql || { echo "SMOKE FAIL"; exit 1; }

admin_token && create_room_and_slots && student_token && reserve_and_cancel && gateway_headers

cleanup

if [ "$FAILURES" -gt 0 ]; then
    echo "SMOKE FAIL ($FAILURES step(s) failed)"
    exit 1
fi
echo "SMOKE PASS ($NOTE gateway)"
