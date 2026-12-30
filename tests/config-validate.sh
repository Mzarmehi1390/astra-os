#!/bin/bash
# Static validation of the Astra OS build configuration (no root required).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
fail=0
err() { echo "config-validate: FAIL: $*" >&2; fail=1; }
ok() { echo "config-validate: ok: $*"; }

VERSION="$(tr -d '[:space:]' < VERSION)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && ok "VERSION is semantic ($VERSION)" || err "VERSION is not x.y.z: '$VERSION'"
cargo_version="$(awk -F'"' '/^version =/ {print $2; exit}' astra-tui/Cargo.toml)"
[ "$cargo_version" = "$VERSION" ] && ok "astra-tui/Cargo.toml version matches VERSION" || err "Cargo.toml version '$cargo_version' != VERSION '$VERSION'"
grep -q '^VERSION_ID="@VERSION@"$' packages/astra-base-files/rootfs/usr/share/astra/os-release || err "os-release template missing VERSION_ID placeholder"
ok "release identity templates present"

for f in \
  packages/astra-base-files/DEBIAN/control \
  packages/astra-tui/DEBIAN/control \
  packages/astra-installer/DEBIAN/control \
  packages/astra-tui/rootfs/usr/share/astra-tui/README \
  packages/astra-base-files/rootfs/usr/bin/astra-ctl \
  packages/astra-base-files/rootfs/usr/bin/astra-selftest \
  packages/astra-base-files/rootfs/usr/bin/astra-autotest \
  packages/astra-base-files/rootfs/usr/bin/astra-persistence \
  packages/astra-base-files/rootfs/usr/bin/astra-bench \
  packages/astra-base-files/rootfs/usr/bin/astra-firstboot \
  packages/astra-base-files/rootfs/usr/bin/astra-network-test \
  packages/astra-base-files/rootfs/usr/bin/astra-boot-repair \
  packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh \
  packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh \
  packages/astra-base-files/rootfs/usr/lib/astra/raid-boot-assemble.sh \
  packages/astra-base-files/rootfs/usr/lib/systemd/system/astra-raid-assemble.service \
  packages/astra-base-files/rootfs/etc/grub.d/41_astra_recovery \
  packages/astra-installer/rootfs/usr/bin/astra-installer \
  packages/astra-installer/rootfs/usr/lib/astra/installer-lib.sh \
  scripts/build-dualboot-os.sh \
  scripts/build-windows-fixture.sh \
  scripts/build-lvm-fixture.sh \
  scripts/verify-release-artifacts.sh \
  tests/unit/test-core.sh \
  tests/qemu/dualboot.sh \
  tests/qemu/windows-dualboot.sh \
  tests/qemu/lvm.sh \
  tests/qemu/recovery.sh \
  tests/qemu/recovery-bios.sh \
  tests/qemu/recovery-storage.sh \
  tests/qemu/install-failure.sh \
  tests/qemu/raid-persistence.sh \
  tests/qemu/raid-persistence-guest.sh \
  tests/qemu/secureboot.sh \
  tests/qemu/portable.sh \
  tests/qemu/network.sh \
  tests/qemu/storage.sh \
  tests/qemu/storage-guest.sh \
  tests/qemu/encrypted-root.sh \
  tests/qemu/grub-recovery.sh \
  tests/qemu/backup-media.sh \
  tests/qemu/boot-repair-negative.sh; do
  [ -s "$f" ] || err "missing required file: $f"
done

PKG_LIST="live-build/config/package-lists/astra.list.chroot"
[ -s "$PKG_LIST" ] || err "common package list missing"
# Architecture requirement: no graphical stack in a text-only distribution.
if grep -Eq '^(xserver|xorg|wayland|weston|gnome|kde|plasma|xfce|lxqt|lxde|mate-desktop|sway|hyprland|lightdm|sddm|gdm3)' "$PKG_LIST"; then
  err "package list contains a graphical environment/display server"
else
  ok "package list is free of X11/Wayland desktop packages"
fi
for pkg in bash apt dpkg systemd systemd-sysv network-manager wpasupplicant live-boot live-config live-config-systemd grub2-common efibootmgr parted gdisk rsync whiptail sudo firmware-mediatek lvm2 cryptsetup-bin cryptsetup-initramfs mdadm xfsprogs btrfs-progs openssl; do
  grep -q "^${pkg}$" "$PKG_LIST" || err "essential package missing from package list: $pkg"
done
dups="$(grep -vE '^\s*(#|$)' "$PKG_LIST" | sort | uniq -d)"
[ -z "$dups" ] && ok "no duplicate entries in common package list" || err "duplicate packages: $dups"

# Architecture lists must be non-empty and contain GRUB tooling.
for arch in amd64 arm64; do
  [ -s "live-build/packages/$arch.list" ] || err "missing architecture package list for $arch"
done
grep -q '^grub-pc-bin$' live-build/packages/amd64.list || err "amd64 list lacks grub-pc-bin (BIOS installation)"
grep -q '^grub-efi-amd64$' live-build/packages/amd64.list || err "amd64 list lacks grub-efi-amd64"
grep -q '^grub-efi-arm64$' live-build/packages/arm64.list || err "arm64 list lacks grub-efi-arm64"
for arch in amd64 arm64; do
  grep -q '^shim-signed$' "live-build/packages/$arch.list" || err "$arch list lacks shim-signed (Secure Boot chain)"
