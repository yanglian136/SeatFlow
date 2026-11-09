#!/usr/bin/env bash
# Verify the deployed admin gateway the way a browser would, instead of around the way it does.
#
# Everything else in this repo reaches 8081 with the certificate check switched off: the Compose
# healthcheck runs `wget --no-check-certificate`, smoke-container.sh and seed-demo.sh use `curl -sk`,
# ui-pass.js starts the browser with --ignore-certificate-errors. That is why a certificate that
# expired on 2026-11-01 stayed invisible for a week behind a green gate, and why the same leaf never
# carried a subjectAltName. This script is the one place that switches verification *on*.
#
# Usage:
#   bash scripts/check-tls.sh                       # 127.0.0.1:8081 against secrets/tls/ca.pem
#   TLS_PORT=8443 bash scripts/check-tls.sh
#   TLS_EXPECT_DAYS=14 bash scripts/check-tls.sh
#
# Exit codes, same three-state convention as scripts/dev-offline.sh status:
#   0  verified: chain, SAN, lifetime and a real request over the encrypted connection
#   1  failed: untrusted chain, missing SAN, near expiry, stale bytes in the container, or HTTP error
#   2  not verifiable: nothing is listening (the stack is down) or the CA file is missing
#
# curl on this host is built against Windows Schannel, which will not take a PEM CA file as a trust
# anchor, so every check here goes through the OpenSSL CLI instead of curl.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TLS_HOST="${TLS_HOST:-127.0.0.1}"
TLS_V6="${TLS_V6:-::1}"
TLS_PORT="${TLS_PORT:-8081}"
TLS_DNS="${TLS_DNS:-localhost}"
CA_PEM="${CA_PEM:-secrets/tls/ca.pem}"
LEAF_PEM="${LEAF_PEM:-secrets/tls/fullchain.pem}"
EXPECT_DAYS="${TLS_EXPECT_DAYS:-30}"
CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-8}"

FAILED=0
note() { echo "note: $1"; }
ok()   { echo "ok:   $1"; }
fail() { echo "FAIL: $1" >&2; FAILED=1; }

command -v openssl >/dev/null 2>&1 || { echo "FAIL: openssl is required" >&2; exit 2; }

if [ ! -s "$CA_PEM" ]; then
    echo "check-tls: $CA_PEM is missing, so nothing can be verified. Run: bash scripts/gen-tls.sh" >&2
    exit 2
fi

# 1. Is the gateway even there? Reporting FAIL for a stack that was never started would send the
#    reader to the wrong file.
if ! timeout "$CONNECT_TIMEOUT" bash -c "exec 3<>/dev/tcp/$TLS_HOST/$TLS_PORT" 2>/dev/null; then
    echo "check-tls: $TLS_HOST:$TLS_PORT is not accepting connections - the stack is down, not broken." >&2
    echo "           bring it up with: bash scripts/up-demo.sh" >&2
    exit 2
fi
ok "$TLS_HOST:$TLS_PORT accepts connections"

# 2. The full handshake, with verification turned on and errors fatal.
SERVED="$(timeout "$CONNECT_TIMEOUT" openssl s_client -connect "$TLS_HOST:$TLS_PORT" \
    -servername "$TLS_DNS" -CAfile "$CA_PEM" -verify_return_error -showcerts </dev/null 2>/dev/null)"
if [ -z "$SERVED" ]; then
    fail "TLS handshake with $TLS_HOST:$TLS_PORT produced nothing (is the TLS overlay active?)"
    echo "           start it with: bash scripts/up-demo.sh" >&2
    exit 1
fi
echo "$SERVED" | grep -q "Verify return code: 0 (ok)" ||
    fail "the chain does not verify against $CA_PEM: $(echo "$SERVED" | grep -m1 -E 'verify error|Verify return code' | tr -s ' ')"

# -showcerts prints the whole chain; the leaf is the first block and the only one the browser
# matches names and dates against.
PEER="$(printf '%s\n' "$SERVED" | awk '/-----BEGIN CERTIFICATE-----/ {p=1} p {print} /-----END CERTIFICATE-----/ {if (p) exit}')"
DEEP="$(printf '%s\n' "$PEER" | openssl x509 -noout -subject -enddate -ext subjectAltName 2>/dev/null)"
printf '%s\n' "$DEEP" | sed -n 's/^notAfter=\(.*\)/leaf notAfter: \1/p'

# 3. Lifetime of the certificate that is actually being served.
END="$(printf '%s\n' "$DEEP" | sed -n 's/^notAfter=//p')"
if [ -n "$END" ]; then
    LEFT=$(( ( $(date -u -d "$END" +%s 2>/dev/null || echo 0) - $(date -u +%s) ) / 86400 ))
    if [ "$LEFT" -lt 0 ] 2>/dev/null; then
        fail "the served certificate expired $((-LEFT)) day(s) ago - browsers show a full-page block"
        echo "           reissue and reload: bash scripts/gen-tls.sh --force && bash scripts/up-demo.sh" >&2
    elif [ "$LEFT" -lt "$EXPECT_DAYS" ] 2>/dev/null; then
        fail "the served certificate expires in $LEFT day(s), under the ${EXPECT_DAYS}-day floor"
        echo "           reissue and reload: bash scripts/gen-tls.sh --force && bash scripts/up-demo.sh" >&2
    else
        ok "the served certificate is valid for another $LEFT day(s)"
    fi
