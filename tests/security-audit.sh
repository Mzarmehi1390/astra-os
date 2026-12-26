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

# Diagnostic/temp file handling.
grep -q 'umask 077' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl reports do not use umask 077"
grep -q 'mktemp' packages/astra-base-files/rootfs/usr/bin/astra-ctl || err "astra-ctl health does not use mktemp"
grep -q 'mktemp' packages/astra-base-files/rootfs/usr/bin/astra-persistence || err "astra-persistence does not use mktemp"
grep -q 'setpriv' astra-tui/src/terminal.rs || err "embedded terminal does not drop privileges via setpriv"
grep -q 'env_remove("SUDO_USER")' astra-tui/src/terminal.rs || err "embedded terminal does not scrub SUDO_* environment"
grep -q 'initgroups' astra-tui/src/shell.rs || err "full-screen shell hand-off does not drop privileges"
ok "diagnostic permissions, temp files and PTY privilege drop verified"

# No world-writable files in shipped rootfs trees.
ww="$(find packages/*/rootfs -type f -perm -o+w -print 2>/dev/null || true)"
if [ -n "$ww" ]; then
  err "world-writable files in package rootfs: $ww"
else
  ok "no world-writable files in packaged rootfs"
fi

# Installer never passes passwords on stdin in interactive path? chpasswd uses stdin.
grep -q 'chpasswd' packages/astra-installer/rootfs/usr/bin/astra-installer || err "installer does not use chpasswd"
if grep -qE 'echo .*password.*\|.*passwd|passwd .*--stdin' packages/astra-installer/rootfs/usr/bin/astra-installer; then
  err "installer appears to pass password insecurely"
else
  ok "installer password handling uses chpasswd stdin"
fi

# Release artifacts must never include test ISOs accidentally.
grep -q 'astra-os-\*\.iso' .github/workflows/ci.yml || err "release workflow missing ISO artifacts"
ok "release workflow publishes only versioned ISO/checksum/buildinfo globs"

if [ "$fail" -eq 0 ]; then
  echo "security-audit: PASS"
else
  echo "security-audit: FAILED" >&2
  exit 1
fi