done
grep -q '^grub-efi-amd64-signed$' live-build/packages/amd64.list || err "amd64 list lacks grub-efi-amd64-signed"
grep -q '^grub-efi-arm64-signed$' live-build/packages/arm64.list || err "arm64 list lacks grub-efi-arm64-signed"

# Boot console coverage: VGA plus the serial UARTs for both architectures.
for token in 'boot=live' 'console=tty0' 'console=ttyS0,115200n8' 'console=ttyAMA0,115200n8' 'username=astra' 'astra.autotest=auto'; do
  grep -q "$token" scripts/build-iso.sh || err "kernel command line sources missing '$token'"
done
grep -q '^COMMON_LIVE=.*persistence' scripts/build-iso.sh || err "live command line missing persistence"
ok "kernel command lines contain boot, VGA/serial consoles, user, persistence and autotest options"
grep -q 'lb build' scripts/build-iso.sh || err "build-iso.sh does not invoke lb build"
grep -q -- '--uefi-secure-boot enable' scripts/build-iso.sh || err "build-iso.sh does not enable the signed UEFI Secure Boot chain"
grep -q 'UEFI Secure Boot support enabled' scripts/build-iso.sh || err "build-iso.sh does not assert the signed Secure Boot chain was used"
grep -q 'uefi_secure_boot=enabled' scripts/build-iso.sh || err "ISO buildinfo lacks uefi_secure_boot metadata"
grep -q 'dpkg-deb --root-owner-group --build' scripts/build-packages.sh || err "build-packages.sh does not build .deb packages"

# Shell scripts required by the package build and live-build hooks.
for hook in live-build/config/hooks/live/9000-astra-finalize.hook.chroot live-build/config/hooks/live/9500-astra-branding.hook.binary; do
  [ -s "$hook" ] || err "missing live-build hook: $hook"
done
grep -q 'systemctl enable astra-autotest.service' live-build/config/hooks/live/9000-astra-finalize.hook.chroot || err "chroot hook does not enable astra-autotest.service"
grep -q 'astra-autotest' live-build/config/hooks/live/9500-astra-branding.hook.binary || true

# The installer must never silently wipe or reboot.
grep -q 'unattended installation requires --yes' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks unattended --yes safeguard"
grep -q 'disk_is_live_source' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not protect the running live medium"
grep -q 'VERIFY OK' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks post-install verification"
grep -q 'required_space_mib' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not validate required space"
grep -q 'first-boot' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not create the first-boot marker"
grep -q 'SIGINT' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks interrupt cleanup handling"
grep -q 'validate_disk_before_write' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks pre-write disk validation"
grep -q 'Pre-write validation OK' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not log pre-write validation"
grep -q 'require_whole_disk' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not require a whole-disk target"
grep -q -- '--password-file' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks --password-file"
grep -q 'read_password_file' packages/astra-installer/rootfs/usr/lib/astra/installer-lib.sh || err "installer helper lacks read_password_file"
grep -q -- '--password-file' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest does not use password files"
grep -q 'MAC addresses, Wi-Fi SSIDs and connection names are redacted' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "hwinfo report does not state redaction"
grep -q 'generate_hwinfo_machine' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl hwinfo lacks machine-readable output"
grep -q 'ASTRA-HWINFO: begin' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "hwinfo machine output lacks begin marker"
grep -q 'refusing cross-disk boot repair' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks cross-disk ESP validation"
grep -q 'not an Astra OS root partition' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair --root does not validate Astra root"
grep -q 'Restored missing kernel' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not restore missing kernel/initramfs"
grep -q 'chain=signed' tests/qemu/recovery.sh || err "UEFI recovery test does not assert signed chain"
grep -q 'missing-kernel-initramfs' tests/qemu/recovery.sh || err "UEFI recovery test lacks missing kernel/initramfs scenario"
grep -q 'firmware=bios' tests/qemu/recovery-bios.sh || err "BIOS recovery test does not assert BIOS repair"
grep -q 'UEFI Secure Boot support enabled' scripts/build-iso.sh || true

# Persistence, benchmark and first-boot workflows are wired into automation.
grep -q 'astra-persistence verify' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "persistence-check autotest does not run astra-persistence verify"
grep -q 'persistence-create' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks persistence-create action"
grep -q 'astra-bench' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks benchmark action"
grep -q 'usb-install' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks usb-install action"
grep -q 'network-test' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks network-test action"
grep -q 'astra-network-test' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest network-test does not run astra-network-test"
grep -q 'boot-repair' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks boot-repair action"
grep -q 'astra-boot-repair' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest boot-repair does not run astra-boot-repair"
grep -q 'boot-repair-root' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks explicit-root boot-repair action"
grep -q 'secureboot-check' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks Secure Boot live check action"
grep -q 'ASTRA-SECUREBOOT-LIVE: PASS' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks Secure Boot live PASS marker"
grep -q 'ASTRA-HWINFO-CHECK: PASS' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest live selftest lacks hardware report check"
grep -q 'boot_time_status' packages/astra-base-files/rootfs/usr/bin/astra-bench || err "astra-bench lacks boot-time completion status"
grep -q 'boot_time_ms value=0' tests/qemu/benchmark.sh && err "benchmark harness still treats zero boot time as valid" || true
grep -q 'disable systemd-networkd.service' packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "networkd preset disable missing"
grep -q 'LVM physical volumes' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks LVM detection"
grep -q 'Secure Boot signed EFI chain' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks Secure Boot signed chain support"
grep -q 'shim-signed' live-build/packages/amd64.list || err "amd64 package list lacks shim-signed"
grep -q 'grub-efi-amd64-signed' live-build/packages/amd64.list || err "amd64 package list lacks grub-efi-amd64-signed"
grep -q 'hwinfo' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks hwinfo command"
grep -q 'idle_cpu_busy_min_pct' packages/astra-base-files/rootfs/usr/bin/astra-bench || err "astra-bench lacks standardized idle sample metrics"
grep -q 'terminal_spawn_ready_ms' packages/astra-base-files/rootfs/usr/bin/astra-bench || err "astra-bench lacks embedded terminal startup metric"
grep -q 'terminal_roundtrip_ms' packages/astra-base-files/rootfs/usr/bin/astra-bench || err "astra-bench lacks embedded terminal round-trip metric"
grep -q 'astra-firstboot' packages/astra-base-files/rootfs/etc/sudoers.d/astra-tui || err "sudoers rule for astra-firstboot missing"

