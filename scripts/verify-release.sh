#!/usr/bin/env bash
# One-command release verification for SeatFlow.
# Runs the checks that were previously performed by hand, in order, and prints a single
# PASS/FAIL summary. Any failing step stops the run so the cause is not buried.
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SECRETS="$ROOT/secrets"
SKIP_TESTS="${SKIP_TESTS:-0}"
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
    *) echo "usage: bash scripts/verify-release.sh [--fast | --smoke-only]" >&2; exit 2 ;;
esac
START_MS="$(date +%s)"

RESULTS=""

add_result() {
    RESULTS="$RESULTS$1|$2|$3"$'\n'
}

run_step() {
    local name="$1"; shift
    local start end rc
    echo
    echo "==== $name ===="
    start="$(date +%s)"
    "$@"
    rc=$?
    end="$(date +%s)"
    if [ $rc -eq 0 ]; then
        add_result "$name" "PASS" "$((end - start))s"
    else
        add_result "$name" "FAIL" "$((end - start))s"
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

wait_healthy() {
    local name="$1" tries="${2:-60}" i state
    for i in $(seq 1 "$tries"); do
        state="$(docker inspect -f '{{.State.Health.Status}}' "$name" 2>/dev/null || echo missing)"
        [ "$state" = "healthy" ] && return 0
        sleep 3
    done
    echo "$name did not become healthy (state=$state)"
    return 1
}

check_published_ports() {
    local offenders
    offenders="$(docker ps --filter name=seatflow --format '{{.Names}} {{.Ports}}' \
        | awk '$1 != "seatflow-admin" && $0 ~ /0\.0\.0\.0:|:[0-9]+->/ { print }')"
    if [ -n "$offenders" ]; then
        echo "unexpected host port mappings:"
        echo "$offenders"
        return 1
    fi
    echo "only seatflow-admin publishes host ports"
}

static_checks() {
    bash scripts/check-secrets.sh || return 1
    local files=()
    mapfile -t files < <(compose_files)
    docker compose "${files[@]}" config --quiet || return 1
    docker compose -f docker-compose.yml -f docker-compose.dev.yml config --quiet || return 1
    docker compose -f docker-compose.yml -f docker-compose.observability.yml config --quiet || return 1
    echo "compose files parse cleanly"
}

unit_tests() {
    [ "$SKIP_TESTS" = "1" ] && { echo "SKIP_TESTS=1"; return 0; }
    if [ -z "$JAVA_HOME" ] && [ -x "/d/Yang/bin/java" ]; then
        export JAVA_HOME="D:/Yang"
    fi
    mvn -B -ntp -q test
}

integration_tests() {
    [ "$SKIP_TESTS" = "1" ] && { echo "SKIP_TESTS=1"; return 0; }
    bash scripts/test-integration.sh
}

build_images() {
    local files=()
    mapfile -t files < <(compose_files)
    docker compose "${files[@]}" build app admin
}

deploy_stack() {
    local files=()
    mapfile -t files < <(compose_files)
    # MySQL and Redis first: an existing data volume keeps its old schema, and the new image
    # would fail on a column it expects. The migration is idempotent and a no-op on fresh data.
    docker compose "${files[@]}" up -d mysql redis
    wait_healthy seatflow-mysql || return 1
    bash scripts/migrate-db.sh || return 1
    docker compose "${files[@]}" up -d
    wait_healthy seatflow-mysql || return 1
    wait_healthy seatflow-redis || return 1
    wait_healthy seatflow-app || return 1
    wait_healthy seatflow-admin || return 1
    echo "four containers healthy"
}

run_smoke() {
    bash scripts/smoke-container.sh
}

backup_and_drill() {
    bash scripts/backup-mysql.sh && bash scripts/verify-backup.sh
}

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
run_step "container smoke" run_smoke
if [ "$MODE" = "full" ]; then
    run_step "backup + restore drill" backup_and_drill
else
    add_result "backup + restore drill" "SKIP" "-"
fi

echo "mode: $MODE"
finish 0
