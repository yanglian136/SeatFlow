#!/usr/bin/env bash
# Stub-environment test of check-board-sql.sh's window adaptation. NOT a real-stack measurement:
# `docker`, `curl` and `sleep` are stubs, so this proves the script's own arithmetic (gap from the
# reported window, sweep count above 45 s, the gauge-missing fallback, and that the per-sweep rules
# still pass with 2 samples) in seconds instead of minutes. The real-stack sibling is
# counterfactual-board-window.sh.
#
# Opt-in: no gate runs this. Assertions below make it a test, not a demo: wrong branch = exit 1.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
S="$(mktemp -d)"
trap 'rm -rf "$S"' EXIT
mkdir -p "$S/bin"

cat >"$S/bin/docker" <<'STUB'
#!/usr/bin/env bash
S="$(cd "$(dirname "$0")/.." && pwd)"
case "$3" in
  seatflow-app)
    if [ "${STUB_NOGAUGE:-0}" != "1" ]; then
      printf 'seatflow_overview_snapshot_window_seconds{application="seatflow",} %s.0\n' "${STUB_WINDOW:-35}"
    fi
    ;;
  seatflow-mysql)
    if printf '%s' "$6" | grep -q 'SELECT 1'; then echo 1; exit 0; fi
    cat >/dev/null   # the SQL file arrives on stdin
    n=0; [ -f "$S/calls" ] && n="$(cat "$S/calls")"
    reads=0; [ -f "$S/reads" ] && reads="$(cat "$S/reads")"
    reads=$((reads + 1)); echo "$reads" >"$S/reads"
    if [ "$reads" -eq 1 ]; then
      cat "$S/before.txt"
    else
      awk -v n="$n" '{ if (index($0, "FROM `room` WHERE ( STATUS") || index($0, "`room_id` IN (...)")) $1 += n; print }' "$S/before.txt"
    fi
    ;;
esac
STUB

cat >"$S/bin/curl" <<'STUB'
#!/usr/bin/env bash
S="$(cd "$(dirname "$0")/.." && pwd)"
n=0; [ -f "$S/calls" ] && n="$(cat "$S/calls")"
echo $((n + 1)) >"$S/calls"
exit 0
STUB

cat >"$S/bin/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$S/bin/docker" "$S/bin/curl" "$S/bin/sleep"

cat >"$S/before.txt" <<'DIG'
100	SELECT `id` , NAME , `location` FROM `room` WHERE ( STATUS = ? ) ORDER BY `id` ASC
100	SELECT `id` , `room_id` FROM `time_slot` WHERE ( `room_id` IN (...) AND `slot_date` = ? ) ORDER BY `room_id` ASC , `start_time` ASC
50	SELECT `id` , `room_id` FROM `time_slot` WHERE ( `room_id` = ? AND `slot_date` = ? ) ORDER BY `start_time` ASC
50	SELECT `id` , NAME FROM `room` WHERE `id` = ?
DIG

FAILED=0
expect() {
    # expect <label> <grep pattern> [NAME=VALUE...]
    local label="$1" pattern="$2"; shift 2
    rm -f "$S/calls" "$S/reads"
    local out
    out="$(env "$@" PATH="$S/bin:$PATH" bash scripts/check-board-sql.sh 2>&1)"
    if printf '%s\n' "$out" | grep -qE "$pattern" && printf '%s\n' "$out" | grep -q "Board SQL gate OK."; then
        echo "ok:   $label"
    else
        echo "FAIL: $label (wanted /$pattern/ and a green gate)"
        printf '%s\n' "$out" | sed 's/^/        /'
        FAILED=1
    fi
}

expect "window 0 -> 5s spacing, 3 sweeps" "3 sweeps of /api/public/overview, 5s apart \(window 0s from the running app's gauge\)" STUB_WINDOW=0
expect "window 60 -> downshift note + 2 sweeps" "using 2 instead of 3" STUB_WINDOW=60
expect "window 35 -> 3 sweeps at 40s" "3 sweeps of /api/public/overview, 40s apart" STUB_WINDOW=35
expect "gauge missing -> falls back to the file and says so" "from src/main/resources/application.yml" STUB_NOGAUGE=1

if [ "$FAILED" -ne 0 ]; then
    echo "board-window stub counterfactual FAILED"
    exit 1
fi
echo "board-window stub counterfactual OK (4 branches)"
