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
#   DEMO_PASSWORD   shared student password (default Demo@123)
#   PURGE=1         remove Demo rooms/slots/reservations and demo* accounts instead of seeding
#
# Registration is limited to 3 per hour per IP, so this script is idempotent: existing demo
# accounts and the Demo room are reused, never re-created.
# ASCII only in the script body; Chinese payloads are written to a UTF-8 file and sent with
# --data-binary, because Git Bash re-encodes inline curl arguments as GBK.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECRETS="$ROOT/secrets"
ADMIN_STUDENT_NO="${ADMIN_STUDENT_NO:-admin}"
# seed-demo.sh talks to the compose gateway on 8081, so it belongs to the container stack's
# credential file, not the host IDE run's.
ADMIN_PASSWORD_FILE="${ADMIN_PASSWORD_FILE:-admin_password.container.txt}"
# shellcheck source=scripts/lib-admin-auth.sh
. "$ROOT/scripts/lib-admin-auth.sh"
DEMO_PASSWORD="${DEMO_PASSWORD:-Demo@123}"
PURGE="${PURGE:-0}"
# WITH_HISTORY=1 adds a checked-in row and a late-cancel violation so those dashboard cards are
# not zero. WITH_EXPIRE=1 additionally waits for a real auto-cancel (lowers
# reservation.checkin-after-minutes to 1 through the admin rule API, then restores it) - it
# costs up to five minutes, so it stays opt-in.
WITH_HISTORY="${WITH_HISTORY:-0}"
WITH_EXPIRE="${WITH_EXPIRE:-0}"
ROOM_NAME="DemoStudyRoom"
FAILURES=0
ATOK=""
DEMO_ROOM_ID=""
HISTORY_ROOM_ID=""
BOOK_ID=""
BOOK_CODE=""
declare -A TOKENS=()

