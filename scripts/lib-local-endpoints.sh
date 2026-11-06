#!/usr/bin/env bash
# Shared helper: record which database/Redis an IDE run should connect to.
#
# Why this is a file of its own: two scripts need to write the same block - dev-offline.sh (its own
# private servers) and setup-host-db.sh (the developer's real MySQL on 3306). Two copies of the
# marker text would drift, and drift here means an IDE silently connecting to the wrong instance,
# which is exactly the "where did my data go" incident this repo already had once.
#
# The block lives in secrets/local-env.properties, which application.yml imports as a fallback:
#   spring.config.import: ${SPRING_CONFIG_IMPORT:optional:file:./secrets/local-env.properties}
# The keys below are the same names application.yml's placeholders already use, so this never
# outranks a real environment variable, the container's configtree secrets, or the integration
# profile's TEST_* values.
#
# Source it, then call endpoint_apply / endpoint_clear. ASCII only on purpose.

ENDPOINT_FILE="${ENDPOINT_FILE:-secrets/local-env.properties}"
ENDPOINT_BEGIN='# --- local endpoints (managed by scripts/lib-local-endpoints.sh) ---'
ENDPOINT_END='# --- end local endpoints ---'

endpoint_strip() {
    [ -f "$ENDPOINT_FILE" ] || return 0
    awk -v b="$ENDPOINT_BEGIN" -v e="$ENDPOINT_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip { print }
    ' "$ENDPOINT_FILE" > "$ENDPOINT_FILE.tmp" && mv "$ENDPOINT_FILE.tmp" "$ENDPOINT_FILE"
}

endpoint_apply() {
    # endpoint_apply <db_host> <db_port> <redis_host> <redis_port> [note]
    local note="${5:-written by scripts/lib-local-endpoints.sh}"
    [ -f "$ENDPOINT_FILE" ] || return 1
    endpoint_strip
    {
        printf '%s\n' "$ENDPOINT_BEGIN"
        printf '# %s\n' "$note"
        printf '# Remove it with the script that wrote it, or: endpoint_clear\n'
        printf 'DB_HOST=%s\nDB_PORT=%s\nREDIS_HOST=%s\nREDIS_PORT=%s\n' "$1" "$2" "$3" "$4"
        printf '%s\n' "$ENDPOINT_END"
    } >> "$ENDPOINT_FILE"
    chmod 600 "$ENDPOINT_FILE" 2>/dev/null || true
    return 0
}

endpoint_clear() {
    endpoint_strip
}

endpoint_value() {
    # endpoint_value <KEY> -> the managed block's value for KEY, empty when there is no block.
    # Reading through here is what stops a caller from re-implementing the file layout, reporting a
    # port it likes, and leaving the port the application actually dials unmentioned.
    [ -f "$ENDPOINT_FILE" ] || return 0
    grep -qF -- "$ENDPOINT_BEGIN" "$ENDPOINT_FILE" || return 0
    grep -m1 "^$1=" "$ENDPOINT_FILE" | cut -d= -f2- | tr -d '\r'
}

endpoint_state() {
    # Prints "db=HOST:PORT redis=HOST:PORT" when the block exists, "unset" otherwise.
    if [ -f "$ENDPOINT_FILE" ] && grep -qF -- "$ENDPOINT_BEGIN" "$ENDPOINT_FILE"; then
        printf 'db=%s:%s redis=%s:%s' \
            "$(endpoint_value DB_HOST)" "$(endpoint_value DB_PORT)" \
            "$(endpoint_value REDIS_HOST)" "$(endpoint_value REDIS_PORT)"
    else
        printf 'unset'
    fi
}
