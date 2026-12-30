#!/bin/bash
# In-guest storage safety and recovery tests for astra-ctl.
# Runs as root inside a disposable QEMU VM with a blank spare disk /dev/vdb
# (2 GiB) and an installed Astra OS on /dev/vda. Host storage is never touched.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

LAST_OUT=/tmp/astra-last-output.txt

say() { echo "ASTRA-STORAGE-TEST: $*"; }
fail() { echo "ASTRA-STORAGE-TEST: FAIL $*" >&2; exit 1; }
check_out() {
  local file="$1" needle="$2"
  grep -qF -- "$needle" "$file" || { echo "missing '$needle' in $file" >&2; tail -n 120 "$file" >&2; exit 1; }
}
check_last() {
  local needle="$1"
  grep -qF -- "$needle" "$LAST_OUT" || { echo "missing '$needle' in last output" >&2; cat "$LAST_OUT" >&2; exit 1; }
}
run_out() {
  local out="$1"; shift
  if ! "$@" >"$out" 2>&1; then
    echo "ASTRA-STORAGE-TEST: FAIL command: $*" >&2
    tail -n 120 "$out" >&2
    exit 1
  fi
}
expect_fail_rc() {
  local want="$1"; shift
  local desc="$*" rc=0 out=""
  set +e
  out="$("$@" 2>&1)"
  rc=$?
  set -e
  printf '%s\n' "$out" > "$LAST_OUT"
  if [ "$rc" -ne "$want" ]; then
    echo "ASTRA-STORAGE-TEST: FAIL rc=$rc want=$want: $desc" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
  say "expected failure rc=$rc: $desc"
}
expect_fail() { expect_fail_rc 1 "$@"; }
expect_fail_grep() {
  local needle="$1"; shift
  expect_fail "$@"
  check_last "$needle"
}
expect_fail_rc_grep() {
  local want="$1" needle="$2"; shift 2
  expect_fail_rc "$want" "$@"
  check_last "$needle"
}
run_fsck_mounted() {
  local out="$1" dev="$2" rc=0
  set +e
  astra-ctl storage fsck "$dev" >"$out" 2>&1
  rc=$?
  set -e
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
    echo "ASTRA-STORAGE-TEST: FAIL mounted fsck diagnostic rc=$rc on $dev" >&2
    tail -n 80 "$out" >&2
    exit 1
  fi
  check_out "$out" 'mode=readonly mounted=1'
  if [ "$rc" -eq 0 ]; then
    check_out "$out" 'result=clean'
  else
    check_out "$out" 'result=errors_or_operational'
  fi
}
run() {
  say "run: $*"
  "$@"
}

root_dev="$(findmnt -n -o SOURCE /)"
root_uuid="$(blkid -s UUID -o value "$root_dev")"
root_disk="/dev/$(lsblk -no PKNAME "$root_dev" | head -n 1 | tr -d '[:space:]')"
[ -b "$root_dev" ] || fail "root block device not found: $root_dev"
[ -n "$root_uuid" ] || fail "root filesystem UUID not found"
[ -b "$root_disk" ] || fail "root disk not found: $root_disk"
[ "$(lsblk -dn -o TYPE /dev/vdb | tr -d '[:space:]')" = "disk" ] || fail "spare /dev/vdb disk missing"
[ -z "$(lsblk -dn -o PTTYPE /dev/vdb | tr -d '[:space:]')" ] || fail "spare /dev/vdb is not blank"
mkdir -p /mnt/astra-data /mnt/astra-luks
orig_fstab_hash="$(sha256sum /etc/fstab | awk '{ print $1 }')"
orig_fstab_meta="$(stat -c '%u:%g %a' /etc/fstab)"
say "preconditions OK: root=$root_dev disk=$root_disk spare=/dev/vdb"

# LVM/LUKS/RAID packages must not leave permanently running monitoring services.
for unit in dm-event.service lvm2-monitor.service lvm2-lvmpolld.service mdmonitor.service mdmonitor-oneshot.service mdmonitor-oneshot.timer mdcheck_start.timer mdcheck_continue.timer xfs_scrub_all.timer system-xfs_scrub.slice; do
  [ "$(systemctl is-active "$unit" 2>/dev/null || true)" != "active" ] || fail "$unit is active at boot"
  [ "$(systemctl is-enabled "$unit" 2>/dev/null || true)" != "enabled" ] || fail "$unit is enabled at boot"
done
dpkg-query -W -f='ASTRA-STORAGE-PKG: ${Package} installed_kb=${Installed-Size}\n' \
  lvm2 cryptsetup-bin cryptsetup-initramfs mdadm xfsprogs btrfs-progs 2>/dev/null || true
say "storage services disabled and inactive; package footprint recorded"

# Storage overview, fstab validation and privilege boundary.
run_out /tmp/astra-storage-status.txt astra-ctl storage status
check_out /tmp/astra-storage-status.txt 'LVM tools: available'
check_out /tmp/astra-storage-status.txt 'LUKS tools: available'
check_out /tmp/astra-storage-status.txt 'RAID status (read-only diagnostics)'
check_out /tmp/astra-storage-status.txt 'RAID management tools:'
check_out /tmp/astra-storage-status.txt 'Filesystem table and mount checks'
check_out /tmp/astra-storage-status.txt 'Summary: 0 failure'
run_out /tmp/astra-fstab-check.txt astra-ctl storage fstab check
check_out /tmp/astra-fstab-check.txt 'ASTRA-FSTAB: PASS'
run_out /tmp/astra-fstab-list.txt astra-ctl storage fstab list
check_out /tmp/astra-fstab-list.txt 'ENTRY line='
run_out /tmp/astra-storage-help.txt astra-ctl storage help
check_out /tmp/astra-storage-help.txt 'fstab add'
run_out /tmp/astra-raid-status.txt astra-ctl storage raid status
check_out /tmp/astra-raid-status.txt 'RAID-STATUS: PASS mode=diagnostic'
expect_fail_rc_grep 2 'unknown subcommand' astra-ctl storage raid bogus
expect_fail_rc_grep 2 'unknown subcommand' astra-ctl storage bogus
expect_fail_rc_grep 1 'must run as root' runuser -u astra -- /usr/bin/astra-ctl storage mkfs /dev/vdb1 --fstype ext4 --label X --yes
expect_fail_rc_grep 1 'must run as root' runuser -u astra -- /usr/bin/astra-ctl user backup
say "overview, fstab check and privilege boundary OK"

# Invalid fstab fixture: duplicates, missing UUID, missing mountpoint dir,
# unsupported fstype, invalid option, short line, missing swap file.
{
  cat /etc/fstab
  cat <<'FSTABEOF'
# Synthetic invalid entries for astra-ctl storage fstab check
UUID=00000000-0000-0000-0000-000000000000 /mnt/astra-missing ext4 defaults 0 2
UUID=00000000-0000-0000-0000-000000000001 /mnt/astra-dup ext4 defaults 0 2
UUID=00000000-0000-0000-0000-000000000001 /mnt/astra-dup ext4 defaults 0 2
UUID=00000000-0000-0000-0000-000000000002 /mnt/astra-type bogusfs defaults 0 2
UUID=00000000-0000-0000-0000-000000000003 /mnt/astra-opt ext4 defaults,bad!opt 0 2
UUID=00000000-0000-0000-0000-000000000004 /mnt/astra-short ext4 defaults 0
/nonexistent-swapfile none swap sw 0 0
broken line
FSTABEOF
} > /tmp/astra-fstab-fixture
expect_fail_rc_grep 1 'ASTRA-FSTAB: FAIL' astra-ctl storage fstab check /tmp/astra-fstab-fixture
for needle in \
  'FAIL duplicate fstab mountpoint /mnt/astra-dup' \
  'FAIL fstab entry for /mnt/astra-missing' \
  'FAIL fstab mountpoint directory /mnt/astra-missing is missing' \
  'has unsupported filesystem type: bogusfs' \
  'is not supported by the running kernel' \
  'has invalid mount option token: bad!opt' \
  'has fewer than 6 fields' \
  'has fewer than 4 fields' \
  'FAIL swap file /nonexistent-swapfile is missing'; do
  check_last "$needle"
done
say "invalid fstab fixture checks OK"

