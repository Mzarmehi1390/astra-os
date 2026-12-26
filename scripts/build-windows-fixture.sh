#!/bin/bash
# Build a safe, realistic Windows-like GPT disk fixture for dual-boot tests.
# Runs inside a privileged Debian trixie container (loop mounts required).
#
# Layout (10 GiB raw GPT):
#   1: 512 MiB FAT32 ESP with Windows-like EFI files and an existing fallback
#   2: 16 MiB Microsoft Reserved Partition (msftres flag)
#   3: 2560 MiB simulated Windows volume (FAT32; Windows directory tree)
#   4: 1024 MiB BitLocker-style locked volume (raw partition with BitLocker
#      signature; not a real encrypted volume)
#   remaining ~6 GiB unallocated free space for Astra
#
# The EFI files are deterministic placeholders, not real Microsoft binaries;
# the fixture validates preservation and partitioning, not Windows booting.
# Usage: build-windows-fixture.sh <output-disk.img>
set -euo pipefail
OUT="${1:-/work/build/windows/disk.img}"
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends \
  parted dosfstools e2fsprogs util-linux mtools >/dev/null

WORK="$(mktemp -d)"
LOOP=""
cleanup() {
  set +e
  if [ -n "$LOOP" ]; then losetup -d "$LOOP" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
truncate -s 10G "$OUT"
parted -s "$OUT" mklabel gpt
parted -s "$OUT" mkpart "EFI System Partition" fat32 1MiB 513MiB
parted -s "$OUT" set 1 esp on
parted -s "$OUT" mkpart "Microsoft reserved partition" 513MiB 529MiB
parted -s "$OUT" set 2 msftres on
parted -s "$OUT" mkpart "Basic data partition" ntfs 529MiB 3089MiB
parted -s "$OUT" mkpart "BitLocker" ntfs 3089MiB 4113MiB
parted -m -s "$OUT" unit MiB print > "$(dirname "$OUT")/windows-layout.txt"

LOOP="$(losetup --find --show --partscan "$OUT")"
for _ in $(seq 1 40); do
  [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && [ -b "${LOOP}p3" ] && [ -b "${LOOP}p4" ] && break
  sleep 0.5
done
[ -b "${LOOP}p4" ] || { echo "loop partitions did not appear" >&2; exit 1; }

mkfs.vfat -F 32 -n WINESP "${LOOP}p1" >/dev/null
mkfs.vfat -F 32 -n WINDOWS "${LOOP}p3" >/dev/null
# BitLocker-style locked volume marker (FVE-FS signature at offset 3).
printf '\xeb\x52\x90-FVE-FS-' | dd of="${LOOP}p4" bs=1 seek=0 conv=notrunc status=none

ESP_MNT="$WORK/esp"
WIN_MNT="$WORK/win"
mkdir -p "$ESP_MNT" "$WIN_MNT"
mount "${LOOP}p1" "$ESP_MNT"
mkdir -p "$ESP_MNT/EFI/Microsoft/Boot" "$ESP_MNT/EFI/BOOT"
printf 'MZ-WINDOWS-FIXTURE-BOOTMGFW\n' > "$ESP_MNT/EFI/Microsoft/Boot/bootmgfw.efi"
printf 'WINDOWS-FIXTURE-BCD\n' > "$ESP_MNT/EFI/Microsoft/Boot/BCD"
printf 'WINDOWS-FIXTURE-FALLBACK\n' > "$ESP_MNT/EFI/BOOT/BOOTX64.EFI"
sync
umount "$ESP_MNT"

mount "${LOOP}p3" "$WIN_MNT"
mkdir -p "$WIN_MNT/Windows/System32/config"
printf 'WINDOWS-FIXTURE-BOOTMGR\n' > "$WIN_MNT/bootmgr"
printf 'WINDOWS-FIXTURE-WINLOAD\n' > "$WIN_MNT/Windows/System32/winload.exe"
printf 'WINDOWS-FIXTURE-NTOSKRNL\n' > "$WIN_MNT/Windows/System32/ntoskrnl.exe"
printf 'WINDOWS-FIXTURE-SYSTEM-HIVE\n' > "$WIN_MNT/Windows/System32/config/SYSTEM"
sync
umount "$WIN_MNT"

losetup -d "$LOOP"
LOOP=""
echo "==> Windows-like dual-boot fixture ready: $OUT"
