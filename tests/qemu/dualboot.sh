#!/bin/bash
# Real dual-boot validation with a second operating system on the same disk.
#
# Fixture: build-dualboot-os.sh produces an 8 GiB GPT disk containing an
# existing Debian OS (512 MiB ESP with its own GRUB + removable fallback
# loader, 3 GiB ext4 root, ~4.5 GiB unallocated space).
#
# Phases:
#   1. Snapshot existing partitions and ESP file hashes; boot the Astra live
#      ISO in UEFI mode and install into the free space (install-free /dev/vda)
#   2. Verify existing partitions and every existing EFI file are unchanged
#      and that Astra installed its own loader alongside the preserved fallback
#   3. Boot installed Astra (using the install NVRAM variables) and run the
#      full installed-system validation, including checking that GRUB's menu
#      contains the detected existing Debian OS entry
#   4. Boot the existing Debian OS using fresh UEFI NVRAM variables (so its
#      preserved removable fallback loader is used) and require its boot proof
#      service to report success; verify the ESP was not modified by either OS
#
# Usage: tests/qemu/dualboot.sh [amd64] [path/to/disk.img]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
DISK_SRC="${2:-$REPO_ROOT/build/dualboot/disk.img}"
[ "$ARCH" = "amd64" ] || die "dualboot.sh currently validates amd64 UEFI"
[ -s "$DISK_SRC" ] || die "existing OS disk image not found: $DISK_SRC (run scripts/build-dualboot-os.sh first)"
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso parted python3 sha256sum mount umount losetup qemu-system-x86_64
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"

WORK="$(mktemp -d)"
PID=""
LOOP=""
MNT=""
SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  if [ -n "$MNT" ]; then $SUDO umount "$MNT" 2>/dev/null || true; fi
  if [ -n "$LOOP" ]; then $SUDO losetup -d "$LOOP" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
UEFI_VARS_TEMPLATE_SAVED="$UEFI_VARS_TEMPLATE"

DISK="$WORK/dualboot.img"
cp --sparse=always "$DISK_SRC" "$DISK"
log "Copied existing-OS disk fixture to $DISK"

parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.before"
BEFORE_COUNT="$(wc -l < "$WORK/partitions.before")"
[ "$BEFORE_COUNT" -eq 2 ] || die "expected 2 pre-existing partitions, found $BEFORE_COUNT"

# Mount the ESP read-only and hash every file stored on it.
esp_hashes() {
  local img="$1" out="$2" loop i
  loop="$($SUDO losetup --find --show --partscan "$img")"
  LOOP="$loop"
  for i in $(seq 1 40); do [ -b "${loop}p1" ] && break; sleep 0.5; done
  [ -b "${loop}p1" ] || die "ESP partition device ${loop}p1 did not appear"
  MNT="$(mktemp -d "$WORK/esp.XXXXXX")"
  $SUDO mount -o ro "${loop}p1" "$MNT" || die "cannot mount existing ESP read-only"
  ( cd "$MNT" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum ) > "$out"
  $SUDO umount "$MNT"
  MNT=""
  $SUDO losetup -d "$loop"
  LOOP=""
}

esp_hashes "$DISK" "$WORK/esp.before"
grep -q '  \./EFI/BOOT/BOOTX64\.EFI$' "$WORK/esp.before" || die "fixture ESP has no removable fallback loader"
log "Recorded $BEFORE_COUNT existing partitions and $(wc -l < "$WORK/esp.before") existing ESP files"

run_phase_qemu() {
  local serial="$1" marker="$2" fail_re="$3" timeout="$4" tag="$5"
  "${QEMU[@]}" >"$WORK/${tag}.out" 2>"$WORK/${tag}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$serial" "$marker" "$fail_re" "$timeout"
  local rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    log "Phase '$tag' failed (result $rc)"
    [ -s "$WORK/${tag}.err" ] && tail -n 20 "$WORK/${tag}.err" >&2
    show_serial_tail "$serial" 160
    exit 1
  fi
  wait_or_kill "$PID" 120
  PID=""
}

