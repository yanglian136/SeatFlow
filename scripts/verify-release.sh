#!/usr/bin/env bash
# One-command release verification for SeatFlow.
# Runs the checks that were previously performed by hand, in order, and prints a single
# PASS/FAIL summary. Any failing step stops the run so the cause is not buried.
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SECRETS="$ROOT/secrets"
# shellcheck source=scripts/lib-db-probe.sh
. "$ROOT/scripts/lib-db-probe.sh"
# shellcheck source=scripts/lib-test-counts.sh
. "$ROOT/scripts/lib-test-counts.sh"
SKIP_TESTS="${SKIP_TESTS:-0}"
PERF_SNAPSHOT="${PERF_SNAPSHOT:-0}"
# Which perf lane the snapshot step writes into; deploy_stack overwrites it with "cold" when the app
# container was recreated in this run. See scripts/perf-snapshot.sh (PERF_LANE).
PERF_LANE="smoke"
JAVA_HOME="${JAVA_HOME:-}"
MODE="full"
case "${1:-}" in
    --fast)
        # Pre-push self-check: keeps every state assertion and drops the two waits that only
        # prove a scheduler eventually fires (reminder scan ~100s, backup drill ~45s).
        MODE="fast"
        export SMOKE_FAST=1
        ;;
    --smoke-only)
        # For image/gateway/config changes, where the JVM test suites cannot have broken:
        # static checks + build + deploy + ports + smoke. Skips unit, integration and backup.
        MODE="smoke-only"
        export SMOKE_FAST=1
        ;;
    --full|"") ;;
    *) echo "usage: [PERF_SNAPSHOT=1] bash scripts/verify-release.sh [--fast | --smoke-only]" >&2; exit 2 ;;
esac
START_MS="$(date +%s)"

RESULTS=""
# Set when a stage fails AND the engine probe says the daemon is gone. The remaining stages are then
# recorded as SKIP(engine down) instead of vanishing from the table, and finish() prints how to bring
# the stack back - a wedged engine can leave containers half-created, and "FAIL, stopped at X" alone
# does not tell the operator that the stack itself needs attention before the re-run.
ENGINE_DOWN=0
FAILED_STAGE=""
# A step may publish one machine-derived detail (e.g. "43 tests"); run_step appends it to the
# summary line so the table carries real numbers instead of a number someone typed into README.
STEP_DETAIL=""

add_result() {
    RESULTS="$RESULTS$1|$2|$3"$'\n'
}

run_step() {
    local name="$1"; shift
    local start end rc detail
    if [ "$ENGINE_DOWN" -eq 1 ]; then
        add_result "$name" "SKIP" "engine down"
        return 0
    fi
    echo
    echo "==== $name ===="
    start="$(date +%s)"
    STEP_DETAIL=""
    "$@"
    rc=$?
    end="$(date +%s)"
    detail="$STEP_DETAIL"
    STEP_DETAIL=""
    if [ $rc -eq 0 ]; then
        add_result "$name" "PASS" "$((end - start))s${detail:+ [$detail]}"
    elif [ $rc -eq 99 ]; then
        # Convention for "this step could not judge anything" (e.g. no traffic to measure).
        add_result "$name" "SKIP" "$((end - start))s${detail:+ [$detail]}"
    else
        add_result "$name" "FAIL" "$((end - start))s${detail:+ [$detail]}"
        if ! docker_alive; then
            ENGINE_DOWN=1
            FAILED_STAGE="$name"
            echo "the Docker engine stopped answering during '$name'; the stages after it are recorded as SKIP." >&2
            return 0
        fi
        finish 1 "$name"
    fi
}

