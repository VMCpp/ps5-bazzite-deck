#!/usr/bin/env bash
set -euo pipefail
KEXEC=$(cd "$(dirname "$0")/.." && pwd)/image/features/reboot/files/usr/bin/ps5-kexec
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
B=$T/boot E=$T/esp
mkdir -p "$B/loader/entries" "$E"

check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$3', got '$2'"; exit 1; fi; }

deployment() {
    local h; h=$(printf "$1%.0s" {1..64})
    mkdir -p "$B/ostree/default-$h"
    echo "kernel-$1" > "$B/ostree/default-$h/vmlinuz-7.3"
    echo "initrd-$1" > "$B/ostree/default-$h/initramfs-7.3.img"
    cat > "$B/loader/entries/ostree-$1.conf" <<EOF
title Bazzite $1
version $2
options root=UUID=r rw ostree=/ostree/boot.1/default/$h/0 ${3:-}
linux ${4:-/boot}/ostree/default-$h/vmlinuz-7.3
initrd ${4:-/boot}/ostree/default-$h/initramfs-7.3.img
EOF
}

# 1. Missing both ESP and BLS entries -> normal reboot
OUT=$(python3 -I "$KEXEC" load --esp "$T/missing" --boot "$B" --reboot-flag "$T/no-flag" --dry-run)
check "no ESP and no BLS: falls back to normal reboot" "$(grep -c 'normal reboot' <<< "$OUT")" 1

# 2. M.2-only (no USB boot partition): resolves highest-version BLS entry
deployment a 1 "karg=old" "/boot"
deployment b 2 "karg=new" ""
OUT=$(python3 -I "$KEXEC" load --esp "$T/missing" --boot "$B" --reboot-flag "$T/no-flag" --dry-run)
check "M.2-only: picks highest version BLS kernel" "$(grep -c "default-bbbb" <<< "$OUT")" 1
check "M.2-only: uses BLS options as cmdline" "$(grep -c "karg=new" <<< "$OUT")" 1

# 3. Rollback (higher version on a): picks rolled-back entry with /boot/ prefix stripped
sed -i 's/^version 1/version 3/' "$B/loader/entries/ostree-a.conf"
OUT=$(python3 -I "$KEXEC" load --esp "$T/missing" --boot "$B" --reboot-flag "$T/no-flag" --dry-run)
check "M.2-only rollback: picks version 3 (/boot/ prefix)" "$(grep -c "default-aaaa" <<< "$OUT")" 1
check "M.2-only rollback: uses rolled-back options" "$(grep -c "karg=old" <<< "$OUT")" 1

# 4. Missing kernel file on top entry falls back to next valid BLS entry
rm "$B/ostree/default-$(printf 'a%.0s' {1..64})/vmlinuz-7.3"
OUT=$(python3 -I "$KEXEC" load --esp "$T/missing" --boot "$B" --reboot-flag "$T/no-flag" --dry-run)
check "M.2-only: skips broken top entry to valid fallback" "$(grep -c "default-bbbb" <<< "$OUT")" 1

# 4b. Non-integer version field does not crash BLS parsing
deployment c not-a-number "karg=weird" ""
OUT=$(python3 -I "$KEXEC" load --esp "$T/missing" --boot "$B" --reboot-flag "$T/no-flag" --dry-run)
check "M.2-only: handles non-integer version cleanly" "$(grep -c "default-bbbb" <<< "$OUT")" 1

# 5. USB boot partition present: prefers ESP bzImage/initrd.img/cmdline.txt
echo "esp-kernel" > "$E/bzImage"
echo "esp-initrd" > "$E/initrd.img"
echo "root=UUID=r rw esp_opt=1" > "$E/cmdline.txt"
OUT=$(python3 -I "$KEXEC" load --esp "$E" --boot "$B" --reboot-flag "$T/no-flag" --dry-run)
check "ESP present: prefers ESP bzImage" "$(grep -c "$E/bzImage" <<< "$OUT")" 1
check "ESP present: reads ESP cmdline.txt" "$(grep -c "esp_opt=1" <<< "$OUT")" 1

# 6. Reboot-to-PS5 flag present: refuses to load kernel
touch "$T/reboot-to-ps5"
OUT=$(python3 -I "$KEXEC" load --esp "$E" --boot "$B" --reboot-flag "$T/reboot-to-ps5" --dry-run)
check "reboot-to-ps5 flag: skips kexec load" "$(grep -c 'not loading a kernel' <<< "$OUT")" 1

# 7. ps5-try: options for one restart
TRY=$(dirname "$KEXEC")/ps5-try
export PS5_TRY_FILE=$T/try PS5_WARM_FLAG=$T/warm
load() { python3 -I "$KEXEC" load --esp "$1" --boot "$B" --reboot-flag "$T/no-flag" --try-options "$T/try" --dry-run; }
check "ps5-try: a normal restart has nothing added" "$(load "$T/missing" | grep -c 'this restart only')" 0
check "ps5-try: refused while restarts go through the PS5 system" "$(sh "$TRY" amdgpu.ps5_cu_unlock=3 2>&1 | grep -c 'ps5-warm-reboot on')" 1
[ ! -e "$T/try" ] || { echo "FAIL ps5-try: wrote its file although it refused"; exit 1; }
touch "$T/warm"
sh "$TRY" amdgpu.ps5_cu_unlock=3 ps5_cpufreq.start_ms=0 > /dev/null
check "ps5-try: shows what is coming" "$(sh "$TRY")" "The next restart also gets: amdgpu.ps5_cu_unlock=3 ps5_cpufreq.start_ms=0"
OUT=$(load "$T/missing")
check "ps5-try: added at the end, after the installed options" "$(sed -n 's/^cmdline: .*karg=new/karg=new/p' <<< "$OUT" | tr -s ' ')" "karg=new amdgpu.ps5_cu_unlock=3 ps5_cpufreq.start_ms=0"
check "ps5-try: also with the boot USB drive" "$(load "$E" | sed -n 's/^cmdline: //p')" "root=UUID=r rw esp_opt=1 amdgpu.ps5_cu_unlock=3 ps5_cpufreq.start_ms=0"
check "ps5-try: the installed options stay as they are" "$(cat "$B"/loader/entries/*.conf "$E/cmdline.txt" | grep -c cu_unlock)" 0
for bad in root=/dev/sda ostree=/x init=/bin/sh 'a b' '$(id)' '-x' ''; do
    if sh "$TRY" "$bad" > /dev/null 2>&1 && [ -n "$bad" ]; then echo "FAIL ps5-try: took '$bad'"; exit 1; fi
done
check "ps5-try: a refused option changes nothing" "$(sh "$TRY")" "The next restart also gets: amdgpu.ps5_cu_unlock=3 ps5_cpufreq.start_ms=0"
sh "$TRY" off > /dev/null
check "ps5-try off: normal again" "$(load "$T/missing" | grep -c cu_unlock)" 0
