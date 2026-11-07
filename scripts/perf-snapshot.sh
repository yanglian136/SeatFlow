#!/usr/bin/env bash
# Performance snapshot with a red/green budget check, read from Prometheus.
#
# Functional regressions already have a gate; this is the same idea for latency: every run writes a
# machine-readable snapshot, appends it to a rolling history, and compares the current P95 with the
# median of the recent eligible runs - so "P95 got worse" is a failing command rather than someone
# noticing in a dashboard weeks later, and one weird window cannot become the yardstick.
#
# Usage:
#   bash scripts/perf-snapshot.sh                                  # needs the observability overlay
#   PROM_URL=http://127.0.0.1:9091 WINDOW=10m bash scripts/perf-snapshot.sh
#   P95_BUDGET_MS=200 bash scripts/perf-snapshot.sh                # tighten every uri
#   MIN_SAMPLES=5 bash scripts/perf-snapshot.sh                    # judge on thinner traffic
#   MIN_REGRESSION_MS=0 bash scripts/perf-snapshot.sh              # judge on percentage alone
#   SNAPSHOT_REGRESSION_N=3 bash scripts/perf-snapshot.sh          # median over fewer past runs
#   PERF_LANE=cold bash scripts/perf-snapshot.sh                  # own baseline + history file
#   URIS="/api/users/me" bash scripts/perf-snapshot.sh             # narrow the set
#
# Exit codes: 0 = nothing over budget and no regression; 1 = budget breach or >PCT regression;
#             2 = Prometheus unreachable, or no uri had any sample in the window (no verdict).
#             Traffic thinner than MIN_SAMPLES still judges the budget, only the comparison with the
#             history is skipped and says so in the note.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROM="${PROM_URL:-http://127.0.0.1:9091}"
WINDOW="${WINDOW:-5m}"
BUDGET_DEFAULT="${P95_BUDGET_MS:-500}"
REGRESSION_PCT="${P95_REGRESSION_PCT:-20}"
# A p95 is a tail estimate. Measured on this stack: one full smoke run leaves 2-8 requests per uri,
# a JMeter run leaves 39-47. Below roughly two dozen requests the window-to-window jitter of the
# estimate is larger than any real regression - that is what made a quiet window "regress" by 28.8%.
# So the absolute budget is judged on whatever traffic exists, and the relative comparison only
# runs when this window AND the baseline window both cleared MIN_SAMPLES.
# Since V2.7 the smoke ends with a fixed burst (scripts/smoke-container.sh, perf_traffic) that puts
# MIN_SAMPLES requests on the four reads no rate limiter covers - /api/users/me,
# /api/rooms/{id}/slots, /api/reservations/my and /api/notifications/my - so those rows judge
# regression on smoke-scale traffic too. /api/auth/login (5/min per IP) and POST /api/reservations
# (10/min plus the per-day seat rules) are not forced: reaching the bar there would mean bypassing a
# security limit or inventing bookings. Login measured 3 and 6 samples, reservations drift around the
# bar by accident (11, 16, 21) and only judges when it happens to clear it.
MIN_SAMPLES="${MIN_SAMPLES:-20}"
# A relative threshold alone is too tight at this scale. Measured on identical code, same container,
# three consecutive smoke bursts: /api/users/me 13.4 -> 29.1 -> 20.1ms. Each step is a >20% swing
# (JIT warm-up, Hikari pool, the Redis remain cache being cold after a recreate), and none of them is
# a regression. So a row only turns red when it also grows by at least this many milliseconds - the
# smallest absolute change that is worth a developer's attention on a service whose endpoints cost
# 13-250ms here. Set it to 0 to judge on percentage alone.
MIN_REGRESSION_MS="${MIN_REGRESSION_MS:-50}"
# An array, not a space-separated string: unquoted expansion of "/api/rooms/{id}/slots ..."
# lets bash brace-expand the list and silently corrupts two entries.
# The set itself lives in scripts/lib-perf-uris.sh, shared with the smoke's probe burst - the two
# lists used to be hand-maintained copies and drifted out of step. scripts/check-perf-uris.sh keeps
# them honest, including the rule that a {roomId} pattern matches nothing and would leave the row
# SKIP forever.
# shellcheck source=scripts/lib-perf-uris.sh
. "$ROOT/scripts/lib-perf-uris.sh"
URIS_DEFAULT=()
while IFS= read -r default_uri; do
    [ -n "$default_uri" ] && URIS_DEFAULT+=("$default_uri")
