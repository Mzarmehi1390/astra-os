#!/bin/bash
# Unit tests for the pure core-system helpers (no root, no QEMU required).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh"
# shellcheck source=/dev/null
. "$LIB"

PASS=0
FAIL=0
check_ok() { if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else echo "FAIL (expected ok): $*" >&2; FAIL=$((FAIL + 1)); fi; }
check_fail() { if "$@" >/dev/null 2>&1; then echo "FAIL (expected error): $*" >&2; FAIL=$((FAIL + 1)); else PASS=$((PASS + 1)); fi; }
assert_eq() {
  local got="$1" want="$2" label="$3"
  if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); else echo "FAIL: $label: got '$got' want '$want'" >&2; FAIL=$((FAIL + 1)); fi
}
assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  if printf '%s\n' "$haystack" | grep -Fq -- "$needle"; then PASS=$((PASS + 1)); else echo "FAIL: $label: missing '$needle' in: $haystack" >&2; FAIL=$((FAIL + 1)); fi
}
assert_not_contains() {
  local haystack="$1" needle="$2" label="$3"
  if printf '%s\n' "$haystack" | grep -Fq -- "$needle"; then echo "FAIL: $label: unexpected '$needle'" >&2; FAIL=$((FAIL + 1)); else PASS=$((PASS + 1)); fi
}

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# Name/fullname/password validation.
check_ok core_validate_username astra
check_ok core_validate_username _svc
check_ok core_validate_username a-b
for u in root Root 'bad name' '-bad' '' 'a:b' 'UPPER'; do check_fail core_validate_username "$u"; done
check_ok core_validate_group_name developers
check_ok core_validate_group_name astra-tui
for g in Root 'bad group' '-group' '' 'g:1'; do check_fail core_validate_group_name "$g"; done
check_ok core_validate_fullname "Astra User"
check_fail core_validate_fullname ""
check_fail core_validate_fullname "Bad: Name"
check_ok core_validate_password "secret1"
check_fail core_validate_password "short"
check_fail core_validate_password "bad:password"
check_fail core_validate_password $'two\nlines'

# Permission-bit helper: group/world-writable detection.
check_fail core_mode_group_or_world_writable 644
check_fail core_mode_group_or_world_writable 640
check_fail core_mode_group_or_world_writable 440
check_fail core_mode_group_or_world_writable 600
check_ok core_mode_group_or_world_writable 664
check_ok core_mode_group_or_world_writable 646
check_ok core_mode_group_or_world_writable 666
check_fail core_mode_group_or_world_writable bad

# Shadow state parser: hash values are never printed.
cat > "$TMP/shadow" <<'EOF'
root:!$6$salt$hash:19000:0:99999:7:::
astra:$6$salt$hash:19000:0:99999:7:::
nopw::19000:0:99999:7:::
star:*:19000:0:99999:7:::
lockedstar:!*:19000:0:99999:7:::
EOF
assert_eq "$(core_shadow_state "$TMP/shadow" root)" "locked" "locked hash"
assert_eq "$(core_shadow_state "$TMP/shadow" astra)" "unlocked" "unlocked hash"
assert_eq "$(core_shadow_state "$TMP/shadow" nopw)" "no-password" "empty field"
assert_eq "$(core_shadow_state "$TMP/shadow" star)" "no-password" "star field"
assert_eq "$(core_shadow_state "$TMP/shadow" lockedstar)" "locked-no-hash" "locked star field"
assert_eq "$(core_shadow_state "$TMP/shadow" missing)" "missing" "missing entry"
state="$(core_shadow_state "$TMP/shadow" astra)"
assert_not_contains "$state" 'hash' "shadow state exposes no hash"