# Partition table inspection and guarded partition create/delete on /dev/vdb.
run_out /tmp/astra-part-list.txt astra-ctl storage partition list /dev/vdb
check_out /tmp/astra-part-list.txt 'Partition table inspection: /dev/vdb'
expect_fail_rc_grep 1 'has no partition table' astra-ctl storage partition create /dev/vdb --size 100 --role linux --yes
expect_fail_rc_grep 1 'refusing partition table changes on the running system disk' astra-ctl storage partition create "$root_disk" --size 10 --role linux --yes
expect_fail_rc_grep 2 'required' astra-ctl storage partition create /dev/vdb --size 100 --yes
expect_fail_rc_grep 2 'role must be' astra-ctl storage partition create /dev/vdb --size 100 --role bogus --table gpt --yes
run_out /tmp/astra-part1.txt astra-ctl storage partition create /dev/vdb --size 300 --role linux --table gpt --yes
check_out /tmp/astra-part1.txt 'ASTRA-PARTITION: PASS action=create disk=/dev/vdb partition=/dev/vdb1 table=gpt role=linux size_mib=300'
[ -b /dev/vdb1 ] || fail "vdb1 was not created"
run_out /tmp/astra-part-free.txt astra-ctl storage partition free /dev/vdb
check_out /tmp/astra-part-free.txt 'ASTRA-PARTITION-FREE: PASS disk=/dev/vdb'
check_out /tmp/astra-part-free.txt 'FREE start='
run_out /tmp/astra-part-verify0.txt astra-ctl storage partition verify /dev/vdb
check_out /tmp/astra-part-verify0.txt 'ASTRA-PARTITION-VERIFY: PASS disk=/dev/vdb'
run_out /tmp/astra-part2.txt astra-ctl storage partition create /dev/vdb --size 128 --role swap --yes
check_out /tmp/astra-part2.txt 'ASTRA-PARTITION: PASS action=create disk=/dev/vdb partition=/dev/vdb2 table=gpt role=swap size_mib=128'
[ -b /dev/vdb2 ] || fail "vdb2 was not created"
run_out /tmp/astra-part3.txt astra-ctl storage partition create /dev/vdb --size 200 --role linux --yes
check_out /tmp/astra-part3.txt 'partition=/dev/vdb3 table=gpt role=linux'
run_out /tmp/astra-part4.txt astra-ctl storage partition create /dev/vdb --size 128 --role linux --yes
check_out /tmp/astra-part4.txt 'partition=/dev/vdb4 table=gpt role=linux'
run_out /tmp/astra-part5.txt astra-ctl storage partition create /dev/vdb --size 64 --role efi --yes
check_out /tmp/astra-part5.txt 'partition=/dev/vdb5 table=gpt role=efi'
[ -b /dev/vdb5 ] || fail "vdb5 was not created"
parted -m -s /dev/vdb print | awk -F: '$1 == 5 { print $7 }' | grep -q 'esp' || fail "vdb5 lacks the ESP flag"
run_out /tmp/astra-part-del5.txt astra-ctl storage partition delete /dev/vdb5 --yes
check_out /tmp/astra-part-del5.txt 'ASTRA-PARTITION: PASS action=delete partition=/dev/vdb5 disk=/dev/vdb'
[ ! -b /dev/vdb5 ] || fail "vdb5 still present after delete"
expect_fail_rc_grep 1 'refusing partition table changes on the running system disk' astra-ctl storage partition delete "$root_dev" --yes
expect_fail_rc_grep 1 'exceeds largest free region' astra-ctl storage partition create /dev/vdb --size 5000 --role linux --yes
say "partition create/delete on GPT and guards OK"

# Partition resize (filesystem-aware ext4 and empty), flags, type identifiers.
run_out /tmp/astra-part-rcreate.txt astra-ctl storage partition create /dev/vdb --size 320 --role linux --yes
resize_part="$(sed -n 's/^ASTRA-PARTITION: PASS action=create disk=\/dev\/vdb partition=\([^ ]*\).*/\1/p' /tmp/astra-part-rcreate.txt | head -n 1)"
[ -b "$resize_part" ] || fail "resize test partition was not created"
run_out /tmp/astra-part-rfs.txt astra-ctl storage mkfs "$resize_part" --fstype ext4 --label RESIZEFS --yes
check_out /tmp/astra-part-rfs.txt 'ASTRA-MKFS: PASS'
expect_fail_rc_grep 1 'refusing partition table changes on the running system disk' astra-ctl storage partition resize "$root_dev" --size 100 --yes
expect_fail_rc_grep 1 'too small' astra-ctl storage partition resize "$resize_part" --size 10 --yes
run_out /tmp/astra-part-flag-on.txt astra-ctl storage partition set-flag "$resize_part" --flag esp --state on --yes
check_out /tmp/astra-part-flag-on.txt 'ASTRA-PARTITION: PASS action=set-flag'
resize_num="$(lsblk -no PARTN "$resize_part" | tr -d '[:space:]')"
parted -m -s /dev/vdb print | awk -F: -v n="$resize_num" '$1 == n { print $7 }' | grep -q 'esp' || fail "esp flag was not set on $resize_part"
run_out /tmp/astra-part-flag-off.txt astra-ctl storage partition set-flag "$resize_part" --flag esp --state off --yes
check_out /tmp/astra-part-flag-off.txt 'ASTRA-PARTITION: PASS action=set-flag'
if parted -m -s /dev/vdb print | awk -F: -v n="$resize_num" '$1 == n { print $7 }' | grep -q 'esp'; then fail "esp flag was not cleared on $resize_part"; fi
expect_fail_rc_grep 2 'unsupported flag' astra-ctl storage partition set-flag "$resize_part" --flag bogus --state on --yes
run_out /tmp/astra-part-type-ms.txt astra-ctl storage partition set-type "$resize_part" --code EBD0A0A2-B9E5-4433-87C0-68B6B72699C7 --yes
check_out /tmp/astra-part-type-ms.txt 'ASTRA-PARTITION: PASS action=set-type'
[ "$(lsblk -no PARTTYPE "$resize_part" | tr -d '[:space:]' | tr 'A-F' 'a-f')" = "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7" ] || fail "partition type identifier was not changed"
run_out /tmp/astra-part-type-linux.txt astra-ctl storage partition set-type "$resize_part" --code 0FC63DAF-8483-4772-8E79-3D69D8477DE4 --yes
check_out /tmp/astra-part-type-linux.txt 'ASTRA-PARTITION: PASS action=set-type'
expect_fail_rc_grep 2 'invalid partition type identifier' astra-ctl storage partition set-type "$resize_part" --code 83 --yes
run_out /tmp/astra-part-shrink.txt astra-ctl storage partition resize "$resize_part" --size 200 --yes
check_out /tmp/astra-part-shrink.txt 'ASTRA-PARTITION: PASS action=resize'
check_out /tmp/astra-part-shrink.txt 'fs_resized=1'
blk_bytes="$(lsblk -bdn -o SIZE "$resize_part" | tr -d '[:space:]')"
[ "$blk_bytes" -ge $(( 198 * 1048576 )) ] && [ "$blk_bytes" -le $(( 202 * 1048576 )) ] || fail "partition shrink size verification failed: $blk_bytes"
rfs_bs="$(dumpe2fs -h "$resize_part" 2>/dev/null | awk -F: '$1 == "Block size" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
rfs_blocks="$(dumpe2fs -h "$resize_part" 2>/dev/null | awk -F: '$1 == "Block count" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
[ -n "$rfs_bs" ] && [ -n "$rfs_blocks" ] || fail "cannot read filesystem geometry after shrink"
[ $(( rfs_bs * rfs_blocks )) -ge $(( 198 * 1048576 )) ] || fail "filesystem was not shrunk to the new partition size"
run_out /tmp/astra-part-grow.txt astra-ctl storage partition resize "$resize_part" --size 300 --yes
check_out /tmp/astra-part-grow.txt 'ASTRA-PARTITION: PASS action=resize'
blk_bytes="$(lsblk -bdn -o SIZE "$resize_part" | tr -d '[:space:]')"
[ "$blk_bytes" -ge $(( 298 * 1048576 )) ] && [ "$blk_bytes" -le $(( 302 * 1048576 )) ] || fail "partition grow size verification failed: $blk_bytes"
rfs_blocks="$(dumpe2fs -h "$resize_part" 2>/dev/null | awk -F: '$1 == "Block count" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
[ $(( rfs_bs * rfs_blocks )) -ge $(( 298 * 1048576 )) ] || fail "filesystem was not grown to the new partition size"
run_out /tmp/astra-fsck-resized.txt astra-ctl storage fsck "$resize_part"
check_out /tmp/astra-fsck-resized.txt 'result=clean'
expect_fail_rc_grep 1 'beyond the end of' astra-ctl storage partition resize "$resize_part" --size 5000 --yes
run_out /tmp/astra-part-ec.txt astra-ctl storage partition create /dev/vdb --size 32 --role linux --yes
empty_part="$(sed -n 's/^ASTRA-PARTITION: PASS action=create disk=\/dev\/vdb partition=\([^ ]*\).*/\1/p' /tmp/astra-part-ec.txt | head -n 1)"
[ -b "$empty_part" ] || fail "empty resize test partition was not created"
run_out /tmp/astra-part-egrow.txt astra-ctl storage partition resize "$empty_part" --size 48 --yes
check_out /tmp/astra-part-egrow.txt 'fstype=none'
check_out /tmp/astra-part-egrow.txt 'ASTRA-PARTITION: PASS action=resize'
expect_fail_rc_grep 1 'overlapping the next partition' astra-ctl storage partition resize "$resize_part" --size 400 --yes
run_out /tmp/astra-part-verify1.txt astra-ctl storage partition verify /dev/vdb
check_out /tmp/astra-part-verify1.txt 'ASTRA-PARTITION-VERIFY: PASS disk=/dev/vdb'
run_out /tmp/astra-part-del-empty.txt astra-ctl storage partition delete "$empty_part" --yes
check_out /tmp/astra-part-del-empty.txt 'ASTRA-PARTITION: PASS action=delete'
run_out /tmp/astra-part-del-resize.txt astra-ctl storage partition delete "$resize_part" --yes
check_out /tmp/astra-part-del-resize.txt 'ASTRA-PARTITION: PASS action=delete'
run_out /tmp/astra-part-verify2.txt astra-ctl storage partition verify /dev/vdb
check_out /tmp/astra-part-verify2.txt 'ASTRA-PARTITION-VERIFY: PASS disk=/dev/vdb'
say "partition free/verify/flags/type/resize and guards OK"

