#!/bin/bash
# LVM storage compatibility validation (amd64 UEFI):
#   - fixture has an ESP + an existing LVM physical volume (VG/LV) + free space
#   - live installation into free space must detect the LVM PV, preserve the
#     partition and its raw bytes, create its own plain ext4 root partition,
#     and never format/select the LVM volume
#   - installed Astra must boot and pass validation with the LVM PV intact
# Usage: tests/qemu/lvm.sh [amd64] [disk.img]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
DISK_SRC="${2:-$REPO_ROOT/build/lvm/disk.img}"
[ "$ARCH" = "amd64" ] || die "lvm.sh validates amd64 UEFI only"
[ -s "$DISK_SRC" ] || die "LVM fixture not found: $DISK_SRC (run scripts/build-lvm-fixture.sh first)"
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso parted python3 sha256sum qemu-system-x86_64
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

DISK="$WORK/lvm.img"
cp --sparse=always "$DISK_SRC" "$DISK"
parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.before"
BEFORE_COUNT="$(wc -l < "$WORK/partitions.before")"
[ "$BEFORE_COUNT" -eq 2 ] || die "expected 2 pre-existing partitions (ESP + LVM PV), found $BEFORE_COUNT"
# Hash the LVM PV partition bytes (MiB 513..3585) before installation.
dd if="$DISK" bs=1M skip=513 count=3072 status=none | sha256sum | awk '{print $1}' > "$WORK/lvm-data.before"
log "Recorded $BEFORE_COUNT existing partitions and LVM PV partition bytes"

TEST_ISO="$WORK/install-free.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install-free /dev/vda" >/dev/null
VARS_INSTALL="$WORK/vars-install.fd"
cp "$VARS_TEMPLATE" "$VARS_INSTALL"
UEFI_VARS_WORK="$VARS_INSTALL"
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Booting live ISO for free-space install alongside existing LVM PV"
"${QEMU[@]}" >"$WORK/install.out" 2>"$WORK/install.err" &
PID=$!
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-1800}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "LVM free-space installation failed (result $rc)"
  show_serial_tail "$SERIAL" 160
  exit 1
fi
grep -aq 'LVM physical volumes' "$SERIAL" || die "installer did not report detection of the LVM physical volume"
grep -aq 'Pre-write validation OK' "$SERIAL" || die "installer did not perform pre-write disk validation"
log "Guest reported: $(grep -a 'ASTRA-INSTALL-TEST: PASS' "$SERIAL" | tail -n 1 | tr -d '\r')"
log "Installer logged detection of the LVM physical volume"
wait_or_kill "$PID" 120
PID=""

parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.after"
while IFS= read -r old; do
  grep -qF "$old" "$WORK/partitions.after" || die "existing partition was modified: $old"
done < "$WORK/partitions.before"
AFTER_COUNT="$(wc -l < "$WORK/partitions.after")"
[ "$AFTER_COUNT" -eq $((BEFORE_COUNT + 1)) ] || die "expected one new root partition (before=$BEFORE_COUNT after=$AFTER_COUNT)"
grep -qE '^3:.*:ext4:' "$WORK/partitions.after" || die "new Astra root partition is not a plain ext4 partition"
dd if="$DISK" bs=1M skip=513 count=3072 status=none | sha256sum | awk '{print $1}' > "$WORK/lvm-data.after"
cmp -s "$WORK/lvm-data.before" "$WORK/lvm-data.after" || die "existing LVM PV partition bytes changed during installation"
log "LVM PV partition entry and raw bytes unchanged; one new ext4 root partition created"

UEFI_VARS_WORK="$VARS_INSTALL"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
QEMU+=(-nic "user,model=e1000")
log "Booting installed Astra with preserved LVM PV for validation"
if ! env LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}" STEP_TIMEOUT="${STEP_TIMEOUT:-120}" EXPECT_NETWORK=1 LVM_TESTS=1 \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/astra.serial" -- "${QEMU[@]}"; then
  log "Installed Astra validation with LVM layout failed"
  [ -f "$WORK/astra.serial" ] && tail -n 160 "$WORK/astra.serial" >&2
  exit 1
fi
log "lvm: PASS — installer detected and preserved the existing LVM PV partition bytes, created a separate plain ext4 root, installed Astra passed full validation, and astra-ctl storage lvm activated/deactivated the preserved VG/LV with verified mapper devices and rejected invalid/missing targets."
