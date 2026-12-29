#!/usr/bin/env bash
# Intent: Game Mode starts Steam without cardwire, whose service one-console switches off. In test version 17 only the
# service was off, and Game Mode never came up.
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
G=$R/image/build_files/steam-direct.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
# How Bazzite's session script (gamescope-session 20261211) starts Steam, as it is in the image. The lines around that
# are shortened
cat > "$T/bazzite" << 'S'
#!/usr/bin/bash
export CLIENTCMD="steam -gamepadui -steamos3 -steampal -steamdeck"
# For compatibility with older user configuration overrides
if [ -n "$STEAMCMD" ]; then
	CLIENTCMD=$STEAMCMD
fi

# Start client application
# This is started with cardwire or switcheroo to match KDE & GNOME behavior for apps with UseAlternativeGPU specified in their desktop file - such as Steam.
if command -v /usr/bin/cardwire >/dev/null; then
  /usr/bin/cardwire launch $CLIENTCMD
elif command -v /usr/bin/switcherooctl >/dev/null; then
  /usr/bin/switcherooctl launch $CLIENTCMD
else
  $CLIENTCMD
fi

if [[ "$SECONDS" -lt "60" ]]; then
	echo "ended with $? after a short time" >>"$OUT"
fi
S
# Both helpers are there and fail, as without their service; Steam notes how it was started
run() {
	OUT=$T/out; : > "$OUT"
	# shellcheck disable=SC1090,SC2317
	( set +u
	  /usr/bin/cardwire() { echo "cardwire $*" >> "$OUT"; return 1; }
	  /usr/bin/switcherooctl() { echo "switcherooctl $*" >> "$OUT"; return 1; }
	  steam() { echo "steam $# $*" >> "$OUT"; }
	  other() { echo "other $*" >> "$OUT"; }
	  . "$1" )
	head -1 "$OUT"
}
patch() { cp "$1" "$T/session"; bash "$G" "$T/session" > "$T/said" 2>&1; echo $?; }
steam="steam 4 -gamepadui -steamos3 -steampal -steamdeck"

check "before: Steam only starts through the helper" "$(run "$T/bazzite")" "cardwire launch steam -gamepadui -steamos3 -steampal -steamdeck"
check "the script is changed" "$(patch "$T/bazzite")" 0
check "Steam starts by itself, with everything it gets" "$(run "$T/session")" "$steam"
check "a user's own start command still counts" "$(STEAMCMD="other -x" run "$T/session")" "other -x"
check "nothing else changes: lines gone" "$(diff "$T/bazzite" "$T/session" | grep -c '^<')" 7
check "nothing else changes: lines that are new" "$(diff "$T/bazzite" "$T/session" | grep '^>')" '> $CLIENTCMD'
cp "$T/session" "$T/once"
check "applied twice: goes on" "$(patch "$T/once")" 0
check "applied twice: unchanged" "$(cmp "$T/once" "$T/session" && echo same)" same

# what a later Bazzite could look like
stop() { check "$1: the build stops" "$(patch "$T/new")" 1; check "$1: and says why" "$(grep -c "$2" "$T/said")" 1; }
sed '/^if command -v .*cardwire/,/^fi$/c\$CLIENTCMD' "$T/bazzite" > "$T/new"
check "without helpers: goes on" "$(patch "$T/new")" 0
sed '/^if command -v .*cardwire/,/^fi$/s/^fi$/fi # either one/' "$T/bazzite" > "$T/new"
check "a comment behind the block: goes on" "$(patch "$T/new")" 0
check "a comment behind the block: nothing more is gone" "$(cmp "$T/session" "$T/once" && echo same)" same
sed 's/cardwire/gpuwire/g' "$T/bazzite" > "$T/new"; stop "a helper with another name" 'gpuwire launch \$CLIENTCMD'
sed 's/^if command -v/if  command -v/' "$T/bazzite" > "$T/new"; stop "the same helpers, written differently" 'cardwire launch \$CLIENTCMD'
sed '/^if command -v .*cardwire/,/^fi$/d' "$T/bazzite" > "$T/new"; stop "nothing that starts Steam" 'no line starts it'
sed '/^if command -v .*cardwire/,/^fi$/c\
CLIENTCMD="/usr/bin/cardwire launch $CLIENTCMD"\
$CLIENTCMD' "$T/bazzite" > "$T/new"; stop "a helper inside the start command" 'cardwire launch \$CLIENTCMD'
check "no session script: the build stops" "$(bash "$G" "$T/missing" > /dev/null 2>&1 && echo goes on || echo stops)" stops

# the service is only off together with this
check "the build runs it" "$(grep -c '^bash "$CTX/build_files/steam-direct.sh"$' "$R/image/build_files/build.sh")" 1
check "and switches the service off" "$(grep -cx 'cardwired.service' "$R/image/features/one-console/units-off")" 1
exit $fail
