#!/usr/bin/env bash
# Wrapper the watchdog task runs: timestamped log + size-based rotation + the real rescue.
#
# Why: ensure-engine's own lines carry no timestamp, so after a resume the log could not answer
# "did the task fire at 18:03 or was that yesterday's manual run?" - exactly the question the
# watchdog exists to answer. Rotation keeps a long-lived task from growing the log without bound.
#
# Usage (normally only the scheduled task calls this):
#   bash scripts/engine-watchdog-run.sh
#   ENGINE_WATCHDOG_LOG=/tmp/x.log bash scripts/engine-watchdog-run.sh   # test override
#   ENGINE_WATCHDOG_MAX_BYTES=1048576
#
# Exit code is ensure-engine's, so the task history shows a failure the same way.
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAX_BYTES="${ENGINE_WATCHDOG_MAX_BYTES:-1048576}"

default_log() {
    local dir
    dir="$(cygpath -u "${TEMP:-/tmp}" 2>/dev/null || echo /tmp)"
    printf '%s/seatflow-engine-watchdog.log' "$dir"
}
LOG="${ENGINE_WATCHDOG_LOG:-$(default_log)}"
mkdir -p "$(dirname "$LOG")" 2>/dev/null

if [ -f "$LOG" ] && [ "$(wc -c <"$LOG" 2>/dev/null || echo 0)" -gt "$MAX_BYTES" ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null && echo "rotated: $(basename "$LOG") -> $(basename "$LOG").1 (previous kept, older dropped)"
fi

{
    echo "=== $(date '+%Y-%m-%d %H:%M:%S %z') watchdog run (ensure-engine) ==="
} >> "$LOG"
bash "$ROOT/scripts/ensure-engine.sh" >> "$LOG" 2>&1
rc=$?
echo "=== exit=$rc $(date '+%Y-%m-%d %H:%M:%S %z') ===" >> "$LOG"
exit "$rc"
