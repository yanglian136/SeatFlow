#!/usr/bin/env bash
# Credential / port-exposure gate. ASCII only: runs under Git Bash on a zh-CN Windows host.
# Fails when a runnable default secret comes back, when Compose carries plaintext
# credentials, when data ports get published again, or when secret files get staged.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FAILED=0

fail() {
    echo "FAIL: $1"
    FAILED=1
}

pass() {
    echo "ok:   $1"
}

# 1. application.yml must not carry a non-empty default for sensitive keys.
APP_YML="src/main/resources/application.yml"
if [ -f "$APP_YML" ]; then
    HITS="$(grep -nE '(password|secret)[[:space:]]*:[[:space:]]*\$\{[A-Z_]+:[^}]+\}' "$APP_YML" || true)"
    if [ -n "$HITS" ]; then
        fail "$APP_YML has a non-empty secret default:"
        echo "$HITS"
    else
        pass "$APP_YML has no non-empty secret defaults"
    fi

    LITERAL="$(grep -nE '(password|secret)[[:space:]]*:[[:space:]]*[^$#{[:space:]]' "$APP_YML" || true)"
    if [ -n "$LITERAL" ]; then
        fail "$APP_YML has a literal credential value:"
        echo "$LITERAL"
    else
        pass "$APP_YML has no literal credentials"
    fi
else
    fail "$APP_YML is missing"
fi

# 2. Compose files must use secret files, not inline credentials.
for compose in docker-compose.yml docker-compose.dev.yml docker-compose.tls.yml docker-compose.observability.yml; do
    [ -f "$compose" ] || continue
    INLINE="$(grep -nE '^[[:space:]]*(MYSQL_(ROOT_)?PASSWORD|ADMIN_PASSWORD|JWT_SECRET|SPRING_DATASOURCE_PASSWORD)[[:space:]]*:' "$compose" || true)"
    if [ -n "$INLINE" ]; then
        fail "$compose sets credentials inline (use *_FILE + secrets:):"
        echo "$INLINE"
    else
        pass "$compose has no inline credentials"
    fi
done

# 3. Production Compose must publish only the admin port, bound to loopback.
for prod in docker-compose.yml docker-compose.tls.yml; do
    [ -f "$prod" ] || continue
    PROD_NONLOOPBACK="$(grep -nE '"[0-9]{2,5}:[0-9]{2,5}' "$prod" | grep -v '127\.0\.0\.1:' || true)"
    if [ -n "$PROD_NONLOOPBACK" ]; then
        fail "$prod binds ports beyond loopback:"
        echo "$PROD_NONLOOPBACK"
    else
        pass "$prod binds published ports to 127.0.0.1 only"
    fi
done
if [ -f docker-compose.yml ]; then
    PUBLISHED="$(awk '
        /^  [a-z][a-z]*:/     { service = $1; sub(/:/, "", service) }
        /^[[:space:]]*-[[:space:]]*"?[0-9].*:[0-9].*"?$/ { print service "|" $0 }
    ' docker-compose.yml || true)"
    BAD="$(echo "$PUBLISHED" | grep -vE '^(admin\||$)' || true)"
    if [ -n "$BAD" ]; then
        fail "only the admin service may publish host ports in docker-compose.yml:"
        echo "$BAD"
    else
        pass "production Compose publishes host ports for admin only"
    fi
fi

# 4. Dev overlay ports must be loopback-bound.
if [ -f docker-compose.dev.yml ]; then
    NONLOOPBACK="$(grep -nE '"[0-9]+:[0-9]+' docker-compose.dev.yml | grep -v '127.0.0.1' || true)"
    if [ -n "$NONLOOPBACK" ]; then
        fail "docker-compose.dev.yml binds ports beyond loopback:"
        echo "$NONLOOPBACK"
    else
        pass "docker-compose.dev.yml binds to 127.0.0.1 only"
    fi
fi

# 5. Optional observability overlay: Prometheus UI is for the deploy host, never the network.
if [ -f docker-compose.observability.yml ]; then
    OBS_NONLOOPBACK="$(grep -nE '"[0-9]+:[0-9]+' docker-compose.observability.yml | grep -v '127.0.0.1' || true)"
    if [ -n "$OBS_NONLOOPBACK" ]; then
        fail "docker-compose.observability.yml binds ports beyond loopback:"
        echo "$OBS_NONLOOPBACK"
    else
        pass "docker-compose.observability.yml binds to 127.0.0.1 only"
    fi
fi

# 5. Secret material must stay out of the repository.
TRACKED="$(git ls-files secrets/ 2>/dev/null || true)"
UNEXPECTED="$(echo "$TRACKED" | grep -vE '^$|secrets/README\.md|secrets/\.gitignore' || true)"
if [ -n "$UNEXPECTED" ]; then
    fail "secret files are tracked by git:"
    echo "$UNEXPECTED"
else
    pass "only secrets/README.md and secrets/.gitignore are tracked"
fi

STAGED="$(git diff --cached --name-only 2>/dev/null | grep -E 'secrets/.*\.txt|secrets/tls/' || true)"
if [ -n "$STAGED" ]; then
    fail "secret files are staged for commit:"
    echo "$STAGED"
else
    pass "no secret files staged"
fi

# 6. Image builds must never be able to see secret material, even if someone later adds a
#    whole-context COPY into the backend Dockerfile.
if [ -f .dockerignore ]; then
    if grep -qE '^secrets/?$' .dockerignore; then
        pass ".dockerignore excludes secrets/ from the build context"
    else
        fail ".dockerignore does not exclude secrets/ - a future 'COPY . .' would bake the"
        echo "       local passwords into the image. Add a 'secrets/' line to .dockerignore."
    fi
