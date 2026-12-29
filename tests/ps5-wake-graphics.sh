#!/bin/bash
# Intent: the TV is set up beside the start, not while Game Mode waits for it. Test version 18 had nothing any more that
# used the graphics chip early, and gamescope stood still for 1.5 s at every start. Checked here: the service opens and
# closes the chip and does nothing else, its trigger is the console (the chip's own devices come too early), and nothing
# waits for it. What the kernel does then can only be seen on the console.
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
G=$R/image/features/graphics/files/usr/lib
U=$G/systemd/system/ps5-wake-graphics.service
rule=$(grep -v '^#' "$G/udev/rules.d/99-ps5-wake-graphics.rules" | grep .)
fail=0; check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# --- the command, with a pipe in the chip's place: opening it waits for the other end, and writing fails once it's closed
cmd=$(sed -n 's/^ExecStart=//p' "$U")
check "one command, and nothing around it" "$(sed '1,/^\[Service\]$/d' "$U" | grep -vE '^(#|$)' | sed 's/=.*//' | xargs)" "Type ExecStart"
dev=$(grep -o '/dev/[A-Za-z0-9/]*' <<<"$cmd")
check "it uses the chip's render device, which nobody owns the display with" "$dev" /dev/dri/renderD128
check "and is skipped without one" "$(sed -n 's/^ConditionPathExists=//p' "$U")" "$dev"
mkfifo "$T/chip"
printf '%s\n' "${cmd//$dev/$T/chip}" > "$T/cmd"
timeout 10 bash "$T/cmd" > "$T/said" 2>&1 & p=$!
timeout 10 bash -c 'trap "" PIPE; exec 3> "$0/chip"; wait_closed() { for _ in $(seq 100); do echo x >&3 || return 0; sleep 0.05; done 2>/dev/null; return 1; }
    echo opened; wait_closed && echo closed' "$T" > "$T/seen"
wait "$p"; check "it ends well" "$?" 0
check "the chip was opened, then closed" "$(xargs < "$T/seen")" "opened closed"
check "and it says nothing" "$(cat "$T/said")" ""

# --- the trigger
check "one rule" "$(wc -l <<<"$rule")" 1
for part in 'ACTION=="add"' 'SUBSYSTEM=="graphics"' 'KERNEL=="fb0"' 'TAG+="systemd"' 'ENV{SYSTEMD_WANTS}+="ps5-wake-graphics.service"'; do
    check "the rule has $part" "$(grep -cF "$part" <<<"$rule")" 1
done
if udevadm verify --help >/dev/null 2>&1; then
    udevadm verify --no-style "$G/udev/rules.d/99-ps5-wake-graphics.rules" > "$T/said" 2>&1; check "udev understands it" "$?" 0
    grep -q '^ *Fail: *0' "$T/said" || cat "$T/said"
fi
check "the kernel announces its console at all" "$(cat "$R/kernel/base/config" "$R/kernel/config/ps5.config" | grep -E '^(# )?CONFIG_FB_DEVICE[= ]' | tail -1)" CONFIG_FB_DEVICE=y

# --- nothing waits for it, and it waits for nothing
check "it starts before the basic system is up" "$(grep -cx 'DefaultDependencies=no' "$U")" 1
check "it comes before the shutdown only" "$(sed -nE 's/^(Before|After|Requires|Wants|PartOf|BindsTo)=/\1 /p' "$U")" "Before shutdown.target"
check "nothing else names it" "$(grep -rF ps5-wake-graphics "$R"/image/features/*/files "$R"/image/features/*/units* "$R/image/build_files" | grep -vE '^[^:]*:[[:space:]]*#' | sed 's#:.*##; s#.*/##' | sort -u | xargs)" 99-ps5-wake-graphics.rules
if command -v systemd-analyze >/dev/null; then
    systemd-analyze verify --man=no "$U" > "$T/said" 2>&1
    check "systemd understands it" "$(grep -F ps5-wake-graphics "$T/said")" ""
fi
exit $fail
