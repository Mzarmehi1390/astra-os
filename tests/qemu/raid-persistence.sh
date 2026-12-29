#!/bin/bash
# MD RAID persistence and recovery validation (amd64 and arm64 UEFI):
# Installs Astra OS once, then uses two disposable disks to create a RAID1
# array, persist its configuration in /etc/mdadm/mdadm.conf, validate config
# backup/corruption recovery and incomplete member-list guards, reboot with
# both members (automatic boot assembly, data verification, member failure,
# degraded diagnostics, re-add, rebuild and data integrity), reboot with one
# member missing (no silent degraded assumption; either inactive with an
# explicit manual-recovery log or degraded with failed-slot reporting, plus
# explicit degraded assembly/data verification), and reboot again after
# restoring the missing member (array assembles cleanly and data is intact).
# Usage: tests/qemu/raid-persistence.sh [amd64|arm64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
case "$ARCH" in amd64|arm64) ;; *) die "usage: raid-persistence.sh [amd64|arm64]" ;; esac
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
QEMU_BIN="qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
require_tools xorriso parted python3 sha256sum qemu-img "$QEMU_BIN"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
if [ "$ARCH" = "arm64" ]; then
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_BOOT_TIMEOUT=1200
else
  DEFAULT_INSTALL_TIMEOUT=1800
  DEFAULT_BOOT_TIMEOUT=900
fi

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
  log "Installing Astra OS once as the RAID persistence baseline ($ARCH attempt $attempt/$INSTALL_ATTEMPTS)"
  "${QEMU[@]}" >"$WORK/install-${attempt}.out" 2>"$WORK/install-${attempt}.err" &
  PID=$!
  rc=0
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
grep -aq 'Pre-write validation OK' "$INSTALL_SERIAL" || die "baseline install lacked pre-write validation"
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
  if [ "$ARCH" = "amd64" ]; then
    QEMU+=(-nic "user,model=e1000")
  fi
  log "Booting installed Astra for RAID persistence phase '$phase' (second member attached=$with_second)"
  if [ "$ARCH" = "arm64" ]; then
    qemu_step_timeout="${STEP_TIMEOUT:-240}"
  else
    qemu_step_timeout="${STEP_TIMEOUT:-120}"
  fi
  if ! env RAID_PERSIST_PHASE="$phase" LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
    BOOT_TIMEOUT="${PERSIST_BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}" STEP_TIMEOUT="$qemu_step_timeout" \
    python3 "$SCRIPT_DIR/installed-login.py" "$serial" -- "${QEMU[@]}"; then
    [ -f "$serial" ] && tail -n 220 "$serial" >&2
    die "RAID persistence phase '$phase' failed"
  fi
  grep -aq "ASTRA-RAID-PERSIST-TEST: PASS phase=${phase}" "$serial" \
    || die "RAID persistence phase '$phase' did not print its PASS marker"
  log "RAID persistence phase '$phase' passed"
}

boot_phase setup 1
grep -aq 'invalid_config_rejected=1' "$WORK/setup.serial" || die "invalid mdadm.conf rejection was not verified"
grep -aq 'config_corruption_recovered=1' "$WORK/setup.serial" || die "mdadm.conf corruption backup recovery was not verified"
grep -aq 'incomplete_members_rejected=1' "$WORK/setup.serial" || die "incomplete RAID member list guard was not verified"
boot_phase verify 1
grep -aq 'ASTRA-RAID-PERSIST-TEST: REBUILD degraded=reported recovered=1 .*degraded_data=verified .*data=verified' "$WORK/verify.serial" \
  || die "member failure, degraded diagnostics, degraded-mode data, rebuild and data integrity were not verified"
boot_phase missing 0
grep -aqE 'behavior=(inactive-manual-recovery|degraded-reported)' "$WORK/missing.serial" \
  || die "missing-member boot did not report its documented behavior"
boot_phase recovered 1

log "raid-persistence: PASS — RAID1 configuration persisted and assembled across reboot, config corruption recovered, member rebuild and degraded data verified, missing-member behavior reported, and restored-member boot recovered the healthy array."