done < <(perf_snapshot_uris)
if [ -n "${URIS:-}" ]; then
    URIS_ARRAY=()
    for u in $URIS; do URIS_ARRAY+=("$u"); done
else
    URIS_ARRAY=("${URIS_DEFAULT[@]}")
fi
REPORT_DIR="$ROOT/docs/test-reports"
# Which lane this measurement belongs to. Prometheus' `scale` label is a static per-target value, so
# a *time*-based distinction (freshly recreated container vs warm one) cannot live in the series
# labels - it lives here, as its own baseline and history file. verify-release.sh sets PERF_LANE=cold
# when the deploy stage actually recreated the app container, so cold readings only compare against
# other cold readings instead of becoming three runs of poisoned warm baseline.
LANE="${PERF_LANE:-smoke}"
# Overridable because two traffic scales share this script and must not poison each other's
# baseline: the gate runs it on smoke-scale traffic (single-digit samples), run-jmeter.sh runs it
# right after a load run (tens of samples). Comparing a 100ms smoke row with a 3400ms load row is
# not a regression, it is a different experiment. The lane suffix stays empty for "smoke" so the
# long-standing file names do not move.
LANE_SUFFIX=""
[ "$LANE" = "smoke" ] || LANE_SUFFIX="-$LANE"
TSV="${SNAPSHOT_TSV:-$REPORT_DIR/perf-snapshot$LANE_SUFFIX.tsv}"
MD="${SNAPSHOT_MD:-$REPORT_DIR/perf-snapshot$LANE_SUFFIX.md}"
# Append-only history, one file per UTC day. A single rolling file capped the trend at
# SNAPSHOT_HISTORY_KEEP rows total - a few hours of running the gate several times a day - while a
# per-day file keeps a full day of runs, keeps each diff small and local, and leaves older days as
# the trend. The regression baseline still reads only today's file, which is the same-day rule the
# measurements demanded (two runs of one shape differ <=10% within a day, up to 36% across days).
HIST="${SNAPSHOT_HISTORY:-${TSV%.tsv}-history-$(date -u +%Y-%m-%d).tsv}"
REGRESSION_N="${SNAPSHOT_REGRESSION_N:-5}"
# Rows kept per day file, not runs: one run writes ${#URIS_ARRAY[@]} rows (currently 6), so 60 rows
# is about ten gate runs on the same day. Raising it only matters if you run the gate far more often
# than that; the median needs a handful of eligible rows, not hundreds.
HISTORY_KEEP="${SNAPSHOT_HISTORY_KEEP:-60}"
# Which traffic scale to read. Every series carries a `scale` label added by monitoring/prometheus.yml
# ("smoke" for the Compose container, "load" for the JVM run-jmeter.sh drives). PROM_SCALE="" reads
# every instance, which mixes the scales - only use that when it is what you want.
PROM_SCALE="${PROM_SCALE-smoke}"
if [ -n "$PROM_SCALE" ]; then
    SCALE_SEL=",scale=\"$PROM_SCALE\""
    SCALE_ONLY_SEL="{scale=\"$PROM_SCALE\"}"
else
    SCALE_SEL=""
    SCALE_ONLY_SEL=""
fi

cache_counter() {
    # cache_counter <hits|misses> -> how many of that kind the window saw, empty when the counter
    # is not being scraped. The slots row is judged alongside this because 30 probes of the same
    # room would otherwise read as a mixed load while measuring a warm cache.
    local query enc body
    query="sum(increase(seatflow_slot_remain_cache_$1_total$SCALE_ONLY_SEL[$WINDOW]))"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

cache_note_for_slots() {
    # -> a human-readable hit/back-to-source split for the window, or empty if either side is missing
    local h m
    h="$(cache_counter hits)"
    m="$(cache_counter misses)"
    case "$h$m" in
        *[!0-9.]*) return 0 ;;
        '') return 0 ;;
    esac
    [ -n "$h" ] && [ -n "$m" ] && [ "$h" != "NaN" ] && [ "$m" != "NaN" ] || return 0
    awk -v h="$h" -v m="$m" 'BEGIN { printf "slot-remain cache %d hits / %d back-to-source in window", h + 0, m + 0 }'
}

