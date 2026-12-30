#!/bin/bash
# Encrypted backup and off-disk recovery test (amd64/arm64 UEFI):
#   - installs Astra OS once on /dev/vda
#   - boots the installed system with a separate blank backup disk at /dev/vdb
#     and an unrelated raw marker disk at /dev/vdc
#   - runs installed-login.py BACKUP_MEDIA_TESTS=1: formats/mounts the backup
#     medium, verifies unencrypted and AES-256/PBKDF2 encrypted config and
#     network backups, manifest identity (foreign-system rejection and
#     --allow-foreign), wrong passphrase/missing passphrase failures, 0600
#     permissions, secret hygiene in output/archives, destination validation
#     (permissions, free space, read-only mount, filesystem) and verifies the
#     unrelated /dev/vdc marker bytes are unchanged.
# Usage: tests/qemu/backup-media.sh [amd64|arm64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
case "$ARCH" in amd64|arm64) ;; *) die "usage: backup-media.sh [amd64|arm64]" ;; esac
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
else
  DEFAULT_INSTALL_TIMEOUT=1800
  DEFAULT_BOOT_TIMEOUT=600
  DEFAULT_STEP_TIMEOUT=120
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
BACKUP_DISK="$WORK/backup.img"
UNRELATED_DISK="$WORK/unrelated.img"
truncate -s 8G "$DISK"
truncate -s 2G "$BACKUP_DISK"
truncate -s 512M "$UNRELATED_DISK"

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
  log "Installing Astra OS once as the backup-media test baseline ($ARCH attempt $attempt/$INSTALL_ATTEMPTS)"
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

cp "$VARS_TEMPLATE" "$WORK/vars-backup.fd"
UEFI_VARS_WORK="$WORK/vars-backup.fd"
build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
add_disk_args "$DISK" raw hd0 QEMU
add_disk_args "$BACKUP_DISK" raw hd1 QEMU
add_disk_args "$UNRELATED_DISK" raw hd2 QEMU
if [ "$ARCH" = "amd64" ]; then
  QEMU+=(-nic "user,model=e1000")
fi
log "Booting installed Astra with /dev/vdb backup media and /dev/vdc unrelated marker disk"
if ! env BACKUP_MEDIA_TESTS=1 LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
  BOOT_TIMEOUT="${BACKUP_BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}" \
  STEP_TIMEOUT="${STEP_TIMEOUT:-$DEFAULT_STEP_TIMEOUT}" \
  python3 "$SCRIPT_DIR/installed-login.py" "$WORK/backup.serial" -- "${QEMU[@]}"; then
  log "Backup media tests failed"
  [ -f "$WORK/backup.serial" ] && tail -n 240 "$WORK/backup.serial" >&2
  exit 1
fi
grep -aq 'ASTRA-BACKUP-MEDIA: PASS' "$WORK/backup.serial" || die "guest did not report ASTRA-BACKUP-MEDIA: PASS"
log "backup-media: PASS — encrypted/unencrypted backups, manifest identity, destination validation and off-disk restore verified on disposable media."
