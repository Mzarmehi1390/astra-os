#!/bin/bash
# Boot a benchmark-triggered live ISO in QEMU and print real measurements
# produced by astra-bench inside the guest.
# Usage: tests/qemu/benchmark.sh <amd64|arm64> <bios|uefi>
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

TEST_ISO="$WORK/benchmark.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "benchmark" >/dev/null

SERIAL="$WORK/serial.log"
build_qemu_args "$ARCH" "$FIRMWARE" "$SERIAL" QEMU
add_cdrom_args "$TEST_ISO" QEMU
log "Booting $ARCH live ISO for benchmark via $FIRMWARE: $ISO"
"${QEMU[@]}" >"$WORK/qemu.out" 2>"$WORK/qemu.err" &
PID=$!
if [ "$ARCH" = "arm64" ]; then
  BENCH_TIMEOUT="${QEMU_TIMEOUT:-900}"
else
  BENCH_TIMEOUT="${QEMU_TIMEOUT:-300}"
fi
set +e
wait_for_guest_marker "$PID" "$SERIAL" 'ASTRA-BENCH: DONE' 'ASTRA-BENCH: FAIL' "$BENCH_TIMEOUT"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  log "Benchmark failed (result $rc)"
  if [ "$FIRMWARE" = "uefi" ] || [ "$ARCH" = "arm64" ]; then
    dump_iso_boot_config "$ISO"
  fi
  show_serial_tail "$SERIAL" 80
  [ -s "$WORK/qemu.err" ] && { echo "----- qemu stderr -----" >&2; tail -n 15 "$WORK/qemu.err" >&2; }
  exit 1
fi

RESULTS="$WORK/benchmark-results.txt"
grep -a 'ASTRA-BENCH:' "$SERIAL" | tr -d '\r\000' | sed 's/.*\(ASTRA-BENCH:\)/\1/' > "$RESULTS" || true
for key in mem_total_kib mem_used_kib idle_cpu_busy_pct idle_cpu_busy_min_pct idle_cpu_busy_max_pct idle_cpu_samples active_mem_used_kib boot_time_status boot_time_ms process_count running_services package_count tui_check_ms tui_selftest_ms terminal_spawn_ready_ms terminal_roundtrip_ms uptime_ms root_used_kib; do
  if ! grep -q "metric name=$key " "$RESULTS"; then
    log "Missing benchmark metric: $key"
    cat "$RESULTS" >&2
    exit 1
  fi
done
BOOT_STATUS="$(awk '/metric name=boot_time_status / { for (i = 1; i <= NF; i++) if ($i ~ /^value=/) { sub(/^value=/, "", $i); print $i; exit } }' "$RESULTS")"
BOOT_MS="$(awk '/metric name=boot_time_ms / { for (i = 1; i <= NF; i++) if ($i ~ /^value=/) { sub(/^value=/, "", $i); print $i; exit } }' "$RESULTS")"
case "$BOOT_STATUS" in
  complete)
    case "$BOOT_MS" in
      ''|*[!0-9]*|0)
        log "Benchmark reported boot_time_status=complete with invalid boot_time_ms='$BOOT_MS'"
        cat "$RESULTS" >&2
        exit 1
        ;;
    esac
    ;;
  incomplete|unavailable)
    if [ "$BOOT_MS" != "unavailable" ]; then
      log "Benchmark boot_time_status=$BOOT_STATUS must report boot_time_ms=unavailable (got '$BOOT_MS')"
      cat "$RESULTS" >&2
      exit 1
    fi
    ;;
  *)
    log "Invalid boot_time_status='$BOOT_STATUS'"
    cat "$RESULTS" >&2
    exit 1
    ;;
esac
log "Benchmark boot time status: $BOOT_STATUS (${BOOT_MS})"
echo "===== Astra OS benchmark results ($ARCH/$FIRMWARE) ====="
cat "$RESULTS"
echo "===== end benchmark results ====="
wait_or_kill "$PID" 120
PID=""
log "benchmark: PASS — real measurements collected from the booted $ARCH system."
