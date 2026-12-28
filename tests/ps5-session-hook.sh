#!/bin/bash
set -uo pipefail
H=$(cd "$(dirname "$0")/.." && pwd)/image/features/session/files/etc/gamescope-session-plus/sessions.d/steam
fail=0; check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp "$H" "$T/hook"
# stand-ins: a graphics chip that is there after $T/ready's time, its render node, and the first window's program
mkdir "$T/bin"; : > "$T/render"; echo 0 > "$T/ready"
printf '#!/bin/bash\n[ "$*" = "show-seat seat0 -P CanGraphical" ] && [ "$(date +%%s%%N)" -ge "$(cat "%s")" ] && echo yes || echo no\n' "$T/ready" > "$T/bin/loginctl"
printf '#!/bin/bash\necho "$DISPLAY ${VK_DRIVER_FILES:-unset}" > "$OUT/picture"\n' > "$T/bin/first-picture"
chmod +x "$T/bin/"*
export PATH=$T/bin:$PATH DISPLAY=:9 PS5_RENDER_NODE=$T/render PS5_FIRST_PICTURE=$T/bin/first-picture
cat > "$T/session" << 'S'
#!/bin/bash
post_gamescope_start() { echo "bazzite's own hook ran" > "$OUT/own"; }
set -a; . "$HOOK"; set +a
date +%s%N > "$OUT/started"; declare -F > "$OUT/functions"
sh -c 'echo "${VK_DRIVER_FILES:-unset}" > "$OUT/gamescope"' &
gamescope_pid=$!
wait "$gamescope_pid"
post_gamescope_start
sh -c 'echo "${VK_DRIVER_FILES:-unset}" > "$OUT/client"'
S
DM=/usr/share/directmesh/icd.d/radeon_icd.x86_64.json:/usr/share/vulkan/icd.d/radeon_icd.i686.json
run() { rm -rf "$T/out"; mkdir "$T/out"; ( [ "$1" = unset ] && unset VK_DRIVER_FILES || export VK_DRIVER_FILES=$1; HOOK=$T/hook OUT=$T/out timeout 20 bash "$T/session" ) > "$T/said" 2>/dev/null; }
run "$DM"
check "DirectMesh set: gamescope starts without it" "$(cat "$T/out/gamescope")" "unset"
check "DirectMesh set: the client gets it" "$(cat "$T/out/client")" "$DM"
check "Bazzite's own post_gamescope_start still runs" "$(cat "$T/out/own")" "bazzite's own hook ran"
run unset
check "nothing set: gamescope" "$(cat "$T/out/gamescope")" "unset"
check "nothing set: the client" "$(cat "$T/out/client")" "unset"
run /home/me/my_icd.json
check "a user's own driver setting reaches gamescope" "$(cat "$T/out/gamescope")" "/home/me/my_icd.json"
check "a user's own driver setting reaches the client" "$(cat "$T/out/client")" "/home/me/my_icd.json"
check "the first window gets the display and the client's driver" "$(cat "$T/out/picture")" ":9 /home/me/my_icd.json"
check "with the graphics chip there, nothing is said" "$(cat "$T/said")" ""
check "the wait leaves no function behind" "$(grep -c ps5_wait_for_gpu "$T/out/functions")" 0
at=$(($(date +%s%N) + 700000000)); echo "$at" > "$T/ready"
run unset
check "gamescope waits for a late graphics chip" "$([ "$(cat "$T/out/started")" -ge "$at" ] && echo yes)" yes
check "and says so" "$(grep -c '^ps5-session: waited for the graphics chip from [0-9.]* s to [0-9.]* s$' "$T/said")" 1
rm "$T/render"; echo 0 > "$T/ready"
PS5_GPU_TRIES=5 run unset
check "without one it starts all the same, after a while" "$(cat "$T/out/gamescope") $(grep -c 'no graphics chip' "$T/said")" "unset 1"
exit $fail
