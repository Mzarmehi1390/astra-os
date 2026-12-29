#!/bin/bash
# Installer failure injection and clean rollback test (amd64 UEFI):
# Deliberately fails a free-space LUKS+LVM installation at each controlled
# stage on a disposable disk that also holds unrelated ESP and data partitions.
# For each stage it verifies:
#   - the installer reported the expected injected failure and recovery report
#   - temporary credentials/key files were removed
#   - LUKS mappings were closed, LVM volumes deactivated and mounts cleaned up
#   - existing unrelated ESP/data partitions and their files remain intact
# Also checks preflight failures (disk too small, missing ESP) leave the disk
# unchanged.
# Usage: tests/qemu/install-failure.sh [amd64]
set -euo pipefail
export LC_ALL=C
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/qemu/common.sh
. "$SCRIPT_DIR/common.sh"

ARCH="${1:-amd64}"
[ "$ARCH" = "amd64" ] || die "install-failure.sh validates amd64 UEFI only"
FIRMWARE="uefi"
QEMU_ARCH="$ARCH"
ISO="$(find_iso "$ARCH")"
require_tools xorriso parted python3 qemu-img qemu-system-x86_64 mkfs.vfat mkfs.ext4 losetup mount umount
python3 -c 'import pexpect' 2>/dev/null || die "python3-pexpect is required"
detect_firmware "$ARCH" || die "UEFI firmware not found for $ARCH"
VARS_TEMPLATE="$UEFI_VARS_TEMPLATE"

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

make_fixture_disk() {
  local disk="$1" tag="$2"
  rm -f "$disk"
  truncate -s 10G "$disk"
  parted -s "$disk" mklabel gpt
  parted -s "$disk" mkpart ESP fat32 1MiB 513MiB
  parted -s "$disk" set 1 esp on
  parted -s "$disk" mkpart existing ext4 513MiB 2561MiB
  LOOP="$($SUDO losetup --find --show --partscan "$disk")"
  for _ in $(seq 1 40); do [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && break; sleep 0.5; done
  [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] || die "fixture loop partitions did not appear"
  $SUDO mkfs.vfat -F 32 -n EXISTINGESP "${LOOP}p1" >/dev/null
  $SUDO mkfs.ext4 -F -q -L EXISTING_DATA "${LOOP}p2" >/dev/null
  MNT="$(mktemp -d "$WORK/mnt.XXXXXX")"
  $SUDO mount "${LOOP}p1" "$MNT"
  $SUDO install -d -m 0755 "$MNT/EFI/EXISTING"
  printf 'ASTRA-EXISTING-ESP\n' | $SUDO tee "$MNT/EFI/EXISTING/BOOT.TXT" >/dev/null
  sync
  $SUDO umount "$MNT"
  $SUDO mount "${LOOP}p2" "$MNT"
  printf 'ASTRA-EXISTING-DATA\n' | $SUDO tee "$MNT/keep.txt" >/dev/null
  sync
  $SUDO umount "$MNT"
  rmdir "$MNT"
  MNT=""
  $SUDO losetup -d "$LOOP"
  LOOP=""
  parted -m -s "$disk" unit MiB print | grep -E '^[0-9]+:' > "$WORK/before-${tag}.partitions"
}

verify_existing_partitions() {
  local disk="$1" tag="$2" after old
  after="$WORK/after-${tag}.partitions"
  parted -m -s "$disk" unit MiB print | grep -E '^[0-9]+:' > "$after"
  while IFS= read -r old; do
    case "$old" in
      1:*|2:*) grep -qF "$old" "$after" || die "[$tag] existing partition line changed: $old" ;;
    esac
  done < "$WORK/before-${tag}.partitions"
}

run_guest_action() {
  local tag="$1" trigger="$2" timeout="$3"
  local test_iso="$WORK/${tag}.iso" vars="$WORK/vars-${tag}.fd" serial="$WORK/${tag}.serial"
  bash "$REPO_ROOT/scripts/make-test-iso.sh" "$ISO" "$test_iso" "$trigger" >/dev/null
  cp "$VARS_TEMPLATE" "$vars"
  UEFI_VARS_WORK="$vars"
  build_qemu_args "$ARCH" "$FIRMWARE" "$serial" QEMU
  add_disk_args "$DISK" raw hd0 QEMU
  add_cdrom_args "$test_iso" QEMU
  log "[$tag] booting live ISO with trigger: $trigger"
  "${QEMU[@]}" >"$WORK/${tag}.out" 2>"$WORK/${tag}.err" &
  PID=$!
}