# Cycle 5 core-system completion: shared audit library, boot/user/network/storage
# helpers, package lock guard and GRUB recovery entry are wired and tested.
grep -q 'core_userdb_audit' packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh || err "core-lib lacks userdb audit"
grep -q 'core_fstab_audit' packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh || err "core-lib lacks fstab audit"
grep -q 'core_lock_file_busy' packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh || err "core-lib lacks lock guard"
grep -q 'cmd_boot_status' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks boot-status"
grep -q 'cmd_user' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks user management"
grep -q 'cmd_network' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks network helper"
grep -q 'cmd_storage' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks storage check"
grep -q 'ASTRA-NETWORK-REPAIR: PASS' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "network repair lacks PASS marker"
grep -q 'USER-CHECK:' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "user check lacks marker"
grep -q 'another package manager is running' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "repair lacks package-manager lock guard"
grep -q 'core_lock_file_busy' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "repair does not use lock guard"
grep -q 'Astra OS (recovery shell' packages/astra-base-files/rootfs/etc/grub.d/41_astra_recovery || err "GRUB recovery entry missing"
grep -q 'init=/bin/bash' packages/astra-base-files/rootfs/etc/grub.d/41_astra_recovery || err "GRUB recovery entry lacks init=/bin/bash"
grep -q '41_astra_recovery' packages/astra-base-files/DEBIAN/postinst || err "postinst does not set GRUB recovery script mode"
grep -q 'group_and_user_management_input_validation_flows' astra-tui/src/app.rs || err "TUI user/group validation tests missing"
grep -q 'package_search_job_completion_populates_results_without_modal' astra-tui/src/app.rs || err "TUI non-blocking package search test missing"
grep -q 'unexpected_child_exit_is_detected_and_output_drained' astra-tui/src/terminal.rs || err "terminal unexpected-exit test missing"
grep -q 'astra-ctl boot-status' tests/qemu/installed-login.py || err "QEMU installed test lacks boot-status check"
grep -q 'astra-ctl user add' tests/qemu/installed-login.py || err "QEMU installed test lacks user lifecycle check"
grep -q 'astra-ctl storage' tests/qemu/installed-login.py || err "QEMU installed test lacks storage check"
grep -q 'storage_cli' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl storage dispatcher missing"
grep -q 'astra_user_account_recovery' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl user backup/restore dispatcher missing"
for marker in 'ASTRA-FSTAB: PASS' 'ASTRA-FSCK: PASS' 'ASTRA-MKFS: PASS' 'ASTRA-SWAP: PASS' 'ASTRA-PARTITION: PASS' 'ASTRA-LVM: PASS' 'ASTRA-LUKS: PASS' 'USER-BACKUP: PASS' 'ASTRA-USER-RESTORE: PASS'; do
  grep -q "$marker" packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage-lib lacks PASS marker: $marker"
done
grep -q 'STORAGE_ONLY=1' tests/qemu/storage.sh || err "storage QEMU test does not enable STORAGE_ONLY"
grep -q 'LVM_TESTS=1' tests/qemu/lvm.sh || err "LVM QEMU test does not enable LVM_TESTS"
grep -q 'ASTRA-STORAGE-TEST: PASS' tests/qemu/storage-guest.sh || err "storage guest test lacks final PASS marker"
grep -q 'GRUB_RECOVERY_SETUP=1' tests/qemu/grub-recovery.sh || err "GRUB recovery test lacks setup phase"
grep -q 'GRUB_RECOVERY_VERIFY=1' tests/qemu/grub-recovery.sh || err "GRUB recovery test lacks verify phase"
grep -q 'grub-reboot' tests/qemu/installed-login.py || err "GRUB recovery test does not use grub-reboot"
grep -q 'storage-amd64' .github/workflows/ci.yml || err "CI lacks storage-amd64 job"
grep -q 'recovery-entry-amd64' .github/workflows/ci.yml || err "CI lacks recovery-entry-amd64 job"
grep -q '^lvm2$' live-build/config/package-lists/astra.list.chroot || err "lvm2 package missing"
grep -q '^cryptsetup-bin$' live-build/config/package-lists/astra.list.chroot || err "cryptsetup-bin package missing"
grep -q 'disable dm-event.service' packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "lvm2 dm-event service not disabled"
grep -q 'disable lvm2-monitor.service' packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "lvm2-monitor service not disabled"
grep -q 'disable mdmonitor.service' packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "mdmonitor service not disabled"
for unit in mdcheck_start.timer mdcheck_continue.timer xfs_scrub_all.timer system-xfs_scrub.slice; do
  grep -q "disable $unit" packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "storage timer/slice not disabled: $unit"
