#!/usr/bin/env bash
# Pure slot-window arithmetic, shared by scripts/smoke-container.sh and scripts/test-slot-window.sh.
#
# Nothing in here talks to the network, and the clock is only read when the caller omits `now`.
# That is what makes the window testable: the matrix test replays every minute across midnight
# instead of waiting for the clock to reach 23:5x.
#
# Why this exists at all: the admin batch endpoint rejects a window whose endTime is not after its
# startTime (ErrorCode 30014). Three smoke flows used to compute "floor(now) + 30..50 minutes" on
# today's date, so after roughly 23:10 the window straddled midnight and the whole gate went red at
# night for a reason that had nothing to do with the code under test.
#
# Deliberately fork-free. `date` costs ~200ms on this Git Bash host and `$(...)` forks too, so a
# few hundred matrix cases through them took minutes: strftime runs in-process via printf %()T and
# results are assigned rather than substituted. Cross-checked against the original date-based
# arithmetic on 39 edge epochs around midnight (2026-11-03): zero differences. The cached UTC
# offset assumes it does not change inside a window that is minutes wide - true for the +08
# deployment zone, which has no DST.
#
# ASCII only on purpose: this runs under Git Bash on a zh-CN Windows host.

__grid_tz_seconds() {
    # __grid_tz_seconds <epoch> -> assigns the local UTC offset in seconds into __GRID_TZ_SEC.
    local z sign hh mm
    [ -n "${__GRID_TZ_SEC:-}" ] && return 0
    printf -v z '%(%z)T' "$1"
    case "$z" in
        -*) sign=-1 ;;
        *)  sign=1 ;;
    esac
    z="${z#[-+]}"
    # 10# because a leading zero would otherwise be read as octal ("08" is not a valid octal).
    hh=$((10#${z:0:2})); mm=$((10#${z:2:2}))
    printf -v __GRID_TZ_SEC '%s' $(( sign * (hh * 3600 + mm * 60) ))
}

__future_grid_into() {
    # __future_grid_into <out_var> <step_seconds> <count> [min_points] [now_epoch]
    #   assigns "<date> <start HH:MM> <end HH:MM> <start_epoch> <slots>"
    #
    # `count` is how many grid points the caller would like, `min_points` (default: count) is how
    # many it actually consumes. Returns exactly `count` points when they all fit before midnight,
    # otherwise trims to what fits, and when even min_points would not fit it moves the whole
    # window just past midnight, where a full day is available.
    #
    # Invariants, each asserted by scripts/test-slot-window.sh:
    #   1. the head, every grid point up to it and the endTime all fall on ONE date;
    #   2. the head is at least 120 seconds ahead of `now` - a slot that starts while the booking
    #      request is still in flight is refused by the app;
    #   3. the head sits on the wall-clock grid (epoch divisible by the step), because slots are
    #      generated from startTime in multiples of durationMinutes;
    #   4. slots >= min_points always.
    local __out="$1" step="$2" count="$3" min_points="${4:-$3}" now="${5:-}"
    local off midnight head room slots end day start_hhmm end_hhmm

    [ -n "$now" ] || printf -v now '%(%s)T' -1
    __grid_tz_seconds "$now"
    off="$__GRID_TZ_SEC"
    midnight=$(( ((now + off) / 86400 + 1) * 86400 - off ))

    head=$(( (now + 120) / step * step + step ))
    room=$(( midnight - head ))
    # The -1 matters: slots == room/step exactly would land endTime on midnight, i.e. on the next
    # date, which is the very thing this helper exists to avoid (and past the room's 23:59 close).
    slots=$(( (room - 1) / step ))
    [ "$slots" -gt "$count" ] && slots="$count"
    if [ "$slots" -lt "$min_points" ]; then
        # Nothing left on today that the flow could use: start over on the next date, where the
        # widest window asked for here (10 x 300s) fits with more than a day to spare.
        head="$midnight"
        slots="$count"
        # Just before midnight the head would land only 60s ahead, inside the booking latency, so
        # keep stepping until the 120s slack the in-date branch gets is restored.
        while [ $(( head - now )) -lt 120 ]; do head=$(( head + step )); done
    fi
    end=$(( head + slots * step ))
    printf -v day '%(%F)T' "$head"
    printf -v start_hhmm '%(%H:%M)T' "$head"
    printf -v end_hhmm '%(%H:%M)T' "$end"
    printf -v "$__out" '%s %s %s %s %s' "$day" "$start_hhmm" "$end_hhmm" "$head" "$slots"
}

future_grid() {
    # future_grid <step_seconds> <count> [min_points] [now_epoch] -> the same string on stdout, for
    # callers that want it in a substitution. The smoke does this a handful of times per run; the
    # matrix test uses __future_grid_into because substitution would fork once per case.
    local out
    __future_grid_into out "$1" "${2:-1}" "${3:-${2:-1}}" "${4:-}"
    printf '%s' "$out"
}

__window_field() {
    # __window_field <index> <window> -> that space separated field, without spawning cut(1).
    local i="$1" w="$2"
    while [ "$i" -gt 1 ]; do w="${w#* }"; i=$(( i - 1 )); done
    printf '%s' "${w%% *}"
}

window_date() { __window_field 1 "$1"; }
window_start_hhmm() { __window_field 2 "$1"; }
window_end_hhmm() { __window_field 3 "$1"; }
window_head_epoch() { __window_field 4 "$1"; }
window_slots() { __window_field 5 "$1"; }

grid_hhmm_at() {
    # grid_hhmm_at <window> <point> <step_seconds> -> HH:MM of that grid point. The head is a
    # multiple of the step and every step used here is a whole number of minutes, so no rounding
    # is needed to match the startTime the app stores.
    local out
    printf -v out '%(%H:%M)T' $(( $(window_head_epoch "$1") + $3 * $2 ))
    printf '%s' "$out"
}
