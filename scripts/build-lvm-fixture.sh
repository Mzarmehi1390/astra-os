#!/bin/bash
# Build an LVM + GPT storage fixture on the host (requires root/sudo, lvm2,
# parted, dosfstools, loop devices).
#
# Layout (8 GiB raw GPT):
#   1: 512 MiB FAT32 ESP
#   2: 3 GiB Linux LVM physical volume containing VG astravg and LV data
#   remaining ~4.5 GiB unallocated space for Astra free-space install
# Usage: scripts/build-lvm-fixture.sh <output-disk.img>
set -euo pipefail
OUT="${1:-$PWD/build/lvm/disk.img}"
SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"
for tool in parted losetup mkfs.vfat pvcreate vgcreate lvcreate vgchange; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: required tool not found: $tool (install lvm2/dosfstools/parted)" >&2; exit 1; }
done
WORK="$(mktemp -d)"
LOOP=""
VG="astravg_$$"
cleanup() {
  set +e
  if command -v vgchange >/dev/null 2>&1; then
    $SUDO vgchange --config 'activation { udev_sync = 0 udev_rules = 0 }' -an "$VG" >/dev/null 2>&1 || true
  fi
  if [ -n "$LOOP" ]; then $SUDO losetup -d "$LOOP" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
truncate -s 8G "$OUT"
parted -s "$OUT" mklabel gpt
parted -s "$OUT" mkpart ESP fat32 1MiB 513MiB
parted -s "$OUT" set 1 esp on
parted -s "$OUT" mkpart lvmdata ext4 513MiB 3585MiB
parted -s "$OUT" set 2 lvm on
parted -m -s "$OUT" unit MiB print > "$(dirname "$OUT")/lvm-layout.txt"

LOOP="$($SUDO losetup --find --show --partscan "$OUT")"
for _ in $(seq 1 40); do
  [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && break
  sleep 0.5
done
[ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] || { echo "loop partitions did not appear" >&2; exit 1; }
$SUDO mkfs.vfat -F 32 -n LVMESP "${LOOP}p1" >/dev/null
LVM_CONF='activation { udev_sync = 0 udev_rules = 0 }'
$SUDO pvcreate --yes --force --config "$LVM_CONF" "${LOOP}p2" >/dev/null
$SUDO vgcreate --config "$LVM_CONF" "$VG" "${LOOP}p2" >/dev/null
$SUDO lvcreate --yes --config "$LVM_CONF" -L 1024M -n data "$VG" >/dev/null
$SUDO vgchange --config "$LVM_CONF" -an "$VG" >/dev/null
$SUDO sync
$SUDO losetup -d "$LOOP"
LOOP=""
echo "==> LVM fixture ready: $OUT (VG $VG, LV data 1024M, PV on partition 2)"
