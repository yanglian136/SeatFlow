#!/usr/bin/env bash
# MySQL logical backup for SeatFlow, written outside the repository (D: drive by default).
#
# AOF keeps the cache warm across restarts; it is NOT a backup. This is the dump path that
# survives a lost volume, and `scripts/verify-backup.sh` is the restore drill proving it.
#
# Environment overrides:
#   BACKUP_DIR       target directory          (default D:/_backups/seatflow)
#   BACKUP_COPY_TO   off-disk destination root; a seatflow/ subdir is created inside it and
#                    the copy is sha256-compared plus gzip-verified at the target. Unset = no
#                    second copy, which on a single-disk machine means "snapshot, not backup".
#   KEEP             files to retain           (default 14)
#   MYSQL_CONTAINER / SECRETS_DIR             container name and secrets folder
#   DB_TARGET=docker|host                     dump from the compose container (default) or from a
#                    MySQL running on this machine - which is where the developer's real seatflow
#                    lives (127.0.0.1:3306, the one Navicat shows). Host mode uses the app account
#                    from secrets/mysql_password.txt via MYSQL_PWD, so no admin password is needed
#                    and nothing lands on a command line.
#   MYSQL_HOST / MYSQL_PORT / MYSQL_USER / MYSQLDUMP   host-mode connection + client path
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-D:/_backups/seatflow}"
KEEP="${KEEP:-14}"
MYSQL_CONTAINER="${MYSQL_CONTAINER:-seatflow-mysql}"
SECRETS_DIR="${SECRETS_DIR:-$ROOT/secrets}"
DB_TARGET="${DB_TARGET:-docker}"
MYSQLDUMP="${MYSQLDUMP:-D:/MySQL/MySQL Server 8.0/bin/mysqldump.exe}"
MYSQL_HOST="${MYSQL_HOST:-127.0.0.1}"
MYSQL_PORT="${MYSQL_PORT:-3306}"
MYSQL_USER="${MYSQL_USER:-seatflow}"
STAMP="$(date +%Y%m%d-%H%M%S)"
DB_NAME="seatflow"

if [ "$DB_TARGET" = "host" ]; then
    [ -x "$MYSQLDUMP" ] || { echo "missing mysqldump client: $MYSQLDUMP (override with MYSQLDUMP)" >&2; exit 1; }
    APP_PW_FILE="$SECRETS_DIR/mysql_password.txt"
    if [ ! -f "$APP_PW_FILE" ]; then
        echo "missing $APP_PW_FILE (run: bash scripts/init-secrets.sh)" >&2
        exit 1
    fi
else
    ROOT_PW_FILE="$SECRETS_DIR/mysql_root_password.txt"
    if [ ! -f "$ROOT_PW_FILE" ]; then
        echo "missing $ROOT_PW_FILE (run: bash scripts/init-secrets.sh)" >&2
        exit 1
    fi

    if ! docker inspect -f '{{.State.Status}}' "$MYSQL_CONTAINER" 2>/dev/null | grep -q '^running$'; then
        echo "$MYSQL_CONTAINER is not running; start the stack first" >&2
        exit 1
    fi
fi

mkdir -p "$BACKUP_DIR"
OUT="$BACKUP_DIR/seatflow-$STAMP.sql.gz"
TMP="$BACKUP_DIR/.seatflow-$STAMP.sql.gz.part"

echo "Dumping $DB_NAME from $([ "$DB_TARGET" = "host" ] && echo "$MYSQL_USER@$MYSQL_HOST:$MYSQL_PORT" || echo "container $MYSQL_CONTAINER") ..."
# --single-transaction keeps InnoDB consistent without locking. The password is never on a command
# line: in container mode it is read inside the container from the mounted secret, in host mode it
# travels through MYSQL_PWD. `--routines` is container-only - the schema has no stored routines, and
# the app account is not granted the global SHOW ROUTINE privilege.
if [ "$DB_TARGET" = "host" ]; then
    MYSQL_PWD="$(cat "$SECRETS_DIR/mysql_password.txt")" "$MYSQLDUMP" --no-defaults --protocol=TCP \
        -h"$MYSQL_HOST" -P"$MYSQL_PORT" -u"$MYSQL_USER" \
        --single-transaction --triggers --set-gtid-purged=OFF --no-tablespaces "$DB_NAME" 2>/dev/null \
        | gzip -9 > "$TMP"
else
    docker exec -i "$MYSQL_CONTAINER" \
        sh -c 'mysqldump -uroot -p"$(cat /run/secrets/mysql_root_password)" --single-transaction --routines --triggers --set-gtid-purged=OFF --no-tablespaces '"$DB_NAME"' 2>/dev/null' \
        | gzip -9 > "$TMP"
