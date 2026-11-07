#!/usr/bin/env bash
# Perf-artifact set gate. ASCII only: this runs under Git Bash on a zh-CN Windows host.
#
# Why this exists: one snapshot run rewrites a SET of files - the smoke-lane TSV + MD, the cold-lane
# TSV + MD, and today's history file for whichever lane ran. They are committed as a set because the
# regression baseline reads the history files. Nothing checked that: today a gate run left three
# artifacts staged and two still dirty, and only `git status` by hand revealed the half-set. A commit
# like that does not fail any exit code - it just quietly removes rows from the next run's baseline.
#
# Two rules, both derived from what is on disk rather than from a hand-written list:
#   1. every docs/test-reports/perf-snapshot* file must be tracked by git (nothing new left out), and
#      every tracked one must still exist (nothing deleted behind git's back);
#   2. for each lane, the newest history file must be at least as fresh as that lane's TSV - a run
#      that overwrote the baseline without appending history is exactly the half-set this catches.
#
# Modified-but-uncommitted files are listed, not failed: during a gate run they are dirty by design.
#
# ARTIFACT_SCOPE=set runs only rule 1 (nothing needs Prometheus or a running stack), so verify-release
# calls that in its static stage and a tier without PERF_SNAPSHOT still catches a half-submitted set.
# ARTIFACT_SCOPE=full (default) adds rule 2, which only means something right after a snapshot ran.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

REPORT_DIR="${REPORT_DIR:-docs/test-reports}"
SCOPE="${ARTIFACT_SCOPE:-full}"
FAILED=0

fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "ok:   $1"; }

[ -d "$REPORT_DIR" ] || { echo "note:   $REPORT_DIR does not exist yet; nothing to check"; exit 0; }

# Rule 1: disk set == git set.
DISK="$(find "$REPORT_DIR" -maxdepth 1 -name 'perf-snapshot*' -type f | sort)"
TRACKED="$(git ls-files "$REPORT_DIR" | grep -E '^docs/test-reports/perf-snapshot' | sort || true)"
UNTRACKED="$(comm -23 <(printf '%s\n' "$DISK") <(printf '%s\n' "$TRACKED"))"
MISSING="$(comm -13 <(printf '%s\n' "$DISK") <(printf '%s\n' "$TRACKED"))"

if [ -n "$UNTRACKED" ]; then
    fail "snapshot artifact(s) exist on disk but are not tracked by git - committing anyway leaves the set half-submitted:"
    printf '%s\n' "$UNTRACKED" | sed 's/^/        /'
    # The usual cause is not a mistake: history is one file per UTC day, so the first run after
    # midnight writes a file nobody has committed yet. Say so, or the next reader treats a healthy
    # gate as a regression and starts "fixing" the snapshot.
    TODAY_UTC="$(date -u +%F)"
    if printf '%s\n' "$UNTRACKED" | grep -qE "perf-snapshot(-cold)?-history-${TODAY_UTC}\.tsv$"; then
        echo "        note: the untracked file(s) include the history for the NEW UTC day ${TODAY_UTC}."
        echo "              History is one file per day, so the first gate run after midnight always"
        echo "              writes one. This is expected, not a regression: commit it together with"
        echo "              the code and this gate goes green on the next run."
    fi
    echo "        fix: git add those files in the same commit that writes them"
else
    pass "every $REPORT_DIR/perf-snapshot* file on disk is tracked by git"
fi

if [ -n "$MISSING" ]; then
    fail "tracked snapshot artifact(s) are gone from disk - the baseline history would silently shrink:"
    printf '%s\n' "$MISSING" | sed 's/^/        /'
else
    pass "no tracked snapshot artifact is missing from disk"
fi

# Rule 2: per lane, history must be at least as fresh as the TSV it belongs to.
# Rule 2 + the dirty listing only make sense right after a snapshot ran.
if [ "$SCOPE" = "full" ]; then
    for suffix in "" "-cold"; do
        lane="${suffix#-}"; lane="${lane:-smoke}"
        tsv="$REPORT_DIR/perf-snapshot$suffix.tsv"
        [ -f "$tsv" ] || continue
        hist="$(find "$REPORT_DIR" -maxdepth 1 -name "perf-snapshot$suffix-history-*.tsv" -type f 2>/dev/null | sort | tail -1)"
        if [ -z "$hist" ]; then
            fail "perf-snapshot$suffix.tsv exists but there is no perf-snapshot$suffix-history-*.tsv - the regression median has no rows to read"
            continue
        fi
        tsv_day="$(date -u -r "$tsv" +%Y-%m-%d 2>/dev/null || echo '')"
        hist_day="$(printf '%s' "$hist" | sed 's/.*history-//; s/\.tsv$//')"
        if [ -n "$tsv_day" ] && [[ "$hist_day" < "$tsv_day" ]]; then
            fail "lane $lane: $tsv was rewritten on $tsv_day but the newest history file is $hist_day - the baseline moved without appending a row"
        else
            pass "lane $lane: baseline $tsv ($tsv_day) covered by history $hist_day"
        fi
    done

    # Informational: what this run changed and still owes a commit.
    DIRTY="$(git status --porcelain -- "$REPORT_DIR" 2>/dev/null | grep -E 'perf-snapshot' || true)"
    if [ -n "$DIRTY" ]; then
        echo "note:   $(printf '%s\n' "$DIRTY" | grep -c .) snapshot file(s) are modified/untracked right now -"
        printf '%s\n' "$DIRTY" | sed 's/^/          /'
        echo "          commit them as one set, or none of them."
    fi
else
    pass "ARTIFACT_SCOPE=set: freshness of the history files is left to the snapshot stage"
fi

if [ "$FAILED" -ne 0 ]; then
    echo
    echo "Perf artifact gate FAILED."
    exit 1
fi

echo
echo "Perf artifact gate passed."
