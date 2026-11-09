#!/usr/bin/env bash
# Start isolated MySQL + Redis, run integration tests, then tear everything down.
# ASCII only on purpose: this script runs under Git Bash on a zh-CN Windows host.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MYSQL_BASE="${MYSQL_BASE:-D:/MySQL/MySQL Server 8.0}"
MYSQLD="${MYSQLD:-$MYSQL_BASE/bin/mysqld.exe}"
MYSQL="${MYSQL:-$MYSQL_BASE/bin/mysql.exe}"
MYSQLADMIN="${MYSQLADMIN:-$MYSQL_BASE/bin/mysqladmin.exe}"
REDIS_SERVER="${REDIS_SERVER:-D:/Redis/redis-server.exe}"
REDIS_CLI="${REDIS_CLI:-D:/Redis/redis-cli.exe}"
MYSQL_PORT="${TEST_MYSQL_PORT:-13309}"
REDIS_PORT="${TEST_REDIS_PORT:-16390}"
WORK_ROOT="${TEST_WORK_ROOT:-D:/_tools/seatflow-test}"
SCHEMA="$REPO_ROOT/src/main/resources/db/schema.sql"

case "$WORK_ROOT" in
    */seatflow-test) ;;
    *) echo "TEST_WORK_ROOT must end with /seatflow-test: $WORK_ROOT"; exit 1 ;;
esac

for binary in "$MYSQLD" "$MYSQL" "$MYSQLADMIN" "$REDIS_SERVER" "$REDIS_CLI"; do
    if [ ! -x "$binary" ]; then
        echo "Missing executable: $binary"
        exit 1
    fi
done

if [ ! -f "$SCHEMA" ]; then
    echo "Missing schema: $SCHEMA"
    exit 1
fi

# The near-start fixture needs a 30-minute slot that begins ~10 minutes from now and still ends
# before the room's 23:59 close, so between 23:20 and 23:59 Asia/Shanghai it cannot exist. Say so
# before two minutes of MySQL/Redis setup, because the failure otherwise arrives as nine
# `IllegalStateException: now=23:3x ...` lines that look like a product regression.
# Git Bash has no zoneinfo database: `TZ=Asia/Shanghai date` silently returns UTC (measured 1300
# while the host said 2100), which would fire this warning eight hours early. Shift UTC by hand.
NOW_HHMM="$(date -u -d '+8 hours' +%H%M 2>/dev/null || date +%H%M)"
if [ "$NOW_HHMM" -ge 2320 ] 2>/dev/null && [ "$NOW_HHMM" -le 2359 ] 2>/dev/null; then
    echo "WARNING: it is $NOW_HHMM in Asia/Shanghai - the near-start fixture cannot fit a 30-minute"
    echo "         slot before the 23:59 room close, so AdminFlowIT / NotificationFlowIT /"
    echo "         ReservationFlowIT / ReservationExpireIT / AdminOperationLogIT will refuse to run."
    echo "         Re-run before 23:20 or after 00:10. This is the clock, not the product."
fi

# The integration profile repackages target/seatflow-*.jar. A backend still running from that same
# jar keeps the file open, and Maven then dies with "Unable to rename ...jar to ...jar.original" -
# a message that points at the build rather than at the process. Probe the lock here, before any
# temporary instance is started, and name the real cause.
BUILD_JAR=""
for candidate in "$REPO_ROOT"/target/seatflow-*.jar; do
    case "$candidate" in
        (*'*'*) continue ;;
        (*.original) continue ;;
    esac
    [ -e "$candidate" ] && BUILD_JAR="$candidate" && break
done
if [ -n "$BUILD_JAR" ]; then
    if ! mv "$BUILD_JAR" "$BUILD_JAR.lockprobe" 2>/dev/null; then
        echo "Locked build artifact: $BUILD_JAR"
        echo "A running backend is holding it open - find it with:"
        echo "  Get-Process java | Select Id,StartTime   (look for: java -jar target/seatflow-...jar)"
        echo "Stop that process before running the JVM stages, or skip them with:"
        echo "  bash scripts/verify-release.sh --smoke-only"
        exit 1
    fi
    mv "$BUILD_JAR.lockprobe" "$BUILD_JAR"
fi

port_in_use() {
    netstat -ano 2>/dev/null | grep -Eq "[:.]$1[[:space:]].*LISTENING"
}

if port_in_use "$MYSQL_PORT" || port_in_use "$REDIS_PORT"; then
    echo "Waiting for temporary test ports to be released..."
    # A previous run's mysqld can take well over 15s to let go of the port; bailing early made
    # back-to-back verification runs fail for a reason unrelated to the code under test.
    for i in $(seq 1 60); do
        if ! port_in_use "$MYSQL_PORT" && ! port_in_use "$REDIS_PORT"; then
            break
        fi
        if [ "$i" = "60" ]; then
            echo "Ports are still in use; set TEST_MYSQL_PORT / TEST_REDIS_PORT to other ports"
            exit 1
        fi
        sleep 1
    done
fi

MYSQL_DATA="$WORK_ROOT/mysql-data"
REDIS_DATA="$WORK_ROOT/redis-data"
MYSQLD_LOG="$WORK_ROOT/mysqld.log"
REDIS_LOG="$WORK_ROOT/redis.log"
REDIS_CONF="$WORK_ROOT/redis.conf"
MYSQL_PID=""
REDIS_PID=""
MYSQL_STARTED=0
REDIS_STARTED=0