finish() {
    local code="$1" reason="${2:-}"
    local total=$(( $(date +%s) - START_MS ))
    echo
    echo "================ Release verification ================"
    printf '%s' "$RESULTS" | while IFS='|' read -r name status secs; do
        [ -z "$name" ] && continue
        printf '  %-34s %-5s %s\n' "$name" "$status" "$secs"
    done
    echo "------------------------------------------------------"
    if [ "$ENGINE_DOWN" -eq 1 ]; then
        echo "The Docker engine died mid-run, so the stack may be left half-created. After restarting"
        echo "Docker Desktop, bring it back to the reviewed configuration before re-running anything:"
        echo "  docker compose $(compose_files | tr '\n' ' ')up -d"
        echo "then re-run this gate (the JVM suites do not need the engine):"
        echo "  PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast"
        echo "------------------------------------------------------"
    fi
    if [ "$code" -eq 0 ]; then
        echo "RELEASE VERIFY: PASS  (total ${total}s)"
    else
        echo "RELEASE VERIFY: FAIL  (stopped at: $reason, total ${total}s)"
    fi
    exit "$code"
}

compose_files() {
    local files=(-f docker-compose.yml)
    if [ -f "$SECRETS/tls/fullchain.pem" ]; then
        files+=(-f docker-compose.tls.yml)
    fi
    printf '%s\n' "${files[@]}"
}

# Docker Desktop's engine has twice stopped answering in the middle of an image build on this
# machine (docker ps/version/info hang for 20+ minutes). Without a ceiling the gate just sits
# there looking like it is still working, so every engine-bound step is timeboxed and the engine
# is probed before and after the build.
ENGINE_TIMEOUT="${ENGINE_TIMEOUT:-900}"
PROBE_TIMEOUT="${PROBE_TIMEOUT:-25}"

docker_alive() {
    timeout "$PROBE_TIMEOUT" docker version --format '{{.Server.Version}}' >/dev/null 2>&1
}

run_timeboxed() {
    # run_timeboxed <seconds> <label> <command...>
    local seconds="$1" label="$2"; shift 2
    local rc
    timeout "$seconds" "$@"
    rc=$?
    if [ "$rc" -eq 124 ]; then
        echo "TIMEOUT after ${seconds}s: $label" >&2
        if docker_alive; then
            echo "the engine still answers, so this step is simply too slow for ${seconds}s" >&2
        else
            echo "the Docker engine is NOT answering: restart Docker Desktop, then re-run this script" >&2
            echo "  to cover just the engine-side half: PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only" >&2
        fi
        return 1
    fi
    [ "$rc" -eq 0 ] || echo "FAILED (${rc}): $label" >&2
    return "$rc"
}

require_engine() {
    docker_alive || {
        echo "the Docker engine is not answering (docker version timed out); restart Docker Desktop" >&2
        echo "  after restarting, the engine-side half of the chain is a 2-minute run:" >&2
        echo "    PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only" >&2
        return 1
    }
}

wait_healthy() {
    local name="$1" tries="${2:-60}" i state
    for i in $(seq 1 "$tries"); do
        # Every 10th poll, re-check the engine itself: a wedged daemon would otherwise make this
        # loop look like a slow container start.
        if [ $((i % 10)) -eq 0 ] && ! docker_alive; then
            echo "$name: the Docker engine stopped answering while waiting; restart Docker Desktop"
            return 1
        fi
        state="$(docker inspect -f '{{.State.Health.Status}}' "$name" 2>/dev/null || echo missing)"
        [ "$state" = "healthy" ] && return 0
        sleep 3
    done
    echo "$name did not become healthy (state=$state)"
    return 1
}

check_published_ports() {
    local offenders="" name ports remaining
    while read -r name ports; do
        [ -z "$name" ] && continue
        # The admin gateway is the one intended public entry point.
        [ "$name" = "seatflow-admin" ] && continue
        # Loopback-bound mappings are the dev and observability overlays: they are reachable from
        # the deploy host only, so they do not widen the production boundary. Anything left that
        # still publishes a port (0.0.0.0, [::], or a bare :port) is a violation.
        remaining="$(printf '%s' "$ports" | sed -e 's/127\.0\.0\.1:[0-9]\+->[0-9]\+\/[a-z]\+, *//g' -e 's/127\.0\.0\.1:[0-9]\+->[0-9]\+\/[a-z]\+//g')"
        if printf '%s' "$remaining" | grep -q -- '->'; then
            offenders="$offenders$name $ports"$'\n'
        fi
    done < <(docker ps --filter name=seatflow --format '{{.Names}} {{.Ports}}')
    if [ -n "$offenders" ]; then
        echo "unexpected host port mappings:"
        printf '%s' "$offenders"
        return 1
    fi
    echo "only seatflow-admin publishes non-loopback host ports"
}

