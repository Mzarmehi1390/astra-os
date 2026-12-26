#!/bin/bash
# Full portable USB installation validation:
#   1. install Astra OS onto a USB-mass-storage image from the live ISO,
#      with an unrelated internal host disk attached; verify host unchanged
#   2. boot the installed USB disk with FRESH UEFI NVRAM (no Astra boot entry,
#      forcing the removable fallback loader), with the host disk attached;
#      stage a local package, user, group, config file and user token
#   3. boot the USB disk again with fresh NVRAM and a DIFFERENT internal-disk
#      layout; verify every staged item persisted and host disks stayed intact
# Usage: tests/qemu/portable.sh <amd64|arm64>
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
case "$ARCH" in amd64|arm64) ;; *) die "usage: portable.sh <amd64|arm64>" ;; esac
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso parted mkfs.ext4 qemu-img python3 sha256sum \
  "qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"

WORK="$(mktemp -d)"
PID=""
LOOP=""
SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$LOOP" ] && $SUDO losetup -d "$LOOP" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
UEFI_VARS_TEMPLATE_SAVED="$UEFI_VARS_TEMPLATE"

make_host_disk() {
  local img="$1" layout="$2" label="$3" loop i
  truncate -s 3G "$img"
  parted -s "$img" mklabel gpt
  if [ "$layout" = "single" ]; then
    parted -s "$img" mkpart hostdata ext4 1MiB 100%
  else
    parted -s "$img" mkpart hostdata1 ext4 1MiB 1025MiB
    parted -s "$img" mkpart hostdata2 ext4 1025MiB 100%
  fi
  loop="$($SUDO losetup --find --show --partscan "$img")"
  LOOP="$loop"
  if [ "$layout" = "single" ]; then
    for i in $(seq 1 30); do [ -b "${loop}p1" ] && break; sleep 0.5; done
    [ -b "${loop}p1" ] || die "loop partition ${loop}p1 did not appear"
    $SUDO mkfs.ext4 -F -q -L "$label" "${loop}p1" >/dev/null
  else
    for i in $(seq 1 30); do [ -b "${loop}p1" ] && [ -b "${loop}p2" ] && break; sleep 0.5; done
    [ -b "${loop}p1" ] && [ -b "${loop}p2" ] || die "loop partitions for ${loop} did not appear"
    $SUDO mkfs.ext4 -F -q -L "${label}1" "${loop}p1" >/dev/null
    $SUDO mkfs.ext4 -F -q -L "${label}2" "${loop}p2" >/dev/null
  fi
  $SUDO losetup -d "$loop"
  LOOP=""
}

file_hash() { sha256sum "$1" | awk '{print $1}'; }

USB="$WORK/astra-usb.img"
truncate -s 8G "$USB"
HOST_A="$WORK/host-a.img"
HOST_B="$WORK/host-b.img"
make_host_disk "$HOST_A" single HOSTDATA
make_host_disk "$HOST_B" dual HOSTDATA
HOST_A_HASH="$(file_hash "$HOST_A")"
cp --sparse=always "$HOST_A" "$WORK/host-a.before"
log "Prepared USB target (8G) and two internal host disk layouts (hashes recorded)"

# Phase 1: live ISO boots with USB target + host disk A, installs to USB via
# the installer's usb transport path.
TEST_ISO="$WORK/usb-install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "usb-install" >/dev/null
SERIAL="$WORK/install.serial"
UEFI_VARS_WORK="$WORK/vars-install.fd"
cp "$UEFI_VARS_TEMPLATE_SAVED" "$UEFI_VARS_WORK"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_disk_args "$HOST_A" raw host0 QEMU
add_usb_disk_args "$USB" raw usb0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Phase 1: booting live ISO to install onto USB storage (host disk attached)"
"${QEMU[@]}" >"$WORK/install.out" 2>"$WORK/install.err" &
PID=$!
if [ "$ARCH" = "arm64" ]; then INSTALL_TIMEOUT=2700; else INSTALL_TIMEOUT=1800; fi
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-USB-INSTALL-TEST: PASS' 'ASTRA-USB-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "Portable USB installation failed (result $rc)"
  [ -s "$WORK/install.err" ] && tail -n 15 "$WORK/install.err" >&2
  show_serial_tail "$SERIAL" 160
  exit 1
