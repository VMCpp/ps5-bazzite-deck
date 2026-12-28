#!/bin/bash
# slow-start tells systemd (here: a stand-in that writes its signals down) to show its status, only when a start is slow
set -uo pipefail
S=$(cd "$(dirname "$0")/.." && pwd)/image/features/boot/files/usr/libexec/ps5/slow-start
fail=0; check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
T=$(mktemp -d); trap 'kill "$I" 2>/dev/null; rm -rf "$T"' EXIT
printf '#!/bin/bash\n[ "$*" = "is-active -q display-manager.service" ] && [ -e "%s/login" ]\n' "$T" > "$T/systemctl"; chmod +x "$T/systemctl"
bash -c 'trap "echo on >> $0/said" 54; trap "echo off >> $0/said" 55; : > "$0/up"; while :; do sleep 0.05; done' "$T" & I=$!
until [ -e "$T/up" ]; do sleep 0.05; done
run() { PATH=$T:$PATH PS5_INIT=$I timeout 30 "$S" "$1"; sleep 0.3; tr '\n' ' ' < "$T/said"; : > "$T/said"; }
: > "$T/said"; : > "$T/login"
check "a start that is at the login in time: off, as it was" "$(run 0.1)" "off "
rm "$T/login"; ( sleep 1; : > "$T/login" ) &
check "a slow one: on until the login" "$(run 0.1)" "on off "
exit $fail
