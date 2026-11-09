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

# 3. Production Compose must publish only the admin port, and only on loopback (127.0.0.1 or ::1).
#    Asked of Compose itself rather than by reading YAML: the overlays mix block style with flow
#    style + `!override`, and a text scan that understands one silently stops seeing the other.
# shellcheck source=scripts/lib-loopback-ports.sh
. scripts/lib-loopback-ports.sh
for combo in "docker-compose.yml" "docker-compose.yml|docker-compose.tls.yml" \
             "docker-compose.yml|docker-compose.dev.yml" "docker-compose.yml|docker-compose.observability.yml"; do
    IFS='|' read -ra COMBO_FILES <<< "$combo"
    ARGS=()
    PRESENT=()
    for f in "${COMBO_FILES[@]}"; do
        [ -f "$f" ] || continue
        ARGS+=(-f "$f")
        PRESENT+=("$f")
    done
    [ "${#ARGS[@]}" -gt 0 ] || continue
    label="$(printf '%s + ' "${PRESENT[@]}" | sed 's/ + $//')"
    if command -v docker >/dev/null 2>&1; then
        if REPORT="$(published_port_report "${ARGS[@]}" 2>/dev/null)"; then
            pass "$label publishes only loopback ($REPORT)"
        else
            fail "$label publishes beyond loopback:"
            printf '%s\n' "$REPORT" | sed -n '/NONLOOPBACK/,$p' | tail -n +2 | sed 's/^/        /'
            echo "       prefix each mapping with 127.0.0.1: or [::1]: (a bare \":8081:443\" means every interface)"
        fi
    else
        # No Docker to ask. Fall back to the coarse text net and say so, instead of pretending the
        # stronger check ran.
        TEXT="$(grep -nE '^[[:space:]]*-[[:space:]]*"?:[0-9]+:[0-9]+|0\.0\.0\.0:[0-9]+:[0-9]+' "${ARGS[@]}" 2>/dev/null || true)"
        if [ -n "$TEXT" ]; then
            fail "$label has a mapping that reads as non-loopback (text fallback, docker CLI missing):"
            echo "$TEXT"
        else
            pass "$label looks loopback-bound (text fallback: docker CLI is not installed)"
        fi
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

# 11. The TLS material the admin gateway mounts has to be a certificate a browser can accept.
#     The recorded incident: the leaf in secrets/tls/ was created once with `openssl req -x509
#     -days 1` and no extension section, expired on 2026-11-01, never had a subjectAltName, and no
#     gate noticed because every probe in this repo switches verification off. This is the static
#     half; scripts/check-tls.sh is the live half.
TLS_LEAF="secrets/tls/fullchain.pem"
TLS_KEY="secrets/tls/privkey.pem"
TLS_CA="secrets/tls/ca.pem"
if [ -f "$TLS_LEAF" ] || [ -f "$TLS_KEY" ]; then
    if [ ! -f "$TLS_LEAF" ] || [ ! -f "$TLS_KEY" ]; then
        fail "secrets/tls/ has a half pair: $([ -f "$TLS_LEAF" ] && echo "$TLS_KEY" || echo "$TLS_LEAF") is missing"
        echo "       docker-compose.tls.yml mounts both; issue them together with: bash scripts/gen-tls.sh"
    elif [ ! -f "$TLS_CA" ]; then
        fail "$TLS_LEAF exists but $TLS_CA does not - nothing can verify the chain"
        echo "       run: bash scripts/gen-tls.sh --force"
    else
        TLS_EXT="$(openssl x509 -in "$TLS_LEAF" -noout -ext subjectAltName 2>/dev/null || true)"
        SAN_OK=1
        case "$TLS_EXT" in *"IP Address:127.0.0.1"*) ;; *) SAN_OK=0 ;; esac
        case "$TLS_EXT" in *"DNS:localhost"*) ;; *) SAN_OK=0 ;; esac
        if [ "$SAN_OK" = 1 ]; then
            pass "leaf SAN covers 127.0.0.1 and localhost"
        else
            fail "$TLS_LEAF has no usable subjectAltName (Chrome/Edge ignore CN and refuse it)"
            echo "       reissue with: bash scripts/gen-tls.sh --force"
        fi
        if openssl verify -CAfile "$TLS_CA" "$TLS_LEAF" >/dev/null 2>&1; then
            pass "leaf chains to $TLS_CA"
        else
            fail "$TLS_LEAF does not chain to $TLS_CA"
            echo "       reissue with: bash scripts/gen-tls.sh --force"
        fi
        TLS_END="$(openssl x509 -in "$TLS_LEAF" -noout -enddate 2>/dev/null | cut -d= -f2)"
        TLS_LEFT=$(( ( $(date -u -d "$TLS_END" +%s 2>/dev/null || echo 0) - $(date -u +%s) ) / 86400 ))
        if [ "$TLS_LEFT" -lt 30 ] 2>/dev/null; then
            fail "leaf expires in ${TLS_LEFT} day(s) - under the 30-day floor"
            echo "       reissue and reload: bash scripts/gen-tls.sh --force && bash scripts/up-demo.sh"
        else
            pass "leaf is valid for another ${TLS_LEFT} day(s)"
        fi
        # The private key and the leaf must match, or nginx starts happily and every handshake dies.
        LEAF_PUB="$(openssl x509 -in "$TLS_LEAF" -noout -pubkey 2>/dev/null | openssl sha256 2>/dev/null | awk '{print $NF}')"
        KEY_PUB="$(openssl pkey -in "$TLS_KEY" -pubout 2>/dev/null | openssl sha256 2>/dev/null | awk '{print $NF}')"
        if [ -z "$LEAF_PUB" ] || [ -z "$KEY_PUB" ]; then
            fail "$TLS_LEAF or $TLS_KEY is not readable as a certificate/key pair"
            echo "       reissue both with: bash scripts/gen-tls.sh --force"
        elif [ "$LEAF_PUB" != "$KEY_PUB" ]; then
            fail "$TLS_KEY does not match $TLS_LEAF"
            echo "       reissue both with: bash scripts/gen-tls.sh --force"
        else
            pass "leaf and private key match"
        fi
    fi
fi

# 12. No long HSTS pin on a local certificate. A recorded pin turns the next lapsed leaf into a
#     full-page block with no "proceed" link, which is how an expiring certificate stops being a
#     renew-it problem and becomes "I cannot open the admin page at all".
if [ -f web-admin/nginx-tls.conf ]; then
    HSTS_MAX="$(grep -oE 'max-age=[0-9]+' web-admin/nginx-tls.conf | head -1 | cut -d= -f2)"
    if [ -z "$HSTS_MAX" ]; then
        pass "nginx-tls.conf sends no HSTS pin"
    elif [ "$HSTS_MAX" -le 2592000 ] 2>/dev/null; then
        pass "HSTS max-age is ${HSTS_MAX}s (30 days or less) - a lapsed leaf stays dismissible"
    else
        fail "nginx-tls.conf pins HSTS for ${HSTS_MAX}s on a certificate this repo renews by hand"
        echo "       a browser that recorded it cannot bypass the next expiry; keep max-age <= 2592000"
    fi
fi

if [ "$FAILED" -ne 0 ]; then
    echo
    echo "Secret gate FAILED."
    exit 1
fi

echo
echo "Secret gate passed."
