#!/usr/bin/env bash
# Opt-in engine rescue: when the Docker named pipe is gone, launch Docker Desktop and wait until
# the engine answers, so "save the engine" is one command instead of a GUI hunt.
#
# Why this exists: on this machine both engine deaths were RESUME from sleep/hibernate
# (Kernel-Power 506/507, Kernel-Boot type 0x1). Resume does not run sign-in Run keys, so Docker's
# "start at login" entry never fires, and the WSL2 VM teardown kills the backend (exit 0x40010004).
# AC idle sleep is already 0 and the Run key already exists - neither setting helps a resume.
#
# Usage:
#   bash scripts/ensure-engine.sh                 # probe; launch + wait only if the pipe is gone
#   bash scripts/ensure-engine.sh --probe-only    # diagnose stale host port forwards; change nothing
#   ENSURE_ENGINE_WAIT=300 bash scripts/ensure-engine.sh
#   DOCKER_START_CMD='...' bash scripts/ensure-engine.sh   # override the launch (used by the stub test)
#
# Exit codes: 0 = engine answers (already up, or brought up); 1 = launch/wait failed.
# It never stops or restarts a running engine, and never touches volumes. After a rescue it
# recreates ONLY the services whose published forwards are actually stale, not the whole stack:
# a blanket force-recreate costs a cold start (empty caches, cold JIT) for forwards that were fine.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

WAIT="${ENSURE_ENGINE_WAIT:-180}"
MODE=rescue
[ "${1:-}" = "--probe-only" ] && MODE=probe
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# The services that publish host ports in the demo / observability form.
SERVICES=(admin prometheus)

probe() {
    timeout 10 docker version --format '{{.Server.Version}}' >/dev/null 2>&1
}

# Optional (ENSURE_ENGINE_VITE=1): keep the phone/dev path alive across a resume. The Vite dev proxy
# is not a service, so nothing restarts it after sleep/hibernate - which is exactly how the phone
# checklist URL died once. Off by default because a dev server is not something to start behind the
# user's back on every unlock.
start_vite_if_missing() {
    [ "${ENSURE_ENGINE_VITE:-0}" = 1 ] || return 0
    if timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/5173" 2>/dev/null; then
        echo "ensure-engine: vite dev proxy already listening on 5173"
        return 0
    fi
    echo "ensure-engine: starting the vite dev proxy on 5173"
    ( cd "$ROOT/web-admin" && NODE_EXTRA_CA_CERTS="$ROOT/secrets/tls/ca.pem" \
        VITE_PROXY_TARGET="${ENSURE_ENGINE_VITE_TARGET:-https://127.0.0.1:8081}" \
        nohup npm run dev > /tmp/seatflow-vite.log 2>&1 & )
    local i
    for i in $(seq 1 12); do
        sleep 5
        if timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/5173" 2>/dev/null; then
            echo "ensure-engine: vite dev proxy is up after ~$((i * 5))s"
            # The WLAN IPv4 changes between sessions, so print what Vite is actually serving rather
            # than trusting an address copied from an earlier run.
            sed 's/\x1b\[[0-9;]*m//g' /tmp/seatflow-vite.log 2>/dev/null | grep -a "Network:" | tail -2 | sed 's/^/ensure-engine:   /'
            return 0
        fi
    done
    echo "ensure-engine: WARNING - vite did not start; see /tmp/seatflow-vite.log" >&2
}

# Is one published mapping actually serving? A stale Docker forward accepts TCP then EOFs (TLS) or
# refuses outright, so a protocol-level probe is required - a bare TCP connect would call it alive.
# The -k on the TLS probe is deliberate: this checks the FORWARD, not trust; check-tls.sh owns trust.
forward_alive() { # ip port target
    local code host
    # Brackets are IPv6-only; https://[127.0.0.1]:8081 is a malformed URL (curl exit 3).
    case "$1" in
        *:*) host="[$1]" ;;
        *) host="$1" ;;
    esac
    case "$3" in
        443)
            code="$(curl -sk -m 5 -o /dev/null -w '%{http_code}' "https://$host:$2/healthz" 2>/dev/null)"
            [ "$code" = 200 ] ;;
        80|8080|9090)
            code="$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://$host:$2/" 2>/dev/null)"
            [ -n "$code" ] && [ "$code" != 000 ] ;;
        *)
            timeout 3 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null ;;
    esac
}

