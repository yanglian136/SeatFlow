#!/usr/bin/env bash
# Generate local Docker secrets. Files are ignored by git; use FORCE=1 to rotate.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECRETS="$ROOT/secrets"
mkdir -p "$SECRETS"

if ! command -v openssl >/dev/null 2>&1; then
    echo "openssl is required" >&2
    exit 1
fi

write_secret() {
    local file="$1"
    local bytes="$2"
    if [ -f "$file" ] && [ "${FORCE:-0}" != "1" ]; then
        echo "keep existing $file"
        return
    fi
    openssl rand -hex "$bytes" | tr -d '\r\n' > "$file"
    chmod 600 "$file"
    echo "generated $file"
}

write_secret "$SECRETS/mysql_root_password.txt" 24
write_secret "$SECRETS/mysql_password.txt" 24
write_secret "$SECRETS/redis_password.txt" 24
write_secret "$SECRETS/jwt_secret.txt" 32

if [ ! -f "$SECRETS/admin_password.txt" ] || [ "${FORCE:-0}" = "1" ]; then
    printf 'Admin@%s' "$(openssl rand -hex 8)" > "$SECRETS/admin_password.txt"
    chmod 600 "$SECRETS/admin_password.txt"
    echo "generated $SECRETS/admin_password.txt"
else
    echo "keep existing $SECRETS/admin_password.txt"
fi

echo "Secrets are ready under $SECRETS (do not commit *.txt)."
