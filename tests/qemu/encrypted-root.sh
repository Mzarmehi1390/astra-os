#!/bin/bash
# Encrypted/LVM root installation and boot validation (amd64 and arm64 UEFI):
#   - installs Astra OS unattended with storage layout 'lvm', 'luks' or
#     'luks-lvm' (separate unencrypted /boot + ESP; LVM -> root, LUKS2 root, or
#     LUKS2 -> LVM -> root)
#   - verifies the on-disk partition layout before booting
#   - boots the installed system (unlocking the LUKS2 container through the
#     initramfs prompt over serial for encrypted layouts), logs in, and verifies
#     the root mapper, crypttab, LUKS/LVM diagnostics and system health
#   - with ASTRA_SECUREBOOT=1 boots the installed encrypted system under the
#     Secure Boot firmware fixture and verifies the signed chain is active
# Usage: [ASTRA_SECUREBOOT=1] tests/qemu/encrypted-root.sh [amd64|arm64] [layout...]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
shift || true
case "$ARCH" in amd64|arm64) ;; *) die "usage: encrypted-root.sh [amd64|arm64] [layout...]" ;; esac
LAYOUTS=("$@")
[ "${#LAYOUTS[@]}" -gt 0 ] || LAYOUTS=(lvm luks luks-lvm)
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
QEMU_BIN="qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
require_tools xorriso parted python3 sha256sum qemu-img "$QEMU_BIN"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
SECUREBOOT="${ASTRA_SECUREBOOT:-0}"
SB_VARS_TEMPLATE=""
if [ "$SECUREBOOT" = "1" ]; then
  detect_secureboot_firmware "$ARCH" || die "Secure Boot firmware (OVMF/AAVMF secboot + Microsoft vars) not found for $ARCH"
  SB_VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
  detect_firmware "$ARCH" || die "standard UEFI firmware not found for $ARCH"
  VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
fi
if [ "$ARCH" = "arm64" ]; then
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_BOOT_TIMEOUT=1200
else
  DEFAULT_INSTALL_TIMEOUT=1800
  DEFAULT_BOOT_TIMEOUT=900
fi

WORK_BASE="$(mktemp -d)"
PID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  rm -rf "$WORK_BASE"
}
trap cleanup EXIT

