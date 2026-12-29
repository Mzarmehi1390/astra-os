#!/bin/bash
# MD RAID persistence and recovery validation (amd64 UEFI):
# Installs Astra OS once, then uses two disposable disks to create a RAID1
# array, persist its configuration in /etc/mdadm/mdadm.conf, reboot with both
# members (automatic boot assembly and data verification), reboot with one
# member missing (no silent degraded assumption; either inactive with an
# explicit manual-recovery log or degraded with failed-slot reporting), and
# reboot again after restoring the missing member (array assembles and data is
# intact). Also validates mdadm.conf generation, validation and invalid config.
# Usage: tests/qemu/raid-persistence.sh [amd64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
[ "$ARCH" = "amd64" ] || die "raid-persistence.sh validates amd64 UEFI only"
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso parted python3 sha256sum qemu-img qemu-system-x86_64
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"

WORK="$(mktemp -d)"
PID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

DISK="$WORK/installed.img"
SPARE1="$WORK/raid1.img"
SPARE2="$WORK/raid2.img"
truncate -s 8G "$DISK"
truncate -s 768M "$SPARE1"
truncate -s 768M "$SPARE2"

# Install Astra OS once.
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install /dev/vda" >/dev/null
cp "$VARS_TEMPLATE" "$WORK/vars-install.fd"
UEFI_VARS_WORK="$WORK/vars-install.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "$WORK/install.serial" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Installing Astra OS once as the RAID persistence baseline"
"${QEMU[@]}" >"$WORK/install.out" 2>"$WORK/install.err" &
PID=$!
rc=0
set +e
wait_for_guest_marker "$PID" "$WORK/install.serial" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-1800}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  show_serial_tail "$WORK/install.serial" 160
  die "baseline installation failed (result $rc)"
fi
grep -aq 'Pre-write validation OK' "$WORK/install.serial" || die "baseline install lacked pre-write validation"
wait_or_kill "$PID" 120
PID=""

boot_phase() {
  local phase="$1" with_second="$2"
  local vars="$WORK/vars-${phase}.fd" serial="$WORK/${phase}.serial"
  cp "$VARS_TEMPLATE" "$vars"
  UEFI_VARS_WORK="$vars"
  build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  add_disk_args "$SPARE1" raw hd1 QEMU
  if [ "$with_second" = "1" ]; then
    add_disk_args "$SPARE2" raw hd2 QEMU
  fi
  QEMU+=(-nic "user,model=e1000")
  log "Booting installed Astra for RAID persistence phase '$phase' (second member attached=$with_second)"
  if ! env RAID_PERSIST_PHASE="$phase" LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
    BOOT_TIMEOUT="${PERSIST_BOOT_TIMEOUT:-900}" STEP_TIMEOUT="${STEP_TIMEOUT:-120}" \
    python3 "$SCRIPT_DIR/installed-login.py" "$serial" -- "${QEMU[@]}"; then
    [ -f "$serial" ] && tail -n 200 "$serial" >&2
    die "RAID persistence phase '$phase' failed"
  fi
  grep -aq "ASTRA-RAID-PERSIST-TEST: PASS phase=${phase}" "$serial" \
    || die "RAID persistence phase '$phase' did not print its PASS marker"
  log "RAID persistence phase '$phase' passed"
}

boot_phase setup 1
grep -aq 'invalid_config_rejected=1' "$WORK/setup.serial" || die "invalid mdadm.conf rejection was not verified"
boot_phase verify 1
boot_phase missing 0
grep -aqE 'behavior=(inactive-manual-recovery|degraded-reported)' "$WORK/missing.serial" \
  || die "missing-member boot did not report its documented behavior"
boot_phase recovered 1

log "raid-persistence: PASS — RAID1 configuration persisted and assembled across reboot, data verified, missing-member boot behavior reported, and restored-member boot recovered the healthy array."