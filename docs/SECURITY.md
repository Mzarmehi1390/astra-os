# Astra OS Security Model and Audit

This document records the security review of Astra OS defaults, the concrete
hardening measures applied, and the limits of what has been verified. It is an
engineering audit, not an independent penetration test or certification.

## Trust model

- **Installed systems** have one administrator account created by the installer
  with a password chosen by the operator. That account is a member of the
  `sudo` and `astra-tui` groups. Direct `root` password login is locked by the
  installer; administrative commands go through `sudo` (password required) or
  the Control Center's narrow passwordless rule.
- **The `astra-tui` group is an administrative group.** Members may run
  `/usr/bin/astra-tui` and `/usr/bin/astra-firstboot` as root without a
  password through `/etc/sudoers.d/astra-tui`. The Control Center's Shell
  module drops back to the invoking account (`SUDO_USER`) before starting
  Bash; commands inside that Bash that need root use `sudo`.
- **Live medium**: the live user `astra` logs in automatically on `tty1` and
  has the standard Debian Live passwordless `sudo` policy. Anyone with physical
  access to a booted live medium therefore has administrative access; this is
  inherent to a live rescue/installation session. Installed systems remove the
  live user, live autologin and live-config sudoers drop-in.
- **Secure Boot is not implemented.** GRUB EFI binaries are unsigned
  (`--uefi-secure-boot disable`); validation firmware boots with Secure Boot
  off. Firmware-level boot integrity is outside the current scope; see
  [SECURE-BOOT.md](SECURE-BOOT.md) for requirements and limitations.

## Hardening applied

| Area | Measure | Where |
|---|---|---|
| Repository transport | Debian `trixie`, `trixie-updates` and `trixie-security` sources use HTTPS through `deb.debian.org` with `ca-certificates` | `usr/share/astra/apt/sources.list` |
| APT integrity | `Acquire::AllowInsecureRepositories "false"`, `Acquire::AllowDowngradeToInsecureRepositories "false"`, `APT::Get::AllowUnauthenticated "false"`; Debian Release signatures remain mandatory | `/etc/apt/apt.conf.d/90astra` |
| Kernel hardening | `kernel.kptr_restrict=2`, `kernel.dmesg_restrict=1`; protected hardlinks, symlinks, FIFOs and regular files | `/etc/sysctl.d/90-astra.conf` |
| Root account | Installer locks root password login (`passwd -l root`) and verifies state `L`/`LK`; admin uses a named account with `sudo` | `astra-installer` |
| Privilege escalation | Passwordless sudo limited to `/usr/bin/astra-tui` and `/usr/bin/astra-firstboot` for `%astra-tui`; file owned `root:root`, mode `0440`, validated with `visudo -cf` in package postinst and target verification | `astra-base-files`, installer |
| Password handling | TUI and first-boot validation keep passwords out of argv and logs; user creation and password changes pass credentials to `chpasswd` over stdin | `astra-tui`, `astra-installer` |
| Installer confirmation | Whole-disk erase requires `--defaultno` whiptail confirmation plus typing the exact disk path; unattended mode requires both `--unattended` and `--yes`; live-source disk is rejected; mounted partitions block wipe mode | `astra-installer` |
| Running services | Explicit minimal package set with no X11/Wayland; periodic APT/man-db/dpkg timers disabled, NetworkManager-wait-online/`systemd-networkd` service,socket,wait-online/e2scrub/ModemManager masked or disabled (`astra-loopback.service` brings up loopback); journald capped (64 MiB system, 32 MiB runtime) | package list, presets, hooks |
| Destructive actions in TUI | Package removal, service stop/disable, reboot/poweroff, package upgrade/autoremove/repair, process kill (protects PID 1 and the TUI process), user deletion (protects root and the logged-in account), and filesystem unmount (protects `/`, `/boot`, `/boot/efi` and live mounts) require confirmation; mounted/unmounted device operations use explicit tools (`mount`, `umount`) | `astra-tui` |
| Installer recovery | SIGINT/SIGTERM/ERR traps retain the log on the target when possible, unmount recursively and print concrete recovery guidance without claiming data preservation in wipe mode | `astra-installer` |
| First boot | One-time marker created by the installer; wizard and unattended validation use the same root-only validation path; `--check` is available to the narrow sudo rule | `astra-firstboot` |
| Embedded terminal | Real Bash runs on a pseudo-terminal owned by `astra-tui` (`portable-pty`); when the TUI runs as root via `sudo`, the shell drops to the invoking account with `setpriv --init-groups`; terminal close attempts graceful exit, then SIGHUP, then kill/wait/reap to avoid leftover shells | `astra-tui/src/terminal.rs` |
| Diagnostics | `astra-ctl report` writes with umask 077 when given a file and contains system state only (no passwords or shadow hashes) | `astra-ctl` |