# mkfs validation and ext4 creation.
expect_fail_rc_grep 1 'refusing to format system device' astra-ctl storage mkfs "$root_dev" --fstype ext4 --label ROOTTEST --yes
expect_fail_rc_grep 2 'unsupported mkfs filesystem type' astra-ctl storage mkfs /dev/vdb1 --fstype ntfs --label X --yes
expect_fail_rc_grep 2 'invalid vfat label' astra-ctl storage mkfs /dev/vdb1 --fstype vfat --label 'bad label' --yes
expect_fail_rc_grep 1 'device does not exist' astra-ctl storage mkfs /dev/vdb9 --fstype ext4 --label X --yes
expect_fail_rc_grep 1 'whole disk with partitions' astra-ctl storage mkfs /dev/vdb --fstype ext4 --label X --yes
expect_fail_rc_grep 1 'confirmation required' sh -c 'astra-ctl storage mkfs /dev/vdb1 --fstype ext4 --label DATA_EXT4 </dev/null'
run_out /tmp/astra-mkfs1.txt astra-ctl storage mkfs /dev/vdb1 --fstype ext4 --label DATA_EXT4 --yes
check_out /tmp/astra-mkfs1.txt 'ASTRA-MKFS: PASS device=/dev/vdb1 fstype=ext4 label=DATA_EXT4'
[ "$(blkid -p -s TYPE -o value /dev/vdb1)" = "ext4" ] || fail "vdb1 filesystem type verify failed"
[ "$(blkid -p -s LABEL -o value /dev/vdb1)" = "DATA_EXT4" ] || fail "vdb1 label verify failed"
run_out /tmp/astra-fsck1.txt astra-ctl storage fsck /dev/vdb1
check_out /tmp/astra-fsck1.txt 'ASTRA-FSCK: PASS device=/dev/vdb1 fstype=ext4 mode=readonly mounted=0 result=clean'
say "ext4 mkfs and read-only fsck OK"

# fstab atomic add/remove/restore with backup verification and rollbacks.
vdb1_uuid="$(blkid -s UUID -o value /dev/vdb1)"
expect_fail_rc_grep 1 'entry_invalid' astra-ctl storage fstab add '# comment only' --yes
expect_fail_rc_grep 1 'validation_failed' astra-ctl storage fstab add "UUID=$root_uuid / ext4 defaults 0 1" --yes
expect_fail_rc_grep 1 'validation_failed' astra-ctl storage fstab add "UUID=$vdb1_uuid /mnt/astra-nodir ext4 defaults 0 2" --yes
expect_fail_rc_grep 1 'entry_invalid' astra-ctl storage fstab add "UUID=$vdb1_uuid /mnt/astra-data bogusfs defaults 0 2" --yes
check_last 'unsupported filesystem type: bogusfs'
expect_fail_rc_grep 1 'validation_failed' astra-ctl storage fstab add "UUID=$vdb1_uuid /mnt/astra-data vfat defaults 0 2" --yes
expect_fail_rc_grep 1 'confirmation required' sh -c "astra-ctl storage fstab add 'UUID=$vdb1_uuid /mnt/astra-data ext4 defaults,nofail 0 2' </dev/null"
[ "$(sha256sum /etc/fstab | awk '{ print $1 }')" = "$orig_fstab_hash" ] || fail "invalid fstab add changed /etc/fstab"
run_out /tmp/astra-fstab-add.txt astra-ctl storage fstab add "UUID=$vdb1_uuid /mnt/astra-data ext4 defaults,nofail 0 2" --yes
check_out /tmp/astra-fstab-add.txt 'ASTRA-FSTAB: PASS action=add backup='
grep -qF "UUID=$vdb1_uuid /mnt/astra-data ext4 defaults,nofail 0 2" /etc/fstab || fail "added fstab entry missing"
[ "$(stat -c '%u:%g %a' /etc/fstab)" = "$orig_fstab_meta" ] || fail "fstab ownership/mode changed"
fstab_backup="$(sed -n 's/^ASTRA-FSTAB: PASS action=add backup=\(.*\)$/\1/p' /tmp/astra-fstab-add.txt | head -n 1)"
[ -f "$fstab_backup" ] || fail "fstab backup file missing"
[ "$(stat -c '%u %a' "$fstab_backup")" = "0 600" ] || fail "fstab backup metadata wrong"
[ "$(stat -c '%u %a' /var/backups/astra/fstab)" = "0 700" ] || fail "fstab backup directory metadata wrong"
[ "$(readlink -f /var/backups/astra/fstab/latest)" = "$fstab_backup" ] || fail "fstab latest backup symlink wrong"
run_out /tmp/astra-fstab-check-after-build.txt astra-ctl storage fstab check
check_out /tmp/astra-fstab-check-after-build.txt 'ASTRA-FSTAB: PASS'
say "fstab add validation, backup and metadata OK"

# Mount via fstab and check mounted-state safeguards.
run mount /mnt/astra-data
mountpoint -q /mnt/astra-data || fail "fstab mount failed"
echo "astra-fstab-mount-marker" > /mnt/astra-data/astra-marker
grep -q 'astra-fstab-mount-marker' /mnt/astra-data/astra-marker || fail "mounted filesystem write failed"
expect_fail_rc_grep 1 'is mounted; unmount it before formatting' astra-ctl storage mkfs /dev/vdb1 --fstype ext4 --label X --yes
run_fsck_mounted /tmp/astra-fsck-mounted.txt /dev/vdb1
check_out /tmp/astra-fsck-mounted.txt 'diagnostic-only check (repair refused while mounted)'
expect_fail_rc_grep 1 'is mounted at' astra-ctl storage fsck /dev/vdb1 --repair --yes
expect_fail_rc_grep 1 'is mounted; unmount it before deletion' astra-ctl storage partition delete /dev/vdb1 --yes
expect_fail_rc_grep 1 'is mounted; unmount it before resizing' astra-ctl storage partition resize /dev/vdb1 --size 200 --yes
expect_fail_rc_grep 1 'has mounted partitions or active swap' astra-ctl storage partition delete /dev/vdb3 --yes
run umount /mnt/astra-data
mountpoint -q /mnt/astra-data && fail "umount failed"
say "mounted filesystem diagnostics and repair refusal OK"

# Restore invalid backup must not change fstab; restore backup and latest work.
printf 'UUID=%s / ext4 defaults 0 1\nbroken line\n' "$root_uuid" > /tmp/astra-bad-fstab-backup
chmod 600 /tmp/astra-bad-fstab-backup
expect_fail_rc_grep 1 'action=restore backup=/tmp/astra-bad-fstab-backup validation_failed' astra-ctl storage fstab restore /tmp/astra-bad-fstab-backup --yes
run_out /tmp/astra-fstab-restore.txt astra-ctl storage fstab restore "$fstab_backup" --yes
check_out /tmp/astra-fstab-restore.txt 'ASTRA-FSTAB: PASS action=restore'
[ "$(sha256sum /etc/fstab | awk '{ print $1 }')" = "$orig_fstab_hash" ] || fail "fstab restore did not restore original"
[ "$(stat -c '%u:%g %a' /etc/fstab)" = "$orig_fstab_meta" ] || fail "fstab metadata changed after restore"
run astra-ctl storage fstab add "UUID=$vdb1_uuid /mnt/astra-data ext4 defaults,nofail 0 2" --yes
grep -qF "UUID=$vdb1_uuid /mnt/astra-data ext4 defaults,nofail 0 2" /etc/fstab || fail "second fstab add failed"
run_out /tmp/astra-fstab-remove.txt astra-ctl storage fstab remove /mnt/astra-data --yes
check_out /tmp/astra-fstab-remove.txt 'ASTRA-FSTAB: PASS action=remove'
! grep -qF "UUID=$vdb1_uuid /mnt/astra-data" /etc/fstab || fail "fstab entry still present after remove"
[ "$(sha256sum /etc/fstab | awk '{ print $1 }')" = "$orig_fstab_hash" ] || fail "fstab remove did not restore original"
expect_fail_rc_grep 1 'not-found' astra-ctl storage fstab remove /mnt/astra-data --yes
run_out /tmp/astra-fstab-restore-latest.txt astra-ctl storage fstab restore latest --yes
check_out /tmp/astra-fstab-restore-latest.txt 'ASTRA-FSTAB: PASS action=restore'
grep -qF "UUID=$vdb1_uuid /mnt/astra-data" /etc/fstab || fail "latest restore did not restore removed entry"
run_out /tmp/astra-fstab-restore-latest2.txt astra-ctl storage fstab restore latest --yes
check_out /tmp/astra-fstab-restore-latest2.txt 'ASTRA-FSTAB: PASS action=restore'
[ "$(sha256sum /etc/fstab | awk '{ print $1 }')" = "$orig_fstab_hash" ] || fail "second latest restore did not restore original"
run_out /tmp/astra-fstab-check-final.txt astra-ctl storage fstab check
check_out /tmp/astra-fstab-check-final.txt 'ASTRA-FSTAB: PASS'
say "fstab restore, remove and latest rollback OK"

# Root filesystem repair explanation and unsupported device diagnostics.
run_fsck_mounted /tmp/astra-fsck-root-diag.txt "$root_dev"
check_out /tmp/astra-fsck-root-diag.txt "device=$root_dev fstype=ext4 mode=readonly mounted=1"
expect_fail_rc_grep 1 'Offline recovery path' astra-ctl storage fsck "$root_dev" --repair --yes
check_last 'cannot be unmounted'
check_last 'sudo astra-ctl storage fsck'
expect_fail_rc_grep 1 'cannot detect filesystem type' astra-ctl storage fsck /dev/vdb4
say "root repair refusal and offline recovery guidance OK"

