#!/usr/bin/env bash
# Shared admin login for scripts that drive the API (smoke-container.sh, seed-demo.sh).
#
# Since V2.4 a freshly seeded admin carries "must change password": its token is only accepted by
# GET /api/users/me, PUT /api/users/me/password and POST /api/auth/logout. This helper completes
# that change to a deterministic value derived from the bootstrap secret and writes it back to
# the stack's own password file (see ADMIN_PASSWORD_FILE below), so that file stays the source of
# truth for the current password.
# Deriving instead of random keeps the rotated password recoverable from the seed even if the
# file write is lost. This is a demo/CI convenience: a real deployment should let a human set the
# password and then stop relying on this rotation.
#
# Requires from the caller: CURL (e.g. "curl -sk"), API, SECRETS, and optionally ADMIN_STUDENT_NO.
# Prints the token on stdout; diagnostics go to stderr so command substitution stays clean.
# ASCII only on purpose.

: "${ADMIN_STUDENT_NO:=admin}"
# Which file records the CURRENT admin password of the stack being driven. One file cannot serve
# two databases: this helper rotates the bootstrap password on first login and writes the result
# back, so a shared file means whichever stack ran last silently becomes the source of truth for
# the other one - the host IDE run and the compose stack then both "have the right password" until
# the other is touched. Container-facing callers set this to admin_password.container.txt.
: "${ADMIN_PASSWORD_FILE:=admin_password.txt}"

admin_secret_file() { printf '%s/%s' "$SECRETS" "$ADMIN_PASSWORD_FILE"; }

_lib_redis_get() {
    # The password is read inside the container: `-e RPID="$(cat file)"` would leave it in the
    # host docker process' argv, readable by any local process.
    docker exec -i seatflow-redis \
        sh -c 'redis-cli -a "$(cat /run/secrets/redis_password)" --no-auth-warning get '"$1" </dev/null | tr -d '\r'
}

_lib_captcha_id() {
    # _lib_captcha_id -> a captchaId, retried. /api/auth/captcha is rate-limited per IP (HTTP 429
    # with a code-only body), and a burst of verification attempts - a retrying login, several
    # scripts in a row - can land on it. Without the retry the caller blames the password file.
    local attempt cap cid
    for attempt in 1 2 3 4; do
        cap="$($CURL "$API/auth/captcha")"
        cid="$(printf '%s' "$cap" | sed -n 's/.*"captchaId":"\([^"]*\)".*/\1/p')"
        if [ -n "$cid" ]; then
            printf '%s' "$cid"
            return 0
        fi
        if [ "$attempt" = "4" ]; then
            echo "admin-auth: no captchaId in the response ($(printf '%s' "$cap" | head -c 120))" >&2
            return 1
        fi
        echo "admin-auth: captcha request throttled or empty, retrying in 15s (attempt $attempt)" >&2
        sleep 15
    done
    return 1
}

_lib_login_once() {
    # _lib_login_once <password> -> raw login response body on stdout
    local cid code
    cid="$(_lib_captcha_id)" || return 1
    code="$(_lib_redis_get "seatflow:captcha:$cid")"
    if [ -z "$code" ]; then
        echo "admin-auth: captcha code missing in Redis for $cid" >&2
        return 1
    fi
    # The JSON arrives on stdin: `-d '{"password":…}'` leaves the admin password in curl's own
    # argv on the host, which any local process can read - the same class as the docker exec
    # `-e MP="$(cat …)"` sites fixed in the other scripts.
    printf '{"studentNo":"%s","password":"%s","captchaId":"%s","captchaCode":"%s"}' \
        "$ADMIN_STUDENT_NO" "$1" "$cid" "$code" |
        $CURL -X POST "$API/auth/admin/login" -H 'Content-Type: application/json' --data-binary @-
}

_lib_login_body() {
    # Retries the per-IP login limit, like the student logins in the callers.
    local attempt body
    for attempt in 1 2 3; do
        body="$(_lib_login_once "$1")"
        if ! printf '%s' "$body" | grep -q '"code":10005'; then
            printf '%s' "$body"
            return 0
        fi
        if [ "$attempt" -lt 3 ]; then
            echo "admin-auth: login rate-limited, waiting 20s (attempt $attempt)" >&2
            sleep 20
        fi
    done
    printf '%s' "$body"
}

_lib_token_of() {
    printf '%s' "$1" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p'
}

lib_admin_login() {
    local pw body token newpw adminfile
    adminfile="$(admin_secret_file)"
    pw="${ADMIN_PASSWORD:-$(cat "$adminfile" 2>/dev/null || true)}"
    if [ -z "$pw" ]; then
        echo "admin-auth: no admin password (set ADMIN_PASSWORD or $adminfile)" >&2
        return 1
    fi

    body="$(_lib_login_body "$pw")" || return 1
    token="$(_lib_token_of "$body")"
    if [ ${#token} -lt 40 ]; then
        echo "admin-auth: admin login failed: $(printf '%s' "$body" | head -c 200)" >&2
        echo "admin-auth: if the password was changed in the console, update $adminfile or set ADMIN_PASSWORD" >&2
        return 1
    fi

    if printf '%s' "$body" | grep -q '"passwordChangeRequired":true'; then
        newpw="Admin@$(printf '%s' "$pw" | sha256sum | cut -c1-16)"
        body="$(printf '{"oldPassword":"%s","newPassword":"%s"}' "$pw" "$newpw" |
            $CURL -X PUT "$API/users/me/password" -H "Authorization: Bearer $token" \
                -H 'Content-Type: application/json' --data-binary @-)"
        if ! printf '%s' "$body" | grep -q '"code":0'; then
            echo "admin-auth: forced password change failed: $(printf '%s' "$body" | head -c 200)" >&2
            return 1
        fi
        printf '%s' "$newpw" > "$adminfile.tmp"
        chmod 600 "$adminfile.tmp" 2>/dev/null || true
        mv "$adminfile.tmp" "$adminfile"
        echo "admin-auth: bootstrap password rotated, $ADMIN_PASSWORD_FILE updated" >&2

        body="$(_lib_login_body "$newpw")" || return 1
        token="$(_lib_token_of "$body")"
        if [ ${#token} -lt 40 ]; then
            echo "admin-auth: re-login after rotation failed: $(printf '%s' "$body" | head -c 200)" >&2
            return 1
        fi
    fi

    printf '%s' "$token"
}
