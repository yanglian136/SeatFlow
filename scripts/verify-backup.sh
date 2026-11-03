#!/usr/bin/env bash
# Restore drill: load the newest (or FILE=...) backup into a throwaway database inside the
# same MySQL container, prove the application's own queries run against it, then drop it.
#
# An untested backup is not a backup. This is the half that makes scripts/backup-mysql.sh
# worth trusting, so it asserts real things and reports the ones it cannot.
#
# Environment overrides:
#   FILE             specific .sql.gz to drill with   (default: newest in BACKUP_DIR)
#   BACKUP_DIR       where dumps live                 (default D:/_backups/seatflow)
#   DRILL_DB         scratch schema name              (default seatflow_drill)
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-D:/_backups/seatflow}"
MYSQL_CONTAINER="${MYSQL_CONTAINER:-seatflow-mysql}"
REDIS_CONTAINER="${REDIS_CONTAINER:-seatflow-redis}"
SECRETS_DIR="${SECRETS_DIR:-$ROOT/secrets}"
DRILL_DB="${DRILL_DB:-seatflow_drill}"
SOURCE_DB="seatflow"
LIVE_DB="$SOURCE_DB"

FAILURES=0
step() { echo "[drill] $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "[drill] FAIL: $1"; }

ROOT_PW_FILE="$SECRETS_DIR/mysql_root_password.txt"
[ -f "$ROOT_PW_FILE" ] || { echo "missing $ROOT_PW_FILE" >&2; exit 1; }

# The password is read from the secret mounted inside the container: `-e MP="$(cat file)"` would
# leave it in the host docker process' argv, readable by any local process.
sql() {
    # </dev/null matters: `docker exec -i` otherwise inherits the caller's stdin, and when sql()
    # is called inside a `while read` loop it silently swallows the remaining lines.
    docker exec -i "$MYSQL_CONTAINER" \
        sh -c 'mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" -Nse "'"$1"'"' 2>/dev/null </dev/null
}

sqlfile() {
    # mysqldump emits unqualified CREATE TABLE statements, so the target schema must be
    # selected on the client; otherwise the restore fails with "No database selected".
    docker exec -i "$MYSQL_CONTAINER" \
        sh -c 'mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" '"$DRILL_DB" 2>/dev/null
}

DUMP="${FILE:-}"
if [ -z "$DUMP" ]; then
    DUMP="$(ls -1t "$BACKUP_DIR"/seatflow-*.sql.gz 2>/dev/null | head -1 || true)"
fi
if [ -z "$DUMP" ] || [ ! -f "$DUMP" ]; then
    echo "no backup found in $BACKUP_DIR; run: bash scripts/backup-mysql.sh" >&2
    exit 1
fi
step "drilling with $(basename "$DUMP")"

drop_drill() {
    sql "DROP DATABASE IF EXISTS $DRILL_DB" >/dev/null
}
trap drop_drill EXIT

if [ "$(sql "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$DRILL_DB'")" != "0" ]; then
    fail "database $DRILL_DB already exists; refusing to overwrite it"
    exit 1
fi

EXPECTED_TABLES="$(gzip -dc "$DUMP" | grep -c '^CREATE TABLE' || true)"
[ "${EXPECTED_TABLES:-0}" -ge 8 ] || { fail "dump declares only $EXPECTED_TABLES tables"; exit 1; }

sql "CREATE DATABASE $DRILL_DB CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci" >/dev/null
step "loading into $DRILL_DB ..."
LOAD_START="$(date +%s)"
gzip -dc "$DUMP" | sed 's/^USE `seatflow`;/USE `'"$DRILL_DB"'`;/' | sqlfile
LOAD_RC=$?
LOAD_SECS=$(( $(date +%s) - LOAD_START ))
[ $LOAD_RC -eq 0 ] || fail "restore exited with $LOAD_RC"

RESTORED_TABLES="$(sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DRILL_DB' AND table_type='BASE TABLE'")"
if [ "${RESTORED_TABLES:-0}" != "$EXPECTED_TABLES" ]; then
    fail "restored $RESTORED_TABLES tables, dump declared $EXPECTED_TABLES"
else
    step "schema restored: $RESTORED_TABLES tables in ${LOAD_SECS}s"
fi

# The constraints the anti-oversell and idempotent-notification logic rely on must exist,
# not just the tables.
check_index() {
    local table="$1" index="$2" n
    n="$(sql "SELECT COUNT(*) FROM information_schema.statistics WHERE table_schema='$DRILL_DB' AND table_name='$table' AND index_name='$index'")"
    if [ "${n:-0}" = "0" ]; then
        fail "index $index missing on $table in the restored schema"
    fi
}
check_index "user" "uk_user_student_no"
check_index "time_slot" "uk_slot_room_date_start"
check_index "reservation" "uk_reservation_user_slot_active"
check_index "notification" "uk_notification_reservation_type"
check_index "check_in" "uk_check_in_reservation"
step "critical unique indexes present in the restored schema"

# Run the application's own representative queries against the restored data.
APP_QUERIES="
SELECT COUNT(*) FROM $DRILL_DB.reservation r JOIN $DRILL_DB.time_slot s ON s.id=r.slot_id JOIN $DRILL_DB.room rm ON rm.id=s.room_id;
SELECT COUNT(*) FROM $DRILL_DB.reservation r JOIN $DRILL_DB.user u ON u.id=r.user_id WHERE r.status=0;
SELECT COUNT(*) FROM $DRILL_DB.operation_log;
SELECT COUNT(*) FROM $DRILL_DB.notification n JOIN $DRILL_DB.reservation r ON r.id=n.reservation_id WHERE n.is_read=0;"
qn=0
while IFS= read -r q; do
    [ -z "$q" ] && continue
    qn=$((qn + 1))
    out="$(sql "$q")"
    case "$out" in
        ''|*[!0-9]*) fail "query $qn did not return a count against the restored schema (got: $out)" ;;
    esac
done <<EOF
$APP_QUERIES
EOF
[ $qn -gt 0 ] && step "$qn application queries executed on the restored schema"

# Row counts: reported, and compared with the live schema so a silently empty restore is caught.
COUNT_TABLES="user room time_slot reservation notification operation_log waitlist violation check_in sys_config"
diff_rows=""
empty_rows=""
for t in $COUNT_TABLES; do
    live="$(sql "SELECT COUNT(*) FROM $LIVE_DB.$t")"
    drill="$(sql "SELECT COUNT(*) FROM $DRILL_DB.$t")"
    [ -z "$live" ] && live=0
    [ -z "$drill" ] && drill=0
    printf '  %-14s live=%-6s restored=%s\n' "$t" "$live" "$drill"
    if [ "$live" != "$drill" ]; then
        diff_rows="$diff_rows $t($live/$drill)"
    fi
    # A schema-only dump restores an empty database, which passes every structural check above.
    if [ "$drill" = "0" ] && [ "$live" != "0" ]; then
        empty_rows="$empty_rows $t(live=$live)"
    fi
done
if [ -n "$empty_rows" ]; then
    fail "restored tables are empty while the live database had rows:$empty_rows - the dump lost its data section"
elif [ -n "$diff_rows" ]; then
    step "row counts differ (expected if data changed after the dump):$diff_rows"
else
    step "row counts match the live schema"
fi

if [ "$FAILURES" -gt 0 ]; then
    echo "RESTORE DRILL: FAIL ($FAILURES)"
    exit 1
fi
echo "RESTORE DRILL: PASS (restore ${LOAD_SECS}s, $RESTORED_TABLES tables)"