# vfat mkfs, read-only detection of FAT corruption, repair and verify.
run_out /tmp/astra-mkfs-vfat.txt astra-ctl storage mkfs /dev/vdb3 --fstype vfat --label VFATDATA --yes
check_out /tmp/astra-mkfs-vfat.txt 'ASTRA-MKFS: PASS device=/dev/vdb3 fstype=vfat label=VFATDATA'
[ "$(blkid -p -s TYPE -o value /dev/vdb3)" = "vfat" ] || fail "vdb3 vfat type verify failed"
[ "$(blkid -p -s LABEL -o value /dev/vdb3)" = "VFATDATA" ] || fail "vdb3 vfat label verify failed"
run_out /tmp/astra-fsck-vfat-clean.txt astra-ctl storage fsck /dev/vdb3
check_out /tmp/astra-fsck-vfat-clean.txt 'ASTRA-FSCK: PASS device=/dev/vdb3 fstype=vfat mode=readonly mounted=0 result=clean'
rsv="$(od -An -tu2 -j14 -N2 /dev/vdb3 | tr -d ' ')"
spf="$(od -An -tu4 -j36 -N4 /dev/vdb3 | tr -d ' ')"
[ "$rsv" -gt 0 ] && [ "$spf" -gt 0 ] || fail "invalid vfat BPB values"
corrupt_off=$(( (rsv + spf + 10) * 512 ))
vfat_bytes="$(lsblk -bdn -o SIZE /dev/vdb3 | tr -d ' ')"
[ "$corrupt_off" -lt "$vfat_bytes" ] || fail "vfat corruption offset out of range"
orig_byte="$(od -An -tu1 -j "$corrupt_off" -N1 /dev/vdb3 | tr -d ' ')"
new_byte=$(( (orig_byte + 170) % 256 ))
printf "\\$(printf '%03o' "$new_byte")" > /tmp/astra-vfat-byte.bin
dd if=/tmp/astra-vfat-byte.bin of=/dev/vdb3 bs=1 seek="$corrupt_off" conv=notrunc status=none
[ "$(od -An -tu1 -j "$corrupt_off" -N1 /dev/vdb3 | tr -d ' ')" = "$new_byte" ] || fail "vfat corruption not written"
expect_fail_rc_grep 1 'ASTRA-FSCK: FAIL device=/dev/vdb3 fstype=vfat mode=readonly' astra-ctl storage fsck /dev/vdb3
[ "$(od -An -tu1 -j "$corrupt_off" -N1 /dev/vdb3 | tr -d ' ')" = "$new_byte" ] || fail "read-only fsck modified vfat"
run_out /tmp/astra-fsck-vfat-repair.txt astra-ctl storage fsck /dev/vdb3 --repair --yes
check_out /tmp/astra-fsck-vfat-repair.txt 'ASTRA-FSCK: PASS device=/dev/vdb3 fstype=vfat mode=repair'
check_out /tmp/astra-fsck-vfat-repair.txt 'verify=clean'
run_out /tmp/astra-fsck-vfat-after.txt astra-ctl storage fsck /dev/vdb3
check_out /tmp/astra-fsck-vfat-after.txt 'ASTRA-FSCK: PASS device=/dev/vdb3 fstype=vfat mode=readonly mounted=0 result=clean'
say "vfat corruption detection and repair verification OK"

