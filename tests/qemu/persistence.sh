#!/bin/bash
# Verify Astra OS live persistence across a full QEMU power cycle:
#   1. create the persistence volume inside the live system with astra-persistence
#   2. write a random marker on the first live boot
#   3. power off, boot again and verify the marker plus persistence configuration
# Usage: tests/qemu/persistence.sh <amd64|arm64> <bios|uefi>
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
FIRMWARE="${2:-bios}"
[ "$ARCH" = "arm64" ] && [ "$FIRMWARE" != "uefi" ] && die "arm64 supports UEFI boot only"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso "qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"

WORK="$(mktemp -d)"
PID=""
cleanup() { [ -n "$PID" ] && kill "$PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

if [ "$FIRMWARE" = "uefi" ]; then
  UEFI_VARS_WORK="$WORK/uefi_vars.fd"
  detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
  cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS_WORK"
fi

# A blank disk: the live system formats it through astra-persistence create.
PERSIST="$WORK/persistence.img"
truncate -s 768M "$PERSIST"

boot_round() {
  local trigger="$1" marker="$2" fail_re="$3" tag="$4" timeout="${5:-${QEMU_TIMEOUT:-720}}"
  local serial="$WORK/${tag}.serial"
  local test_iso="$WORK/${tag}.iso"
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$test_iso" "$trigger" >/dev/null
  build_qemu_args "$ARCH" "$FIRMWARE" "$serial" QEMU
  add_disk_args "$PERSIST" raw pdisk QEMU
  add_cdrom_args "$test_iso" QEMU
  log "Persistence round '$tag': trigger '$trigger'"
  "${QEMU[@]}" >"$WORK/${tag}.out" 2>"$WORK/${tag}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$serial" "$marker" "$fail_re" "$timeout"
  local rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    log "Persistence round '$tag' failed (result $rc)"
    [ -s "$WORK/${tag}.err" ] && tail -n 15 "$WORK/${tag}.err" >&2
    show_serial_tail "$serial" 120
    exit 1
  fi
  wait_or_kill "$PID" 120
  PID=""
}

boot_round "persistence-create /dev/vdb" 'ASTRA-PERSISTENCE-SETUP: PASS' 'ASTRA-PERSISTENCE-SETUP: FAIL' setup
log "Persistence volume created by astra-persistence inside the live system"

boot_round "persistence-write" 'ASTRA-PERSISTENCE-TEST: WRITE-PASS' 'ASTRA-PERSISTENCE-TEST: WRITE-FAIL' write
TOKEN_WRITE="$(grep -aoE 'WRITE-PASS token=[A-Za-z0-9-]+' "$WORK/write.serial" | tail -n 1 | sed 's/^WRITE-PASS token=//')"
[ -n "$TOKEN_WRITE" ] || die "could not parse persistence token from first boot"
log "Persistence marker written on first boot: $TOKEN_WRITE"

boot_round "persistence-check" 'ASTRA-PERSISTENCE-TEST: PASS' 'ASTRA-PERSISTENCE-TEST: FAIL' check
grep -aq 'ASTRA-PERSISTENCE: VERIFY PASS' "$WORK/check.serial" || die "astra-persistence verify did not report PASS"
TOKEN_CHECK="$(grep -aoE 'PASS token=[A-Za-z0-9-]+' "$WORK/check.serial" | tail -n 1 | sed 's/^PASS token=//')"
[ "$TOKEN_WRITE" = "$TOKEN_CHECK" ] || die "persistence tokens differ: write='$TOKEN_WRITE' check='$TOKEN_CHECK'"
log "persistence: PASS — astra-persistence created the volume, verify passed, and filesystem changes survived a full power cycle ($TOKEN_CHECK)."
