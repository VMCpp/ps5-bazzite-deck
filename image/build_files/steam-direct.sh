#!/bin/bash
# Game Mode starts Steam by itself, not through cardwire. That helper picks one of two graphics chips and fails without
# its service, which one-console switches off (units-off). In test version 17 Steam never came up: after five tries
# Bazzite sets Steam's files back and goes to the desktop. With one chip all it gives Steam is a variable for that
# service. switcherooctl, the script's second choice, is a stand-in of Bazzite's that calls cardwire again.
# The build stops when the script still puts something in front of Steam: such an image could have no Game Mode.
set -eu
f=${1:-/usr/share/gamescope-session-plus/gamescope-session-plus}
sed -i '/^if command -v \/usr\/bin\/cardwire /,/^fi\>/c\$CLIENTCMD' "$f"
starts=$(grep -E '\$\{?CLIENTCMD' "$f" | grep -vE '^[[:space:]]*#' || true)
# shellcheck disable=SC2016
[ "$starts" = '$CLIENTCMD' ] || { printf 'steam-direct: %s does not start Steam by itself:\n%s\n' "$f" "${starts:-(no line starts it)}"; exit 1; }
bash -n "$f"
echo "steam-direct: Game Mode starts Steam without a helper"