# Missing-tool and interrupted-operation failure paths using a minimal PATH.
MINPATH=/tmp/astra-minpath
rm -rf "$MINPATH"
mkdir -p "$MINPATH"
for tool in bash sh id cat readlink lsblk tr sed blkid findmnt awk head tail grep stat sha256sum ls mkdir rm rmdir dirname basename sleep seq parted partprobe udevadm df find mountpoint mktemp mv chmod chown cmp wc cut od dd sync touch env; do
  p="$(command -v "$tool" 2>/dev/null || true)"
  case "$p" in
    /*) ln -sf "$p" "$MINPATH/$tool" ;;
  esac
done
expect_fail_rc_grep 1 "required filesystem checker 'fsck.vfat' for vfat is not installed" env PATH="$MINPATH" /usr/bin/astra-ctl storage fsck /dev/vdb3
expect_fail_rc_grep 1 "required filesystem tool 'mkfs.ext4' is not installed" env PATH="$MINPATH" /usr/bin/astra-ctl storage mkfs /dev/vdb1 --fstype ext4 --label X --yes
expect_fail_rc_grep 1 'LVM-STATUS: FAIL tools=unavailable' env PATH="$MINPATH" /usr/bin/astra-ctl storage lvm status
expect_fail_rc_grep 1 'ASTRA-SWAP: FAIL action=create-file' env PATH="$MINPATH" /usr/bin/astra-ctl storage swap create-file /tmp/astra-interrupted-swap 16 --yes
[ ! -e /tmp/astra-interrupted-swap ] || fail "failed swap create-file left an incomplete file behind"
say "missing utility and interrupted swap-file cleanup paths OK"

# Swap partition and swap file lifecycle.
run_out /tmp/astra-swap-status0.txt astra-ctl storage swap status
check_out /tmp/astra-swap-status0.txt 'SWAP-STATUS: PASS'
run_out /tmp/astra-mkfs-swap.txt astra-ctl storage mkfs /dev/vdb2 --fstype swap --label ASTRA_SWAP --yes
check_out /tmp/astra-mkfs-swap.txt 'ASTRA-MKFS: PASS device=/dev/vdb2 fstype=swap label=ASTRA_SWAP'
[ "$(blkid -p -s TYPE -o value /dev/vdb2)" = "swap" ] || fail "vdb2 swap signature missing"
[ "$(blkid -p -s LABEL -o value /dev/vdb2)" = "ASTRA_SWAP" ] || fail "vdb2 swap label missing"
expect_fail_rc_grep 1 'has no swap signature' astra-ctl storage swap enable /dev/vdb4 --yes
run_out /tmp/astra-swap-enable.txt astra-ctl storage swap enable /dev/vdb2 --yes
check_out /tmp/astra-swap-enable.txt 'ASTRA-SWAP: PASS action=enable path=/dev/vdb2'
grep -q '^/dev/vdb2 ' /proc/swaps || fail "vdb2 not active in /proc/swaps"
run_out /tmp/astra-swap-enable-again.txt astra-ctl storage swap enable /dev/vdb2 --yes
check_out /tmp/astra-swap-enable-again.txt 'already-active'
run_out /tmp/astra-swap-status1.txt astra-ctl storage swap status
check_out /tmp/astra-swap-status1.txt '/dev/vdb2'
expect_fail_rc_grep 1 'is an active swap device' astra-ctl storage partition delete /dev/vdb2 --yes
expect_fail_rc_grep 1 'has mounted partitions or active swap' astra-ctl storage partition delete /dev/vdb3 --yes
run_out /tmp/astra-swap-disable.txt astra-ctl storage swap disable /dev/vdb2 --yes
check_out /tmp/astra-swap-disable.txt 'ASTRA-SWAP: PASS action=disable path=/dev/vdb2'
! grep -q '^/dev/vdb2 ' /proc/swaps || fail "vdb2 still active after disable"
expect_fail_rc_grep 1 'not an active swap device' astra-ctl storage swap disable /dev/vdb2 --yes
expect_fail_rc_grep 2 'must be absolute' astra-ctl storage swap create-file relative-swap 16 --yes
run_out /tmp/astra-swapfile-create.txt astra-ctl storage swap create-file /swapfile-astra 64 --yes
check_out /tmp/astra-swapfile-create.txt 'ASTRA-SWAP: PASS action=create-file path=/swapfile-astra size_mib=64 mode=600'
[ "$(stat -c '%a' /swapfile-astra)" = "600" ] || fail "swap file mode is not 600"
[ "$(blkid -p -s TYPE -o value /swapfile-astra)" = "swap" ] || fail "swap file signature missing"
expect_fail_rc_grep 1 'already exists' astra-ctl storage swap create-file /swapfile-astra 64 --yes
expect_fail_rc_grep 1 'insufficient disk space' astra-ctl storage swap create-file /swapfile-too-big 60000 --yes
[ ! -e /swapfile-too-big ] || fail "disk-full swap file was created"
run_out /tmp/astra-swapfile-enable.txt astra-ctl storage swap enable /swapfile-astra --yes
check_out /tmp/astra-swapfile-enable.txt 'ASTRA-SWAP: PASS action=enable path=/swapfile-astra'
grep -q '^/swapfile-astra ' /proc/swaps || fail "swap file not active in /proc/swaps"
run_out /tmp/astra-swapfile-disable.txt astra-ctl storage swap disable /swapfile-astra --yes
check_out /tmp/astra-swapfile-disable.txt 'ASTRA-SWAP: PASS action=disable path=/swapfile-astra'
! grep -q '^/swapfile-astra ' /proc/swaps || fail "swap file still active after disable"
ln -s /swapfile-astra /tmp/astra-swap-link
expect_fail_rc_grep 1 'refusing symlink swap file' astra-ctl storage swap enable /tmp/astra-swap-link --yes
rm -f /tmp/astra-swap-link /swapfile-astra
say "swap partition and swap file lifecycle OK"

# LVM lifecycle: PV/VG/LV create/extend/reduce/remove, filesystem-aware
# resize, metadata backup/restore and missing-PV diagnostics on loop devices.
lvm_img1=/tmp/astra-lvm1.img
lvm_img2=/tmp/astra-lvm2.img
modprobe -q loop 2>/dev/null || true
udevadm settle 2>/dev/null || true
truncate -s 160M "$lvm_img1"
truncate -s 160M "$lvm_img2"
lvm_loop1="$(losetup --find --show "$lvm_img1")"
lvm_loop2="$(losetup --find --show "$lvm_img2")"
[ -b "$lvm_loop1" ] && [ -b "$lvm_loop2" ] || fail "LVM loop devices were not created"
run_out /tmp/astra-lvm-pv1.txt astra-ctl storage lvm create-pv "$lvm_loop1" --yes
check_out /tmp/astra-lvm-pv1.txt "ASTRA-LVM: PASS action=create-pv device=$lvm_loop1"
expect_fail_rc_grep 1 'already an LVM physical volume' astra-ctl storage lvm create-pv "$lvm_loop1" --yes
run_out /tmp/astra-lvm-pv2.txt astra-ctl storage lvm create-pv "$lvm_loop2" --yes
check_out /tmp/astra-lvm-pv2.txt "ASTRA-LVM: PASS action=create-pv device=$lvm_loop2"
expect_fail_rc_grep 1 'confirmation required' sh -c "astra-ctl storage lvm create-vg astravg '$lvm_loop1' </dev/null"
run_out /tmp/astra-lvm-vg.txt astra-ctl storage lvm create-vg astravg "$lvm_loop1" --yes
check_out /tmp/astra-lvm-vg.txt 'ASTRA-LVM: PASS action=create-vg vg=astravg'
run_out /tmp/astra-lvm-vgext.txt astra-ctl storage lvm extend-vg astravg "$lvm_loop2" --yes
check_out /tmp/astra-lvm-vgext.txt 'ASTRA-LVM: PASS action=extend-vg vg=astravg added_pvs=1'
run_out /tmp/astra-lvm-status.txt astra-ctl storage lvm status
check_out /tmp/astra-lvm-status.txt 'astravg'
run_out /tmp/astra-lvm-inspect.txt astra-ctl storage lvm inspect astravg
check_out /tmp/astra-lvm-inspect.txt 'ASTRA-LVM-INSPECT: PASS'
run_out /tmp/astra-lvm-backup.txt astra-ctl storage lvm backup-metadata --vg astravg
check_out /tmp/astra-lvm-backup.txt 'ASTRA-LVM-METADATA: PASS action=backup'
lvm_backup="$(sed -n 's/^ASTRA-LVM-METADATA: PASS action=backup vg=astravg file=\(.*\)$/\1/p' /tmp/astra-lvm-backup.txt | head -n 1)"
[ -f "$lvm_backup" ] || fail "LVM metadata backup file missing"
[ "$(stat -c '%u %a' "$lvm_backup")" = "0 600" ] || fail "LVM metadata backup metadata wrong"
[ "$(stat -c '%u %a' /var/backups/astra/lvm)" = "0 700" ] || fail "LVM metadata backup directory metadata wrong"
[ "$(readlink -f /var/backups/astra/lvm/latest-astravg)" = "$lvm_backup" ] || fail "LVM metadata latest symlink wrong"
run_out /tmp/astra-lvm-lv.txt astra-ctl storage lvm create-lv astravg --name data --size 64 --yes
check_out /tmp/astra-lvm-lv.txt 'ASTRA-LVM: PASS action=create-lv lv=astravg/data'
[ -b /dev/mapper/astravg-data ] || fail "LVM LV mapper was not created"
run_out /tmp/astra-lvm-mkfs.txt astra-ctl storage mkfs /dev/mapper/astravg-data --fstype ext4 --label LVMFS --yes
check_out /tmp/astra-lvm-mkfs.txt 'ASTRA-MKFS: PASS'
run_out /tmp/astra-lvm-extend.txt astra-ctl storage lvm extend-lv astravg/data --size 88 --resize-fs --yes
check_out /tmp/astra-lvm-extend.txt 'ASTRA-LVM: PASS action=extend-lv lv=astravg/data'
check_out /tmp/astra-lvm-extend.txt 'fs_resized=1'
lv_bs="$(dumpe2fs -h /dev/mapper/astravg-data 2>/dev/null | awk -F: '$1 == "Block size" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
lv_blocks="$(dumpe2fs -h /dev/mapper/astravg-data 2>/dev/null | awk -F: '$1 == "Block count" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
[ -n "$lv_bs" ] && [ -n "$lv_blocks" ] || fail "cannot read LV filesystem geometry after extend"
[ $(( lv_bs * lv_blocks )) -ge $(( 86 * 1048576 )) ] || fail "LVM LV filesystem was not grown"
expect_fail_rc_grep 1 'not larger than current' astra-ctl storage lvm extend-lv astravg/data --size 88 --yes
run_out /tmp/astra-lvm-deact.txt astra-ctl storage lvm deactivate astravg/data
check_out /tmp/astra-lvm-deact.txt 'ASTRA-LVM: PASS action=deactivate target=astravg/data'
[ ! -b /dev/mapper/astravg-data ] || fail "LVM LV mapper still present after deactivate"
run_out /tmp/astra-lvm-reduce.txt astra-ctl storage lvm reduce-lv astravg/data --size 64 --yes
check_out /tmp/astra-lvm-reduce.txt 'ASTRA-LVM: PASS action=reduce-lv lv=astravg/data'
check_out /tmp/astra-lvm-reduce.txt 'fs_resized=1'
lv_bytes="$(lvs --config 'devices { use_devicesfile = 0 }' --noheadings --units b --nosuffix -o lv_size astravg/data 2>/dev/null | tr -d '[:space:]')"
[ -n "$lv_bytes" ] || fail "cannot read LV size after reduce"
awk -v b="$lv_bytes" 'BEGIN { exit !((b + 0) >= 62 * 1048576 && (b + 0) <= 66 * 1048576) }' || fail "LVM LV size after reduce is unexpected: $lv_bytes"
expect_fail_rc_grep 1 'too small' astra-ctl storage lvm reduce-lv astravg/data --size 8 --yes
run_out /tmp/astra-lvm-act1.txt astra-ctl storage lvm activate astravg/data
check_out /tmp/astra-lvm-act1.txt 'ASTRA-LVM: PASS action=activate target=astravg/data'
run_out /tmp/astra-lvm-fsck.txt astra-ctl storage fsck /dev/mapper/astravg-data
check_out /tmp/astra-lvm-fsck.txt 'result=clean'
expect_fail_rc_grep 1 'is active' astra-ctl storage lvm remove-lv astravg/data --yes
run_out /tmp/astra-lvm-deact2.txt astra-ctl storage lvm deactivate astravg/data
check_out /tmp/astra-lvm-deact2.txt 'ASTRA-LVM: PASS action=deactivate target=astravg/data'
run_out /tmp/astra-lvm-rmlv.txt astra-ctl storage lvm remove-lv astravg/data --yes
check_out /tmp/astra-lvm-rmlv.txt 'ASTRA-LVM: PASS action=remove-lv lv=astravg/data'
run_out /tmp/astra-lvm-temp.txt astra-ctl storage lvm create-lv astravg --name temp --size 16 --yes
check_out /tmp/astra-lvm-temp.txt 'ASTRA-LVM: PASS action=create-lv lv=astravg/temp'
run_out /tmp/astra-lvm-deactvg.txt astra-ctl storage lvm deactivate astravg
check_out /tmp/astra-lvm-deactvg.txt 'ASTRA-LVM: PASS action=deactivate target=astravg'
run_out /tmp/astra-lvm-restore.txt astra-ctl storage lvm restore-metadata astravg --file "$lvm_backup" --yes
check_out /tmp/astra-lvm-restore.txt 'ASTRA-LVM-METADATA: PASS action=restore vg=astravg'
check_out /tmp/astra-lvm-restore.txt 'safety_backup='
[ -z "$(lvs --config 'devices { use_devicesfile = 0 }' --noheadings -o lv_name astravg 2>/dev/null | awk 'NF { print }')" ] || fail "metadata restore did not restore the VG LV state"
losetup -d "$lvm_loop2"
udevadm settle 2>/dev/null || true
sleep 0.5
expect_fail_rc_grep 1 'LVM-DIAGNOSE: FAIL' astra-ctl storage lvm diagnose
check_last 'Recovery guidance'
check_last 'reconnect'
lvm_loop2="$(losetup --find --show "$lvm_img2")"
[ -b "$lvm_loop2" ] || fail "LVM second loop device did not reappear"
udevadm settle 2>/dev/null || true
run_out /tmp/astra-lvm-diag2.txt astra-ctl storage lvm diagnose
check_out /tmp/astra-lvm-diag2.txt 'LVM-DIAGNOSE: PASS'
run_out /tmp/astra-lvm-rmvg.txt astra-ctl storage lvm remove-vg astravg --yes
check_out /tmp/astra-lvm-rmvg.txt 'ASTRA-LVM: PASS action=remove-vg vg=astravg'
run_out /tmp/astra-lvm-rmpv1.txt astra-ctl storage lvm remove-pv "$lvm_loop1" --yes
check_out /tmp/astra-lvm-rmpv1.txt 'ASTRA-LVM: PASS action=remove-pv'
run_out /tmp/astra-lvm-rmpv2.txt astra-ctl storage lvm remove-pv "$lvm_loop2" --yes
check_out /tmp/astra-lvm-rmpv2.txt 'ASTRA-LVM: PASS action=remove-pv'
losetup -d "$lvm_loop1"
losetup -d "$lvm_loop2"
rm -f "$lvm_img1" "$lvm_img2"
say "LVM lifecycle, filesystem resize, metadata backup/restore and missing-PV diagnostics OK"

# LUKS format/open/close with key-file only and mount protection.
run_out /tmp/astra-luks-status.txt astra-ctl storage luks status
check_out /tmp/astra-luks-status.txt 'LUKS tools: available'
check_out /tmp/astra-luks-status.txt 'LUKS-STATUS: PASS tools=available'
expect_fail_rc_grep 1 'must run as root' runuser -u astra -- /usr/bin/astra-ctl storage luks format /dev/vdb4 --key-file /tmp/astra-luks.key --yes
umask 077
printf 'astra-luks-test-key-0123456789\n' > /tmp/astra-luks.key
printf 'wrong-luks-key-9876543210\n' > /tmp/astra-luks-wrong.key
printf 'second-luks-key-1122334455\n' > /tmp/astra-luks-key2.key
printf 'changed-luks-key-6677889900\n' > /tmp/astra-luks-key2b.key
chmod 600 /tmp/astra-luks.key /tmp/astra-luks-wrong.key /tmp/astra-luks-key2.key /tmp/astra-luks-key2b.key
umask 022
run_out /tmp/astra-luks-format.txt astra-ctl storage luks format /dev/vdb4 --key-file /tmp/astra-luks.key --yes
check_out /tmp/astra-luks-format.txt 'ASTRA-LUKS: PASS action=format device=/dev/vdb4 type=luks2'
[ "$(blkid -p -s TYPE -o value /dev/vdb4)" = "crypto_LUKS" ] || fail "LUKS format verification failed"
cryptsetup isLuks /dev/vdb4 || fail "cryptsetup does not report a LUKS container"
run_out /tmp/astra-luks-status2.txt astra-ctl storage luks status
check_out /tmp/astra-luks-status2.txt 'crypto_LUKS'
run_out /tmp/astra-luks-dump1.txt astra-ctl storage luks dump /dev/vdb4
check_out /tmp/astra-luks-dump1.txt 'keyslots=1'
check_out /tmp/astra-luks-dump1.txt 'state locked'
check_out /tmp/astra-luks-dump1.txt 'ASTRA-LUKS: PASS action=dump device=/dev/vdb4 type=luks2 slots=1'
run_out /tmp/astra-luks-diag1.txt astra-ctl storage luks diagnose /dev/vdb4
check_out /tmp/astra-luks-diag1.txt 'state=locked'
check_out /tmp/astra-luks-diag1.txt 'guidance: container is locked'
check_out /tmp/astra-luks-diag1.txt 'LUKS-DIAGNOSE: PASS'
run_out /tmp/astra-luks-header.txt astra-ctl storage luks backup-header /dev/vdb4 --file /tmp/astra-luks-header.img --yes
check_out /tmp/astra-luks-header.txt 'ASTRA-LUKS: PASS action=backup-header device=/dev/vdb4 file=/tmp/astra-luks-header.img uuid='
[ -s /tmp/astra-luks-header.img ] || fail "LUKS header backup missing"
[ "$(stat -c '%u %a' /tmp/astra-luks-header.img)" = "0 600" ] || fail "LUKS header backup metadata wrong"
expect_fail_rc_grep 1 'already exists' astra-ctl storage luks backup-header /dev/vdb4 --file /tmp/astra-luks-header.img --yes
run_out /tmp/astra-luks-verify-header.txt astra-ctl storage luks verify-header /dev/vdb4 --file /tmp/astra-luks-header.img
check_out /tmp/astra-luks-verify-header.txt 'ASTRA-LUKS: PASS action=verify-header device=/dev/vdb4 file=/tmp/astra-luks-header.img'
printf 'not a LUKS header\n' > /tmp/astra-luks-notheader.img
expect_fail_rc_grep 1 'not a valid LUKS header backup' astra-ctl storage luks verify-header /dev/vdb4 --file /tmp/astra-luks-notheader.img
expect_fail_rc_grep 1 'not a valid LUKS header backup' astra-ctl storage luks restore-header /dev/vdb4 --file /tmp/astra-luks-notheader.img --yes
printf 'world-writable-key-material\n' > /tmp/astra-luks-badww.key
chmod 666 /tmp/astra-luks-badww.key
expect_fail_rc_grep 1 'writable by group/other' astra-ctl storage luks add-key /dev/vdb4 --key-file /tmp/astra-luks.key --new-key-file /tmp/astra-luks-badww.key --yes
run_out /tmp/astra-luks-addkey.txt astra-ctl storage luks add-key /dev/vdb4 --key-file /tmp/astra-luks.key --new-key-file /tmp/astra-luks-key2.key --yes
check_out /tmp/astra-luks-addkey.txt 'ASTRA-LUKS: PASS action=add-key device=/dev/vdb4 slot=1 keyslots=1->2'
cryptsetup open --test-passphrase --key-file /tmp/astra-luks-key2.key /dev/vdb4 >/dev/null 2>&1 || fail "added LUKS key does not unlock the container"
run_out /tmp/astra-luks-dump2.txt astra-ctl storage luks dump /dev/vdb4
check_out /tmp/astra-luks-dump2.txt 'keyslots=2'
run_out /tmp/astra-luks-changekey.txt astra-ctl storage luks change-key /dev/vdb4 --key-file /tmp/astra-luks-key2.key --new-key-file /tmp/astra-luks-key2b.key --yes
check_out /tmp/astra-luks-changekey.txt 'ASTRA-LUKS: PASS action=change-key device=/dev/vdb4 slot=1 keyslots=2'
if cryptsetup open --test-passphrase --key-slot 1 --key-file /tmp/astra-luks-key2.key /dev/vdb4 >/dev/null 2>&1; then fail "old LUKS passphrase still unlocks keyslot 1 after change-key"; fi
cryptsetup open --test-passphrase --key-slot 1 --key-file /tmp/astra-luks-key2b.key /dev/vdb4 >/dev/null 2>&1 || fail "new LUKS passphrase does not unlock keyslot 1"
run_out /tmp/astra-luks-killslot.txt astra-ctl storage luks kill-slot /dev/vdb4 --slot 1 --key-file /tmp/astra-luks.key --yes
check_out /tmp/astra-luks-killslot.txt 'ASTRA-LUKS: PASS action=kill-slot device=/dev/vdb4 slot=1 keyslots=2->1'
if cryptsetup open --test-passphrase --key-file /tmp/astra-luks-key2b.key /dev/vdb4 >/dev/null 2>&1; then fail "killed LUKS keyslot still unlocks the container"; fi
cryptsetup open --test-passphrase --key-file /tmp/astra-luks.key /dev/vdb4 >/dev/null 2>&1 || fail "remaining LUKS key no longer unlocks the container"
expect_fail_rc_grep 1 'last remaining keyslot' astra-ctl storage luks kill-slot /dev/vdb4 --slot 0 --key-file /tmp/astra-luks.key --yes
run_out /tmp/astra-luks-restore.txt astra-ctl storage luks restore-header /dev/vdb4 --file /tmp/astra-luks-header.img --yes
check_out /tmp/astra-luks-restore.txt 'ASTRA-LUKS: PASS action=restore-header device=/dev/vdb4 file=/tmp/astra-luks-header.img'
run_out /tmp/astra-luks-verify-header2.txt astra-ctl storage luks verify-header /dev/vdb4 --file /tmp/astra-luks-header.img
check_out /tmp/astra-luks-verify-header2.txt 'ASTRA-LUKS: PASS action=verify-header'
cryptsetup open --test-passphrase --key-file /tmp/astra-luks.key /dev/vdb4 >/dev/null 2>&1 || fail "restored LUKS header does not accept the original key"
expect_fail_rc_grep 1 'is a LUKS container' astra-ctl storage fsck /dev/vdb4
expect_fail_rc_grep 2 'invalid LUKS mapping name' astra-ctl storage luks open /dev/vdb4 Bad/Name --key-file /tmp/astra-luks.key
expect_fail_rc_grep 1 'ASTRA-LUKS: FAIL action=open' astra-ctl storage luks open /dev/vdb4 astra-test --key-file /tmp/astra-luks-wrong.key
[ ! -e /dev/mapper/astra-test ] || fail "wrong LUKS key left a mapping behind"
chmod 644 /tmp/astra-luks.key
run_out /tmp/astra-luks-open.txt astra-ctl storage luks open /dev/vdb4 astra-test --key-file /tmp/astra-luks.key
check_out /tmp/astra-luks-open.txt 'ASTRA-LUKS: PASS action=open'
check_out /tmp/astra-luks-open.txt 'WARN key file'
chmod 600 /tmp/astra-luks.key
[ -b /dev/mapper/astra-test ] || fail "LUKS mapping device missing"
cryptsetup status astra-test | grep -q 'is active' || fail "cryptsetup status not active"
expect_fail_rc_grep 1 'already active' astra-ctl storage luks open /dev/vdb4 astra-test --key-file /tmp/astra-luks.key
run_out /tmp/astra-luks-dump3.txt astra-ctl storage luks dump /dev/vdb4
check_out /tmp/astra-luks-dump3.txt 'state unlocked'
check_out /tmp/astra-luks-dump3.txt 'mappings=astra-test'
run_out /tmp/astra-luks-diag2.txt astra-ctl storage luks diagnose /dev/vdb4
check_out /tmp/astra-luks-diag2.txt 'state=unlocked'
check_out /tmp/astra-luks-diag2.txt 'LUKS-DIAGNOSE: PASS'
expect_fail_rc_grep 1 'has dependent device-mapper/LVM/RAID holders' astra-ctl storage partition resize /dev/vdb4 --size 100 --yes
expect_fail_rc_grep 1 'is in use (active mapping' astra-ctl storage luks restore-header /dev/vdb4 --file /tmp/astra-luks-header.img --yes
run_out /tmp/astra-mkfs-luks.txt astra-ctl storage mkfs /dev/mapper/astra-test --fstype ext4 --label LUKSFS --yes
check_out /tmp/astra-mkfs-luks.txt 'ASTRA-MKFS: PASS'
run mount /dev/mapper/astra-test /mnt/astra-luks
expect_fail_rc_grep 1 'is in use (mounted' astra-ctl storage luks close astra-test
run umount /mnt/astra-luks
run_out /tmp/astra-luks-close.txt astra-ctl storage luks close astra-test
check_out /tmp/astra-luks-close.txt 'ASTRA-LUKS: PASS action=close mapping=astra-test'
[ ! -e /dev/mapper/astra-test ] || fail "LUKS mapping still present after close"
expect_fail_rc_grep 1 'mapping is not active' astra-ctl storage luks close astra-test
expect_fail_rc_grep 1 'crypto_LUKS container' astra-ctl storage partition resize /dev/vdb4 --size 100 --yes
if grep -qE 'astra-luks-test-key|wrong-luks-key|second-luks-key|changed-luks-key|world-writable-key-material' /tmp/astra-luks-*.txt; then
  fail "LUKS key material leaked into CLI output"
fi
if grep -qE 'astra-luks-test-key|wrong-luks-key|second-luks-key|changed-luks-key|world-writable-key-material' "$LAST_OUT"; then
  fail "LUKS key material leaked into last command output"
fi
rm -f /tmp/astra-luks.key /tmp/astra-luks-wrong.key /tmp/astra-luks-key2.key /tmp/astra-luks-key2b.key /tmp/astra-luks-badww.key /tmp/astra-luks-header.img /tmp/astra-luks-notheader.img
say "LUKS keyslots, passphrase change, header backup/verify/restore and locked/unlocked diagnostics OK"

# Filesystem coverage: ext2/ext3/xfs/btrfs on disposable loop devices.
modprobe -q loop 2>/dev/null || true
udevadm settle 2>/dev/null || true
for spec in ext2:64 ext3:64 xfs:512 btrfs:256; do
  fstype="${spec%%:*}"
  size_mib="${spec##*:}"
  img="/tmp/astra-fs-$fstype.img"
  truncate -s "${size_mib}M" "$img"
  loop_dev="$(losetup --find --show "$img")"
  [ -b "$loop_dev" ] || fail "$fstype loop device was not created"
  label="$(printf '%s' "$fstype" | tr 'a-z' 'A-Z')FS"
  run_out "/tmp/astra-mkfs-$fstype.txt" astra-ctl storage mkfs "$loop_dev" --fstype "$fstype" --label "$label" --yes
  check_out "/tmp/astra-mkfs-$fstype.txt" "ASTRA-MKFS: PASS device=$loop_dev fstype=$fstype label=$label"
  [ "$(blkid -p -s TYPE -o value "$loop_dev")" = "$fstype" ] || fail "$fstype filesystem type verify failed"
  [ "$(blkid -p -s LABEL -o value "$loop_dev")" = "$label" ] || fail "$fstype filesystem label verify failed"
  run_out "/tmp/astra-fsck-$fstype.txt" astra-ctl storage fsck "$loop_dev"
  check_out "/tmp/astra-fsck-$fstype.txt" "ASTRA-FSCK: PASS device=$loop_dev fstype=$fstype mode=readonly mounted=0 result=clean"
  run_out "/tmp/astra-fsck-$fstype-repair.txt" astra-ctl storage fsck "$loop_dev" --repair --yes
  check_out "/tmp/astra-fsck-$fstype-repair.txt" "ASTRA-FSCK: PASS device=$loop_dev fstype=$fstype mode=repair"
  check_out "/tmp/astra-fsck-$fstype-repair.txt" 'verify=clean'
  losetup -d "$loop_dev"
  rm -f "$img"
done
say "ext2/ext3/xfs/btrfs mkfs and fsck checks OK"

# RAID integration on disposable loop devices: create, identify, status,
# explicit stop/assemble, unknown-UUID guard and degraded diagnostics.
raid_img1=/tmp/astra-raid1.img
raid_img2=/tmp/astra-raid2.img
truncate -s 96M "$raid_img1"
truncate -s 96M "$raid_img2"
raid_loop1="$(losetup --find --show "$raid_img1")"
raid_loop2="$(losetup --find --show "$raid_img2")"
[ -b "$raid_loop1" ] && [ -b "$raid_loop2" ] || fail "RAID loop devices were not created"
expect_fail_rc_grep 1 'is not a Linux software RAID member' astra-ctl storage raid members "$raid_loop1"
expect_fail_rc_grep 1 'refusing RAID creation using system device' astra-ctl storage raid create /dev/md8 --level raid1 --raid-devices 2 --members "$root_dev,$raid_loop2" --yes
expect_fail_rc_grep 1 'requires exactly 2 member' astra-ctl storage raid create /dev/md9 --level raid1 --raid-devices 2 --members "$raid_loop1" --yes
run_out /tmp/astra-raid-create.txt astra-ctl storage raid create /dev/md9 --level raid1 --raid-devices 2 --members "$raid_loop1,$raid_loop2" --yes
check_out /tmp/astra-raid-create.txt 'ASTRA-RAID: PASS action=create array=/dev/md9 level=raid1 devices=2 members=2'
grep -q '^md9[[:space:]]*:' /proc/mdstat || fail "md9 not active after creation"
for _ in $(seq 1 80); do
  if ! grep -q 'resync=' /proc/mdstat && grep -A1 '^md9[[:space:]]*:' /proc/mdstat | grep -q '\[UU\]'; then break; fi
  sleep 0.5
done
run_out /tmp/astra-raid-status1.txt astra-ctl storage raid status
check_out /tmp/astra-raid-status1.txt 'md9'
check_out /tmp/astra-raid-status1.txt 'RAID-STATUS: PASS mode=diagnostic arrays=1'
run_out /tmp/astra-raid-diag1.txt astra-ctl storage raid diagnose
check_out /tmp/astra-raid-diag1.txt 'RAID-DIAGNOSE: PASS'
check_out /tmp/astra-raid-diag1.txt 'Recovery guidance'
run_out /tmp/astra-raid-detail.txt astra-ctl storage raid detail /dev/md9
check_out /tmp/astra-raid-detail.txt 'ASTRA-RAID: PASS action=detail array=/dev/md9'
run_out /tmp/astra-raid-member.txt astra-ctl storage raid members "$raid_loop1"
check_out /tmp/astra-raid-member.txt 'ASTRA-RAID: PASS action=members'
raid_uuid="$(sed -n 's/^ASTRA-RAID: PASS action=members device=.* array_uuid=\([0-9A-Fa-f:]*\) .*/\1/p' /tmp/astra-raid-member.txt | head -n 1)"
[ -n "$raid_uuid" ] || fail "RAID array UUID was not reported"
run_out /tmp/astra-raid-stop1.txt astra-ctl storage raid stop /dev/md9 --yes
check_out /tmp/astra-raid-stop1.txt 'ASTRA-RAID: PASS action=stop array=/dev/md9'
! grep -q '^md9[[:space:]]*:' /proc/mdstat || fail "md9 still active after stop"
expect_fail_rc_grep 1 'not active' astra-ctl storage raid stop /dev/md9 --yes
expect_fail_rc_grep 1 'refusing to assemble an unknown array' astra-ctl storage raid assemble /dev/md9 --uuid 00000000:00000000:00000000:00000000 --members "$raid_loop1,$raid_loop2" --yes
run_out /tmp/astra-raid-assemble.txt astra-ctl storage raid assemble /dev/md9 --uuid "$raid_uuid" --members "$raid_loop1,$raid_loop2" --yes
check_out /tmp/astra-raid-assemble.txt "ASTRA-RAID: PASS action=assemble array=/dev/md9 uuid=$raid_uuid members=2 degraded=0"
run_out /tmp/astra-raid-stop2.txt astra-ctl storage raid stop /dev/md9 --yes
check_out /tmp/astra-raid-stop2.txt 'ASTRA-RAID: PASS action=stop array=/dev/md9'
run_out /tmp/astra-raid-degraded.txt astra-ctl storage raid assemble /dev/md9 --uuid "$raid_uuid" --members "$raid_loop1" --degraded --yes
check_out /tmp/astra-raid-degraded.txt "ASTRA-RAID: PASS action=assemble array=/dev/md9 uuid=$raid_uuid members=1 degraded=1"
run_out /tmp/astra-raid-diag2.txt astra-ctl storage raid diagnose
check_out /tmp/astra-raid-diag2.txt 'health=degraded'
check_out /tmp/astra-raid-diag2.txt 'RAID-DIAGNOSE: PASS'
run_out /tmp/astra-raid-status2.txt astra-ctl storage raid status
check_out /tmp/astra-raid-status2.txt 'WARN array md9 health=degraded'
run_out /tmp/astra-raid-stop3.txt astra-ctl storage raid stop /dev/md9 --yes
check_out /tmp/astra-raid-stop3.txt 'ASTRA-RAID: PASS action=stop array=/dev/md9'
losetup -d "$raid_loop1"
losetup -d "$raid_loop2"
rm -f "$raid_img1" "$raid_img2"
say "RAID create, members, stop, explicit assemble and degraded diagnostics OK"

