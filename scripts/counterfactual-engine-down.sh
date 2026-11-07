#!/usr/bin/env bash
# Counterfactual for verify-release.sh's engine-down收尾: extract add_result/run_step/finish/
# compose_files verbatim from the real script, override docker_alive with a marker file, and drive a
# fake stage list where the third stage "kills the engine". No real Docker involved, so this is safe
# to run anywhere. Asserts the summary keeps completed stages, marks later ones SKIP engine down,
# prints the restore command, and exits 1.
#
# Opt-in: no gate runs this. Run it after touching run_step/finish in verify-release.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
H="$(mktemp)"
MARKER="$(mktemp -u)"
trap 'rm -f "$H" "$MARKER"' EXIT

awk '
    /^(add_result|run_step|finish|compose_files)\(\) \{/ { grab = 1 }
    grab { print }
    grab && /^\}/ { grab = 0; print "" }
' scripts/verify-release.sh >"$H"

cat >>"$H" <<DRV
ENGINE_DOWN=0
FAILED_STAGE=""
MARKER="$MARKER"
rm -f "\$MARKER"
docker_alive() { [ -f "\$MARKER" ] && return 1 || return 0; }
SECRETS=secrets
stage_ok() { return 0; }
stage_die() { touch "\$MARKER"; return 1; }
START_MS=\$(date +%s)
run_step "static checks (secrets + compose)" stage_ok
run_step "unit tests" stage_ok
run_step "image build" stage_die
run_step "deploy + health" stage_ok
run_step "container smoke" stage_ok
if [ "\$ENGINE_DOWN" -eq 1 ]; then
    finish 1 "engine down during \$FAILED_STAGE"
fi
finish 0
DRV

OUT="$(bash "$H" 2>&1)"
rc=$?
echo "$OUT"
FAILED=0
check() {
    if printf '%s\n' "$OUT" | grep -qE "$1"; then
        echo "ok:   $2"
    else
        echo "FAIL: $2"
        FAILED=1
    fi
}
check "image build +FAIL" "the dying stage is recorded FAIL"
check "deploy \+ health +SKIP +engine down" "later stages are SKIP engine down, not missing"
check "docker compose -f docker-compose.yml.*up -d" "the restore command is printed"
check "RELEASE VERIFY: FAIL.*engine down during image build" "the failure reason names the stage"
[ "$rc" -eq 1 ] || { echo "FAIL: harness exit code $rc, expected 1"; FAILED=1; }
rm -f "$MARKER"
if [ "$FAILED" -ne 0 ]; then
    echo "engine-down counterfactual FAILED"
    exit 1
fi
echo "engine-down counterfactual OK"