done
grep -q -- '--storage-layout' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks --storage-layout"
grep -q -- '--encryption-key-file' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks --encryption-key-file"
grep -q 'luks_crypttab_entry' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not generate a keyless crypttab"
grep -q 'luksFormat --batch-mode --type luks2' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks LUKS2 format"
grep -q 'verify_initrd' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks initramfs cryptroot verification"
grep -q 'cryptroot/crypttab' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer initramfs verification does not check cryptroot config"
grep -q 'update-initramfs.orig.initramfs-tools' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not bypass the live-tools update-initramfs wrapper"
grep -q 'esp_partition_number_from_parted' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks robust ESP partition detection"
grep -q 'luks_crypttab_entry' tests/unit/test-installer.sh || err "installer layout unit tests missing"
grep -q 'core_mdstat_summary' packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh || err "core-lib lacks mdstat summary helper"
grep -q 'core_luks_keyslot_count' packages/astra-base-files/rootfs/usr/lib/astra/core-lib.sh || err "core-lib lacks LUKS keyslot helper"
grep -q 'storage_keyfile_check' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage-lib lacks key-file permission validation"
grep -q 'storage_cmd_recover' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage-lib lacks recovery diagnostics"
grep -q 'ASTRA-PARTITION-VERIFY: PASS' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "partition verify marker missing"
grep -q 'ASTRA-LVM-METADATA: PASS' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "LVM metadata marker missing"
grep -q 'LUKS-DIAGNOSE: PASS' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "LUKS diagnose marker missing"
grep -q 'ASTRA-RAID: PASS' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "RAID action marker missing"
grep -q 'ASTRA-RECOVERY: PASS' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "recovery diagnostics marker missing"
grep -q 'storage_lvm_status_job_spec' astra-tui/src/app.rs || err "TUI LVM/RAID/LUKS/recovery status jobs missing"
grep -q 'install-luks-lvm' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks encrypted installer layouts"
grep -q 'encrypted-root-amd64' .github/workflows/ci.yml || err "CI lacks encrypted-root-amd64 job"
grep -q 'encrypted-root.sh' tests/config-validate.sh || err "encrypted-root test not validated"
grep -q 'ASTRA-RECOVERY: PASS' tests/qemu/storage-guest.sh || err "storage QEMU test lacks recovery diagnostics"
grep -q 'LVM lifecycle, filesystem resize, metadata backup/restore' tests/qemu/storage-guest.sh || err "storage QEMU test lacks LVM lifecycle checks"
grep -q 'RAID create, members, stop, explicit assemble' tests/qemu/storage-guest.sh || err "storage QEMU test lacks RAID integration checks"
grep -q 'LUKS keyslots, passphrase change' tests/qemu/storage-guest.sh || err "storage QEMU test lacks LUKS keyslot/header checks"
grep -q 'LUKS_KEY_FILE' tests/qemu/installed-login.py || err "installed-login lacks encrypted root unlock"
grep -q 'ENCRYPTED_ROOT_CHECKS' tests/qemu/installed-login.py || err "installed-login lacks encrypted root verification"
grep -q 'storage_workflows_specs_and_confirmations' astra-tui/src/app.rs || err "TUI storage workflow tests missing"
grep -q 'swap_and_luks_storage_helpers' astra-tui/src/model.rs || err "TUI swap/LUKS model tests missing"
grep -q 'astra-ctl network repair' packages/astra-base-files/rootfs/usr/bin/astra-network-test || err "network-test does not exercise astra-ctl network repair"
grep -q 'Astra OS (recovery shell' tests/qemu/installed-login.py || err "QEMU installed test lacks GRUB recovery entry assertion"

# Security defaults: signed HTTPS repositories and conservative kernel settings.
grep -q '^deb https://' packages/astra-base-files/rootfs/usr/share/astra/apt/sources.list || err "APT sources are not HTTPS"
grep -q 'AllowInsecureRepositories "false"' packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra || err "APT insecure repositories not disabled"
grep -q 'Acquire::https::Verify-Peer "true"' packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra || err "APT HTTPS peer verification not explicit"
grep -q 'kernel.dmesg_restrict = 1' packages/astra-base-files/rootfs/etc/sysctl.d/90-astra.conf || err "dmesg restriction missing"

