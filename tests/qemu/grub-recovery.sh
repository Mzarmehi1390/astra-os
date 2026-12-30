#!/bin/bash
# GRUB single-user recovery entry validation (amd64/arm64 UEFI):
#   1. installs Astra OS once on /dev/vda
#   2. boots normally and verifies systemd, /proc/cmdline, installed kernel and
#      initramfs, GRUB recovery entry and signed/standard EFI chain; checks the
#      recovery generator skips cleanly when prerequisites (initramfs/fstab) are
#      missing and that removing the generator produces a valid normal boot
#      config without recovery entries; selects the recovery entry with
#      grub-reboot
#   3. boots the installed system with fresh UEFI NVRAM; GRUB must select the
#      recovery entry once, yielding a bash (init=/bin/bash) single-user shell;
#      verifies /proc/cmdline, ext4 root mounted rw, installed kernel/initramfs,
#      writes a persistence marker and powers off
#   4. boots normally again and verifies the marker persisted, systemd is PID 1,
#      normal cmdline/root state are restored and next_entry was consumed.
# Usage: tests/qemu/grub-recovery.sh [amd64|arm64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
case "$ARCH" in amd64|arm64) ;; *) die "grub-recovery.sh supports amd64 and arm64 UEFI" ;; esac
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
QEMU_BIN="qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
require_tools xorriso python3 "$QEMU_BIN"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
if [ "$ARCH" = "arm64" ]; then
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_RECOVERY_BOOT_TIMEOUT=900
else
  DEFAULT_INSTALL_TIMEOUT=1800
  DEFAULT_RECOVERY_BOOT_TIMEOUT=600
fi

WORK="$(mktemp -d)"
PID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
DISK="$WORK/installed.img"
truncate -s 8G "$DISK"

# Install Astra OS once.
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install /dev/vda" >/dev/null
cp "$VARS_TEMPLATE" "$WORK/vars-install.fd"
UEFI_VARS_WORK="$WORK/vars-install.fd"
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Installing Astra OS once as the GRUB recovery test baseline"
"${QEMU[@]}" >"$WORK/install.out" 2>"$WORK/install.err" &
PID=$!
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-$DEFAULT_INSTALL_TIMEOUT}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  show_serial_tail "$SERIAL" 160
  die "baseline installation failed (result $rc)"
fi
wait_or_kill "$PID" 120
PID=""

# Boot normally, verify prerequisites, arm the one-shot recovery entry.
cp "$VARS_TEMPLATE" "$WORK/vars-setup.fd"
UEFI_VARS_WORK="$WORK/vars-setup.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
log "Normal boot: verifying recovery entry prerequisites and arming grub-reboot"
if ! env GRUB_RECOVERY_SETUP=1 LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${RECOVERY_BOOT_TIMEOUT:-$DEFAULT_RECOVERY_BOOT_TIMEOUT}" STEP_TIMEOUT=180 \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/setup.serial" -- "${QEMU[@]}"; then
  [ -f "$WORK/setup.serial" ] && tail -n 200 "$WORK/setup.serial" >&2
  die "normal boot setup failed"
fi
grep -aq 'ASTRA-GRUB-RECOVERY-REBOOT-ARMED: PASS' "$WORK/setup.serial" || die "grub-reboot was not armed"

# Boot with fresh UEFI NVRAM: GRUB must pick the recovery entry.
cp "$VARS_TEMPLATE" "$WORK/vars-recovery.fd"
UEFI_VARS_WORK="$WORK/vars-recovery.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
log "Booting installed system; GRUB should select the recovery shell entry once"
if ! env BOOT_TIMEOUT="${RECOVERY_BOOT_TIMEOUT:-$DEFAULT_RECOVERY_BOOT_TIMEOUT}" STEP_TIMEOUT=180 \
  python3 "$SCRIPT_DIR/grub-recovery-boot.py" "$WORK/recovery.serial" -- "${QEMU[@]}"; then
  show_serial_tail "$WORK/recovery.serial" 200
  die "recovery entry boot failed"
fi
for marker in \
  'ASTRA-RECOVERY-MARKER: booted=recovery' \
  'RECOVERY-CMDLINE-OK' \
  'RECOVERY-ROOT-RW' \
  'RECOVERY-BOOT-FILES-OK' \
  'init=/bin/bash' \
  'root_fstype=ext4'; do
  grep -aqF -- "$marker" "$WORK/recovery.serial" || die "recovery boot evidence missing: $marker"
done
log "Recovery boot: init=/bin/bash shell, rw ext4 root, installed kernel/initramfs and marker verified"

# Boot normally again and verify persisted marker plus normal boot state.
cp "$VARS_TEMPLATE" "$WORK/vars-verify.fd"
UEFI_VARS_WORK="$WORK/vars-verify.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
log "Normal boot after recovery: verifying persisted marker, systemd PID 1 and one-shot consumption"
if ! env GRUB_RECOVERY_VERIFY=1 LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${RECOVERY_BOOT_TIMEOUT:-$DEFAULT_RECOVERY_BOOT_TIMEOUT}" STEP_TIMEOUT=180 \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/verify.serial" -- "${QEMU[@]}"; then
  [ -f "$WORK/verify.serial" ] && tail -n 200 "$WORK/verify.serial" >&2
  die "normal boot verification after recovery failed"
fi
grep -aq 'ASTRA-GRUB-RECOVERY-VERIFY: PASS' "$WORK/verify.serial" || die "normal boot after recovery did not report PASS"
log "grub-recovery: PASS — recovery entry booted via grub-reboot next_entry with init=/bin/bash, persisted marker was visible on the next normal systemd boot, and the one-shot selection was consumed."