# Echo the names of services with at least one dead published mapping.
stale_services() {
    local svc target pairs hp ip port out=""
    for svc in "${SERVICES[@]}"; do
        while read -r target pairs; do
            [ -n "$target" ] || continue
            target="${target%%/*}"
            for hp in $pairs; do
                ip="${hp%:*}"; port="${hp##*:}"
                [ -n "$port" ] || continue
                [ -n "$ip" ] || ip=127.0.0.1
                if ! forward_alive "$ip" "$port" "$target"; then
                    out="$out$svc"$'\n'
                    break 2
                fi
            done
        done < <(docker inspect -f \
            '{{range $p, $conf := .HostConfig.PortBindings}}{{$p}} {{range $conf}}{{.HostIp}}:{{.HostPort}} {{end}}{{"\n"}}{{end}}' \
            "seatflow-$svc" 2>/dev/null)
    done
    printf '%s' "$out"
}

if [ "$MODE" = probe ]; then
    stale="$(stale_services)"
    if [ -n "$stale" ]; then
        echo "ensure-engine: stale forwards: $(printf '%s' "$stale" | tr '\n' ' ')"
    else
        echo "ensure-engine: all published forwards healthy"
    fi
    exit 0
fi

if probe; then
    echo "ensure-engine: engine already answers; nothing to do"
    start_vite_if_missing
    exit 0
fi

echo "ensure-engine: the Docker pipe is gone; launching Docker Desktop and waiting up to ${WAIT}s"
if [ -n "${DOCKER_START_CMD:-}" ]; then
    bash -c "$DOCKER_START_CMD" || { echo "ensure-engine: the override launch command failed" >&2; exit 1; }
else
    # ELECTRON_RUN_AS_NODE is inherited by children of Qoder/VS Code terminals and would make the
    # Electron app run as plain Node and exit immediately; clear it for the launch only.
    powershell -NoProfile -Command \
        "Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue; Start-Process -FilePath 'C:\Program Files\Docker\Docker\Docker Desktop.exe'" \
        || { echo "ensure-engine: could not launch Docker Desktop" >&2; exit 1; }
fi

elapsed=0
while [ "$elapsed" -lt "$WAIT" ]; do
    if probe; then
        echo "ensure-engine: engine answers after ~${elapsed}s"
        # A resume/teardown can leave Docker's host port forwards stale: the container's nginx is
        # healthy but 127.0.0.1:8081 accepts then EOFs and [::1]:8081 never listens (measured
        # 2026-11-10). Recreating rebuilds the forwards; `up -d` alone does not, because the service
        # definition did not change. Only recreate what is actually broken - a blanket recreate
        # throws away warm caches and JIT for forwards that were fine.
        files=(-f docker-compose.yml)
        [ -f secrets/tls/fullchain.pem ] && files+=(-f docker-compose.tls.yml)
        stale="$(stale_services)"
        if [ -n "$stale" ]; then
            mapfile -t svcs <<< "$stale"
            if timeout 300 docker compose "${files[@]}" up -d --force-recreate --no-deps "${svcs[@]}" >/dev/null 2>&1; then
                echo "ensure-engine: recreated only the stale services: ${svcs[*]}"
            else
                echo "ensure-engine: WARNING - could not recreate ${svcs[*]}; if ports misbehave run: bash scripts/up-demo.sh" >&2
            fi
        else
            echo "ensure-engine: published forwards are healthy; no recreate (warm state kept)"
        fi
        echo "ensure-engine: done; verify with: bash scripts/check-tls.sh"
        start_vite_if_missing
        exit 0
    fi
    sleep 5
    elapsed=$((elapsed + 5))
done

echo "ensure-engine: engine still silent after ${WAIT}s." >&2
echo "               check Docker Desktop's tray icon / %LOCALAPPDATA%\\Docker\\log\\host, or restart the machine." >&2
exit 1
