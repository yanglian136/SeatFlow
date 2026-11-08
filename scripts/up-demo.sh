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
# The engine has wedged repeatedly on this machine during image work, and `docker compose up` then
# hangs forever instead of failing. Every engine-bound call is timeboxed.
COMPOSE_TIMEOUT="${COMPOSE_TIMEOUT:-600}"

compose_up() {
    local label="$1"; shift
    local rc
    timeout "$COMPOSE_TIMEOUT" docker compose "$@"
    rc=$?
    if [ "$rc" -eq 124 ]; then
        echo "up-demo: TIMEOUT after ${COMPOSE_TIMEOUT}s: $label" >&2
        if ! timeout "$PROBE_TIMEOUT" docker version --format '{{.Server.Version}}' >/dev/null 2>&1; then
            echo "up-demo: the Docker engine stopped answering during '$label'; restart Docker Desktop" >&2
        fi
        return 1
    fi
    [ "$rc" -eq 0 ] || echo "up-demo: FAILED ($rc): $label" >&2
    return "$rc"
}

wait_scraped() {
    # wait_scraped <url> -> success once Prometheus reports the smoke scale label. Two reasons it
    # may not answer yet: the recreated container still has to load its config, and the label only
    # becomes queryable after the first successful scrape of the app. Matching on the *value* (not
    # the word "scale") is deliberate - /api/v1/label/scale/values returns values, not key names.
    local url="$1" i body
    for i in $(seq 1 "${SCRAPE_WAIT_TRIES:-20}"); do
        body="$(timeout 10 curl -s "$url" 2>/dev/null || true)"
        case "$body" in *'"smoke"'*) return 0 ;; esac
        sleep 3
    done
    return 1
}

if ! timeout "$PROBE_TIMEOUT" docker version --format '{{.Server.Version}}' >/dev/null 2>&1; then
    echo "up-demo: the Docker engine is not answering; start/restart Docker Desktop and try again" >&2
    exit 1
fi

if [ ! -f "$SECRETS/admin_password.container.txt" ]; then
    echo "up-demo: no secrets yet, generating them"
    bash scripts/init-secrets.sh || { echo "up-demo: init-secrets failed" >&2; exit 1; }
fi

# Compose answers a missing secret with something like "secret admin_password not found", which
# names the secret but not the file or the reason. check-secrets.sh already walks every file
# docker-compose.yml references, so run that gate first: one line of text here instead of a Docker
# error after the images have already been pulled.
bash scripts/check-secrets.sh || {
    echo "up-demo: the secret gate failed; fix each FAIL above before bringing the stack up" >&2
    exit 1
}

# The demo host wants `cat secrets/admin_password.container.txt` to be the login credential at every
# moment, which is only true if seeding does not also mark the account as "must change on first
# login" (that change rotates and rewrites the file). Opt in here; the application default stays
# true, so a production deployment that never sets this variable keeps forcing the change.
export ADMIN_FORCE_PASSWORD_CHANGE="${ADMIN_FORCE_PASSWORD_CHANGE:-false}"

FILES=(-f docker-compose.yml)
TLS_REISSUED=0
if [ "${TLS_DISABLE:-0}" = 1 ]; then
    echo "up-demo: TLS_DISABLE=1 - the gateway will publish plaintext HTTP on 8081" >&2
    SCHEME="http"; PORT_NOTE="8081 -> 80 (明文，仅本机验收)"
else
    # Bring the certificate up to date before the gateway is created, not after somebody notices the
    # browser will not open the page. The leaf that shipped with this stack expired on 2026-11-01 and
    # had no subjectAltName; a lapsed certificate is a hard block, not a dismissible warning.
    # gen-tls.sh is idempotent: it reissues only when the leaf is missing, unchained, SAN-less or
    # inside the renewal floor, so a healthy stack prints "nothing to do".
    GEN_TLS_OUT="$(bash scripts/gen-tls.sh 2>&1)"
    GEN_TLS_RC=$?
    printf '%s\n' "$GEN_TLS_OUT" | grep -vE '^Next steps:|^  docker compose|^  curl |^  certutil|^One-time|^$'
    if [ "$GEN_TLS_RC" -ne 0 ]; then
        echo "up-demo: the TLS material is unusable, so the gateway would publish a certificate no browser accepts." >&2
        echo "           fix it, or opt out with: TLS_DISABLE=1 bash scripts/up-demo.sh" >&2
        exit 1
    fi
    printf '%s\n' "$GEN_TLS_OUT" | grep -q 'wrote secrets/tls/fullchain.pem' && TLS_REISSUED=1
    FILES+=(-f docker-compose.tls.yml)
    SCHEME="https"; PORT_NOTE="8081 -> 443 (本地 CA 签发的证书，含 SAN)"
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
compose_up "start mysql/redis" "${FILES[@]}" up -d mysql redis || exit 1
wait_healthy seatflow-mysql || exit 1

