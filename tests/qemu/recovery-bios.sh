#!/bin/bash
# BIOS bootloader recovery validation (amd64):
# installs Astra once in BIOS/legacy boot mode, then for deliberate boot
# failures runs the live ISO's astra-boot-repair against the target disk and
# verifies the installed system boots to a login prompt again (and powers off):
#   1. missing /boot/grub/grub.cfg
#   2. invalid root UUID in grub.cfg
#   3. interrupted/truncated bootloader install (MBR boot code + embedding area
#      zeroed, /boot/grub removed)
# Usage: tests/qemu/recovery-bios.sh [amd64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
[ "$ARCH" = "amd64" ] || die "recovery-bios.sh validates amd64 BIOS only"
FIRMWARE="bios"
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

DISK="$WORK/installed-bios.img"
truncate -s 8G "$DISK"

# Install Astra once in BIOS mode.
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install /dev/vda" >/dev/null
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Installing Astra OS once as the BIOS recovery test baseline"
"${QEMU[@]}" >"$WORK/install.out" 2>"$WORK/install.err" &
PID=$!
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-1800}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  show_serial_tail "$SERIAL" 160
  die "BIOS baseline installation failed (result $rc)"
fi
grep -aq 'Pre-write validation OK' "$SERIAL" || die "BIOS baseline installation did not perform pre-write disk validation"
wait_or_kill "$PID" 120
PID=""

attach_disk() {
  local pstart psize
  read -r pstart psize < <(parted -m -s "$DISK" unit B print 2>/dev/null | awk -F: '
    $1 ~ /^[0-9]+$/ {
      s = $2; z = $4;
      gsub(/[^0-9]/, "", s); gsub(/[^0-9]/, "", z);
      if (z != "") { print s, z; exit }
    }')
  [ -n "$pstart" ] && [ -n "$psize" ] || die "cannot determine BIOS root partition offset/size"
  # Map the root partition directly at its byte offset so mounting does not
  # depend on udev creating a loop partition node.
  LOOP="$($SUDO losetup --find --show --offset "$pstart" --sizelimit "$psize" "$DISK")"
  [ -b "$LOOP" ] || die "BIOS root loop device did not appear"
}
detach_disk() {
  if [ -n "$MNT" ]; then $SUDO umount "$MNT" 2>/dev/null || true; MNT=""; fi
  if [ -n "$LOOP" ]; then
    $SUDO losetup -d "$LOOP" 2>/dev/null || true
    $SUDO udevadm settle >/dev/null 2>&1 || true
    LOOP=""
  fi
}
mount_root() {
  attach_disk
  MNT="$(mktemp -d "$WORK/root.XXXXXX")"
  $SUDO mount "$LOOP" "$MNT" || die "cannot mount BIOS root partition"
}

damage_scenario() {
  local scenario="$1"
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
    incomplete-bootloader)
      mount_root
      $SUDO rm -rf "$MNT/boot/grub"
      detach_disk
      $SUDO dd if=/dev/zero of="$DISK" bs=1 count=446 conv=notrunc status=none
      $SUDO dd if=/dev/zero of="$DISK" bs=512 seek=1 count=2047 conv=notrunc status=none
      ;;
    *) die "unknown BIOS recovery scenario: $scenario" ;;
  esac
}

run_repair() {
  local scenario="$1"
  local test_iso="$WORK/repair-${scenario}.iso"
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$test_iso" "boot-repair /dev/vda" >/dev/null
  local serial="$WORK/repair-${scenario}.serial"
  build_qemu_args "$ARCH" "$FIRMWARE" "$serial" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  add_cdrom_args "$test_iso" QEMU
  log "Scenario '$scenario': booting live ISO in BIOS mode with astra-boot-repair"
  "${QEMU[@]}" >"$WORK/repair-${scenario}.out" 2>"$WORK/repair-${scenario}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$serial" 'ASTRA-BOOT-REPAIR-TEST: PASS' 'ASTRA-BOOT-REPAIR-TEST: FAIL' "${REPAIR_TIMEOUT:-1200}"
  local rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    show_serial_tail "$serial" 160
    die "BIOS boot repair failed for scenario '$scenario' (result $rc)"
  fi
  grep -aq 'ASTRA-BOOT-REPAIR: PASS .*firmware=bios chain=standard' "$serial" \
    || die "BIOS repair did not report firmware=bios for scenario '$scenario'"
  wait_or_kill "$PID" 120
  PID=""
}

boot_check() {
  local scenario="$1"
  build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  log "Scenario '$scenario': booting repaired BIOS installed system"
  if ! env BOOT_CHECK_ONLY=1 LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
    BOOT_TIMEOUT="${RECOVERY_BOOT_TIMEOUT:-600}" STEP_TIMEOUT=120 \
    python3 "$SCRIPT_DIR/installed-login.py" "$WORK/boot-${scenario}.serial" -- "${QEMU[@]}"; then
    [ -f "$WORK/boot-${scenario}.serial" ] && tail -n 160 "$WORK/boot-${scenario}.serial" >&2
    die "repaired BIOS system did not boot for scenario '$scenario'"
  fi
  log "Scenario '$scenario': repaired BIOS system booted and powered off cleanly"
}

SCENARIOS=(grub-config-missing invalid-root-uuid incomplete-bootloader)
for scenario in "${SCENARIOS[@]}"; do
  damage_scenario "$scenario"
  run_repair "$scenario"
  boot_check "$scenario"
done

log "recovery-bios: PASS — all ${#SCENARIOS[@]} BIOS boot failure scenarios were repaired by astra-boot-repair and booted to login."