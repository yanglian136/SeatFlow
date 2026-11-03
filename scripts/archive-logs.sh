#!/usr/bin/env bash
# operation_log retention: export rows older than the window, then delete them.
#
# operation_log is the only append-only table in this schema (each check-in, unban, password
# reset, capacity change and rule change appends a row). It has no retention policy otherwise,
# so it grows forever. Archived rows leave the database but stay readable as TSV.gz outside the
# repository, which is what makes deleting audit data defensible.
#
# Environment overrides:
#   RETENTION_DAYS   window to keep   (default 180)
#   ARCHIVE_DIR      where archives go (default D:/_backups/seatflow/logs)
#   DRY_RUN=1        report only, delete nothing
#   MYSQL_CONTAINER / SECRETS_DIR
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RETENTION_DAYS="${RETENTION_DAYS:-180}"
ARCHIVE_DIR="${ARCHIVE_DIR:-D:/_backups/seatflow/logs}"
DRY_RUN="${DRY_RUN:-0}"
MYSQL_CONTAINER="${MYSQL_CONTAINER:-seatflow-mysql}"
SECRETS_DIR="${SECRETS_DIR:-$ROOT/secrets}"
STAMP="$(date +%Y%m%d-%H%M%S)"

case "$RETENTION_DAYS" in
    ''|*[!0-9]*) echo "RETENTION_DAYS must be a non-negative integer, got: $RETENTION_DAYS" >&2; exit 1 ;;
esac

ROOT_PW_FILE="$SECRETS_DIR/mysql_root_password.txt"
[ -f "$ROOT_PW_FILE" ] || { echo "missing $ROOT_PW_FILE (run: bash scripts/init-secrets.sh)" >&2; exit 1; }

# The password is read from the secret mounted inside the container: `-e MP="$(cat file)"` would
# leave it in the host docker process' argv, readable by any local process.
sql() {
    docker exec -i "$MYSQL_CONTAINER" \
        sh -c 'mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" seatflow -Nse "'"$1"'"' 2>/dev/null </dev/null
}

# --batch (not --raw) keeps tabs/newlines escaped, so one row is exactly one line.
dump_batch() {
    docker exec -i "$MYSQL_CONTAINER" \
        sh -c 'mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" --batch seatflow -e "'"$1"'"' 2>/dev/null </dev/null
}

CUTOFF="DATE_SUB(NOW(), INTERVAL $RETENTION_DAYS DAY)"
TOTAL="$(sql "SELECT COUNT(*) FROM operation_log")"
DUE="$(sql "SELECT COUNT(*) FROM operation_log WHERE created_at < $CUTOFF")"
NEWEST="$(sql "SELECT IFNULL(MAX(created_at),'-') FROM operation_log")"

echo "operation_log: total=$TOTAL older_than_${RETENTION_DAYS}d=$DUE newest=$NEWEST"

if [ "$DUE" = "0" ]; then
    echo "ARCHIVE: nothing outside the window (no-op)"
    exit 0
fi

if [ "$DRY_RUN" = "1" ]; then
    echo "ARCHIVE DRY RUN: would archive $DUE rows to $ARCHIVE_DIR and then delete them"
    dump_batch "SELECT id, operator_id, action, target_type, target_id, result, LEFT(detail,80), error_message, created_at FROM operation_log WHERE created_at < $CUTOFF ORDER BY created_at" \
        | head -6
    exit 0
fi

mkdir -p "$ARCHIVE_DIR"
OUT="$ARCHIVE_DIR/operation_log-before-${RETENTION_DAYS}d-$STAMP.tsv.gz"
TMP="$OUT.part"

dump_batch "SELECT id, operator_id, action, target_type, target_id, result, detail, error_message, created_at FROM operation_log WHERE created_at < $CUTOFF ORDER BY created_at" \
    | gzip -c > "$TMP"
mv "$TMP" "$OUT"

# Never delete what we could not write out: the exported line count must equal the rows due.
ARCHIVED_LINES="$(gzip -dc "$OUT" | grep -c '^' || true)"
# One line is the column header emitted by --batch.
DATA_LINES=$(( ARCHIVED_LINES - 1 ))
if [ "$DATA_LINES" != "$DUE" ]; then
    echo "FAIL: archive holds $DATA_LINES rows but $DUE were due; deleting nothing" >&2
    echo "archive kept for inspection: $OUT" >&2
    exit 1
fi

GZ_SIZE="$(wc -c < "$OUT" | tr -d ' ')"
if [ "$GZ_SIZE" -lt 20 ]; then
    echo "FAIL: archive is only $GZ_SIZE bytes; deleting nothing" >&2
    exit 1
fi

sql "DELETE FROM operation_log WHERE created_at < $CUTOFF" >/dev/null
STILL_DUE="$(sql "SELECT COUNT(*) FROM operation_log WHERE created_at < $CUTOFF")"
REMAINING="$(sql "SELECT COUNT(*) FROM operation_log")"
if [ "$STILL_DUE" != "0" ]; then
    echo "FAIL: $STILL_DUE rows survived the delete; archive: $OUT" >&2
    exit 1
fi

echo "archived: $OUT ($GZ_SIZE bytes gz, $DATA_LINES rows)"
echo "operation_log: $TOTAL -> $REMAINING rows kept"
echo "ARCHIVE OK"
