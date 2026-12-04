#!/bin/bash
#
# Smoke test for Ergo, run as root in a fresh container right after our
# package was installed (and again after an upgrade from the distro's
# version). The server runs as the unit runs it, with the packaged
# configuration, and the test talks IRC to it. Nothing leaves the container.
#
# Env: FRESHDEB_UPSTREAM_VERSION  e.g. 2.19.1

set -euo pipefail

expected="${FRESHDEB_UPSTREAM_VERSION:?}"
# shellcheck source=packages/ergochat/tests/lib.sh
source "$(dirname "$0")/lib.sh"
work="$(mktemp -d)"
trap 'stop_ergo || true; rm -rf "$work" /var/lib/ergochat/freshdeb-smoke' EXIT

echo "binary reports the expected version"
version="$(ergochat --version)"
[[ "$version" == "ergo-${expected}" ]] || { echo "$version" >&2; exit 1; }

echo "static binary"
linkage="$(ldd /usr/bin/ergochat 2>&1 || true)"
[[ "$linkage" == *"not a dynamic executable"* ]] || { echo "$linkage" >&2; exit 1; }

echo "system user, and a configuration only the server can read"
id ergochat
[[ "$(stat -c '%U:%G %a' "$CONF")" == "root:ergochat 640" ]]
[[ "$(stat -c '%U:%G %a' /var/lib/ergochat)" == "ergochat:ergochat 770" ]]
conffiles="$(dpkg-query -W -f='${Conffiles}' ergochat)"
for file in "$CONF" /etc/ergochat/ergo.motd; do
    [[ "$conffiles" == *" $file "* ]] || { echo "not a conffile: $file"$'\n'"$conffiles" >&2; exit 1; }
done
test -f /usr/share/ergochat/languages/de-DE.lang.yaml

echo "the unit runs it as ergochat from /var/lib/ergochat"
unit="$(dpkg -L ergochat | grep -E '^/(usr/)?lib/systemd/system/ergochat\.service$')"
grep -qx 'User=ergochat' "$unit"
grep -qx 'WorkingDirectory=/var/lib/ergochat' "$unit"
grep -qx 'ExecStart=/usr/bin/ergochat run --conf /etc/ergochat/ircd.yaml' "$unit"

echo "upstream's optional features are compiled in (MySQL, PostgreSQL, SQLite, i18n)"
# The configuration loader refuses each of them when it's compiled out
# ("this binary was not built with ... support"), one at a time: it only
# takes one history backend.
for feature in mysql postgresql sqlite i18n; do
    case "$feature" in
        i18n) change='s/^    casemapping: "ascii"$/    casemapping: "permissive"/' ;;
        *) change="/^    $feature:\$/,/^        enabled:/ s/enabled: false/enabled: true/" ;;
    esac
    ! sed -e "$change" "$CONF" | cmp -s - "$CONF" || { echo "$feature: no setting to change in $CONF" >&2; exit 1; }
    sed -e "$change" -e "s|^    path: /var/lib/ergochat/ircd.db\$|    path: $work/$feature.db|" \
        "$CONF" >"$work/$feature.yaml"
    ergochat initdb --conf "$work/$feature.yaml" --quiet
    test -s "$work/$feature.db"
done

echo "the server starts as ergochat with the packaged configuration"
start_ergo "$CONF"
[[ "$(stat -c %U "/proc/$ERGO_PID")" == ergochat ]]
test -s /var/lib/ergochat/ircd.db

echo "it accepts a client, and NickServ registers an account"
session="$(irc smoke VERSION 'JOIN #smoke' 'NS REGISTER freshdeb-secret' 'QUIT :done')"
expect "$session" " 001 smoke :Welcome to the ErgoTest IRC Network" " 351 smoke ergo-${expected} " \
    ":smoke!~u@" " JOIN #smoke" "Account created" "ERROR :Quit: done"
session="$(irc other 'NS INFO smoke' 'QUIT :done')"
expect "$session" "Account: smoke"

echo "translations load (the packaged configuration enables them)"
session="$(irc lang 'LANGUAGE de' 'QUIT :done')"
expect "$session" " 687 lang de :Sprache wurde geändert"
stop_ergo

echo "SQLite persistent history works"
mkdir -m 0770 /var/lib/ergochat/freshdeb-smoke
chown ergochat:ergochat /var/lib/ergochat/freshdeb-smoke
sed -e '/^    sqlite:$/,/^        enabled:/ s/enabled: false/enabled: true/' \
    -e 's|^        database-path: "ergo_history.db"$|        database-path: "freshdeb-smoke/history.db"|' \
    -e '/^    persistent:$/,/^        enabled:/ s/enabled: false/enabled: true/' \
    -e 's/^        unregistered-channels: false$/        unregistered-channels: true/' \
    "$CONF" >"$work/sqlite.yaml"
chmod 0644 "$work/sqlite.yaml"
chmod 0755 "$work"
start_ergo "$work/sqlite.yaml"
irc writer 'JOIN #history' 'PRIVMSG #history :stored in sqlite' 'QUIT :done' >/dev/null
stop_ergo
start_ergo "$work/sqlite.yaml"
session="$(irc reader 'CAP REQ :draft/chathistory batch server-time message-tags' 'JOIN #history' \
    'CHATHISTORY LATEST #history * 10' 'QUIT :done')"
expect "$session" "PRIVMSG #history :stored in sqlite"
stop_ergo
test -s /var/lib/ergochat/freshdeb-smoke/history.db

echo "smoke test passed"