# Phase 1: install Astra into the existing disk's unallocated space.
TEST_ISO="$WORK/install-free.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install-free /dev/vda" >/dev/null
VARS_INSTALL="$WORK/vars-install.fd"
cp "$UEFI_VARS_TEMPLATE_SAVED" "$VARS_INSTALL"
UEFI_VARS_WORK="$VARS_INSTALL"
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Phase 1: booting live ISO for free-space dual-boot install (existing OS disk attached)"
run_phase_qemu "$SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-1800}" "install"
log "Guest reported: $(grep -a 'ASTRA-INSTALL-TEST: PASS' "$SERIAL" | tail -n 1 | tr -d '\r')"
grep -aq 'Pre-write validation OK' "$SERIAL" || die "dual-boot installation did not perform pre-write disk validation"

# Phase 2: existing partitions and existing EFI files must be untouched.
parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.after"
while IFS= read -r old; do
  grep -qF "$old" "$WORK/partitions.after" || die "existing partition was modified: $old"
done < "$WORK/partitions.before"
AFTER_COUNT="$(wc -l < "$WORK/partitions.after")"
[ "$AFTER_COUNT" -eq $((BEFORE_COUNT + 1)) ] || die "expected exactly one new partition (before=$BEFORE_COUNT after=$AFTER_COUNT)"
log "Partition table: all $BEFORE_COUNT existing partitions byte-identical; one new root partition added"

esp_hashes "$DISK" "$WORK/esp.after_install"
while IFS= read -r line; do
  grep -qxF "$line" "$WORK/esp.after_install" || die "existing EFI file was modified or removed: ${line#*  }"
done < "$WORK/esp.before"
grep -q '  \./EFI/BOOT/BOOTX64\.EFI$' "$WORK/esp.after_install" || die "existing removable fallback loader was removed"
grep -q '  \./EFI/astra/grubx64\.efi$' "$WORK/esp.after_install" || die "Astra installed no EFI loader under /EFI/astra"
log "EFI System Partition: all existing files unchanged; Astra loader present and existing fallback preserved"

# Phase 3: boot installed Astra with its installation NVRAM variables and run
# the complete installed-system suite.
UEFI_VARS_WORK="$VARS_INSTALL"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
QEMU+=(-nic "user,model=e1000")
log "Phase 3: booting installed Astra OS and validating full functionality and GRUB OS detection"
if ! env \
  "LOGIN_HOSTNAME=astra-test" \
  "LOGIN_USER=astra" \
  "LOGIN_PASSWORD=astra-test" \
  "BOOT_TIMEOUT=${ASTRA_BOOT_TIMEOUT:-600}" \
  "STEP_TIMEOUT=${STEP_TIMEOUT:-120}" \
  "EXPECT_NETWORK=1" \
  "EXPECT_OTHER_OS_GRUB=1" \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/astra.serial" -- "${QEMU[@]}"; then
  log "Astra installed-system validation failed"
  [ -f "$WORK/astra.serial" ] && tail -n 160 "$WORK/astra.serial" >&2
  exit 1
fi
log "Installed Astra OS passed full validation; GRUB menu lists the detected Debian OS"

# Phase 4: boot the existing Debian OS with fresh UEFI NVRAM so its preserved
# fallback loader is exercised, and require its boot-proof service marker.
VARS_OTHER="$WORK/vars-other.fd"
cp "$UEFI_VARS_TEMPLATE_SAVED" "$VARS_OTHER"
UEFI_VARS_WORK="$VARS_OTHER"
SERIAL_OTHER="$WORK/other.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL_OTHER" QEMU
add_disk_args "$DISK" raw hd0 QEMU
QEMU+=(-nic none)
log "Phase 4: booting existing Debian OS via preserved fallback loader with fresh UEFI NVRAM"
run_phase_qemu "$SERIAL_OTHER" 'OTHER-OS-BOOT: PASS.*marker=other-os-marker' 'Kernel panic|OTHER-OS-BOOT: FAIL' "${OTHER_OS_TIMEOUT:-480}" "other"
log "Existing OS reported: $(grep -a 'OTHER-OS-BOOT:' "$SERIAL_OTHER" | tail -n 1 | tr -d '\r')"

# The ESP must be unchanged by booting either OS (compare with post-install).
esp_hashes "$DISK" "$WORK/esp.final"
cmp -s "$WORK/esp.after_install" "$WORK/esp.final" || die "ESP contents changed while booting installed systems"
log "EFI System Partition unchanged across both OS boots"

log "dualboot: PASS — existing Debian OS partitions and EFI files preserved by free-space Astra install, GRUB detects the second OS, installed Astra boots and passes full validation, and the existing OS still boots from its preserved fallback loader."
