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
# Group by threads x capacity, and split each group again by calendar day. The split matters: a
# cross-day difference is mostly machine state (what else is running, thermals, leftovers), while
# the gate's job is to notice a change between two runs of the same build.
awk -F ',' '
    function band(label, csv,    i, j, x, d, count, a, med, worst, pair) {
        count = split(csv, a, " ")
        if (count < 1) return
        for (i = 2; i <= count; i++) {
            x = a[i]; j = i - 1
            while (j >= 1 && a[j] > x) { a[j + 1] = a[j]; j-- }
            a[j + 1] = x
        }
        med = (count % 2) ? a[(count + 1) / 2] : (a[count / 2] + a[count / 2 + 1]) / 2
        worst = 0
        for (i = 1; i <= count; i++) {
            d = (a[i] - med) * 100 / med
            if (d < 0) d = -d
            if (d > worst) worst = d
        }
        pair = 0
        for (i = 1; i < count; i++) {
            d = (a[count] - a[i]) * 100 / a[i]
            if (d > pair) pair = d
        }
        printf "  %-32s rows=%d median=%7.0fms  dev-from-median<=%5.1f%%  pairwise<=%5.1f%%\n", \
            label, count, med, worst, pair
        if (count > 1 && worst > max_med) max_med = worst
        if (count > 1 && pair > max_pair) max_pair = pair
        if (count > 1 && (thinnest == 0 || count < thinnest)) thinnest = count
        if (count > 1 && label ~ /\(same day\)/ && pair > max_sameday) max_sameday = pair
    }
    NR > 1 && $2 != "" {
        key = $2 "x" $3
        all[key] = all[key] " " $7
        split($1, ts, "T")
        day[key "|" ts[1]] = day[key "|" ts[1]] " " $7
        if (!((key "|" ts[1]) in seen_day)) {
            seen_day[key "|" ts[1]] = 1
            days[key] = days[key] " " ts[1]
        }
        rows[key]++
    }
    END {
        found = 0
        for (key in rows) {
            found++
            printf "  group %s (%d rows)\n", key, rows[key]
            band("    all days", substr(all[key], 2))
            split(days[key], dl, " ")
            # ISO dates sort chronologically as strings; iterate in that order so the report reads
            # day by day instead of in the hash order the interpreter picks.
            for (i = 2; i <= length(dl); i++) {
                x = dl[i]; j = i - 1
                while (j >= 1 && dl[j] > x) { dl[j + 1] = dl[j]; j-- }
                dl[j + 1] = x
            }
            for (i = 1; i <= length(dl); i++) band("    " dl[i] " (same day)", substr(day[key "|" dl[i]], 2))
        }
        if (found == 0) { print "  no rows yet"; exit }
        printf "  ---\n"
        printf "  thinnest usable bucket has %d row(s)\n", thinnest
        printf "  widest dev-from-median: %.1f%%   widest pairwise: %.1f%%   widest same-day pairwise: %.1f%%\n", \
            max_med, max_pair, max_sameday
        ratio = "n/a"
        if (max_sameday > 0) ratio = sprintf("%.1f", 20 / max_sameday)
        printf "  the gate compares against the median of the last N same-shape, SAME-DAY rows, so the\n"
        printf "  band it has to clear is the same-day one: 20%% is %s times the observed spread.\n", ratio
        printf "  Re-check after a few more days; if same-day noise itself grows past ~10%%, widen\n"
        printf "  JMETER_REGRESSION_PCT deliberately instead of tolerating red runs.\n"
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
