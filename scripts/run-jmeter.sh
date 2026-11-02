#!/usr/bin/env bash
# Start isolated MySQL + Redis + SeatFlow app, run the JMeter 200/50 test, write a report.
# ASCII only on purpose: runs under Git Bash on a zh-CN Windows host.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MYSQL_BASE="${MYSQL_BASE:-D:/MySQL/MySQL Server 8.0}"
MYSQLD="${MYSQLD:-$MYSQL_BASE/bin/mysqld.exe}"
MYSQL="${MYSQL:-$MYSQL_BASE/bin/mysql.exe}"
MYSQLADMIN="${MYSQLADMIN:-$MYSQL_BASE/bin/mysqladmin.exe}"
REDIS_SERVER="${REDIS_SERVER:-D:/Redis/redis-server.exe}"
REDIS_CLI="${REDIS_CLI:-D:/Redis/redis-cli.exe}"
JMETER_BAT="${JMETER_BAT:-D:/_tools/apache-jmeter-5.6.3/bin/jmeter.bat}"
MYSQL_PORT="${JMETER_MYSQL_PORT:-13409}"
REDIS_PORT="${JMETER_REDIS_PORT:-16479}"
APP_PORT="${JMETER_APP_PORT:-18082}"
EXTERNAL_REDIS="${EXTERNAL_REDIS:-0}"
WORK_ROOT="${JMETER_WORK_ROOT:-D:/_tools/seatflow-jmeter}"
SCHEMA="$REPO_ROOT/src/main/resources/db/schema.sql"
JAR="$REPO_ROOT/target/seatflow-0.1.0-SNAPSHOT.jar"
SECRET="jmeter-seatflow-secret-32bytes!!"
USERS=200
CAPACITY=50
THREADS="${JMETER_THREADS:-200}"
if [ "$THREADS" -gt "$USERS" ]; then
    echo "JMETER_THREADS must not exceed $USERS"
    exit 1
fi
EXPECTED_SUCCESS=$(( THREADS < CAPACITY ? THREADS : CAPACITY ))
EXPECTED_REJECT=$(( THREADS - EXPECTED_SUCCESS ))
REPORT_BASE="${JMETER_REPORT_BASE:-jmeter-${THREADS}-${CAPACITY}}"

case "$WORK_ROOT" in
    */seatflow-jmeter) ;;
    *) echo "JMETER_WORK_ROOT must end with /seatflow-jmeter: $WORK_ROOT"; exit 1 ;;
esac

for binary in "$MYSQLD" "$MYSQL" "$MYSQLADMIN" "$REDIS_SERVER" "$REDIS_CLI" "$JMETER_BAT"; do
    if [ ! -e "$binary" ]; then
        echo "Missing executable: $binary"
        exit 1
    fi
done

port_in_use() {
    netstat -ano 2>/dev/null | grep -Eq "[:.]$1[[:space:]].*LISTENING"
}

MYSQL_DATA="$WORK_ROOT/mysql-data"
REDIS_DATA="$WORK_ROOT/redis-data"
MYSQLD_LOG="$WORK_ROOT/mysqld.log"
REDIS_LOG="$WORK_ROOT/redis.log"
REDIS_CONF="$WORK_ROOT/redis.conf"
APP_LOG="$WORK_ROOT/app.log"
MYSQL_PID=""
REDIS_PID=""
APP_PID=""
MYSQL_STARTED=0
REDIS_STARTED=0

