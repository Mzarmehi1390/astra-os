# Astra OS Security Model and Audit

This document records the security review of Astra OS defaults, the concrete
hardening measures applied, the limits of what has been verified, and the
residual risks accepted after Cycle 4. It is an engineering review, **not an
independent penetration test or certification**.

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
- **Boot integrity**: Secure Boot uses upstream Debian signed components
  (Microsoft-signed shim, Debian-signed GRUB, signed kernels) for amd64 and
  arm64 live ISOs and installed/portable systems. Enforcement (`SecureBoot=1`)
  is QEMU-verified; physical firmware is unverified. Existing Debian
  dual-boot preservation of `/EFI/debian/grub.cfg` falls back to an unsigned
  chain. See [SECURE-BOOT.md](SECURE-BOOT.md).
- **Physical access**: direct access to an installed disk or a booted live
  session is outside the OS's protection boundary (no default disk encryption,
  no BIOS password management).

## Hardening applied

| Area | Measure | Where |
|---|---|---|
| Repository transport | Debian `trixie`, `trixie-updates` and `trixie-security` sources use HTTPS through `deb.debian.org` with `ca-certificates` | `usr/share/astra/apt/sources.list` |
| APT integrity | `Acquire::AllowInsecureRepositories "false"`, `Acquire::AllowDowngradeToInsecureRepositories "false"`, explicit `Acquire::https::Verify-Peer "true"` and `Acquire::https::Verify-Host "true"`, `APT::Get::AllowUnauthenticated "false"`; Debian Release signatures remain mandatory | `/etc/apt/apt.conf.d/90astra` |
| Kernel hardening | `kernel.kptr_restrict=2`, `kernel.dmesg_restrict=1`; protected hardlinks, symlinks, FIFOs and regular files | `/etc/sysctl.d/90-astra.conf` |
| Root account | Installer locks root password login (`passwd -l root`) and verifies state `L`/`LK`; admin uses a named account with `sudo` | `astra-installer` |
| Privilege escalation | Passwordless sudo limited to `/usr/bin/astra-tui` and `/usr/bin/astra-firstboot` for `%astra-tui`; file owned `root:root`, mode `0440`, validated with `visudo -cf` in package postinst and target verification | `astra-base-files`, installer |
| Password handling | TUI and first-boot validation keep passwords out of argv and logs; user creation/password changes pass credentials to `chpasswd` via stdin; unattended installer supports `--password-file` (first line read; mode 0600 file recommended) and QEMU automation uses a mode-0600 temp file; TUI Wi-Fi connect passes the secret to `nmcli --ask` via stdin instead of argv | `astra-tui`, `astra-installer`, `astra-autotest` |
| Installer confirmation and target validation | Whole-disk erase requires `--defaultno` whiptail confirmation plus typing the exact disk path; unattended mode requires `--unattended` and `--yes`; live-source disk rejected; mounted partitions block both wipe and free-space writes; target must be a whole disk (LV/partition rejected); immediately before formatting the installer re-validates device identity/size/live/mount state and (free mode) unchanged layout/ESP, logging `Pre-write validation OK` | `astra-installer` |
| Boot-repair validation | `--root` must be a partition whose filesystem is an Astra OS root; an ESP referenced by installed fstab must belong to the target disk and be vfat; missing kernel/initramfs are restored only from the matching live system; ambiguous/cross-disk layouts fail safely | `astra-boot-repair` |
| Running services | Explicit minimal package set with no X11/Wayland and no SSH server; periodic APT/man-db/dpkg timers disabled, NetworkManager-wait-online/`systemd-networkd` service,socket,wait-online/e2scrub/ModemManager masked or disabled (`astra-loopback.service` brings up loopback); journald capped (64 MiB system, 32 MiB runtime) | package list, presets, hooks |
| Destructive actions in TUI | Package removal, service stop/disable, reboot/poweroff, package upgrade/autoremove/repair, process kill (protects PID 1 and the TUI process), user deletion (protects root and the logged-in account), and filesystem unmount (protects `/`, `/boot`, `/boot/efi` and live mounts) require confirmation; mounted/unmounted device operations use explicit tools (`mount`, `umount`) | `astra-tui` |
| Installer recovery | SIGINT/SIGTERM/ERR traps retain the log on the target when possible, unmount recursively and print concrete recovery guidance without claiming data preservation in wipe mode | `astra-installer` |
| First boot | One-time marker created by the installer; wizard and unattended validation use the same root-only validation path; `--check` is available to the narrow sudo rule | `astra-firstboot` |
| Embedded terminal | Real Bash runs on a pseudo-terminal owned by `astra-tui` (`portable-pty`); when the TUI runs as root via `sudo`, the shell drops to the invoking account with `setpriv --init-groups`; terminal close attempts graceful exit, then SIGHUP, then kill/wait/reap to avoid leftover shells | `astra-tui/src/terminal.rs` |
| Diagnostics and privacy | `astra-ctl report` and both `hwinfo` formats write with umask 077 (mode 0600) when given a file. `hwinfo` redacts MAC addresses (including in `ip`/`dmesg`/efibootmgr output), does not print Wi-Fi SSIDs or NetworkManager connection names, omits DMI serial numbers and reads no credential files; it also lists listening sockets for network-exposure review | `astra-ctl` |