# User/group database audit with consistent fixtures.
cat > "$TMP/passwd.ok" <<'EOF'
root:x:0:0:root:/root:/bin/bash
daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin
astra:x:1000:1000:Astra User:/home/astra:/bin/bash
EOF
cat > "$TMP/group.ok" <<'EOF'
root:x:0:
daemon:x:1:
astra:x:1000:
sudo:x:27:astra
astra-tui:x:998:astra
EOF
cat > "$TMP/shadow.ok" <<'EOF'
root:!$6$x$y:19000:0:99999:7:::
daemon:*:19000:0:99999:7:::
astra:$6$a$b:19000:0:99999:7:::
EOF
out="$(core_userdb_audit "$TMP/passwd.ok" "$TMP/group.ok" "$TMP/shadow.ok")"
assert_eq "$out" "" "consistent userdb has no issues"

# Broken userdb: duplicate name, second UID 0, missing primary group, orphan member,
# missing shadow entry and shadow entry for unknown user.
cat > "$TMP/passwd.bad" <<'EOF'
root:x:0:0:root:/root:/bin/bash
rooted:x:0:0:second root:/root:/bin/bash
dupe:x:1000:1000:One:/home/dupe:/bin/bash
dupe:x:1001:1001:Two:/home/dupe2:/bin/bash
orphan:x:1002:4242:Missing group:/home/orphan:/bin/bash
EOF
cat > "$TMP/group.bad" <<'EOF'
root:x:0:
dupe:x:1000:
ghost:x:1001:ghostuser
EOF
cat > "$TMP/shadow.bad" <<'EOF'
root:$6$a$b:19000:0:99999:7:::
dupe::19000:0:99999:7:::
extra:$6$c$d:19000:0:99999:7:::
EOF
out="$(core_userdb_audit "$TMP/passwd.bad" "$TMP/group.bad" "$TMP/shadow.bad")"
assert_contains "$out" "FAIL duplicate username dupe" "duplicate username detected"
assert_contains "$out" "FAIL multiple UID 0 accounts" "multiple UID 0 detected"
assert_contains "$out" "FAIL account orphan has missing primary group GID 4242" "missing primary group detected"
assert_contains "$out" "WARN group membership references unknown user ghostuser" "orphan group member detected"
assert_contains "$out" "WARN account orphan has no shadow entry" "missing shadow entry detected"
assert_contains "$out" "WARN shadow entry for unknown user extra" "orphan shadow entry detected"
assert_contains "$out" "WARN account dupe has an empty password field" "empty password detected"

# Missing files are reported rather than crashing.
out="$(core_userdb_audit "$TMP/no-passwd" "$TMP/no-group")"
assert_contains "$out" "FAIL group database is missing or unreadable" "missing group file"
assert_contains "$out" "FAIL passwd database is missing or unreadable" "missing passwd file"

# fstab syntax audit.
cat > "$TMP/fstab.ok" <<'EOF'
# comment
UUID=11111111-2222-3333-4444-555555555555 / ext4 errors=remount-ro 0 1
UUID=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee /boot/efi vfat umask=0077 0 2
EOF
assert_eq "$(core_fstab_audit "$TMP/fstab.ok")" "" "valid fstab has no issues"
cat > "$TMP/fstab.bad" <<'EOF'
UUID=abc / ext4 defaults 0 1
relative ext4 defaults 0 0
UUID=def / ext4 defaults 0 1
UUID=ghi / ext4 defaults 0 1
broken line
UUID=jkl /swap ext4 defaults x 2
EOF
out="$(core_fstab_audit "$TMP/fstab.bad")"
assert_contains "$out" "FAIL fstab line 2 mountpoint is not absolute" "relative mountpoint detected"
assert_contains "$out" "FAIL duplicate fstab mountpoint /" "duplicate mountpoint detected"
assert_contains "$out" "FAIL fstab line 5 has fewer than 4 fields" "short fstab line detected"
assert_contains "$out" "FAIL fstab line 6 dump field is not numeric" "non-numeric dump field detected"

