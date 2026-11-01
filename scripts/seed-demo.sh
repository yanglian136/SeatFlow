#!/usr/bin/env bash
# Seed demo data so the admin UI has something to show after a clean stack or a verification run.
#
# Namespace discipline: everything here uses "Demo" room names and "demo" student numbers,
# while scripts/smoke-container.sh only ever cleans rooms named "Smoke%" and accounts named
# "SMOKE%". The two can run in any order without eating each other's data.
#
# Seeding goes through the HTTP API rather than SQL on purpose: it exercises the same
# validation, counter and cache paths a real user would, so Redis remain keys stay consistent
# with MySQL instead of being hand-poked.
#
# Environment overrides:
#   DEMO_PASSWORD   shared student password (default Demo@123456)
#   PURGE=1         remove Demo rooms/slots/reservations and demo* accounts instead of seeding
#
# Registration is limited to 3 per hour per IP, so this script is idempotent: existing demo
# accounts and the Demo room are reused, never re-created.
# ASCII only in the script body; Chinese payloads are written to a UTF-8 file and sent with
# --data-binary, because Git Bash re-encodes inline curl arguments as GBK.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECRETS="$ROOT/secrets"
DEMO_PASSWORD="${DEMO_PASSWORD:-Demo@123456}"
PURGE="${PURGE:-0}"
ROOM_NAME="DemoStudyRoom"
FAILURES=0
ATOK=""
DEMO_ROOM_ID=""
declare -A TOKENS=()

