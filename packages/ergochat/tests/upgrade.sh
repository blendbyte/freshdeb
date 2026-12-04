#!/bin/bash
#
# Upgrade test for Ergo: "seed" registers a NickServ account and a channel
# with the distribution's version, "check" makes sure ours still has both
# in its database (/var/lib/ergochat/ircd.db), and keeps a changed
# configuration.

set -euo pipefail

# shellcheck source=packages/ergochat/tests/lib.sh
source "$(dirname "$0")/lib.sh"
trap 'stop_ergo || true' EXIT
motd='freshdeb upgrade test MOTD'

case "${1:?seed or check}" in
    seed)
        ergochat --version
        echo "$motd" >/etc/ergochat/ergo.motd
        start_ergo "$CONF"
        session="$(irc seeder 'NS REGISTER seed-secret' 'JOIN #seeded' 'CS REGISTER #seeded' 'QUIT :done')"
        expect "$session" "Account created" "Channel #seeded successfully registered"
        stop_ergo
        ;;
    check)
        version="$(ergochat --version)"
        [[ "$version" == "ergo-${FRESHDEB_UPSTREAM_VERSION:?}" ]] || { echo "$version" >&2; exit 1; }
        grep -qxF "$motd" /etc/ergochat/ergo.motd
        start_ergo "$CONF"
        session="$(irc checker 'NS INFO seeder' 'CS INFO #seeded' 'MOTD' 'QUIT :done')"
        expect "$session" "Account: seeder" "Channel #seeded is registered" "$motd"
        # Under another nick: the account reserves its own.
        session="$(irc returner 'NS IDENTIFY seeder seed-secret' 'QUIT :done')"
        expect "$session" "You're now logged in as seeder"
        stop_ergo
        ;;
esac
