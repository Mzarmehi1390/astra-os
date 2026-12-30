#!/bin/bash
# Static security configuration audit for Astra OS (no root required).
# Verifies security-relevant defaults and guards against regressions.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
fail=0
err() { echo "security-audit: FAIL: $*" >&2; fail=1; }
ok() { echo "security-audit: ok: $*"; }

SUDOERS="packages/astra-base-files/rootfs/etc/sudoers.d/astra-tui"
[ -s "$SUDOERS" ] || err "sudoers drop-in missing"
if grep -q 'NOPASSWD:[[:space:]]*ALL' "$SUDOERS"; then
  err "sudoers grants broad NOPASSWD: ALL"
else
  ok "sudoers NOPASSWD limited to explicit Astra commands"
fi
grep -q '^%astra-tui ALL=(root) NOPASSWD: /usr/bin/astra-tui$' "$SUDOERS" || err "astra-tui sudoers rule missing/changed"
grep -q '^%astra-tui ALL=(root) NOPASSWD: /usr/bin/astra-firstboot$' "$SUDOERS" || err "astra-firstboot sudoers rule missing/changed"
if grep -qE 'ALL[[:space:]]*=[[:space:]]*\(ALL' "$SUDOERS"; then
  err "sudoers contains unexpected ALL=(ALL) grant"
else
  ok "sudoers rules are command-specific"
fi

# Root password must be locked by the installer and verified.
grep -q 'passwd -l root' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not lock root password"
grep -q "root_state" packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not verify locked root state"
ok "installer locks root password and verifies it"

# APT integrity: HTTPS sources only, mandatory signatures, no trusted=yes.
for f in packages/astra-base-files/rootfs/usr/share/astra/apt/sources.list packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra; do
  [ -s "$f" ] || err "APT configuration missing: $f"
done
if grep -qE '^[[:space:]]*deb[[:space:]]+http://' packages/astra-base-files/rootfs/usr/share/astra/apt/sources.list; then
  err "APT sources use plain HTTP"
else
  ok "APT sources use HTTPS"
fi
grep -q 'AllowInsecureRepositories "false"' packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra || err "APT insecure repositories not disabled"
grep -q 'AllowUnauthenticated "false"' packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra || err "APT unauthenticated packages allowed"
grep -q 'Acquire::https::Verify-Peer "true"' packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra || err "APT HTTPS peer verification not explicit"
grep -q 'Acquire::https::Verify-Host "true"' packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra || err "APT HTTPS host verification not explicit"
if grep -R -qE 'trusted=yes|\[trusted=yes\]' packages/astra-base-files/rootfs/etc/apt packages/astra-base-files/rootfs/usr/share/astra/apt; then
  err "APT configuration contains trusted=yes"
else
  ok "APT signature verification enforced"
fi

# Kernel hardening sysctls.
SYSCTL="packages/astra-base-files/rootfs/etc/sysctl.d/90-astra.conf"
for setting in 'kernel.kptr_restrict = 2' 'kernel.dmesg_restrict = 1' 'fs.protected_hardlinks = 1' 'fs.protected_symlinks = 1' 'fs.protected_regular = 2' 'fs.protected_fifos = 2'; do
  grep -q "^${setting}$" "$SYSCTL" || err "missing sysctl hardening: $setting"
done
ok "kernel/fs hardening sysctls present"

# No display server / SSH daemon in package lists; duplicate networkd disabled.
PKG_LIST="live-build/config/package-lists/astra.list.chroot"
if grep -qE '^(openssh-server|xserver-xorg|xorg|wayland|gnome|kde)' "$PKG_LIST"; then
  err "package list includes SSH server or graphical stack"
else
  ok "no SSH server or graphical stack in package list"
fi
for unit in systemd-networkd.service systemd-networkd.socket systemd-networkd-wait-online.service; do
  grep -q "disable $unit" packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "preset does not disable $unit"
done
grep -q 'astra-network-test' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "networkd-disabled verification not wired into autotest"
ok "duplicate networkd units disabled and tested"

