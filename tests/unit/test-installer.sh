#!/bin/bash
# Unit tests for the pure installer helper functions.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/packages/astra-installer/rootfs/usr/lib/astra/installer-lib.sh"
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

# validate_username
for u in astra root2 _svc a-b user.name; do :; done
check_ok validate_username astra
check_ok validate_username root2
check_ok validate_username _svc
check_ok validate_username a-b
for u in root Root 'bad name' '-bad' '' 'a:b' 'toolongusername01234567890123456789012345' 'UPPER'; do
  check_fail validate_username "$u"
done

# validate_hostname
check_ok validate_hostname astra
check_ok validate_hostname astra-box-01
check_fail validate_hostname localhost
check_fail validate_hostname -bad
check_fail validate_hostname bad-
check_fail validate_hostname bad_name
check_fail validate_hostname ''
check_fail validate_hostname "$(printf 'a%.0s' $(seq 1 64))"

# validate_password
check_ok validate_password astra-test
check_fail validate_password short
check_fail validate_password $'line\nbreak'
check_fail validate_password ''

# validate_fullname
check_ok validate_fullname "Astra User"
check_fail validate_fullname ""
check_fail validate_fullname "Bad: Name"
check_fail validate_fullname $'line\nbreak'

# Whole-disk type guard: LVs/partitions/crypt devices are not disk targets.
check_ok is_whole_disk_type disk
for t in part lvm crypt raid1 loop ""; do check_fail is_whole_disk_type "$t"; done

# part_path
assert_eq "$(part_path /dev/sda 2)" "/dev/sda2" "sda partition path"
assert_eq "$(part_path /dev/vda 1)" "/dev/vda1" "vda partition path"
assert_eq "$(part_path /dev/nvme0n1 3)" "/dev/nvme0n1p3" "nvme partition path"
assert_eq "$(part_path /dev/mmcblk0 1)" "/dev/mmcblk0p1" "mmc partition path"

# largest_free_region with real parted machine-format examples.
FIXTURE='BYT;
/dev/vda:8192MiB:scsi:512:512:gpt:Virtio Block Device:;
1:1.00MiB:513MiB:512MiB:fat32:ESP:boot, esp;
2:513MiB:4096MiB:3583MiB:ext4:oldroot:;
1:4096MiB:8192MiB:4096MiB:free;
'
assert_eq "$(printf '%s' "$FIXTURE" | largest_free_region)" "4096 8192 4096" "largest free region on GPT fixture"
assert_eq "$(printf '%s' "$FIXTURE" | esp_partition_number_from_parted)" "1" "ESP partition number from parted fixture"
assert_eq "$(printf '%s\n' 'BYT;' '/dev/vda:8192MiB:scsi:512:512:gpt:Disk:;' '1:1.00MiB:513MiB:512MiB:fat32:ESP:boot, esp;' | esp_partition_number_from_parted)" "1" "ESP partition number with boot flag"
assert_eq "$(printf '%s\n' 'BYT;' '/dev/vda:8192MiB:scsi:512:512:gpt:Disk:;' '1:1.00MiB:513MiB:512MiB:ext4:ESP:boot, esp;' | esp_partition_number_from_parted)" "" "ext4 partition without FAT is not an ESP"
assert_eq "$(printf '%s\n' 'BYT;' '/dev/vda:8192MiB:scsi:512:512:gpt:Disk:;' '1:1.00MiB:513MiB:512MiB:fat32:ESP:boot;' | esp_partition_number_from_parted)" "" "FAT partition without esp flag is not an ESP"
FIXTURE2='BYT;
/dev/sda:100000MiB:scsi:512:512:msdos:ATA Disk:;
1:1.00MiB:20000MiB:19999MiB:ntfs:primary:;
1:20000MiB:30000MiB:10000MiB:free;
2:30000MiB:90000MiB:60000MiB:ext4:primary:;
2:90000MiB:100000MiB:10000MiB:free;
'
# Tie on size: the first region (20000-30000) is taken.
assert_eq "$(printf '%s' "$FIXTURE2" | largest_free_region)" "20000 30000 10000" "free region selection with two holes"
assert_eq "$(printf 'BYT;\n/dev/sda:100MiB:scsi:512:512:gpt:Disk:;\n' | largest_free_region)" "" "no free region"