step() { echo "[seed] $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "[seed] FAIL: $1"; }

json_field() { printf '%s' "$2" | sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" | head -1; }

mysql_sql() {
    [ -f "$SECRETS/mysql_root_password.txt" ] || { echo "missing secrets/mysql_root_password.txt" >&2; return 1; }
    # Read the secret inside the container; `-e MP="$(cat file)"` would leave the root password in
    # the host docker process' argv.
    docker exec -i seatflow-mysql \
        sh -c "mysql -uroot -p\"\$(cat /run/secrets/mysql_root_password)\" seatflow -Nse \"$1\"" 2>/dev/null </dev/null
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
    local tok
    tok="$(lib_admin_login)" || { fail "admin login failed (see admin-auth above)"; return 1; }
    ATOK="$tok"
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

put_json() {
    # /api/admin/config is PUT-only; a POST there returns 405, which is exactly how the
    # "lower the rule, then restore it" step can silently do nothing.
    local tmp body
    tmp="$(mktemp)"
    printf '%s' "$3" > "$tmp"
    body="$($CURL -X PUT "$API$2" -H "Authorization: Bearer $1" -H 'Content-Type: application/json; charset=utf-8' --data-binary "@$tmp")"
    rm -f "$tmp"
    printf '%s' "$body"
}

set_checkin_after() {
    # set_checkin_after <minutes> - fails loudly when the rule did not come back as requested.
    local body
    body="$(put_json "$ATOK" /admin/config "{\"checkinAfterMinutes\":$1}")"
    if ! printf '%s' "$body" | grep -q "\"checkinAfterMinutes\":$1"; then
        fail "rule change to checkinAfterMinutes=$1 did not apply: $(printf '%s' "$body" | head -c 140)"
        return 1
    fi
    return 0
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

login_demo() {
    # login_demo <studentNo> -> token on stdout, empty on failure. Rate-limit notices go to stderr so
    # callers can use this in $( ) without the notice ending up inside the token (the smoke hit that
    # bug and named the rule step_err).
    local no="$1" resp tok attempt
    for attempt in 1 2 3 4; do
        resp="$($CURL -X POST "$API/auth/login" -H 'Content-Type: application/json' -d "{\"studentNo\":\"$no\",\"password\":\"$DEMO_PASSWORD\"}")"
        tok="$(printf '%s' "$resp" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
        [ ${#tok} -ge 40 ] && { printf '%s' "$tok"; return 0; }
        # Login is rate-limited per IP per minute; a smoke run or a previous seed can use it up.
        printf '%s' "$resp" | grep -q '"code":10005' && [ $attempt -lt 4 ] && { echo "[seed] login limited for $no, waiting 20s" >&2; sleep 20; }
    done
    return 1
}

reset_demo_student() {
    # The row exists but does not accept $DEMO_PASSWORD: an older seed created it with a different
    # constant, and a BCrypt column cannot be UPDATEd into a known value. Self-heal the way the smoke
    # fixture does - drop dependent rows in FK order, delete the account, let register recreate it.
    local no="$1" uid
    uid="$(mysql_sql "SELECT id FROM user WHERE student_no='$no'")"
    [ -n "$uid" ] || return 0
    mysql_sql "
DELETE FROM notification WHERE user_id=$uid;
DELETE FROM waitlist WHERE user_id=$uid;
DELETE c FROM check_in c JOIN reservation r ON r.id=c.reservation_id WHERE r.user_id=$uid;
DELETE FROM violation WHERE user_id=$uid;
DELETE FROM reservation WHERE user_id=$uid;
DELETE FROM user WHERE id=$uid;" >/dev/null || return 1
    # Registration is limited to 3/hour/IP: re-registering inside the same hour needs the bucket empty.
    docker exec -i seatflow-redis sh -c '
        PW="$(cat /run/secrets/redis_password.txt 2>/dev/null || cat /run/secrets/redis_password)"
        redis-cli -a "$PW" --no-auth-warning --scan --pattern "seatflow:limit:register:*" 2>/dev/null |
        while IFS= read -r k; do [ -n "$k" ] && redis-cli -a "$PW" --no-auth-warning del "$k" >/dev/null; done
    ' >/dev/null 2>&1 || true
}

seed_students() {
    local i no resp tok
    for i in 1 2 3; do
        no="demo000$i"
        if [ "$(mysql_sql "SELECT COUNT(*) FROM user WHERE student_no='$no'")" != "0" ]; then
            step "$no exists, reusing"
        else
            resp="$(post_json "" /auth/register "{\"studentNo\":\"$no\",\"password\":\"$DEMO_PASSWORD\",\"nickname\":\"演示用户 $i\"}")"
            printf '%s' "$resp" | grep -q '"code":0' || { fail "register $no: $(printf '%s' "$resp" | head -c 140)"; continue; }
            step "$no registered"
        fi
        tok="$(login_demo "$no")"
        if [ -z "$tok" ]; then
            step "$no rejects \$DEMO_PASSWORD - resetting the account"
            reset_demo_student "$no" || { fail "could not reset $no"; continue; }
            resp="$(post_json "" /auth/register "{\"studentNo\":\"$no\",\"password\":\"$DEMO_PASSWORD\",\"nickname\":\"演示用户 $i\"}")"
            printf '%s' "$resp" | grep -q '"code":0' || { fail "re-register $no: $(printf '%s' "$resp" | head -c 140)"; continue; }
            tok="$(login_demo "$no")"
        fi
        if [ -z "$tok" ]; then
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
        # The daily counter counts every reservation for that date regardless of status
        # (cancelling or timing out does not refund the quota), so "already holds a pending one"
        # was the wrong test - it let a second attempt through and hit 30006.
        kept="$(mysql_sql "SELECT COUNT(*) FROM reservation r JOIN time_slot s ON s.id=r.slot_id WHERE r.user_id=(SELECT id FROM user WHERE student_no='$no') AND s.slot_date=CURDATE()")"
        if [ "${kept:-0}" -ge 1 ]; then
            step "$no already has $kept reservation(s) for today (daily quota counts all statuses), skipping"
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
        book_slot "$i" "$s" && [ -n "$BOOK_ID" ] && made=$(( made + 1 ))
    done
    step "new demo reservations: $made"
}

history_room() {
    local resp rid now_g end_g out
    rid="$(mysql_sql "SELECT id FROM room WHERE name='DemoHistoryRoom' LIMIT 1")"
    if [ -z "$rid" ]; then
        resp="$(post_json "$ATOK" /admin/rooms '{"name":"DemoHistoryRoom","location":"图书馆 3 楼 演示区","openTime":"00:00","closeTime":"23:59"}')"
        rid="$(json_field id "$resp")"
        [ -z "$rid" ] && { fail "history room could not be created"; return 1; }
    fi
    HISTORY_ROOM_ID="$rid"
    now_g="$(date +%s)"
    now_g=$(( now_g / 300 * 300 ))
    end_g=$(( now_g + 3600 ))
    # A 5-minute grid matches the slots this room already has; a finer grid would be rejected as
    # an overlap (30014) and leave the room unchanged.
    out="$(post_json "$ATOK" /admin/slots/batch "{\"roomId\":$rid,\"startDate\":\"$(date +%F)\",\"endDate\":\"$(date +%F)\",\"weekdays\":[1,2,3,4,5,6,7],\"startTime\":\"$(date -d "@$now_g" +%H:%M)\",\"endTime\":\"$(date -d "@$end_g" +%H:%M)\",\"durationMinutes\":5,\"capacity\":5}")"
    if ! printf '%s' "$out" | grep -q '"created"'; then
        fail "history slots rejected: $(printf '%s' "$out" | head -c 160)"
        return 1
    fi
    step "history room $rid (5-minute grid from $(date -d "@$now_g" +%H:%M)): created=$(json_field created "$out") skipped=$(json_field skipped "$out")"
}

pick_history_slot() {
    # pick_history_slot <minAheadSeconds> <maxAheadSeconds> <studentNo>
    mysql_sql "SELECT s.id FROM time_slot s WHERE s.room_id=$HISTORY_ROOM_ID AND s.remaining>0
        AND TIMESTAMP(s.slot_date, s.start_time) BETWEEN DATE_ADD(NOW(), INTERVAL $1 SECOND) AND DATE_ADD(NOW(), INTERVAL $2 SECOND)
        AND s.id NOT IN (SELECT r.slot_id FROM reservation r WHERE r.user_id=(SELECT id FROM user WHERE student_no='$3'))
        ORDER BY s.start_time LIMIT 1"
}

book_slot() {
    # book_slot <index> <slotId> -> sets BOOK_ID/BOOK_CODE, or BOOK_SKIP with the reason.
    local body code
    BOOK_ID=""; BOOK_CODE=""; BOOK_SKIP=""
    body="$(post_json "${TOKENS[$1]}" /reservations "{\"slotId\":$2}")"
    BOOK_ID="$(printf '%s' "$body" | sed -n 's/.*"reservationId":\([0-9]*\).*/\1/p')"
    BOOK_CODE="$(printf '%s' "$body" | sed -n 's/.*"checkinCode":"\([^"]*\)".*/\1/p')"
    if [ -n "$BOOK_ID" ]; then
        return 0
    fi
    # Business rules are not seed failures: daily quota (30006), pending cap (30007) and sold
    # out (30004) mean the demo data is already rich enough for that card.
    code="$(printf '%s' "$body" | sed -n 's/.*"code":\([0-9]*\).*/\1/p')"
    case "$code" in
        30004|30006|30007) BOOK_SKIP="code=$code $(printf '%s' "$body" | sed -n 's/.*"message":"\([^"]*\)".*/\1/p')"
            step "student $1 skipped by business rule: $BOOK_SKIP"
            return 0 ;;
    esac
    fail "student $1 could not book slot $2: $(printf '%s' "$body" | head -c 140)"
    return 1
}

headroom() {
    # Each student may hold at most 2 pending reservations, and the plain demo seeding already
    # gives them one for today and one for tomorrow. Free the non-today one before adding history.
    local no="$1" tok="$2" rid cnt
    cnt="$(mysql_sql "SELECT COUNT(*) FROM reservation WHERE user_id=(SELECT id FROM user WHERE student_no='$no') AND status=0")"
    [ "${cnt:-0}" -lt 2 ] && return 0
    rid="$(mysql_sql "SELECT r.id FROM reservation r JOIN time_slot s ON s.id=r.slot_id WHERE r.user_id=(SELECT id FROM user WHERE student_no='$no') AND r.status=0 AND s.slot_date<>CURDATE() LIMIT 1")"
    if [ -n "$rid" ]; then
        post_json "$tok" "/reservations/$rid/cancel" '{}' >/dev/null
        step "$no: freed a non-today pending reservation to stay inside the pending limit"
    fi
}

seed_history() {
    local s
    history_room || return 1
    # checked-in row: the slot has to start within the check-in window (start - 15 minutes).
    s="$(pick_history_slot 60 780 demo0001)"
    if [ -z "$s" ]; then
        step "no slot opening the check-in window right now; skipping the checked-in row"
    else
        headroom demo0001 "${TOKENS[1]:-}"
        book_slot 1 "$s"
        if [ -n "$BOOK_ID" ] && [ -n "$BOOK_CODE" ]; then
            post_json "${TOKENS[1]}" "/reservations/$BOOK_ID/checkin" "{\"checkinCode\":\"$BOOK_CODE\"}" >/dev/null
            if [ "$(mysql_sql "SELECT status FROM reservation WHERE id=$BOOK_ID")" = "1" ]; then
                step "history: reservation $BOOK_ID checked in"
            else
                fail "history: reservation $BOOK_ID was not marked as checked in"
            fi
        fi
    fi
    # late-cancel row: cancelling inside the free-cancel window records a violation.
    s="$(pick_history_slot 900 1500 demo0002)"
    if [ -z "$s" ]; then
        step "no slot inside the late-cancel window; skipping the violation row"
    else
        headroom demo0002 "${TOKENS[2]:-}"
        book_slot 2 "$s"
        if [ -n "$BOOK_ID" ]; then
            post_json "${TOKENS[2]}" "/reservations/$BOOK_ID/cancel" '{}' >/dev/null
            if [ "$(mysql_sql "SELECT COUNT(*) FROM violation WHERE reservation_id=$BOOK_ID")" = "1" ]; then
                step "history: reservation $BOOK_ID late-cancelled and recorded a violation"
            else
                fail "history: late cancel of $BOOK_ID produced no violation row"
            fi
        fi
    fi
}

seed_expired_row() {
    # The timeout card needs expire_at to pass, which is 15 minutes out by default. Lower the
    # rule temporarily through the admin API (PUT), then restore it from a trap so no exit path
    # can leave the demo environment with a 1-minute check-in window.
    local before cfg s rid waited status
    cfg="$($CURL -H "Authorization: Bearer $ATOK" "$API/admin/config")"
    before="$(json_field checkinAfterMinutes "$cfg")"
    [ -z "$before" ] && { fail "expired: could not read checkinAfterMinutes"; return 1; }
    trap "set_checkin_after $before >/dev/null 2>&1 || true" RETURN
    history_room || return 1
    set_checkin_after 1 || return 1
    # expire_at = slot start + 1 minute; the ZSet poller runs every 30s and the DB scan every
    # 60s. A 5-minute grid means the next start can be ~300s away, so allow 540s of waiting.
    s="$(pick_history_slot 60 360 demo0003)"
    if [ -z "$s" ]; then
        step "expired: no slot starting in the next 6 minutes; skipping the timeout row"
        return 0
    fi
    headroom demo0003 "${TOKENS[3]:-}"
    book_slot 3 "$s"
    rid="$BOOK_ID"
    [ -z "$rid" ] && return 0
    step "expired: reservation $rid expires 1 minute after its slot starts (waiting <=540s)"
    waited=0
    status="$(mysql_sql "SELECT status FROM reservation WHERE id=$rid")"
    while [ "$status" != "3" ] && [ $waited -lt 540 ]; do
        sleep 10
        waited=$(( waited + 10 ))
        status="$(mysql_sql "SELECT status FROM reservation WHERE id=$rid")"
    done
    if [ "$status" = "3" ]; then
        step "expired: reservation $rid auto-cancelled after ${waited}s"
    else
        fail "expired: reservation $rid is still status '$status' after ${waited}s"
        return 1
    fi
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
    # Keep the demo accounts by default: registration is limited to 3 per hour per IP, so a
    # purge that deletes them makes the next seed unusable for up to an hour. Use
    # PURGE_USERS=1 only when you really want to reset identities.
    if [ "${PURGE_USERS:-0}" = "1" ]; then
        mysql_sql "DELETE FROM user WHERE student_no LIKE 'demo%';" >/dev/null
        step "purged demo* accounts (PURGE_USERS=1; the next seed must re-register, limited to 3/hour/IP)"
    else
        step "demo* accounts kept; only Demo% business data was removed"
    fi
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
if [ "$WITH_HISTORY" = "1" ] || [ "$WITH_EXPIRE" = "1" ]; then
    seed_history
    [ "$WITH_EXPIRE" = "1" ] && seed_expired_row
fi
report

if [ "$FAILURES" -gt 0 ]; then
    echo "SEED FAIL ($FAILURES)"
    exit 1
fi
echo "SEED OK - admin: see secrets/${ADMIN_PASSWORD_FILE}; students: demo0001..3 / $DEMO_PASSWORD"
exit 0
