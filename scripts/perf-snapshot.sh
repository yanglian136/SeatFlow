#!/usr/bin/env bash
# Performance snapshot with a red/green budget check, read from Prometheus.
#
# Functional regressions already have a gate; this is the same idea for latency: every run writes
# a machine-readable snapshot and compares it against the previous one, so "P95 got worse" is a
# failing command rather than someone noticing in a dashboard weeks later.
#
# Usage:
#   bash scripts/perf-snapshot.sh                                  # needs the observability overlay
#   PROM_URL=http://127.0.0.1:9091 WINDOW=10m bash scripts/perf-snapshot.sh
#   P95_BUDGET_MS=200 bash scripts/perf-snapshot.sh                # tighten every uri
#   URIS="/api/users/me" bash scripts/perf-snapshot.sh             # narrow the set
#
# Exit codes: 0 = nothing over budget and no regression; 1 = budget breach or >PCT regression;
#             2 = Prometheus unreachable or every uri had no samples in the window (no verdict).
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROM="${PROM_URL:-http://127.0.0.1:9091}"
WINDOW="${WINDOW:-5m}"
BUDGET_DEFAULT="${P95_BUDGET_MS:-500}"
REGRESSION_PCT="${P95_REGRESSION_PCT:-20}"
# An array, not a space-separated string: unquoted expansion of "/api/rooms/{roomId}/slots ..."
# lets bash brace-expand the list and silently corrupts two entries.
URIS_DEFAULT=("/api/users/me" "/api/rooms/{roomId}/slots" "/api/reservations" "/api/auth/login")
if [ -n "${URIS:-}" ]; then
    URIS_ARRAY=()
    for u in $URIS; do URIS_ARRAY+=("$u"); done
else
    URIS_ARRAY=("${URIS_DEFAULT[@]}")
fi
REPORT_DIR="$ROOT/docs/test-reports"
TSV="$REPORT_DIR/perf-snapshot.tsv"
MD="$REPORT_DIR/perf-snapshot.md"

if ! timeout 20 curl -s -o /dev/null "$PROM/-/ready"; then
    echo "perf: Prometheus is not reachable at $PROM" >&2
    echo "      start it with: docker compose -f docker-compose.yml -f docker-compose.observability.yml up -d prometheus" >&2
    exit 2
fi

# PromQL needs the labels percent-encoded; curl's own encoders mangle the query differently
# depending on how it is passed, so the encoding is done explicitly here.
encode_query() {
    printf '%s' "$1" | sed 's/ /%20/g; s/{/%7B/g; s/}/%7D/g; s/"/%22/g; s/(/%28/g; s/)/%29/g; s/,/%2C/g; s/\[/%5B/g; s/\]/%5D/g'
}

p95_seconds() {
    # p95_seconds <uri> -> the raw instant-vector value, which may be NaN
    local query enc body
    query="histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{uri=\"$1\"}[$WINDOW])))"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

samples_in_window() {
    local query enc body
    query="sum(http_server_requests_seconds_count{uri=\"$1\"}) - sum(http_server_requests_seconds_count{uri=\"$1\"} offset ${WINDOW} <= ${WINDOW})"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

previous_ms() {
    [ -f "$TSV" ] || return 0
    awk -F '\t' -v uri="$1" '$1 == uri { print $2 }' "$TSV" | head -1
}

budget_for() {
    case "$1" in
        /api/reservations) printf '%s' "${P95_BUDGET_RESERVATIONS_MS:-$BUDGET_DEFAULT}" ;;
        *) printf '%s' "$BUDGET_DEFAULT" ;;
    esac
}