# GRUB configuration reference audit.
cat > "$TMP/grub.ok" <<'EOF'
menuentry 'Astra OS' {
  search --no-floppy --fs-uuid --set=root 11111111-2222-3333-4444-555555555555
  linux /boot/vmlinuz-6.12 root=UUID=11111111-2222-3333-4444-555555555555 ro
  initrd /boot/initrd.img-6.12
}
EOF
assert_eq "$(core_grub_audit "$TMP/grub.ok" 11111111-2222-3333-4444-555555555555)" "" "valid grub config"
out="$(core_grub_audit "$TMP/grub.ok" deadbeef-0000)"
assert_contains "$out" "FAIL grub.cfg does not reference root UUID deadbeef-0000" "missing root UUID detected"
: > "$TMP/empty"
assert_contains "$(core_grub_audit "$TMP/empty" abc)" "FAIL grub.cfg is missing or empty" "empty grub config detected"
printf 'menuentry x {\n linux /vmlinuz\n}\n' > "$TMP/grub.bad"
out="$(core_grub_audit "$TMP/grub.bad" "")"
assert_contains "$out" "FAIL grub.cfg does not reference a Linux kernel" "missing kernel marker detected"
assert_contains "$out" "FAIL grub.cfg does not reference an initramfs" "missing initrd marker detected"

# Lock helper: free then held via a real flock.
LOCKFILE="$TMP/test.lock"
: > "$LOCKFILE"
check_fail core_lock_file_busy "$LOCKFILE"
exec 8>>"$LOCKFILE"
flock -n 8
check_ok core_lock_file_busy "$LOCKFILE"
flock -u 8
exec 8>&-
check_fail core_lock_file_busy "$LOCKFILE"
check_fail core_lock_file_busy "$TMP/missing.lock"

# GRUB recovery entry generator (executed against a fake root via env prefix).
RECOVERY_SCRIPT="$ROOT/packages/astra-base-files/rootfs/etc/grub.d/41_astra_recovery"
FAKE="$TMP/root"
mkdir -p "$FAKE/etc/default" "$FAKE/boot"
cat > "$FAKE/etc/fstab" <<'EOF'
UUID=11111111-2222-3333-4444-555555555555 / ext4 errors=remount-ro 0 1
EOF
cat > "$FAKE/etc/default/grub" <<'EOF'
GRUB_CMDLINE_LINUX_DEFAULT="quiet console=tty0 console=ttyS0,115200n8"
EOF
printf 'kernel-image\n' > "$FAKE/boot/vmlinuz-6.12.1"
printf 'initramfs-image\n' > "$FAKE/boot/initrd.img-6.12.1"
out="$(ASTRA_GRUB_ROOT="$FAKE" sh "$RECOVERY_SCRIPT")"
assert_contains "$out" "menuentry 'Astra OS (recovery shell - single user, no password)'" "recovery menuentry title"
assert_contains "$out" "search --no-floppy --fs-uuid --set=root 11111111-2222-3333-4444-555555555555" "recovery search UUID"
assert_contains "$out" "linux /boot/vmlinuz-6.12.1 root=UUID=11111111-2222-3333-4444-555555555555 console=tty0 console=ttyS0,115200n8 rw init=/bin/bash" "recovery kernel line"
assert_contains "$out" "initrd /boot/initrd.img-6.12.1" "recovery initrd line"
assert_not_contains "$out" "quiet" "recovery entry is not quiet"
rm -f "$FAKE/boot/initrd.img-6.12.1"
out="$(ASTRA_GRUB_ROOT="$FAKE" sh "$RECOVERY_SCRIPT")"
assert_eq "$out" "" "recovery entry skipped when kernel/initramfs pair is missing"
rm -f "$FAKE/etc/fstab"
out="$(ASTRA_GRUB_ROOT="$FAKE" sh "$RECOVERY_SCRIPT")"
assert_eq "$out" "" "recovery entry skipped without fstab"

