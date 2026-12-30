#!/bin/bash
# Dedicated negative boot-repair integration test (amd64/arm64 UEFI):
# Installs a LUKS+LVM Astra baseline once, then boots the live ISO with the
# baseline disk, an unrelated raw marker disk (/dev/vdb) and a disposable
# VG-fixture disk (/dev/vdc). The guest action exercises failure-focused
# recovery scenarios: wrong target disk, wrong root partition, incomplete VG,
# malformed crypttab (repaired with backup), wrong LUKS key (missing/unusable
# encrypted device), damaged GRUB configuration (second repair attempt),
# interrupted repair followed by a clean retry, and preservation of the
# unrelated disk bytes. It checks FAIL/FAIL-CLEANUP diagnostics, temporary
# mount/LUKS/VG cleanup and backups, then boots the repaired system again with
# fresh UEFI NVRAM to prove it remains bootable.
# Usage: tests/qemu/boot-repair-negative.sh [amd64|arm64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
case "$ARCH" in amd64|arm64) ;; *) die "usage: boot-repair-negative.sh [amd64|arm64]" ;; esac
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
QEMU_BIN="qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
require_tools xorriso python3 sha256sum "$QEMU_BIN"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
if [ "$ARCH" = "arm64" ]; then
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_ACTION_TIMEOUT=2700
  DEFAULT_BOOT_TIMEOUT=1200
  DEFAULT_STEP_TIMEOUT=240
else
  DEFAULT_INSTALL_TIMEOUT=1800
  DEFAULT_ACTION_TIMEOUT=1500
  DEFAULT_BOOT_TIMEOUT=600
  DEFAULT_STEP_TIMEOUT=150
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
UNRELATED="$WORK/unrelated.img"
FIXTURE="$WORK/fixture.img"
KEYFILE="$WORK/luks-key"
truncate -s 10G "$DISK"
truncate -s 64M "$UNRELATED"
truncate -s 1G "$FIXTURE"
printf '%s' "astra-test-luks-passphrase" > "$KEYFILE"
chmod 0600 "$KEYFILE"

# Install encrypted baseline.
INSTALL_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$INSTALL_ISO" "install-luks-lvm /dev/vda" >/dev/null
cp "$VARS_TEMPLATE" "$WORK/vars-install.fd"
UEFI_VARS_WORK="$WORK/vars-install.fd"
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$INSTALL_ISO" QEMU
log "Installing LUKS+LVM Astra baseline ($ARCH UEFI)"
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
grep -aq 'Pre-write validation OK' "$SERIAL" || die "baseline installation did not perform pre-write disk validation"
wait_or_kill "$PID" 120
PID=""

before_sha="$(sha256sum "$UNRELATED" | awk '{print $1}')"

# Boot live ISO with baseline + unrelated + fixture disks and run all negative scenarios.
ACTION_ISO="$WORK/negative.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$ACTION_ISO" "boot-repair-negative /dev/vda /dev/vdb /dev/vdc" >/dev/null
cp "$VARS_TEMPLATE" "$WORK/vars-action.fd"
UEFI_VARS_WORK="$WORK/vars-action.fd"
SERIAL="$WORK/negative.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_disk_args "$UNRELATED" raw hd1 QEMU
add_disk_args "$FIXTURE" raw hd2 QEMU
add_cdrom_args "$ACTION_ISO" QEMU
log "Running negative boot-repair scenarios from the live ISO"
"${QEMU[@]}" >"$WORK/negative.out" 2>"$WORK/negative.err" &
PID=$!
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-BOOT-REPAIR-NEGATIVE: PASS cases=8 failures=0' 'ASTRA-BOOT-REPAIR-NEGATIVE: FAIL' "${ACTION_TIMEOUT:-$DEFAULT_ACTION_TIMEOUT}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  show_serial_tail "$SERIAL" 220
  die "negative boot-repair scenarios failed (result $rc)"
fi
wait_or_kill "$PID" 120
PID=""
grep -aq 'ASTRA-BOOT-REPAIR: FAIL-CLEANUP mounts=0 luks=inactive vg=inactive' "$SERIAL" \
  || die "negative scenarios did not report clean failure cleanup markers"
grep -aq 'ASTRA-BOOT-REPAIR: INTERRUPTED cleanup=complete' "$SERIAL" \
  || die "interrupted recovery scenario did not report cleanup completion"
grep -aq 'ASTRA-BOOT-REPAIR-NEGATIVE: PASS case=malformed-crypttab repaired=yes backup=yes' "$SERIAL" \
  || die "malformed crypttab repair/backup evidence missing"
grep -aq 'ASTRA-BOOT-REPAIR-NEGATIVE: PASS case=damaged-boot-config repaired=yes backup=yes' "$SERIAL" \
  || die "damaged boot configuration repair/backup evidence missing"
grep -aq 'ASTRA-BOOT-REPAIR-NEGATIVE: PASS case=unrelated-disk-preserved' "$SERIAL" \
  || die "unrelated disk preservation evidence missing"
after_sha="$(sha256sum "$UNRELATED" | awk '{print $1}')"
[ "$before_sha" = "$after_sha" ] || die "unrelated disk bytes changed during negative boot-repair tests"

# Reboot the repaired installed system with fresh NVRAM and unlock at the initramfs prompt.
cp "$VARS_TEMPLATE" "$WORK/vars-boot.fd"
UEFI_VARS_WORK="$WORK/vars-boot.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
log "Booting repaired encrypted/LVM system with fresh NVRAM to verify bootability"
if ! env BOOT_CHECK_ONLY=1 LUKS_KEY_FILE="$KEYFILE" LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${REPAIR_BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}" STEP_TIMEOUT="$DEFAULT_STEP_TIMEOUT" \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/boot.serial" -- "${QEMU[@]}"; then
  [ -f "$WORK/boot.serial" ] && tail -n 200 "$WORK/boot.serial" >&2
  die "repaired system did not boot after negative boot-repair tests"
fi
log "boot-repair-negative: PASS — 8 failure-focused recovery scenarios cleaned up, preserved unrelated data and left the system bootable."