else
    fail "could not read the served certificate's expiry"
fi

# 4. SAN, because Chrome/Edge match on it and ignore CN entirely.
SAN="$(printf '%s\n' "$DEEP" | sed -n '/Subject Alternative Name/,/./p' | sed -n '2p')"
case "$SAN" in
    *"IP Address:$TLS_HOST"*) ok "SAN covers $TLS_HOST" ;;
    *) fail "SAN does not cover IP Address:$TLS_HOST (got: ${SAN:-none}) - a browser refuses the leaf" ;;
esac
case "$SAN" in
    *"DNS:$TLS_DNS"*) ok "SAN covers DNS:$TLS_DNS" ;;
    *) fail "SAN does not cover DNS:$TLS_DNS (got: ${SAN:-none})" ;;
esac

# 5. The bytes the container serves must be the bytes on disk. A single-file bind mount keeps the
#    inode it opened at create time, so `gen-tls.sh` renewing the file leaves the old certificate
#    published until the container is recreated - the failure looks identical to "renewal did nothing".
DISK_FP="$(openssl x509 -in "$LEAF_PEM" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)"
NET_FP="$(printf '%s\n' "$PEER" | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)"
if [ -z "$DISK_FP" ] || [ -z "$NET_FP" ]; then
    fail "could not compare fingerprints ($LEAF_PEM on disk vs what $TLS_HOST:$TLS_PORT serves)"
elif [ "$DISK_FP" = "$NET_FP" ]; then
    ok "the container serves the certificate in $LEAF_PEM"
else
    fail "the container still serves an older certificate than $LEAF_PEM on disk"
    echo "           recreate it: docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --force-recreate --no-deps admin" >&2
fi

# 6. A real request over that verified connection.
RESP="$(printf 'GET /healthz HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' "$TLS_HOST" |
    timeout "$CONNECT_TIMEOUT" openssl s_client -connect "$TLS_HOST:$TLS_PORT" -servername "$TLS_DNS" \
    -CAfile "$CA_PEM" -verify_return_error -quiet 2>/dev/null | tr -d '\r')"
if printf '%s' "$RESP" | grep -q "HTTP/1.1 200" && printf '%s' "$RESP" | grep -qi "^ok"; then
    ok "GET /healthz over verified TLS returned 200 ok"
else
    fail "GET /healthz over verified TLS did not return 200 ok (got: $(printf '%s' "$RESP" | head -1))"
fi

# 7. Both loopback families answer. Some clients try ::1 first for `localhost` and do not fall back
#    (curl -6, Node's verbatim lookup order on Windows); with only 127.0.0.1 published they report
#    "connection refused", which reads exactly like a dead deployment. Browsers hide that because
#    they do fall back, so the fallback must not become the contract.
V6_SERVED="$(printf 'GET /healthz HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' "$TLS_DNS" |
    timeout "$CONNECT_TIMEOUT" openssl s_client -connect "[$TLS_V6]:$TLS_PORT" -servername "$TLS_DNS" \
    -CAfile "$CA_PEM" -verify_return_error -quiet 2>/dev/null | tr -d '\r')"
if printf '%s' "$V6_SERVED" | grep -q "HTTP/1.1 200"; then
    ok "[$TLS_V6]:$TLS_PORT answers over the same verified chain, so https://localhost:$TLS_PORT needs no fallback"
else
    fail "[$TLS_V6]:$TLS_PORT is not published - a client that resolves localhost to $TLS_V6 gets 'connection refused'"
    echo "           either publish it in docker-compose.tls.yml (\"[::1]:$TLS_PORT:443\") or document that"
    echo "           the address has to be written as an IP; do not rely on the browser falling back"
fi

# 8. Whether a human typing the address gets a padlock or a warning page. The leaf verifying against
#    our CA is necessary but not sufficient: the root has to be in the Windows user store, which is a
#    per-machine decision this script can read but never make.
if command -v certutil >/dev/null 2>&1; then
    if certutil -user -store ROOT 2>/dev/null | grep -qi "SeatFlow Local CA"; then
        ok "the local CA is trusted in the current user's root store, so the browser shows no warning"
    else
        note "the browser will still warn (unknown root). To stop that, trust the local CA once:"
        note "  certutil -user -addstore -f $CA_PEM"
        note "  (undo later: certutil -user -delstore ROOT \"SeatFlow Local CA\")"
    fi
fi

if [ "$FAILED" -ne 0 ]; then
    echo "check-tls: FAILED - see the FAIL lines above" >&2
    exit 1
fi
echo "check-tls: passed - https://$TLS_HOST:$TLS_PORT/ verifies against $CA_PEM"
exit 0