# Additional mode helpers and account database metadata audit.
check_ok core_mode_world_readable 644
check_ok core_mode_world_readable 604
check_fail core_mode_world_readable 640
check_fail core_mode_world_readable 600
check_fail core_mode_world_readable bad
check_ok core_mode_private 600
check_ok core_mode_private 700
check_fail core_mode_private 640
check_fail core_mode_private 644
out="$(core_account_metadata_audit passwd 0 0 644 42)"
assert_eq "$out" "" "valid passwd metadata"
out="$(core_account_metadata_audit passwd 1000 999 666 42)"
assert_contains "$out" "FAIL passwd is not owned by root" "passwd ownership detected"
assert_contains "$out" "FAIL passwd group is not root" "passwd group detected"
assert_contains "$out" "FAIL passwd is group- or world-writable" "passwd writable detected"
out="$(core_account_metadata_audit shadow 0 42 640 42)"
assert_eq "$out" "" "shadow owned by shadow group mode 640"
out="$(core_account_metadata_audit shadow 0 0 644 42)"
assert_contains "$out" "FAIL shadow is world-readable" "shadow world-readable detected"
out="$(core_account_metadata_audit gshadow 0 7 640 42)"
assert_contains "$out" "FAIL gshadow group is neither root nor shadow" "gshadow wrong group detected"
out="$(core_account_metadata_audit group 0 0 bad 42)"
assert_contains "$out" "FAIL group has an invalid mode" "invalid mode detected"

# Extended fstab validation: types, options, identifiers and mountpoints.
cat > "$TMP/fstab.extended" <<'EOF'
/dev/sda1 / ext4 defaults 0 1
UUID= / ext4 defaults 0 1
LABEL= data relativenotfs defaults 0 1
UUID=abc /mnt/../bad ext4 defaults 0 1
UUID=dec /mnt/dup ext4 defaults,rw,ro 0 1
UUID=dec /mnt/dup ext4 defaults 0 1
UUID=def /mnt/space ext4 defaults,defaults 0
EOF
out="$(core_fstab_audit "$TMP/fstab.extended")"
assert_contains "$out" "WARN fstab line 1 uses an unstable kernel device path /dev/sda1" "unstable device path warning"
assert_contains "$out" "FAIL fstab line 2 has an empty filesystem identifier" "empty identifier detected"
assert_contains "$out" "FAIL fstab line 3 has unsupported filesystem type: relativenotfs" "unsupported filesystem type detected"
assert_contains "$out" "FAIL fstab line 4 mountpoint contains a .. component" "dotdot mountpoint detected"
assert_contains "$out" "FAIL fstab line 5 has conflicting ro and rw options" "conflicting ro/rw detected"
assert_contains "$out" "FAIL duplicate fstab mountpoint /mnt/dup" "duplicate mountpoint detected"
assert_contains "$out" "WARN fstab line 6 repeats source UUID=dec" "repeated source warning"
assert_contains "$out" "FAIL fstab line 7 has fewer than 6 fields" "missing pass field detected"
assert_contains "$out" "WARN fstab line 7 repeats mount option defaults" "duplicate option warning"
printf 'UUID=x /mnt ext4 defaults,bad!token 0 1\n' > "$TMP/fstab.token"
out="$(core_fstab_audit "$TMP/fstab.token")"
assert_contains "$out" "FAIL fstab line 1 has invalid mount option token: bad!token" "invalid option token detected"
printf 'UUID=x /mnt wrongfs ext4 defaults 0 1\n' > "$TMP/fstab.shift"
out="$(core_fstab_audit "$TMP/fstab.shift")"
assert_contains "$out" "FAIL fstab line 1 has unsupported filesystem type: wrongfs" "unsupported filesystem type detected"
assert_contains "$out" "FAIL fstab line 1 dump field is not numeric" "shifted dump field detected"

