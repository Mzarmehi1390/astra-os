#!/bin/bash
# Advanced storage boot-repair validation (amd64 and arm64 UEFI):
# Installs each supported storage layout once, damages its separate /boot
# (missing kernel, initramfs and grub.cfg), and for LUKS+LVM replaces root
# crypttab with an invalid entry. Then runs astra-boot-repair from the live ISO
# and verifies the repaired installed system boots normally:
#   - lvm: separate /boot, LVM root activation, interrupted/repeated repair stress
#   - luks: locked LUKS root (negative no-key repair first, then key-file repair)
#   - luks-lvm: LUKS -> LVM root, rebuilt invalid crypttab and verified initramfs
# Configuration backups created before repair are verified on the booted system.
# Usage: tests/qemu/recovery-storage.sh [amd64|arm64] [layout...]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
shift || true
case "$ARCH" in amd64|arm64) ;; *) die "usage: recovery-storage.sh [amd64|arm64] [layout...]" ;; esac
LAYOUTS=("$@")
[ "${#LAYOUTS[@]}" -gt 0 ] || LAYOUTS=(lvm luks luks-lvm)
for layout in "${LAYOUTS[@]}"; do
  case "$layout" in lvm|luks|luks-lvm) ;; *) die "unsupported layout '$layout' (expected lvm, luks or luks-lvm)" ;; esac
done
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
QEMU_BIN="qemu-system-$([ "$ARCH" = amd64 ] && echo x86_64 || echo aarch64)"
require_tools xorriso parted python3 sha256sum mount umount losetup qemu-img "$QEMU_BIN"
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"
if [ "$ARCH" = "arm64" ]; then
  DEFAULT_INSTALL_TIMEOUT=2700
  DEFAULT_BOOT_TIMEOUT=1200
  DEFAULT_DAMAGE_TIMEOUT=900
  DEFAULT_REPAIR_TIMEOUT=1800
else
  DEFAULT_INSTALL_TIMEOUT=1800
  DEFAULT_BOOT_TIMEOUT=900
  DEFAULT_DAMAGE_TIMEOUT=600
  DEFAULT_REPAIR_TIMEOUT=1200
fi

WORK_BASE="$(mktemp -d)"
PID=""
LOOP=""
MNT=""
SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  if [ -n "$MNT" ]; then $SUDO umount "$MNT" 2>/dev/null || true; fi
  if [ -n "$LOOP" ]; then $SUDO losetup -d "$LOOP" 2>/dev/null || true; fi
  rm -rf "$WORK_BASE"
}
trap cleanup EXIT

run_install_layout() {
  local layout="$1" work="$2" disk="$3"
  local iso="$work/install.iso" vars serial log_base
  local attempts=1 attempt rc install_ok=0
  if [ "$ARCH" = "arm64" ]; then attempts=2; fi
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$iso" "install-${layout} /dev/vda" >/dev/null
  for attempt in $(seq 1 "$attempts"); do
    rm -f "$disk"
    truncate -s 9G "$disk"
    vars="$work/vars-install-${attempt}.fd"
    serial="$work/install-${attempt}.serial"
    cp "$VARS_TEMPLATE" "$vars"
    UEFI_VARS_WORK="$vars"
    build_qemu_args "$ARCH" "$FIRMWARE" "$serial" QEMU
    add_disk_args "$disk" raw hd0 QEMU
    add_cdrom_args "$iso" QEMU
    log "[$layout] installing Astra OS with storage layout $layout ($ARCH attempt $attempt/$attempts)"
    "${QEMU[@]}" >"$work/install-${attempt}.out" 2>"$work/install-${attempt}.err" &
    PID=$!
    rc=0
    set +e
    wait_for_guest_marker "$PID" "$serial" 'ASTRA-INSTALL-TEST: PASS' 'ASTRA-INSTALL-TEST: FAIL' "${INSTALL_TIMEOUT:-$DEFAULT_INSTALL_TIMEOUT}"
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
      install_ok=1
      break
    fi
    log "[$layout] installation attempt $attempt failed (result $rc)"
    show_serial_tail "$serial" 160
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
    PID=""
    if [ "$rc" -ne 3 ]; then break; fi
    if grep -aqE 'astra-autotest|Astra OS Installer|ASTRA-INSTALL-TEST|Linux version' "$serial"; then break; fi
  done
  if [ "$install_ok" -ne 1 ]; then die "[$layout] baseline installation failed"; fi
  grep -aq "layout=$layout" "$serial" || die "[$layout] installer did not report layout=$layout"
  grep -aq 'VERIFY OK:' "$serial" || die "[$layout] installer did not complete verification"
  wait_or_kill "$PID" 120
  PID=""
}