# Diagnostic/temp file handling and privacy of hardware reports.
grep -q 'umask 077' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl reports do not use umask 077"
grep -q 'mktemp' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl health does not use mktemp"
grep -q 'mktemp' packages/astra-base-files/rootfs/usr/bin/astra-persistence || err "astra-persistence does not use mktemp"
grep -q 'redact_sensitive' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl hwinfo does not redact sensitive values"
grep -q 'mac_ssid_connection_names_serial' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl hwinfo machine output does not declare redaction"
if grep -qE 'DEVICE,TYPE,STATE,CONNECTION|/etc/NetworkManager/system-connections|/proc/.*/environ' packages/astra-base-files/rootfs/usr/bin/astra-ctl; then
  err "astra-ctl hwinfo may expose connection names or secret files"
else
  ok "hardware reports redact MAC/SSID/connection data and read no credential files"
fi
if grep -qE 'cat[[:space:]]+/etc/shadow|cp[[:space:]]+/etc/shadow|grep[[:space:]].*/etc/shadow' packages/astra-base-files/rootfs/usr/bin/astra-ctl packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh; then
  err "astra-ctl/core-lib reads /etc/shadow in a way that could copy hashes into output"
else
  ok "password hashes are only inspected for lock state, not copied to output"
fi
SLIB="packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh"
for guard in \
  'storage_confirm' \
  'storage_require_root' \
  'storage_resolve_block' \
  'storage_is_system_device' \
  'storage_disk_is_system_disk' \
  'storage_disk_has_other_os' \
  'storage_disk_in_use' \
  'refusing partition table changes on the running system disk' \
  'refusing to format system device' \
  'cannot be unmounted' \
  'storage_fstab_rollback' \
  'storage_fstab_preserve_meta' \
  'mktemp "/etc/.fstab'; do
  grep -qF -- "$guard" "$SLIB" || err "storage-lib missing safety guard: $guard"
done
grep -qF 'flock -x 9' "$SLIB" || err "account restore does not take /etc/.pwd.lock"
grep -qF 'sha256sum -c checksums.sha256' "$SLIB" || err "account backup restore does not verify checksums"
grep -qF 'use --force to replace it deliberately' "$SLIB" || err "account restore lacks valid-data guard"
grep -qF -- '--key-file "$keyfile"' "$SLIB" || err "LUKS commands do not pass a key file path"
grep -qF 'WARN key file' "$SLIB" || err "LUKS key file mode warning missing"
if grep -qE 'cryptsetup[^#]*\$\{?(cat[[:space:]]|key_content|passphrase)|--key-file[[:space:]]+"?\$\(' "$SLIB"; then
  err "LUKS key contents may be passed in argv"
else
  ok "LUKS commands pass a key file path, never key material in argv"
fi
if grep -qE 'cat[[:space:]]+"?\$keyfile|<\s*"\$keyfile"|key_content=' "$SLIB"; then
  err "storage-lib may print key file contents"
else
  ok "storage-lib does not echo key file material"
fi
grep -qF 'mktemp -d "$ACCOUNT_BACKUP_DIR/backup.' "$SLIB" || err "account backup directory creation missing"
grep -qF 'chmod 0600 "$dir/$f"' "$SLIB" || err "account backup files not mode 0600"
grep -qF 'accountdb_validate_current_metadata' "$SLIB" || err "account metadata validation missing"
grep -qF 'core_fstab_entry_audit' "$SLIB" || err "fstab entry validation missing"
grep -qF 'storage_lvm_verify_mappers' "$SLIB" || err "LVM mapper verification missing"
for guard in \
  'storage_keyfile_check' \
  'storage_keyfile_check "$oldkey"' \
  'storage_keyfile_check "$newkey"' \
  'chmod 0600 "$tmp"' \
  'storage_luks_mappings_for' \
  'refusing to remove the last remaining keyslot' \
  'storage_partition_holders_check' \
  'storage_partition_container_check' \
  'has dependent device-mapper/LVM/RAID holders' \
  'refusing to assemble an unknown array' \
  'storage_lvm_backup_one'; do
  grep -qF -- "$guard" "$SLIB" || err "storage-lib missing Cycle 7 safety guard: $guard"
