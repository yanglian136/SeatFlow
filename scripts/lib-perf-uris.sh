#!/usr/bin/env bash
# Single source of truth for the fixed perf probes.
#
# Two scripts used to keep their own copy of this list: scripts/smoke-container.sh fired the burst
# at some request paths, and scripts/perf-snapshot.sh judged a hand-written array of micrometer uri
# patterns. Nothing connected them, so the failure modes were silent in both directions - a probe
# fired at an endpoint the snapshot never reads, or a snapshot row that can never reach MIN_SAMPLES
# because nobody generates its traffic. scripts/check-perf-uris.sh enforces the sync, in the same
# spirit as the future_grid matrix vs call-site check in scripts/test-slot-window.sh.
#
# Format: "<micrometer uri pattern>|<request path relative to $API>"
# A path may use the placeholders PROBE_ROOM and PROBE_DATE; the smoke substitutes them with a real
# room id and a future slot date at run time.
PERF_PROBES=(
    "/api/users/me|/users/me"
    "/api/rooms/{id}/slots|/rooms/PROBE_ROOM/slots?date=PROBE_DATE"
    "/api/reservations/my|/reservations/my"
    "/api/notifications/my|/notifications/my"
    # The board is public and cached, so 30 back-to-back probes mostly measure the snapshot HIT path -
    # which is exactly the thing that can silently stop working (window <= poll period, or a stack
    # started with OVERVIEW_SNAPSHOT_SECONDS=0). perf-snapshot.sh labels the row with the loads/hits
    # delta of the same window so nobody reads it as "30 full sweeps".
    # This is not a rate-limit exception: the gateway allows 60/minute per IP and 30 probes fit inside
    # that with room for the smoke's own board calls - measured, 30 requests, every one HTTP 200.
    "/api/public/overview|/public/overview"
)

# Judged against the absolute budget only. These are deliberately NOT probed up to MIN_SAMPLES:
# /api/auth/login is limited to 5 requests/minute per IP and POST /api/reservations to 10/minute
# plus the per-day seat rules, so forcing them to the bar would mean routing around a security
# limit or inventing bookings.
PERF_THIN_URIS=(
    "/api/reservations"
    "/api/auth/login"
)

# The micrometer pattern for the slot query, declared once because two other places have to agree
# on it: perf-snapshot.sh attaches the cache-hit ratio note to exactly this row (a hot-cache read
# must not be read as mixed load), and scripts/check-perf-uris.sh asserts the probe set contains
# exactly one "/slots" pattern and that it is this one. A literal in each file would drift silently.
PERF_SLOTS_PATTERN="/api/rooms/{id}/slots"

# Same discipline for the board row: perf-snapshot.sh attaches the snapshot built/served note to
# exactly this pattern, and scripts/check-perf-uris.sh asserts the probe set contains it and that the
# snapshot binds the variable instead of a literal. Without the rule, renaming the endpoint would
# quietly drop the note that tells a reader the row is mostly the cache-hit path.
PERF_OVERVIEW_PATTERN="/api/public/overview"

# How many probe entries target a slots path. Zero means the cache note vanished without anybody
# noticing; more than one makes "the hot-cache row" ambiguous.
perf_slots_pattern_count() {
    local entry pattern n=0
    for entry in "${PERF_PROBES[@]}"; do
        pattern="${entry%%|*}"
        case "$pattern" in
            */slots) n=$((n + 1)) ;;
        esac
    done
    printf '%s' "$n"
}

perf_probe_patterns() {
    local entry
    for entry in "${PERF_PROBES[@]}"; do
        printf '%s\n' "${entry%%|*}"
    done
}

perf_probe_paths() {
    local entry
    for entry in "${PERF_PROBES[@]}"; do
        printf '%s\n' "${entry#*|}"
    done
}

# The snapshot's default uri set: every probed pattern, then the thin ones.
perf_snapshot_uris() {
    perf_probe_patterns
    local uri
    for uri in "${PERF_THIN_URIS[@]}"; do
        printf '%s\n' "$uri"
    done
}

# derive_pattern <request path> -> the micrometer pattern that path must land on.
# Drops the query string, turns PROBE_ROOM into the {id} placeholder, and prefixes the /api context.
derive_pattern() {
    local path="${1%%\?*}"
    path="${path//PROBE_ROOM/{id\}}"
    printf '/api%s' "$path"
}
