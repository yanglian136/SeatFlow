#!/usr/bin/env bash
# Run MySQL and Redis for this project on the host, so an IDE launch needs neither Docker nor any
# run-configuration edits.
#
# Why this exists: SeatFlowApplication needs three things an IDE does not have - credentials, a MySQL
# and a Redis. The container path supplies all three, but when Docker Desktop is wedged the IDE button
# dies with "seatflow.jwt.secret must be at least 32 bytes", which reads like a code problem and is
# really a missing-supply problem. Credentials now arrive through secrets/local-env.properties (see
# scripts/init-secrets.sh), and this script supplies the two servers on its own ports, 13399 and
# 16399 - deliberately NOT the 13308/16380 that docker-compose.dev.yml publishes, because a second
# instance on the same port and the same database name is how "my data disappeared" happened once.
#
# Nothing here touches a server you did not start: it uses its own data directory under
# D:/_tools/seatflow-dev, binds 127.0.0.1 only, and refuses to run if its own ports are already
# listening without a matching pid file. Port 3306 is never referenced.
#
# Usage:
#   bash scripts/dev-offline.sh up        # start both, import schema.sql, create the app user
#   bash scripts/dev-offline.sh status
#   bash scripts/dev-offline.sh down      # stop only what our pid files point at
#   RESET=1 bash scripts/dev-offline.sh up
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

SECRETS="$ROOT/secrets"
MYSQL_BASE="${MYSQL_BASE:-D:/MySQL/MySQL Server 8.0}"
MYSQLD="${MYSQLD:-$MYSQL_BASE/bin/mysqld.exe}"
MYSQL="${MYSQL:-$MYSQL_BASE/bin/mysql.exe}"
MYSQLADMIN="${MYSQLADMIN:-$MYSQL_BASE/bin/mysqladmin.exe}"
REDIS_SERVER="${REDIS_SERVER:-D:/Redis/redis-server.exe}"
REDIS_CLI="${REDIS_CLI:-D:/Redis/redis-cli.exe}"
# 13399/16399, not the stack's own 13308/16380: those two belong to docker-compose.dev.yml, so
# taking them would mean an IDE run silently talks to a different database than the Docker volume
# it normally gets - which is exactly how a "where did my users go" investigation started once.
MYSQL_PORT="${DEV_MYSQL_PORT:-13399}"
REDIS_PORT="${DEV_REDIS_PORT:-16399}"
WORK="${DEV_WORK_ROOT:-D:/_tools/seatflow-dev}"
SCHEMA="src/main/resources/db/schema.sql"
APP_YML="src/main/resources/application.yml"
DB_NAME="seatflow"
DB_APP_USER="seatflow"
# status answers in three states; these two carry what it found so the exit code can be decided once.
EP_UNREACHABLE=0
DB_VERDICT=""

ACTION="${1:-status}"

case "$WORK" in
    */seatflow-dev) ;;
    *) echo "dev-offline: DEV_WORK_ROOT must end with /seatflow-dev, got $WORK" >&2; exit 1 ;;
esac

MYSQL_DATA="$WORK/mysql-data"
REDIS_DATA="$WORK/redis-data"
MYSQL_PID_FILE="$WORK/mysqld.pid"
REDIS_PID_FILE="$WORK/redis.pid"
MYSQL_LOG="$WORK/mysqld.log"
REDIS_LOG="$WORK/redis.log"
REDIS_CONF="$WORK/redis.conf"

die() { echo "dev-offline: $1" >&2; exit 1; }
note() { echo "dev-offline: $1"; }

# The IDE reads its endpoint through the shared managed block (scripts/lib-local-endpoints.sh), so
# "which database am I on" is decided by the script that started the servers rather than by
# whoever happens to hold a port today.
LOCAL_ENV="$SECRETS/local-env.properties"
. "$ROOT/scripts/lib-local-endpoints.sh"
# shellcheck source=scripts/lib-db-probe.sh
. "$ROOT/scripts/lib-db-probe.sh"