# size_at_least
check_ok size_at_least 3072 3072
check_ok size_at_least 4096.5 3072
check_fail size_at_least 2048 3072
check_fail size_at_least "" 3072

# required_space_mib: source + margin, respecting the minimum floor
assert_eq "$(required_space_mib 1000 512 3072)" "3072" "required space uses minimum floor"
assert_eq "$(required_space_mib 4096 512 3072)" "4608" "required space adds margin to source"
assert_eq "$(required_space_mib "" 0 4096)" "4096" "required space handles empty source"
assert_eq "$(required_space_mib 2048.4 512.2 1024)" "2561" "required space rounds MiB"

# read_password_file: first line only, CR stripped, empty/unreadable fail.
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
printf 'secret-pass\nsecond-line\n' > "$TMP/pw"
assert_eq "$(read_password_file "$TMP/pw")" "secret-pass" "password file reads first line"
printf 'with-cr\r\n' > "$TMP/pw-cr"
assert_eq "$(read_password_file "$TMP/pw-cr")" "with-cr" "password file strips trailing CR"
: > "$TMP/pw-empty"
check_fail read_password_file "$TMP/pw-empty"
check_fail read_password_file "$TMP/missing"
# Password content with spaces and shell metacharacters stays intact.
printf 'a b$c#d\n' > "$TMP/pw-special"
assert_eq "$(read_password_file "$TMP/pw-special")" 'a b$c#d' "password file preserves special characters"

# partition_table_type using a mocked parted.
cat > "$TMP/parted" <<'EOF'
#!/bin/sh
printf 'BYT;\n/dev/vda:8192MiB:scsi:512:512:gpt:Virtio Block Device:;\n'
EOF
chmod +x "$TMP/parted"
assert_eq "$(PATH="$TMP:$PATH" partition_table_type /dev/vda)" "gpt" "partition table type via parted"

# Storage layout helpers and key-file permission validation.
for layout in standard lvm luks luks-lvm; do check_ok validate_storage_layout "$layout"; done
for layout in '' bogus raid; do check_fail validate_storage_layout "$layout"; done
check_fail storage_layout_separate_boot standard
for layout in lvm luks luks-lvm; do check_ok storage_layout_separate_boot "$layout"; done
for layout in standard luks; do check_fail storage_layout_uses_lvm "$layout"; done
for layout in lvm luks-lvm; do check_ok storage_layout_uses_lvm "$layout"; done
for layout in standard lvm; do check_fail storage_layout_uses_luks "$layout"; done
for layout in luks luks-lvm; do check_ok storage_layout_uses_luks "$layout"; done
assert_eq "$(luks_crypttab_entry cryptroot 11111111-2222-3333-4444-555555555555)" \
  "cryptroot UUID=11111111-2222-3333-4444-555555555555 none luks,initramfs" "crypttab entry rendering"
check_fail luks_crypttab_entry Bad/Name 11111111-2222-3333-4444-555555555555
check_fail luks_crypttab_entry cryptroot not-a-uuid
printf 'luks-passphrase\n' > "$TMP/key-600"; chmod 600 "$TMP/key-600"
printf 'luks-passphrase\n' > "$TMP/key-400"; chmod 400 "$TMP/key-400"
printf 'luks-passphrase\n' > "$TMP/key-644"; chmod 644 "$TMP/key-644"
printf 'luks-passphrase\n' > "$TMP/key-666"; chmod 666 "$TMP/key-666"
printf 'luks-passphrase\n' > "$TMP/key-660"; chmod 660 "$TMP/key-660"
: > "$TMP/key-empty"; chmod 600 "$TMP/key-empty"
assert_eq "$(key_file_permission_issue "$TMP/key-600")" "" "0600 key file is clean"
assert_eq "$(key_file_permission_issue "$TMP/key-400")" "" "0400 key file is clean"
assert_eq "$(key_file_permission_issue "$TMP/key-644")" "readable-by-group-or-other" "0644 key file warning"
assert_eq "$(key_file_permission_issue "$TMP/key-666")" "world-writable" "0666 key file rejected"
assert_eq "$(key_file_permission_issue "$TMP/key-660")" "group-writable" "0660 key file rejected"
assert_eq "$(key_file_permission_issue "$TMP/key-empty")" "empty" "empty key file rejected"
assert_eq "$(key_file_permission_issue "$TMP/missing-key")" "not-a-regular-file" "missing key file rejected"

echo "test-installer: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
