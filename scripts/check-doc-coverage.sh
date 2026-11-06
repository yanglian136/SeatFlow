#!/usr/bin/env bash
# Every script under scripts/ must appear in the README directory listing.
#
# Why a check instead of care: the listing is hand-written, and it had already fallen behind twice
# this week (lib-perf-uris.sh, check-perf-uris.sh, lib-test-counts.sh arrived in three commits and
# only some of them were written up). Same class of problem as the hand-typed test counts - a
# number/list nobody derives from the repository drifts, and a stale README is worse than none
# because it reads as current.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

README="README.md"
FAILED=0

[ -f "$README" ] || { echo "FAIL: $README is missing"; exit 1; }

missing=0
checked=0
while IFS= read -r script; do
    name="$(basename "$script")"
    checked=$((checked + 1))
    if ! grep -q "$name" "$README"; then
        echo "FAIL: scripts/$name is not mentioned in $README"
        missing=$((missing + 1))
    fi
done < <(find scripts -maxdepth 1 -name '*.sh' -type f | sort)

if [ "$missing" -gt 0 ]; then
    echo
    echo "Doc coverage FAILED: $missing of $checked scripts are undocumented."
    echo "Add each one to the README directory listing (what it checks, and where it runs)."
    FAILED=1
else
    echo "ok:   all $checked scripts under scripts/ are documented in $README"
fi

# A reverse check too: a README entry naming a script that no longer exists is just as misleading.
stale=0
while IFS= read -r name; do
    # Prose placeholders ("bash xxx.sh") are not listings.
    case "$name" in
        *xxx* | *example* | *sample* | *TEMPLATE*) continue ;;
    esac
    [ -f "scripts/$name" ] && continue
    echo "FAIL: $README lists scripts/$name, but the file is gone"
    stale=$((stale + 1))
done < <(grep -oE '\[?[a-z0-9-]+\.sh' "$README" | sed 's/^\[//' | sort -u)

if [ "$stale" -gt 0 ]; then
    echo "Doc coverage FAILED: $stale stale entries in $README"
    FAILED=1
else
    echo "ok:   no README entry points at a deleted script"
fi

[ "$FAILED" -eq 0 ] || exit 1
echo
echo "Doc coverage passed."