mark_ports() {
    [ -f "$LOCAL_ENV" ] || die "missing $LOCAL_ENV - run: bash scripts/init-secrets.sh"
    endpoint_apply "127.0.0.1" "$MYSQL_PORT" "127.0.0.1" "$REDIS_PORT" \
        "offline dev servers started by scripts/dev-offline.sh" \
        || die "could not write the endpoint block into $LOCAL_ENV"
    note "IDE endpoint recorded: DB_PORT=$MYSQL_PORT REDIS_PORT=$REDIS_PORT (in secrets/local-env.properties)"
}

clear_ports() {
    endpoint_clear
    note "endpoint block removed; run scripts/setup-host-db.sh or start the Docker dev stack to choose the next target"
}

listening() {
    netstat -ano 2>/dev/null | grep -Eq "[:.]$1[[:space:]].*LISTENING"
}

tcp_reachable() {
    # tcp_reachable <host> <port> -> 0 when a socket actually opens. Deliberately not netstat: on this
    # Git Bash netstat has repeatedly left out listeners that answer perfectly well (16399 among
    # them), and the question an IDE run asks is "can I connect", not "did a snapshot list the port".
    (exec 3<>"/dev/tcp/$1/$2") 2>/dev/null
}

yml_default() {
    # yml_default <ENV KEY> -> the fallback inside application.yml's "${KEY:fallback}" placeholder,
    # read out of the file so this check can never drift away from the value it is talking about.
    # One awk rule, not two: `i = index(...)` on its own line is a pattern with no action, so awk
    # applies its default print and the yaml line itself lands on stdout ahead of the value.
    [ -f "$APP_YML" ] || return 0
    awk -v k="$1" '{
        i = index($0, "${" k ":")
        if (i) { s = substr($0, i + length(k) + 3); sub(/\}.*/, "", s); print s; exit }
    }' "$APP_YML"
}

endpoint_redis_target() {
    # Prints "<host> <port> <where that came from>" for the Redis the application will really dial:
    # the managed block when it exists, application.yml's own default when it does not. status used
    # to print only this script's port, which hid the actual outage - the block pointed the IDE at
    # 16399, that server was down, the app logged a bare "Unable to connect to Redis", and the two
    # facts never met in one sentence.
    local host port
    host="$(endpoint_value REDIS_HOST)"
    port="$(endpoint_value REDIS_PORT)"
    if [ -n "$port" ]; then
        printf '%s %s endpoint block\n' "$host" "$port"
        return 0
    fi
    host="$(yml_default REDIS_HOST)"
    port="$(yml_default REDIS_PORT)"
    printf '%s %s application.yml default\n' "${host:-localhost}" "${port:-none}"
}

require_binaries() {
    for b in "$MYSQLD" "$MYSQL" "$MYSQLADMIN" "$REDIS_SERVER" "$REDIS_CLI"; do
        [ -x "$b" ] || die "missing executable: $b (override with MYSQL_BASE / REDIS_SERVER)"
    done
    [ -f "$SCHEMA" ] || die "missing $SCHEMA"
}

require_secrets() {
    for f in mysql_password.txt redis_password.txt; do
        [ -f "$SECRETS/$f" ] || die "missing secrets/$f - run: bash scripts/init-secrets.sh"
    done
}

mysql_root_sql() {
    # SQL arrives on stdin so no credential or statement ever lands on a command line.
    printf '%s\n' "$1" | "$MYSQL" --no-defaults --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot 2>&1
}

mysql_ready() {
    [ "$("$MYSQL" --no-defaults --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot -Nse "SELECT 1" 2>/dev/null)" = "1" ]
}

redis_cli_authed() {
    # redis_cli_authed <command...> - runs AUTH first, then the command, over stdin.
    # The host Redis is 3.2.100: it has neither --no-auth-warning (4.0+) nor REDISCLI_AUTH (4.0+),
    # and `-a <password>` would put the password in the command line. Piping commands in keeps the
    # secret off argv and works on every redis-cli since 3.x.
    local pw
    pw="$(cat "$SECRETS/redis_password.txt")"
    printf 'AUTH %s\r\n%s\r\n' "$pw" "$*" | "$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" 2>/dev/null | tr -d '\r'
}

