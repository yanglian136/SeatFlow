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

# Derived, not a fifth secret: application.yml's placeholders (JWT_SECRET, DB_PASSWORD,
# REDIS_PASSWORD, ADMIN_PASSWORD) read this file through spring.config.import when no container
# secrets are mounted, which is the case for an IDE run. Regenerated on every invocation so it can
# never disagree with the *.txt files above.
LOCAL_ENV="$SECRETS/local-env.properties"
{
    printf 'JWT_SECRET=%s\n' "$(cat "$SECRETS/jwt_secret.txt")"
    printf 'DB_PASSWORD=%s\n' "$(cat "$SECRETS/mysql_password.txt")"
    printf 'REDIS_PASSWORD=%s\n' "$(cat "$SECRETS/redis_password.txt")"
    printf 'ADMIN_PASSWORD=%s\n' "$(cat "$SECRETS/admin_password.txt")"
} > "$LOCAL_ENV"
chmod 600 "$LOCAL_ENV" 2>/dev/null || true
echo "wrote $LOCAL_ENV (git-ignored, regenerated from the files above)"

echo "Secrets are ready under $SECRETS (do not commit *.txt)."
