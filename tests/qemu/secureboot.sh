#!/bin/bash
# Secure Boot validation (amd64 and arm64 UEFI):
#   0. boot the actual live ISO under Secure Boot enforcement with fresh
#      Microsoft-keyed NVRAM variables and verify SecureBoot=1 plus selftest
#   1. install Astra to disk from the live ISO
#   2. verify the installer selected and verified the signed chain
#   3. boot the installed disk under Secure Boot firmware with fresh
#      Microsoft-keyed NVRAM variables (forcing the removable signed fallback
#      loader) and run the complete installed validation, including checking
#      the SecureBoot efivar is 1, plus reinstalling the signed Debian kernel
#      package and updating GRUB
#   4. boot again under Secure Boot enforcement (proves the updated kernel/
#      initramfs/GRUB chain still boots)
#   5. negative test: corrupt the removable fallback loader, boot under Secure
#      Boot with fresh NVRAM and verify the firmware refuses to boot it
# Usage: tests/qemu/secureboot.sh [amd64|arm64]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
case "$ARCH" in amd64|arm64) ;; *) die "usage: secureboot.sh <amd64|arm64>" ;; esac
QEMU_ARCH="$ARCH"
FIRMWARE="uefi"
ISO="$(find_iso "$ARCH")"
QEMU_BIN="qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
require_tools xorriso parted python3 sha256sum qemu-img mount umount losetup timeout "$QEMU_BIN"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"

if [ "$ARCH" = "amd64" ]; then
  EFI_FALLBACK="BOOTX64.EFI"
  DEFAULT_INSTALL_TIMEOUT=1500
  DEFAULT_BOOT_TIMEOUT=900
  DEFAULT_NEGATIVE_TIMEOUT=75
else
  EFI_FALLBACK="BOOTAA64.EFI"
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_BOOT_TIMEOUT=1200
  DEFAULT_NEGATIVE_TIMEOUT=120
fi

detect_secureboot_firmware "$ARCH" || die "Secure Boot firmware (OVMF/AAVMF secboot + Microsoft vars) not found"
SB_VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
detect_firmware "$ARCH" || die "standard UEFI firmware not found"
NORMAL_VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"

WORK="$(mktemp -d)"
PID=""
LOOP=""
MNT=""
SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  if [ -n "$MNT" ]; then $SUDO umount "$MNT" 2>/dev/null || true; fi
  if [ -n "$LOOP" ]; then $SUDO losetup -d "$LOOP" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

DISK="$WORK/target.img"
truncate -s 8G "$DISK"

# Phase 0: live ISO under Secure Boot enforcement with fresh Microsoft vars.
# AAVMF Secure Boot firmware occasionally stalls before loading GRUB under
# QEMU TCG; retry with fresh variable storage so a firmware boot stall is not
# reported as a Secure Boot failure.
TEST_ISO_LIVE="$WORK/live-sb.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO_LIVE" "secureboot-check" >/dev/null
LIVE_SB_ATTEMPTS="${LIVE_SB_ATTEMPTS:-2}"
LIVE_SB_OK=0
for attempt in $(seq 1 "$LIVE_SB_ATTEMPTS"); do
  VARS_LIVE="$WORK/vars-live-sb-${attempt}.fd"
  cp "$SB_VARS_TEMPLATE" "$VARS_LIVE"
  ASTRA_SECUREBOOT=1 UEFI_VARS_WORK="$VARS_LIVE" build_qemu_args "$ARCH" "$FIRMWARE" "$WORK/live-sb-${attempt}.serial" QEMU
  add_cdrom_args "$TEST_ISO_LIVE" QEMU
  log "Phase 0 (attempt $attempt/$LIVE_SB_ATTEMPTS): booting live ISO under Secure Boot enforcement (fresh Microsoft-keyed NVRAM)"
  "${QEMU[@]}" >"$WORK/live-sb-${attempt}.out" 2>"$WORK/live-sb-${attempt}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$WORK/live-sb-${attempt}.serial" 'ASTRA-SECUREBOOT-LIVE: PASS' 'ASTRA-SECUREBOOT-LIVE: FAIL' "${LIVE_SB_TIMEOUT:-420}"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ] && grep -aq 'ASTRA-SELFTEST: PASS' "$WORK/live-sb-${attempt}.serial"; then
    LIVE_SB_OK=1
    break
  fi
  log "Live ISO Secure Boot attempt $attempt failed (result $rc)"
  show_serial_tail "$WORK/live-sb-${attempt}.serial" 100
  [ -s "$WORK/live-sb-${attempt}.err" ] && tail -n 15 "$WORK/live-sb-${attempt}.err" >&2
  wait_or_kill "$PID" 120
  PID=""