step() { echo "[seed] $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "[seed] FAIL: $1"; }

json_field() { printf '%s' "$2" | sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" | head -1; }

mysql_sql() {
    local mp
    mp="$(cat "$SECRETS/mysql_root_password.txt" 2>/dev/null || true)"
    [ -z "$mp" ] && { echo "missing secrets/mysql_root_password.txt" >&2; return 1; }
    docker exec -i -e MP="$mp" seatflow-mysql \
        sh -c "mysql -uroot -p\"\$MP\" seatflow -Nse \"$1\"" 2>/dev/null </dev/null
}

redis_get() {
    docker exec -i -e RPID="$(cat "$SECRETS/redis_password.txt")" seatflow-redis \
        sh -c 'redis-cli -a "$RPID" --no-auth-warning get '"$1" </dev/null
}

pick_base() {
    if [ -f "$SECRETS/tls/fullchain.pem" ] && curl -sk --max-time 8 -o /dev/null "https://127.0.0.1:8081/healthz"; then
        BASE="https://127.0.0.1:8081"; CURL="curl -sk"
    elif curl -s --max-time 8 -o /dev/null "http://127.0.0.1:8081/healthz"; then
        BASE="http://127.0.0.1:8081"; CURL="curl -s"
    else
        fail "gateway 127.0.0.1:8081 unreachable; start the stack first"
        return 1
    fi
    API="$BASE/api"
    step "gateway $BASE"
}

require_running() {
    local s
    s="$(docker inspect -f '{{.State.Status}}' seatflow-app 2>/dev/null || echo missing)"
    [ "$s" = "running" ] || { fail "seatflow-app is $s"; return 1; }
}

admin_token() {
    local cap cid code pw
    cap="$($CURL "$API/auth/captcha")"
    cid="$(json_field captchaId "$cap")"
    [ -z "$cid" ] && { fail "captcha returned no captchaId"; return 1; }
    code="$(redis_get "seatflow:captcha:$cid")"
    [ -z "$code" ] && { fail "captcha code missing in Redis"; return 1; }
    pw="$(cat "$SECRETS/admin_password.txt" 2>/dev/null || true)"
    [ -z "$pw" ] && { fail "missing secrets/admin_password.txt"; return 1; }
    ATOK="$($CURL -X POST "$API/auth/admin/login" -H 'Content-Type: application/json' \
        -d "{\"studentNo\":\"admin\",\"password\":\"$pw\",\"captchaId\":\"$cid\",\"captchaCode\":\"$code\"}" \
        | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
    [ ${#ATOK} -lt 40 ] && { fail "admin login returned no token"; return 1; }
    step "admin login ok"
}

post_json() {
    # post_json <token-or-empty> <path> <json>  -> prints response body
    local tmp body
    tmp="$(mktemp)"
    printf '%s' "$3" > "$tmp"
    if [ -n "$1" ]; then
        body="$($CURL -X POST "$API$2" -H "Authorization: Bearer $1" -H 'Content-Type: application/json; charset=utf-8' --data-binary "@$tmp")"
    else
        body="$($CURL -X POST "$API$2" -H 'Content-Type: application/json; charset=utf-8' --data-binary "@$tmp")"
    fi
    rm -f "$tmp"
    printf '%s' "$body"
}

seed_room() {
    local resp existing
    existing="$(mysql_sql "SELECT id FROM room WHERE name='$ROOM_NAME' LIMIT 1")"
    if [ -n "$existing" ]; then
        DEMO_ROOM_ID="$existing"
        step "room $DEMO_ROOM_ID already present, reusing"
        return 0
    fi
    resp="$(post_json "$ATOK" /admin/rooms '{"name":"DemoStudyRoom","location":"图书馆 3 楼 演示区","openTime":"08:00","closeTime":"22:00"}')"
    DEMO_ROOM_ID="$(json_field id "$resp")"
    [ -z "$DEMO_ROOM_ID" ] && { fail "room create failed: $(printf '%s' "$resp" | head -c 160)"; return 1; }
    step "created room $DEMO_ROOM_ID (DemoStudyRoom, Chinese location stored as UTF-8)"
}

seed_slots() {
    local day out
    for day in "$(date +%F)" "$(date -d '+1 day' +%F 2>/dev/null || date -v+1d +%F)"; do
        out="$(post_json "$ATOK" /admin/slots/batch "{\"roomId\":$DEMO_ROOM_ID,\"startDate\":\"$day\",\"endDate\":\"$day\",\"weekdays\":[1,2,3,4,5,6,7],\"startTime\":\"09:00\",\"endTime\":\"21:00\",\"durationMinutes\":120,\"capacity\":20}")"
        step "slots for $day: created=$(json_field created "$out") skipped=$(json_field skipped "$out")"
    done
}

seed_students() {
    local i no resp tok attempt
    for i in 1 2 3; do
        no="demo000$i"
        if [ "$(mysql_sql "SELECT COUNT(*) FROM user WHERE student_no='$no'")" != "0" ]; then
            step "$no exists, reusing"
        else
            resp="$(post_json "" /auth/register "{\"studentNo\":\"$no\",\"password\":\"$DEMO_PASSWORD\",\"nickname\":\"演示用户 $i\"}")"
            printf '%s' "$resp" | grep -q '"code":0' || { fail "register $no: $(printf '%s' "$resp" | head -c 140)"; continue; }
            step "$no registered"
        fi
        tok=""
        for attempt in 1 2 3 4; do
            resp="$($CURL -X POST "$API/auth/login" -H 'Content-Type: application/json' -d "{\"studentNo\":\"$no\",\"password\":\"$DEMO_PASSWORD\"}")"
            tok="$(printf '%s' "$resp" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
            [ ${#tok} -ge 40 ] && break
            # Login is rate-limited per IP per minute; a smoke run or a previous seed can use it up.
            printf '%s' "$resp" | grep -q '"code":10005' && [ $attempt -lt 4 ] && { echo "[seed] login limited for $no, waiting 20s"; sleep 20; }
        done
        if [ ${#tok} -lt 40 ]; then
            fail "login $no returned no token"
        else
            TOKENS[$i]="$tok"
        fi
    done
}

seed_reservations() {
    local i no s rid made kept
    # Idempotent per student: if demo000i already holds a pending reservation, nothing to do.
    # Booking the same slot twice would return 30005 重复预约, which is correct behaviour and
    # must not be reported as a seed failure.
    made=0
    kept=0
    for i in 1 2 3; do
        no="demo000$i"
        [ -z "${TOKENS[$i]:-}" ] && continue
        # Per-date check: the dashboard filters on slot_date = today, so a student holding only
        # a tomorrow booking must still get a today booking. Pending limit is 2 per user, so
        # today + tomorrow stays inside the rule.
        kept="$(mysql_sql "SELECT COUNT(*) FROM reservation r JOIN time_slot s ON s.id=r.slot_id WHERE r.user_id=(SELECT id FROM user WHERE student_no='$no') AND r.status=0 AND s.slot_date=CURDATE()")"
        if [ "${kept:-0}" -ge 1 ]; then
            step "$no already holds a pending reservation for today, skipping"
            continue
        fi
        # Prefer today's remaining slots: /api/admin/stats filters on slot_date = today, so
        # bookings placed on tomorrow leave the dashboard at zero during a demo.
        s="$(mysql_sql "SELECT s.id FROM time_slot s WHERE s.room_id=$DEMO_ROOM_ID AND s.slot_date=CURDATE() AND s.remaining>0 AND TIMESTAMP(s.slot_date, s.start_time) > NOW() AND s.id NOT IN (SELECT r.slot_id FROM reservation r WHERE r.user_id=(SELECT id FROM user WHERE student_no='$no')) ORDER BY s.start_time LIMIT 1")"
        [ -z "$s" ] && s="$(mysql_sql "SELECT s.id FROM time_slot s WHERE s.room_id=$DEMO_ROOM_ID AND s.remaining>0 AND TIMESTAMP(s.slot_date, s.start_time) > NOW() AND s.id NOT IN (SELECT r.slot_id FROM reservation r WHERE r.user_id=(SELECT id FROM user WHERE student_no='$no')) ORDER BY s.slot_date, s.start_time LIMIT 1")"
        if [ -z "$s" ]; then
            step "no unbooked future slot available for $no"
            continue
        fi
        rid="$(post_json "${TOKENS[$i]}" /reservations "{\"slotId\":$s}" | sed -n 's/.*"reservationId":\([0-9]*\).*/\1/p')"
        if [ -z "$rid" ]; then
            fail "$no could not book slot $s"
        else
            made=$(( made + 1 ))
        fi
    done
    step "new demo reservations: $made"
}

purge_demo() {
    local ids
    ids="$(mysql_sql "SELECT GROUP_CONCAT(id) FROM room WHERE name LIKE 'Demo%'")"
    if [ -n "$ids" ]; then
        mysql_sql "
DELETE n FROM notification n JOIN reservation r ON r.id=n.reservation_id JOIN time_slot s ON s.id=r.slot_id WHERE s.room_id IN ($ids);
DELETE c FROM check_in c JOIN reservation r ON r.id=c.reservation_id JOIN time_slot s ON s.id=r.slot_id WHERE s.room_id IN ($ids);
DELETE v FROM violation v JOIN reservation r ON r.id=v.reservation_id JOIN time_slot s ON s.id=r.slot_id WHERE s.room_id IN ($ids);
DELETE w FROM waitlist w JOIN time_slot s ON s.id=w.slot_id WHERE w.slot_id IN (SELECT id FROM time_slot WHERE room_id IN ($ids));
DELETE FROM reservation WHERE slot_id IN (SELECT id FROM time_slot WHERE room_id IN ($ids));
DELETE FROM time_slot WHERE room_id IN ($ids);
DELETE FROM room WHERE id IN ($ids);" >/dev/null
        step "purged Demo rooms [$ids] with slots, reservations and derived rows"
    else
        step "no Demo rooms to purge"
    fi
    mysql_sql "DELETE FROM user WHERE student_no LIKE 'demo%';" >/dev/null
    step "purged demo* accounts"
}

report() {
    mysql_sql "SELECT CONCAT('rooms=', (SELECT COUNT(*) FROM room),
               ' slots=', (SELECT COUNT(*) FROM time_slot),
               ' reservations=', (SELECT COUNT(*) FROM reservation),
               ' pending=', (SELECT COUNT(*) FROM reservation WHERE status=0),
               ' users=', (SELECT COUNT(*) FROM user))" | sed 's/^/[seed] /'
}

pick_base || { echo "SEED FAIL"; exit 1; }
require_running || { echo "SEED FAIL"; exit 1; }

if [ "$PURGE" = "1" ]; then
    purge_demo
    report
    [ "$FAILURES" -eq 0 ] && { echo "SEED PURGE OK"; exit 0; } || { echo "SEED PURGE FAIL"; exit 1; }
fi

admin_token || { echo "SEED FAIL"; exit 1; }
seed_room
seed_slots
seed_students
seed_reservations
report

if [ "$FAILURES" -gt 0 ]; then
    echo "SEED FAIL ($FAILURES)"
    exit 1
fi
echo "SEED OK - admin: see secrets/admin_password.txt; students: demo0001..3 / $DEMO_PASSWORD"
exit 0