fi
log "Guest reported: $(grep -a 'ASTRA-USB-INSTALL-TEST: PASS' "$SERIAL" | tail -n 1 | tr -d '\r')"
wait_or_kill "$PID" 120
PID=""
verify_host_unchanged() {
  local host="$1" before_snapshot="$2" expected="$3" stage="$4"
  if [ "$(file_hash "$host")" = "$expected" ]; then
    return 0
  fi
  log "Host disk $(basename "$host") changed during '$stage'; diagnosing differences"
  cmp -l "$before_snapshot" "$host" 2>/dev/null | head -n 12 >&2 || true
  die "host disk $(basename "$host") was modified during $stage"
}
verify_host_unchanged "$HOST_A" "$WORK/host-a.before" "$HOST_A_HASH" "installation"
log "Installation did not modify the internal host disk (sha256 unchanged)"

# Host-side sanity check of the USB partition layout (ESP + ext4 root).
PARTED_OUT="$(parted -m -s "$USB" print)"
printf '%s\n' "$PARTED_OUT" | awk -F: '$1 ~ /^[0-9]+$/ { gsub(/;$/, "", $7); if ($5 == "fat32" && $7 ~ /esp/) esp = 1; if ($5 == "ext4") root = 1 } END { exit !(esp && root) }' \
  || die "USB target is missing an EFI System Partition or ext4 root"
log "USB image contains GPT ESP (fat32, esp flag) and ext4 root partition"

# Phase 2/3: boot the installed USB disk with fresh NVRAM every time (so the
# removable fallback loader is exercised), no CD, host disk attached.
run_installed_round() {
  local tag="$1" host="$2" mode="$3" vars="$WORK/vars-${1}.fd" before after snapshot
  cp "$UEFI_VARS_TEMPLATE_SAVED" "$vars"
  UEFI_VARS_WORK="$vars"
  build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
  add_disk_args "$host" raw host0 QEMU
  add_usb_disk_args "$USB" raw usb0 QEMU
  before="$(file_hash "$host")"
  snapshot="$WORK/$(basename "$host").before-${tag}"
  cp --sparse=always "$host" "$snapshot"
  log "Booting installed portable USB ($tag) with fresh UEFI NVRAM and host disk $(basename "$host")"
  if [ "$mode" = "setup" ]; then
    if ! PORTABLE_SETUP=1 PORTABLE_TOKEN="$PORTABLE_TOKEN" \
      LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
      BOOT_TIMEOUT=900 STEP_TIMEOUT=120 \
      python3 "$SCRIPT_DIR/installed-login.py" "$WORK/${tag}.serial" -- "${QEMU[@]}"; then
      log "Portable stage '$tag' failed"
      [ -f "$WORK/${tag}.serial" ] && tail -n 160 "$WORK/${tag}.serial" >&2
      exit 1
    fi
  else
    if ! PORTABLE_VERIFY=1 PORTABLE_TOKEN="$PORTABLE_TOKEN" \
      LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
      BOOT_TIMEOUT=900 STEP_TIMEOUT=120 \
      python3 "$SCRIPT_DIR/installed-login.py" "$WORK/${tag}.serial" -- "${QEMU[@]}"; then
      log "Portable stage '$tag' failed"
      [ -f "$WORK/${tag}.serial" ] && tail -n 160 "$WORK/${tag}.serial" >&2
      exit 1
    fi
  fi
  after="$(file_hash "$host")"
  verify_host_unchanged "$host" "$snapshot" "$before" "portable boot '$tag'"
  log "Portable stage '$tag': host disk unchanged (sha256 verified)"
}

PORTABLE_TOKEN="portable-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
run_installed_round "setup" "$HOST_A" setup
# Simulate moving the USB disk to a machine with a different internal-disk
# layout: host B has two ext4 partitions and fresh NVRAM without Astra entries.
run_installed_round "verify" "$HOST_B" verify

log "portable-usb: PASS — installed USB boots via fallback loader with fresh NVRAM on two different host layouts, staged package/user/config/token persisted across reboot, and internal host disks were never modified."
