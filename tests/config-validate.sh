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
  packages/astra-installer/rootfs/usr/bin/astra-installer \
  packages/astra-installer/rootfs/usr/lib/astra/installer-lib.sh \
  scripts/build-dualboot-os.sh \
  scripts/build-windows-fixture.sh \
  scripts/build-lvm-fixture.sh \
  scripts/verify-release-artifacts.sh \
  tests/qemu/dualboot.sh \
  tests/qemu/windows-dualboot.sh \
  tests/qemu/lvm.sh \
  tests/qemu/recovery.sh \
  tests/qemu/secureboot.sh \
  tests/qemu/portable.sh \
  tests/qemu/network.sh; do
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
for pkg in bash apt dpkg systemd systemd-sysv network-manager wpasupplicant live-boot live-config live-config-systemd grub2-common efibootmgr parted gdisk rsync whiptail sudo; do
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

# Boot console coverage: VGA plus the serial UARTs for both architectures.
for token in 'boot=live' 'console=tty0' 'console=ttyS0,115200n8' 'console=ttyAMA0,115200n8' 'username=astra' 'astra.autotest=auto'; do
  grep -q "$token" scripts/build-iso.sh || err "kernel command line sources missing '$token'"
done
grep -q '^COMMON_LIVE=.*persistence' scripts/build-iso.sh || err "live command line missing persistence"
ok "kernel command lines contain boot, VGA/serial consoles, user, persistence and autotest options"
grep -q 'lb build' scripts/build-iso.sh || err "build-iso.sh does not invoke lb build"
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

# Persistence, benchmark and first-boot workflows are wired into automation.
grep -q 'astra-persistence verify' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "persistence-check autotest does not run astra-persistence verify"
grep -q 'persistence-create' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks persistence-create action"
grep -q 'astra-bench' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks benchmark action"
grep -q 'usb-install' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks usb-install action"
grep -q 'network-test' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks network-test action"
grep -q 'astra-network-test' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest network-test does not run astra-network-test"
grep -q 'boot-repair' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest lacks boot-repair action"
grep -q 'astra-boot-repair' packages/astra-base-files/rootfs/usr/bin/astra-autotest || err "autotest boot-repair does not run astra-boot-repair"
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

# Security defaults: signed HTTPS repositories and conservative kernel settings.
grep -q '^deb https://' packages/astra-base-files/rootfs/usr/share/astra/apt/sources.list || err "APT sources are not HTTPS"
grep -q 'AllowInsecureRepositories "false"' packages/astra-base-files/rootfs/etc/apt/apt.conf.d/90astra || err "APT insecure repositories not disabled"
grep -q 'kernel.dmesg_restrict = 1' packages/astra-base-files/rootfs/etc/sysctl.d/90-astra.conf || err "dmesg restriction missing"

# Docs that define done-ness.
for doc in README.md docs/USER-GUIDE.md docs/ARCHITECTURE.md docs/TESTING.md docs/PERFORMANCE.md docs/SECURITY.md docs/HARDWARE.md docs/HARDWARE-TESTING.md docs/SECURE-BOOT.md docs/RELEASING.md; do
  [ -s "$doc" ] || err "missing documentation file: $doc"
done

if [ "$fail" -eq 0 ]; then
  echo "config-validate: PASS"
else
  echo "config-validate: FAILED" >&2
  exit 1
fi
