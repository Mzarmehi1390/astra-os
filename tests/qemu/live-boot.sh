#!/bin/bash
# Boot a test-triggered live ISO in QEMU and require ASTRA-SELFTEST: PASS.
# Usage: tests/qemu/live-boot.sh <amd64|arm64> <bios|uefi>
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:?usage: live-boot.sh <amd64|arm64> <bios|uefi>}"
FIRMWARE="${2:-bios}"
[ "$ARCH" = "arm64" ] && [ "$FIRMWARE" != "uefi" ] && die "arm64 supports UEFI boot only"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso "qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"

WORK="$(mktemp -d)"
cleanup() { [ -n "${PID:-}" ] && kill "$PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

TEST_ISO="$WORK/selftest.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "selftest" >/dev/null

if [ "$FIRMWARE" = "uefi" ]; then
  UEFI_VARS_WORK="$WORK/uefi_vars.fd"
  detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
  cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS_WORK"
fi
SERIAL="$WORK/serial.log"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_cdrom_args "$TEST_ISO" QEMU

log "Booting $ARCH live ISO via $FIRMWARE: $ISO"
"${QEMU[@]}" >"$WORK/qemu.out" 2>"$WORK/qemu.err" &
PID=$!
# Under TCG, amd64 UEFI boots in about a minute; arm64 emulation is slower and
# needs more headroom. A UEFI boot that has produced no console output within
# its timeout needs diagnostics.
if [ "$FIRMWARE" = "uefi" ]; then
  if [ "$ARCH" = "arm64" ]; then
    LIVE_TIMEOUT="${QEMU_TIMEOUT:-900}"
  else
    LIVE_TIMEOUT="${QEMU_TIMEOUT:-180}"
  fi
else
  LIVE_TIMEOUT="${QEMU_TIMEOUT:-360}"
fi
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-SELFTEST: PASS' 'ASTRA-SELFTEST: FAIL|ASTRA-LIVEBOOT: FAIL' "$LIVE_TIMEOUT"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "Live boot selftest failed (result $rc)"
  # Put the ISO dump first so the serial log and QEMU error remain at the end
  # of the CI log where they are visible.
  if [ "$FIRMWARE" = "uefi" ] || [ "$ARCH" = "arm64" ]; then
    dump_iso_boot_config "$ISO"
  fi
  show_serial_tail "$SERIAL" 30
  [ -s "$WORK/qemu.err" ] && { echo "----- qemu stderr -----" >&2; tail -n 15 "$WORK/qemu.err" >&2; }
  exit 1
fi
log "Guest reported: $(grep -a 'ASTRA-SELFTEST: PASS' "$SERIAL" | tail -n 1 | tr -d '\r')"
grep -aq 'ASTRA-HWINFO-CHECK: PASS' "$SERIAL" || die "live hardware diagnostics machine report check did not pass"
wait_or_kill "$PID" 120
PID=""
log "liveness: $ARCH/$FIRMWARE booted the real ISO, passed the in-guest selftest and powered off cleanly."