# Storage recovery diagnostics and failure guidance (read-only).
run_out /tmp/astra-recover-clean.txt astra-ctl storage recover
check_out /tmp/astra-recover-clean.txt 'Root filesystem state:'
check_out /tmp/astra-recover-clean.txt 'boot storage'
check_out /tmp/astra-recover-clean.txt 'ASTRA-RECOVERY: PASS'
{
  cat /etc/fstab
  echo 'UUID=00000000-0000-0000-0000-000000000000 /mnt/astra-recover-missing ext4 defaults 0 2'
} > /tmp/astra-recover-bad-fstab
chmod 600 /tmp/astra-recover-bad-fstab
expect_fail_rc_grep 1 'ASTRA-RECOVERY: FAIL' astra-ctl storage recover --fstab /tmp/astra-recover-bad-fstab
check_last 'Recovery guidance'
touch /etc/.fstab.interrupted-test
run_out /tmp/astra-recover-temp.txt astra-ctl storage recover
check_out /tmp/astra-recover-temp.txt 'interrupted storage-operation temp files'
check_out /tmp/astra-recover-temp.txt 'ASTRA-RECOVERY: PASS'
rm -f /etc/.fstab.interrupted-test /tmp/astra-recover-bad-fstab
run_out /tmp/astra-recover-final.txt astra-ctl storage recover
check_out /tmp/astra-recover-final.txt 'ASTRA-RECOVERY: PASS'
say "storage recovery diagnostics and failure guidance OK"

