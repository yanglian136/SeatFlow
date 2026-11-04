#!/usr/bin/env bash
# Point SeatFlow at the MySQL you already use in Navicat (127.0.0.1:3306) instead of any private
# instance, and bring that database up to the current schema.
#
# Why this exists: the IDE reads DB_HOST/DB_PORT from secrets/local-env.properties, and until now
# the only writer of that file was dev-offline.sh - so "which server am I on" was decided by
# whichever script last ran. This script makes the developer's own instance the target, and it is
# the only path that can create the app account there, because that needs the server's admin
# password, which you type here and which never leaves your terminal.
#
# The admin password is read with a silent prompt and passed to the client through MYSQL_PWD, so
# it appears in no command line, no log and no file.
#
# Usage:
#   bash scripts/setup-host-db.sh                    # 127.0.0.1:3306, admin user root
#   DB_PORT=3307 bash scripts/setup-host-db.sh
#   RESTORE=1 bash scripts/setup-host-db.sh          # also import the newest backup (drops tables)
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

SECRETS="$ROOT/secrets"
MYSQL_BIN="${MYSQL_BIN:-D:/MySQL/MySQL Server 8.0/bin/mysql.exe}"
HOST="${DB_HOST_TARGET:-127.0.0.1}"
PORT="${DB_PORT:-3306}"
ADMIN_USER="${DB_ADMIN_USER:-root}"
DB_NAME="seatflow"
REDIS_PORT="${DEV_REDIS_PORT:-16399}"
BACKUP_DIR="${BACKUP_DIR:-D:/_backups/seatflow}"

die() { echo "setup-host-db: $1" >&2; exit 1; }
note() { echo "setup-host-db: $1"; }

[ -x "$MYSQL_BIN" ] || die "missing mysql client: $MYSQL_BIN (override with MYSQL_BIN)"
[ -f "src/main/resources/db/schema.sql" ] || die "missing src/main/resources/db/schema.sql"
command -v openssl >/dev/null 2>&1 || die "openssl is required to generate the app password"

run_sql() {
    # run_sql <sql> - stdin keeps the statement out of argv; MYSQL_PWD keeps the password out too.
    printf '%s\n' "$1" | "$MYSQL_BIN" --no-defaults --protocol=TCP -h"$HOST" -P"$PORT" 2>&1
}

note "target: $ADMIN_USER@$HOST:$PORT - you will be asked for that server's password"
note "(it is typed, never echoed, and passed to the client through MYSQL_PWD, not the command line)"
read -rs -p "MySQL password for $ADMIN_USER@$HOST:$PORT: " ADMIN_PW
echo
[ -n "${ADMIN_PW:-}" ] || die "empty password entered"
export MYSQL_PWD="$ADMIN_PW"

echo "== 1) which server is this actually? =="
ident="$(run_sql "SELECT CONCAT('port=', @@port, ' version=', VERSION(), ' datadir=', @@datadir)")"
case "$ident" in
    port=*) note "$ident" ;;
    *) die "cannot authenticate as $ADMIN_USER on $HOST:$PORT: $ident" ;;
esac

echo "== 2) rotate the app account password (the previous value was printed into a chat window) =="
NEW_PW="$(openssl rand -hex 24)"
if [ -f "$SECRETS/mysql_password.txt" ]; then
    cp "$SECRETS/mysql_password.txt" "$SECRETS/mysql_password.txt.before-rotation" 2>/dev/null || true
    note "old value kept in secrets/mysql_password.txt.before-rotation for the Docker volume"
fi
printf '%s' "$NEW_PW" > "$SECRETS/mysql_password.txt" || die "cannot write secrets/mysql_password.txt"
chmod 600 "$SECRETS/mysql_password.txt" 2>/dev/null || true
note "new app password written to secrets/mysql_password.txt (not printed here)"

echo "== 3) create/refresh '$DB_NAME'@'localhost' on this server =="
out="$(run_sql "CREATE USER IF NOT EXISTS '$DB_NAME'@'localhost' IDENTIFIED BY '$NEW_PW';
ALTER USER '$DB_NAME'@'localhost' IDENTIFIED BY '$NEW_PW';")"
printf '%s' "$out" | grep -qi "error" && die "could not create the app account: $out"

echo "== 4) apply schema.sql (creates the database and any missing tables) =="
"$MYSQL_BIN" --no-defaults --protocol=TCP -h"$HOST" -P"$PORT" < src/main/resources/db/schema.sql > /dev/null 2> "secrets/.schema-apply.err"
if grep -qi "error" "secrets/.schema-apply.err"; then
    head -5 "secrets/.schema-apply.err"; die "schema.sql did not apply cleanly"