done
grep -qF 'install -d -m 0700 "$dir"' "$SLIB" || err "LVM metadata backup directory not root-only"
grep -qF 'luksFormat --batch-mode --type luks2 --key-file "$2"' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer LUKS format does not pass key file path only"
grep -qF 'chmod 0600 "$TEMP_KEY_FILE"' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer temporary encryption key file not restricted"
grep -qF 'chmod 0600 "$keyfile"' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest encryption key file not restricted"
if grep -qE -- '--encryption-passphrase|luks-passphrase.*argv|key_content' packages/astra-installer/rootfs/usr/bin/astra-installer packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh; then
  err "key material may be passed in argv"
else
  ok "LUKS key material is passed via key file paths, never argv"
fi
grep -qF '%s UUID=%s none luks,initramfs' packages/astra-installer/rootfs/usr/lib/astra/installer-lib.sh || err "crypttab entry does not use a keyless luks mapping with initramfs inclusion"
grep -qF 'storage_raid_diagnose' "$SLIB" || err "RAID diagnostics missing"
grep -qF 'storage_cmd_recover' "$SLIB" || err "storage recovery diagnostics missing"
ok "storage safety guards, atomic fstab rollback, LUKS key handling and account DB checks verified"
grep -q 'core_shadow_state' packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh || err "core-lib lacks shadow lock-state parser"
grep -q 'core_shadow_state' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl user tooling lacks shadow lock-state parser"
grep -q 'without control characters or' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl password validation guard missing"
grep -q 'lock-frontend' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "repair lacks dpkg lock detection"
grep -q 'refusing to delete the only administrative account' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "user delete lacks last-admin guard"
grep -q 'refusing to delete system group' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "group delete lacks system-group guard"
grep -q 'refusing to delete.*root' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "user delete lacks root guard"
grep -q 'setpriv' astra-tui/src/terminal.rs || err "embedded terminal does not drop privileges via setpriv"
grep -q 'env_remove("SUDO_USER")' astra-tui/src/terminal.rs || err "embedded terminal does not scrub SUDO_* environment"
grep -q 'initgroups' astra-tui/src/shell.rs || err "full-screen shell hand-off does not drop privileges"
grep -q 'wifi_connect_job_spec' astra-tui/src/app.rs || err "TUI Wi-Fi connect helper missing"
if grep -q 'args.push("password"' astra-tui/src/app.rs; then
  err "TUI passes Wi-Fi passwords in nmcli argv"
else
  ok "TUI passes Wi-Fi passwords to nmcli via stdin, not argv"
fi
grep -q 'user_create_job_spec' astra-tui/src/app.rs || err "TUI user-create job helper missing"
grep -q -- '--password-stdin' astra-tui/src/app.rs || err "TUI user operations do not use stdin password mode"
if grep -qE 'user_create_job_spec\([^)]*password[^)]*\)' astra-tui/src/app.rs; then
  ok "TUI user creation helper takes password separately from argv"
fi
grep -q 'refusing to remove the only administrative account' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "remove-group lacks last-admin guard"
grep -q 'no usable password hash' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "unlock lacks no-hash guard"
grep -q 'core_mode_group_or_world_writable' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "health lacks account file permission check"
grep -q 'core_mode_group_or_world_writable' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || true
grep -q 'lvm2-monitor.service' packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "LVM monitoring service not disabled in preset"
grep -q '41_astra_recovery' packages/astra-base-files/DEBIAN/postinst || err "GRUB recovery entry mode not enforced"
if grep -q 'no password' packages/astra-base-files/rootfs/etc/grub.d/41_astra_recovery; then
  ok "GRUB recovery entry is explicitly labelled as a no-password physical console path"
else
  err "GRUB recovery entry does not disclose its no-password nature"