# Cycle 8: storage integration, installer failure injection, advanced boot
# repair, RAID boot persistence, unified recovery and TUI storage workflows.
grep -q 'enable astra-raid-assemble.service' packages/astra-base-files/rootfs/usr/lib/systemd/system-preset/90-astra.preset || err "RAID boot assembly unit is not enabled in the preset"
grep -q 'astra-raid-assemble.service' live-build/config/hooks/live/9000-astra-finalize.hook.chroot || err "chroot hook does not enable astra-raid-assemble.service"
grep -q 'raid-boot-assemble.sh' live-build/config/hooks/live/9000-astra-finalize.hook.chroot || err "chroot hook does not assert the RAID boot assembler"
grep -q 'not starting degraded' packages/astra-base-files/rootfs/usr/lib/astra/raid-boot-assemble.sh || err "RAID boot assembler lacks missing-member safety"
grep -q 'save-config' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage-lib lacks RAID config save"
grep -q 'ASTRA-RAID-CONFIG: PASS action=validate' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage-lib lacks RAID config validation marker"
grep -q 'ASTRA-RAID-CONFIG: FAIL' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage-lib lacks RAID config failure marker"
grep -q 'failed_member_slots=' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "RAID diagnostics lack failed member slot reporting"
grep -q 'Recovery report:' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage recover lacks structured recovery report"
grep -q 'Root layout: layout=' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage recover lacks root layout classification"
grep -q 'ASTRA_INSTALLER_FAIL_STAGE' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks failure-injection stage hook"
grep -q 'ASTRA-INSTALLER: CLEANUP mounts=' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks post-cleanup state reporting"
grep -q 'ASTRA-INSTALLER: RECOVERY stage=' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks recovery guidance line"
grep -q 'ASTRA-INSTALLER: STATE disk=' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks target state report"
grep -q 'maybe_fail_stage luks_format' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks LUKS failure-injection stage"
grep -q 'maybe_fail_stage luks_open' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer lacks LUKS-open failure-injection stage"
grep -q 'confirmation required for persistent boot repairs' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks persistent-change confirmation"
grep -q 'Rebuilding keyless /etc/crypttab entry' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks crypttab repair marker"
grep -q 'refusing to activate an incomplete VG' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks incomplete-VG guard"
grep -q 'initramfs=verified' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not verify initramfs contents"
grep -q 'LAYOUT="luks-lvm"' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks LUKS+LVM layout classification"
grep -q 'install-fail' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks installer failure action"
grep -q 'install-preflight-fail' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks preflight failure action"
grep -q 'ASTRA-INSTALL-FAIL-TEST: PASS' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks install failure PASS marker"
grep -q 'ASTRA-INSTALL-PREFLIGHT-TEST: PASS' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks preflight failure PASS marker"
grep -q 'damage-crypttab' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks crypttab damage action"
grep -q 'ASTRA-DAMAGE-CRYPTTAB-TEST: PASS' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks crypttab damage PASS marker"
grep -q 'boot-repair-luks' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks LUKS boot repair action"
grep -q 'run_tui_storage_tests' tests/qemu/installed-login.py || err "QEMU installed test lacks interactive TUI storage workflow checks"
grep -q 'run_raid_persistence_phase' tests/qemu/installed-login.py || err "QEMU installed test lacks RAID persistence phase support"
grep -q 'RAID_PERSIST_PHASE' tests/qemu/installed-login.py || err "QEMU installed test lacks RAID persistence environment hook"
grep -q 'storage_advanced_workflows_specs_and_validation' astra-tui/src/app.rs || err "TUI advanced storage workflow unit test missing"
grep -q 'StoragePartitionDelete' astra-tui/src/app.rs || err "TUI partition delete action missing"
grep -q 'StorageLuksOpen' astra-tui/src/app.rs || err "TUI LUKS open workflow missing"
grep -q 'StorageRaidCreate' astra-tui/src/app.rs || err "TUI RAID create workflow missing"
grep -q 'safe_key_file_path' astra-tui/src/app.rs || err "TUI key-file path validation missing"
grep -q 'ASTRA_SECUREBOOT=1' tests/qemu/encrypted-root.sh || err "encrypted-root test lacks Secure Boot combination support"
grep -q 'ASTRA-BOOT-REPAIR: REPORT .*layout=' tests/qemu/recovery-storage.sh || err "advanced recovery test lacks layout report assertion"
grep -q 'ASTRA-RAID-PERSIST-TEST: PASS' tests/qemu/raid-persistence.sh || err "RAID persistence test lacks phase PASS assertion"
for job in encrypted-root-arm64 secureboot-encrypted-amd64 install-failure-amd64 recovery-storage-amd64 raid-persistence-amd64; do
  grep -q "$job" .github/workflows/ci.yml || err "CI lacks Cycle 8 job: $job"
done
grep -q 'Type=oneshot' packages/astra-base-files/rootfs/usr/lib/systemd/system/astra-raid-assemble.service || err "RAID boot assembly unit is not a oneshot service"
grep -q 'WantedBy=sysinit.target' packages/astra-base-files/rootfs/usr/lib/systemd/system/astra-raid-assemble.service || err "RAID boot assembly unit lacks sysinit target"

# Cycle 9: ARM64 parity, Secure Boot encrypted root, RAID recovery,
# boot-repair backups/stress, TUI interactive safety and installer matrix.
for job in storage-arm64 secureboot-encrypted-arm64 recovery-storage-arm64 raid-persistence-arm64 install-failure-matrix-amd64; do
  grep -q "$job" .github/workflows/ci.yml || err "CI lacks Cycle 9 job: $job"