cleanup() {
    local exit_code=$?
    trap - EXIT INT TERM
    if [ "$REDIS_STARTED" = "1" ]; then
        "$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" shutdown nosave >/dev/null 2>&1 || true
    fi
    if [ "$MYSQL_STARTED" = "1" ]; then
        "$MYSQLADMIN" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot shutdown >/dev/null 2>&1 || true
    fi
    sleep 2
    [ -n "$MYSQL_PID" ] && kill "$MYSQL_PID" 2>/dev/null || true
    [ -n "$REDIS_PID" ] && kill "$REDIS_PID" 2>/dev/null || true
    wait "$MYSQL_PID" 2>/dev/null || true
    wait "$REDIS_PID" 2>/dev/null || true
    rm -rf "$WORK_ROOT" 2>/dev/null || true
    exit "$exit_code"
}
trap cleanup EXIT INT TERM

rm -rf "$WORK_ROOT"
mkdir -p "$MYSQL_DATA" "$REDIS_DATA"

echo "Initializing isolated MySQL data directory..."
if ! timeout 120s "$MYSQLD" --no-defaults --initialize-insecure \
        --basedir="$MYSQL_BASE" --datadir="$MYSQL_DATA" \
        --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci \
        > "$WORK_ROOT/mysql-init.log" 2>&1; then
    echo "MySQL initialization failed:"
    tail -30 "$WORK_ROOT/mysql-init.log"
    exit 1
fi

echo "Starting MySQL on 127.0.0.1:$MYSQL_PORT..."
"$MYSQLD" --no-defaults --basedir="$MYSQL_BASE" --datadir="$MYSQL_DATA" \
    --port="$MYSQL_PORT" --bind-address=127.0.0.1 --mysqlx=OFF --skip-log-bin \
    --default-time-zone=+08:00 --innodb-buffer-pool-size=128M --max-connections=50 \
    --log-error="$MYSQLD_LOG" --pid-file="$WORK_ROOT/mysqld.pid" \
    > "$WORK_ROOT/mysql.out" 2>&1 &
MYSQL_PID=$!
MYSQL_STARTED=1

MYSQL_READY=0
for i in $(seq 1 60); do
    if "$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot -Nse "SELECT 1" 2>/dev/null | grep -qx "1"; then
        MYSQL_READY=1
        echo "MySQL ready after ${i}s"
        break
    fi
    sleep 1
done
if [ "$MYSQL_READY" != "1" ]; then
    echo "MySQL did not become ready; log:"
    tail -30 "$MYSQLD_LOG" 2>/dev/null || tail -30 "$WORK_ROOT/mysql.out" 2>/dev/null || true
    exit 1
fi

echo "Applying schema..."
"$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --default-character-set=utf8mb4 < "$SCHEMA"

printf 'port %s\nbind 127.0.0.1\nappendonly no\nsave ""\ndir "%s"\n' \
    "$REDIS_PORT" "$REDIS_DATA" > "$REDIS_CONF"
echo "Starting Redis on 127.0.0.1:$REDIS_PORT..."
"$REDIS_SERVER" "$REDIS_CONF" > "$REDIS_LOG" 2>&1 &
REDIS_PID=$!
REDIS_STARTED=1

REDIS_READY=0
for i in $(seq 1 30); do
    if [ "$("$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" ping 2>/dev/null)" = "PONG" ]; then
        REDIS_READY=1
        echo "Redis ready after ${i}s"
        break
    fi
    sleep 1
done
if [ "$REDIS_READY" != "1" ]; then
    echo "Redis did not become ready; log:"
    tail -30 "$REDIS_LOG" 2>/dev/null || true
    exit 1
fi

export TEST_DB_URL="jdbc:mysql://127.0.0.1:${MYSQL_PORT}/seatflow?useUnicode=true&characterEncoding=UTF-8&serverTimezone=Asia/Shanghai&useSSL=false&allowPublicKeyRetrieval=true"
export TEST_DB_USERNAME=root
export TEST_DB_PASSWORD=
export TEST_REDIS_HOST=127.0.0.1
export TEST_REDIS_PORT="$REDIS_PORT"
export TEST_REDIS_PASSWORD=
export TEST_ADMIN_STUDENT_NO="${TEST_ADMIN_STUDENT_NO:-admin}"
export TEST_ADMIN_PASSWORD="${TEST_ADMIN_PASSWORD:-Admin@123456}"
export TEST_JWT_SECRET="integration-test-secret-change-me-0123456789abcdef"

echo "Running integration tests..."
# shellcheck source=scripts/lib-test-counts.sh
. "$REPO_ROOT/scripts/lib-test-counts.sh"
tc_marker
set +e
mvn -B -ntp -Pintegration verify
MVN_EXIT=$?
set -e

# Printed, not typed into the docs: the "N integration tests" figure in README drifted twice because
# nothing ever derived it from the build.
IT_COUNT="$(tc_count "$REPO_ROOT/target/failsafe-reports")"
echo "Integration test exit code: $MVN_EXIT ($IT_COUNT integration tests executed)"

# Credential/port-exposure gate: cheap, and catches config regressions the ITs cannot see.
bash "$REPO_ROOT/scripts/check-secrets.sh" || MVN_EXIT=1

exit "$MVN_EXIT"
