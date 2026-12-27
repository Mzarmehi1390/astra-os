#!/bin/bash
# Windows-like dual-boot validation (amd64 UEFI):
#   - free-space Astra install into a GPT disk containing a Windows-like ESP
#     (EFI/Microsoft/Boot files), MSR, simulated Windows volume and a
#     BitLocker-style raw partition
#   - every existing partition entry, every pre-existing ESP file, and the raw
#     bytes of the Windows/MSR/BitLocker partitions must remain identical
#   - installed Astra must boot and pass the full validation suite
# This tests preservation and safe coexistence; it does not boot real Windows
# and does not decrypt or claim compatibility with real BitLocker volumes.
# Usage: tests/qemu/windows-dualboot.sh [amd64] [disk.img]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
DISK_SRC="${2:-$REPO_ROOT/build/windows/disk.img}"
[ "$ARCH" = "amd64" ] || die "windows-dualboot.sh validates amd64 UEFI only"
[ -s "$DISK_SRC" ] || die "Windows-like fixture not found: $DISK_SRC (run scripts/build-windows-fixture.sh first)"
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

DISK="$WORK/windows-dualboot.img"
cp --sparse=always "$DISK_SRC" "$DISK"
parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.before"
BEFORE_COUNT="$(wc -l < "$WORK/partitions.before")"
[ "$BEFORE_COUNT" -eq 4 ] || die "expected 4 pre-existing Windows-like partitions, found $BEFORE_COUNT"

# Hash the raw content of the Windows/MSR/BitLocker partitions (MiB 513..4113).
dd if="$DISK" bs=1M skip=513 count=3600 status=none | sha256sum | awk '{print $1}' > "$WORK/win-data.before"

esp_hashes() {
  local img="$1" out="$2" loop i
  loop="$($SUDO losetup --find --show --partscan "$img")"
  LOOP="$loop"
  for i in $(seq 1 40); do [ -b "${loop}p1" ] && break; sleep 0.5; done
  [ -b "${loop}p1" ] || die "ESP partition device did not appear"
  MNT="$(mktemp -d "$WORK/esp.XXXXXX")"
  $SUDO mount -o ro "${loop}p1" "$MNT" || die "cannot mount ESP read-only"
  ( cd "$MNT" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum ) > "$out"
  $SUDO umount "$MNT"
  MNT=""
  $SUDO losetup -d "$loop"
  LOOP=""
}
esp_hashes "$DISK" "$WORK/esp.before"
for f in './EFI/Microsoft/Boot/bootmgfw.efi' './EFI/Microsoft/Boot/BCD' './EFI/BOOT/BOOTX64.EFI'; do
  grep -q "  ${f}\$" "$WORK/esp.before" || die "fixture ESP is missing $f"
done
log "Recorded $BEFORE_COUNT partitions, Windows/MSR/BitLocker raw data hash, and $(wc -l < "$WORK/esp.before") ESP files"

TEST_ISO="$WORK/install-free.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install-free /dev/vda" >/dev/null
VARS_INSTALL="$WORK/vars-install.fd"
cp "$VARS_TEMPLATE" "$VARS_INSTALL"
UEFI_VARS_WORK="$VARS_INSTALL"
SERIAL="$WORK/install.serial"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Booting live ISO for free-space install alongside Windows-like layout"
"${QEMU[@]}" >"$WORK/install.out" 2>"$WORK/install.err" &
PID=$!
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-1800}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "Windows-like free-space installation failed (result $rc)"
  show_serial_tail "$SERIAL" 160
  exit 1
fi
log "Guest reported: $(grep -a 'ASTRA-INSTALL-TEST: PASS' "$SERIAL" | tail -n 1 | tr -d '\r')"
grep -aq 'Pre-write validation OK' "$SERIAL" || die "installer did not perform pre-write disk validation"
wait_or_kill "$PID" 120
PID=""

parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.after"
while IFS= read -r old; do
  grep -qF "$old" "$WORK/partitions.after" || die "existing partition was modified: $old"
done < "$WORK/partitions.before"
AFTER_COUNT="$(wc -l < "$WORK/partitions.after")"
[ "$AFTER_COUNT" -eq $((BEFORE_COUNT + 1)) ] || die "expected one new partition (before=$BEFORE_COUNT after=$AFTER_COUNT)"
log "All $BEFORE_COUNT Windows-like partition entries unchanged; one new Astra root partition added"

dd if="$DISK" bs=1M skip=513 count=3600 status=none | sha256sum | awk '{print $1}' > "$WORK/win-data.after"
cmp -s "$WORK/win-data.before" "$WORK/win-data.after" || die "Windows/MSR/BitLocker partition data changed during installation"
log "Windows, MSR and BitLocker-style partition bytes unchanged (sha256 verified)"

esp_hashes "$DISK" "$WORK/esp.after"
while IFS= read -r line; do
  grep -qxF "$line" "$WORK/esp.after" || die "existing Windows ESP file was modified or removed: ${line#*  }"
done < "$WORK/esp.before"
grep -q '  \./EFI/astra/shimx64\.efi$' "$WORK/esp.after" || die "signed shim missing from EFI/astra"
grep -q '  \./EFI/astra/grubx64\.efi$' "$WORK/esp.after" || die "GRUB EFI binary missing from EFI/astra"
grep -q '  \./EFI/debian/grub\.cfg$' "$WORK/esp.after" || die "signed early GRUB config missing from EFI/debian"
grep -qxF "$(grep '  \./EFI/BOOT/BOOTX64\.EFI$' "$WORK/esp.before")" "$WORK/esp.after" || die "existing Windows fallback loader was overwritten"
log "All existing Microsoft EFI files and fallback loader preserved; Astra signed chain added"

# Inspect generated GRUB menu for optional Windows detection (reported, not required).
LOOP="$($SUDO losetup --find --show --partscan "$DISK")"
for _ in $(seq 1 40); do [ -b "${LOOP}p5" ] && break; sleep 0.5; done
if [ -b "${LOOP}p5" ]; then
  MNT="$(mktemp -d "$WORK/root.XXXXXX")"
  if $SUDO mount -o ro "${LOOP}p5" "$MNT"; then
    if $SUDO grep -qi 'windows' "$MNT/boot/grub/grub.cfg" 2>/dev/null; then
      log "os-prober generated a Windows entry in the GRUB menu"
    else
      log "Note: os-prober did not generate a Windows menu entry for the FAT32 placeholder fixture"
    fi
    $SUDO umount "$MNT"
  fi
  MNT=""
fi
$SUDO losetup -d "$LOOP"
LOOP=""

UEFI_VARS_WORK="$VARS_INSTALL"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
QEMU+=(-nic "user,model=e1000")
log "Booting installed Astra alongside preserved Windows-like layout for full validation"
if ! env LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}" STEP_TIMEOUT="${STEP_TIMEOUT:-120}" EXPECT_NETWORK=1 \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/astra.serial" -- "${QEMU[@]}"; then
  log "Installed Astra validation with Windows-like layout failed"
  [ -f "$WORK/astra.serial" ] && tail -n 160 "$WORK/astra.serial" >&2
  exit 1
fi
log "windows-dualboot: PASS — free-space install preserved all Windows-like partitions, Microsoft EFI files, fallback loader and BitLocker-style partition bytes; installed Astra passed full validation. Real Windows boot/BitLocker decryption are not exercised."