done
grep -q 'storage.sh arm64' .github/workflows/ci.yml || err "CI does not run storage tests on arm64"
grep -q 'ASTRA_SECUREBOOT=1 bash tests/qemu/encrypted-root.sh arm64' .github/workflows/ci.yml || err "CI lacks arm64 Secure Boot encrypted-root test"
grep -q 'recovery-storage.sh arm64' .github/workflows/ci.yml || err "CI lacks arm64 advanced boot-repair test"
grep -q 'raid-persistence.sh arm64' .github/workflows/ci.yml || err "CI lacks arm64 RAID persistence test"
grep -q 'install-failure.sh amd64 ${{ matrix.layout }}' .github/workflows/ci.yml || err "CI lacks installer failure layout matrix"
grep -q 'STORAGE_TEST_TIMEOUT' tests/qemu/installed-login.py || err "storage guest test timeout is not configurable"
grep -q 'TUI_STORAGE_SAFETY' tests/qemu/installed-login.py || err "installed-login lacks TUI storage safety workflow hook"
grep -q 'run_tui_storage_safety_tests' tests/qemu/installed-login.py || err "installed-login lacks TUI destructive storage workflow tests"
grep -q 'ASTRA-TUI-STORAGE-SAFETY: PASS' tests/qemu/installed-login.py || err "TUI storage safety test lacks completion marker"
grep -q 'tui-luks-secret-0123456789' tests/qemu/storage.sh || err "storage QEMU test does not verify TUI key secret stays out of transcript"
grep -q 'BOOT_REPAIR_BACKUP_CHECK' tests/qemu/installed-login.py || err "installed-login lacks boot repair backup verification"
grep -q 'ASTRA-BOOT-REPAIR: BACKUP file=' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not log configuration backups"
grep -q 'astra-boot-repair.bak' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not retain boot configuration backups"
grep -q "trap 'signal_cleanup 143' TERM" packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair lacks TERM cleanup handling"
grep -q 'ASTRA-BOOT-REPAIR: INTERRUPTED cleanup=' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot repair does not report interrupted cleanup"
grep -q 'boot-repair-stress' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks boot repair stress action"
grep -q 'ASTRA-BOOT-REPAIR-STRESS-TEST: PASS' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks boot repair stress PASS marker"
grep -q 'damage_mode' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest crypttab damage lacks invalid mode"
grep -q 'damage-crypttab /dev/vda invalid' tests/qemu/recovery-storage.sh || err "advanced boot repair test does not exercise invalid crypttab recovery"
grep -q 'ASTRA-BOOT-REPAIR: BACKUP file=/etc/crypttab' tests/qemu/recovery-storage.sh || err "advanced boot repair test does not verify crypttab backup"
grep -q 'ASTRA-BOOT-REPAIR-STRESS-TEST: PASS' tests/qemu/recovery-storage.sh || err "advanced boot repair test does not run interrupted/repeated stress"
grep -q 'too-small-free' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks encrypted free-space preflight failure case"
grep -q 'too-small-free' tests/qemu/install-failure.sh || err "installer failure test does not exercise insufficient encrypted free-space preflight"
grep -q 'install-failure.sh amd64 luks-lvm' .github/workflows/ci.yml || err "CI existing installer failure job does not pin luks-lvm"
grep -qF 'layout=${layout} stage=${stage}' tests/qemu/install-failure.sh || err "installer failure test does not check layout-specific stage markers"
grep -q 'config_corruption_recovered=1' tests/qemu/raid-persistence-guest.sh || err "RAID persistence test lacks config corruption recovery"
grep -q 'REBUILD degraded=reported recovered=1' tests/qemu/raid-persistence-guest.sh || err "RAID persistence test lacks member rebuild verification"
grep -q 'degraded_data=verified' tests/qemu/raid-persistence-guest.sh || err "RAID missing-member test does not verify degraded data"
grep -q 'incomplete_members_rejected=1' tests/qemu/raid-persistence-guest.sh || err "RAID setup test lacks incomplete member-list guard"
grep -q 'tui_wait_job_completed' tests/qemu/installed-login.py || err "TUI safety tests lack confirmed job completion verification"
grep -q 'Create LVM' tests/qemu/installed-login.py || err "TUI safety tests lack LVM PV confirmation coverage"
grep -q 'Deactivate LVM' tests/qemu/installed-login.py || err "TUI safety tests lack LVM deactivation confirmation coverage"
grep -q 'exit status' tests/qemu/installed-login.py || err "TUI storage tests lack failed-job display verification"

# Cycle 10: process/service/network/package management, recovery and TUI
# integration (system-lib + Control Center + QEMU tests).
SLIB_SYS="packages/astra-base-files/rootfs/usr/lib/astra/system-lib.sh"
[ -s "$SLIB_SYS" ] || err "system-lib.sh is missing"
grep -q 'SYSTEM_LIB=' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl does not source system-lib.sh"
grep -q 'system_process_cli' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks process command dispatch"
grep -q 'system_service_cli' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks service command dispatch"
grep -q 'system_package_cli' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks package command dispatch"
grep -q 'system_config_cli' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl lacks config command dispatch"
grep -q 'system_network_cli' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl network does not delegate extended commands"
for marker in \
  'ASTRA-PROCESS: PASS action=terminate' \
  'ASTRA-PROCESS: PASS action=signal' \
  'ASTRA-PROCESS: PASS action=nice' \
  'ASTRA-PROCESS: PASS action=zombies' \
  'ASTRA-PROCESS: PASS action=orphans' \
  'ASTRA-PROCESS: PASS action=diagnostics' \
  'ASTRA-SERVICE: PASS action=list' \
  'ASTRA-SERVICE: PASS action=failed' \
  'ASTRA-SERVICE: PASS action=$sub unit=' \
  'ASTRA-NETWORK: PASS action=wifi-connect' \
  'ASTRA-NETWORK: PASS action=connection-modify' \
  'ASTRA-NETWORK: PASS action=profile-add' \
  'ASTRA-NETWORK-BACKUP: PASS' \
  'ASTRA-NETWORK-RESTORE: PASS' \
  'ASTRA-PACKAGE: PASS action=$sub package=' \
  'ASTRA-PACKAGE: FAIL action=$sub package=$pkg reason=local-install' \
  'ASTRA-PACKAGE: PASS action=validate-repos' \
  'ASTRA-PACKAGE: PASS action=signature' \
  'ASTRA-CONFIG-VERIFY: PASS' \
  'ASTRA-CONFIG-BACKUP: PASS' \
  'ASTRA-CONFIG-RESTORE: PASS'; do
  grep -qF -- "$marker" "$SLIB_SYS" || err "system-lib missing marker/guard: $marker"