done
if [ "$LIVE_SB_OK" -ne 1 ]; then
  die "live ISO did not boot under Secure Boot enforcement after $LIVE_SB_ATTEMPTS attempt(s)"
fi
log "Guest reported: $(grep -a 'ASTRA-SECUREBOOT-LIVE: PASS' "$WORK/live-sb-${attempt}.serial" | tail -n 1 | tr -d '\r')"
wait_or_kill "$PID" 120
PID=""
log "Live ISO booted under Secure Boot enforcement with SecureBoot=1 and passed selftest"

# Phase 1: install from the live ISO using ordinary (unsigned enforcement off) UEFI boot.
# AAVMF under QEMU TCG occasionally stalls at the firmware banner before
# loading GRUB; retry a boot timeout once with fresh NVRAM and a fresh disk,
# but never retry an installer-reported failure.
TEST_ISO="$WORK/install.iso"
bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install /dev/vda" >/dev/null
INSTALL_ATTEMPTS=1
if [ "$ARCH" = "arm64" ]; then
  INSTALL_ATTEMPTS=2
fi
INSTALL_OK=0
INSTALL_SERIAL=""
for attempt in $(seq 1 "$INSTALL_ATTEMPTS"); do
  rm -f "$DISK"
  truncate -s 8G "$DISK"
  VARS_INSTALL="$WORK/vars-install-${attempt}.fd"
  cp "$NORMAL_VARS_TEMPLATE" "$VARS_INSTALL"
  INSTALL_SERIAL="$WORK/install-${attempt}.serial"
  ASTRA_SECUREBOOT=0 UEFI_VARS_WORK="$VARS_INSTALL" build_qemu_args "$ARCH" "$FIRMWARE" "$INSTALL_SERIAL" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  add_cdrom_args "$TEST_ISO" QEMU
  log "Phase 1 (attempt $attempt/$INSTALL_ATTEMPTS): installing Astra OS (signed chain expected on target)"
  "${QEMU[@]}" >"$WORK/install-${attempt}.out" 2>"$WORK/install-${attempt}.err" &
  PID=$!
  set +e
  wait_for_guest_marker "$PID" "$INSTALL_SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-$DEFAULT_INSTALL_TIMEOUT}"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ] && grep -aq 'ASTRA-INSTALL-TEST: PASS' "$INSTALL_SERIAL"; then
    INSTALL_OK=1
    break
  fi
  log "Secure Boot phase 1 installation attempt $attempt failed (result $rc)"
  show_serial_tail "$INSTALL_SERIAL" 120
  [ -s "$WORK/install-${attempt}.err" ] && tail -n 15 "$WORK/install-${attempt}.err" >&2
  wait_or_kill "$PID" 120
  PID=""
  if [ "$rc" -ne 3 ]; then
    break
  fi
done
if [ "$INSTALL_OK" -ne 1 ]; then
  exit 1
fi
grep -aq 'Secure Boot chain verified' "$INSTALL_SERIAL" \
  || die "installer did not verify the signed shim/GRUB chain (signed packages missing?)"
