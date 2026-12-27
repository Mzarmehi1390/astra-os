# Astra OS Security Model and Audit

This document records the security review of Astra OS defaults, the concrete
hardening measures applied, the limits of what has been verified, and the
residual risks accepted after Cycle 5. It is an engineering review, **not an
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
  no BIOS password management). The installed GRUB menu also includes a
  single-user recovery shell entry (`init=/bin/bash`) that gives a root shell
  on the physical console without a password; it does not weaken remote login,
  but anyone with physical console access can already edit kernel command
  lines unless GRUB itself is password-protected. The entry is explicitly
  labelled "no password" in the boot menu and documented in the User Guide.

## Hardening applied

| Area | Measure | Where |
|---|---|---|
| Repository transport | Debian `trixie`, `trixie-updates` and `trixie-security` sources use HTTPS through `deb.debian.org` with `ca-certificates` | `usr/share/astra/apt/sources.list` |
| APT integrity | `Acquire::AllowInsecureRepositories "false"`, `Acquire::AllowDowngradeToInsecureRepositories "false"`, explicit `Acquire::https::Verify-Peer "true"` and `Acquire::https::Verify-Host "true"`, `APT::Get::AllowUnauthenticated "false"`; Debian Release signatures remain mandatory | `/etc/apt/apt.conf.d/90astra` |
| Kernel hardening | `kernel.kptr_restrict=2`, `kernel.dmesg_restrict=1`; protected hardlinks, symlinks, FIFOs and regular files | `/etc/sysctl.d/90-astra.conf` |
| Root account | Installer locks root password login (`passwd -l root`) and verifies state `L`/`LK`; admin uses a named account with `sudo` | `astra-installer` |
| Privilege escalation | Passwordless sudo limited to `/usr/bin/astra-tui` and `/usr/bin/astra-firstboot` for `%astra-tui`; file owned `root:root`, mode `0440`, validated with `visudo -cf` in package postinst and target verification | `astra-base-files`, installer |
| Password handling | TUI and first-boot validation keep passwords out of argv and logs; user creation/password changes and `astra-ctl user` pass credentials to `chpasswd` via stdin (`--password-stdin` or mode-0600 `--password-file`); unattended installer supports `--password-file` (first line read; mode 0600 file recommended) and QEMU automation uses a mode-0600 temp file; TUI Wi-Fi connect passes the secret to `nmcli --ask` via stdin instead of argv | `astra-ctl`, `astra-tui`, `astra-installer`, `astra-autotest` |
| Account and group safety | `astra-ctl user` validates login/group names, full names and passwords; refuses deleting root, logged-in accounts and the only administrative account; refuses removing the only administrator from its last administrative group; refuses deleting system groups (GID <1000 or 65534), primary groups and groups that still have members; refuses unlocking accounts without a usable password hash; rolls back a newly created account if `chpasswd` fails; never prints password hashes (`core_shadow_state` returns only a lock-state token). `astra-ctl health` checks account/group/shadow consistency, missing primary groups, orphan memberships and group/world-writable passwd/group/shadow/sudoers files | `astra-ctl`, `core-lib.sh`, `astra-tui` |
| Package repair safety | `astra-ctl repair` detects held dpkg/apt locks with `flock -n` and fails clearly instead of racing another package manager; it requires a readable dpkg status database and verifies `dpkg --audit` is empty after `dpkg --configure -a`, `apt-get -f install -y` and `apt-get check` | `astra-ctl`, `core-lib.sh` |
| Boot/recovery behavior | Installed GRUB menu gains a generated single-user recovery shell entry only when `/etc/fstab` has a root UUID entry and a matching kernel/initramfs pair exists; `astra-ctl boot-status` reports systemd degraded/failed units, boot artifact/root-UUID/fstab checks, root mount state and current/previous-boot error journal entries. The recovery entry is covered by the signed GRUB chain on Secure Boot systems and boots the installed kernel/initramfs | `41_astra_recovery`, `astra-ctl` |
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

## Cycle 5 security review notes

