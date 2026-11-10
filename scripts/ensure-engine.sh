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
#   ENSURE_ENGINE_WAIT=300 bash scripts/ensure-engine.sh
#   DOCKER_START_CMD='...' bash scripts/ensure-engine.sh   # override the launch (used by the stub test)
#
# Exit codes: 0 = engine answers (already up, or brought up); 1 = launch/wait failed.
# It never stops or restarts a running engine, and never touches containers or volumes.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

WAIT="${ENSURE_ENGINE_WAIT:-180}"

probe() {
    timeout 10 docker version --format '{{.Server.Version}}' >/dev/null 2>&1
}

if probe; then
    echo "ensure-engine: engine already answers; nothing to do"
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
        # A resume/teardown leaves Docker's host port forwards stale: the container's nginx is
        # healthy but 127.0.0.1:8081 accepts then EOFs and [::1]:8081 never listens (measured
        # 2026-11-10). Recreating the containers makes Docker rebuild the forwards; `up -d` alone
        # does not, because the service definition did not change.
        files=(-f docker-compose.yml)
        [ -f secrets/tls/fullchain.pem ] && files+=(-f docker-compose.tls.yml)
        if timeout 300 docker compose "${files[@]}" up -d --force-recreate --no-deps >/dev/null 2>&1; then
            echo "ensure-engine: recreated the stack so stale port forwards are rebuilt"
        else
            echo "ensure-engine: WARNING - could not recreate the stack; if ports misbehave run: bash scripts/up-demo.sh" >&2
        fi
        echo "ensure-engine: done; verify with: bash scripts/check-tls.sh"
        exit 0
    fi
    sleep 5
    elapsed=$((elapsed + 5))
done

echo "ensure-engine: engine still silent after ${WAIT}s." >&2
echo "               check Docker Desktop's tray icon / %LOCALAPPDATA%\\Docker\\log\\host, or restart the machine." >&2
exit 1
