#!/bin/bash
#
# Helpers for the Ergo tests (sourced, not run): running the server as the
# systemd unit does, and talking IRC to it. They work with the
# distributions' versions as well as with ours. The containers have no
# systemd.

# shellcheck disable=SC2034  # used by the scripts that source this
CONF=/etc/ergochat/ircd.yaml
LOG=/var/tmp/ergochat-test.log
ERGO_PID=""

# start_ergo <config>: start the server as the unit does (user ergochat, in
# /var/lib/ergochat), wait until it accepts connections on port 6667.
start_ergo() {
    local conf="$1"
    (cd /var/lib/ergochat && exec setpriv --reuid=ergochat --regid=ergochat --init-groups \
        ergochat run --conf "$conf") >"$LOG" 2>&1 &
    ERGO_PID=$!
    for _ in $(seq 1 100); do
        (exec 3<>/dev/tcp/127.0.0.1/6667) 2>/dev/null && return 0
        kill -0 "$ERGO_PID" 2>/dev/null || break
        sleep 0.2
    done
    echo "ergo does not listen on port 6667" >&2
    cat "$LOG" >&2
    return 1
}

stop_ergo() {
    [[ -n "$ERGO_PID" ]] || return 0
    kill "$ERGO_PID" 2>/dev/null || true
    for _ in $(seq 1 100); do
        kill -0 "$ERGO_PID" 2>/dev/null || { ERGO_PID=""; return 0; }
        sleep 0.1
    done
    echo "ergo still running after SIGTERM" >&2
    return 1
}

# irc <nick> <line>...: register as <nick>, send the lines once welcomed,
# print every reply until the server closes the connection or has been
# quiet for 3 seconds.
irc() {
    local nick="$1" out="" line sent=""
    shift
    exec 3<>/dev/tcp/127.0.0.1/6667
    printf 'NICK %s\r\nUSER %s 0 * :freshdeb test\r\n' "$nick" "$nick" >&3
    while IFS= read -r -t 3 line <&3; do
        line="${line%$'\r'}"
        out+="$line"$'\n'
        if [[ "$line" == "PING "* ]]; then
            printf 'PONG %s\r\n' "${line#PING }" >&3
        elif [[ -z "$sent" && "$line" == *" 001 $nick "* ]]; then
            printf '%s\r\n' "$@" >&3
            sent=1
        fi
    done
    exec 3<&-
    printf '%s' "$out"
}

# expect <output> <text>...: each text appears in output.
expect() {
    local output="$1" text
    shift
    for text in "$@"; do
        [[ "$output" == *"$text"* ]] || { echo "expected: $text"$'\n'"got:"$'\n'"$output" >&2; return 1; }
    done
}