## Cycle 4 security review notes

Reviewed accepted risks from Cycle 3 and concrete changes made:

- **Passwords in process arguments**: `astra-installer --password` remains
  supported for compatibility (documented residual risk), but a new
  `--password-file FILE` option reads the first line of a file without argv
  exposure. All QEMU automation now creates a mode-0600 temporary password file
  and passes `--password-file`; unit tests cover first-line/CR/empty/unreadable
  handling.
- **Wi-Fi credentials**: TUI Wi-Fi connect helpers now build an `nmcli -w 30
  --ask device wifi connect "$SSID"` job whose password is written to stdin
  only; display text masks it and Rust unit tests assert the password is absent
  from argv/display. Residual: NetworkManager stores the connection profile
  (including PSK) in root-only system-connection files; `nmcli --ask` behavior
  could vary across NetworkManager versions; manual shell commands that put
  `password` in argv remain the operator's choice.
- **Installer privileged commands / storage safety**: every destructive run
  re-validates whole-disk identity, size, live-medium/mount state and free
  region/ESP immediately before writing; LVs/partitions are rejected as target
  disks. Residual: the live medium itself is trusted; the installer runs with
  root in a chroot and relies on installed Debian packages; physical I/O errors
  and firmware/hardware faults are not simulated in QEMU.
- **Boot-repair device validation**: explicit `--root` must be an Astra root
  partition; fstab-referenced ESP must be vfat on the same parent disk; wrong
  root fails safely before writing. Residual: repair mounts and executes the
  installed target's own bootloader tools (a compromised installed root can
  execute code during repair, as expected from an administrator-chosen rescue
  target).
- **TUI root boundary**: `%astra-tui` members still run the Control Center
  process as root for privileged operations; only the Shell module drops
  privileges for interactive Bash. The UI validates inputs and uses `sudo -n --`
  for job arguments, but the process boundary is coarse. Residual accepted; no
  sandbox or privilege-separated daemon is implemented.
- **PTY lifecycle/privileges**: privilege drop via `setpriv --init-groups`,
  scrubbing of `SUDO_USER`/`SUDO_UID`/`SUDO_GID`, foreground-job close/reap unit
  test and booted-system job-control/F10 cleanup tests are retained; no new
  privilege leak was found in this review.
- **APT signature/package integrity**: HTTPS peer and host verification are now
  explicit; `AllowInsecureRepositories=false` and
  `AllowUnauthenticated=false` remain; no `trusted=yes` repositories.
  Residual: trust rests on Debian's archive keyring and HTTPS; installed
  package file integrity relies on dpkg metadata (no debsums/IMA by default);
  third-party repositories added later are the operator's responsibility.
- **Diagnostics/permissions**: hwinfo redaction and machine-readable format
  are covered by static audit checks, live in-guest checks (raw MAC scan) and
  installed-system checks; reports are mode 0600. Residual: reports still
  include model names, IP addresses, filesystem labels/UUIDs and kernel command
  line; review before publishing.
- **Default services/network exposure**: no SSH server package; default
  listening services are reported by `astra-ctl hwinfo` (`ss -lntup`) and the
  installed validation asserts port 22 is not listening. Residual: there is no
  firewall (minimal image, no inbound service expected); packages installed
  later may open sockets.
- No formal penetration test was performed; findings are engineering review
  results with automated regression coverage where practical.

## Verified checks

The following are exercised automatically in CI/QEMU:

- `visudo -c` passes on the packaged sudoers drop-in and inside the installed
  target during installation.
