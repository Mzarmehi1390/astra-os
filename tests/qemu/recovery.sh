#!/bin/bash
# Bootloader recovery validation (amd64 UEFI):
# installs Astra once, then for several deliberate boot failures runs the
# live ISO's astra-boot-repair against the target disk and verifies the
# installed system boots to a login prompt again (and powers off cleanly):
#   1. missing /boot/grub/grub.cfg (failed GRUB configuration generation)
#   2. invalid root UUID in grub.cfg
#   3. broken initramfs reference in grub.cfg
#   4. missing EFI Astra/debian/BOOT bootloader files
#   5. missing grub.cfg + /boot/grub + EFI files (incomplete bootloader install)
# Every boot uses fresh UEFI NVRAM variables (forcing the removable fallback
# loader) to cover missing/reordered NVRAM boot entries as well.
# Usage: tests/qemu/recovery.sh [amd64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
[ "$ARCH" = "amd64" ] || die "recovery.sh validates amd64 UEFI only"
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
VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
DISK="$WORK/installed.img"
truncate -s 8G "$DISK"

# Install Astra once.
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install /dev/vda" >/dev/null
VARS_INSTALL="$WORK/vars-install.fd"
cp "$VARS_TEMPLATE" "$VARS_INSTALL"
UEFI_VARS_WORK="$VARS_INSTALL"
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Installing Astra OS once as the recovery test baseline"
"${QEMU[@]}" >"$WORK/install.out" 2>"$WORK/install.err" &
PID=$!
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-1800}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  show_serial_tail "$SERIAL" 160
  die "baseline installation failed (result $rc)"
fi
wait_or_kill "$PID" 120
PID=""

attach_disk() {
  LOOP="$($SUDO losetup --find --show --partscan "$DISK")"
  local i
  for i in $(seq 1 40); do [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && break; sleep 0.5; done
  [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] || die "disk partitions did not appear"
}
detach_disk() {
  if [ -n "$MNT" ]; then $SUDO umount "$MNT" 2>/dev/null || true; MNT=""; fi
  if [ -n "$LOOP" ]; then $SUDO losetup -d "$LOOP" 2>/dev/null || true; LOOP=""; fi
}

mount_root() {
  attach_disk
  MNT="$(mktemp -d "$WORK/root.XXXXXX")"
  $SUDO mount "${LOOP}p2" "$MNT" || die "cannot mount root partition"
}
mount_esp() {
  attach_disk
  MNT="$(mktemp -d "$WORK/esp.XXXXXX")"
  $SUDO mount "${LOOP}p1" "$MNT" || die "cannot mount ESP"
}

damage_scenario() {
  local scenario="$1"
  local rootdir
  case "$scenario" in
    grub-config-missing)
      mount_root
      $SUDO rm -f "$MNT/boot/grub/grub.cfg"
      detach_disk
      ;;
    invalid-root-uuid)
      mount_root
      $SUDO sed -i -E 's/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/00000000-0000-0000-0000-000000000000/g' "$MNT/boot/grub/grub.cfg"
      detach_disk
      ;;
    broken-initramfs)
      mount_root
      $SUDO sed -i -E 's#initrd[[:space:]]+/boot/[^[:space:]]+#initrd /boot/initrd.img-does-not-exist#' "$MNT/boot/grub/grub.cfg"
      detach_disk
      ;;
    missing-bootloader)
      mount_esp
      $SUDO rm -rf "$MNT/EFI/astra" "$MNT/EFI/debian" "$MNT/EFI/BOOT"
      detach_disk
      ;;
    incomplete-bootloader)
      mount_root
      rootdir="$MNT"
      $SUDO rm -rf "$rootdir/boot/grub"
      $SUDO umount "$rootdir"
      MNT="$rootdir"
      $SUDO mount "${LOOP}p1" "$MNT"
      $SUDO rm -rf "$MNT/EFI/astra" "$MNT/EFI/debian" "$MNT/EFI/BOOT"
      detach_disk
      ;;
    *) die "unknown recovery scenario: $scenario" ;;
  esac
}

run_repair() {
  local scenario="$1"
  local test_iso="$WORK/repair-${scenario}.iso"
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$test_iso" "boot-repair /dev/vda" >/dev/null
  local vars="$WORK/vars-repair-${scenario}.fd"
  cp "$VARS_TEMPLATE" "$vars"
  UEFI_VARS_WORK="$vars"
  local serial="$WORK/repair-${scenario}.serial"
  build_qemu_args "$ARCH" "$FIRMWARE" "$serial" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  add_cdrom_args "$test_iso" QEMU
  log "Scenario '$scenario': booting live ISO with astra-boot-repair"
  "${QEMU[@]}" >"$WORK/repair-${scenario}.out" 2>"$WORK/repair-${scenario}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$serial" 'ASTRA-BOOT-REPAIR-TEST: PASS' 'ASTRA-BOOT-REPAIR-TEST: FAIL' "${REPAIR_TIMEOUT:-1200}"
  local rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    show_serial_tail "$serial" 160
    die "boot repair failed for scenario '$scenario' (result $rc)"
  fi
  wait_or_kill "$PID" 120
  PID=""
}

boot_check() {
  local scenario="$1"
  local vars="$WORK/vars-boot-${scenario}.fd"
  cp "$VARS_TEMPLATE" "$vars"
  UEFI_VARS_WORK="$vars"
  build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  log "Scenario '$scenario': booting repaired installed system with fresh UEFI NVRAM"
  if ! env BOOT_CHECK_ONLY=1 LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
    BOOT_TIMEOUT="${RECOVERY_BOOT_TIMEOUT:-600}" STEP_TIMEOUT=120 \
    python3 "$SCRIPT_DIR/installed-login.py" "$WORK/boot-${scenario}.serial" -- "${QEMU[@]}"; then
    [ -f "$WORK/boot-${scenario}.serial" ] && tail -n 160 "$WORK/boot-${scenario}.serial" >&2
    die "repaired system did not boot for scenario '$scenario'"
  fi
  log "Scenario '$scenario': repaired system booted and powered off cleanly"
}

SCENARIOS=(grub-config-missing invalid-root-uuid broken-initramfs missing-bootloader incomplete-bootloader)
for scenario in "${SCENARIOS[@]}"; do
  damage_scenario "$scenario"
  run_repair "$scenario"
  boot_check "$scenario"
done

log "recovery: PASS — all ${#SCENARIOS[@]} boot failure scenarios were repaired by astra-boot-repair and booted under fresh UEFI NVRAM."