snapshot_counter() {
    # snapshot_counter <loads|hits> -> what the shared board snapshot did in this window. They are
    # cumulative gauges read with increase(), the same way cache_counter reads the remain counters.
    local query enc body
    query="sum(increase(seatflow_overview_snapshot_$1_total$SCALE_ONLY_SEL[$WINDOW]))"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

board_note_for_overview() {
    # -> "board snapshot N built / M answered from it in window", or empty when the counters are not
    # scraped. 30 probes of a cached endpoint mostly measure the hit path, and a row that does not say
    # so will be read as "30 full sweeps of every room".
    local l h
    l="$(snapshot_counter loads)"
    h="$(snapshot_counter hits)"
    [ -n "$l" ] && [ -n "$h" ] && [ "$l" != "NaN" ] && [ "$h" != "NaN" ] || return 0
    awk -v l="$l" -v h="$h" 'BEGIN { printf "board snapshot %d built / %d answered from it in window", l + 0, h + 0 }'
}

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
    query="histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{uri=\"$1\"$SCALE_SEL}[$WINDOW])))"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

samples_in_window() {
    # samples_in_window <uri> -> request count in the window, as a float (increase() extrapolates)
    local query enc body
    query="sum(increase(http_server_requests_seconds_count{uri=\"$1\"$SCALE_SEL}[$WINDOW]))"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

# The regression baseline is the median of the recent eligible history rows for this uri, not the
# single previous run. A row is eligible when it was judged (PASS/FAIL), came from the same scale,
# was measured on the same UTC day, and carried at least MIN_SAMPLES requests - anything else
# (carried forward, thin, skipped) would let a window with no real measurement set the yardstick.
# Same-day only follows the measurement already documented for run-jmeter.sh: two runs of the same
# shape on one day differ by <=10% here, the same shape across days by up to 36%. That band is the
# machine's state, not the build's.
history_values() {
    # history_values <uri> -> up to REGRESSION_N recent eligible p95 values, oldest first
    [ -f "$HIST" ] || return 0
    awk -F '\t' -v uri="$1" -v scale="$PROM_SCALE" -v day="$(date -u +%Y-%m-%d)" \
        -v min="$MIN_SAMPLES" -v n="$REGRESSION_N" '
        NR > 1 && $3 == uri && substr($1, 1, 10) == day && ($5 == "PASS" || $5 == "FAIL") \
            && $6 + 0 >= min && (scale == "" || $2 == scale) { print $4 }
    ' "$HIST" | tail -n "$REGRESSION_N"
}

median_value() {
    # median_value <- numbers on stdin -> the median (empty when there is nothing to sort). Blank
    # lines are skipped: an empty history query arrives as one blank line, and counting it as a zero
    # would invent a 0ms baseline.
    awk '
        /^[[:space:]]*$/ { next }
        { a[++k] = $1 + 0 }
        END {
            if (k == 0) { exit }
            for (i = 1; i <= k; i++)
                for (j = i + 1; j <= k; j++)
                    if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
            if (k % 2) print a[(k + 1) / 2]
            else printf "%.1f\n", (a[k / 2] + a[k / 2 + 1]) / 2
        }'
}

last_row_value() {
    # last_row_value <uri> -> the value sitting in the rolling baseline file right now. Used only to
    # carry a measurement forward when this window has no samples of its own.
    [ -f "$TSV" ] || return 0
    awk -F '\t' -v uri="$1" 'NR > 1 && $1 == uri { print $2 }' "$TSV" | head -1
}

seed_history() {
    # Adopt the rows already in the baseline file so the very first run with a history has something
    # to compare against. They are dated with that file's own mtime, so a baseline from yesterday is
    # filtered out by the same-day rule instead of pretending to be fresh.
    [ -f "$HIST" ] && return 0
    [ -f "$TSV" ] || return 0
    local stamped
    stamped="$(date -u -r "$TSV" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" || stamped="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'captured_at\tscale\turi\tp95_ms\tstatus\tsamples\n' > "$HIST"
    awk -F '\t' -v d="${stamped:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}" -v s="${PROM_SCALE:-all}" '
        NR > 1 && $1 != "" { printf "%s\t%s\t%s\t%s\t%s\t%s\n", d, s, $1, $2, $4, $5 }' "$TSV" >> "$HIST"
    echo "history: seeded ${HIST#"$ROOT"/} from the previous baseline file"
}

prune_history_days() {
    # One file per day accumulates forever unless something bounds it: two gate runs a day is 700+
    # files a year, and nobody dares delete them without a stated policy. Keep the most recent
    # SNAPSHOT_HISTORY_DAYS days (default 14, 0 disables) and say what was removed.
    local keep="${SNAPSHOT_HISTORY_DAYS:-14}" dir base prefix f day cutoff
    [ "$keep" -gt 0 ] || return 0
    dir="$(dirname "$HIST")"
    base="$(basename "$HIST")"
    # Strip the date explicitly: `${base%-*}` stops at the last hyphen, and the date is full of
    # them, so a naive split leaves "x-history-2026-11" behind and the glob matches nothing.
    prefix="${base%-????-??-??.tsv}"
    [ "$prefix" = "$base" ] && return 0
    cutoff="$(date -u -d "-$((keep - 1)) days" +%Y-%m-%d)"
    for f in "$dir/$prefix"-????-??-??.tsv; do
        case "$f" in (*'?'*) continue ;; esac
        day="$(basename "$f")"
        # Strip the known prefix, not "everything up to the last hyphen": a date is full of hyphens,
        # and `${day##*-}` reduces 2026-10-01 to "01", which then sorts below every cutoff and
        # deletes even today's own file.
        day="${day#"$prefix"-}"
        day="${day%.tsv}"
        case "$day" in
            ????-??-??) ;;
            *) continue ;;
        esac
        if [[ "$day" < "$cutoff" ]]; then
            rm -f "$f" && echo "history: pruned $day (older than ${keep} days, keeping from $cutoff)"
        fi
    done
}