# Verifies the gateway the way a browser does: chain to the local CA, SAN for the address that gets
# typed, lifetime, the exact bytes on disk, and one request over the encrypted connection. Every
# other stage reaches 8081 with `curl -k`, which is how the 2026-11-01 certificate expiry stayed
# hidden behind a green table for a week.
tls_stage() {
    local out rc
    out="$(bash scripts/check-tls.sh 2>&1)"; rc=$?
    printf '%s\n' "$out"
    if [ "$rc" -eq 0 ]; then
        STEP_DETAIL="$(printf '%s\n' "$out" | grep -m1 'valid for another' | grep -oE '[0-9]+ day' || echo 'verified')"
        return 0
    fi
    if [ "$rc" -eq 2 ]; then
        echo "the gateway is not answering, so there is no handshake to verify (stack down, or TLS_DISABLE=1)"
        return 99
    fi
    return 1
}

static_checks() {
    bash scripts/check-secrets.sh || return 1
    local files=()
    mapfile -t files < <(compose_files)
    docker compose "${files[@]}" config --quiet || return 1
    docker compose -f docker-compose.yml -f docker-compose.dev.yml config --quiet || return 1
    docker compose -f docker-compose.yml -f docker-compose.observability.yml config --quiet || return 1
    echo "compose files parse cleanly"
    # Fork-free and ~1.5s, so every tier pays for it. The smoke's time-of-day arithmetic otherwise
    # only gets exercised at whatever minute the run happens to start - which is how a window
    # straddling midnight stayed invisible until someone verified a release at 23:1x.
    SWEEP=fast bash scripts/test-slot-window.sh || return 1
    # Same idea for the perf side: the smoke's probe list and the snapshot's judged list must stay
    # the same list. Cheap, fork-free, and it catches the drift no exit code would ever show.
    bash scripts/check-perf-uris.sh || return 1
    # The README listing is hand-written and had already fallen behind three scripts, so the list is
    # now derived from what is actually on disk.
    bash scripts/check-doc-coverage.sh || return 1
    # The board's snapshot window (application.yml) and the page's poll period (web-admin/src) only
    # mean something as a pair, and every wrong pair looks healthy at runtime. Fork-free, ~1s.
    bash scripts/check-board-cadence.sh || return 1
    # Only the set half of the artifact rules runs here, because that half needs neither Prometheus
    # nor a running stack: a tier without PERF_SNAPSHOT used to skip the artifact gate entirely, and
    # "half the snapshot products committed" is exactly the mistake that does not fail any exit code.
    ARTIFACT_SCOPE=set bash scripts/check-perf-artifacts.sh || return 1
    # ~3s. schema.sql only runs on an empty data directory, so a constraint added after the first
    # release silently does not exist on the volume the stack is actually serving - a fresh-volume
    # integration test stays green while the deployed system keeps the old rule.
    bash scripts/test-schema-migration.sh || return 1
}

unit_tests() {
    [ "$SKIP_TESTS" = "1" ] && { echo "SKIP_TESTS=1"; return 0; }
    if [ -z "$JAVA_HOME" ] && [ -x "/d/Yang/bin/java" ]; then
        export JAVA_HOME="D:/Yang"
    fi
    tc_marker
    mvn -B -ntp -q test || return 1
    STEP_DETAIL="$(tc_count "$ROOT/target/surefire-reports") tests"
    # The count is only trustworthy one way: if a profile starts skipping surefire again, the stage
    # still exits 0 and the summary would cheerfully read "[0 tests]". Zero means nothing ran.
    if [ "${STEP_DETAIL%% *}" -eq 0 ]; then
        echo "unit tests: the stage succeeded but surefire wrote no results - nothing was executed" >&2
        echo "            check that no profile sets skipTests, and that target/surefire-reports exists" >&2
        return 1
    fi
}

