#!/usr/bin/env bash
# Issue the TLS material the admin gateway mounts, from a local CA instead of a bare self-signed
# leaf.
#
# The incident this exists for: secrets/tls/fullchain.pem was created once by hand with
# `openssl req -x509 -days 1` and no extension section. It expired on 2026-11-01 and carried no
# subjectAltName at all, so every browser refused https://127.0.0.1:8081 - while the whole
# verification chain stayed green, because the compose healthcheck uses `wget
# --no-check-certificate`, ui-pass.js launches the browser with --ignore-certificate-errors, and
# check-secrets.sh only looked at which files Compose mounts. Nothing in the repo ever *verified*
# the handshake.
#
# A CA + leaf pair (not one self-signed blob) means the user trusts one root, in the Windows
# certificate store, and the address bar then shows a normal padlock instead of a warning page.
#
# Usage:
#   bash scripts/gen-tls.sh              # create/renew only when missing, expired or close to it
#   bash scripts/gen-tls.sh --force      # reissue the leaf now (CA is reused unless TLS_RENEW_CA=1)
#   bash scripts/gen-tls.sh --check      # verify only: SAN, chain, remaining days; writes nothing
#   TLS_MIN_DAYS=14 bash scripts/gen-tls.sh --check
#
# Leaf validity stays under a year on purpose: browsers refuse server certificates whose lifetime
# exceeds 398 days even when the chain is trusted, so a two-year cert would recreate the same
# "cannot open" surprise on a later date.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TLS_DIR="secrets/tls"
CA_KEY="$TLS_DIR/ca-key.pem"
CA_PEM="$TLS_DIR/ca.pem"
LEAF_KEY="$TLS_DIR/privkey.pem"
LEAF_PEM="$TLS_DIR/fullchain.pem"
CA_DAYS="${TLS_CA_DAYS:-730}"
LEAF_DAYS="${TLS_LEAF_DAYS:-397}"
MIN_DAYS="${TLS_MIN_DAYS:-30}"
HOST_DNS="${TLS_HOST_DNS:-localhost}"
HOST_IP="${TLS_HOST_IP:-127.0.0.1}"

MODE=ensure
for arg in "$@"; do
    case "$arg" in
        --force) MODE=force ;;
        --check) MODE=check ;;
        -h|--help) sed -n '1,32p' "$0"; exit 0 ;;
        *) echo "gen-tls: unknown argument: $arg (use --force or --check)" >&2; exit 2 ;;
    esac
done

# Git Bash would otherwise rewrite the leading "/" of every -subj DN into a Windows path, and the
# request fails with "subject name is expected to be in the format /type0=value0".
export MSYS2_ARG_CONV_EXCL='*'

command -v openssl >/dev/null 2>&1 || { echo "gen-tls: openssl is required" >&2; exit 2; }

# Days left before a certificate stops working; negative once it has expired.
days_left() {
    local end
    end="$(openssl x509 -in "$1" -noout -enddate 2>/dev/null | cut -d= -f2)"
    [ -n "$end" ] || return 1
    echo $(( ( $(date -u -d "$end" +%s 2>/dev/null || echo 0) - $(date -u +%s) ) / 86400 ))
}

# The names a browser actually matches against. Without a subjectAltName a current Chrome/Edge
# refuses the certificate outright, however fresh it is.
has_san() {
    local ext
    ext="$(openssl x509 -in "$1" -noout -ext subjectAltName 2>/dev/null)"
    case "$ext" in *"IP Address:$HOST_IP"*) ;; *) return 1 ;; esac
    case "$ext" in *"DNS:$HOST_DNS"*) ;; *) return 1 ;; esac
    return 0
}

verifies_against_ca() {
    openssl verify -CAfile "$CA_PEM" "$LEAF_PEM" >/dev/null 2>&1
}

leaf_usable() {
    [ -s "$LEAF_PEM" ] && [ -s "$LEAF_KEY" ] || return 1
    has_san "$LEAF_PEM" || return 1
    [ -s "$CA_PEM" ] && verifies_against_ca || return 1
    local left
    left="$(days_left "$LEAF_PEM" 2>/dev/null || echo 0)"
    [ "$left" -ge "$MIN_DAYS" ] 2>/dev/null || return 1
    echo "$left"
}

report() {
    local left
    left="$(days_left "$LEAF_PEM" 2>/dev/null || echo unknown)"
    echo "gen-tls: leaf $LEAF_PEM expires in ${left} day(s); SAN=$HOST_DNS + $HOST_IP (+ host.docker.internal, ::1)"
    echo "gen-tls: CA $CA_PEM, leaf chains to it: $(openssl verify -CAfile "$CA_PEM" "$LEAF_PEM" >/dev/null 2>&1 && echo yes || echo NO)"
    if [ "$left" != unknown ] && [ "$left" -lt "$MIN_DAYS" ] 2>/dev/null; then
        echo "gen-tls: under the ${MIN_DAYS}-day floor - reissue with: bash scripts/gen-tls.sh --force" >&2
        return 1
    fi
    return 0
}