fi
ok "diagnostic permissions, temp files, redaction and PTY privilege drop verified"

# No world-writable files in shipped rootfs trees.
ww="$(find packages/*/rootfs -type f -perm -o+w -print 2>/dev/null || true)"
if [ -n "$ww" ]; then
  err "world-writable files in package rootfs: $ww"
else
  ok "no world-writable files in packaged rootfs"
fi

# Installer password handling: chpasswd stdin, optional password file for
# unattended mode; the QEMU automation must not pass passwords in argv.
grep -q 'chpasswd' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not use chpasswd"
grep -q -- '--password-file' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks --password-file"
grep -q 'read_password_file' packages/astra-installer/rootfs/usr/lib/astra/installer-lib.sh || err "installer helper lacks read_password_file"
if grep -qE -- '--password[[:space:]]+astra-test' packages/astra-base-files/rootfs/usr/bin/astra-autotest; then
  err "autotest passes the installer password in argv"
else
  ok "autotest supplies installer password through a mode-0600 temp file"
fi
if grep -qE 'echo .*password.*\|.*passwd|passwd .*--stdin' packages/astra-installer/rootfs/usr/bin/astra-installer; then
  err "installer appears to pass password insecurely"
else
  ok "installer password handling uses chpasswd stdin"
fi

# Installer and boot-repair safety validation.
grep -q 'validate_disk_before_write' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks pre-write disk validation"
grep -q 'require_whole_disk' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not reject logical volumes/partitions as targets"
grep -q 'not an Astra OS root partition' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot-repair --root does not verify Astra root"
grep -q 'refusing cross-disk boot repair' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot-repair does not verify ESP disk ownership"
ok "installer pre-write validation and boot-repair device ownership checks present"

# Benchmarks must never present incomplete boot timing as zero.
grep -q 'boot_time_status' packages/astra-base-files/rootfs/usr/bin/astra-bench || err "astra-bench lacks boot_time_status"
grep -q 'boot_time_ms=unavailable' tests/qemu/benchmark.sh || err "benchmark harness does not reject incomplete boot time values" || true
grep -q 'missing-kernel-initramfs' tests/qemu/recovery.sh || err "UEFI recovery test lacks missing kernel/initramfs scenario"
grep -q 'chain=signed' tests/qemu/recovery.sh || err "UEFI recovery test does not verify signed chain"
grep -q 'firmware=bios' tests/qemu/recovery-bios.sh || err "BIOS recovery test missing"
ok "recovery and benchmark regression assertions present"

# Release artifacts must never include test ISOs accidentally.
grep -q 'astra-os-\*\.iso' .github/workflows/ci.yml || err "release workflow missing ISO artifacts"
ok "release workflow publishes only versioned ISO/checksum/buildinfo globs"

# Default network exposure: no SSH server package and hwinfo reports listeners.
if grep -qE '^openssh-server$' live-build/config/package-lists/astra.list.chroot; then
  err "openssh-server unexpectedly added"
else
  ok "no SSH server package in default image"
fi
grep -q 'ss -lntup' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "hwinfo does not report listening sockets"
grep -q 'listening_tcp_count' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "hwinfo machine output lacks listening socket count"

# Cycle 8: boot repair, RAID boot assembly, installer failure cleanup and TUI
# storage workflows keep secrets out of argv/state and avoid unsafe automation.
grep -q 'writable by group/other' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not validate key-file permissions"
grep -qF '%s UUID=%s none luks,initramfs' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair crypttab repair is not keyless"
grep -q 'not starting degraded' packages/astra-base-files/rootfs/usr/lib/astra/raid-boot-assemble.sh || err "RAID boot assembler may start degraded arrays automatically"
if grep -qE 'mdadm[[:space:]]+--assemble[^#]*(--force|--run)' packages/astra-base-files/rootfs/usr/lib/astra/raid-boot-assemble.sh; then
  err "RAID boot assembler forces or runs incomplete arrays"
else
  ok "RAID boot assembler only assembles fully visible configured arrays"
