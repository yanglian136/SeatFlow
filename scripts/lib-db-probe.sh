#!/usr/bin/env bash
# Shared probe: is a MySQL endpoint actually answering, or merely holding the port?
#
# Why this is its own file: two scripts need the same three-way answer. dev-offline.sh prints it in
# `status`, and verify-release.sh refuses to start an acceptance run on the second answer - a host
# mysqld in InnoDB crash recovery still accepts TCP and then kills the query (ERROR 2013) while it
# hammers the disk, so every stage that follows fails for a reason that has nothing to do with the
# code. Guessing "that is a hung process, kill it" is how a recoverable database gets destroyed.
#
# db_probe_verdict <host> <port> <user> <db> <password>
#   answering  - the server spoke SQL to us (a query worked, or it rejected the credentials)
#   recovering - the TCP session was accepted and then dropped mid-query
#   silent     - nothing answered on that port at all
#   unknown    - no client binary available, so we cannot tell
#
# The classification reads the client's own error number rather than scanning ports: on this
# Git Bash, `netstat -ano` and `Get-NetTCPConnection` both miss listeners that are plainly up, while
# mysql's 2002/2003 vs 2013 distinction is exactly the question being asked. Access denied counts as
# answering - a rotated password must not look like a database under recovery.
#
# The password arrives as an argument and is only ever handed to the client through MYSQL_PWD, so it
# never lands on a command line. ASCII only on purpose.

db_probe_verdict() {
    local host="$1" port="$2" user="$3" db="$4" pw="$5"
    # Same default the other scripts already use, so callers that never dealt with MySQL before
    # (verify-release.sh) still get a real answer instead of "unknown". Override with MYSQL_BIN.
    local client="${MYSQL_BIN:-${MYSQL:-D:/MySQL/MySQL Server 8.0/bin/mysql.exe}}"
    local out=""

    if [ -z "$client" ] || [ ! -x "$client" ]; then
        echo "unknown"
        return 0
    fi

    out="$(MYSQL_PWD="$pw" "$client" --no-defaults --protocol=TCP -h"$host" -P"$port" \
        -u"$user" "$db" -Nse "SELECT 1" 2>&1)"
    if [ "$out" = "1" ]; then
        echo "answering"
        return 0
    fi

    case "$out" in
        *"Access denied"*|*"1045"*) echo "answering" ;;
        *"Lost connection"*|*"Packets out of order"*|*"2013"*) echo "recovering" ;;
        *"Can't connect"*|*"Connection refused"*|*"Unknown MySQL server host"*|*"2002"*|*"2003"*) echo "silent" ;;
        *)
            # Unrecognised client output: fall back to "is the port even open".
            if netstat -ano 2>/dev/null | grep -Eq "[:.]$port[[:space:]]+0\.0\.0\.0:[[:space:]]+LISTENING"; then
                echo "recovering"
            else
                echo "unknown"
            fi
            ;;
    esac
}

# db_probe_endpoint <secrets_file> <host> <port> <user> <db>
# Reads DB_PASSWORD out of the local env file so callers never handle the secret inline.
db_probe_endpoint() {
    local file="$1" host="$2" port="$3" user="$4" db="$5" pw=""
    if [ -f "$file" ]; then
        pw="$(grep -m1 '^DB_PASSWORD=' "$file" | cut -d= -f2- | tr -d '\r')"
    fi
    db_probe_verdict "$host" "$port" "$user" "$db" "$pw"
}

# db_probe_guard <secrets_file> <host> <port> <user> <db>
# Returns 0 when an acceptance run may start, 1 when the database is holding the port without
# answering. Kept as a function so the exact wording the operator sees is the same one the tests
# exercise, instead of living inline in a script that needs a Docker engine to reach it.
db_probe_guard() {
    local verdict
    verdict="$(db_probe_endpoint "$1" "$2" "$3" "$4" "$5")"
    if [ "$verdict" = "unknown" ]; then
        echo "note: the database precheck could not run (no mysql client at MYSQL_BIN); continuing anyway." >&2
        return 0
    fi
    [ "$verdict" = "recovering" ] || return 0
    {
        echo "$2:$3 is listening but no query comes back - InnoDB is most likely still recovering." >&2
        echo "Nothing has run yet; wait until this answers and start again:" >&2
        echo "  bash scripts/dev-offline.sh status   # should end with 'answering as the app user'" >&2
        echo "Do not kill mysqld to 'clear' it - that is how a recoverable database gets destroyed." >&2
        echo "  knowing what you know now: FORCE=1 <the same command>" >&2
    }
    return 1
}