damage_boot_partition() {
  local disk="$1" tag="$2"
  LOOP="$($SUDO losetup --find --show --partscan "$disk")"
  for _ in $(seq 1 40); do [ -b "${LOOP}p2" ] && break; sleep 0.5; done
  [ -b "${LOOP}p2" ] || die "[$tag] /boot partition did not appear"
  MNT="$(mktemp -d "$WORK_BASE/mnt.XXXXXX")"
  $SUDO mount "${LOOP}p2" "$MNT" || die "[$tag] cannot mount separate /boot partition"
  $SUDO rm -f "$MNT/grub/grub.cfg"
  $SUDO rm -f "$MNT"/vmlinuz-* "$MNT"/initrd.img-*
  sync
  $SUDO umount "$MNT"
  rmdir "$MNT"
  MNT=""
  $SUDO losetup -d "$LOOP"
  LOOP=""
  log "[$tag] damaged separate /boot partition (removed grub.cfg, kernel and initramfs)"
}

run_guest_iso_action() {
  local tag="$1" work="$2" disk="$3" trigger="$4" marker="$5" failre="$6" timeout="$7"
  local iso="$work/${tag}.iso" vars="$work/vars-${tag}.fd" serial="$work/${tag}.serial"
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$iso" "$trigger" >/dev/null
  cp "$VARS_TEMPLATE" "$vars"
  UEFI_VARS_WORK="$vars"
  build_qemu_args "$ARCH" "$FIRMWARE" "$serial" QEMU
  add_disk_args "$disk" raw hd0 QEMU
  add_cdrom_args "$iso" QEMU
  log "[$tag] booting live ISO with trigger '$trigger'"
  "${QEMU[@]}" >"$work/${tag}.out" 2>"$work/${tag}.err" &
  PID=$!
  local rc=0
  set +e
  wait_for_guest_marker "$PID" "$serial" "$marker" "$failre" "$timeout"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    show_serial_tail "$serial" 180
    die "[$tag] guest action failed (result $rc)"
  fi
  wait_or_kill "$PID" 120
  PID=""
}

boot_repaired_layout() {
  local layout="$1" work="$2" disk="$3"
  local expect_root expect_lvm is_luks
  case "$layout" in
    lvm) expect_root="/dev/mapper/astra-root"; expect_lvm="1"; is_luks=0 ;;
    luks) expect_root="/dev/mapper/cryptroot"; expect_lvm="0"; is_luks=1 ;;
    luks-lvm) expect_root="/dev/mapper/astra-root"; expect_lvm="1"; is_luks=1 ;;
    *) die "unsupported layout: $layout" ;;
  esac
  cp "$VARS_TEMPLATE" "$work/vars-boot.fd"
  UEFI_VARS_WORK="$work/vars-boot.fd"
  build_qemu_args "$ARCH" "$FIRMWARE" "stdio" QEMU
  add_disk_args "$disk" raw hd0 QEMU
  if [ "$ARCH" = "amd64" ]; then
    QEMU+=(-nic "user,model=e1000")
  fi
  local -a boot_env=(
    "LOGIN_HOSTNAME=astra-test"
    "LOGIN_USER=astra"
    "LOGIN_PASSWORD=astra-test"
    "BOOT_TIMEOUT=${RECOVERY_BOOT_TIMEOUT:-$DEFAULT_BOOT_TIMEOUT}"
    "STEP_TIMEOUT=${STEP_TIMEOUT:-120}"
    "ENCRYPTED_ROOT_CHECKS=1"
    "ENCRYPTED_ROOT_EXPECT=$expect_root"
    "ENCRYPTED_ROOT_LVM=$expect_lvm"
    "ENCRYPTED_ROOT_LUKS=$is_luks"
    "BOOT_REPAIR_BACKUP_CHECK=1"
  )
  if [ "$layout" = "lvm" ]; then
    boot_env+=("BOOT_REPAIR_EXPECT_GRUB_CFG_BACKUP=1")
  fi
  if [ "$layout" = "luks-lvm" ]; then
    boot_env+=("BOOT_REPAIR_EXPECT_CRYPTTAB_BACKUP=1")
  fi
  if [ "$is_luks" -eq 1 ]; then
    local keyfile="$work/luks-passphrase"
    umask 077
    printf 'astra-test-luks-passphrase\n' > "$keyfile"
    chmod 600 "$keyfile"
    umask 022
    boot_env+=("LUKS_KEY_FILE=$keyfile")
  fi
  if ! env "${boot_env[@]}" python3 "$SCRIPT_DIR/installed-login.py" "$work/boot.serial" -- "${QEMU[@]}"; then
    [ -f "$work/boot.serial" ] && tail -n 180 "$work/boot.serial" >&2
    die "[$layout] repaired system did not boot and pass installed checks"
  fi
  if [ "$is_luks" -eq 1 ]; then
    grep -aqE 'Please unlock disk|Please enter passphrase|Enter passphrase' "$work/boot.serial" \
      || die "[$layout] repaired encrypted system did not show the initramfs unlock prompt"
  fi
  log "[$layout] repaired system booted, passed installed checks and retained boot repair backups"
}

