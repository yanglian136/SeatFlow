#!/usr/bin/env bash
# Counterfactual for scripts/ensure-engine.sh, with a stub docker so no real engine is touched.
#
#   1. pipe gone + a launch command that "fixes" it  -> rc 0, and the launch really ran
#   2. pipe already answering                        -> rc 0, launch NOT run
#   3. pipe gone + a launch command that does nothing-> rc 1 after the (short) wait
#
# The stub `docker version` succeeds only while a marker file exists, which is what lets case 1
# prove the wait loop actually re-probes instead of returning once.
#
# Opt-in: no gate runs this. ASCII only.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<EOF
#!/usr/bin/env bash
# stub: only "version" is used by ensure-engine.sh
if [ "\${1:-}" = "version" ] && [ -f "$TMP/marker" ]; then
    echo "29.9.2-stub"
    exit 0
fi
exit 1
EOF
chmod +x "$TMP/bin/docker"

FAILED=0
run_case() {
    local label="$1" want="$2" start="$3" wait="$4" out rc
    rm -f "$TMP/marker" "$TMP/launched"
    out="$(PATH="$TMP/bin:$PATH" DOCKER_START_CMD="$start" ENSURE_ENGINE_WAIT="$wait" \
        bash scripts/ensure-engine.sh 2>&1)"
    rc=$?
    if [ "$rc" -ne "$want" ]; then
        echo "BAD:  $label -> rc=$rc, wanted $want" >&2
        printf '%s\n' "$out" | sed 's/^/        /' >&2
        FAILED=1
        return
    fi
    echo "ok:   $label -> rc=$rc"
}

echo "=== 1. pipe gone, launch creates the marker ==="
run_case "rescue succeeds" 0 "touch $TMP/marker" 30
[ -f "$TMP/marker" ] || { echo "BAD:  the launch command never ran" >&2; FAILED=1; }

echo
echo "=== 2. pipe already answering, launch must NOT run ==="
touch "$TMP/marker"
out="$(PATH="$TMP/bin:$PATH" DOCKER_START_CMD="touch $TMP/launched" ENSURE_ENGINE_WAIT=10 \
    bash scripts/ensure-engine.sh 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -f "$TMP/launched" ] && printf '%s' "$out" | grep -q "already answers"; then
    echo "ok:   already-up path skips the launch"
else
    echo "BAD:  already-up path rc=$rc launched=$([ -f "$TMP/launched" ] && echo yes || echo no): $out" >&2
    FAILED=1
fi

echo
echo "=== 3. pipe gone, launch does nothing -> rc 1 after the wait ==="
run_case "rescue times out" 1 "true" 6

if [ "$FAILED" -ne 0 ]; then
    echo
    echo "counterfactual-ensure-engine: FAILED" >&2
    exit 1
fi
echo
echo "counterfactual-ensure-engine: rescue, no-op and timeout paths all behave"
