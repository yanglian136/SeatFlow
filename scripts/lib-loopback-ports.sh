#!/usr/bin/env bash
# Which interfaces Compose would publish a container port on. One place, because the same rule
# applies to every overlay and a mapping that is loopback in one file is loopback in all of them.
#
#   is_loopback_host_ip "<ip>"        -> 0 for 127.0.0.1 and ::1 only
#   published_port_report <f> [<f>]   -> "PUBLISHED=<n> BOUND=<n> IPS=<list>" from compose config
#
# Why parse `docker compose config` instead of the YAML text: the files mix block style
# (`- "127.0.0.1:8081:80"`) and flow style with a tag (`ports: !override ["127.0.0.1:8081:443",
# "[::1]:8081:443"]`), and a regex that reads one of them quietly stops reading the other. Compose
# normalizes both into `published:` plus a `host_ip:` per mapping. Note the asymmetry it preserves:
# a bare `:8081:443` publishes on every interface and emits **no** host_ip at all, so the counts
# have to match or something is being published wider than intended.
#
# `docker compose config` is client-side: it answers even when the engine is wedged. ASCII only.

is_loopback_host_ip() {
    case "$1" in
        127.0.0.1|::1) return 0 ;;
        *) return 1 ;;
    esac
}

published_port_report() {
    local rendered published bound ips ip out=""
    # Every branch is an explicit `if`: callers run under `set -e`, and a trailing `cmd && var=...`
    # that short-circuits would kill this function inside their command substitution, which reads as
    # "the check found a violation".
    rendered="$(docker compose "$@" config 2>/dev/null)" || { echo "ERROR=compose-config"; return 1; }
    published="$(printf '%s\n' "$rendered" | grep -c '^[[:space:]]*published:' || true)"
    bound="$(printf '%s\n' "$rendered" | grep -c '^[[:space:]]*host_ip:' || true)"
    ips="$(printf '%s\n' "$rendered" | awk '/^[[:space:]]*host_ip:/ {print $2}' | sort -u | tr '\n' ' ')"
    for ip in $ips; do
        if ! is_loopback_host_ip "$ip"; then
            out="$out$ip"$'\n'
        fi
    done
    # Mappings with no host_ip are the dangerous kind: Compose publishes them on every interface.
    if [ "$bound" -lt "$published" ] 2>/dev/null; then
        out="$out$((published - bound)) mapping(s) with no host_ip, i.e. every interface"$'\n'
    fi
    printf 'PUBLISHED=%s BOUND=%s IPS=%s' "$published" "$bound" "$ips"
    if [ -z "$out" ]; then
        return 0
    fi
    printf '\nNONLOOPBACK\n%s' "$out"
    return 1
}
