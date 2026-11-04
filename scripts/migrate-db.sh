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

# Where to migrate. docker (default) talks to the compose volume through docker exec; host talks
# to a MySQL already running on this machine - which is the case that mattered: the developer's
# real seatflow schema lives on 127.0.0.1:3306 and is what Navicat and the IDE both show.
# In host mode the admin password must already be in MYSQL_PWD (set by scripts/setup-host-db.sh
# after an interactive prompt); it is never taken from argv and never written to a log.
DB_TARGET="${DB_TARGET:-docker}"
MYSQL_BIN="${MYSQL_BIN:-D:/MySQL/MySQL Server 8.0/bin/mysql.exe}"
DB_HOST_TARGET="${DB_HOST:-127.0.0.1}"
DB_PORT_TARGET="${DB_PORT:-3306}"

if [ "$DB_TARGET" = "host" ]; then
    if [ ! -x "$MYSQL_BIN" ]; then
        echo "migrate: host target needs the mysql client, set MYSQL_BIN (tried $MYSQL_BIN)" >&2
        exit 1
    fi
    if [ -z "${MYSQL_PWD:-}" ]; then
        echo "migrate: host target needs MYSQL_PWD exported by the caller (run scripts/setup-host-db.sh)" >&2
        exit 1
    fi
    mysql_sql() {
        "$MYSQL_BIN" --no-defaults --protocol=TCP -h"$DB_HOST_TARGET" -P"$DB_PORT_TARGET" "$DB" -Nse "$1" 2>/dev/null
    }
    mysql_batch() {
        "$MYSQL_BIN" --no-defaults --protocol=TCP -h"$DB_HOST_TARGET" -P"$DB_PORT_TARGET" "$DB"
    }
else
    if [ ! -f "$SECRETS/mysql_root_password.txt" ]; then
        echo "migrate: missing $SECRETS/mysql_root_password.txt" >&2
        exit 1
    fi

    # The password is read inside the container from the mounted secret. Passing it as
    # `docker exec -e MP="$(cat file)"` puts the literal into the host docker process' argv, where
    # any local process can read it; reading the secret also means we use the one the server was
    # initialised with, not a local file that may have drifted from an older volume.
    mysql_sql() {
        docker exec -i "$CONTAINER" \
            sh -c "mysql -uroot -p\"\$(cat /run/secrets/mysql_root_password)\" $DB -Nse \"$1\"" 2>/dev/null </dev/null
    }

    mysql_batch() {
        # SQL arrives on stdin, which avoids shell quoting problems around identifiers. Stdin must
        # not be redirected here: the pipe is the payload.
        docker exec -i "$CONTAINER" \
            sh -c "mysql -uroot -p\"\$(cat /run/secrets/mysql_root_password)\" $DB"
    }
fi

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

widen_notification_type_check() {
    # V2.4 created this constraint as CHECK (type IN (1)). The waitlist-promotion message needs
    # type 2, and schema.sql only runs on an empty data directory, so an existing volume keeps the
    # old clause and the insert would fail with a check-constraint error.
    local clause
    clause="$(mysql_sql "SELECT CHECK_CLAUSE FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB' AND CONSTRAINT_NAME='chk_notification_type'")"
    if [ -z "$clause" ]; then
        echo "migrate: no chk_notification_type found; nothing to widen"
        return 0
    fi
    # The stored clause is `type` in (1) or `type` in (1,2), so the digit 2 is the whole test.
    case "$clause" in
        *2*) echo "migrate: notification type check already allows 2"; return 0 ;;
    esac
    echo "migrate: widening chk_notification_type (was $clause)"
    if ! printf '%s\n' \
        "ALTER TABLE \`notification\` DROP CONSTRAINT \`chk_notification_type\`;" \
        "ALTER TABLE \`notification\` ADD CONSTRAINT \`chk_notification_type\` CHECK (\`type\` IN (1, 2));" \
        | mysql_batch; then
        echo "migrate: ALTER on chk_notification_type failed" >&2
        return 1
    fi
    clause="$(mysql_sql "SELECT CHECK_CLAUSE FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB' AND CONSTRAINT_NAME='chk_notification_type'")"
    case "$clause" in
        *2*) echo "migrate: chk_notification_type widened to $clause" ;;
        *) echo "migrate: type check still rejects 2 after ALTER (got: $clause)" >&2; return 1 ;;
    esac
    return 0
}

if [ "$DB_TARGET" = "docker" ]; then
    state="$(docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo missing)"
    if [ "$state" != "running" ]; then
        echo "migrate: $CONTAINER is $state; start MySQL first" >&2
        exit 1
    fi
else
    if [ "$(mysql_sql "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$DB'")" != "1" ]; then
        echo "migrate: database '$DB' does not exist on $DB_HOST_TARGET:$DB_PORT_TARGET" >&2
        echo "migrate: create it first (scripts/setup-host-db.sh applies schema.sql)" >&2
        exit 1
    fi
fi

if [ "$(mysql_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB' AND table_name='user'")" != "1" ]; then
    echo "migrate: no user table yet (a fresh database gets schema.sql on first start); nothing to do"
    exit 0
fi

add_column user password_change_required \
    "\`password_change_required\` TINYINT NOT NULL DEFAULT 0 COMMENT '1=next login must change password' AFTER \`ban_until\`" || exit 1
add_column user token_version \
    "\`token_version\` INT NOT NULL DEFAULT 0 COMMENT 'bumped on password change; older tokens are rejected' AFTER \`password_change_required\`" || exit 1

widen_notification_type_check || exit 1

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
