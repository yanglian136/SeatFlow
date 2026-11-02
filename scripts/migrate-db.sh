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
ADDED=""

if [ ! -f "$SECRETS/mysql_root_password.txt" ]; then
    echo "migrate: missing $SECRETS/mysql_root_password.txt" >&2
    exit 1
fi
MP="$(cat "$SECRETS/mysql_root_password.txt")"

mysql_sql() {
    docker exec -i -e MP="$MP" "$CONTAINER" \
        sh -c "mysql -uroot -p\"\$MP\" $DB -Nse \"$1\"" 2>/dev/null </dev/null
}

mysql_batch() {
    # SQL arrives on stdin, which avoids shell quoting problems around identifiers. Stdin must
    # not be redirected here: the pipe is the payload.
    docker exec -i -e MP="$MP" "$CONTAINER" sh -c "mysql -uroot -p\"\$MP\" $DB"
}

has_column() {
    [ "$(mysql_sql "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema='$DB' AND table_name='$1' AND column_name='$2'")" = "1" ]
}

add_column() {
    # add_column <table> <column> <column ddl>
    local table="$1" column="$2" ddl="$3"
    if has_column "$table" "$column"; then
        echo "migrate: $table.$column already present"
        return 0
    fi
    echo "migrate: adding $table.$column"
    if ! printf '%s\n' "ALTER TABLE \`$table\` ADD COLUMN $ddl;" | mysql_batch; then
        echo "migrate: ALTER on $table.$column failed" >&2
        return 1
    fi
    if ! has_column "$table" "$column"; then
        echo "migrate: $table.$column still missing after ALTER" >&2
        return 1
    fi
    ADDED="$ADDED $table.$column"
}

flag_existing_admins() {
    local flagged_count admins attempt
    # The first live run read back 0 for the flag seconds after an UPDATE that the smoke then
    # observed as 1. Rather than trust one read, verify and replay the UPDATE once; if it still
    # disagrees, fail loudly instead of printing an informational count.
    for attempt in 1 2; do
        flagged_count="$(mysql_sql "SELECT COUNT(*) FROM user WHERE role=1 AND password_change_required=1")"
        [ "${flagged_count:-0}" != "0" ] && break
        printf '%s\n' "UPDATE \`user\` SET \`password_change_required\` = 1 WHERE \`role\` = 1;" | mysql_batch
    done
    admins="$(mysql_sql "SELECT COUNT(*) FROM user WHERE role=1")"
    if [ "${flagged_count:-0}" != "${admins:-0}" ]; then
        echo "migrate: expected every admin (found ${admins:-?}) to be flagged, got ${flagged_count:-?}" >&2
        return 1
    fi
    echo "migrate: ${flagged_count} admin(s) flagged for a password change"
    return 0
}

state="$(docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo missing)"
if [ "$state" != "running" ]; then
    echo "migrate: $CONTAINER is $state; start MySQL first" >&2
    exit 1
fi

if [ "$(mysql_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB' AND table_name='user'")" != "1" ]; then
    echo "migrate: no user table yet (fresh volume applies schema.sql on first start); nothing to do"
    exit 0
fi

add_column user password_change_required \
    "\`password_change_required\` TINYINT NOT NULL DEFAULT 0 COMMENT '1=next login must change password' AFTER \`ban_until\`" || exit 1
add_column user token_version \
    "\`token_version\` INT NOT NULL DEFAULT 0 COMMENT 'bumped on password change; older tokens are rejected' AFTER \`password_change_required\`" || exit 1

if [ -z "$ADDED" ]; then
    echo "migrate: schema already current"
    exit 0
fi

# Only when the flag column was just added: existing seed admins have never been forced to change,
# so the upgrade marks them once. Re-running must not nag an admin who already rotated.
if printf '%s' "$ADDED" | grep -q "password_change_required"; then
    flag_existing_admins || exit 1
fi

echo "migrate: done (added:$ADDED)"