# Single-entry audit and rendering helpers.
out="$(core_fstab_entry_audit "UUID=abc /mnt ext4 defaults 0 2")"
assert_eq "$out" "" "valid fstab entry audit"
out="$(core_fstab_entry_audit "# comment")"
assert_contains "$out" "FAIL entry is empty or a comment" "comment entry rejected"
out="$(core_fstab_entry_audit "UUID=abc /mnt ext4 defaults 0 1"$'\t')"
assert_contains "$out" "FAIL entry contains control characters" "control character entry rejected"
cat > "$TMP/fstab.render" <<'EOF'
# keep comment
UUID=root / ext4 errors=remount-ro 0 1
EOF
out="$(core_fstab_render_add "$TMP/fstab.render" "UUID=data /mnt ext4 defaults 0 2")"
assert_contains "$out" "# keep comment" "render add keeps comments"
assert_contains "$out" "UUID=data /mnt ext4 defaults 0 2" "render add appends entry"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "3" "render add line count"
out="$(core_fstab_render_remove "$TMP/fstab.render" /)"
assert_not_contains "$out" "UUID=root" "render remove drops entry"
assert_contains "$out" "# keep comment" "render remove keeps comments"
check_fail core_fstab_render_remove "$TMP/fstab.render" /missing

# Filesystem checker selection and argument mapping.
assert_eq "$(core_fsck_tool_for ext4)" "e2fsck" "ext4 checker"
assert_eq "$(core_fsck_tool_for vfat)" "fsck.vfat" "vfat checker"
assert_eq "$(core_fsck_tool_for xfs)" "xfs_repair" "xfs checker"
assert_eq "$(core_fsck_tool_for btrfs)" "btrfs" "btrfs checker"
check_fail core_fsck_tool_for ntfs
assert_eq "$(core_fsck_repair_args ext4)" "-f -y" "ext repair args"
assert_eq "$(core_fsck_repair_args vfat)" "-a" "vfat repair args"
assert_eq "$(core_fsck_repair_args xfs)" "" "xfs repair args"
assert_eq "$(core_fsck_repair_args btrfs)" "check --repair" "btrfs repair args"
assert_eq "$(core_fsck_diagnostic_args ext4 1)" "-n" "mounted ext diagnostic args"
assert_eq "$(core_fsck_diagnostic_args ext4 0)" "-f -n" "unmounted ext diagnostic args"
assert_eq "$(core_fsck_diagnostic_args vfat 0)" "-n" "vfat diagnostic args"
assert_eq "$(core_fsck_diagnostic_args xfs 0)" "-n" "xfs diagnostic args"
assert_eq "$(core_fsck_diagnostic_args btrfs 0)" "check --readonly" "btrfs diagnostic args"
check_fail core_fsck_diagnostic_args ntfs 0

# Partitioned free-space parsing and partition path helper.
cat > "$TMP/parted.out" <<'EOF'
BYT;
/dev/vdb:2048MiB:scsi:512:512:gpt:QEMU HARDDISK:;
1:1.00MiB:401.00MiB:400.00MiB:ext4:astra-linux:;
1:401.00MiB:529.00MiB:128.00MiB:free;
EOF
assert_eq "$(core_parted_largest_free < "$TMP/parted.out")" "401.00 529.00 128.00" "largest free region parsed"
assert_eq "$(core_parted_largest_free < /dev/null)" "" "no free region"
assert_eq "$(core_partition_path /dev/vdb 1)" "/dev/vdb1" "partition path standard"
assert_eq "$(core_partition_path /dev/nvme0n1 2)" "/dev/nvme0n1p2" "partition path nvme"
assert_eq "$(core_partition_path /dev/mmcblk0 3)" "/dev/mmcblk0p3" "partition path mmc"

# Cycle 7 pure helpers: LVM names/mappers, LUKS keyslots, partition types,
# mdstat summary and separate-/boot GRUB recovery entries.
for n in astra astra-root my.vg+1 a_b; do check_ok core_lvm_name_valid "$n"; done
for n in '' -bad 'bad name' 'a/b' 'a:b' ".$(printf 'x%.0s' $(seq 1 128))"; do check_fail core_lvm_name_valid "$n"; done
assert_eq "$(core_lvm_mapper_path astra root)" "/dev/mapper/astra-root" "LVM mapper path"
assert_eq "$(core_lvm_mapper_path my-vg my-lv)" "/dev/mapper/my--vg-my--lv" "LVM mapper path escapes hyphens"
cat > "$TMP/luks2.dump" <<'EOF'
LUKS header information
Version:       	2
Epoch:         	3
UUID:          	11111111-2222-3333-4444-555555555555
Keyslots:
  0: luks2
	Key:        512 bits
	PBKDF:      argon2id
  2: luks2
	Key:        512 bits