for layout in "${LAYOUTS[@]}"; do
  WORK="$WORK_BASE/$layout"
  mkdir -p "$WORK"
  DISK="$WORK/disk.img"
  run_install_layout "$layout" "$WORK" "$DISK"
  damage_boot_partition "$DISK" "$layout"
  if [ "$layout" = "luks-lvm" ]; then
    run_guest_iso_action "damage-crypttab-${layout}" "$WORK" "$DISK" "damage-crypttab /dev/vda invalid" \
      'ASTRA-DAMAGE-CRYPTTAB-TEST: PASS' 'ASTRA-DAMAGE-CRYPTTAB-TEST: FAIL' "${DAMAGE_TIMEOUT:-$DEFAULT_DAMAGE_TIMEOUT}"
  fi
  if [ "$layout" = "luks" ]; then
    run_guest_iso_action "repair-nokey-${layout}" "$WORK" "$DISK" "boot-repair /dev/vda" \
      'ASTRA-BOOT-REPAIR-TEST: (PASS|FAIL)' '' "${REPAIR_TIMEOUT:-$DEFAULT_REPAIR_TIMEOUT}"
    grep -aq 'ASTRA-BOOT-REPAIR-TEST: FAIL' "$WORK/repair-nokey-luks.serial" \
      || die "[luks] no-key repair of locked root unexpectedly succeeded"
    grep -aq 'provide --key-file' "$WORK/repair-nokey-luks.serial" \
      || die "[luks] locked-root failure did not explain the --key-file requirement"
    log "[luks] negative no-key repair failed safely with clear locked-root guidance"
  fi
  if [ "$layout" = "lvm" ]; then
    trigger="boot-repair-stress /dev/vda"
    tag="repair-${layout}"
    run_guest_iso_action "$tag" "$WORK" "$DISK" "$trigger" \
      'ASTRA-BOOT-REPAIR-STRESS-TEST: PASS' 'ASTRA-BOOT-REPAIR-STRESS-TEST: FAIL' "${REPAIR_TIMEOUT:-$DEFAULT_REPAIR_TIMEOUT}"
    serial="$WORK/${tag}.serial"
    grep -aq 'ASTRA-BOOT-REPAIR-STRESS-TEST: PASS .*interrupted=1 .*cleanup=clean .*repeated=1 .*backup=yes' "$serial" \
      || die "[lvm] interrupted/repeated boot repair stress did not verify cleanup, repeat repair and backups"
    grep -aq 'ASTRA-BOOT-REPAIR: BACKUP file=/boot/grub/grub.cfg' "$serial" \
      || die "[lvm] repeated repair did not back up existing grub.cfg before overwriting"
  else
    trigger="boot-repair-luks /dev/vda"
    tag="repair-${layout}"
    run_guest_iso_action "$tag" "$WORK" "$DISK" "$trigger" \
      'ASTRA-BOOT-REPAIR-TEST: PASS' 'ASTRA-BOOT-REPAIR-TEST: FAIL' "${REPAIR_TIMEOUT:-$DEFAULT_REPAIR_TIMEOUT}"
    serial="$WORK/${tag}.serial"
  fi
  grep -aq "ASTRA-BOOT-REPAIR: REPORT .*layout=${layout}" "$serial" \
    || die "[$layout] boot-repair did not report layout ${layout}"
  grep -aq "ASTRA-BOOT-REPAIR: PASS .*firmware=uefi chain=signed layout=${layout} .*initramfs=verified" "$serial" \
    || die "[$layout] boot-repair did not verify signed UEFI chain, layout and initramfs"
  grep -aq 'ASTRA-BOOT-REPAIR: BACKUP file=/boot/efi/EFI/debian/grub.cfg' "$serial" \
    || die "[$layout] boot-repair did not back up the existing early EFI GRUB config"
  case "$layout" in
    lvm) grep -aq 'crypttab=not-required' "$serial" || die "[lvm] unexpected crypttab action" ;;
    luks) grep -aq 'crypttab=ok' "$serial" || die "[luks] valid crypttab was not preserved" ;;
    luks-lvm)
      grep -aq 'crypttab=repair' "$serial" || die "[luks-lvm] invalid crypttab was not detected for repair"
      grep -aq 'Rebuilding keyless /etc/crypttab entry for cryptroot' "$serial" \
        || die "[luks-lvm] boot-repair did not rebuild the keyless crypttab entry"
      grep -aq 'ASTRA-BOOT-REPAIR: BACKUP file=/etc/crypttab' "$serial" \
        || die "[luks-lvm] boot-repair did not retain a recoverable crypttab backup"
      ;;
  esac
  boot_repaired_layout "$layout" "$WORK" "$DISK"
  log "[$layout] PASS: advanced boot repair restored separate /boot, initramfs, crypttab and signed GRUB with backups, and the installed system booted"
done

log "recovery-storage: PASS — $ARCH advanced boot repair verified for layouts (${LAYOUTS[*]}) with separate /boot and signed UEFI chain."
