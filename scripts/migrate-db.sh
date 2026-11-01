#!/usr/bin/env bash
# Apply schema changes that post-date an existing MySQL volume.
#
# schema.sql is mounted at /docker-entrypoint-initdb.d and therefore only runs when the data
# directory is empty. A stack created before V2.4 keeps its old `user` table unless this runs.
# Every step is guarded by information_schema, so re-running is harmless.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECRETS="$ROOT/secrets"
CONTAINER="${CONTAINER:-seatflow-mysql}"
DB="${DB_NAME:-seatflow}"

if [ ! -f "$SECRETS/mysql_root_password.txt" ]; then
    echo "migrate: missing $SECRETS/mysql_root_password.txt" >&2
    exit 1
fi
MP="$(cat "$SECRETS/mysql_root_password.txt")"

mysql_sql() {
    docker exec -i -e MP="$MP" "$CONTAINER" \
        sh -c "mysql -uroot -p\"\$MP\" -Nse \"$1\"" 2>/dev/null </dev/null
}

mysql_batch() {
    # SQL arrives on stdin, which avoids shell quoting problems around identifiers. Stdin must
    # not be redirected here: the pipe is the payload.
    docker exec -i -e MP="$MP" "$CONTAINER" sh -c "mysql -uroot -p\"\$MP\" $DB"
}

state="$(docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo missing)"
if [ "$state" != "running" ]; then
    echo "migrate: $CONTAINER is $state; start MySQL first" >&2
    exit 1
fi

has_user_table="$(mysql_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB' AND table_name='user'")"
if [ "$has_user_table" != "1" ]; then
    echo "migrate: no user table yet (fresh volume applies schema.sql on first start); nothing to do"
    exit 0
fi

has_column="$(mysql_sql "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema='$DB' AND table_name='user' AND column_name='password_change_required'")"
if [ "$has_column" = "1" ]; then
    echo "migrate: schema already at V2.4"
    exit 0
fi

echo "migrate: adding user.password_change_required"
printf '%s\n' \
    "ALTER TABLE \`user\` ADD COLUMN \`password_change_required\` TINYINT NOT NULL DEFAULT 0 COMMENT '1=next login must change password' AFTER \`ban_until\`;" \
    "UPDATE \`user\` SET \`password_change_required\` = 1 WHERE \`role\` = 1;" \
    | mysql_batch
rc=$?
if [ $rc -ne 0 ]; then
    echo "migrate: ALTER failed (exit $rc)" >&2
    exit 1
fi

after="$(mysql_sql "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema='$DB' AND table_name='user' AND column_name='password_change_required'")"
if [ "$after" != "1" ]; then
    echo "migrate: column still missing after ALTER" >&2
    exit 1
fi
admins="$(mysql_sql "SELECT COUNT(*) FROM user WHERE role=1 AND password_change_required=1")"
echo "migrate: done (existing admins flagged for a password change: ${admins:-0})"
