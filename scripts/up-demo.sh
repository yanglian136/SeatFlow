#!/usr/bin/env bash
# Bring the demo stack up the way the default verification expects it:
# production Compose + optional TLS gateway + the Prometheus scrape overlay.
#
# The reason this exists: `verify-release.sh` step 9 (P95 budgets) can only judge when Prometheus
# is running, and "start it by hand once" silently decays into a permanent SKIP after a reboot or
# a `docker compose down`. One command, no forgotten piece.
#
# Usage:
#   bash scripts/up-demo.sh              # up + migrate + health
#   NO_OBSERVABILITY=1 bash scripts/up-demo.sh
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SECRETS="$ROOT/secrets"
NO_OBSERVABILITY="${NO_OBSERVABILITY:-0}"
PROBE_TIMEOUT="${PROBE_TIMEOUT:-25}"

if ! timeout "$PROBE_TIMEOUT" docker version --format '{{.Server.Version}}' >/dev/null 2>&1; then
    echo "up-demo: the Docker engine is not answering; start/restart Docker Desktop and try again" >&2
    exit 1
fi

if [ ! -f "$SECRETS/admin_password.txt" ]; then
    echo "up-demo: no secrets yet, generating them"
    bash scripts/init-secrets.sh || { echo "up-demo: init-secrets failed" >&2; exit 1; }
fi

FILES=(-f docker-compose.yml)
if [ -f "$SECRETS/tls/fullchain.pem" ] && [ -f "$SECRETS/tls/privkey.pem" ]; then
    FILES+=(-f docker-compose.tls.yml)
    SCHEME="https"; PORT_NOTE="8081 -> 443 (自签证书，浏览器会告警)"
else
    SCHEME="http"; PORT_NOTE="8081 -> 80 (明文，仅本机验收)"
fi
if [ "$NO_OBSERVABILITY" != "1" ]; then
    FILES+=(-f docker-compose.observability.yml)
fi

wait_healthy() {
    local name="$1" tries="${2:-60}" i health state
    for i in $(seq 1 "$tries"); do
        # `.State.Health` is nil for images without a healthcheck, and templating it anyway makes
        # docker inspect fail with a multi-line error - ask whether one exists first.
        health="$(docker inspect -f '{{if .State.Health}}yes{{else}}no{{end}}' "$name" 2>/dev/null || echo missing)"
        state="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null || echo missing)"
        if [ "$health" = "yes" ] && [ "$(docker inspect -f '{{.State.Health.Status}}' "$name" 2>/dev/null)" = "healthy" ]; then
            return 0
        fi
        if [ "$health" = "no" ] && [ "$state" = "running" ]; then
            return 0
        fi
        if [ "$state" = "exited" ] || [ "$state" = "dead" ] || [ "$state" = "missing" ]; then
            echo "up-demo: $name is $state" >&2
            return 1
        fi
        sleep 3
    done
    echo "up-demo: $name never became healthy (health=$health state=$state)" >&2
    return 1
}

echo "up-demo: compose ${FILES[*]}"
# MySQL first: an existing volume can predate the columns the current image expects.
docker compose "${FILES[@]}" up -d mysql redis || exit 1
wait_healthy seatflow-mysql || exit 1
bash scripts/migrate-db.sh || exit 1
docker compose "${FILES[@]}" up -d || exit 1

for c in seatflow-mysql seatflow-redis seatflow-app seatflow-admin; do
    wait_healthy "$c" || exit 1
done
if [ "$NO_OBSERVABILITY" != "1" ]; then
    # `up -d` compares the service definition, not the contents of a bind-mounted config file, so
    # editing monitoring/prometheus.yml leaves a running Prometheus serving the old scrape targets.
    # perf-snapshot.sh reads only scale="smoke" series, which is exactly the kind of change that
    # would then idle in step 9 - recreate the container so the file on disk is the file in use.
    docker compose "${FILES[@]}" up -d --force-recreate prometheus || exit 1
    wait_healthy seatflow-prometheus || echo "up-demo: prometheus is not healthy; step 9 will report SKIP"
fi

echo
echo "up-demo: stack is up"
echo "  管理端      ${SCHEME}://127.0.0.1:8081   (${PORT_NOTE})"
echo "  管理员账号  admin + $( [ -n "${ADMIN_PASSWORD:-}" ] && echo '$ADMIN_PASSWORD' || echo 'cat secrets/admin_password.txt' )"
if [ "$NO_OBSERVABILITY" != "1" ]; then
    echo "  Prometheus  http://127.0.0.1:9091      (仅回环，第 9 步的数据源)"
fi
echo "  下一步      PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast"
