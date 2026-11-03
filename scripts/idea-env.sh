#!/usr/bin/env bash
# Print the environment a direct IDE run of SeatFlowApplication needs.
#
# Why this exists: application.yml keeps empty defaults for the four credentials on purpose. In
# the container they arrive through SPRING_CONFIG_IMPORT=optional:configtree:/run/secrets/, so no
# image or repo ever holds a value. An IDE run has no such injection, so the first thing to start
# is JwtService's guard: "seatflow.jwt.secret must be at least 32 bytes". Paste what this prints
# into the run configuration's Environment field and the guard is satisfied.
#
# The IDE path still needs the databases: docker compose -f docker-compose.yml -f
# docker-compose.dev.yml up -d mysql redis (127.0.0.1:13308 and 127.0.0.1:16380, which are the
# host/port defaults in application.yml).
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SECRETS="$ROOT/secrets"

missing=0
for f in jwt_secret.txt mysql_password.txt redis_password.txt admin_password.txt; do
    if [ ! -f "$SECRETS/$f" ]; then
        echo "idea-env: missing secrets/$f - run: bash scripts/init-secrets.sh" >&2
        missing=1
    fi
done
[ "$missing" = "1" ] && exit 1

echo "idea-env: printing local secrets to stdout; do not paste them into an issue or a chat" >&2

JWT_SECRET="$(cat "$SECRETS/jwt_secret.txt")"
DB_PASSWORD="$(cat "$SECRETS/mysql_password.txt")"
REDIS_PASSWORD="$(cat "$SECRETS/redis_password.txt")"
ADMIN_PASSWORD="$(cat "$SECRETS/admin_password.txt")"

# One line, semicolon separated: that is the form IDEA's Environment field takes.
printf 'JWT_SECRET=%s;DB_PASSWORD=%s;REDIS_PASSWORD=%s;ADMIN_PASSWORD=%s\n' \
    "$JWT_SECRET" "$DB_PASSWORD" "$REDIS_PASSWORD" "$ADMIN_PASSWORD"