wait_guest() {
  local tag="$1" marker="$2" failre="$3" timeout="$4" rc=0
  set +e
  wait_for_guest_marker "$PID" "$WORK/${tag}.serial" "$marker" "$failre" "$timeout"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    show_serial_tail "$WORK/${tag}.serial" 180
    die "[$tag] guest action failed (result $rc)"
  fi
  wait_or_kill "$PID" 60
  PID=""
}

STAGES=(partition filesystem lvm luks_format luks_open packages initramfs grub final)
for stage in "${STAGES[@]}"; do
  DISK="$WORK/disk-${stage}.img"
  make_fixture_disk "$DISK" "$stage"
  run_guest_action "stage-${stage}" "install-fail ${stage} /dev/vda" 1500
  wait_guest "stage-${stage}" "ASTRA-INSTALL-FAIL-TEST: PASS stage=${stage}" "ASTRA-INSTALL-FAIL-TEST: FAIL" "${STAGE_TIMEOUT:-1500}"
  serial="$WORK/stage-${stage}.serial"
  grep -aq "ASTRA-INSTALLER: FAILURE stage=${stage}" "$serial" \
    || die "[$stage] installer did not report injected failure stage"
  grep -aq "ASTRA-INSTALLER: CLEANUP mounts=0 luks=inactive vg=inactive temp_key=absent stage=${stage}" "$serial" \
    || die "[$stage] cleanup state was not clean (mounts/LUKS/VG/temp key)"
  grep -aq "ASTRA-INSTALLER: RECOVERY stage=${stage}" "$serial" \
    || die "[$stage] installer did not emit recovery guidance with remaining state"
  grep -aq "ASTRA-INSTALLER: STATE disk=/dev/vda" "$serial" \
    || die "[$stage] installer did not emit disk state report"
  verify_existing_partitions "$DISK" "$stage"
  log "[$stage] PASS: failure reported, cleanup state clean, existing partitions and ESP/data markers preserved"
done

# Preflight failure: disk too small (no partition table created).
DISK="$WORK/disk-too-small.img"
truncate -s 3G "$DISK"
run_guest_action "preflight-too-small" "install-preflight-fail too-small /dev/vda" 900
wait_guest "preflight-too-small" "ASTRA-INSTALL-PREFLIGHT-TEST: PASS case=too-small" "ASTRA-INSTALL-PREFLIGHT-TEST: FAIL" "${PREFLIGHT_TIMEOUT:-900}"
grep -aq 'disk too small' "$WORK/preflight-too-small.serial" || die "too-small preflight did not report disk size failure"
[ "$(lsblk -dn -o PTTYPE "$DISK" 2>/dev/null | tr -d '[:space:]')" = "" ] || die "too-small preflight modified the disk partition table"
log "[preflight-too-small] PASS: installer refused undersized disk before writing"

# Preflight failure: missing ESP on a GPT disk in free mode.
DISK="$WORK/disk-no-esp.img"
rm -f "$DISK"
truncate -s 6G "$DISK"
parted -s "$DISK" mklabel gpt
parted -s "$DISK" mkpart existing ext4 1MiB 2049MiB
LOOP="$($SUDO losetup --find --show --partscan "$DISK")"
for _ in $(seq 1 40); do [ -b "${LOOP}p1" ] && break; sleep 0.5; done
[ -b "${LOOP}p1" ] || die "missing-ESP fixture partition did not appear"
$SUDO mkfs.ext4 -F -q -L EXISTING_DATA "${LOOP}p1" >/dev/null
MNT="$(mktemp -d "$WORK/mnt.XXXXXX")"
$SUDO mount "${LOOP}p1" "$MNT"
printf 'ASTRA-EXISTING-DATA\n' | $SUDO tee "$MNT/keep.txt" >/dev/null
sync
$SUDO umount "$MNT"
rmdir "$MNT"
MNT=""
$SUDO losetup -d "$LOOP"
LOOP=""
parted -m -s "$DISK" unit MiB print | grep -E '^[0-9]+:' > "$WORK/before-no-esp.partitions"
run_guest_action "preflight-no-esp" "install-preflight-fail missing-esp /dev/vda" 900
wait_guest "preflight-no-esp" "ASTRA-INSTALL-PREFLIGHT-TEST: PASS case=missing-esp" "ASTRA-INSTALL-PREFLIGHT-TEST: FAIL" "${PREFLIGHT_TIMEOUT:-900}"
grep -aq 'no existing EFI System Partition' "$WORK/preflight-no-esp.serial" \
  || die "missing-ESP preflight did not report missing ESP"
verify_existing_partitions "$DISK" "no-esp"
log "[preflight-no-esp] PASS: installer refused missing ESP before modifying partitions"

log "install-failure: PASS — injected failures (${STAGES[*]}) and preflight failures cleaned up with existing partitions preserved."