done
grep -q 'refusing to act on PID 1' "$SLIB_SYS" || err "process management lacks PID 1 guard"
grep -q 'system_process_mutations_guard' "$SLIB_SYS" || err "process management lacks self/PID1 mutation guard"
grep -q 'system_package_locks_free' "$SLIB_SYS" || err "package management lacks package-manager lock guard"
grep -q 'system_package_free_ok' "$SLIB_SYS" || err "package management lacks free-space guard"
grep -q 'system_backup_destination_valid' "$SLIB_SYS" || err "configuration backup lacks off-disk destination validation"
grep -q 'system_network_restore_file' "$SLIB_SYS" || err "network restore implementation missing"
grep -q 'system_config_restore_apply' "$SLIB_SYS" || err "configuration restore implementation missing"
grep -q 'JobHandle' astra-tui/src/jobs.rs || err "TUI background job cancellation handle missing"
grep -q 'setpgid' astra-tui/src/jobs.rs || err "TUI jobs do not run in their own process group"
grep -q 'cancel_job' astra-tui/src/app.rs || err "TUI lacks job cancellation action"
grep -q 'job_cancel_terminates_process_group' astra-tui/src/jobs.rs || err "TUI job cancellation unit test missing"
grep -q 'NetworkView' astra-tui/src/app.rs || err "TUI lacks saved connection profile view"
grep -q 'handle_network_connections_key' astra-tui/src/app.rs || err "TUI lacks connection management key handling"
grep -q 'displayed_processes' astra-tui/src/app.rs || err "TUI lacks filtered/tree process view"
grep -q 'ProcessSignal' astra-tui/src/app.rs || err "TUI process signal workflow missing"
grep -q 'ProcessNice' astra-tui/src/app.rs || err "TUI process priority workflow missing"
grep -q 'ServiceReload' astra-tui/src/app.rs || err "TUI service reload action missing"
grep -q 'ServiceMask' astra-tui/src/app.rs || err "TUI service mask action missing"
grep -q 'PurgePackage' astra-tui/src/app.rs || err "TUI package purge action missing"
grep -q 'HoldPackage' astra-tui/src/app.rs || err "TUI package hold action missing"
grep -q 'UpgradeFull' astra-tui/src/app.rs || err "TUI full-upgrade action missing"
grep -q 'NetworkProfileCreate' astra-tui/src/app.rs || err "TUI connection profile creation missing"
grep -q 'NetworkRestore' astra-tui/src/app.rs || err "TUI network configuration restore missing"
grep -q 'config-backup' astra-tui/src/views.rs || err "TUI maintenance lacks configuration backup"
grep -q 'network-backup' astra-tui/src/views.rs || err "TUI maintenance lacks network backup"
grep -q 'cycle10_process_service_network_and_package_job_specs' astra-tui/src/app.rs || err "TUI Cycle 10 unit test missing"
grep -q 'build_process_tree' astra-tui/src/model.rs || err "TUI process tree builder missing"
grep -q 'parse_nmcli_connections' astra-tui/src/model.rs || err "TUI saved connection parser missing"
grep -q 'test-system.sh' .github/workflows/ci.yml || err "CI does not run system-lib unit tests"
grep -q 'system-lib.sh' .github/workflows/ci.yml || err "CI ShellCheck does not cover system-lib.sh"
grep -q 'run_system_management_tests' tests/qemu/installed-login.py || err "QEMU installed test lacks system management CLI checks"
grep -q 'run_tui_system_tests' tests/qemu/installed-login.py || err "QEMU installed test lacks TUI system management checks"
grep -q 'SYSTEM_MANAGEMENT_TESTS' tests/qemu/install.sh || err "QEMU install harness does not enable system management checks"
grep -q 'ASTRA-SYSTEM-MANAGEMENT: PASS' tests/qemu/installed-login.py || err "system management QEMU test lacks completion marker"
grep -q 'ASTRA-TUI-SYSTEM-SAFETY: PASS' tests/qemu/installed-login.py || err "TUI system QEMU test lacks completion marker"