redis_ready() {
    [ "$(redis_cli_authed PING | tail -1)" = "PONG" ]
}

redis_endpoint_report() {
    # One line that answers the question the app log cannot: is the endpoint the IDE dials actually
    # there, and which command puts it back. Without it "Unable to connect to Redis" and "the offline
    # server is stopped" stay two facts that nobody meets.
    local host port origin
    read -r host port origin <<<"$(endpoint_redis_target)"
    case "$origin" in
        "endpoint block") origin="from the endpoint block" ;;
        *) origin="application.yml's default, the block is absent" ;;
    esac
    if tcp_reachable "$host" "$port"; then
        printf '%s:%s reachable (%s)\n' "$host" "$port" "$origin"
        return 0
    fi
    EP_UNREACHABLE=1
    printf '%s:%s DOWN (%s) - the app will log "Unable to connect to Redis"\n' "$host" "$port" "$origin"
    printf '                recover with: DEV_ONLY=redis bash scripts/dev-offline.sh up\n'
    return 0
}

host_db_probe() {
    # Tell "not running" apart from "running but still in InnoDB crash recovery" - see
    # scripts/lib-db-probe.sh for why that distinction matters before anyone reaches for the kill.
    local file="$SECRETS/local-env.properties" host port verdict
    [ -f "$file" ] || { echo "unknown (no secrets/local-env.properties)"; return; }
    host="$(endpoint_value DB_HOST)"
    port="$(endpoint_value DB_PORT)"
    [ -n "$host" ] && [ -n "$port" ] || { echo 'unknown (DB_HOST/DB_PORT not recorded)'; return; }
    if [ "$port" = "$MYSQL_PORT" ]; then
        echo 'same server as above'
        return
    fi
    printf '%s:%s -> ' "$host" "$port"
    verdict="$(db_probe_endpoint "$file" "$host" "$port" "$DB_APP_USER" "$DB_NAME")"
    DB_VERDICT="$verdict"
    case "$verdict" in
        answering) echo 'answering as the app user' ;;
        recovering) echo 'LISTENING but not answering - probably still in crash recovery; wait, do NOT kill mysqld' ;;
        silent) echo 'not listening (start the Windows service or run scripts/setup-host-db.sh)' ;;
        *) echo 'unknown (no mysql client at MYSQL_BIN)' ;;
    esac
}

start_mysql() {
    if mysql_ready; then
        note "MySQL already answering on 127.0.0.1:$MYSQL_PORT"
        return 0
    fi
    if listening "$MYSQL_PORT"; then
        die "port $MYSQL_PORT is listening but does not answer as our instance - refusing to take over a server we did not start"
    fi

    if [ ! -d "$MYSQL_DATA/mysql" ]; then
        note "initializing a private data directory at $MYSQL_DATA"
        mkdir -p "$MYSQL_DATA" || die "cannot create $MYSQL_DATA"
        timeout 180 "$MYSQLD" --no-defaults --initialize-insecure --basedir="$MYSQL_BASE" \
            --datadir="$MYSQL_DATA" --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci \
            > "$WORK/mysql-init.log" 2>&1 || { tail -20 "$WORK/mysql-init.log"; die "initialization failed"; }
    fi

    note "starting mysqld on 127.0.0.1:$MYSQL_PORT"
    "$MYSQLD" --no-defaults --basedir="$MYSQL_BASE" --datadir="$MYSQL_DATA" --port="$MYSQL_PORT" \
        --bind-address=127.0.0.1 --mysqlx=OFF --skip-log-bin --default-time-zone=+08:00 \
        --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci \
        --innodb-buffer-pool-size=256M --max-connections=80 \
        --log-error="$MYSQL_LOG" --pid-file="$MYSQL_PID_FILE" > "$WORK/mysql.out" 2>&1 &
    for i in $(seq 1 60); do
        mysql_ready && { note "MySQL ready after ${i}s"; return 0; }
        sleep 1
    done
    tail -20 "$MYSQL_LOG" 2>/dev/null || true
    die "mysqld did not become ready on $MYSQL_PORT"
}

