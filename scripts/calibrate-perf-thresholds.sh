#!/usr/bin/env bash
# What do the thresholds in this repo actually have to be? This answers with the recorded data
# instead of with intuition, and says out loud when the data is too thin to answer.
#
#   bash scripts/calibrate-perf-thresholds.sh
#
# Two numbers get calibrated:
#   * JMETER_REGRESSION_PCT - how much run-to-run P95 noise a load run has before a jump is real;
#   * MIN_SAMPLES            - how many requests a Prometheus window needs before its P95 estimate
#                              is stable enough to compare with another window.
#
# Exit code is always 0 unless the input files are missing: this reports, it does not gate. A gate
# that fails because history is short would just train people to set the flag off.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CSV="$ROOT/docs/test-reports/perf-history.csv"
TSV="$ROOT/docs/test-reports/perf-snapshot.tsv"
PROM="${PROM_URL:-http://127.0.0.1:9091}"
WINDOW="${WINDOW:-15m}"

[ -f "$CSV" ] || { echo "missing $CSV - run scripts/run-jmeter.sh first" >&2; exit 1; }

encode_query() {
    printf '%s' "$1" | sed 's/ /%20/g; s/{/%7B/g; s/}/%7D/g; s/"/%22/g; s/(/%28/g; s/)/%29/g; s/,/%2C/g; s/\[/%5B/g; s/\]/%5D/g'
}

prom_query() {
    local enc body
    enc="$(encode_query "$1")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc" 2>/dev/null)" || return 1
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

echo "== load-run noise (docs/test-reports/perf-history.csv) =="
# Group by threads/capacity, then compare each run with its group median. Two runs per group give a
# median that is the mean of the two, so the spread reported here is a lower bound on real noise:
# with n=2 you cannot see a bad outlier, and the numbers below say exactly how many rows back them.
awk -F ',' '
    NR > 1 && $2 != "" {
        key = $2 "x" $3
        n[key]++
        v[key, n[key]] = $7 + 0
    }
    END {
        groups = 0
        thin = 0
        worst_med = 0
        worst_pair = 0
        for (key in n) {
            count = n[key]
            groups++
            if (thin == 0 || count < thin) thin = count
            for (i = 1; i <= count; i++) sorted[i] = v[key, i]
            for (i = 2; i <= count; i++) {
                x = sorted[i]; j = i - 1
                while (j >= 1 && sorted[j] > x) { sorted[j + 1] = sorted[j]; j-- }
                sorted[j + 1] = x
            }
            med = (count % 2) ? sorted[(count + 1) / 2] : (sorted[count / 2] + sorted[count / 2 + 1]) / 2
            worst = 0
            for (i = 1; i <= count; i++) {
                d = (sorted[i] - med) * 100 / med
                if (d < 0) d = -d
                if (d > worst) worst = d
            }
            # The pairwise spread is what a "compare with the previous run" rule actually sees, so
            # it is roughly twice the deviation from a two-element median. Report both.
            pair = 0
            for (i = 1; i < count; i++) {
                d = (sorted[count] - sorted[i]) * 100 / sorted[i]
                if (d > pair) pair = d
            }
            printf "  group %s: rows=%d median=%.0fms  dev-from-median<=%.1f%%  pairwise<=%.1f%%\n", \
                key, count, med, worst, pair
            if (worst > worst_med) worst_med = worst
            if (pair > worst_pair) worst_pair = pair
        }
        if (groups == 0) { print "  no rows yet"; exit }
        printf "  ---\n"
        printf "  groups=%d, thinnest group has %d row(s)\n", groups, thin
        printf "  observed noise: <=%.1f%% from median, <=%.1f%% run-to-run\n", worst_med, worst_pair
        printf "  a run-to-run threshold should sit at least 2x above the pairwise band\n"
        printf "  (n<=2 per group cannot see an outlier, so treat these as floors, not peaks)\n"
    }
' "$CSV"

echo
echo "current JMETER_REGRESSION_PCT default: 20   (scripts/run-jmeter.sh)"
echo "current MIN_SAMPLES default:           20   (scripts/perf-snapshot.sh)"

echo
echo "== snapshot sample counts (Prometheus, window $WINDOW) =="
if ! timeout 10 curl -s -o /dev/null "$PROM/-/ready" 2>/dev/null; then
    echo "  Prometheus is not reachable at $PROM - skipped."
    echo "  Start the demo stack with: bash scripts/up-demo.sh"
else
    printf '  %-28s %10s %10s\n' "uri" "samples" "p95_ms"
    for uri in "/api/users/me" "/api/rooms/{id}/slots" "/api/reservations" "/api/auth/login"; do
        cnt="$(prom_query "sum(increase(http_server_requests_seconds_count{uri=\"$uri\"}[$WINDOW]))")"
        p95="$(prom_query "histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{uri=\"$uri\"}[$WINDOW])))")"
        # increase() extrapolates, so it answers with 2.0830 for three requests; the count is what
        # matters here, not the fraction.
        printf '  %-28s %10s %10s\n' "$uri" \
            "$(awk -v c="$cnt" 'BEGIN { if (c == "" || c != c + 0) { print "n/a" } else { printf "%.0f", c } }')" \
            "$(awk -v s="$p95" 'BEGIN { if (s == "" || s != s + 0) { print "n/a" } else { printf "%.1f", s * 1000 } }')"
    done
    echo
    echo "  Read this together with the note in perf-snapshot.sh: a smoke run produces single-digit"
    echo "  counts per uri, a load run produces tens. That is why the budget check judges any sample"
    echo "  count while the regression comparison waits for MIN_SAMPLES."
fi

echo
echo "== what history would change the numbers =="
if [ -f "$TSV" ]; then
    if head -1 "$TSV" | grep -q "samples"; then
        awk -F '\t' 'NR > 1 { printf "  %-28s status=%-6s samples=%s  (%s)\n", $1, $4, $5, $2 }' "$TSV"
    else
        echo "  $TSV is still the 5-column format (no samples column)."
        echo "  Run: bash scripts/perf-snapshot.sh   (the next snapshot writes the new format)"
    fi
else
    echo "  no $TSV yet"
fi
echo "  Recommend re-running this once perf-history.csv has >= 5 rows per group; until then 20%"
echo "  and MIN_SAMPLES=20 stand as measured-but-thin, and every SKIP they produce is labelled."