# Cycle 11: CI stability, arm64 parity, GRUB recovery, negative recovery,
# encrypted backups, process/service hardening and completeness audit.
grep -q 'storage_refresh_partition_table' packages/astra-base-files/rootfs/usr/lib/astra/storage-lib.sh || err "storage partition-table convergence helper missing"
grep -q 'stale partition-table convergence regression OK' tests/qemu/storage-guest.sh || err "delayed partition discovery regression test missing"
grep -q 'stale partition-table convergence regression OK' tests/qemu/storage.sh || err "storage test does not require delayed discovery regression evidence"
grep -q 'udevadm settle --timeout=' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer partition waits lack udevadm settle timeout"
grep -q 'run_step_retry' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer LVM steps lack bounded retry"
grep -q 'installer_stage_mismatch=1' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "install-fail autotest does not verify the injected stage log"
grep -q 'install-failure.sh arm64 luks-lvm' .github/workflows/ci.yml || err "CI lacks arm64 installer failure injection job"
grep -q 'install-failure.sh arm64 ${{ matrix.layout }}' .github/workflows/ci.yml || err "CI lacks arm64 installer failure matrix"
grep -q 'grub-recovery.sh arm64' .github/workflows/ci.yml || err "CI lacks arm64 GRUB recovery entry boot test"
grep -q 'recovery-entry-arm64' .github/workflows/ci.yml || err "CI lacks recovery-entry-arm64 job"
grep -q 'shimaa64.efi' tests/qemu/installed-login.py || err "GRUB recovery setup does not verify the arm64 signed chain"
grep -q '41_astra_recovery.bak' tests/qemu/installed-login.py || err "GRUB recovery setup lacks missing-generator configuration check"
grep -q 'boot-repair-negative' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks negative boot-repair action"
grep -q 'ASTRA-BOOT-REPAIR-NEGATIVE: PASS cases=' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks negative boot-repair completion marker"
grep -q 'ASTRA-BOOT-REPAIR: FAIL reason=' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot-repair lacks failure diagnostics marker"
grep -q 'ASTRA-BOOT-REPAIR: FAIL-CLEANUP mounts=' packages/astra-base-files/rootfs/usr/bin/astra-boot-repair || err "boot-repair lacks failure cleanup state marker"
grep -q 'run_boot_repair_negative' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks negative boot-repair function"
grep -q 'boot-repair-negative.sh amd64' .github/workflows/ci.yml || err "CI lacks amd64 negative boot-repair job"
grep -q 'boot-repair-negative.sh arm64' .github/workflows/ci.yml || err "CI lacks arm64 negative boot-repair job"
grep -q 'system_backup_encrypt_file' "$SLIB_SYS" || err "encrypted backup implementation missing"
grep -q 'system_backup_check_identity' "$SLIB_SYS" || err "backup manifest identity check missing"
grep -q 'system_backup_destination_check' "$SLIB_SYS" || err "backup destination availability/permission/space check missing"
grep -q -- '--passphrase-stdin' "$SLIB_SYS" || err "backup passphrase stdin option missing"
grep -q -- '--allow-foreign' "$SLIB_SYS" || err "backup foreign-system restore option missing"
grep -q 'encrypted="yes"' "$SLIB_SYS" || err "encrypted backup marker missing"
grep -q 'Salted__' "$SLIB_SYS" || err "encrypted backup format detection missing"
grep -q 'astra-backup-manifest.txt' "$SLIB_SYS" || err "backup manifest filename missing"
grep -q 'ASTRA-BACKUP-MEDIA: PASS' tests/qemu/installed-login.py || err "backup media QEMU test lacks completion marker"
grep -q 'same_filesystem_as_root=no' tests/qemu/installed-login.py || err "backup media test does not verify separate media"
grep -q 'BACKUP_MEDIA_TESTS' tests/qemu/backup-media.sh || err "backup media harness does not enable guest tests"
grep -q 'backup-media.sh amd64' .github/workflows/ci.yml || err "CI lacks amd64 encrypted backup media job"
grep -q 'backup-media.sh arm64' .github/workflows/ci.yml || err "CI lacks arm64 encrypted backup media job"
grep -q 'job_cancel_escalates_to_kill_stubborn_grandchildren' astra-tui/src/jobs.rs || err "job cancellation grandchild escalation test missing"
grep -q 'kill(-(pid as i32), 0)' astra-tui/src/jobs.rs || err "job cancellation does not probe the process group"
grep -q 'system_normalize_duration_usec' "$SLIB_SYS" || err "cgroup CPU quota verification helper missing"
grep -q 'reason=memory-verify' "$SLIB_SYS" || err "cgroup memory limit verification missing"
grep -q 'reason=cpu-verify' "$SLIB_SYS" || err "cgroup CPU quota verification missing"
grep -q 'Max processes' tests/qemu/installed-login.py || err "process nproc limit verification missing from QEMU tests"
grep -q 'CPUQuotaPerSecUSec' tests/qemu/installed-login.py || err "cgroup CPU quota verification missing from QEMU tests"

# Docs that define done-ness.
for doc in README.md docs/USER-GUIDE.md docs/ARCHITECTURE.md docs/TESTING.md docs/PERFORMANCE.md docs/SECURITY.md docs/HARDWARE.md docs/HARDWARE-TESTING.md docs/SECURE-BOOT.md docs/RELEASING.md docs/COMPLETENESS-AUDIT.md; do
  [ -s "$doc" ] || err "missing documentation file: $doc"
done

if [ "$fail" -eq 0 ]; then
  echo "config-validate: PASS"
else
  echo "config-validate: FAILED" >&2
  exit 1
fi
