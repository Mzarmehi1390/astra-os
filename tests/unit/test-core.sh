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

echo "test-core: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
