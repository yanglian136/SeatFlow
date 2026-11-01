#!/usr/bin/env bash
# MySQL logical backup for SeatFlow, written outside the repository (D: drive by default).
#
# AOF keeps the cache warm across restarts; it is NOT a backup. This is the dump path that
# survives a lost volume, and `scripts/verify-backup.sh` is the restore drill proving it.
#
# Environment overrides:
#   BACKUP_DIR  target directory          (default D:/_backups/seatflow)
#   KEEP        files to retain           (default 14)
#   MYSQL_CONTAINER / SECRETS_DIR         container name and secrets folder
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-D:/_backups/seatflow}"
KEEP="${KEEP:-14}"
MYSQL_CONTAINER="${MYSQL_CONTAINER:-seatflow-mysql}"
SECRETS_DIR="${SECRETS_DIR:-$ROOT/secrets}"
STAMP="$(date +%Y%m%d-%H%M%S)"
DB_NAME="seatflow"

ROOT_PW_FILE="$SECRETS_DIR/mysql_root_password.txt"
if [ ! -f "$ROOT_PW_FILE" ]; then
    echo "missing $ROOT_PW_FILE (run: bash scripts/init-secrets.sh)" >&2
    exit 1
fi

if ! docker inspect -f '{{.State.Status}}' "$MYSQL_CONTAINER" 2>/dev/null | grep -q '^running$'; then
    echo "$MYSQL_CONTAINER is not running; start the stack first" >&2
    exit 1
fi

mkdir -p "$BACKUP_DIR"
OUT="$BACKUP_DIR/seatflow-$STAMP.sql.gz"
TMP="$BACKUP_DIR/.seatflow-$STAMP.sql.gz.part"

echo "Dumping $DB_NAME from $MYSQL_CONTAINER ..."
# --single-transaction keeps InnoDB consistent without locking; the password is passed via the
# container environment so it never appears on the host command line.
docker exec -i -e MP="$(cat "$ROOT_PW_FILE")" "$MYSQL_CONTAINER" \
    sh -c 'mysqldump -uroot -p"$MP" --single-transaction --routines --triggers --set-gtid-purged=OFF --no-tablespaces '"$DB_NAME"' 2>/dev/null' \
    | gzip -9 > "$TMP"

mv "$TMP" "$OUT"

SIZE="$(wc -c < "$OUT" | tr -d ' ')"
if [ "$SIZE" -lt 1024 ]; then
    echo "FAIL: dump is only $SIZE bytes, refusing to treat it as a backup" >&2
    exit 1
fi

# Integrity: gzip container must decompress cleanly and still contain the schema anchors the
# application depends on (a truncated or wrong-database file would pass a size check alone).
if ! gunzip -t "$OUT"; then
    echo "FAIL: gzip integrity check on $OUT" >&2
    exit 1
fi

for anchor in "CREATE TABLE \`reservation\`" "CREATE TABLE \`time_slot\`" "CREATE TABLE \`operation_log\`" "CREATE TABLE \`notification\`" "uk_notification_reservation_type"; do
    if ! gzip -dc "$OUT" | grep -qF "$anchor"; then
        echo "FAIL: dump does not contain: $anchor" >&2
        exit 1
    fi
done

TABLES="$(gzip -dc "$OUT" | grep -c '^CREATE TABLE' || true)"
echo "backup: $OUT"
echo "size:   $SIZE bytes, tables: $TABLES"

# Retention: keep the newest $KEEP dumps. Only files matching our own prefix are touched.
COUNT="$(ls -1 "$BACKUP_DIR"/seatflow-*.sql.gz 2>/dev/null | wc -l | tr -d ' ')"
if [ "$COUNT" -gt "$KEEP" ]; then
    echo "pruning: $COUNT files, keeping $KEEP"
    ls -1t "$BACKUP_DIR"/seatflow-*.sql.gz | tail -n "+$(( KEEP + 1 ))" | while read -r old; do
        rm -f "$old"
        echo "removed: $old"
    done
fi

echo "BACKUP OK"