append_history() {
    local now
    [ -s "$HIST" ] || printf 'captured_at\tscale\turi\tp95_ms\tstatus\tsamples\n' > "$HIST"
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '%s' "$ROWS" | while IFS=$'\t' read -r uri ms budget status count detail; do
        [ -z "$uri" ] && continue
        # Only judged rows go into the history. A SKIP row is either a carried-forward placeholder
        # or an untrustworthy zero-sample reading; storing it would grow the file without ever being
        # eligible as a baseline.
        case "$status" in
            PASS | FAIL) : ;;
            *) continue ;;
        esac
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$now" "${PROM_SCALE:-all}" "$uri" "$ms" "$status" "$count" >> "$HIST"
    done
    # Trim to the newest HISTORY_KEEP data rows: the file is a rolling window, not an archive.
    local total
    total="$(grep -c . "$HIST" 2>/dev/null || printf '0')"
    if [ "${total:-0}" -gt $((HISTORY_KEEP + 1)) ]; then
        { head -1 "$HIST"; tail -n "$HISTORY_KEEP" "$HIST"; } > "$HIST.tmp" && mv "$HIST.tmp" "$HIST"
    fi
    echo "history: ${HIST#"$ROOT"/} now holds $(( $(grep -c . "$HIST") - 1 )) row(s)"
    prune_history_days
}

# Force a numeric comparison: awk compares two -v values as *strings* when one side is not a number,
# so "fabricated" >= "20" is true and a corrupt baseline would slip through the sample guard.
at_least() {
    # at_least <value> <threshold> -> success when the value parses as a number and is >= threshold
    awk -v c="$1" -v m="$2" 'BEGIN { c = c + 0; m = m + 0; exit !(c >= m) }'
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
    query="sum(increase(http_server_requests_seconds_count{uri=\"UNKNOWN\"$SCALE_SEL}[$WINDOW]))"
    enc="$(encode_query "$query")"
    body="$(timeout 20 curl -s "$PROM/api/v1/query?query=$enc")"
    printf '%s' "$body" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -1
}