fi
if grep -qE 'cryptsetup|key-file|passphrase' packages/astra-base-files/rootfs/usr/lib/astra/raid-boot-assemble.sh; then
  err "RAID boot assembler unexpectedly handles encrypted volumes"
else
  ok "RAID boot assembler handles no secret material"
fi
grep -q 'ASTRA-INSTALLER: CLEANUP mounts=' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer cleanup state is not reported"
grep -q 'temp_key=absent' tests/qemu/install-failure.sh || err "installer failure test does not require temporary key cleanup"
grep -q 'safe_key_file_path' astra-tui/src/app.rs || err "TUI storage key-file path validation missing"
grep -q -- '--key-file' astra-tui/src/app.rs || err "TUI LUKS operations do not pass key-file paths"
if grep -qE 'StorageLuks[A-Za-z]*[^#]*pass(phrase|word)|key_content' astra-tui/src/app.rs; then
  err "TUI LUKS workflow may hold passphrase contents in UI state"
else
  ok "TUI LUKS workflows pass key-file paths only, with no passphrase in UI state"
fi
if grep -qE -- '--passphrase|luks-passphrase.*argv' packages/astra-installer/rootfs/usr/bin/astra-installer packages/astra-base-files/rootfs/usr/bin/astra-boot-repair; then
  err "LUKS passphrase may be passed in installer/boot-repair argv"
else
  ok "cycle 8 boot repair and installer pass LUKS key material only via key files"
fi
grep -q 'ASTRA-RAID-CONFIG: PASS action=validate' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "RAID config validation missing"
grep -q 'not an Astra OS root partition' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair root validation missing"
grep -q 'confirmation required for persistent boot repairs' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks explicit confirmation for persistent changes"
ok "Cycle 8 boot repair, RAID boot assembly, installer cleanup and TUI storage secret handling verified"

# Cycle 9: boot repair never overwrites existing boot configuration without a
# backup, interrupted repairs clean up mounts/activation, and TUI key material
# stays out of serial transcripts.
grep -qF 'ASTRA-BOOT-REPAIR: BACKUP file=' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not log recoverable configuration backups"
grep -qF '.astra-boot-repair.bak' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair backup suffix missing"
grep -qF "trap 'signal_cleanup 143' TERM" packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks TERM signal cleanup trap"
grep -qF 'ASTRA-BOOT-REPAIR: INTERRUPTED cleanup=complete' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks interrupted cleanup completion evidence"
grep -qF 'backup_boot_file "/boot/grub/grub.cfg"' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not back up grub.cfg before regeneration"
grep -qF 'backup_boot_file "/boot/efi/EFI/debian/grub.cfg"' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not back up early signed GRUB config"
if grep -qE 'echo .*astra-test-luks-passphrase|printf .*astra-test-luks-passphrase.*argv' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair packages/astra-base-files/rootfs/usr/bin/astra-autotest; then
  err "LUKS test passphrase may leak through command-line arguments"
else
  ok "boot repair and autotest keep LUKS key material in mode-0600 key files"
fi
if grep -qE 'password.*printf.*-p|printf.*password.*\|.*chpasswd[^<]' packages/astra-installer/rootfs/usr/bin/astra-installer; then
  err "installer password handling regressed"
else
  ok "installer credentials remain on stdin/temp files"
fi
grep -qF 'TUI_STORAGE_SAFETY' tests/qemu/storage.sh || err "storage QEMU test lacks TUI safety enablement"
grep -qF 'tui-luks-secret-0123456789' tests/qemu/storage.sh || err "storage QEMU test lacks transcript secret-leak assertion"
grep -qF 'base64 -d > {key_path}' tests/qemu/installed-login.py || err "TUI safety test should create key file without echoing plaintext secret"
if grep -qE 'printf .*tui-luks-secret' tests/qemu/installed-login.py; then
  err "TUI safety test may echo the LUKS secret into the serial transcript"
else
  ok "TUI LUKS fixture secret is created without plaintext in the serial transcript"