integration_tests() {
    [ "$SKIP_TESTS" = "1" ] && { echo "SKIP_TESTS=1"; return 0; }
    tc_marker
    bash scripts/test-integration.sh || return 1
    STEP_DETAIL="$(tc_count "$ROOT/target/failsafe-reports") tests"
    if [ "${STEP_DETAIL%% *}" -eq 0 ]; then
        echo "integration tests: the stage succeeded but failsafe wrote no results - nothing was executed" >&2
        echo "                  check TEST_SKIPPED_BY_PROFILE in scripts/test-integration.sh" >&2
        return 1
    fi
}

build_images() {
    local files=()
    mapfile -t files < <(compose_files)
    require_engine || return 1
    # One service per invocation: both engine wedges on this machine happened while a single
    # `compose build app admin` was driving two builders at once.
    run_timeboxed "$ENGINE_TIMEOUT" "build app" docker compose "${files[@]}" build app || return 1
    require_engine || return 1
    run_timeboxed "$ENGINE_TIMEOUT" "build admin" docker compose "${files[@]}" build admin || return 1
    echo "app and admin images built"
}

deploy_stack() {
    local files=()
    mapfile -t files < <(compose_files)
    require_engine || return 1
    # MySQL and Redis first: an existing data volume keeps its old schema, and the new image
    # would fail on a column it expects. The migration is idempotent and a no-op on fresh data.
    run_timeboxed 300 "start mysql/redis" docker compose "${files[@]}" up -d mysql redis || return 1
    wait_healthy seatflow-mysql || return 1
    bash scripts/migrate-db.sh || return 1
    run_timeboxed 300 "compose up -d" docker compose "${files[@]}" up -d || return 1
    wait_healthy seatflow-mysql || return 1
    wait_healthy seatflow-redis || return 1
    wait_healthy seatflow-app || return 1
    wait_healthy seatflow-admin || return 1
    echo "four containers healthy"
    # The perf step compares against history, so it needs to know whether the process it measures is
    # the same one that served the previous run. A freshly recreated container means cold JIT, empty
    # pools and an empty remain cache - honest numbers, but not comparable with warm ones, and one
    # such window used to become the yardstick for the next runs.
    local started now_s since
    started="$(timeout "$PROBE_TIMEOUT" docker inspect -f '{{.State.StartedAt}}' seatflow-app 2>/dev/null | tr -d '\r')"
    PERF_LANE="smoke"
    if [ -n "$started" ]; then
        now_s="$(date +%s)"
        # Keep the trailing Z: `date -d '2026-11-05T12:55:50'` is read as local time here, and the
        # resulting 8-hour skew made every run look warm (measured: "up for 28868s" right after a
        # restart).
        since="$(date -d "$started" +%s 2>/dev/null)" || since=""
        if [ -n "$since" ]; then
            since=$((now_s - since))
            if [ "$since" -lt "${COLD_WINDOW_S:-180}" ]; then
                PERF_LANE="cold"
                echo "app container started ${since}s ago -> perf lane: cold"
            else
                echo "app container up for ${since}s -> perf lane: smoke (warm)"
            fi
        fi
    fi
    STEP_DETAIL="lane=$PERF_LANE"
}

run_smoke() {
    require_engine || return 1
    bash scripts/smoke-container.sh
}

backup_and_drill() {
    require_engine || return 1
    bash scripts/backup-mysql.sh && bash scripts/verify-backup.sh
}

# Opt-in: PERF_SNAPSHOT=1 bash scripts/verify-release.sh
# Off by default on purpose - the snapshot needs recent traffic, so on an idle stack it can only
# report SKIP. Enabling it turns latency regressions into a failing release step.
board_sql_stage() {
    # The board sweep is two SELECTs: one room list plus one batched slot read. That shape has no
    # test and no exit code of its own - going back to "a query per room" would only show up as a
    # slower endpoint nobody was watching. This reads MySQL's statement digests around N non-folded
    # sweeps, so it is the database, not my code, saying how many statements were issued.
    bash scripts/check-board-sql.sh
}