log "Installer reported the signed Secure Boot chain verified"
wait_or_kill "$PID" 120
PID=""

# Helper: run installed-login.py under Secure Boot firmware with fresh MS vars.
run_sb_installed() {
  local tag="$1"; shift
  local vars="$WORK/vars-${tag}.fd"
  cp "$SB_VARS_TEMPLATE" "$vars"
  ASTRA_SECUREBOOT=1 UEFI_VARS_WORK="$vars" build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  local -a env_args=("EXPECT_SECURE_BOOT=1")
  if [ "$ARCH" = "amd64" ]; then
    QEMU+=(-nic "user,model=e1000")
    env_args+=("EXPECT_NETWORK=1")
  fi
  log "Booting installed system under Secure Boot firmware ($tag, fresh Microsoft vars)"
  env "${env_args[@]}" \
    LOGIN_HOSTNAME=astra-test LOGIN_USER=astra LOGIN_PASSWORD=astra-test \
    BOOT_TIMEOUT="${SB_BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}" STEP_TIMEOUT="${STEP_TIMEOUT:-120}" \
    "$@" python3 "$SCRIPT_DIR/installed-login.py" "$WORK/${tag}.serial" -- "${QEMU[@]}"
}

# Phase 2: full installed validation under Secure Boot + signed kernel update.
run_sb_installed "installed" KERNEL_REINSTALL=1
log "Installed system passed full validation under Secure Boot and updated the signed kernel package"

# Phase 3: boot again after the kernel/GRUB update under Secure Boot.
# Interactive first-boot in phase 2 renamed the host to astra-box.
run_sb_installed "post-update" LOGIN_HOSTNAME=astra-box BOOT_CHECK_ONLY=1
log "Post-kernel-update boot under Secure Boot passed"

# Phase 4: negative test with a corrupted fallback loader and fresh NVRAM.
LOOP="$($SUDO losetup --find --show --partscan "$DISK")"
for _ in $(seq 1 40); do [ -b "${LOOP}p1" ] && break; sleep 0.5; done
[ -b "${LOOP}p1" ] || die "ESP partition did not appear for negative Secure Boot test"
MNT="$(mktemp -d "$WORK/esp.XXXXXX")"
$SUDO mount "${LOOP}p1" "$MNT" || die "cannot mount ESP for negative test"
if [ -f "$MNT/EFI/BOOT/$EFI_FALLBACK" ]; then
  printf 'not a valid signed EFI application\n' | $SUDO tee "$MNT/EFI/BOOT/$EFI_FALLBACK" >/dev/null
else
  die "installed ESP has no EFI/BOOT/$EFI_FALLBACK fallback loader"
fi
sync
$SUDO umount "$MNT"
MNT=""
$SUDO losetup -d "$LOOP"
LOOP=""
cp "$SB_VARS_TEMPLATE" "$WORK/vars-negative.fd"
ASTRA_SECUREBOOT=1 UEFI_VARS_WORK="$WORK/vars-negative.fd" build_qemu_args "$ARCH" "$FIRMWARE" "$WORK/negative.serial" QEMU
add_disk_args "$DISK" raw hd0 QEMU
set +e
timeout "$DEFAULT_NEGATIVE_TIMEOUT" "${QEMU[@]}" >"$WORK/negative.out" 2>"$WORK/negative.err"
set -e
if grep -aqE 'astra(-box|-test)? login:' "$WORK/negative.serial"; then
  die "negative Secure Boot test unexpectedly booted with a corrupted fallback loader"
fi
log "Negative Secure Boot check passed (corrupted fallback loader did not boot to login)"
log "secureboot: PASS ($ARCH) — live ISO booted under Secure Boot enforcement with SecureBoot=1 and passed selftest; signed shim/GRUB chain installed; installed system booted and fully validated under Secure Boot enforcement; signed kernel package reinstall and subsequent boot passed; negative test rejected corrupted fallback."