# Re-assert the app account's password from the secret the container itself mounts. A volume is
# initialised once, so rotating secrets/mysql_password.txt afterwards leaves the server holding the
# old value while every new container gets the new one - the app then dies in Hikari with
# "Access denied for user 'seatflow'" and the health wait times out. Reading the secret in-container
# (not from the host) also means we align to what the server was given, exactly like migrate-db.sh.
compose_reassert_app_user() {
    timeout "$COMPOSE_TIMEOUT" docker exec -i seatflow-mysql sh -s <<'EOS'
P=$(cat /run/secrets/mysql_password)
R=$(cat /run/secrets/mysql_root_password)
# The client's "Using a password" warning must not decide the exit status: under pipefail a
# filtering grep returns 1 when mysql printed nothing, which reads as "the ALTER failed".
if mysql -uroot -p"$R" -e "CREATE USER IF NOT EXISTS 'seatflow'@'%'; ALTER USER 'seatflow'@'%' IDENTIFIED BY '$P'; GRANT ALL PRIVILEGES ON \`seatflow\`.* TO 'seatflow'@'%'; FLUSH PRIVILEGES;" 2>/tmp/reassert.err; then
    exit 0
fi
echo "re-assert failed:" >&2
grep -vi 'using a password' /tmp/reassert.err >&2 || true
exit 1
EOS
}
if compose_reassert_app_user; then
    echo "up-demo: app account password aligned with the mounted secret"
else
    echo "up-demo: WARNING - could not re-assert the 'seatflow' account; the app may fail to start" >&2
fi

bash scripts/migrate-db.sh || exit 1
compose_up "up -d (all services)" "${FILES[@]}" up -d || exit 1

if [ "$TLS_REISSUED" = 1 ]; then
    # `up -d` compares the service definition, not the contents of a bind-mounted file, and a
    # single-file mount keeps the inode it opened at create time - so a renewed certificate stays
    # unpublished until the container is recreated. Same reason prometheus is recreated below.
    compose_up "recreate admin (new certificate)" "${FILES[@]}" up -d --force-recreate --no-deps admin || exit 1
fi

for c in seatflow-mysql seatflow-redis seatflow-app seatflow-admin; do
    wait_healthy "$c" || exit 1
done

if [ "$SCHEME" = https ]; then
    # The one place the stack is checked the way a browser checks it: chain to the local CA, SAN for
    # the address that gets typed, lifetime, and a real request over the encrypted connection. Every
    # other script here reaches 8081 with verification switched off, which is exactly how the 2026
    # -11-01 expiry stayed hidden behind a green gate for a week.
    if ! TLS_CHECK_OUT="$(bash scripts/check-tls.sh 2>&1)"; then
        printf '%s\n' "$TLS_CHECK_OUT" >&2
        echo "up-demo: the stack is up but its TLS does not verify - fix the FAIL lines above" >&2
        echo "           (this is what makes the browser refuse https://127.0.0.1:8081)" >&2
        exit 1
    fi
    echo "up-demo: gateway TLS verifies against secrets/tls/ca.pem (chain, SAN, lifetime, request)"
fi
if [ "$NO_OBSERVABILITY" != "1" ]; then
    # `up -d` compares the service definition, not the contents of a bind-mounted config file, so
    # editing monitoring/prometheus.yml leaves a running Prometheus serving the old scrape targets.
    # perf-snapshot.sh reads only scale="smoke" series, which is exactly the kind of change that
    # would then idle in step 9 - recreate the container so the file on disk is the file in use.
    compose_up "recreate prometheus" "${FILES[@]}" up -d --force-recreate prometheus || exit 1
    wait_healthy seatflow-prometheus || echo "up-demo: prometheus is not healthy; step 9 will report SKIP"
    # This script exists so step 9 has data. Finish by proving it: the recreated Prometheus must
    # actually expose the scale-labelled series that perf-snapshot.sh filters on. Anything less and
    # the gate reports SKIP for a reason nobody looks for again.
    PROM_URL="${PROM_URL:-http://127.0.0.1:9091}"
    if wait_scraped "$PROM_URL/api/v1/label/scale/values"; then
        echo "up-demo: Prometheus exposes the scale labels - step 9 has a data source"
    else
        echo "up-demo: WARNING - Prometheus answers but exposes no scale labels." >&2
        echo "           step 9 will idle on an empty window. Check:" >&2
        echo "             curl -s $PROM_URL/api/v1/targets | grep -o '\"instance\":\"[^\"]*\"'" >&2
        echo "             docker logs --tail 30 seatflow-prometheus" >&2
    fi
fi

echo
echo "up-demo: stack is up"
echo "  管理端      ${SCHEME}://127.0.0.1:8081   (${PORT_NOTE})"
if [ "$SCHEME" = https ]; then
    echo "  证书体检    bash scripts/check-tls.sh      (按浏览器的方式验证，不是 curl -k)"
    echo "  去掉告警    certutil -user -addstore -f secrets/tls/ca.pem   (每台机器一次)"
fi
echo "  管理员账号  admin + $( [ -n "${ADMIN_PASSWORD:-}" ] && echo '$ADMIN_PASSWORD' || echo 'cat secrets/admin_password.container.txt' )"
echo "  首登改密    ADMIN_FORCE_PASSWORD_CHANGE=$ADMIN_FORCE_PASSWORD_CHANGE (演示栈跳过，好让上面那行一直是真话；产品默认 true)"
if [ "$NO_OBSERVABILITY" != "1" ]; then
    echo "  Prometheus  http://127.0.0.1:9091      (仅回环，第 9 步的数据源)"
fi
echo "  下一步      PERF_SNAPSHOT=1 bash scripts/verify-release.sh --fast"