ui_stage_label() {
    if [ "${UI_PASS_WRITE:-0}" = 1 ]; then
        echo "ui pass (read-only + write)"
    else
        echo "ui pass (read-only)"
    fi
}

ui_pass_stage() {
    # Opt-in UI layer: read-only page sweep (admin 4 + student desktop 5 + student phone 4). Needs node
    # and headless Edge on the gate host, which is why it is off by default - the rest of the chain
    # must stay runnable on a box without a browser.
    # UI_PASS_WRITE=1 additionally drives the write buttons (book -> cancel, waitlist join ->
    # promote -> confirm, unread -> read) against throwaway UI-WRITE-* rooms it cleans up. It is a
    # separate switch on purpose: the read-only sweep is safe to run any time, the write one
    # mutates the demo stack.
    if [ "${UI_PASS_WRITE:-0}" = 1 ]; then
        echo "ui pass: read-only sweep + write scenarios (UI_PASS_WRITE=1)"
    else
        echo "ui pass: read-only sweep (UI_PASS_WRITE=1 adds the write scenarios)"
    fi
    node scripts/ui-pass.js
}

perf_artifact_stage() {
    # The snapshot writes a SET of files (two lanes x TSV+MD, plus today's history per lane) and the
    # regression median reads the history back. Nothing used to check that the set stayed whole, so a
    # commit could carry half of it without any exit code noticing - this does.
    bash scripts/check-perf-artifacts.sh
}

perf_snapshot_stage() {
    local rc
    PERF_LANE="$PERF_LANE" bash scripts/perf-snapshot.sh
    rc=$?
    if [ "$rc" -eq 2 ]; then
        echo "no Prometheus or no samples in the window; nothing to judge"
        return 99
    fi
    STEP_DETAIL="lane=$PERF_LANE"
    return "$rc"
}

# Asking for step 9 and getting a silent SKIP is the same failure mode as a gate that quietly
# stops measuring: say up front why the data will not be there.
PROM_URL="${PROM_URL:-http://127.0.0.1:9091}"
if [ "$PERF_SNAPSHOT" = "1" ]; then
    if ! timeout "$PROBE_TIMEOUT" curl -s -o /dev/null "$PROM_URL/-/ready"; then
        echo "NOTE: PERF_SNAPSHOT=1 but Prometheus at $PROM_URL is not reachable."
        echo "      step 9 will SKIP with no verdict. Start the full demo stack with:"
        echo "        bash scripts/up-demo.sh"
        echo
    else
        # Step 9 reads only series labelled scale="smoke" (perf-snapshot.sh, PROM_SCALE). Two very
        # different reasons exist for finding none, and they need different fixes, so the probe has
        # to tell them apart: a Prometheus still holding the pre-label config, versus one that is
        # not answering at all (a wedged Docker engine makes /-/ready pass while queries die).
        SCALE_VALUES="$(timeout "$PROBE_TIMEOUT" curl -s "$PROM_URL/api/v1/label/scale/values" 2>/dev/null || true)"
        case "$SCALE_VALUES" in
            *'"smoke"'*) : ;;
            *'"status":"success"'*)
                echo "NOTE: Prometheus answers but exposes no scale=\"smoke\" series - its config predates"
                echo "      the scale labels in monitoring/prometheus.yml, so step 9 would idle."
                echo "      Restart it first:  docker restart seatflow-prometheus"
                echo
                ;;
            *)
                echo "NOTE: Prometheus is reachable but the scale-label query returned nothing readable,"
                echo "      so step 9 may idle for a reason this probe cannot name (a wedged engine does"
                echo "      this). Response started: ${SCALE_VALUES:0:60}"
                echo
                ;;
        esac
    fi
fi