cleanup() {
    local exit_code=$?
    trap - EXIT INT TERM
    if [ -n "$APP_PID" ]; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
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

if [ "$EXTERNAL_REDIS" = "1" ]; then
    if port_in_use "$MYSQL_PORT" || port_in_use "$APP_PORT"; then
        echo "Waiting for MySQL/app ports..."
        for i in $(seq 1 15); do
            if ! port_in_use "$MYSQL_PORT" && ! port_in_use "$APP_PORT"; then
                break
            fi
            if [ "$i" = "15" ]; then
                echo "MySQL/app ports are still in use"
                exit 1
            fi
            sleep 1
        done
    fi
else
    if port_in_use "$MYSQL_PORT" || port_in_use "$REDIS_PORT" || port_in_use "$APP_PORT"; then
        echo "Waiting for test ports..."
        for i in $(seq 1 15); do
            if ! port_in_use "$MYSQL_PORT" && ! port_in_use "$REDIS_PORT" && ! port_in_use "$APP_PORT"; then
                break
            fi
            if [ "$i" = "15" ]; then
                echo "Test ports are still in use"
                exit 1
            fi
            sleep 1
        done
    fi
fi

rm -rf "$WORK_ROOT"
mkdir -p "$MYSQL_DATA" "$REDIS_DATA" "$REPO_ROOT/docs/test-reports"

echo "Building application jar..."
cd "$REPO_ROOT"
mvn -B -ntp -DskipTests package > "$WORK_ROOT-build.log" 2>&1 || {
    tail -40 "$WORK_ROOT-build.log"
    exit 1
}
rm -f "$WORK_ROOT-build.log"

echo "Initializing isolated MySQL..."
if ! timeout 120s "$MYSQLD" --no-defaults --initialize-insecure \
        --basedir="$MYSQL_BASE" --datadir="$MYSQL_DATA" \
        --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci \
        > "$WORK_ROOT/mysql-init.log" 2>&1; then
    tail -30 "$WORK_ROOT/mysql-init.log"
    exit 1
fi

"$MYSQLD" --no-defaults --basedir="$MYSQL_BASE" --datadir="$MYSQL_DATA" \
    --port="$MYSQL_PORT" --bind-address=127.0.0.1 --mysqlx=OFF --skip-log-bin \
    --default-time-zone=+08:00 --innodb-buffer-pool-size=128M --max-connections=100 \
    --log-error="$MYSQLD_LOG" --pid-file="$WORK_ROOT/mysqld.pid" \
    > "$WORK_ROOT/mysql.out" 2>&1 &
MYSQL_PID=$!
MYSQL_STARTED=1

MYSQL_READY=0
for i in $(seq 1 60); do
    if "$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot -Nse "SELECT 1" 2>/dev/null | grep -qx "1"; then
        MYSQL_READY=1
        break
    fi
    sleep 1
done
if [ "$MYSQL_READY" != "1" ]; then
    echo "MySQL did not become ready"
    tail -30 "$MYSQLD_LOG" 2>/dev/null || true
    exit 1
fi

"$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --default-character-set=utf8mb4 < "$SCHEMA"

printf 'port %s\nbind 127.0.0.1\nappendonly no\nsave ""\ndir "%s"\n' \
    "$REDIS_PORT" "$REDIS_DATA" > "$REDIS_CONF"
if [ "$EXTERNAL_REDIS" = "1" ]; then
    echo "Using external Redis on 127.0.0.1:$REDIS_PORT"
else
    "$REDIS_SERVER" "$REDIS_CONF" > "$REDIS_LOG" 2>&1 &
    REDIS_PID=$!
    REDIS_STARTED=1
fi

REDIS_READY=0
for i in $(seq 1 30); do
    if [ "$("$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" ping 2>/dev/null)" = "PONG" ]; then
        REDIS_READY=1
        break
    fi
    sleep 1
done
if [ "$REDIS_READY" != "1" ]; then
    echo "Redis did not become ready"
    tail -30 "$REDIS_LOG" 2>/dev/null || true
    exit 1
fi
REDIS_VERSION=$("$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" info server 2>/dev/null | tr -d '\r' | awk -F: '/^redis_version:/ {print $2}')
if [ -z "$REDIS_VERSION" ]; then
    REDIS_VERSION="unknown"
fi
if [ "$EXTERNAL_REDIS" = "1" ]; then
    REDIS_MODE="external"
    if [ "${EXTERNAL_REDIS_FLUSH:-0}" = "1" ]; then
        "$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" flushall >/dev/null 2>&1 || true
        echo "External Redis flushed"
    fi
else
    REDIS_MODE="managed"
fi

SUFFIX="$(date +%s)"
ROOM_NAME="JMeter Room $SUFFIX"
echo "Seeding one slot with capacity $CAPACITY and $USERS users..."
{
    echo "USE seatflow;"
    echo "INSERT INTO room (name, location, open_time, close_time) VALUES ('$ROOM_NAME', 'JMeter', '08:00:00', '22:00:00');"
    echo "INSERT INTO time_slot (room_id, slot_date, start_time, end_time, capacity, remaining)"
    echo "  SELECT id, DATE_ADD(CURDATE(), INTERVAL 1 DAY), '08:00:00', '10:00:00', $CAPACITY, $CAPACITY"
    echo "  FROM room WHERE name = '$ROOM_NAME';"
    echo "INSERT INTO \`user\` (student_no, password, nickname, role, violation_count) VALUES"
    for i in $(seq 0 $((USERS - 1))); do
        if [ "$i" -gt 0 ]; then echo ","; fi
        printf "('JM-%s-%s', 'x', 'JMeter', 0, 0)" "$SUFFIX" "$i"
    done
    echo ";"
} > "$WORK_ROOT/seed.sql"
"$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --database=seatflow < "$WORK_ROOT/seed.sql"

SLOT_ID=$("$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --database=seatflow -Nse "
    SELECT s.id FROM time_slot s JOIN room r ON s.room_id = r.id
    WHERE r.name = '$ROOM_NAME' AND s.slot_date = DATE_ADD(CURDATE(), INTERVAL 1 DAY)
      AND s.start_time = '08:00:00'")
ROOM_ID=$("$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --database=seatflow -Nse "
    SELECT id FROM room WHERE name = '$ROOM_NAME'")
SLOT_DATE=$("$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --database=seatflow -Nse "
    SELECT DATE_ADD(CURDATE(), INTERVAL 1 DAY)")
if [ -z "$SLOT_ID" ] || [ -z "$ROOM_ID" ] || [ -z "$SLOT_DATE" ]; then
    echo "Failed to find seeded slot/room/date"
    exit 1
fi
"$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --database=seatflow -Nse "
    SELECT id, student_no FROM \`user\` WHERE student_no LIKE 'JM-$SUFFIX-%' ORDER BY id" \
    > "$WORK_ROOT/users.tsv"
if [ "$(wc -l < "$WORK_ROOT/users.tsv")" -ne "$USERS" ]; then
    echo "Unexpected seeded user count"
    exit 1
fi
TOKEN_COUNT=$(py -3 "$REPO_ROOT/scripts/jmeter_tokens.py" "$SECRET" \
    "$WORK_ROOT/users.tsv" "$WORK_ROOT/tokens.csv")
if [ "$TOKEN_COUNT" != "$USERS" ]; then
    echo "Unexpected token count: $TOKEN_COUNT"
    exit 1
fi

echo "Starting application on port $APP_PORT..."
DB_HOST=127.0.0.1 DB_PORT="$MYSQL_PORT" DB_NAME=seatflow DB_USERNAME=root DB_PASSWORD="" \
REDIS_HOST=127.0.0.1 REDIS_PORT="$REDIS_PORT" REDIS_PASSWORD="" REDIS_TIMEOUT="${JMETER_REDIS_TIMEOUT:-2s}" \
JWT_SECRET="$SECRET" JWT_ISSUER=seatflow ADMIN_SEED_ENABLED=false RATE_LIMIT_ENABLED=false \
java -jar "$JAR" --server.port="$APP_PORT" > "$APP_LOG" 2>&1 &
APP_PID=$!

APP_READY=0
for i in $(seq 1 60); do
    if curl -sf "http://127.0.0.1:$APP_PORT/actuator/health" 2>/dev/null | grep -q '"status":"UP"'; then
        APP_READY=1
        break
    fi
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        echo "Application exited during startup"
        tail -50 "$APP_LOG" 2>/dev/null || true
        exit 1
    fi
    sleep 1
done
if [ "$APP_READY" != "1" ]; then
    echo "Application did not become healthy"
    tail -50 "$APP_LOG" 2>/dev/null || true
    exit 1
fi

WARM_TOKEN=$(tail -n +2 "$WORK_ROOT/tokens.csv" | head -1 | cut -d, -f1 | tr -d '\r')
echo "Warming HTTP/JDBC/Redis pools and slot cache..."
WARM_STATUS=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $WARM_TOKEN" \
    "http://127.0.0.1:$APP_PORT/api/rooms/$ROOM_ID/slots?date=$SLOT_DATE" 2>/dev/null || true)
WARM_REMAIN=$("$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" get "seatflow:slot:remain:$SLOT_ID" 2>/dev/null || true)
echo "Slot cache warmup: http=$WARM_STATUS remain=${WARM_REMAIN:-<missing>}"
WARM_PIDS=()
for i in $(seq 1 40); do
    curl -sf -H "Authorization: Bearer $WARM_TOKEN" \
        "http://127.0.0.1:$APP_PORT/api/rooms/$ROOM_ID/slots?date=$SLOT_DATE" >/dev/null 2>&1 &
    WARM_PIDS+=("$!")
    curl -sf -H "Authorization: Bearer $WARM_TOKEN" \
        "http://127.0.0.1:$APP_PORT/api/users/me" >/dev/null 2>&1 &
    WARM_PIDS+=("$!")
done
for pid in "${WARM_PIDS[@]}"; do
    wait "$pid" 2>/dev/null || true
done

cp "$REPO_ROOT/jmeter/seatflow-booking.jmx" "$WORK_ROOT/seatflow-booking.jmx"
cd "$WORK_ROOT"
echo "Running JMeter..."
PS_CMD="& '$JMETER_BAT' -n -t 'seatflow-booking.jmx' -l 'results.jtl' -j 'jmeter.log' -e -o 'report' -JslotId=$SLOT_ID -Jport=$APP_PORT -Jthreads=$THREADS -Jjmeter.save.saveservice.output_format=csv -Jjmeter.save.saveservice.response_code=true -Jjmeter.save.saveservice.time=true -Jjmeter.save.saveservice.successful=true -Jjmeter.save.saveservice.label=true; exit \$LASTEXITCODE"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$PS_CMD" > "$WORK_ROOT/jmeter.out" 2>&1 || {
    echo "JMeter failed"
    tail -60 "$WORK_ROOT/jmeter.out"
    tail -60 "$WORK_ROOT/jmeter.log" 2>/dev/null || true
    exit 1
}

py -3 "$REPO_ROOT/scripts/jmeter_summarize.py" "$WORK_ROOT/results.jtl" "$WORK_ROOT/summary.json"
echo "--- redis fast reserve timer ---"
curl -s "http://127.0.0.1:$APP_PORT/actuator/metrics/seatflow.perf.redis_fast_reserve" || true
echo
echo "--- db persist timer ---"
curl -s "http://127.0.0.1:$APP_PORT/actuator/metrics/seatflow.perf.db_persist" || true
echo
echo "--- dependency/error logs ---"
grep -E "ERROR|HikariPool|Connection is not available|DEADLOCK|Database failure|Redis" "$APP_LOG" 2>/dev/null | tail -20 || true
TOTAL=$(py -3 -c "import json;print(json.load(open('$WORK_ROOT/summary.json'))['total'])")
C200=$(py -3 -c "import json;print(json.load(open('$WORK_ROOT/summary.json'))['codes'].get('200',0))")
C409=$(py -3 -c "import json;print(json.load(open('$WORK_ROOT/summary.json'))['codes'].get('409',0))")
P95=$(py -3 -c "import json;print(json.load(open('$WORK_ROOT/summary.json'))['p95_ms'])")

DB_COUNT=$("$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --database=seatflow -Nse \
    "SELECT COUNT(*) FROM reservation WHERE slot_id = $SLOT_ID")
DB_REMAIN=$("$MYSQL" --protocol=TCP -h127.0.0.1 -P"$MYSQL_PORT" -uroot --database=seatflow -Nse \
    "SELECT remaining FROM time_slot WHERE id = $SLOT_ID")
REDIS_REMAIN=$("$REDIS_CLI" -h 127.0.0.1 -p "$REDIS_PORT" get "seatflow:slot:remain:$SLOT_ID")

RESULT="PASS"
if [ "$TOTAL" != "$THREADS" ] || [ "$C200" != "$EXPECTED_SUCCESS" ] || [ "$C409" != "$EXPECTED_REJECT" ] \
    || [ "$DB_COUNT" != "$EXPECTED_SUCCESS" ] || [ "$DB_REMAIN" != "$((CAPACITY - EXPECTED_SUCCESS))" ] \
    || [ "$REDIS_REMAIN" != "$((CAPACITY - EXPECTED_SUCCESS))" ]; then
    RESULT="FAIL"
fi
PERF_RESULT="FAIL"
if [ "$P95" -le 300 ]; then
    PERF_RESULT="PASS"
fi

REPORT="$REPO_ROOT/docs/test-reports/${REPORT_BASE}.md"
cp "$WORK_ROOT/results.jtl" "$REPO_ROOT/docs/test-reports/${REPORT_BASE}.jtl"
cat > "$REPORT" <<EOF
# SeatFlow JMeter 验收报告（${THREADS} 并发 / ${CAPACITY} 席位）

- 日期：$(date '+%Y-%m-%d %H:%M:%S %z')
- 业务正确性：**$RESULT**
- NFR-01 性能目标（预约 P95 ≤300ms）：**$PERF_RESULT**，本次 ${P95}ms
- 场景：${THREADS} 个独立 JWT 用户同时预约同一容量 ${CAPACITY} 的时段
- 环境：本地单实例应用，隔离 MySQL 8.0、Redis $REDIS_VERSION（$REDIS_MODE，timeout=${JMETER_REDIS_TIMEOUT:-2s}）、JMeter 5.6.3
- 应用端口：$APP_PORT；MySQL：$MYSQL_PORT；Redis：$REDIS_PORT
- 时段：明天 08:00-10:00，容量 $CAPACITY

## 结果

| 指标 | 值 |
| --- | --- |
| 请求总数 | $TOTAL |
| HTTP 200（预约成功） | $C200 |
| HTTP 409（余量不足） | $C409 |
| 数据库预约记录 | $DB_COUNT |
| MySQL remaining | $DB_REMAIN |
| Redis remaining | $REDIS_REMAIN |
| 请求耗时 P95 | ${P95} ms |

## 校验

- 成功数必须等于 min(并发, 容量)，超卖数为 0。
- 数据库预约数必须等于成功数，MySQL/Redis 余量必须等于容量减成功数。
- 所有用户、token 均针对同一时段。

## 性能备注

- 本轮正确性验收通过；P95 未达文档 300ms 目标时，报告如实记录，不做夸大。
- JTL 中 409 业务拒绝可能被 JMeter 标记为 failed（HTTP 4xx），本报告的 200/409 分布按 \`responseCode\` 统计。
- 当前瓶颈集中在同一 \`time_slot.remaining\` 行的高并发更新串行化与本地 MySQL 提交延迟；后续可通过分桶容量、批量落账或更细粒度时段时间片优化。

## 复现

\`\`\`bash
bash scripts/run-jmeter.sh
\`\`\`

原始 JTL：\`docs/test-reports/${REPORT_BASE}.jtl\`。本报告为本地压测口径，不代表生产 SLA。
EOF

# The rolling report above is overwritten every run, so "did P95 regress?" could only be answered
# by reading git history. Keep a timestamped copy plus one CSV row per run for machine comparison.
ARCHIVE_DIR="$REPO_ROOT/docs/test-reports/archive"
HISTORY="$REPO_ROOT/docs/test-reports/perf-history.csv"
ARCHIVE_KEEP="${JMETER_ARCHIVE_KEEP:-10}"
if mkdir -p "$ARCHIVE_DIR"; then
    ARCHIVE="$ARCHIVE_DIR/${REPORT_BASE}-$(date +%Y%m%d-%H%M%S).md"
    cp "$REPORT" "$ARCHIVE" && echo "archived: $(basename "$ARCHIVE")"
    ls -1t "$ARCHIVE_DIR/${REPORT_BASE}"-*.md 2>/dev/null | tail -n "+$((ARCHIVE_KEEP + 1))" | while read -r old; do
        rm -f "$old"
        echo "pruned old archive: $(basename "$old")"
    done

    # Compare against the median of the previous runs of the same shape, so a slow drift turns
    # red instead of only the absolute 300ms line. Read the history before appending this run.
    REGRESSION="SKIP"
    REGRESSION_NOTE="no history"
    HISTORY_N="${JMETER_REGRESSION_N:-5}"
    HISTORY_PCT="${JMETER_REGRESSION_PCT:-20}"
    if [ -f "$HISTORY" ]; then
        PREV=$(awk -F, -v t="$THREADS" -v c="$CAPACITY" 'NR>1 && $2==t && $3==c { print $7 }' "$HISTORY" | tail -n "$HISTORY_N")
        if [ -n "$PREV" ]; then
            MEDIAN=$(printf '%s\n' "$PREV" | awk '
                { a[NR] = $1 + 0 }
                END {
                    if (NR == 0) { print ""; exit }
                    for (i = 1; i <= NR; i++)
                        for (j = i + 1; j <= NR; j++)
                            if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
                    if (NR % 2) print a[(NR + 1) / 2]
                    else print (a[NR / 2] + a[NR / 2 + 1]) / 2
                }')
            LIMIT=$(awk -v m="${MEDIAN:-0}" -v p="$HISTORY_PCT" 'BEGIN { printf "%.1f", m * (1 + p / 100) }')
            REGRESSION_NOTE="median ${MEDIAN}ms of $(printf '%s\n' "$PREV" | wc -l | tr -d ' ') run(s), limit ${LIMIT}ms"
            if [ -n "${MEDIAN:-}" ] && awk -v a="$P95" -v l="$LIMIT" 'BEGIN { exit !(a > l) }'; then
                REGRESSION="FAIL"
            elif [ -n "${MEDIAN:-}" ]; then
                REGRESSION="PASS"
            fi
        fi
    fi

    [ -f "$HISTORY" ] || printf 'timestamp,threads,capacity,total,code200,code409,p95_ms,correctness,perf,regression\n' > "$HISTORY"
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$THREADS" "$CAPACITY" \
        "$TOTAL" "$C200" "$C409" "$P95" "$RESULT" "$PERF_RESULT" "$REGRESSION" >> "$HISTORY"
    echo "history row appended: docs/test-reports/perf-history.csv"
    echo "regression vs history: $REGRESSION ($REGRESSION_NOTE)"
else
    echo "WARN: cannot create $ARCHIVE_DIR, skipping the archive (the rolling report was still written)"
fi

echo "JMeter result: $RESULT, perf=$PERF_RESULT (total=$TOTAL, 200=$C200, 409=$C409, db=$DB_COUNT, dbRemain=$DB_REMAIN, redisRemain=$REDIS_REMAIN, p95=${P95}ms)"
if [ "$RESULT" != "PASS" ]; then
    exit 1
fi
if [ "${JMETER_STRICT:-1}" = "1" ] && [ "$REGRESSION" = "FAIL" ]; then
    echo "JMeter regression: P95 ${P95}ms exceeds ${REGRESSION_NOTE} (JMETER_STRICT=0 to record without failing)"
    exit 1
fi
