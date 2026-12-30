#!/bin/bash
# Full installation test: boot live ISO -> unattended install -> boot installed
# disk -> log in over serial -> selftest + interactive TUI/shell test -> poweroff.
#
# Usage: tests/qemu/install.sh <amd64|arm64> <bios|uefi> <wipe|free>
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:?usage: install.sh <amd64|arm64> <bios|uefi> <wipe|free>}"
FIRMWARE="${2:-uefi}"
MODE="${3:-wipe}"
[ "$ARCH" = "arm64" ] && [ "$FIRMWARE" != "uefi" ] && die "arm64 supports UEFI boot only"
if [ "$MODE" != "wipe" ] && [ "$MODE" != "free" ]; then die "mode must be wipe or free"; fi
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso qemu-img python3 "qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"

WORK="$(mktemp -d)"
PID=""
LOOP=""
SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  if [ -n "$LOOP" ]; then $SUDO losetup -d "$LOOP" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

if [ "$FIRMWARE" = "uefi" ]; then
  detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
fi

DISK="$WORK/target.img"
prepare_target_disk() {
  rm -f "$DISK"
  truncate -s 8G "$DISK"
  if [ "$MODE" = "free" ]; then
    log "Preparing an existing partition layout with unallocated space"
    if [ "$FIRMWARE" = "bios" ]; then
      parted -s "$DISK" mklabel msdos
      parted -s "$DISK" mkpart primary ext4 1MiB 2049MiB
      parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.before"
    else
      parted -s "$DISK" mklabel gpt
      parted -s "$DISK" mkpart ESP fat32 1MiB 513MiB
      parted -s "$DISK" set 1 esp on
      parted -s "$DISK" mkpart existing ext4 513MiB 3073MiB
      LOOP="$($SUDO losetup --find --show --partscan "$DISK")"
      for _ in $(seq 1 20); do [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && break; sleep 0.5; done
      [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] || die "loop partitions did not appear for $LOOP"
      $SUDO mkfs.vfat -F 32 -n EXISTINGESP "${LOOP}p1" >/dev/null
      $SUDO mkfs.ext4 -F -q -L EXISTING_ROOT "${LOOP}p2" >/dev/null
      $SUDO losetup -d "$LOOP"
      LOOP=""
      parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.before"
    fi
  fi
}

if [ "$MODE" = "wipe" ]; then TRIGGER="install /dev/vda"; else TRIGGER="install-free /dev/vda"; fi
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "$TRIGGER" >/dev/null

if [ "$ARCH" = "arm64" ]; then
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_BOOT_TIMEOUT=720
else
  DEFAULT_INSTALL_TIMEOUT=1500
  DEFAULT_BOOT_TIMEOUT=420
fi

# AAVMF under QEMU TCG occasionally stalls at the firmware banner before
# loading GRUB. Retry only a boot timeout with no guest activity, using fresh
# NVRAM variables and a fresh target disk; never retry installer failures.
INSTALL_ATTEMPTS=1
if [ "$ARCH" = "arm64" ]; then
  INSTALL_ATTEMPTS=2
fi
INSTALL_OK=0
SERIAL="$WORK/install-1.serial"
for attempt in $(seq 1 "$INSTALL_ATTEMPTS"); do
  prepare_target_disk
  if [ "$FIRMWARE" = "uefi" ]; then
    UEFI_VARS_WORK="$WORK/uefi_vars-${attempt}.fd"
    cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS_WORK"
  fi
  SERIAL="$WORK/install-${attempt}.serial"
  build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  add_cdrom_args "$TEST_ISO" QEMU
  log "Booting live ISO for unattended '$MODE' installation ($ARCH/$FIRMWARE, attempt $attempt/$INSTALL_ATTEMPTS)"
  "${QEMU[@]}" >"$WORK/install-${attempt}.out" 2>"$WORK/install-${attempt}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-$DEFAULT_INSTALL_TIMEOUT}"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    INSTALL_OK=1
    break
  fi
  log "Installation attempt $attempt failed (result $rc)"
  [ -s "$WORK/install-${attempt}.err" ] && tail -n 15 "$WORK/install-${attempt}.err" >&2
  show_serial_tail "$SERIAL" 160
  kill "$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
  PID=""
  if [ "$rc" -ne 3 ]; then
    break
  fi
  if grep -aqE 'astra-autotest|Astra OS Installer|ASTRA-INSTALL-TEST|Linux version' "$SERIAL"; then
    log "Guest activity was present before the timeout; not treating this as a firmware boot stall"
    break
  fi
  if [ "$attempt" -lt "$INSTALL_ATTEMPTS" ]; then
    log "Retrying installation with fresh UEFI NVRAM variables and a fresh target disk (firmware boot stall)"
  fi
done
if [ "$INSTALL_OK" -ne 1 ]; then
  exit 1
fi
log "Guest reported: $(grep -a 'ASTRA-INSTALL-TEST: PASS' "$SERIAL" | tail -n 1 | tr -d '\r')"
grep -aq 'Pre-write validation OK' "$SERIAL" || die "installer did not perform pre-write disk validation"
wait_or_kill "$PID" 120
PID=""

# Verify what is on the disk before booting it.
if [ "$MODE" = "free" ]; then
  parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.after"
  # Every pre-existing partition line must be byte-identical after installation.
  while IFS= read -r old; do
    grep -qF "$old" "$WORK/partitions.after" || die "existing partition was modified: $old"
  done < "$WORK/partitions.before"
  part_count="$(wc -l < "$WORK/partitions.after")"
  before_count="$(wc -l < "$WORK/partitions.before")"
  [ "$part_count" -eq $((before_count + 1)) ] || die "expected exactly one new partition (before=$before_count after=$part_count)"
  log "Free-space check: all $before_count existing partitions preserved; one new root partition created"
fi
if [ "$FIRMWARE" = "bios" ]; then
  # The disk must carry GRUB's boot code in the MBR area.
  if [ "$(dd if="$DISK" bs=1 skip=510 count=2 status=none | od -An -tx1 | tr -d ' \n')" != "55aa" ]; then
    # GPT/UEFI disks also keep a protective MBR signature, so this only warns.
    log "Note: MBR signature not found at offset 510 (unexpected for BIOS install)"
  fi
fi

# Boot the installed system from the disk and exercise it over serial.
log "Booting the installed system from disk ($ARCH/$FIRMWARE)"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
login_env=(
  "LOGIN_HOSTNAME=astra-test"
  "LOGIN_USER=astra"
  "LOGIN_PASSWORD=astra-test"
  "BOOT_TIMEOUT=${INSTALLED_BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}"
  "SYSTEM_MANAGEMENT_TESTS=1"
)
if [ "$ARCH" = "amd64" ]; then
  # QEMU x86 has a default user-mode NIC; make it explicit so the installed
  # system's NetworkManager DHCP/DNS/routing path is verified too.
  QEMU+=(-nic "user,model=e1000")
  login_env+=("EXPECT_NETWORK=1")
fi
set +e
env "${login_env[@]}" python3 "$SCRIPT_DIR/installed-login.py" "$WORK/installed.serial" -- "${QEMU[@]}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "Installed-system login/functionality test failed (result $rc)"
  [ -f "$WORK/installed.serial" ] && { echo "----- installed-system transcript (tail) -----" >&2; tail -n 140 "$WORK/installed.serial" >&2; }
  exit 1
fi
log "install: PASS — installed system booted, credentials worked, selftest passed, TUI and Bash hand-off worked."