# Preflight, before anything expensive: every tier ends in build/deploy/smoke, and this machine's
# Docker engine has wedged four times during a build. Without the preflight a dead daemon is only
# discovered after ~3 minutes of JVM tests, which is the part the operator then has to redo.
# The check is one `docker version`; when the engine is fine it costs about a second.
if ! docker_alive; then
    if [ "${AUTO_RESCUE:-0}" = 1 ]; then
        # Opt-in: try the one-command rescue once, then re-probe. Default stays "tell the operator",
        # because a gate that silently restarts the machine's Docker can mask a real outage.
        echo "the Docker engine is not answering; AUTO_RESCUE=1 -> trying scripts/ensure-engine.sh once." >&2
        if bash scripts/ensure-engine.sh && docker_alive; then
            echo "ensure-engine brought the engine back; continuing." >&2
        else
            echo "AUTO_RESCUE could not bring the engine back; nothing has run yet." >&2
            exit 1
        fi
    else
        echo "the Docker engine is not answering (docker version timed out) - nothing has run yet." >&2
        echo "  one-command rescue (launches Docker Desktop and waits): bash scripts/ensure-engine.sh" >&2
        echo "  or re-run with AUTO_RESCUE=1 to attempt it automatically." >&2
        echo "  then the short tier covers the engine-side stages:" >&2
        echo "    PERF_SNAPSHOT=1 bash scripts/verify-release.sh --smoke-only" >&2
        echo "  only the JVM suites need no engine: bash scripts/test-integration.sh" >&2
        exit 1
    fi
fi

# Same reason as above, for the database instead of the daemon: a mysqld in crash recovery accepts
# TCP but kills every query, and it saturates the disk while doing it. Every stage after that -
# health waits, smoke, perf snapshot - fails for something the code did not do.
if [ -f "$SECRETS/local-env.properties" ] && [ "${FORCE:-0}" != "1" ]; then
    HOST_DB_HOST="$(grep -m1 '^DB_HOST=' "$SECRETS/local-env.properties" | cut -d= -f2 | tr -d '\r')"
    HOST_DB_PORT="$(grep -m1 '^DB_PORT=' "$SECRETS/local-env.properties" | cut -d= -f2 | tr -d '\r')"
    db_probe_guard "$SECRETS/local-env.properties" "${HOST_DB_HOST:-127.0.0.1}" \
        "${HOST_DB_PORT:-3306}" seatflow seatflow || exit 1
fi

run_step "static checks (secrets + compose)" static_checks
if [ "$MODE" = "smoke-only" ]; then
    add_result "unit tests" "SKIP" "-"
    add_result "integration tests + gate" "SKIP" "-"
else
    run_step "unit tests" unit_tests
    run_step "integration tests + gate" integration_tests
fi
run_step "image build" build_images
run_step "deploy + health" deploy_stack
run_step "published ports" check_published_ports
run_step "gateway TLS (browser view)" tls_stage
run_step "container smoke" run_smoke
if [ "$MODE" = "full" ]; then
    run_step "backup + restore drill" backup_and_drill
    run_step "board sweep statements" board_sql_stage
elif [ "$MODE" = "fast" ]; then
    add_result "backup + restore drill" "SKIP" "-"
    # The N+1 this stage guards against is most likely introduced by a commit that touches the board,
    # so the pre-commit tier pays for it too - two sweeps instead of three, measured 48 seconds.
    run_step "board sweep statements" env BOARD_SWEEPS=2 bash scripts/check-board-sql.sh
else
    add_result "backup + restore drill" "SKIP" "-"
    add_result "board sweep statements" "SKIP" "smoke-only tier keeps to the engine-side half"
fi
if [ "$PERF_SNAPSHOT" = "1" ]; then
    run_step "perf snapshot (P95 budgets)" perf_snapshot_stage
    run_step "perf artifact set" perf_artifact_stage
else
    add_result "perf snapshot (P95 budgets)" "SKIP" "set PERF_SNAPSHOT=1"
fi
if [ "$MODE" = "full" ] && [ "${UI_PASS:-0}" = "1" ]; then
    run_step "$(ui_stage_label)" ui_pass_stage
else
    add_result "$(ui_stage_label)" "SKIP" "full tier with UI_PASS=1 (UI_PASS_WRITE=1 adds the write scenarios)"
fi

echo "mode: $MODE"
if [ "$ENGINE_DOWN" -eq 1 ]; then
    finish 1 "engine down during $FAILED_STAGE"
fi
finish 0