fi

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
    # Counting instead of `grep -q`: with pipefail, `grep -q` exits at the first match and can
    # kill gunzip with SIGPIPE, which turns a matching dump into a false FAIL as the file grows
    # past the pipe buffer.
    if [ "$(gzip -dc "$OUT" | grep -cF "$anchor")" -eq 0 ]; then
        echo "FAIL: dump does not contain: $anchor" >&2
        exit 1
    fi
done

TABLES="$(gzip -dc "$OUT" | grep -c '^CREATE TABLE' || true)"
echo "backup: $OUT"
echo "size:   $SIZE bytes, tables: $TABLES"

# Off-disk copy. This machine has a single physical disk, so without a target on other media
# the dump below is not a real backup - it dies with the volume it is meant to recover from.
COPY_TARGET="${BACKUP_COPY_TO:-}"
if [ -n "$COPY_TARGET" ]; then
    DEST_DIR="$COPY_TARGET/seatflow"
    if ! mkdir -p "$DEST_DIR"; then
        echo "FAIL: cannot write to BACKUP_COPY_TO=$COPY_TARGET" >&2
        exit 1
    fi
    DEST="$DEST_DIR/$(basename "$OUT")"
    cp "$OUT" "$DEST.part" && mv "$DEST.part" "$DEST"

    SRC_HASH="$(sha256sum "$OUT" | cut -d' ' -f1)"
    DST_HASH="$(sha256sum "$DEST" | cut -d' ' -f1)"
    if [ "$SRC_HASH" != "$DST_HASH" ]; then
        echo "FAIL: checksum mismatch after copy" >&2
        echo "  source: $SRC_HASH" >&2
        echo "  target: $DST_HASH  ($DEST)" >&2
        mv "$DEST" "$DEST.mismatch" 2>/dev/null || true
        exit 1
    fi
    # Reading it back at the destination is the part that catches a half-mounted or flaky share;
    # matching checksums alone can still sit on a file the target device cannot serve later.
    if ! gunzip -t "$DEST"; then
        echo "FAIL: copy at $DEST does not decompress" >&2
        exit 1
    fi
    echo "off-disk copy: $DEST (sha256 verified, gzip readable at target)"
else
    echo "WARNING: BACKUP_COPY_TO is not set, so no second copy was made." >&2
    echo "         $BACKUP_DIR lives on the same physical disk as the MySQL volume." >&2
    echo "         Until a target on other media is configured, treat this as a snapshot, not a backup." >&2
fi

# A single, always-current file plus its checksum, so moving a copy off this disk is one
# drag-and-drop instead of hunting for a timestamped name. It is excluded from pruning below.
LATEST="$BACKUP_DIR/seatflow-latest.sql.gz"
SRC_HASH="$(sha256sum "$OUT" | cut -d' ' -f1)"
cp "$OUT" "$LATEST.part" && mv "$LATEST.part" "$LATEST"
printf '%s  seatflow-latest.sql.gz\n' "$SRC_HASH" > "$LATEST.sha256"
if [ "$(sha256sum "$LATEST" | cut -d' ' -f1)" != "$SRC_HASH" ]; then
    echo "FAIL: latest pointer file does not match the fresh dump" >&2
    exit 1
fi
gunzip -t "$LATEST" || { echo "FAIL: $LATEST does not decompress" >&2; exit 1; }
echo "handy copy: $LATEST (+ $LATEST.sha256)"
if [ -n "$COPY_TARGET" ]; then
    cp "$LATEST" "$DEST_DIR/seatflow-latest.sql.gz.part" \
        && mv "$DEST_DIR/seatflow-latest.sql.gz.part" "$DEST_DIR/seatflow-latest.sql.gz" \
        && printf '%s  seatflow-latest.sql.gz\n' "$SRC_HASH" > "$DEST_DIR/seatflow-latest.sql.gz.sha256"
    echo "            mirrored to $DEST_DIR/seatflow-latest.sql.gz"
fi

# Retention: keep the newest $KEEP dumps. Only files matching our own timestamped prefix are
# touched - the stable "latest" name stays out of the count.
COUNT="$(ls -1 "$BACKUP_DIR"/seatflow-2*.sql.gz 2>/dev/null | wc -l | tr -d ' ')"
if [ "$COUNT" -gt "$KEEP" ]; then
    echo "pruning: $COUNT files, keeping $KEEP"
    ls -1t "$BACKUP_DIR"/seatflow-2*.sql.gz | tail -n "+$(( KEEP + 1 ))" | while read -r old; do
        rm -f "$old"
        echo "removed: $old"
    done
fi

echo "BACKUP OK"
