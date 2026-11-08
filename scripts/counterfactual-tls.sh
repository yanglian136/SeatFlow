#!/usr/bin/env bash
# Counterfactual for the TLS half of scripts/check-secrets.sh: feed the gate the three certificate
# shapes that actually broke the admin page, and require it to refuse each one.
#
#   1. the leaf as it shipped until 2026-11-01: expired and with no subjectAltName at all
#   2. a correctly signed leaf that is about to expire (chained to the local CA, SAN present)
#   3. the good leaf paired with a private key from a different pair
# and finally the real pair, which must pass.
#
# This only rewrites files under secrets/tls/ (which is gitignored and regenerable with
# `bash scripts/gen-tls.sh --force`); the running container keeps the certificate it already loaded,
# so nothing here can lock a browser out. Restore happens on any exit path, including Ctrl-C.
#
# Opt-in: no gate runs this.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TLS=secrets/tls
SCRATCH="$(mktemp -d -p "$TLS")"
BACKUP="$SCRATCH/backup"
OLD="$TLS/archive/expired-2026-11-08"

restore() {
    cp "$BACKUP/fullchain.pem" "$TLS/fullchain.pem"
    cp "$BACKUP/privkey.pem" "$TLS/privkey.pem"
    cp "$BACKUP/ca.pem" "$TLS/ca.pem"
    echo
    echo "counterfactual-tls: restored the real pair from $BACKUP"
}
trap 'restore; rm -rf "$SCRATCH"' EXIT

FAILED=0
expect_fail() {
    local label="$1" pattern="$2" out rc
    out="$(bash scripts/check-secrets.sh 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "BAD:  $label passed the secret gate - the gate is blind" >&2
        FAILED=1
    elif printf '%s\n' "$out" | grep -q "$pattern"; then
        echo "ok:   $label -> gate refused with: $(printf '%s\n' "$out" | grep -m1 "$pattern")"
    else
        echo "BAD:  $label failed the gate, but not for the reason under test (wanted: $pattern)" >&2
        printf '%s\n' "$out" | grep -E '^FAIL' | sed 's/^/        /' >&2
        FAILED=1
    fi
}

expect_pass() {
    local label="$1" out rc
    out="$(bash scripts/check-secrets.sh 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "ok:   $label -> gate passed"
    else
        echo "BAD:  $label should pass; the gate says:" >&2
        printf '%s\n' "$out" | grep -E '^FAIL' | sed 's/^/        /' >&2
        FAILED=1
    fi
}

[ -s "$OLD/fullchain.pem" ] || { echo "counterfactual-tls: $OLD is missing, cannot run case 1" >&2; exit 2; }
mkdir -p "$BACKUP"
cp "$TLS/fullchain.pem" "$TLS/privkey.pem" "$TLS/ca.pem" "$BACKUP/"

echo "=== 1. expired leaf with no SAN (the shape that shipped until 2026-11-01) ==="
cp "$OLD/fullchain.pem" "$TLS/fullchain.pem"
cp "$OLD/privkey.pem" "$TLS/privkey.pem"
expect_fail "expired + SAN-less leaf" "subjectAltName"

echo
echo "=== 2. leaf that chains and has a SAN, but expires in 3 days ==="
MSYS2_ARG_CONV_EXCL='*' openssl req -newkey rsa:2048 -sha256 -nodes \
    -keyout "$SCRATCH/short-key.pem" -out "$SCRATCH/short.csr" -subj "/O=SeatFlow/CN=localhost" >/dev/null 2>&1
cat > "$SCRATCH/short.ext" <<EOF
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost, DNS:host.docker.internal, IP:127.0.0.1, IP:0:0:0:0:0:0:0:1
EOF
openssl x509 -req -in "$SCRATCH/short.csr" -CA "$BACKUP/ca.pem" -CAkey "$TLS/ca-key.pem" \
    -CAcreateserial -days 3 -sha256 -extfile "$SCRATCH/short.ext" \
    -out "$SCRATCH/short.pem" >/dev/null 2>&1 || { echo "counterfactual-tls: could not sign the short leaf" >&2; exit 2; }
cat "$SCRATCH/short.pem" "$BACKUP/ca.pem" > "$TLS/fullchain.pem"
cp "$SCRATCH/short-key.pem" "$TLS/privkey.pem"
expect_fail "leaf expiring in 3 days" "expires in .*day(s) - under the 30-day floor"

echo
echo "=== 3. good leaf, mismatched private key ==="
cp "$BACKUP/fullchain.pem" "$TLS/fullchain.pem"
cp "$OLD/privkey.pem" "$TLS/privkey.pem"
expect_fail "leaf/key mismatch" "does not match"

echo
echo "=== 4. the real pair (restored early so the last case needs no trap) ==="
cp "$BACKUP/fullchain.pem" "$TLS/fullchain.pem"
cp "$BACKUP/privkey.pem" "$TLS/privkey.pem"
expect_pass "current leaf"

rm -f "$TLS/ca.srl" >/dev/null 2>&1
if [ "$FAILED" -ne 0 ]; then
    echo
    echo "counterfactual-tls: FAILED - the gate missed or mis-reported a shape above" >&2
    exit 1
fi
echo
echo "counterfactual-tls: every broken shape is refused and the real pair is accepted"
