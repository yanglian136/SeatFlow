#!/usr/bin/env bash
# Counterfactual for the loopback-port gate in scripts/check-secrets.sh (item 3), which asks
# `docker compose config` what Compose would publish instead of reading the YAML text.
#
# Two shapes must be refused, and they are refused for different reasons:
#   "0.0.0.0:8081:443"  -> a host_ip that is not loopback
#   "8081:443"          -> NO host_ip at all, which Compose publishes on every interface
# The second is the one a naive check misses: there is no bad value to look at, only a missing one,
# so the gate compares the number of published mappings against the number of bound ones.
#
# Rewrites docker-compose.tls.yml for the duration of each case and restores it on every exit path,
# including Ctrl-C. Only `docker compose config` runs - client side, so no engine is required and no
# container is touched.
#
# Opt-in: no gate runs this.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TARGET=docker-compose.tls.yml
BACKUP="$(mktemp)"
cp "$TARGET" "$BACKUP"
restore() {
    cp "$BACKUP" "$TARGET"
    rm -f "$BACKUP"
    echo
    echo "counterfactual-loopback-port: restored $TARGET"
    docker compose -f docker-compose.yml -f "$TARGET" config >/dev/null 2>&1 || echo "note: compose no longer parses $TARGET - diff it" >&2
}
trap restore EXIT

FAILED=0
expect_refused() {
    local label="$1" needle="$2" ports="$3" out
    # The `!override` tag has to survive the rewrite. Without it Compose *appends* the overlay's
    # mappings to the base file's, so the injected value is not judged on its own and every case
    # after the first reports the first one - which is how this script originally mis-diagnosed
    # itself.
    sed -i "s|ports: !override .*|ports: !override $ports|" "$TARGET"
    grep -q 'ports: !override' "$TARGET" || { echo "BAD:  the rewrite dropped the !override tag" >&2; FAILED=1; return; }
    out="$(bash scripts/check-secrets.sh 2>&1)"
    if printf '%s\n' "$out" | grep -q 'Secret gate passed'; then
        echo "BAD:  $label passed the gate - the mapping is not being judged" >&2
        FAILED=1
    elif printf '%s\n' "$out" | grep -qF "$needle"; then
        echo "ok:   $label -> refused with: $(printf '%s\n' "$out" | grep -m1 -A1 'publishes beyond loopback' | tail -1 | tr -s ' ')"
    else
        echo "BAD:  $label failed the gate, but not for the reason under test (wanted: $needle)" >&2
        printf '%s\n' "$out" | grep -E '^FAIL' -A1 | sed 's/^/        /' >&2
        FAILED=1
    fi
}

echo "=== 1. explicit non-loopback host ==="
expect_refused '0.0.0.0:8081:443' '0.0.0.0' '["0.0.0.0:8081:443"]'

echo
echo "=== 2. bare mapping, i.e. no host_ip at all ==="
expect_refused '8081:443 (every interface)' 'no host_ip' '["8081:443"]'

echo
echo "=== 3. only one family bound (the state before 2026-11-08) ==="
sed -i 's|ports: !override .*|ports: !override ["127.0.0.1:8081:443"]|' "$TARGET"
if bash scripts/check-secrets.sh >/dev/null 2>&1; then
    echo "ok:   IPv4-only loopback still passes - it is not a violation, just narrower"
else
    echo "BAD:  IPv4-only loopback should pass the gate but it refused:" >&2
    bash scripts/check-secrets.sh 2>&1 | grep -E '^FAIL' -A1 | sed 's/^/        /' >&2
    FAILED=1
fi

echo
echo "=== 4. the shipped pair (restored early so the last case needs no trap) ==="
cp "$BACKUP" "$TARGET"
if bash scripts/check-secrets.sh >/dev/null 2>&1; then
    echo "ok:   127.0.0.1 + [::1] passes"
else
    echo "BAD:  the shipped mapping should pass; the gate says:" >&2
    bash scripts/check-secrets.sh 2>&1 | grep -E '^FAIL' -A1 | sed 's/^/        /' >&2
    FAILED=1
fi

if [ "$FAILED" -ne 0 ]; then
    echo
    echo "counterfactual-loopback-port: FAILED - see the BAD lines above" >&2
    exit 1
fi
echo
echo "counterfactual-loopback-port: both wide bindings are refused and loopback passes"