# Account database backup, validation and guarded recovery.
run_out /tmp/astra-user-check.txt astra-ctl user check
check_out /tmp/astra-user-check.txt 'USER-CHECK: PASS'
run_out /tmp/astra-acct-backup.txt astra-ctl user backup --label cycle6-baseline
check_out /tmp/astra-acct-backup.txt 'USER-BACKUP: PASS backup=/var/backups/astra/accountdb/backup.'
if grep -qE '\$6\$|\$y\$|\$2b\$' /tmp/astra-acct-backup.txt; then
  fail "account backup output leaked password hashes"
fi
acct_backup="$(sed -n 's/^USER-BACKUP: PASS backup=\(.*\)$/\1/p' /tmp/astra-acct-backup.txt | head -n 1)"
[ -d "$acct_backup" ] || fail "account backup directory missing"
[ "$(stat -c '%u %a' "$acct_backup")" = "0 700" ] || fail "account backup dir metadata wrong"
for f in passwd group shadow checksums.sha256 label; do
  [ -f "$acct_backup/$f" ] || fail "account backup missing $f"
  [ "$(stat -c '%u %a' "$acct_backup/$f")" = "0 600" ] || fail "account backup $f metadata wrong"
done
if [ -f /etc/gshadow ]; then
  [ -f "$acct_backup/gshadow" ] || fail "account backup missing gshadow"
  [ "$(stat -c '%u %a' "$acct_backup/gshadow")" = "0 600" ] || fail "account backup gshadow metadata wrong"