Tokens:
Digest:        	1
EOF
assert_eq "$(core_luks_active_slots < "$TMP/luks2.dump" | tr '\n' ' ')" "0 2 " "LUKS2 active keyslots"
assert_eq "$(core_luks_keyslot_count < "$TMP/luks2.dump")" "2" "LUKS2 keyslot count"
cat > "$TMP/luks1.dump" <<'EOF'
LUKS header information for /dev/vdb
Version:        1
Key Slot 0: ENABLED
Key Slot 1: DISABLED
Key Slot 2: ENABLED
EOF
assert_eq "$(core_luks_active_slots < "$TMP/luks1.dump" | tr '\n' ' ')" "0 2 " "LUKS1 active keyslots"
assert_eq "$(core_luks_keyslot_count < "$TMP/luks1.dump")" "2" "LUKS1 keyslot count"
check_ok core_partition_type_valid gpt 0FC63DAF-8483-4772-8E79-3D69D8477DE4
check_fail core_partition_type_valid gpt 83
check_ok core_partition_type_valid msdos 83
check_fail core_partition_type_valid msdos 830
check_fail core_partition_type_valid msdos zz
cat > "$TMP/mdstat.ok" <<'EOF'
Personalities : [raid1]
md0 : active raid1 vdb1[0] vdc1[1]
      1046528 blocks super 1.2 [2/2] [UU]
      bitmap: 0/1 pages [0KB], 65536KB chunk

unused devices: <none>
EOF
assert_eq "$(core_mdstat_summary < "$TMP/mdstat.ok")" "md0 state=active level=raid1 members=2/2 status=UU health=ok" "healthy mdstat summary"
cat > "$TMP/mdstat.degraded" <<'EOF'
Personalities : [raid1]
md1 : active raid1 vdb2[0](F) vdc2[1]
      1046528 blocks super 1.2 [2/1] [U_]
      [====>................]  recovery = 22.0% (230400/1046528) finish=0.5min speed=26000K/sec
EOF
out="$(core_mdstat_summary < "$TMP/mdstat.degraded")"
assert_contains "$out" "md1 state=active level=raid1 members=2/1 status=U_ health=degraded" "degraded mdstat summary"
FAKE2="$TMP/root-separate-boot"
mkdir -p "$FAKE2/etc/default" "$FAKE2/boot"
cat > "$FAKE2/etc/fstab" <<'EOF'
UUID=11111111-2222-3333-4444-555555555555 / ext4 errors=remount-ro 0 1
UUID=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee /boot ext4 errors=remount-ro 0 2
EOF
cat > "$FAKE2/etc/default/grub" <<'EOF'
GRUB_CMDLINE_LINUX_DEFAULT="quiet console=ttyS0,115200n8"
EOF
printf 'kernel-image\n' > "$FAKE2/boot/vmlinuz-6.12.1"
printf 'initramfs-image\n' > "$FAKE2/boot/initrd.img-6.12.1"
out="$(ASTRA_GRUB_ROOT="$FAKE2" sh "$RECOVERY_SCRIPT")"
assert_contains "$out" "search --no-floppy --fs-uuid --set=root aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" "separate /boot recovery searches boot UUID"
assert_contains "$out" "linux /vmlinuz-6.12.1 root=UUID=11111111-2222-3333-4444-555555555555 " "separate /boot recovery keeps root UUID on kernel cmdline"
assert_contains "$out" "initrd /initrd.img-6.12.1" "separate /boot recovery initrd path"

echo "test-core: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