for layout in "${LAYOUTS[@]}"; do
  is_luks=1
  case "$layout" in
    lvm) expect_root="/dev/mapper/astra-root"; expect_lvm="1"; is_luks=0 ;;
    luks) expect_root="/dev/mapper/cryptroot"; expect_lvm="0" ;;
    luks-lvm) expect_root="/dev/mapper/astra-root"; expect_lvm="1" ;;
    *) die "unsupported storage layout '$layout' (expected lvm, luks or luks-lvm)" ;;
  esac
  WORK="$WORK_BASE/$layout"
  mkdir -p "$WORK"
  DISK="$WORK/disk.img"
  TEST_ISO="$WORK/install-$layout.iso"
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$TEST_ISO" "install-$layout /dev/vda" >/dev/null
  install_attempts=1
  if [ "$ARCH" = "arm64" ]; then install_attempts=2; fi
  install_ok=0
  for attempt in $(seq 1 "$install_attempts"); do
    rm -f "$DISK"
    truncate -s 9G "$DISK"
    cp "$VARS_TEMPLATE" "$WORK/vars-install-${attempt}.fd"
    UEFI_VARS_WORK="$WORK/vars-install-${attempt}.fd"
    INSTALL_SERIAL="$WORK/install-${attempt}.serial"
    ASTRA_SECUREBOOT=0 build_qemu_args "$ARCH" "$FIRMWARE" "$INSTALL_SERIAL" QEMU
    add_disk_args "$DISK" raw hd0 QEMU
    add_cdrom_args "$TEST_ISO" QEMU
    log "[$layout] Booting live ISO for unattended $layout-root installation ($ARCH attempt $attempt/$install_attempts)"
    "${QEMU[@]}" >"$WORK/install-${attempt}.out" 2>"$WORK/install-${attempt}.err" &
    PID=$!
    set +e
    wait_for_guest_marker "$PID" "$INSTALL_SERIAL" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-$DEFAULT_INSTALL_TIMEOUT}"
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
      install_ok=1
      break
    fi
    log "[$layout] storage-layout installation failed (result $rc)"
    show_serial_tail "$INSTALL_SERIAL" 180
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
    PID=""
    if [ "$rc" -ne 3 ]; then break; fi
    if grep -aqE 'astra-autotest|Astra OS Installer|ASTRA-INSTALL-TEST|Linux version' "$INSTALL_SERIAL"; then break; fi
    if [ "$attempt" -lt "$install_attempts" ]; then
      log "[$layout] retrying after arm64 firmware boot stall with fresh disk and NVRAM"
    fi
  done
  if [ "$install_ok" -ne 1 ]; then exit 1; fi
  grep -aq "layout=$layout" "$INSTALL_SERIAL" || die "[$layout] installer did not report layout=$layout"
  grep -aq 'VERIFY OK:' "$INSTALL_SERIAL" || die "[$layout] installer did not reach its post-install verification"
  grep -aq 'Pre-write validation OK' "$INSTALL_SERIAL" || die "[$layout] installer did not perform pre-write disk validation"
  log "[$layout] Guest reported: $(grep -a 'ASTRA-INSTALL-TEST: PASS' "$INSTALL_SERIAL" | tail -n 1 | tr -d '\r')"
  wait_or_kill "$PID" 120
  PID=""
  INSTALL_VARS="$WORK/vars-install-${attempt}.fd"

  # Host-side layout verification before boot: ESP (512 MiB), /boot (1024 MiB,
  # unencrypted ext4), and the remaining space for the root container/LVM PV.
  parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/partitions.txt"
  part_count="$(wc -l < "$WORK/partitions.txt" | tr -d ' ')"
  [ "$part_count" -eq 3 ] || die "[$layout] expected 3 partitions (ESP, /boot, root container), found $part_count"
  awk -F: '$1 == 1 {
    fs=$5; gsub(/;/, "", fs)
    if (fs != "fat32") exit 1
    e=$3; gsub(/[^0-9.]/, "", e); if (e + 0 < 500 || e + 0 > 520) exit 1
  }' "$WORK/partitions.txt" || die "[$layout] ESP partition geometry/type is unexpected"
  awk -F: '$1 == 2 {
    fs=$5; gsub(/;/, "", fs)
    if (fs != "ext4") exit 1
    s=$2; e=$3; gsub(/[^0-9.]/, "", s); gsub(/[^0-9.]/, "", e)
    if (s + 0 < 500 || s + 0 > 520) exit 1
    if (e + 0 < 1525 || e + 0 > 1550) exit 1
  }' "$WORK/partitions.txt" || die "[$layout] /boot partition geometry/type is unexpected"
  awk -F: '$1 == 3 {
    s=$2; gsub(/[^0-9.]/, "", s)
    if (s + 0 < 1525 || s + 0 > 1550) exit 1
  }' "$WORK/partitions.txt" || die "[$layout] root container partition does not start after /boot"
  log "[$layout] Host layout verified: p1 ESP fat32 (512 MiB), p2 ext4 /boot (1024 MiB), p3 root container"

  # Boot the installed system using NVRAM state written by the installer.
  # For Secure Boot validation, use fresh Microsoft-keyed NVRAM and the
  # Secure Boot firmware fixture so the signed fallback loader is exercised.
  boot_env=(
    "LOGIN_HOSTNAME=astra-test"
    "LOGIN_USER=astra"
    "LOGIN_PASSWORD=astra-test"
    "BOOT_TIMEOUT=${BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}"
    "STEP_TIMEOUT=${STEP_TIMEOUT:-120}"
    "ENCRYPTED_ROOT_CHECKS=1"
    "ENCRYPTED_ROOT_EXPECT=$expect_root"
    "ENCRYPTED_ROOT_LVM=$expect_lvm"
    "ENCRYPTED_ROOT_LUKS=$is_luks"
  )
  if [ "$SECUREBOOT" = "1" ]; then
    cp "$SB_VARS_TEMPLATE" "$WORK/vars-boot.fd"
    UEFI_VARS_WORK="$WORK/vars-boot.fd"
    ASTRA_SECUREBOOT=1 build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
    boot_env+=("EXPECT_SECURE_BOOT=1")
  else
    UEFI_VARS_WORK="$INSTALL_VARS"
    ASTRA_SECUREBOOT=0 build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
  fi
  add_disk_args "$DISK" raw hd0 QEMU
  if [ "$ARCH" = "amd64" ]; then
    QEMU+=(-nic "user,model=e1000")
  fi
  if [ "$is_luks" -eq 1 ]; then
    keyfile="$WORK/luks-passphrase"
    umask 077
    printf 'astra-test-luks-passphrase\n' > "$keyfile"
    chmod 600 "$keyfile"
    umask 022
    boot_env+=("LUKS_KEY_FILE=$keyfile")
    log "[$layout] Booting installed encrypted Astra OS; initramfs unlock is exercised over serial (secureboot=$SECUREBOOT)"
  else
    log "[$layout] Booting installed LVM-root Astra OS; /boot is separate and root is activated from LVM (secureboot=$SECUREBOOT)"
  fi
  if ! env "${boot_env[@]}" \
    python3 "$SCRIPT_DIR/installed-login.py" "$WORK/boot.serial" -- "${QEMU[@]}"; then
    log "[$layout] installed root boot validation failed"
    if [ -f "$WORK/boot.serial" ]; then
      log "[$layout] boot diagnostics (cryptroot/cryptsetup/unlock/error lines):"
      grep -aE 'cryptroot|cryptsetup|ALERT|Please unlock|Enter passphrase|BusyBox|Kernel panic|Gave up|dev/mapper' "$WORK/boot.serial" | tail -n 80 >&2 || true
      tail -n 200 "$WORK/boot.serial" >&2
    fi
    exit 1
  fi
  if [ "$is_luks" -eq 1 ]; then
    grep -aqE 'Please unlock disk|Please enter passphrase|Enter passphrase' "$WORK/boot.serial" || die "[$layout] no initramfs LUKS unlock prompt observed in serial transcript"
    log "[$layout] PASS: installed system unlocked LUKS2 at boot, mounted $expect_root, and passed LUKS/diagnostic/health checks"
  else
    log "[$layout] PASS: installed system booted from LVM root, mounted $expect_root with separate /boot, and passed LVM/diagnostic/health checks"
  fi
done
log "encrypted-root: PASS — $ARCH layouts (${LAYOUTS[*]}) installed with separate /boot and booted on disposable QEMU disks (secureboot=$SECUREBOOT)."