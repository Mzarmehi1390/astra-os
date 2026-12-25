#!/bin/bash
# Verify Debian Live persistence across two QEMU boots.
# Usage: tests/qemu/persistence.sh <amd64> <bios|uefi>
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
require_tools xorriso mkfs.ext4 debugfs "qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"

WORK="$(mktemp -d)"
PID=""
cleanup() { [ -n "$PID" ] && kill "$PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

if [ "$FIRMWARE" = "uefi" ]; then
  UEFI_VARS_WORK="$WORK/uefi_vars.fd"
  detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
  cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS_WORK"
fi

# A persistence volume: ext4 filesystem labelled "persistence" with
# persistence.conf containing "/ union" (full overlay persistence).
PERSIST="$WORK/persistence.img"
truncate -s 768M "$PERSIST"
mkfs.ext4 -F -q -L persistence "$PERSIST"
printf '/ union\n' > "$WORK/persistence.conf"
debugfs -w -R "write $WORK/persistence.conf persistence.conf" "$PERSIST" >/dev/null 2>&1
debugfs -R "stat persistence.conf" "$PERSIST" >/dev/null 2>&1 || die "could not write persistence.conf into image"

boot_round() {
  local trigger="$1" marker="$2" fail_re="$3" tag="$4" serial="$WORK/${4}.serial"
  local test_iso="$WORK/${tag}.iso"
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$test_iso" "$trigger" >/dev/null
  build_qemu_args "$ARCH" "$FIRMWARE" "$serial" QEMU
  add_disk_args "$PERSIST" raw pdisk QEMU
  add_cdrom_args "$test_iso" QEMU
  log "Persistence round '$tag': trigger '$trigger'"
  "${QEMU[@]}" >"$WORK/${tag}.out" 2>"$WORK/${tag}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$serial" "$marker" "$fail_re" "${QEMU_TIMEOUT:-720}"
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

boot_round "persistence-write" 'ASTRA-PERSISTENCE-TEST: WRITE-PASS' 'ASTRA-PERSISTENCE-TEST: WRITE-FAIL' write
TOKEN_WRITE="$(grep -aoE 'WRITE-PASS token=[A-Za-z0-9-]+' "$WORK/write.serial" | tail -n 1 | sed 's/^WRITE-PASS token=//')"
[ -n "$TOKEN_WRITE" ] || die "could not parse persistence token from first boot"
log "Persistence marker written on first boot: $TOKEN_WRITE"

boot_round "persistence-check" 'ASTRA-PERSISTENCE-TEST: PASS' 'ASTRA-PERSISTENCE-TEST: FAIL' check
TOKEN_CHECK="$(grep -aoE 'PASS token=[A-Za-z0-9-]+' "$WORK/check.serial" | tail -n 1 | sed 's/^PASS token=//')"
[ "$TOKEN_WRITE" = "$TOKEN_CHECK" ] || die "persistence tokens differ: write='$TOKEN_WRITE' check='$TOKEN_CHECK'"
log "persistence: PASS — filesystem changes survived a full power cycle ($TOKEN_CHECK)."