- `tests/security-audit.sh` (CI unit job) statically verifies: command-specific
  `NOPASSWD` sudoers rules (no `ALL` wildcard), installer root-password lock
  and verification, HTTPS-only APT sources with mandatory signatures (no
  `trusted=yes`), explicit HTTPS peer/host verification, kernel/fs hardening
  sysctls, absence of SSH server/graphical stack packages, networkd disabled
  in preset, `umask 077` report handling, mktemp use in health tooling, hwinfo
  redaction/no credential files, PTY privilege drop (`setpriv`, `SUDO_*`
  scrubbing, `initgroups`), Wi-Fi password stdin handling, installer
  `--password-file`/pre-write validation/whole-disk checks, boot-repair
  device-ownership checks, no world-writable files in package rootfs, no SSH
  listener expectation/checks, benchmark/recovery regression assertions, and
  release workflow ISO artifact globs.
- `tests/unit/test-installer.sh` covers validation helpers and
  `read_password_file` behavior.
- `astra-selftest` checks release identity, package integrity (`dpkg --audit`),
  presence of admin/installer tools, systemd as PID 1, NetworkManager active,
  loopback networking, writable runtime storage, and absence of any display
  server.
- QEMU installation tests verify the target `sudoers`, fstab UUIDs, kernel and
  initramfs, GRUB menu references to the root UUID and a kernel, EFI files and
  fallback loader, locked root password and administrator group membership
  before reporting success; every install scenario asserts the `Pre-write
  validation OK` log line.
- Installed-system tests verify the created administrator can log in, run
  `astra-selftest`, execute the passwordless first-boot validator and the
  serial-driven interactive first-boot wizard, run `astra-bench` (requiring a
  complete, positive boot-time measurement), exercise
  `astra-ctl health/logs/report/repair/hwinfo` (both human and `--machine`,
  mode 0600, redaction of raw MACs, new required keys, invalid option, no SSH
  port 22 listener) including unwritable-path, missing journalctl and
  invalid-command failures, launch the Control Center, use the embedded PTY
  terminal with job control and F10 cleanup, and open the full-screen Bash
  hand-off.
- QEMU live tests verify the machine-readable hwinfo check and MAC redaction
  inside the live system before running the full selftest.
- QEMU portable USB tests boot with fresh NVRAM via the removable fallback
  loader, verify staged package/user/group/config persistence and verify the
  attached host disks are unmodified by SHA-256. The dual-boot test verifies
  existing partitions and EFI files remain byte-identical and the existing OS
  still boots through its preserved fallback loader. Windows-like and LVM
  fixtures verify preservation and byte-identical data; these are fixtures,
  not real Windows/BitLocker/LUKS/RAID functional tests.
- Network tests verify no `systemd-networkd` service/socket/process runs
  alongside NetworkManager and that DHCP/DNS/routing, static IPv4, DHCP
  restore and NetworkManager restart recovery work.
- Secure Boot tests (both architectures) verify live ISO enforcement,
  installed enforcement, signed kernel update/reinstall, portable USB fallback
  and corrupted-fallback negative behavior; boot-repair recovery tests assert
  `chain=signed` on UEFI repairs.
- `astra-ctl health` validates sudoers syntax as root, package database
  consistency, root filesystem usage, kernel/initramfs presence, GRUB files,
  APT sources and NTP status.

## Known limitations

- Physical hardware and firmware security (Secure Boot acceptance on real
  firmware, TPM, BIOS passwords) are not validated.
- Signed Secure Boot components are Debian upstream packages; there is no
  Astra signing workflow for custom kernels/GRUB. Existing Debian dual-boot
  preservation of `/EFI/debian/grub.cfg` uses an unsigned fallback chain.
- Physical access to an installed system or its disk is not protected beyond
  account passwords (no disk encryption is configured by default).
- The live user has passwordless sudo by design; do not treat a booted live
  session as a security boundary.
- `--password` remains available for compatibility; values supplied that way
  are visible in process listings. Automation uses `--password-file`. The TUI
  Wi-Fi path passes secrets via stdin, but manual shell commands and
  NetworkManager's stored connection profiles remain part of the trust model.
- The TUI process runs as root for `%astra-tui` members with only the Shell
  module dropping privileges; this coarse boundary is accepted.
- Package trust relies on Debian repository signatures and HTTPS; third-party
  repositories and packages installed later are the operator's responsibility.
- There is no firewall enabled by default; services present in the minimal
  image are limited to systemd, NetworkManager, journald and getty/local
  consoles (no SSH daemon). Installed packages can add listeners.
- Diagnostic reports can contain identifying machine/network details even
  after redaction; review before sharing.
- No formal penetration test or independent security certification exists.