fi
[ "$(readlink -f /var/backups/astra/accountdb/latest)" = "$acct_backup" ] || fail "account backup latest symlink wrong"
run_out /tmp/astra-acct-backups.txt astra-ctl user backups
check_out /tmp/astra-acct-backups.txt "$acct_backup"
cp -a "$acct_backup" /tmp/astra-acct-badsum
echo '# tampered' >> /tmp/astra-acct-badsum/passwd
expect_fail_rc_grep 1 'checksum verification failed' astra-ctl user restore --backup /tmp/astra-acct-badsum --yes
cp -a "$acct_backup" /tmp/astra-acct-badmeta
chmod 755 /tmp/astra-acct-badmeta
expect_fail_rc_grep 1 'accessible by group/other' astra-ctl user restore --backup /tmp/astra-acct-badmeta --yes
expect_fail_rc_grep 1 'Safe manual recovery path' astra-ctl user restore --backup /no/such/backup --yes
run useradd -M cycle6temp
grep -q '^cycle6temp:' /etc/passwd || fail "test user was not created"
expect_fail_rc_grep 1 'use --force' astra-ctl user restore --backup "$acct_backup" --yes
grep -q '^cycle6temp:' /etc/passwd || fail "guard-rejected restore modified current accounts"
run_out /tmp/astra-acct-restore-force.txt astra-ctl user restore --backup "$acct_backup" --force --yes
check_out /tmp/astra-acct-restore-force.txt 'ASTRA-USER-RESTORE: PASS'
check_out /tmp/astra-acct-restore-force.txt 'safety_backup='
if id cycle6temp >/dev/null 2>&1; then fail "restored password database still has temporary user"; fi
for f in passwd group shadow; do
  cmp -s "$acct_backup/$f" "/etc/$f" || fail "restored $f does not match backup"
done
if [ -f "$acct_backup/gshadow" ]; then
  cmp -s "$acct_backup/gshadow" /etc/gshadow || fail "restored gshadow does not match backup"
fi
[ "$(stat -c '%u %g %a' /etc/passwd)" = "0 0 644" ] || fail "restored passwd metadata wrong"
[ "$(stat -c '%u %g %a' /etc/group)" = "0 0 644" ] || fail "restored group metadata wrong"
[ "$(stat -c '%u' /etc/shadow)" = "0" ] || fail "restored shadow owner wrong"
[ "$(stat -c '%a' /etc/shadow)" = "640" ] || fail "restored shadow mode wrong"
run_out /tmp/astra-user-check-restored.txt astra-ctl user check
check_out /tmp/astra-user-check-restored.txt 'USER-CHECK: PASS'
printf 'malformed-line\n' >> /etc/group
expect_fail_rc_grep 1 'USER-CHECK: FAIL' astra-ctl user check
run_out /tmp/astra-acct-restore-corrupt.txt astra-ctl user restore --backup "$acct_backup" --yes
check_out /tmp/astra-acct-restore-corrupt.txt 'ASTRA-USER-RESTORE: PASS'
cmp -s "$acct_backup/group" /etc/group || fail "corrupt group was not restored from backup"
if grep -q 'malformed-line' /etc/group; then fail "malformed group entry survived restore"; fi
run_out /tmp/astra-user-check-corrupt-fixed.txt astra-ctl user check
check_out /tmp/astra-user-check-corrupt-fixed.txt 'USER-CHECK: PASS'
chmod 666 /etc/passwd
expect_fail_rc_grep 1 'world-writable' astra-ctl user backup --label badmeta
chmod 644 /etc/passwd
run_out /tmp/astra-user-check-final.txt astra-ctl user check
check_out /tmp/astra-user-check-final.txt 'USER-CHECK: PASS'
say "account database backup validation and guarded recovery OK"

# MS-DOS partition table on a loop device and device disappearance handling.
loop_img=/tmp/astra-loop.img
modprobe -q loop 2>/dev/null || true
udevadm settle 2>/dev/null || true
truncate -s 64M "$loop_img"
loop_dev="$(losetup -P --find --show "$loop_img")"
[ -b "$loop_dev" ] || fail "loop device was not created"
run_out /tmp/astra-loop-create.txt astra-ctl storage partition create "$loop_dev" --size 16 --role linux --table msdos --yes
check_out /tmp/astra-loop-create.txt "ASTRA-PARTITION: PASS action=create disk=$loop_dev partition=${loop_dev}p1 table=msdos role=linux size_mib=16"
[ -b "${loop_dev}p1" ] || fail "loop partition node did not appear"
[ "$(parted -m -s "$loop_dev" print | awk -F: 'NR == 2 { gsub(/;/, "", $6); print $6 }')" = "msdos" ] || fail "msdos partition table missing"
run_out /tmp/astra-loop-mkfs.txt astra-ctl storage mkfs "${loop_dev}p1" --fstype ext4 --label LOOPFS --yes
check_out /tmp/astra-loop-mkfs.txt 'ASTRA-MKFS: PASS'
[ "$(blkid -p -s TYPE -o value "${loop_dev}p1")" = "ext4" ] || fail "loop partition filesystem verify failed"
# Delayed block-device discovery regression: remove the kernel partition view
# while the on-disk table keeps its partition, then require partition verify to
# converge the kernel devices/nodes within its bounded rescan loop.
for delayed_cycle in 1 2 3; do
  partx -d "$loop_dev" >/dev/null 2>&1 || fail "partx -d failed in stale-view regression cycle $delayed_cycle"
  udevadm settle --timeout=10 >/dev/null 2>&1 || true
  [ -z "$(lsblk -nrpo PARTN "$loop_dev" 2>/dev/null | tr -d '[:space:]')" ] || fail "kernel partition view was not cleared in stale-view regression cycle $delayed_cycle"
  run_out /tmp/astra-loop-stale-verify.txt astra-ctl storage partition verify "$loop_dev"
  check_out /tmp/astra-loop-stale-verify.txt "ASTRA-PARTITION-VERIFY: PASS disk=$loop_dev"
  [ -b "${loop_dev}p1" ] || fail "partition node was not restored in stale-view regression cycle $delayed_cycle"
  [ "$(lsblk -no PARTN "${loop_dev}p1" 2>/dev/null | tr -d '[:space:]')" = "1" ] || fail "kernel partition number was not restored in stale-view regression cycle $delayed_cycle"
done
say "stale partition-table convergence regression OK (3 cycles)"
udevadm settle 2>/dev/null || true
run losetup -d "$loop_dev"
for _ in $(seq 1 40); do
  [ ! -b "${loop_dev}p1" ] && break
  udevadm settle 2>/dev/null || true
  sleep 0.25
done
[ ! -b "${loop_dev}p1" ] || fail "loop partition still present after detach"
expect_fail_rc_grep 1 'device does not exist' astra-ctl storage fsck "${loop_dev}p1"
expect_fail_rc_grep 1 'not a /dev block device' astra-ctl storage fsck "$loop_img"
expect_fail_rc_grep 1 'device does not exist' astra-ctl storage mkfs "${loop_dev}p1" --fstype ext4 --label GONE --yes
rm -f "$loop_img"
say "msdos partition create, loop filesystem and device disappearance handling OK"

# Final consistency check and marker.
run_out /tmp/astra-storage-final.txt astra-ctl storage status
check_out /tmp/astra-storage-final.txt 'Filesystem table and mount checks'
check_out /tmp/astra-storage-final.txt 'Summary: 0 failure'
[ "$(sha256sum /etc/fstab | awk '{ print $1 }')" = "$orig_fstab_hash" ] || fail "final /etc/fstab differs from original"
run_out /tmp/astra-user-check-done.txt astra-ctl user check
check_out /tmp/astra-user-check-done.txt 'USER-CHECK: PASS'
echo "ASTRA-STORAGE-TEST: PASS"