ROWS=""
FAILURES=0
SKIPPED=0
MEASURED=0
THIN=0
# Adopt the previous baseline file into the history before the first comparison runs, so the very
# first snapshot with a history already has something honest to compare against. Doing it here (not
# after the write) also keeps the seed from being this run's own numbers.
seed_history
SLOTS_NOTE="$(cache_note_for_slots)"
BOARD_NOTE="$(board_note_for_overview)"
for uri in "${URIS_ARRAY[@]}"; do
    raw="$(p95_seconds "$uri")"
    budget="$(budget_for "$uri")"
    count="$(samples_in_window "$uri")"
    case "$count" in
        ""|NaN) count_int=0 ;;
        *) count_int="$(awk -v n="$count" 'BEGIN { printf "%.0f", n }')" ;;
    esac
    # Baseline = median of the recent eligible history rows. Eligibility (judged status, same scale,
    # same UTC day, >= MIN_SAMPLES) is applied inside history_values, so a carried-forward placeholder
    # or a too-quiet window can never set the yardstick.
    prev_list="$(history_values "$uri")"
    prev="$(printf '%s\n' "$prev_list" | median_value)"
    prev_n="$(printf '%s\n' "$prev_list" | grep -c .)"

    if [ -z "$raw" ] || [ "$raw" = "NaN" ] || [ "$count_int" -eq 0 ]; then
        SKIPPED=$((SKIPPED + 1))
        # Do not lose the baseline just because this window happened to be quiet: carry the last
        # value forward, with a 0 sample count so the next run knows it is a placeholder and must
        # not compare against it.
        # A count of 0 with a real quantile is its own case: right after the container is recreated
        # the micrometer counters start from nothing, one scrape lands in the window, and
        # histogram_quantile() happily returns a number for a delta that increase() counts as zero
        # (measured on the cold lane: PASS, 32.7ms, 0 samples). Judging that would let a window with
        # no counted request turn the light red, so it is treated as no data at all.
        carry="$(last_row_value "$uri")"
        if [ "$count_int" -eq 0 ] && [ -n "$raw" ] && [ "$raw" != "NaN" ]; then
            note="p95 read $(awk -v s="$raw" 'BEGIN { printf "%.1f", s * 1000 }')ms but the window counted 0 requests; untrustworthy, value carried forward"
        elif [ "$count_int" -eq 0 ]; then
            note="no samples in ${WINDOW}"
        else
            note="carried forward from the previous snapshot (no samples in ${WINDOW})"
        fi
        if [ -n "$carry" ] && [ "$carry" != "NaN" ]; then
            ROWS="$ROWS$uri	$carry	$budget	SKIP	0	$note"$'\n'
        else
            ROWS="$ROWS$uri	NaN	$budget	SKIP	0	$note"$'\n'
        fi
        continue
    fi
    MEASURED=$((MEASURED + 1))
    ms="$(awk -v s="$raw" 'BEGIN { printf "%.1f", s * 1000 }')"
    status="PASS"
    detail="budget ${budget}ms, ${count_int} samples"
    if awk -v a="$ms" -v b="$budget" 'BEGIN { exit !(a > b) }'; then
        status="FAIL"
        detail="over budget ${budget}ms (${count_int} samples)"
        FAILURES=$((FAILURES + 1))
    fi
    if ! at_least "$count_int" "$MIN_SAMPLES"; then
        # Judging the budget from a handful of requests is still useful: the p95 of 8 samples is a
        # bound on the slowest of them. Comparing two such windows is not - the estimate itself
        # swings more than the threshold, which is how a healthy system looked 28.8% slower.
        THIN=$((THIN + 1))
        detail="$detail, regression check skipped (< ${MIN_SAMPLES} samples)"
    elif [ -n "$prev" ] && [ "$prev" != "NaN" ]; then
        delta="$(awk -v a="$ms" -v b="$prev" 'BEGIN { if (b <= 0) { print "n/a" } else { printf "%+.1f", (a - b) * 100 / b } }')"
        delta_ms="$(awk -v a="$ms" -v b="$prev" 'BEGIN { printf "%+.1f", a - b }')"
        detail="$detail, median ${prev}ms of ${prev_n} run(s) (${delta}%)"
        if [ "$delta" != "n/a" ] && awk -v d="$delta" -v p="$REGRESSION_PCT" 'BEGIN { exit !(d > p) }'; then
            # Over the percentage threshold: still needs the absolute dead band before it can be red.
            if awk -v d="$delta_ms" -v m="$MIN_REGRESSION_MS" 'BEGIN { exit !(d >= m) }'; then
                status="FAIL"
                detail="$detail, regression over ${REGRESSION_PCT}% and ${MIN_REGRESSION_MS}ms"
                FAILURES=$((FAILURES + 1))
            else
                detail="$detail, within ${MIN_REGRESSION_MS}ms dead band (${delta_ms}ms)"
            fi
        fi
    else
        detail="$detail, no comparable baseline (${prev_n} eligible history row(s) today)"
    fi
    if [ "$uri" = "$PERF_SLOTS_PATTERN" ] && [ -n "$SLOTS_NOTE" ]; then
        # Bound to the declared pattern, not to a copy of the string here: scripts/check-perf-uris.sh
        # fails if the probe set stops containing it, so this row can no longer lose its note silently.
        detail="$detail, $SLOTS_NOTE"
    fi
    if [ "$uri" = "$PERF_OVERVIEW_PATTERN" ] && [ -n "$BOARD_NOTE" ]; then
        detail="$detail, $BOARD_NOTE"
    fi
    ROWS="$ROWS$uri	$ms	$budget	$status	$count_int	$detail"$'\n'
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
    # with placeholders, so a quiet run leaves the history exactly as it was.
    printf 'perf snapshot: NO DATA - keeping the previous baseline untouched (%s)\n' "$TSV"
    echo "uri=UNKNOWN: $UNKNOWN_NOTE"
    echo "run the smoke first to create traffic: bash scripts/smoke-container.sh"
    exit 2