if [ "$MODE" = check ]; then
    if [ ! -s "$LEAF_PEM" ]; then
        echo "gen-tls: no TLS material in $TLS_DIR; run: bash scripts/gen-tls.sh" >&2
        exit 1
    fi
    has_san "$LEAF_PEM" || { echo "gen-tls: leaf carries no usable subjectAltName ($HOST_DNS / $HOST_IP)" >&2; exit 1; }
    if [ -s "$CA_PEM" ]; then
        verifies_against_ca || { echo "gen-tls: leaf is not signed by $CA_PEM; reissue with: bash scripts/gen-tls.sh --force" >&2; exit 1; }
    else
        echo "gen-tls: $CA_PEM missing, so nothing can verify the chain" >&2
        exit 1
    fi
    report || exit 1
    echo "gen-tls: check passed"
    exit 0
fi

if [ "$MODE" != force ]; then
    if left="$(leaf_usable)"; then
        echo "gen-tls: existing leaf is signed by the local CA, has a SAN and ${left} day(s) left - nothing to do (--force to reissue)"
        exit 0
    fi
fi

mkdir -p "$TLS_DIR"
# Under secrets/tls (ignored) rather than /tmp, so every path handed to the native Windows openssl
# stays relative and needs no MSYS path translation at all.
TMP="$(mktemp -d -p "$TLS_DIR")"
cleanup() {
    rm -rf "$TMP" 2>/dev/null
    rm -f "$TLS_DIR/ca.pem.new" "$TLS_DIR/ca-key.pem.new" \
          "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/privkey.pem.new" 2>/dev/null
}
trap cleanup EXIT

if [ ! -s "$CA_KEY" ] || [ ! -s "$CA_PEM" ] || { [ "$MODE" = force ] && [ "${TLS_RENEW_CA:-0}" = 1 ]; }; then
    openssl req -x509 -newkey rsa:2048 -sha256 -nodes -keyout "$CA_KEY.new" -out "$CA_PEM.new" \
        -days "$CA_DAYS" -subj "/O=SeatFlow/CN=SeatFlow Local CA" \
        -addext "basicConstraints=critical,CA:TRUE" \
        -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1 || {
        echo "gen-tls: could not create the local CA" >&2; exit 1; }
    mv "$CA_KEY.new" "$CA_KEY"
    mv "$CA_PEM.new" "$CA_PEM"
    chmod 600 "$CA_KEY" 2>/dev/null || true
    echo "gen-tls: wrote local CA $CA_PEM ($CA_DAYS days)"
fi

openssl req -newkey rsa:2048 -sha256 -nodes -keyout "$TMP/leaf-key.pem" -out "$TMP/leaf.csr" \
    -subj "/O=SeatFlow/CN=$HOST_DNS" >/dev/null 2>&1 || { echo "gen-tls: leaf request failed" >&2; exit 1; }

# The IPv6 loopback is spelled out in full: `IP:::1` makes OpenSSL 3.5 fail with
# "a2i_GENERAL_NAME:bad ip address", which would leave the leaf unsigned.
cat > "$TMP/leaf.ext" <<EOF
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:$HOST_DNS, DNS:host.docker.internal, IP:$HOST_IP, IP:0:0:0:0:0:0:0:1
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
EOF

openssl x509 -req -in "$TMP/leaf.csr" -CA "$CA_PEM" -CAkey "$CA_KEY" -CAcreateserial \
    -days "$LEAF_DAYS" -sha256 -extfile "$TMP/leaf.ext" -out "$TMP/leaf.pem" >/dev/null 2>&1 || {
    echo "gen-tls: leaf signing failed" >&2; exit 1; }

# The mounted names stay unchanged (Compose mounts fullchain.pem + privkey.pem read-only), so the
# only restart needed is the admin container picking up the new bytes.
cat "$TMP/leaf.pem" "$CA_PEM" > "$TLS_DIR/fullchain.pem.new"
cp "$TMP/leaf-key.pem" "$TLS_DIR/privkey.pem.new"
chmod 600 "$TLS_DIR/privkey.pem.new" 2>/dev/null || true
mv "$TLS_DIR/fullchain.pem.new" "$LEAF_PEM"
mv "$TLS_DIR/privkey.pem.new" "$LEAF_KEY"
rm -f "$TLS_DIR/ca.srl" >/dev/null 2>&1
echo "gen-tls: wrote $LEAF_PEM (leaf + CA chain) and $LEAF_KEY, $LEAF_DAYS days"

report || exit 1

cat <<'EOF'

Next steps:
  docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d admin
  curl --cacert secrets/tls/ca.pem https://127.0.0.1:8081/healthz
One-time, so the browser stops warning (current user store, no admin rights needed):
  certutil -user -addstore -f ROOT secrets/tls/ca.pem
To undo that trust later:
  certutil -user -delstore ROOT "SeatFlow Local CA"
EOF
exit 0
