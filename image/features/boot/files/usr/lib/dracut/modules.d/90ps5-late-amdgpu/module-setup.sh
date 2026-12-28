#!/bin/bash
# shellcheck disable=SC2154  # moddir, initdir and systemdsystemunitdir come from dracut
check() { return 255; }
depends() { echo systemd; }
install() {
    inst_simple "$moddir/ps5-late-amdgpu.conf" /etc/modprobe.d/ps5-late-amdgpu.conf
    inst_simple "$moddir/ps5-late-amdgpu.service" "$systemdsystemunitdir/ps5-late-amdgpu.service"
    inst_hook emergency 10 "$moddir/ps5-late-amdgpu-hook.sh"
    inst_multiple modprobe sleep
    mkdir -p "$initdir$systemdsystemunitdir/initrd.target.wants"
    ln_r "$systemdsystemunitdir/ps5-late-amdgpu.service" "$systemdsystemunitdir/initrd.target.wants/ps5-late-amdgpu.service"
}