fi
rm -f "secrets/.schema-apply.err"

echo "== 5) grant, then run the V2.4/V2.5 migrations against this host =="
out="$(run_sql "GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_NAME'@'localhost'; FLUSH PRIVILEGES;")"
printf '%s' "$out" | grep -qi "error" && die "grant failed: $out"
if ! DB_TARGET=host DB_HOST="$HOST" DB_PORT="$PORT" DB_NAME="$DB_NAME" bash scripts/migrate-db.sh; then
    die "migrate-db.sh reported a problem; the app account was created but the schema may be partial"
fi

echo "== 6) verify with the app account, not the admin one =="
tables="$(MYSQL_PWD="$NEW_PW" "$MYSQL_BIN" --no-defaults --protocol=TCP -h"$HOST" -P"$PORT" \
    -u"$DB_NAME" "$DB_NAME" -Nse "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB_NAME'" 2>&1)"
case "$tables" in
    ''|*[!0-9]*) die "the app account cannot read the schema: $tables" ;;
esac
[ "$tables" -ge 10 ] || die "expected at least 10 tables, found $tables"
note "app account works; $tables tables present"
cols="$(MYSQL_PWD="$NEW_PW" "$MYSQL_BIN" --no-defaults --protocol=TCP -h"$HOST" -P"$PORT" -u"$DB_NAME" "$DB_NAME" \
    -Nse "SELECT CONCAT('user.password_change_required=', COUNT(*)) FROM information_schema.columns WHERE table_schema='$DB_NAME' AND table_name='user' AND column_name='password_change_required'")"
note "$cols"

echo "== 7) make the IDE follow this server =="
bash scripts/init-secrets.sh > /dev/null || die "init-secrets.sh failed while regenerating local-env.properties"
. scripts/lib-local-endpoints.sh
endpoint_apply "$HOST" "$PORT" "127.0.0.1" "$REDIS_PORT" \
    "host MySQL chosen by scripts/setup-host-db.sh; redis comes from dev-offline.sh in redis-only mode" \
    || die "secrets/local-env.properties is missing - re-run scripts/init-secrets.sh"
note "endpoint now: $(endpoint_state)"

if [ "${RESTORE:-0}" = "1" ]; then
    latest="$(ls -1t "$BACKUP_DIR"/seatflow-2*.sql.gz 2>/dev/null | head -1)"
    [ -n "$latest" ] || die "no backup found under $BACKUP_DIR"
    echo
    echo "RESTORE=1 will import $latest into $DB_NAME on $HOST:$PORT."
    echo "That dump contains DROP TABLE statements: every current table in $DB_NAME is replaced."
    printf 'Type YES to continue (anything else aborts): '
    read -r confirm
    [ "$confirm" = "YES" ] || { note "restore skipped"; exit 0; }
    (cd "$BACKUP_DIR" && sha256sum -c "$(basename "$latest").sha256" >/dev/null 2>&1 || note "warning: no matching checksum file")
    gzip -dc "$latest" | MYSQL_PWD="$ADMIN_PW" "$MYSQL_BIN" --no-defaults --protocol=TCP -h"$HOST" -P"$PORT" "$DB_NAME" \
        || die "restore failed"
    note "restored $(basename "$latest")"
    MYSQL_PWD="$NEW_PW" "$MYSQL_BIN" --no-defaults --protocol=TCP -h"$HOST" -P"$PORT" -u"$DB_NAME" "$DB_NAME" \
        -Nse "SELECT CONCAT('room=', (SELECT COUNT(*) FROM room), ' reservation=', (SELECT COUNT(*) FROM reservation), ' user=', (SELECT COUNT(*) FROM user))"
fi

echo
echo "setup-host-db: done."
echo "  database : $DB_NAME on $HOST:$PORT  (the instance Navicat shows)"
echo "  app user : $DB_NAME@localhost, password in secrets/mysql_password.txt"
echo "  ide      : secrets/local-env.properties now points at db=$HOST:$PORT redis=127.0.0.1:$REDIS_PORT"
echo "  next     : DEV_ONLY=redis bash scripts/dev-offline.sh up   # Redis is still required"
echo "             then press Run in IDEA; log in with admin + secrets/admin_password.txt"
echo "  note     : the Docker volume still uses the pre-rotation password; when the engine is back,"
echo "             run: bash scripts/up-demo.sh  (and re-point the endpoint if you want that stack again)"
