#!/bin/bash
# Boot the live ISO with a QEMU user-mode Ethernet adapter and run the
# end-to-end NetworkManager check (DHCP/DNS/route, static IPv4, restore,
# NetworkManager restart recovery and no duplicate systemd-networkd).
# Usage: tests/qemu/network.sh [amd64] [bios]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
FIRMWARE="${2:-bios}"
[ "$ARCH" = "amd64" ] || die "network.sh currently validates amd64 BIOS with QEMU user-mode e1000 (arm64 tests use -nic none)"
[ "$FIRMWARE" = "bios" ] || die "network.sh uses BIOS live boot"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso qemu-system-x86_64

WORK="$(mktemp -d)"
PID=""
cleanup() { [ -n "$PID" ] && kill "$PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

TEST_ISO="$WORK/network.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "network-test" >/dev/null
SERIAL="$WORK/serial.log"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
QEMU+=(-nic "user,model=e1000")
add_cdrom_args "$TEST_ISO" QEMU
log "Booting $ARCH live ISO with QEMU user-mode e1000 for network verification"
"${QEMU[@]}" >"$WORK/qemu.out" 2>"$WORK/qemu.err" &
PID=$!
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-NETWORK-TEST: PASS' 'ASTRA-NETWORK-TEST: FAIL' "${QEMU_TIMEOUT:-420}"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "Network test failed (result $rc)"
  [ -s "$WORK/qemu.err" ] && tail -n 15 "$WORK/qemu.err" >&2
  show_serial_tail "$SERIAL" 140
  exit 1
fi
grep -a 'ASTRA-NETWORK-TEST:' "$SERIAL" | tr -d '\r\000' | sed 's/.*\(ASTRA-NETWORK-TEST:\)/\1/' | tail -n 30
wait_or_kill "$PID" 120
PID=""
log "network: PASS — NetworkManager DHCP/DNS/routing, static IPv4, DHCP restore, restart recovery and networkd-disabled verified."
