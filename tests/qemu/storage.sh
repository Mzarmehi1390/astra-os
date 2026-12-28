#!/bin/bash
# Storage safety and recovery QEMU integration test (amd64 UEFI):
#   - installs Astra OS once on /dev/vda
#   - boots the installed system with a blank disposable 2 GiB disk at /dev/vdb
#   - runs storage-guest.sh: storage status, fstab add/remove/restore and
#     rollback, fsck read-only/repair/root refusal, mkfs, swap partition/file,
#     partitions (GPT + MSDOS loop), LUKS, account DB backup/restore and
#     missing-utility/device-disappearance failure paths.
# All destructive operations target the disposable /dev/vdb or a loop image.
# Usage: tests/qemu/storage.sh [amd64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
[ "$ARCH" = "amd64" ] || die "storage.sh validates amd64 UEFI only"
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso python3 qemu-img qemu-system-x86_64
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"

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
truncate -s 8G "$DISK"
truncate -s 2G "$SPARE"

# Install Astra OS once.
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install /dev/vda" >/dev/null
cp "$VARS_TEMPLATE" "$WORK/vars-install.fd"
UEFI_VARS_WORK="$WORK/vars-install.fd"
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Installing Astra OS once as the storage test baseline"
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
grep -aq 'Pre-write validation OK' "$SERIAL" || die "baseline installation did not perform pre-write disk validation"
wait_or_kill "$PID" 120
PID=""

# Boot installed system with the spare disk attached.
cp "$VARS_TEMPLATE" "$WORK/vars-storage.fd"
UEFI_VARS_WORK="$WORK/vars-storage.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_disk_args "$SPARE" raw hd1 QEMU
QEMU+=(-nic "user,model=e1000")
log "Booting installed Astra with disposable /dev/vdb for storage safety tests"
if ! env STORAGE_ONLY=1 LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${STORAGE_BOOT_TIMEOUT:-600}" STEP_TIMEOUT="${STEP_TIMEOUT:-120}" \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/storage.serial" -- "${QEMU[@]}"; then
  log "Storage safety tests failed"
  [ -f "$WORK/storage.serial" ] && tail -n 200 "$WORK/storage.serial" >&2
  exit 1
fi
grep -aq 'ASTRA-STORAGE-TEST: PASS' "$WORK/storage.serial" || die "guest did not report ASTRA-STORAGE-TEST: PASS"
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
  'msdos partition create, loop filesystem and device disappearance handling OK'; do
  grep -aqF -- "$marker" "$WORK/storage.serial" || die "storage guest evidence missing from transcript: $marker"
done
log "storage: PASS — partition/mkfs/fsck/fstab/swap/LUKS/LVM/RAID/filesystem/recovery and failure paths verified on disposable disks."