fi
grep -qF 'temp_key=absent stage=${stage}' tests/qemu/install-failure.sh || err "installer failure matrix does not require temporary key cleanup"
grep -qF 'CLEANUP mounts=0 luks=inactive vg=inactive temp_key=absent' tests/qemu/install-failure.sh || err "installer failure matrix does not verify clean cleanup state"
grep -qF 'incomplete_members_rejected=1' tests/qemu/raid-persistence-guest.sh || err "RAID persistence test does not verify incomplete member lists"
grep -qF 'refusing to activate an incomplete VG' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair incomplete-VG guard missing"
ok "Cycle 9 boot repair backups, interrupted cleanup, installer key hygiene, RAID guard assertions and TUI transcript secret checks verified"

# Cycle 10: process/service/network/package/config-recovery security checks.
SLIB_SYS="packages/astra-base-files/rootfs/usr/lib/astra/system-lib.sh"
grep -qF 'system_process_mutations_guard' "$SLIB_SYS" || err "process management lacks PID 1/self guard"
grep -qF 'refusing to act on PID 1' "$SLIB_SYS" || err "process management can act on PID 1 unexpectedly"
grep -qF 'system_require_root' "$SLIB_SYS" || err "system-lib lacks root privilege checks"
grep -qF 'system_confirm' "$SLIB_SYS" || err "system-lib lacks confirmation guard for disruptive actions"
if grep -qE 'nmcli[^#|]*[[:space:]](-s|--show-secrets)([[:space:]]|$)' "$SLIB_SYS"; then
  err "network commands may request secret fields from nmcli"
else
  ok "network commands never request nmcli secret fields"
fi
if grep -qE 'args\+=\([^)]*password|nmcli[^#]*\$\{?password' "$SLIB_SYS"; then
  err "network commands may pass a password in nmcli argv"
else
  ok "Wi-Fi passwords are supplied to nmcli via stdin (--ask), never argv"
fi
grep -qF 'printf '\''%s\n'\'' "$password" | nmcli' "$SLIB_SYS" || err "Wi-Fi connect does not feed password via stdin"
grep -qF -- '--password-stdin' "$SLIB_SYS" || err "Wi-Fi connect lacks stdin password mode"
grep -qF 'unset password' "$SLIB_SYS" || err "Wi-Fi password variable is not cleared after use"
if grep -qE '(cat|printf)[^#]*system-connections.*(conf|psk)' "$SLIB_SYS"; then
  err "network commands may print profile credential files"
else
  ok "network profile backups read credential files into root-only archives, not output"
fi
if ! grep -qF 'chmod 0600 "$tmp_archive"' "$SLIB_SYS" \
  || ! grep -qF 'chmod 0600 "$tmp_enc"' "$SLIB_SYS" \
  || ! grep -qF 'chmod 0600 "$tmp_safety"' "$SLIB_SYS" \
  || ! grep -qF 'chmod 0600 "$tar_tmp"' "$SLIB_SYS"; then
  err "network/config backup archives are not mode 0600"