load_schema() {
    note "importing schema.sql (CREATE ... IF NOT EXISTS, safe to repeat)"
    "$MYSQL" --no-defaults --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot < "$SCHEMA" > /dev/null \
        || { note "schema import reported an error; showing it"; "$MYSQL" --no-defaults --protocol=TCP \
                -h127.0.0.1 -P"$MYSQL_PORT" -uroot < "$SCHEMA" 2>&1 | head -5; return 1; }

    local pw
    pw="$(cat "$SECRETS/mysql_password.txt")"
    # CREATE USER IF NOT EXISTS alone leaves a stale password behind: rotating
    # secrets/mysql_password.txt would then break every later run with a confusing Access denied,
    # which is exactly what happened once. Re-assert the password every time; it is idempotent.
    mysql_root_sql "CREATE USER IF NOT EXISTS '$DB_APP_USER'@'%' IDENTIFIED BY '$pw';
ALTER USER '$DB_APP_USER'@'%' IDENTIFIED BY '$pw';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_APP_USER'@'%';
FLUSH PRIVILEGES;" | grep -qi error && { die "could not create/refresh the '$DB_APP_USER' account"; }

    # Prove the app's own credentials work rather than assuming root's do. MYSQL_PWD keeps the
    # password off the command line, same reason the container scripts read secrets in-container.
    if ! MYSQL_PWD="$pw" "$MYSQL" --no-defaults --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" \
            -u"$DB_APP_USER" "$DB_NAME" -Nse \
            "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$DB_NAME'" \
            | grep -Eq '^[0-9]+$'; then
        die "the app account cannot connect to '$DB_NAME'; the IDE would fail on its first query"
    fi
    note "app account '$DB_APP_USER' can reach database '$DB_NAME'"
}

start_redis() {
    if redis_ready; then
        note "Redis already answering on 127.0.0.1:$REDIS_PORT"
        return 0
    fi
    if listening "$REDIS_PORT"; then
        die "port $REDIS_PORT is listening but is not ours - refusing to take over"
    fi
    mkdir -p "$REDIS_DATA" || die "cannot create $REDIS_DATA"
    # Password lives in the config file, never on the command line.
    {
        printf 'port %s\n' "$REDIS_PORT"
        printf 'bind 127.0.0.1\n'
        printf 'dir %s\n' "$REDIS_DATA"
        printf 'daemonize no\n'
        printf 'appendonly yes\n'
        printf 'appendfsync everysec\n'
        printf 'requirepass %s\n' "$(cat "$SECRETS/redis_password.txt")"
    } > "$REDIS_CONF" || die "cannot write $REDIS_CONF"
    chmod 600 "$REDIS_CONF" 2>/dev/null || true

    note "starting redis on 127.0.0.1:$REDIS_PORT"
    "$REDIS_SERVER" "$REDIS_CONF" > "$REDIS_LOG" 2>&1 &
    echo $! > "$WORK/redis.bashpid"
    for i in $(seq 1 30); do
        redis_ready && { note "Redis ready after ${i}s"; return 0; }
        sleep 1
    done
    tail -20 "$REDIS_LOG" 2>/dev/null || true
    die "redis did not become ready on $REDIS_PORT"
}

stop_one() {
    local label="$1" port="$2"
    case "$label" in
        mysql)
            if mysql_ready; then
                "$MYSQLADMIN" --no-defaults --protocol=TCP -h127.0.0.1 -P"$port" -uroot shutdown >/dev/null 2>&1 \
                    && note "MySQL on $port stopped" || note "MySQL shutdown failed"
            else
                note "MySQL on $port is not ours (not answering), leaving it alone"
            fi ;;
        redis)
            if redis_ready; then
                redis_cli_authed "SHUTDOWN NOSAVE" >/dev/null
                note "Redis on $port stopped"
            else
                note "Redis on $port is not ours (not answering our auth), leaving it alone"
            fi ;;
    esac
}