fi

printf 'uri\tp95_ms\tbudget_ms\tstatus\tsamples\tnote\n' > "$TSV"
printf '%s' "$ROWS" >> "$TSV"
# Appended after judgement, so this run can never be its own baseline.
append_history

{
    printf '# 性能快照（Prometheus P95）\n\n'
    printf -- '- 生成时间：%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
    printf -- '- 数据源：`%s`，`rate()` 窗口 `%s`，回归阈值 `%s%%`，回归最少样本 `%s`，绝对死区 `%sms`\n' "$PROM" "$WINDOW" "$REGRESSION_PCT" "$MIN_SAMPLES" "$MIN_REGRESSION_MS"
    printf -- '- 流量尺度：`scale=%s`，车道 `%s`（基线 `%s`，历史 `%s`）\n' "${PROM_SCALE:-<all>}" "$LANE" "${TSV#"$ROOT"/}" "${HIST#"$ROOT"/}"
    printf -- '- 回归基线：本车道历史里**同日、同尺度、状态合格、样本 >= %s** 的最近 %s 行的**中位数**（不再是"上一轮那一个数"）\n\n' "$MIN_SAMPLES" "$REGRESSION_N"
    printf -- '- 判定：**%s**（超预算或回退 %d 项，无样本 %d 项，样本过少未做回归比对 %d 项）\n\n' "$VERDICT" "$FAILURES" "$SKIPPED" "$THIN"
    printf '| uri | P95 (ms) | 预算 (ms) | 结果 | 样本 | 说明 |\n| --- | --- | --- | --- | --- | --- |\n'
    printf '%s' "$ROWS" | while IFS=$'\t' read -r uri ms budget status count detail; do
        [ -z "$uri" ] && continue
        printf '| `%s` | %s | %s | %s | %s | %s |\n' "$uri" "$ms" "$budget" "$status" "$count" "$detail"
    done
    printf '\n未匹配路径：`uri=UNKNOWN` 计数 %s。\n' "$UNKNOWN_NOTE"
    printf '\n机器可读副本：`%s`（同尺度下一轮用它做回归比对）。\n' "${TSV#"$ROOT"/}"
    printf '\n判定规则（绝对预算看样本量、回归比对看样本量加绝对差，都是本机实测出来的）：\n\n'
    printf '1. **绝对预算**：窗口里有样本就判定。没有固定探针的 uri 在冒烟级流量下只有个位数样本，此时 P95\n'
    printf '   实际接近最慢一笔，仍然能抓到"接口本身变慢"，这也是这些行唯一的判定依据。\n'
    printf '2. **回归比对**：基线是**本车道历史里最近 %s 行合格记录的中位数**（`SNAPSHOT_REGRESSION_N`），不再是\n' "$REGRESSION_N"
    printf '   "上一轮那一个数"——一次异常读数当三轮 yardstick 是这个判定最容易烂掉的方式，和 `run-jmeter.sh`\n'
    printf '   的中位数口径对齐。合格 = 状态 `PASS`/`FAIL`、同尺度、**同一天（UTC）**、样本 `>= MIN_SAMPLES`（默认 %s）。\n' "$MIN_SAMPLES"
    printf '   只取同日：本机实测同形状两次压测差 <=10%%，跨天能差到 36%%，那是机器的状态不是构建。\n'
    printf '   冒烟末尾的固定探针让 `/api/users/me`、`/api/rooms/{id}/slots`、`/api/reservations/my`、\n'
    printf '   `/api/notifications/my` 每轮各得 30 笔（`PERF_PROBE_COUNT` 可调；多给 10 笔是因为抓取间隔 15s，\n'
    printf '   最后一批常赶不上快照前那次抓取），这四行真判回归。时段那行会轮换 2~3 个有未来时段的房间，\n'
    printf '   并在说明里附窗口内的 `slot-remain cache hits / back-to-source` 比例（`seatflow_slot_remain_cache_*`\n'
    printf '   计数器）——只打一个房间时首笔之后全是缓存命中，读成"混合负载"是错的。\n'
    printf '   `/api/auth/login`（5 次/分钟·每 IP）与\n'
    printf '   `POST /api/reservations`（10 次/分钟 + 每日限约）不去凑数，因为它们够到门槛的唯一办法是绕过限流\n'
    printf '   或伪造预约。个位数样本的 P95 抖动本来就大于 20%%，之前一次误报（+28.8%%）就是这么来的。\n'
    printf '3. **绝对差死区**：过了百分比阈值还不够，绝对差要 `>= MIN_REGRESSION_MS`（默认 %s 毫秒，设 0 关闭）\n' "$MIN_REGRESSION_MS"
    printf '   才判红。同一份代码、同一套容器连跑三轮实测 `/api/users/me` 13.4 → 29.1 → 20.1ms，每一步都过\n'
    printf '   20%%，但最大也只有 15.7ms——那是 JIT、连接池与冷缓存，不是回归。这条死区是探针把这几行送进回归\n'
    printf '   比对之后才暴露出来的：之前样本不够、比对根本不跑，所以没人看见阈值在这个量级上过紧。\n'
    printf '4. **冷启动单列一条道**：`PERF_LANE=cold` 时基线与历史都换成 `perf-snapshot-cold.*`，重建过容器的\n'
    printf '   那一轮只跟其它冷启动轮比。Prometheus 的 `scale` 是按抓取目标的静态标签，做不了"按时间分道"，\n'
    printf '   所以车道体现在文件上，不体现在序列上。\n'
    printf '5. 窗口内没有新样本时 `histogram_quantile()` 返回 `NaN`：该行沿用上一轮数值、样本记 0，标注\n'
    printf '   `carried forward`；这类行、样本不足的行、`SKIP` 行与旧格式行都进不了基线。\n'
    printf '6. **有读数但窗口数出 0 笔**（容器刚重建、计数器从零开始、窗口里只有一次抓取）同样按无样本处理：\n'
    printf '   不判红、不写进历史，数值沿用上一轮并标注 `untrustworthy, value carried forward`。\n'
    printf '7. 整轮都没有样本时不覆盖基线文件 `%s`，也不追加历史，直接以退出码 2 结束。\n' "${TSV#"$ROOT"/}"
} > "$MD"

printf '%s' "$ROWS"
echo "uri=UNKNOWN: $UNKNOWN_NOTE"
echo "wrote: ${MD#"$ROOT"/}, ${TSV#"$ROOT"/} and ${HIST#"$ROOT"/}"

if [ "$MEASURED" -eq 0 ]; then
    exit 2
fi
[ "$FAILURES" -eq 0 ] || exit 1
exit 0