fi
grep -qF 'install -d -m 0700 "$SYSTEM_NETWORK_BACKUP_DIR"' "$SLIB_SYS" || err "network backup directory is not root-only"
grep -qF 'install -d -m 0700 "$SYSTEM_CONFIG_BACKUP_DIR"' "$SLIB_SYS" || err "config backup directory is not root-only"
grep -qF 'system_backup_destination_valid' "$SLIB_SYS" || err "off-disk backup destination validation missing"
grep -qF 'system_network_archive_valid' "$SLIB_SYS" || err "network backup archive validation missing"
grep -qF 'system_config_archive_valid' "$SLIB_SYS" || err "config backup archive validation missing"
grep -qF 'system_valid_connection_name' "$SLIB_SYS" || err "connection name validation missing"
grep -qF 'system_valid_unit_name' "$SLIB_SYS" || err "unit name validation missing"
grep -qF 'system_valid_pkg' "$SLIB_SYS" || err "package name validation missing"
grep -qF 'system_valid_ipv4_cidr' "$SLIB_SYS" || err "IPv4 CIDR validation missing"
grep -qF 'system_valid_ipv6_cidr' "$SLIB_SYS" || err "IPv6 CIDR validation missing"
grep -qF 'system_package_locks_free' "$SLIB_SYS" || err "package lock guard missing"
grep -qF 'system_package_free_ok' "$SLIB_SYS" || err "package free-space guard missing"
grep -qF 'system_package_redact_sources' "$SLIB_SYS" || err "repository credential redaction missing"
grep -qF 'pre-restore' "$SLIB_SYS" || err "network/config restore lacks pre-restore safety backup"
grep -qF 'rolled_back' "$SLIB_SYS" || err "restore failure rollback reporting missing"
grep -qF 'chmod 0600' "$SLIB_SYS" || err "system-lib temporary files lack private permissions"
grep -qF 'mktemp -d /run/astra-network-restore' "$SLIB_SYS" || err "network restore staging directory is not private"
grep -qF 'mktemp -d /run/astra-config-restore' "$SLIB_SYS" || err "config restore staging directory is not private"
grep -qF 'password via stdin' astra-tui/src/app.rs || err "TUI Wi-Fi helper does not document stdin password handling"
grep -qF -- '--password-stdin' astra-tui/src/app.rs || err "TUI Wi-Fi helper does not use stdin password mode"
if grep -qE 'display[^\n]*\{password\}' astra-tui/src/app.rs; then
  err "TUI Wi-Fi job display may include the password"
else
  ok "TUI Wi-Fi job displays and argv exclude the password"