case "$ACTION" in
    up)
        require_binaries
        require_secrets
        mkdir -p "$WORK" || die "cannot create $WORK"
        if [ "$MYSQL_PORT" = "13308" ] || [ "$REDIS_PORT" = "16380" ]; then
            note "warning: you aimed the offline servers at the Docker dev stack's own ports; a run would then be indistinguishable from the volume-backed stack, which is how 'where are my users' happens"
        fi
        if [ "${RESET:-0}" = "1" ]; then
            stop_one mysql "$MYSQL_PORT"
            stop_one redis "$REDIS_PORT"
            sleep 2
            note "RESET=1: deleting the private data directory"
            rm -rf "$MYSQL_DATA" "$REDIS_DATA"
        fi
        if [ "${DEV_ONLY:-}" = "redis" ]; then
            # setup-host-db.sh points the app at the developer's own MySQL on 3306; Redis is still
            # needed (captcha, rate limits, remaining cache) and has no host service on this machine.
            start_redis
            endpoint_apply "127.0.0.1" "${DEV_KEEP_DB_PORT:-3306}" "127.0.0.1" "$REDIS_PORT" \
                "redis-only mode of scripts/dev-offline.sh; MySQL stays at the value setup-host-db.sh chose" \
                || die "could not record the endpoint; run scripts/init-secrets.sh first"
            note "redis-only: MySQL untouched, IDE endpoint now redis=127.0.0.1:$REDIS_PORT"
            exit 0
        fi
        start_mysql
        load_schema
        start_redis
        mark_ports
        cat <<EOF

dev-offline: ready. Nothing else to configure for the IDE:
  - secrets/local-env.properties now pins DB_PORT=$MYSQL_PORT / REDIS_PORT=$REDIS_PORT, so an IDE
    run follows these servers instead of guessing which instance holds the shared port
  - the Docker dev stack keeps 13308/16380 free for itself; 'bash scripts/dev-offline.sh down'
    stops these servers and removes that endpoint block, handing control back
  - press Run on SeatFlowApplication; admin is 'admin' + secrets/admin_password.txt
  - the API listens on http://127.0.0.1:8080 (free it yourself before running, or tell me)
EOF
        ;;
    down)
        require_secrets
        stop_one redis "$REDIS_PORT"
        stop_one mysql "$MYSQL_PORT"
        clear_ports
        ;;
    status)
        printf 'mysql 127.0.0.1:%s -> ' "$MYSQL_PORT"
        mysql_ready && echo "up (ours)" || { listening "$MYSQL_PORT" && echo "listening but not ours" || echo "down"; }
        printf 'redis 127.0.0.1:%s -> ' "$REDIS_PORT"
        if [ -f "$SECRETS/redis_password.txt" ]; then
            redis_ready && echo "up (ours)" || { listening "$REDIS_PORT" && echo "listening but not ours" || echo "down"; }
        else
            echo "unknown (no secrets/redis_password.txt)"
        fi
        printf 'datadir %s -> ' "$MYSQL_DATA"
        [ -d "$MYSQL_DATA/mysql" ] && echo "present" || echo "absent (a RESET=1 up would create it)"
        printf 'IDE endpoint -> %s\n' "$(endpoint_state)"
        printf 'IDE redis    -> '; redis_endpoint_report
        printf 'host database -> '; host_db_probe
        # Three-way exit, the same verdicts verify-release.sh gates on (lib-db-probe.sh): a port held
        # by a database in crash recovery is not a stopped database, and reading it as one is how
        # someone kills a recoverable mysqld. So it gets its own code and its own words.
        case "${DB_VERDICT:-}" in
            recovering)
                {
                    echo "dev-offline: the endpoint's MySQL holds the port but answers no query (exit 2)." >&2
                    echo "           Most likely InnoDB is still recovering: wait, and re-run status until" >&2
                    echo "           it reads 'answering as the app user'. Do NOT kill mysqld to 'clear' it." >&2
                } >&2
                exit 2
                ;;
        esac
        [ "${EP_UNREACHABLE:-0}" -eq 0 ] || exit 1
        ;;
    *)
        die "unknown action '$ACTION' (use up | down | status)"
        ;;
esac
