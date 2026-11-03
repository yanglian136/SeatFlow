#!/usr/bin/env bash
# Fail when schema.sql gains or changes a constraint/index without a matching migration step.
#
# Why: schema.sql is mounted at /docker-entrypoint-initdb.d, so it only runs on an empty data
# directory. Every constraint added after the first release must also be applied to existing
# volumes by scripts/migrate-db.sh, or the running stack silently keeps the old rule. This round
# hit exactly that: notification.type grew a value 2, the CHECK constraint on the existing volume
# still said IN (1), and only an integration test on a fresh volume was green.
#
# Mechanism: src/main/resources/db/migration-baseline.txt holds one line per named constraint or
# index: "<table>.<identifier><TAB><normalized clause>". Any delta (new identifier, changed clause
# text, dropped identifier) needs two things in the same change: the identifier mentioned in
# migrate-db.sh, and a refreshed baseline. The first forces the migration to be written, the
# second makes the refresh a deliberate act so the baseline keeps telling the truth.
#
# Scope on purpose: named constraints and indexes only. Column-level changes (a new column, a
# wider type, a generated column's expression) are still manual work - see add_column() in
# migrate-db.sh for the convention used so far.
#
# Usage:
#   bash scripts/test-schema-migration.sh            # check; exit 1 on drift
#   REFRESH=1 bash scripts/test-schema-migration.sh  # rewrite the baseline from schema.sql
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCHEMA="src/main/resources/db/schema.sql"
BASELINE="src/main/resources/db/migration-baseline.txt"
MIGRATION="scripts/migrate-db.sh"
WORK="${TMPDIR:-/tmp}/seatflow-schema-migration.$$"

for f in "$SCHEMA" "$MIGRATION"; do
    if [ ! -f "$f" ]; then
        echo "schema-migration: missing $f" >&2
        exit 1
    fi
done

# "<table>.<identifier>\t<clause>". A clause starts at the line carrying the marker and runs
# through the line that ends with the separating comma, because FOREIGN KEY definitions wrap over
# two lines here (REFERENCES ... / ON DELETE ... ON UPDATE ...,).
extract() {
    awk '
        function flush() {
            if (name == "") { return }
            gsub(/[[:space:]]+/, " ", clause)
            sub(/^[[:space:]]+/, "", clause)
            sub(/[[:space:]]*,[[:space:]]*$/, "", clause)
            print table "." name "\t" clause
            name = ""; clause = ""
        }
        /^CREATE TABLE IF NOT EXISTS / {
            table = $0
            sub(/^CREATE TABLE IF NOT EXISTS /, "", table)
            sub(/ .$/, "", table)
            gsub(/`/, "", table)
            next
        }
        /^\) *ENGINE/ { flush(); table = ""; next }
        table == "" { next }
        name != "" { clause = clause " " $0; if ($0 ~ /,$/) { flush() }; next }
        /(CONSTRAINT|UNIQUE KEY) `|KEY `/ {
            line = $0
            if (line ~ /PRIMARY KEY/) { next }
            # match(), not a sub() chain: sub(/[^`].*$/, "") is leftmost-longest and would eat
            # everything after the opening backtick, leaving an empty name for every definition.
            if (!match(line, /(CONSTRAINT|UNIQUE KEY|KEY) `[^`]+`/)) { next }
            name = substr(line, RSTART, RLENGTH)
            sub(/^(CONSTRAINT|UNIQUE KEY|KEY) /, "", name)
            gsub(/`/, "", name)
            if (name == "") { next }
            clause = line
            if (line ~ /,$/) { flush() }
            next
        }
    ' "$SCHEMA" | sort
}

mkdir -p "$WORK" || { echo "schema-migration: cannot create $WORK" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

printf '%s\n' "$(extract)" > "$WORK/current"
COUNT="$(grep -c . "$WORK/current" || true)"
if [ "${COUNT:-0}" -lt 15 ]; then
    echo "schema-migration: extracted only ${COUNT:-0} definition(s) from $SCHEMA; expected the full set" >&2
    echo "schema-migration: the extractor is wrong, not the schema - fix it before trusting this gate" >&2
    exit 1
fi

if [ "${REFRESH:-0}" = "1" ]; then
    cp "$WORK/current" "$BASELINE"
    echo "schema-migration: baseline refreshed ($COUNT entries) -> $BASELINE"
    exit 0
fi

if [ ! -f "$BASELINE" ]; then
    echo "schema-migration: no baseline yet; run: REFRESH=1 bash scripts/test-schema-migration.sh" >&2
    exit 1
fi

sort "$BASELINE" > "$WORK/base"
cat "$MIGRATION" > "$WORK/migration"

# One pass over all three files: no fork per definition, because a Git Bash fork costs ~200ms and
# this runs inside every verification tier.
awk -F'\t' '
    FILENAME ~ /\/base$/      { base[$1] = $2; basekeys[++nb] = $1; next }
    FILENAME ~ /\/current$/   { cur[$1]  = $2; curkeys[++nc] = $1; next }
    { migration = migration $0 " " }
    END {
        for (i = 1; i <= nc; i++) {
            key = curkeys[i]
            if (!(key in base))      { kind = "new DDL" }
            else if (base[key] != cur[key]) { kind = "changed clause" }
            else continue
            name = key; sub(/^[^.]*\./, "", name)
            if (index(migration, name) > 0) {
                stale++
                print "STALE " kind " \"" key "\" has a step in the migration script, but the baseline was not refreshed"
            } else {
                failed++
                print "FAIL " kind " \"" key "\" is not mentioned in scripts/migrate-db.sh"
            }
        }
        for (i = 1; i <= nb; i++) {
            key = basekeys[i]
            if (key in cur) continue
            name = key; sub(/^[^.]*\./, "", name)
            if (index(migration, name) > 0) {
                stale++
                print "STALE dropped \"" key "\" has a step in the migration script, but the baseline was not refreshed"
            } else {
                failed++
                print "FAIL dropped \"" key "\" is gone from schema.sql but scripts/migrate-db.sh never mentions it"
            }
        }
        print "TOTAL " failed + 0 " " stale + 0
    }
' "$WORK/base" "$WORK/current" "$WORK/migration" > "$WORK/verdict"

FAILED="$(awk '$1=="TOTAL" { print $2 }' "$WORK/verdict")"
STALE="$(awk '$1=="TOTAL" { print $3 }' "$WORK/verdict")"

if [ "${FAILED:-0}" != "0" ] || [ "${STALE:-0}" != "0" ]; then
    awk '$1=="FAIL"  { print "schema-migration: FAIL  " substr($0, index($0, $2));
                       print "                    existing volumes keep the old rule. Add a step there, then run:";
                       print "                    REFRESH=1 bash scripts/test-schema-migration.sh   # commit both files" }
         $1=="STALE" { print "schema-migration: " substr($0, index($0, $2)) }' "$WORK/verdict"
    echo "schema-migration: FAIL (${FAILED:-0} unexplained, ${STALE:-0} migrated without a baseline refresh)"
    exit 1
fi

echo "schema-migration: ok ($COUNT definitions match the baseline)"
exit 0