else
    fail ".dockerignore is missing; the whole repository becomes the image build context"
fi

# 7. Report any whole-context copy in the root build so the reviewer knows what to look at.
if [ -f docker/Dockerfile ]; then
    WHOLE="$(grep -nE '^[[:space:]]*COPY[[:space:]]+(\[[^]]*\][[:space:]]*)?\.' docker/Dockerfile || true)"
    if [ -n "$WHOLE" ]; then
        if grep -qE '^secrets/?$' .dockerignore 2>/dev/null; then
            echo "note:   docker/Dockerfile copies the build context; secrets stay out only"
            echo "        because .dockerignore excludes them:"
            echo "$WHOLE"
        else
            fail "docker/Dockerfile copies the whole context without a secrets/ exclusion:"
            echo "$WHOLE"
        fi
    else
        pass "docker/Dockerfile copies only pom/src/artifacts, not the whole context"
    fi
fi

LOCAL_ENV="secrets/local-env.properties"
if [ -f "$LOCAL_ENV" ] && [ -f secrets/admin_password.txt ]; then
    # local-env.properties is derived, so a stale ADMIN_PASSWORD means an IDE re-seed would create
    # an admin whose password disagrees with secrets/admin_password.txt and the docs.
    ENV_ADMIN="$(grep -m1 '^ADMIN_PASSWORD=' "$LOCAL_ENV" | cut -d= -f2- | tr -d '\r')"
    TXT_ADMIN="$(cat secrets/admin_password.txt | tr -d '\r\n')"
    if [ "$ENV_ADMIN" = "$TXT_ADMIN" ]; then
        pass "$LOCAL_ENV agrees with secrets/admin_password.txt"
    else
        fail "$LOCAL_ENV carries a stale ADMIN_PASSWORD; run scripts/init-secrets.sh to regenerate it"
    fi
else
    pass "no local-env.properties / admin_password.txt pair to compare"
fi

# 9. Every secret file Compose references must exist and stay untracked, and the container
#    admin credential must not be the same file the host IDE reads - lib_admin_login rotates
#    whatever it logs in with, so a shared file would clobber the other stack's credential.
if [ -f docker-compose.yml ]; then
    COMPOSE_SECRET_REFS="$(awk '
        /^secrets:[[:space:]]*$/ { inblk = 1; next }
        inblk && /^[^[:space:]]/ { inblk = 0 }
        inblk && /^[[:space:]]+file:/ { sub(/^[[:space:]]+file:[[:space:]]*/, ""); gsub(/"/, ""); sub(/^\.\//, ""); print }
    ' docker-compose.yml)"
    MISSING=""
    for ref in $COMPOSE_SECRET_REFS; do
        if [ ! -f "$ref" ]; then
            MISSING="$MISSING$ref"$'\n'
        elif [ -n "$(git ls-files "$ref")" ]; then
            fail "Compose secret $ref is tracked by git"
        fi
    done
    if [ -n "$MISSING" ]; then
        fail "docker-compose.yml references secret files that do not exist:"
        printf '%s' "$MISSING"
        echo "       run scripts/init-secrets.sh to generate them"
    else
        pass "every Compose secret file exists and is untracked"
    fi

    if grep -qE '^[[:space:]]+file:[[:space:]]*\.?/?secrets/admin_password\.container\.txt' docker-compose.yml; then
        pass "Compose uses the dedicated container admin credential"
    else
        fail "docker-compose.yml does not point seatflow_admin_password at"
        echo "       secrets/admin_password.container.txt - the container login would share (and"
        echo "       rotate) the host IDE credential in secrets/admin_password.txt"
    fi
fi

if [ -f docker-compose.yml ] && [ -f secrets/admin_password.container.txt ]; then
    if cmp -s secrets/admin_password.txt secrets/admin_password.container.txt; then
        echo "note:   secrets/admin_password.txt and .container.txt hold the same value; that is"
        echo "        fine for a fresh stack, and container logins rotate only the container file."
    else
        echo "note:   the host and container admin credentials differ - expected after either stack"
        echo "        rotates; each side reads only its own file."
    fi
    pass "host and container admin credentials are separate files"
fi

# 10. The managed IDE endpoint block is either complete or absent. The recorded incident was
#     init-secrets.sh truncating local-env.properties and taking the block with it: REDIS_PORT then
#     falls back to application.yml's default, the IDE connects to a different server than the one
#     the operator started, and nothing complains.
# shellcheck source=scripts/lib-local-endpoints.sh
. scripts/lib-local-endpoints.sh
if [ -f "$ENDPOINT_FILE" ] && grep -qF -- "$ENDPOINT_BEGIN" "$ENDPOINT_FILE"; then
    INCOMPLETE=""
    for ep_key in DB_HOST DB_PORT REDIS_HOST REDIS_PORT; do
        [ -n "$(endpoint_value "$ep_key")" ] || INCOMPLETE="$INCOMPLETE $ep_key"
    done
    if [ -n "$INCOMPLETE" ]; then
        fail "$ENDPOINT_FILE has the managed block but no value for:$INCOMPLETE"
        echo "       the IDE would silently use application.yml defaults for those keys."
        echo "       rewrite the whole block with: bash scripts/dev-offline.sh up   (or setup-host-db.sh)"
    else
        pass "IDE endpoint block is complete: $(endpoint_state)"
    fi
else
    pass "no IDE endpoint block (the app uses application.yml's own defaults)"
fi

if [ "$FAILED" -ne 0 ]; then
    echo
    echo "Secret gate FAILED."
    exit 1
fi

echo
echo "Secret gate passed."