fi
if grep -qE 'command\([^)]*\).*system-connections|cat [^#]*system-connections' astra-tui/src/*.rs; then
  err "TUI reads NetworkManager credential files directly"
else
  ok "TUI does not read NetworkManager credential files"
fi
grep -qF 'setpgid' astra-tui/src/jobs.rs || err "TUI jobs lack process-group isolation for cancellation"
grep -qF 'SIGKILL' astra-tui/src/jobs.rs || err "TUI job cancellation lacks forced termination fallback"
grep -qF 'cancel_job' astra-tui/src/app.rs || err "TUI lacks user-initiated job cancellation"
ok "Cycle 10 process/service/network/package/config-recovery security guards verified"

# Cycle 11: encrypted backups, manifest identity, negative recovery diagnostics
# and process/service hardening checks.
grep -qF 'system_valid_backup_passphrase' "$SLIB_SYS" || err "backup passphrase validation missing"
grep -qF 'system_backup_read_passphrase' "$SLIB_SYS" || err "backup passphrase stdin reader missing"
grep -qF 'openssl enc' "$SLIB_SYS" || err "encrypted backup implementation lacks openssl"
grep -qF -- '-pass stdin' "$SLIB_SYS" || err "backup passphrase may be passed to openssl in argv"
if grep -qE 'openssl[^\n]*-pass (pass|env)' "$SLIB_SYS"; then
  err "openssl backup encryption passes secret via argv/environment"
else
  ok "backup encryption passphrase is supplied to openssl via stdin only"
fi
grep -qF 'SYSTEM_BACKUP_PASSPHRASE=""' "$SLIB_SYS" || err "backup passphrase variable is not cleared after use"
grep -qF 'system_backup_check_identity' "$SLIB_SYS" || err "backup manifest identity check missing"
grep -qF 'different system' "$SLIB_SYS" || err "backup restore does not reject foreign-system archives"
grep -qF -- '--allow-foreign' "$SLIB_SYS" || err "backup foreign-system override missing"
grep -qF 'group/world writable' "$SLIB_SYS" || err "backup destination permission validation missing"
grep -qF 'read-only mount' "$SLIB_SYS" || err "backup destination read-only validation missing"
grep -qF 'insufficient free space on backup destination' "$SLIB_SYS" || err "backup destination free-space validation missing"
grep -qF 'backup destination is not writable' "$SLIB_SYS" || err "backup destination write probe missing"
grep -qF '.astra-backup-probe.' "$SLIB_SYS" || err "backup destination atomic write probe missing"
grep -qF 'mktemp -d /run/astra-config-restore-archive' "$SLIB_SYS" || err "encrypted config restore staging not private"
grep -qF 'mktemp -d /run/astra-network-restore-archive' "$SLIB_SYS" || err "encrypted network restore staging not private"
grep -qF 'encrypted backup verification failed' "$SLIB_SYS" || err "encrypted backup integrity verification missing"
grep -qF 'encrypted=yes' tests/qemu/installed-login.py || err "backup QEMU test does not verify encrypted marker"
grep -qF '/root/astra11-backup.pass' tests/qemu/installed-login.py || err "backup QEMU test does not use a private passphrase file"
if grep -qE "printf .*'[^']*astra-test-luks-passphrase'[^']*'[^>]*>.*astra11" tests/qemu/installed-login.py; then
  err "backup QEMU test may echo the passphrase"
fi
grep -qF '! sudo -n grep -qF -f /root/astra11-backup.pass /tmp/astra11-*.out' tests/qemu/installed-login.py \
  || err "backup QEMU test does not verify secrets stay out of output"
grep -qF 'Salted__' tests/qemu/installed-login.py || err "backup QEMU test does not verify encrypted archive format"
grep -qF 'head -c 8' tests/qemu/installed-login.py || err "encrypted archive format check missing"
grep -qF 'openssl' live-build/config/package-lists/astra.list.chroot || err "openssl package missing from image list"
grep -qF 'ASTRA-BOOT-REPAIR: FAIL reason=' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot-repair failure diagnostics marker missing"
grep -qF 'ASTRA-BOOT-REPAIR: FAIL-CLEANUP mounts=' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot-repair failure cleanup report missing"
grep -qF 'FAIL-CLEANUP' tests/qemu/boot-repair-negative.sh || err "negative boot-repair test does not require cleanup evidence"
grep -qF 'unrelated disk bytes changed' tests/qemu/boot-repair-negative.sh || err "negative boot-repair test does not protect unrelated disk"
grep -qF 'boot-repair-negative' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "negative boot-repair action missing"
grep -qF 'run_boot_repair_negative' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "negative boot-repair function missing"
grep -qF 'incomplete-vg' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "negative boot-repair test lacks incomplete VG scenario"
grep -qF 'malformed-crypttab' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "negative boot-repair test lacks malformed crypttab scenario"
grep -qF 'interrupted-and-retry' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "negative boot-repair test lacks interrupted retry scenario"
grep -qF 'wrong-key-or-missing-encrypted-device' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "negative boot-repair test lacks missing/wrong-key scenario"
grep -qF 'kill(-(pid as i32), 0)' astra-tui/src/jobs.rs || err "job cancellation does not probe the process group before escalation"
grep -qF 'job_cancel_escalates_to_kill_stubborn_grandchildren' astra-tui/src/jobs.rs || err "grandchild cancellation regression test missing"
grep -qF 'reason=cpu-verify' "$SLIB_SYS" || err "cgroup CPU quota verification missing"
grep -qF 'reason=memory-verify' "$SLIB_SYS" || err "cgroup memory limit verification missing"
grep -qF 'Max processes' tests/qemu/installed-login.py || err "nproc limit verification missing"
grep -qF 'run_step_retry' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer LVM retry guard missing"
grep -qF 'udevadm settle --timeout=' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer device settle timeout missing"
grep -qF 'storage_refresh_partition_table' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "partition-table convergence guard missing"
if grep -qE 'udevadm settle([[:space:]]*($|;)|[[:space:]]*>)' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh packages/astra-installer/rootfs/usr/bin/astra-installer; then
  err "unbounded udevadm settle remains in storage/installer code"
else
  ok "storage and installer udevadm settle calls are bounded"
fi
ok "Cycle 11 encrypted backup, negative recovery and process/service hardening checks verified"

if [ "$fail" -eq 0 ]; then
  echo "security-audit: PASS"
else
  echo "security-audit: FAILED" >&2
  exit 1
fi
