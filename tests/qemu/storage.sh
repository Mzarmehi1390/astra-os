#!/bin/bash
# Storage safety and recovery QEMU integration test (amd64 and arm64 UEFI):
#   - installs Astra OS once on /dev/vda
#   - boots the installed system with blank disposable disks at /dev/vdb
#     (2 GiB storage tests) and /dev/vdc (1 GiB TUI destructive workflow tests)
#   - runs storage-guest.sh: storage status, fstab add/remove/restore and
#     rollback, fsck read-only/repair/root refusal, mkfs, swap partition/file,
#     partitions (GPT + MSDOS loop), LUKS, LVM, RAID, account DB backup/restore
#     and missing-utility/device-disappearance failure paths
#   - drives the TUI storage module over serial: partition create/resize/delete
#     confirmations and cancellations, invalid input, LUKS format/open/close and
#     RAID create/stop with verified device state and secret hygiene
# All destructive operations target the disposable /dev/vdb, /dev/vdc or loops.
# Usage: tests/qemu/storage.sh [amd64|arm64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
case "$ARCH" in amd64|arm64) ;; *) die "usage: storage.sh [amd64|arm64]" ;; esac
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
QEMU_BIN="qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
require_tools xorriso python3 qemu-img "$QEMU_BIN"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
if [ "$ARCH" = "arm64" ]; then
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_BOOT_TIMEOUT=1200
  DEFAULT_STEP_TIMEOUT=240
  DEFAULT_STORAGE_TEST_TIMEOUT=2400
else
  DEFAULT_INSTALL_TIMEOUT=1800
  DEFAULT_BOOT_TIMEOUT=600
  DEFAULT_STEP_TIMEOUT=120
  DEFAULT_STORAGE_TEST_TIMEOUT=1500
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
SPARE="$WORK/spare.img"
TUI_SPARE_IMG="$WORK/tui-spare.img"
truncate -s 8G "$DISK"
truncate -s 2G "$SPARE"
truncate -s 1G "$TUI_SPARE_IMG"

# Install Astra OS once. AAVMF under QEMU TCG occasionally stalls at firmware
# boot; retry only a no-activity boot timeout with fresh NVRAM and disk.
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install /dev/vda" >/dev/null
INSTALL_ATTEMPTS=1
if [ "$ARCH" = "arm64" ]; then INSTALL_ATTEMPTS=2; fi
INSTALL_OK=0
INSTALL_SERIAL=""
for attempt in $(seq 1 "$INSTALL_ATTEMPTS"); do
  rm -f "$DISK"
  truncate -s 8G "$DISK"
  cp "$VARS_TEMPLATE" "$WORK/vars-install-${attempt}.fd"
  UEFI_VARS_WORK="$WORK/vars-install-${attempt}.fd"
  INSTALL_SERIAL="$WORK/install-${attempt}.serial"
  build_qemu_args "$ARCH" "$FIRMWARE" "$INSTALL_SERIAL" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  add_cdrom_args "$TEST_ISO" QEMU
  log "Installing Astra OS once as the storage test baseline ($ARCH attempt $attempt/$INSTALL_ATTEMPTS)"
  "${QEMU[@]}" >"$WORK/install-${attempt}.out" 2>"$WORK/install-${attempt}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$INSTALL_SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-$DEFAULT_INSTALL_TIMEOUT}"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    INSTALL_OK=1
    break
  fi
  log "Baseline installation attempt $attempt failed (result $rc)"
  show_serial_tail "$INSTALL_SERIAL" 160
  kill "$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
  PID=""
  if [ "$rc" -ne 3 ]; then break; fi
  if grep -aqE 'astra-autotest|Astra OS Installer|ASTRA-INSTALL-TEST|Linux version' "$INSTALL_SERIAL"; then break; fi
done
if [ "$INSTALL_OK" -ne 1 ]; then exit 1; fi
grep -aq 'Pre-write validation OK' "$INSTALL_SERIAL" || die "baseline installation did not perform pre-write disk validation"
wait_or_kill "$PID" 120
PID=""

# Boot installed system with the disposable spare disks attached.
cp "$VARS_TEMPLATE" "$WORK/vars-storage.fd"
UEFI_VARS_WORK="$WORK/vars-storage.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_disk_args "$SPARE" raw hd1 QEMU
add_disk_args "$TUI_SPARE_IMG" raw hd2 QEMU
if [ "$ARCH" = "amd64" ]; then
  QEMU+=(-nic "user,model=e1000")
fi
log "Booting installed Astra with disposable /dev/vdb and /dev/vdc for storage safety and TUI workflow tests"
if ! env STORAGE_ONLY=1 TUI_STORAGE_SAFETY=1 TUI_SPARE=/dev/vdc \
  LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${STORAGE_BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}" \
  STEP_TIMEOUT="${STEP_TIMEOUT:-$DEFAULT_STEP_TIMEOUT}" \
  STORAGE_TEST_TIMEOUT="${STORAGE_TEST_TIMEOUT:-$DEFAULT_STORAGE_TEST_TIMEOUT}" \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/storage.serial" -- "${QEMU[@]}"; then
  log "Storage safety tests failed"
  [ -f "$WORK/storage.serial" ] && tail -n 240 "$WORK/storage.serial" >&2
  exit 1
fi
grep -aq 'ASTRA-STORAGE-TEST: PASS' "$WORK/storage.serial" || die "guest did not report ASTRA-STORAGE-TEST: PASS"
grep -aq 'ASTRA-TUI-STORAGE-SAFETY: PASS' "$WORK/storage.serial" || die "guest did not report TUI storage safety completion"
if grep -aq 'tui-luks-secret-0123456789' "$WORK/storage.serial"; then
  die "TUI LUKS key material leaked into the serial transcript"
fi
for marker in \
  'partition create/delete on GPT and guards OK' \
  'partition free/verify/flags/type/resize and guards OK' \
  'vfat corruption detection and repair verification OK' \
  'swap partition and swap file lifecycle OK' \
  'LVM lifecycle, filesystem resize, metadata backup/restore and missing-PV diagnostics OK' \
  'LUKS keyslots, passphrase change, header backup/verify/restore and locked/unlocked diagnostics OK' \
  'ext2/ext3/xfs/btrfs mkfs and fsck checks OK' \
  'RAID create, members, stop, explicit assemble and degraded diagnostics OK' \
  'storage recovery diagnostics and failure guidance OK' \
  'account database backup validation and guarded recovery OK' \
  'stale partition-table convergence regression OK (3 cycles)' \
  'msdos partition create, loop filesystem and device disappearance handling OK'; do
  grep -aqF -- "$marker" "$WORK/storage.serial" || die "storage guest evidence missing from transcript: $marker"
done
log "storage: PASS — $ARCH partition/mkfs/fsck/fstab/swap/LUKS/LVM/RAID/filesystem/recovery, failure paths and TUI destructive confirmations verified on disposable disks."
