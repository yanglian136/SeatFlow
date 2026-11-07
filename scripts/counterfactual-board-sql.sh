#!/usr/bin/env bash
# Counterfactual for scripts/check-board-sql.sh: prove it fires when the per-room statement shape
# appears inside its measurement window. The regression it defends against is "build() goes back to
# a query per room", and that produces exactly this digest - so the injection calls the endpoint that
# issues the same statement instead of rebuilding the image with reverted code (same digest, a minute
# instead of three). Needs the deployed stack and the smoke fixture account.
#
# Opt-in: no gate runs this. Run it after changing check-board-sql.sh or the board query path.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PW="$(sed -n 's/^USER_PW="\(.*\)"/\1/p' scripts/smoke-container.sh | head -1)"
API="${GATEWAY:-https://127.0.0.1:8081}/api"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat >"$WORK/pair.sql" <<'SQL'
SELECT s.room_id, s.slot_date FROM time_slot s JOIN room r ON r.id = s.room_id
WHERE r.status = 1 AND s.slot_date >= CURDATE() ORDER BY s.slot_date, s.room_id LIMIT 1;
SQL
read -r ROOM DATE < <(docker exec -i seatflow-mysql \
    sh -c 'mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" seatflow -N -s' <"$WORK/pair.sql" 2>/dev/null | tr -d '\r')
[ -n "${ROOM:-}" ] || { echo "no enabled room with a bookable-window slot to hammer; seed one first"; exit 1; }
echo "hammer target room/date: $ROOM $DATE"

TOK="$(curl -sk -X POST "$API/auth/login" -H 'Content-Type: application/json' \
    -d "{\"studentNo\":\"SMOKEUSERA\",\"password\":\"$PW\"}" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
[ ${#TOK} -ge 40 ] || { echo "could not log in (token length ${#TOK})"; exit 1; }

BOARD_SWEEPS=2 bash scripts/check-board-sql.sh >"$WORK/check.log" 2>&1 &
CHK=$!
sleep 6

end=$((SECONDS + 60))
n=0
first=""
while [ "$SECONDS" -lt "$end" ] && kill -0 "$CHK" 2>/dev/null; do
    code="$(curl -sk -o /dev/null -w '%{http_code}' "$API/rooms/$ROOM/slots?date=$DATE" -H "Authorization: Bearer $TOK")"
    # Print the first code: an injection that never reaches the endpoint (disabled room, bad date)
    # still moves the room-by-id digest and would look like a passing counterfactual otherwise.
    [ -n "$first" ] || first="$code"
    [ "$code" = "200" ] && n=$((n + 1))
    sleep 2
done
wait "$CHK"; rc=$?
echo "injected per-room slot reads: first HTTP $first, $n answered 200"
echo "check rc=$rc (expect 1: the gate must call the injection an N+1)"
echo "--- gate output ---"
cat "$WORK/check.log"
[ "$rc" -eq 1 ] || exit 1
