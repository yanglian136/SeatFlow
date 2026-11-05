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

# The compose stack gets its own admin credential. Same shape, different file, because
# scripts/lib-admin-auth.sh rotates the bootstrap password on first login and writes the result
# back - one file shared by the host database and the container volume cannot describe both.
if [ ! -f "$SECRETS/admin_password.container.txt" ] || [ "${FORCE:-0}" = "1" ]; then
    printf 'Admin@%s' "$(openssl rand -hex 8)" > "$SECRETS/admin_password.container.txt"
    chmod 600 "$SECRETS/admin_password.container.txt"
    echo "generated $SECRETS/admin_password.container.txt"
else
    echo "keep existing $SECRETS/admin_password.container.txt"
fi

# Derived, not a fifth secret: application.yml's placeholders (JWT_SECRET, DB_PASSWORD,
# REDIS_PASSWORD, ADMIN_PASSWORD) read this file through spring.config.import when no container
# secrets are mounted, which is the case for an IDE run. Regenerated on every invocation so it can
# never disagree with the *.txt files above.
LOCAL_ENV="$SECRETS/local-env.properties"

# The endpoint block is written by scripts/lib-local-endpoints.sh (setup-host-db.sh points the IDE
# at the developer's own MySQL; dev-offline.sh in redis-only mode points it at the private Redis).
# Truncating this file without it silently drops the IDE back onto application.yml's defaults
# (db 13308 / redis 16380), so capture it and put it back.
# shellcheck source=scripts/lib-local-endpoints.sh
. "$ROOT/scripts/lib-local-endpoints.sh"
ENDPOINT_FILE="$LOCAL_ENV"
EP_HOST=""; EP_PORT=""; EP_RHOST=""; EP_RPORT=""; EP_NOTE=""
if [ -f "$LOCAL_ENV" ] && grep -qF -- "$ENDPOINT_BEGIN" "$LOCAL_ENV"; then
    EP_HOST="$(grep -m1 '^DB_HOST=' "$LOCAL_ENV" | cut -d= -f2 | tr -d '\r')"
    EP_PORT="$(grep -m1 '^DB_PORT=' "$LOCAL_ENV" | cut -d= -f2 | tr -d '\r')"
    EP_RHOST="$(grep -m1 '^REDIS_HOST=' "$LOCAL_ENV" | cut -d= -f2 | tr -d '\r')"
    EP_RPORT="$(grep -m1 '^REDIS_PORT=' "$LOCAL_ENV" | cut -d= -f2 | tr -d '\r')"
    # The note is the comment line right after the BEGIN marker - the marker itself also starts
    # with "# ", so a plain "first comment line" grep would re-state the marker as the note.
    EP_NOTE="$(awk -v b="$ENDPOINT_BEGIN" '$0 == b { getline; print; exit }' "$LOCAL_ENV" | sed 's/^# //')"
    case "$EP_NOTE" in
        ---*) EP_NOTE='' ;;
    esac
fi

{
    printf 'JWT_SECRET=%s\n' "$(cat "$SECRETS/jwt_secret.txt")"
    printf 'DB_PASSWORD=%s\n' "$(cat "$SECRETS/mysql_password.txt")"
    printf 'REDIS_PASSWORD=%s\n' "$(cat "$SECRETS/redis_password.txt")"
    printf 'ADMIN_PASSWORD=%s\n' "$(cat "$SECRETS/admin_password.txt")"
} > "$LOCAL_ENV"
chmod 600 "$LOCAL_ENV" 2>/dev/null || true
echo "wrote $LOCAL_ENV (git-ignored, regenerated from the files above)"

if [ -n "$EP_HOST" ] && [ -n "$EP_PORT" ] && [ -n "$EP_RHOST" ] && [ -n "$EP_RPORT" ]; then
    endpoint_apply "$EP_HOST" "$EP_PORT" "$EP_RHOST" "$EP_RPORT" \
        "${EP_NOTE:-endpoints preserved by scripts/init-secrets.sh}" \
        && echo "kept IDE endpoints db=$EP_HOST:$EP_PORT redis=$EP_RHOST:$EP_RPORT" \
        || echo "WARNING: could not restore the endpoint block; run scripts/dev-offline.sh up again" >&2
fi

echo "Secrets are ready under $SECRETS (do not commit *.txt)."
