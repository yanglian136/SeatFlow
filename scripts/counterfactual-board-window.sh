#!/usr/bin/env bash
# Counterfactual for scripts/check-board-sql.sh's window adaptation, on the REAL stack: restart the
# app container with OVERVIEW_SNAPSHOT_SECONDS=0, then 60, then the shipped default, and run the gate
# in each state. Expect: 0 -> short spacing; 60 -> the "using 2 instead of 3" note; default -> 3 sweeps.
# Restarts the app container three times; run it when nothing else needs the stack.
#
# Opt-in: no gate runs this. The stub sibling (counterfactual-board-window-stub.sh) covers the same
# branches without Docker, for machines where the engine is down.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FILES=(-f docker-compose.yml)
[ -f secrets/tls/fullchain.pem ] && FILES+=(-f docker-compose.tls.yml)

wait_healthy() {
    local i st
    for i in $(seq 1 40); do
        st="$(docker inspect --format '{{.State.Health.Status}}' seatflow-app 2>/dev/null)"
        [ "$st" = "healthy" ] && { echo "app healthy after $i checks"; return 0; }
        sleep 3
    done
    echo "app never became healthy"; return 1
}

run_state() {
    local label="$1" value="$2"
    echo
    echo "=== $label (OVERVIEW_SNAPSHOT_SECONDS=${value:-<default>}) ==="
    if [ -n "$value" ]; then
        OVERVIEW_SNAPSHOT_SECONDS="$value" docker compose "${FILES[@]}" up -d app 2>&1 | tail -2
    else
        docker compose "${FILES[@]}" up -d app 2>&1 | tail -2
    fi
    wait_healthy || return 1
    bash scripts/check-board-sql.sh
    echo "check rc=$?"
}

run_state "folding off" 0
run_state "big window" 60
run_state "shipped default" ""