# Unmatched paths (404/405) are recorded by micrometer under uri="UNKNOWN". That is how a frontend
# calling the wrong verb shows up - e.g. GET /api/reservations is not an endpoint, it is a 405.
unknown_count() {
    local query enc body
    query="sum(increase(http_server_requests_seconds_count{uri=\"UNKNOWN\"}[$WINDOW]))"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

ROWS=""
FAILURES=0
SKIPPED=0
MEASURED=0
for uri in "${URIS_ARRAY[@]}"; do
    raw="$(p95_seconds "$uri")"
    budget="$(budget_for "$uri")"
    prev="$(previous_ms "$uri")"
    if [ -z "$raw" ] || [ "$raw" = "NaN" ]; then
        SKIPPED=$((SKIPPED + 1))
        # Do not lose the regression baseline just because this window happened to be quiet:
        # carry the last measured value forward, labelled as such.
        if [ -n "$prev" ] && [ "$prev" != "NaN" ]; then
            ROWS="$ROWS$uri	$prev	$budget	SKIP	carried forward from the previous snapshot (no samples in ${WINDOW})"$'\n'
        else
            ROWS="$ROWS$uri	NaN	$budget	SKIP	no samples in ${WINDOW}"$'\n'
        fi
        continue
    fi
    MEASURED=$((MEASURED + 1))
    ms="$(awk -v s="$raw" 'BEGIN { printf "%.1f", s * 1000 }')"
    status="PASS"
    detail="budget ${budget}ms"
    if awk -v a="$ms" -v b="$budget" 'BEGIN { exit !(a > b) }'; then
        status="FAIL"
        detail="over budget ${budget}ms"
        FAILURES=$((FAILURES + 1))
    fi
    if [ -n "$prev" ] && [ "$prev" != "NaN" ]; then
        delta="$(awk -v a="$ms" -v b="$prev" 'BEGIN { if (b <= 0) { print "n/a" } else { printf "%+.1f", (a - b) * 100 / b } }')"
        detail="$detail, previous ${prev}ms (${delta}%)"
        if [ "$delta" != "n/a" ] && awk -v d="$delta" -v p="$REGRESSION_PCT" 'BEGIN { exit !(d > p) }'; then
            status="FAIL"
            detail="$detail, regression over ${REGRESSION_PCT}%"
            FAILURES=$((FAILURES + 1))
        fi
    fi
    ROWS="$ROWS$uri	$ms	$budget	$status	$detail"$'\n'
done

UNKNOWN="$(unknown_count)"
UNKNOWN_NOTE="无"
if [ -n "$UNKNOWN" ] && [ "$UNKNOWN" != "0" ] && [ "$UNKNOWN" != "NaN" ]; then
    UNKNOWN_NOTE="$(awk -v n="$UNKNOWN" 'BEGIN { printf "%.0f", n }') 次请求落到 uri=UNKNOWN（404/405 或路径/方法写错），窗口 ${WINDOW}"
    # A frontend calling the wrong verb is invisible until someone reads the docs; UNKNOWN_STRICT=1
    # turns it into a failing check for CI use. Off by default so a stray probe does not redden a
    # release run.
    if [ "${UNKNOWN_STRICT:-0}" = "1" ]; then
        FAILURES=$((FAILURES + 1))
        UNKNOWN_NOTE="$UNKNOWN_NOTE - UNKNOWN_STRICT=1，按失败计"
    fi
fi

VERDICT="PASS"
if [ "$MEASURED" -eq 0 ]; then
    VERDICT="NO DATA"
elif [ "$FAILURES" -gt 0 ]; then
    VERDICT="FAIL"
fi

mkdir -p "$REPORT_DIR"
if [ "$MEASURED" -eq 0 ]; then
    # Nothing new was measured. Overwriting the tsv here would replace the regression baseline
    # with NaN rows, so a quiet window would silently erase the history the next run compares to.
    printf 'perf snapshot: NO DATA - keeping the previous baseline untouched (%s)\n' "$TSV"
    echo "uri=UNKNOWN: $UNKNOWN_NOTE"
    echo "run the smoke first to create traffic: bash scripts/smoke-container.sh"
    exit 2
fi

printf 'uri\tp95_ms\tbudget_ms\tstatus\tnote\n' > "$TSV"
printf '%s' "$ROWS" >> "$TSV"

{
    printf '# 性能快照（Prometheus P95）\n\n'
    printf -- '- 生成时间：%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
    printf -- '- 数据源：`%s`，`rate()` 窗口 `%s`，回归阈值 `%s%%`\n' "$PROM" "$WINDOW" "$REGRESSION_PCT"
    printf -- '- 判定：**%s**（超预算或回退 %d 项，无样本 %d 项）\n\n' "$VERDICT" "$FAILURES" "$SKIPPED"
    printf '| uri | P95 (ms) | 预算 (ms) | 结果 | 说明 |\n| --- | --- | --- | --- | --- |\n'
    printf '%s' "$ROWS" | while IFS=$'\t' read -r uri ms budget status detail; do
        [ -z "$uri" ] && continue
        printf '| `%s` | %s | %s | %s | %s |\n' "$uri" "$ms" "$budget" "$status" "$detail"
    done
    printf '\n未匹配路径：`uri=UNKNOWN` 计数 %s。\n' "$UNKNOWN_NOTE"
    printf '\n机器可读副本：`docs/test-reports/perf-snapshot.tsv`（下一轮用它做回归比对）。\n'
    printf '\n注意：`rate()` 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`，这类 uri 会沿用上一轮的\n'
    printf '数值并标注 carried forward；整轮都没有样本时本脚本不覆盖基线，直接以退出码 2 结束。\n'
} > "$MD"

printf '%s' "$ROWS"
echo "perf snapshot: $VERDICT (measured=$MEASURED skipped=$SKIPPED breaches=$FAILURES)"
echo "uri=UNKNOWN: $UNKNOWN_NOTE"
echo "wrote: docs/test-reports/perf-snapshot.md and perf-snapshot.tsv"

if [ "$MEASURED" -eq 0 ]; then
    exit 2
fi
[ "$FAILURES" -eq 0 ] || exit 1
exit 0