- **User/group management boundary**: the CLI and TUI share `astra-ctl user`
  for local account changes. Inputs are validated before calling `adduser`,
  `chpasswd`, `userdel`, `usermod`, `gpasswd`, `groupadd` and `groupdel`;
  passwords travel via stdin or a readable password file and are never placed
  in argv/display strings (Rust unit tests assert this for the TUI job specs).
  Deletion/removal guards prevent accidentally deleting root, the active
  account or the only administrative account, and prevent deleting system or
  non-empty groups. Residual: a privileged operator can still use standard
  `usermod`/`passwd` commands directly; file locking during manual edits of
  `/etc/passwd` remains the operator's responsibility.
- **GRUB recovery shell**: the installed menu has a single-user
  `init=/bin/bash` entry for recovery when the locked root password would
  otherwise block systemd rescue mode. It requires no password on the physical
  console. This is a deliberate physical-access recovery path, not a network
  exposure; systems needing console security should set a GRUB password at
  firmware/bootloader level. The generator is conservative (skips without a
  root UUID and matching kernel/initramfs pair) and is unit-tested; booting the
  entry itself is not automated in QEMU (the kernel/initramfs pair is the same
  one used by the normal entry, and recovery from bootloader damage remains
  covered by `astra-boot-repair` tests).
- **Package lock and repair safety**: `astra-ctl repair` now checks
  `/var/lib/dpkg/lock-frontend`, `/var/lib/dpkg/lock` and
  `/var/lib/apt/lists/lock` before modifying package state, and verifies
  `dpkg --audit` is clean afterward. The failure path (lock held) is exercised
  in the installed QEMU test.
- **Password hash privacy**: new `core-lib.sh` shadow helpers inspect only the
  lock-state shape of the password field and return tokens such as `locked`,
  `unlocked`, `no-password` or `locked-no-hash`; they never emit a hash.
  `tests/security-audit.sh` guards against shell commands that could copy
  `/etc/shadow` into output, and `tests/unit/test-core.sh` checks the parser
  output contains no hash text.
- **Validation/health changes**: `astra-ctl health` now also checks
  passwd/group/shadow consistency, primary-group existence, orphan group
  memberships, fstab syntax/device availability/mountpoint directories, root
  mount read-only state, GRUB root UUID/kernel/initramfs references, account
  file group/world-writability, journal persistence directory, root lock state
  (root caller) and filesystem I/O errors (root caller). These checks are
  read-only; warnings do not fail health, failures do.
- **TUI**: package search no longer blocks the UI thread on `apt-cache`; it
  runs as a background job with streamed output and populates results on
  success. User TUI actions delegate to `astra-ctl user`; group removal
  validates membership before confirmation; service `v` status/journal uses a
  background job. Network `h` (DHCP restore) and `R` (NetworkManager restart)
  require confirmation.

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
- `tests/unit/test-core.sh` covers validation, permission-bit checks, shadow
  lock-state parsing (without hash output), userdb/fstab/GRUB audits, real
  flock lock detection and recovery menuentry generation.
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
  invalid-command failures, exercise `astra-ctl storage`, `network status`,
  `boot-status` (including a transient failed unit and recovery) and the
  `astra-ctl user` create/password/lock/unlock/group/delete lifecycle with
  guard failures and consistency audit, confirm the GRUB recovery shell entry
  exists, exercise the dpkg-lock failure path and interrupted-package repair,
  launch the Control Center, use the embedded PTY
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
- `astra-ctl health` validates sudoers syntax as root, package/dpkg database
  consistency, user/group/shadow consistency, account/sudo file permissions,
  fstab syntax/device availability, root mount state, kernel/initramfs/GRUB
  references and root UUID, root filesystem usage, GRUB files, journal
  persistence, package locks (root), root lock state (root), filesystem I/O
  errors (root), APT sources and NTP status.

## Known limitations

- Physical hardware and firmware security (Secure Boot acceptance on real
  firmware, TPM, BIOS passwords) are not validated.
- Signed Secure Boot components are Debian upstream packages; there is no
  Astra signing workflow for custom kernels/GRUB. Existing Debian dual-boot
  preservation of `/EFI/debian/grub.cfg` uses an unsigned fallback chain.
- Physical access to an installed system or its disk is not protected beyond
  account passwords (no disk encryption is configured by default). The GRUB
  recovery shell entry is intentionally passwordless on the physical console;
  secure console access requires a bootloader password configured separately.
  Booting the recovery entry itself is config-verified, not QEMU-boot-tested.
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