## Cycle 3 security audit notes

- Audited: default users/groups (created admin in `sudo` and `astra-tui`;
  root password locked), sudoers drop-in, systemd presets/services (no
  systemd-networkd, no SSH daemon, ModemManager masked), sysctl hardening,
  APT HTTPS + signature enforcement, installer root requirement/live-source
  protection/`--yes` safeguard, TUI input validation and `sudo -n --` job
  argument passing, embedded PTY privilege drop/cleanup, diagnostic report
  permissions (`umask 077`), temp file locations, and recovery tooling.
- Fixes included in this cycle: `astra-bench` standardized sampling; new
  `astra-ctl hwinfo` writes mode 0600; `astra-boot-repair` validates device
  arguments, mounts only the target root/ESP and preserves existing fallback
  loaders; installer signed-chain handling avoids overwriting another OS's
  `/EFI/debian/grub.cfg`; package rootfs has no world-writable files.
- Remaining accepted limitations: unattended installer accepts `--password` in
  argv (visible briefly in process list/automation logs); Wi-Fi passwords
  passed to `nmcli` in program arguments during connect may be briefly visible
  to local process listings; the TUI process runs as root for `%astra-tui`
  members; no disk encryption is enabled by default; no SSH firewall needed
  because no SSH server is installed; physical firmware security remains
  unverified.

## Verified checks

The following are exercised automatically in CI/QEMU:

- `visudo -c` passes on the packaged sudoers drop-in and inside the installed
  target during installation.
- `tests/security-audit.sh` (CI unit job) statically verifies: command-specific
  `NOPASSWD` sudoers rules (no `ALL` wildcard), installer root-password lock
  and verification, HTTPS-only APT sources with mandatory signatures (no
  `trusted=yes`), kernel/fs hardening sysctls, absence of SSH server/graphical
  stack packages, networkd disabled in preset, `umask 077` report handling,
  mktemp use in health tooling, PTY privilege drop (`setpriv`, `SUDO_*`
  scrubbing, `initgroups`), no world-writable files in package rootfs, and
  release workflow ISO artifacts.
- `astra-selftest` checks release identity, package integrity (`dpkg --audit`),
  presence of admin/installer tools, systemd as PID 1, NetworkManager active,
  loopback networking, writable runtime storage, and absence of any display
  server.
- QEMU installation tests verify the target `sudoers`, fstab UUIDs, kernel and
  initramfs, GRUB menu references to the root UUID and a kernel, EFI files and
  fallback loader, locked root password and administrator group membership
  before reporting success.
- Installed-system tests verify the created administrator can log in, run
  `astra-selftest`, execute the passwordless first-boot validator and the
  serial-driven interactive first-boot wizard, run `astra-bench`, exercise
  `astra-ctl health/logs/report/repair` (including unwritable-path, missing
  journalctl and invalid-command failures), launch the Control Center, use the
  embedded PTY terminal with job control and F10 cleanup, and open the
  full-screen Bash hand-off.
- QEMU portable USB tests boot with fresh NVRAM via the removable fallback
  loader, verify staged package/user/group/config persistence and verify the
  attached host disks are unmodified by SHA-256. The dual-boot test verifies
  existing partitions and EFI files remain byte-identical and the existing OS
  still boots through its preserved fallback loader.
- Network tests verify no `systemd-networkd` service/socket/process runs
  alongside NetworkManager and that DHCP/DNS/routing, static IPv4, DHCP
  restore and NetworkManager restart recovery work.
- `astra-ctl health` validates sudoers syntax as root, package database
  consistency, root filesystem usage, kernel/initramfs presence, GRUB files,
  APT sources and NTP status.

## Known limitations

- No Secure Boot signing/verification workflow exists.
- Physical access to an installed system or its disk is not protected beyond
  account passwords (no disk encryption is configured by default).
- The live user has passwordless sudo by design; do not treat a booted live
  session as a security boundary.
- Unattended installer invocations accept `--password` on the command line;
  that value is visible in process listings for the duration of the installer
  run and may appear in automation logs. The QEMU autotest uses a disposable
  test password. Interactive and first-boot password prompts are masked.
- Package installation/update trust relies on Debian repository signatures and
  HTTPS; third-party repositories added later are the operator's
  responsibility.
- There is no firewall enabled by default; services present in the minimal
  image are limited to systemd, NetworkManager, journald, getty/SSH-less local
  consoles and the Astra tools.
- Privilege separation inside the Control Center is coarse: the binary runs as
  root when launched through the `astra-tui` group rule, and its Shell module
  drops privileges only for the interactive Bash session.
- Physical hardware and firmware security (Secure Boot, TPM, BIOS passwords)
  are not validated.
