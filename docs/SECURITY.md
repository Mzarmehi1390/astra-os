# Astra OS Security Model and Audit

This document records the security review of Astra OS defaults, the concrete
hardening measures applied, the limits of what has been verified, and the
residual risks accepted after Cycle 9. It is an engineering review, **not an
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
  chain. Secure Boot together with an encrypted `luks-lvm` root is
  QEMU-verified on amd64 (OVMF) and arm64 (AAVMF) with fresh Microsoft-keyed
  NVRAM; physical firmware and TPM2 automatic unlock remain
  unverified/evaluated-only. See [SECURE-BOOT.md](SECURE-BOOT.md).
- **Physical access**: direct access to an installed disk or a booted live
  session is outside the OS's protection boundary by default (standard installs
  have no disk encryption; optional `luks`/`luks-lvm` installer layouts encrypt
  the root partition at rest and require the LUKS2 passphrase at boot, while
  `/boot` and the ESP remain unencrypted; Secure Boot protects the boot chain,
  not the encrypted root contents or a physical console user with the
  passphrase; TPM2 automatic unlock was evaluated but is not implemented, and
  manual passphrase unlock remains the only mechanism; see the installer
  section and TPM2 evaluation below). There is
  no firmware/BIOS password management. The installed GRUB menu also includes
  a single-user recovery shell entry (`init=/bin/bash`, root filesystem
  mounted `rw`) that gives a root shell on the physical console without a
  password on unencrypted installs (on encrypted layouts the initramfs still
  asks for the LUKS2 passphrase first); its selection was verified end-to-end
  in QEMU on the standard layout. Anyone with physical
  console access can already edit kernel command lines unless GRUB itself is
  password-protected, and can remove the disk. The entry is explicitly labelled
  "no password" in the boot menu and documented in the User Guide. It boots the
  same installed kernel/initramfs through the same signed GRUB chain and does
  not disable Secure Boot enforcement or modify the Secure Boot trust chain.
  Optional console protection is practical but not configured by default:
  generate a PBKDF2 password with `grub-mkpasswd-pbkdf2`, add
  `set superusers="root"` and `password_pbkdf2 root <hash>` in
  `/etc/grub.d/40_custom`, restrict normal/recovery entries with `--users` as
  appropriate, run `update-grub`, and set a firmware/BIOS password as well.
  Note that an attacker with physical disk access can still read unencrypted
  installs; a GRUB password is not a substitute for full-disk encryption.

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
| Boot-repair validation | `--root` must be a partition whose filesystem is an Astra OS root; an ESP referenced by installed fstab must belong to the target disk and be vfat; missing kernel/initramfs are restored only from the matching live system; ambiguous/cross-disk layouts, incomplete VGs and cross-disk `/boot`/PVs fail safely; LUKS key files must be mode 0600/not group-other writable; persistent repairs require `--yes` or interactive `y`; crypttab repair is keyless and keeps a backup; initramfs contents (cryptroot/LVM) are verified; only opened mappings/VGs are closed on cleanup | `astra-boot-repair` |
| RAID boot assembly | Only arrays in the Astra managed block of `/etc/mdadm/mdadm.conf` are considered; `raid save-config` writes atomically with backup and validation; boot assembly uses explicit UUID and exact configured members and never `--force`/`--run` degraded or unknown arrays; missing members leave the array inactive with an explicit log; no secrets involved | `raid-boot-assemble.sh`, `astra-raid-assemble.service`, `storage-lib.sh` |
| Installer failure cleanup | Cleanup state is computed from the real system after unmount/VG-deactivate/LUKS-close/temp-key removal and emitted as `ASTRA-INSTALLER: CLEANUP/STATE/RECOVERY`; failure-injection tests require mounts=0, inactive LUKS/VG, temp_key=absent and preserved unrelated partitions; cleanup never attempts destructive undo of completed writes | `astra-installer`, `astra-autotest` |
| TUI storage operations | New partition/LVM/LUKS/RAID mutations show the exact `astra-ctl` command, require explicit confirmation, validate inputs, and delegate safety/system-disk/dependency checks to `astra-ctl`; LUKS uses key-file paths only and the TUI never reads or stores key contents/passphrases in UI state or job metadata; long operations run as background jobs without blocking the UI thread | `astra-tui`, `storage-lib.sh` |
| Running services | Explicit minimal package set with no X11/Wayland and no SSH server; periodic APT/man-db/dpkg timers disabled, NetworkManager-wait-online/`systemd-networkd` service,socket,wait-online/e2scrub/ModemManager/LVM monitoring units masked or disabled (`astra-loopback.service` brings up loopback); journald capped (64 MiB system, 32 MiB runtime) | package list, presets, hooks |
| Storage mutation guards | `astra-ctl storage` is root-only for mutations; validates device paths (no option-like/control/whitespace paths), resolves `/dev` block devices, rechecks device identity before destructive mkfs/LUKS/partition actions, refuses the running root/boot/EFI device (`storage_is_system_device`), refuses system disks for partition-table edits, refuses mounted filesystems/active swap, refuses whole disks with partitions for mkfs, previews changes and requires `--yes`/interactive confirmation; partition changes warn about other-OS partitions and never silently select a disk | `storage-lib.sh`, `core-lib.sh` |
| fstab integrity | Structured read-only validation (six fields, identifiers, duplicate mountpoints/sources, absolute/existing mountpoints, permissions, known/kernel-supported types, type mismatch, mount option syntax/conflicts, swap sources/files, USB `nofail`, read-only root). `add`/`remove`/`restore` back up `/etc/fstab` first to root-only mode-0700 `/var/backups/astra/fstab` (files 0600, `latest` symlink), validate the proposal, preserve owner/mode, replace atomically with `mktemp` in `/etc` + `mv`, verify hash and post-apply validation, and roll back from the backup on failure; invalid proposals never replace a valid fstab | `storage-lib.sh`, `core-lib.sh`, `astra-ctl` |
| Filesystem checking/repair | Filesystem type detected via `blkid`/`lsblk` before choosing `e2fsck`/`fsck.vfat`/`xfs_repair`/`btrfs`; missing utilities and unsupported types reported; diagnostic checks are read-only; repair is refused on mounted filesystems, requires `--repair --yes`, captures exit code/output, and is followed by a read-only verification check; root repair prints the offline live-medium command and explains why mounted root cannot be repaired safely | `storage-lib.sh`, `core-lib.sh` |
| LUKS/LVM/RAID handling | LUKS2 uses `cryptsetup --key-file FILE` paths only (contents never in argv/logs/output; world-writable key files refused, group/other-readable warn); mapping names restricted; open refuses duplicate mappings; close refuses mounted/active-swap/holder-bearing mappings; keyslot add/change/kill verify old/new keys and refuse removing the last slot; header backups are atomic, mode 0600, UUID/keyslot verified, and restore requires a closed container/matching UUID unless `--force`. LVM commands use full-device scanning and verify active state/mapper nodes; PV/VG/LV lifecycle, filesystem-aware extend, offline ext shrink validation, metadata backup/restore with safety backup, missing-PV diagnostics and partition-holder guards are implemented; metadata backups are root-only 0700/0600. RAID is explicit create/assemble/stop/status/members with UUID/member checks, system-disk and active-array guards, and degraded diagnostics (`mdadm` shipped, monitoring units disabled). Partition resize/flags/type and `storage recover` are guarded/read-only respectively. `lvm2`/`cryptsetup-bin`/`cryptsetup-initramfs`/`mdadm`/`xfsprogs`/`btrfs-progs` added, LVM/RAID monitoring services disabled | `storage-lib.sh`, package list, preset, hook, installer |
| Account database recovery | Backups validate ownership/permissions (passwd/group root:root 0644; shadow/gshadow root:shadow/root 0640/0600, not group/world-writable, shadow not world-readable), create root-only 0700 dirs/mode-0600 files with `sha256sum` manifest, refuse symlinks/non-regular files, verify checksums and content audit, never print password hashes, refuse overwriting valid differing data without `--force`, take `/etc/.pwd.lock` via `flock`, stage temp files in `/etc` with safe owner/mode, atomically replace, verify metadata/content/equality, keep a pre-restore safety backup and roll back on failure; no valid backup prints a safe manual path and leaves files untouched | `storage-lib.sh`, `core-lib.sh`, `astra-ctl` |
| Destructive actions in TUI | Package removal, service stop/disable, reboot/poweroff, package upgrade/autoremove/repair, process kill (protects PID 1 and the TUI process), user deletion (protects root and the logged-in account), filesystem unmount (protects `/`, `/boot`, `/boot/efi` and live mounts), filesystem repair (offers confirmation for unmounted supported filesystems; mounted devices show guidance), swap enable/disable (confirmation), and account backup (root job) require explicit action; all storage/fstab/fsck/status/swap jobs execute real `astra-ctl`/system tools non-blockingly | `astra-tui`, `astra-ctl` |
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

## Cycle 6 security review notes

- **Storage command argument and device validation:** destructive storage
  commands accept an explicit device/partition and reject empty, option-like
  (`-…`), whitespace, newline or non-block paths. Paths are resolved with
  `readlink -f` and must resolve under `/dev`; resolution is repeated and
  `lsblk` identity (MAJ:MIN/SIZE/MODEL) is compared immediately before
  mkfs/LUKS/partition operations. A residual TOCTOU window remains between the
  identity check and the native tool invocation (and udev names can be reused
  during hotplug); the preview/confirmation displays the resolved path and
  size, and ATA/NVMe hotplug races are not eliminated. Because commands use
  argv arrays/quoting (no `eval` or shell expansion of user input), metacharacter
  injection is avoided.
- **System-disk and mount-state protection:** mkfs/LUKS/fsck refuse the running
  root/boot/EFI device; partition create/delete refuse any disk hosting the
  running root/boot/EFI, any disk with mounted partitions or active swap, and
  mounted/active-swap target partitions. Other-OS partitions are reported as
  warnings before partition edits but are not individually locked; on a system
  disk partition changes are refused entirely. Root fsck repair is refused while
  mounted and prints the live-medium offline command. Mounted-state checks are
  snapshots and a concurrent mount/swap activation can race a subsequent
  destructive command; operators should not concurrently modify the same disk.
- **fstab replacement and rollback:** the original is saved in a root-only
  0700 directory (mode-0600 files, `latest` symlink), validation happens on a
  temporary file in `/etc`, owner/mode are copied from `/etc/fstab`, and the
  replacement is one same-filesystem `rename`. Post-apply hash/validation
  failures restore the backup atomically and emit a rollback marker. Residual:
  validation checks syntax/options, known filesystem types, device/UUID
  availability, mountpoint directories/permissions and simple type mismatch;
  it cannot verify every per-filesystem option semantically or guarantee a
  future boot when a device is later removed. A crash or power loss at the
  wrong instant can leave only the last complete file (or temp file in `/etc`);
  the backup directory remains intact. `storage fstab restore` accepts any
  readable backup path chosen by root and validates it before replacement.
- **Filesystem repair data-loss risk:** `fsck --repair --yes` invokes the
  native checker with its auto-repair defaults (`e2fsck -f -y`, `fsck.vfat
  -a`, `xfs_repair`, `btrfs check --repair`). Native repair can discard
  unrecoverable data; Astra verifies the resulting read-only check but cannot
  recover data lost by the checker. Repair on mounted filesystems is refused;
  diagnostic checks on mounted filesystems can report transient inconsistencies
  due to live writes and do not modify data.
- **LUKS secret handling:** only the key-file path is passed to `cryptsetup`
  (`--key-file "$keyfile"`) and printed in warnings/previews; the file content
  is never read into command arguments or output. The key file path is still
  visible to processes/root logs, and an attacker with access to the key file
  can unlock the volume; key-file permissions weaker than 0600 produce a
  warning, and key content is not zeroized after use (filesystem/OS limits).
  A key-file path is not validated to be outside world-readable locations
  beyond the mode warning. LUKS open does not mount or write fstab, and close
  refuses mappings that are mounted or active swap. No automatic unlock,
  keyslot rotation, header backup or passphrase UI is implemented.
- **LVM/RAID boundaries:** LVM commands run as root with `--config 'devices {
  use_devicesfile = 0 }'` so all block devices are scanned; this is deliberate
  for removable/imported disks but means LVM metadata scans every block device
  (an untrusted block device could influence LVM metadata parsing; native LVM
  is trusted). At the end of Cycle 6 only status and existing VG/LV
  activation/deactivation were implemented; Cycle 7 adds creation, resize,
  metadata recovery and diagnostics (see Cycle 7 notes below). `lvm2` and
  `cryptsetup-bin` add packages but no running daemon; LVM monitoring units are
  disabled to preserve the lean boot profile. At Cycle 6 RAID status was
  read-only and `mdadm` was not shipped; Cycle 7 adds `mdadm` and explicit
  array management (see below).
- **Account database recovery:** backups are root-only (0700/0600) because
  `/etc/shadow` contents are copied; output shows paths/labels only, never
  hashes. Restore validates backup ownership/private modes, regular files
  (symlinks rejected), manifest entries/checksums and content audit; it takes
  `/etc/.pwd.lock` with `flock`, keeps a pre-restore safety backup, installs
  staged files with explicit `root:root` 0644 or `root:shadow` 0640
  ownership/modes, verifies after replacement and rolls back if validation or
  equality fails. It refuses to overwrite a valid differing database without
  `--force`. Residual: other tools that modify accounts without taking
  `/etc/.pwd.lock` can race; manual edits outside the tool are the operator's
  responsibility; a restored backup can be older than recent legitimate
  account/password changes (the `--force` guard makes that deliberate); no
  backup encryption is provided beyond root-only filesystem permissions.
- **GRUB recovery entry security implications:** the entry is a deliberate
  passwordless physical-console root path (`init=/bin/bash`, rw root) needed
  because root login is locked. It does not weaken Secure Boot: the same
  signed GRUB chain loads the same installed kernel/initramfs and Secure Boot
  enforcement remains on; kernel lockdown is not enabled by Astra, so a
  console user with recovery access has full root. Physical-access assumptions:
  anyone with keyboard/console access can select recovery or edit boot entries
  unless GRUB is password-protected; firmware/BIOS passwords and GRUB
  superuser/password_pbkdf2 protection are practical optional hardening
  (documented in the User Guide/Security review) but not enabled by default,
  and a GRUB password does not protect data on a removed disk. The entry is
  QEMU-verified through `grub-reboot` next-entry selection, marker persistence
  and normal systemd boot recovery; Secure Boot enforcement was exercised on
  the ordinary signed install path and the entry uses the same chain, not a
  separate Secure Boot-enforced recovery-selection run. Prerequisite-missing
  behavior (no root UUID, missing initrd, missing fstab) skips the entry
  cleanly and is unit/guest tested.
- **TUI integration:** storage actions run through background jobs using
  `astra-ctl` with fixed argument arrays (`astra-ctl storage status|fstab
  check|fsck DEVICE [--repair --yes]|swap enable|disable PATH --yes`); no
  user-provided shell is constructed, device paths come from `lsblk` and are
  rechecked for `/dev/` safety, repair/swap require confirmations, mounted
  repair shows guidance instead of running, and fstab validation/status/swap
  status are read-only jobs. LUKS key-file operations and partition changes
  remain CLI-driven so secrets are never typed into a TUI input or displayed.
- **Package/service overhead:** `lvm2` and `cryptsetup-bin` are the only new
  package dependencies; they are used on demand and all LVM
  monitoring/polling services/sockets are disabled in preset and chroot hook.
  No storage daemon or timer runs at boot; QEMU checks assert those units are
  not active/enabled at boot and record package installed sizes.

## Verified checks

The following are exercised automatically in CI/QEMU:

- `visudo -c` passes on the packaged sudoers drop-in and inside the installed
  target during installation.
- `tests/security-audit.sh` (CI unit job) statically verifies: command-specific
  `NOPASSWD` sudoers rules (no `ALL` wildcard), installer root-password lock
  and verification, HTTPS-only APT sources with mandatory signatures (no
  `trusted=yes`), explicit HTTPS peer/host verification, kernel/fs hardening
  sysctls, absence of SSH server/graphical stack packages, networkd and LVM
  monitoring units disabled in preset, `umask 077` report handling, mktemp use
  in health tooling, hwinfo redaction/no credential files, PTY privilege drop
  (`setpriv`, `SUDO_*` scrubbing, `initgroups`), Wi-Fi password stdin handling,
  installer `--password-file`/pre-write validation/whole-disk checks,
  boot-repair device-ownership checks, storage safety guards (device
  resolution/identity, system-disk/mounted/active-swap refusals, root fsck
  offline guidance, fstab atomic rollback/backup metadata, LUKS key-file-only
  and mode warning, account DB lock/checksums/force guard/mode 0600),
  `lvm2-monitor.service` disabled, no world-writable files in package rootfs,
  no SSH listener expectation/checks, benchmark/recovery regression assertions,
  release workflow ISO artifact globs, and storage/recovery QEMU job wiring.
- `tests/unit/test-installer.sh` covers validation helpers and
  `read_password_file` behavior.
- `tests/unit/test-core.sh` covers validation, permission-bit checks, account
  database metadata ownership/mode audit, shadow lock-state parsing (without
  hash output), userdb/fstab/GRUB audits, fstab entry audit/add-remove
  rendering, fsck tool and argument mapping, parted free-region/partition-path
  helpers, real flock lock detection and recovery menuentry generation.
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
- QEMU storage safety tests (`storage-amd64`, disposable `/dev/vdb` and loop
  devices only) verify the safety guarantees on real booted systems: invalid
  fstab fixtures and atomic add/remove/restore/rollback with backup metadata
  and unchanged hash on rejected proposals; mounted ext4/vfat fsck diagnostics
  and repair refusal; root repair offline guidance; ext4 and vfat corruption
  detection, non-modification in read-only mode and verified repair; mkfs
  system/mounted/whole-disk guards and type/label verification; GPT/MS-DOS
  partition create/delete with system-disk/mounted/active-swap guards; swap
  partition/file enable/disable, signature checks, disk-full precheck and
  cleanup after interrupted swap-file creation; LUKS wrong-key failure,
  mounting close refusal, mapping/type verification and no key material in
  output; missing utility reporting; loop-device disappearance; account DB
  metadata tamper, checksum tamper, force guard, corrupt-current restore,
  metadata restoration and rollback; LVM fixture status/activate/deactivate
  with mapper verification.
- QEMU GRUB recovery-entry boot selection (`recovery-entry-amd64`) verifies
  normal boot, installed kernel/initramfs, recovery entry text, signed EFI
  files, prerequisite-missing generator behavior, `grub-reboot` arming,
  recovery boot through fresh UEFI NVRAM (`bash` PID 1, `init=/bin/bash`
  cmdline, rw ext4 root, boot files), persistent marker write, and the
  following normal systemd boot with marker verification and consumed
  `next_entry`.
- QEMU LVM fixture tests verify preserved PV bytes and `astra-ctl storage
  lvm` activation/deactivation with `/dev/mapper` checks and invalid/missing
  target failures. Cycle 7 disposable-disk tests additionally verify partition
  free/verify/flags/type and filesystem-aware resize shrink/grow with
  mounted/system-disk/holder guards and partial-state messaging; LVM PV/VG/LV
  creation, extend with filesystem growth, offline ext4 shrink validation,
  metadata backup/restore with safety backup and missing-PV diagnostics;
  LUKS dump/diagnose, add/change/kill keyslots, last-keyslot guard, header
  backup/verify/restore (mode 0600, closed-container requirement) and key
  privacy; RAID create/members/stop/explicit assemble with UUID mismatch guard
  and degraded diagnostics; ext2/3/xfs/btrfs mkfs and clean check/repair;
  read-only recovery diagnostics on clean and invalid-fstab systems; and
  LVM-root (`lvm`) boot plus encrypted-root install+boot with initramfs unlock
  for `luks` and `luks-lvm` on amd64 UEFI (`encrypted-root.sh`). Cycles 8/9 add
  arm64 `lvm`/`luks`/`luks-lvm` install+boot, Secure Boot + encrypted
  `luks-lvm` on amd64 (OVMF) and arm64 (AAVMF) with fresh Microsoft-keyed
  NVRAM, installer failure injection/rollback across all four layouts plus
  preflight failures, advanced boot repair (including invalid crypttab,
  interrupted/repeated LVM stress and boot-configuration backups), RAID
  persistence/config-corruption/rebuild across reboots, disposable-disk
  storage/TUI workflows on both architectures and interactive TUI destructive
  confirmation/cancellation/failed-job checks (see Cycle 9 notes above).
  Physical encrypted-storage hardware, TPM2 automatic unlock (evaluated, not
  implemented) and live incomplete-VG boot-repair execution remain unverified.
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
  `chain=signed` on UEFI repairs and the amd64/arm64 encrypted-root Secure Boot
  jobs verify signed-chain `luks-lvm` install+boot under OVMF/AAVMF enforcement
  with the initramfs unlock prompt.
- QEMU Cycle 8/9 suites verify installer failure cleanup/state reporting across
  `standard`/`lvm`/`luks`/`luks-lvm` without touching existing partitions,
  boot repair for `lvm`/`luks`/`luks-lvm` (including invalid crypttab rebuild,
  interrupted/repeated LVM repair cleanup, boot-configuration backups and
  initramfs content checks), RAID configuration persistence/validation/corruption
  recovery and boot behavior with degraded/missing/restored members and rebuild,
  and interactive TUI destructive confirmation/cancellation/failed-job/secret
  hygiene over serial on amd64 and arm64. `security-audit.sh` statically asserts
  the boot-repair/RAID/installer/TUI secret and safety guards.
- `astra-ctl health` validates sudoers syntax as root, package/dpkg database
  consistency, user/group/shadow consistency, account/sudo file permissions,
  fstab syntax/device availability, root mount state, kernel/initramfs/GRUB
  references and root UUID, root filesystem usage, GRUB files, journal
  persistence, package locks (root), root lock state (root), filesystem I/O
  errors (root), APT sources and NTP status.

## Cycle 7 security review notes

- **Encrypted-root passphrase handling:** the installer never passes LUKS key
  material in argv. Interactive installs write the passphrase to a mode-0600
  temporary file in `/run` removed by the cleanup trap; unattended installs
  require `--encryption-key-file FILE`, validate that it is a regular,
  readable, non-empty file with no group/other write permission (warn when
  group/other readable), reject empty first lines, read only the first line
  (trailing CR/LF stripped), normalize it into a mode-0600 no-trailing-newline
  `/run` temp file (so the keyslot matches the initramfs prompt's typed line),
  and pass only file paths to `cryptsetup` (`luksFormat --key-file`,
  `open --key-file`, then close the mapping). The temp file is removed on
  success and failure; the passphrase is not copied to the target,
  `/etc/crypttab` contains no key path (`cryptroot UUID=<uuid> none luks,initramfs`), and
  installer logs record only layout status, not secret contents. Interactive
  passphrases must be at least 8 characters; the QEMU automation uses a
  mode-0600 host file and never places the passphrase in QEMU/installer argv.
- **LUKS key files and header backups:** all LUKS commands use
  `storage_keyfile_check`: missing/unreadable/empty files fail, group/other-writable
  files are refused, and group/other-readable files warn. Key contents are
  never read into variables for output, argv or logs; only paths are printed.
  Header backups are created in the same directory as the target via a temporary
  file with `umask 077`, verified by `luksDump`/UUID, `chmod 0600`, and moved
  atomically (refusing to overwrite unless `--force`). Restore requires the
  container to be closed (no active mapping, mount, swap or holders), verifies
  UUID by default (override only with `--force`) and verifies UUID/keyslots
  after restore. Keyslot management verifies the new key works and the old key
  is removed/disabled where applicable, and `kill-slot` refuses the last active
  keyslot after confirming a remaining key unlocks another slot.
- **Privileged storage commands and races:** all mutating `astra-ctl storage`
  commands require root, validate names/devices, capture device identity before
  changes where practical, re-check identity before destructive writes, preview
  and require confirmation/`--yes`. Partition edits refuse system disks,
  mounted partitions, active swap and dependent DM/LVM/RAID holders; resize
  refuses LVM/LUKS/RAID container partitions and non-ext/empty filesystems.
  LVM create/remove/extend/reduce validate free space, missing PVs, mount/swap/
  holder state and LV activity; reduce requires offline ext2/3/4 with clean
  check/minimum-size verification and reports partial failures. RAID create/
  assemble validate UUIDs/members and refuse system-disk members or members
  already held by active arrays; `stop` refuses mounted/active-swap/held
  arrays. Residual TOCTOU windows remain between confirmation/identity checks
  and tool invocation, and native tools may partially fail on I/O errors; the
  commands print partial-state markers and recovery guidance rather than
  claiming success.
- **LVM metadata controls:** metadata backups go to root-only mode-0700
  `/var/backups/astra/lvm` with mode-0600 files and `latest-<vg>` symlinks;
  restore validates the text backup and VG name, requires an inactive VG, takes
  an automatic safety backup before `vgcfgrestore`, and reports the safety file
  on failure. `storage lvm diagnose` and `storage recover` are read-only and
  never automatically run destructive repair such as `vgreduce --removemissing`.
- **Recovery diagnostics:** `storage recover` summarizes fstab/device checks,
  root filesystem state/size mismatch, boot artifacts, LVM/LUKS/RAID
  diagnostics and stale fstab temp files with guidance; it does not modify
  storage. `storage fsck`/`mkfs`/partition/LVM/LUKS/RAID messages warn about
  data loss and require explicit confirmation.
- **Secure Boot / encrypted layouts:** separate `/boot` stays unencrypted ext4
  so GRUB (including the Debian-signed shim/GRUB chain) can load kernels from
  it; the early signed GRUB config searches the boot filesystem UUID and
  prefixes `/grub`. The kernel receives the encrypted/LVM root filesystem UUID
  and initramfs unlocks LUKS/activates LVM. Secure Boot was not separately
  re-run with encrypted layouts in Cycle 7; the chain uses the same signed
  components and early-config mechanism verified on standard layouts, and
  amd64 encrypted-root boot is QEMU-verified without Secure Boot enforcement.
  The LUKS passphrase protects data at rest on the root filesystem; `/boot`,
  initramfs and ESP contents are not encrypted, and no TPM/remote unlock exists.
- **RAID/FS coverage:** `mdadm` is shipped but its monitoring units are
  disabled; RAID creation/assembly is explicit only. Filesystem check/repair
  runs native tools on unmounted filesystems and reports tool output; mounted
  xfs/btrfs checks are refused. Kernel/dm/LVM/RAID metadata formats are left
  to upstream tools rather than reimplemented.

## Cycle 8 security review notes

- **Installer failure paths and rollback claims:** the test-only
  `ASTRA_INSTALLER_FAIL_STAGE` hook stops the installer after partition
  creation, filesystem setup, LVM setup, LUKS formatting, LUKS mapping
  activation, package copy, initramfs generation, GRUB installation or final
  verification. The existing trap cleanup unmounts recursively, deactivates
  only the VG it created, closes only the LUKS mapping it opened and removes
  the temporary key file; it then inspects the system and reports the actual
  cleanup/target state plus recovery guidance. The failure suite checks mounts,
  mappings, VG activity, temp key removal and existing ESP/data partitions and
  does not rely on claims in docs. It deliberately does not auto-undo completed
  writes (partition table changes, formats or copied files), avoiding unsafe
  destructive rollback; recovery guidance tells the operator to inspect with
  `lsblk`/`parted`/`storage recover` and rerun (wipe re-erases, free requires
  new free space).
- **Boot repair trust boundary and confirmation:** `astra-boot-repair` opens
  and mounts only devices belonging to the selected target disk, validates
  cross-disk VG/PV/`/boot`/ESP ownership, rejects incomplete VGs, verifies the
  installed root is an Astra OS root, and requires explicit `--yes` or an
  interactive `y` confirmation before persistent changes (cancelling leaves the
  target unchanged). LUKS roots are unlocked with a key-file path (mode check;
  contents never in argv/logs) or an interactive prompt; ambiguous active
  `cryptroot` mappings from another device are refused. It repairs `/etc/crypttab`
  with a keyless entry and retained backup, regenerates initramfs through the
  target's original tool, verifies cryptroot/LVM contents with `lsinitramfs`,
  and restores the signed UEFI chain only when no other OS's early config is at
  risk. Residual risk: it executes the installed target's own bootloader tools
  as root (trusted rescue target) and physical console/keyboard unlock is still
  required at boot.
- **RAID boot persistence and unknown-array safety:** the new enabled oneshot
  unit `astra-raid-assemble.service` runs `/usr/lib/astra/raid-boot-assemble.sh`,
  which reads only the marked `# BEGIN ASTRA MANAGED ARRAYS` block in
  `/etc/mdadm/mdadm.conf`; `raid save-config --yes` writes that block
  atomically after backup and validates UUID/array format before replacing (and
  restores the backup on failure). The assembler matches member metadata UUIDs,
  requires all configured members to be visible, never passes `--force`/`--run`,
  and never assembles unknown arrays; a missing member leaves the array inactive
  with an explicit `/run/astra-raid-assemble.log` entry rather than silently
  starting degraded. If udev/other tooling has already started a degraded array,
  diagnostics report the failed slot and the operator must stop/repair/assemble
  explicitly. No secrets are handled by the assembler.
- **Unified recovery diagnostics:** `storage recover` remains read-only. It
  classifies the root layout and adds separate `/boot` and `/boot/efi` checks,
  flags configured-but-inactive managed RAID arrays, and adds a structured
  report covering what failed, affected devices/dependencies,
  safe operations, manual interventions required and backup requirements. It
  never auto-repairs storage; missing devices and uncertain identities produce
  guidance to reconnect/inspect rather than destructive recovery.
- **TUI storage workflows and secrets:** new TUI operations (`p`, `z`, `x`, `P`,
  `V`, `O`, `C`, `K`, `N`, `S`, `M`) validate inputs, display the exact
  `astra-ctl` command before a y/N confirmation, and run the CLI as a
  non-blocking background job. Partition/LVM/LUKS/RAID safety checks
  (system disk, mounts, swap, holders, size/alignment, unknown arrays) stay in
  `astra-ctl`. LUKS operations accept a key-file path only; the TUI never reads
  key contents, never prompts for passphrases, and does not keep secret material
  in UI state or job metadata. Long operations stream output outside the UI
  thread. Interactive serial testing covers the storage view, partition-create
  input rejection/cancel, a streamed recovery job and unchanged disk state;
  other destructive dialogs are covered by Rust unit tests and delegate to
  tested CLI commands.
- **Secure Boot + encrypted root evaluation:** Secure Boot protects the chain
  that loads the kernel and initramfs (signed shim, Debian-signed GRUB, signed
  kernel, early config on the ESP, and the unencrypted `/boot` kernel/initramfs)
  and keeps that chain verified through normal and recovery boots. It does not
  protect the LUKS root contents from someone who has the passphrase or can
  observe the physical console, does not provide TPM/automatic trusted unlock
  (none implemented or claimed), and does not remove the need for a physical
  console passphrase entry at boot. On amd64, `luks-lvm` with signed shim/GRUB
  was QEMU-verified end to end under OVMF Secure Boot enforcement (`SecureBoot=1`,
  fresh Microsoft-keyed NVRAM, initramfs unlock, mapper/crypttab/LVM/health
  checks, signed-chain presence). arm64 encrypted-root (`lvm`/`luks`/`luks-lvm`)
  is QEMU-verified with normal AAVMF firmware (Secure Boot off); arm64 Secure
  Boot + encrypted root was added in Cycle 9 (see Cycle 9 notes) and TPM2
  automatic unlock remains evaluated-only/not implemented. Recovery
  paths that need physical console interaction include the passphrase prompt,
  the passwordless GRUB recovery shell entry (encrypted layouts still ask for
  the LUKS passphrase in initramfs), and boot-repair from a live medium (which
  may require temporarily disabling Secure Boot if the firmware rejects the
  live chain or key database differs).

## Cycle 9 security review notes

- **Boot-repair overwrite safety and interruption:** before `astra-boot-repair`
  rewrites `/boot/grub/grub.cfg`, the early signed `/EFI/debian/grub.cfg` or
  `/EFI/astra/grub.cfg` (and before replacing an invalid crypttab), it copies
  the existing file to `<path>.astra-boot-repair.bak` and logs
  `ASTRA-BOOT-REPAIR: BACKUP file=...`; the repaired installed system verifies
  those backups exist after boot. `INT`/`TERM`/`HUP` traps mark the run
  interrupted and run the existing cleanup (unmount the target, deactivate only
  the VG it activated, close only the LUKS mapping it opened, remove the mount
  directory) and report `ASTRA-BOOT-REPAIR: INTERRUPTED cleanup=complete`. The
  QEMU stress action kills a repair after it mounts the target, requires clean
  cleanup, then runs repair twice and verifies repeatability, backups and
  normal boot. Residual risk: the backup is a single previous-generation file
  on the target disk (not off-disk storage); `SIGKILL`/power loss cannot run the
  trap and can leave partially written boot files until a repeat repair; the
  script executes the installed target's own bootloader tools as root, so a
  compromised installed root is trusted during repair. A repair should still
  be preceded by an off-disk copy of `/boot`, `/boot/efi`, `/etc/crypttab` and
  `/etc/fstab` when the data matters.
- **Installer failure matrix and secret cleanup:** failure injection now covers
  every applicable stage across `standard`, `lvm`, `luks` and `luks-lvm`
  (`partition`, `filesystem`, `lvm`, `luks_format`, `luks_open`, `packages`,
  `initramfs`, `grub`, `final`), plus preflight disk-too-small, missing-ESP and
  encrypted free-space-too-small cases. Each stage requires the installer's
  actual `CLEANUP mounts=0 luks=inactive vg=inactive temp_key=absent` state,
  recovery guidance stating unrelated partitions/boot entries were untouched,
  intact existing ESP/data markers and unchanged existing partition entries.
  Temporary password and encryption key files are mode 0600 and removed on all
  paths; QEMU automation never passes credentials in installer argv. Residual
  risk: completed writes are deliberately not rolled back (partition entries,
  formats or copied files may remain); free-space/preflight tests use
  disposable disks, and physical I/O failures are not simulated.
- **RAID configuration, corruption and rebuild boundaries:** `save-config`
  retains a backup under `/etc/mdadm/mdadm.conf.astra-backup.<UTC>` and
  restores it if generated content fails validation; the persistence test
  corrupts the managed UUID, requires `validate-config` to fail, restores the
  backup and re-validates, and verifies incomplete member lists are rejected
  without `--degraded`. Boot assembly remains limited to managed-block arrays
  with all configured members visible and never uses `--force`/`--run` or
  touches unknown arrays. Member failure/removal, degraded diagnostics,
  degraded-mode data mount, re-add, rebuild completion and post-rebuild data
  integrity are QEMU-tested using native `mdadm --manage` on disposable disks;
  there is no Astra `raid replace-member` command, no automatic replacement or
  hot-spare management, and rebuild progress is observed only when the kernel
  exposes it in `/proc/mdstat` (very small arrays can finish between polls).
  Config backups live on the same disk and do not protect against disk loss.
- **TUI destructive workflows and secret hygiene:** serial-driven installed
  tests now execute preview/confirm and cancel paths for partition create,
  resize and delete, invalid input and Esc cancellation, LUKS format/open/close
  with a mode-0600 key-file path, RAID create/stop, LVM PV creation and LV
  deactivation, plus a deliberately failing fstab job to verify the failed-job
  modal and return to the TUI. Each mutation is checked against real device
  state (`lsblk`, `cryptsetup isLuks`, `/dev/mapper`, `/proc/mdstat`); cancels
  leave the disposable disk unchanged. The LUKS key file is created in the
  guest from a base64 string so the plaintext secret never appears in the serial
  transcript, and both the guest and host harness assert its absence; the TUI
  still passes only `--key-file PATH`, never key contents in argv or UI state.
  Residual limitation: once a background job starts, it can now be cancelled
  from the TUI with Esc/Ctrl+C (the job process group receives SIGTERM, then
  SIGKILL after 2 seconds), but the systemd unit or package manager operation
  may still complete or need recovery after the client is cancelled; the
  confirmation cancel occurs before job launch and runs as root for
  `%astra-tui` members (the existing coarse TUI privilege boundary).
- **ARM64 parity:** storage, advanced boot repair, RAID persistence and Secure
  Boot encrypted-root jobs are now wired for arm64 QEMU (see
  [TESTING.md](TESTING.md) for the exact job evidence). QEMU/AAVMF evidence is
  not physical-hardware or physical-firmware evidence.

## Cycle 10 security review notes

- **Privilege boundaries and process execution:** `astra-ctl process|service|
  package|config` and extended `network` mutations require root; read-only
  diagnostics run unprivileged. Process mutations refuse PID 1 and the calling
  `astra-ctl` process, require explicit confirmation (`--yes` or terminal),
  validate allowlisted signals and niceness ranges, verify `renice`/`prlimit`
  results and use argv execution without shell interpolation of user input.
  Service/unit, package, connection, SSID, IPv4/IPv6-CIDR, gateway, route and
  DNS/host values are validated before use. Existing sudoers remains limited to
  `/usr/bin/astra-tui` and `/usr/bin/astra-firstboot`; no new NOPASSWD command
  or daemon was introduced.
- **cgroup and resource limits:** `cgroup-set` applies only to loaded
  `.service`, `.scope` or `.slice` units via `systemctl set-property` with
  validated memory/CPU bounds and confirmation; it does not create scopes or
  alter PID 1. `limit` uses `prlimit` on a validated, non-PID-1 process and
  verifies via `/proc`. Physical resource isolation depends on systemd/cgroup
  delegation and is not a security sandbox.
- **Network secrets and profile handling:** Wi-Fi passwords are read from stdin
  (`--password-stdin`), piped once to `nmcli --ask` without shell interpolation
  or argv expansion, and the variable is unset afterwards. Connection details
  and diagnostics never request secret fields (`-s`/`--show-secrets`) and
  explicitly filter wireless PSK/password property lines. Compound shell
  invocations are avoided; `nmcli` receives argv arrays. Existing NetworkManager
  profiles remain root-only files; no secret is stored in TUI state or logs.
- **Backups and restore rollback:** network and configuration backups are tar
  archives written atomically (temporary file in the destination, mode 0600,
  root-only `/var/backups/astra/network` / `config` directories) and contain
  credentials. Off-disk destinations are restricted to existing writable
  directories under `/mnt`, `/media`, `/run/media` or an actual mounted target
  (never `/`, `/proc`, `/sys`, `/dev`, `/boot`, `/etc` or `/usr`), and backup
  creation never formats or overwrites a block device. Restore validates every
  archive entry against an allowlist, rejects absolute paths, `..`, symlinks,
  hardlinks, devices and unexpected paths, extracts into a private `/run`
  directory, takes a mode-0600 pre-restore safety backup and rolls back on
  failure (NetworkManager restore also restarts/verifies the service and rolls
  back if it does not become active). Residual risk: archives are not encrypted,
  so store off-disk copies on trusted media; backups live on the same disk by
  default and are lost with it.
- **Package operations:** install/remove/purge/update/upgrade/full-upgrade/
  autoremove/hold/unhold refuse to run when any dpkg/apt lock file is held,
  check free space on `/`, require root confirmation, never bypass APT/DPKG,
  verify installed/removed/hold state and support installing a root-provided
  local `.deb` (apt-get with `dpkg -i` fallback when offline). Repository
  listing redacts URL credentials; validation verifies source syntax and
  signature diagnostics inspect keyrings/Signed-By/APT verification settings.
  Residual risk: APT's own dependency and hook execution remains privileged; a
  malicious repository key or local `.deb` is trusted as root, and interrupted
  operations may still require `astra-ctl repair`.
- **Recovery and job cancellation:** TUI jobs run in a dedicated process group;
  Esc/Ctrl+C sends SIGTERM to the group and a delayed SIGKILL if the worker has
  not reaped the child after 2 seconds. Cancelling a client does not undo work
  systemd/dpkg/apt may already have started; recovery uses existing repair,
  backup/restore and unit diagnostics. Configuration verify is read-only and
  reports incomplete first-boot/package/boot/fstab/source state. No new secret
  handling or temporary file with broader permissions was introduced.
- **Residual limitations:** physical Wi-Fi association/credential storage on real
  hardware, encrypted off-disk backups, malicious local package/repository
  content, and the coarse root TUI privilege boundary remain operator trust
  decisions. Process/cgroup commands run as root and can affect system stability
  (PID 1 and self are protected from termination/signal/nice/limit, but not from
  all possible unit-level cgroup changes).

## TPM2 automatic unlock evaluation (Cycle 9)

**Decision:** retain the explicit LUKS2 passphrase as the only implemented boot
unlock mechanism. TPM2 automatic unlock is **evaluated but not implemented**
and is never enabled by default or without explicit future user configuration;
Cycle 9 adds no `tpm2-tools`, `systemd-cryptenroll` workflow, new package or
daemon.

- **Debian/Trixie compatibility:** Debian provides `systemd-cryptenroll`,
  `cryptsetup` TPM2 support (via TPM2-TSS libraries and `cryptsetup-initramfs`)
  and optional `tpm2-tools`. Using it requires a TPM 2.0 device
  (`/dev/tpmrm0`), TPM2 TSS libraries and initramfs hooks in the installed
  image, and a `crypttab` option such as `tpm2-device=auto`. Astra's common
  package list currently does not include `tpm2-tools`/TPM2 TSS userspace for
  initramfs, and the installer has no enrollment step or recovery-key workflow,
  so adding the flag alone would risk an unbootable encrypted system.
- **PCR policy and firmware lifecycle:** a safe policy binds the volume to
  Secure Boot state and measured boot components (typically PCR 7 with
  Secure Boot `db`/`PK` and optionally PCR 2/4/11). Any firmware update, Secure
  Boot key database change, boot-order/loader change or Secure Boot toggle
  changes the measurements and invalidates automatic unlock until re-enrollment.
  A PIN (`tpm2-with-pin=yes`) can add a factor but introduces TPM dictionary
  attack/rate-limit and keyboard-prompt behavior; a PIN-less policy allows
  automatic unlock on any machine whose TPM and firmware state match the PCR
  policy.
- **Recovery keys:** a TPM2 enrollment must keep a passphrase keyslot as a
  recovery key (and ideally a second recovery keyslot/off-disk header backup)
  because TPM failure, firmware updates, clearing the TPM or moving the disk
  must not make the root permanently inaccessible. The installer does not yet
  manage this; manual passphrase entry already works across firmware changes
  and both architectures and is QEMU-verified.
- **Security comparison:** TPM2 adds convenience and, with PCR 7 + Secure Boot,
  resists a simple disk-move/offline-passphrase theft scenario; it does not
  protect against an attacker who can run code on the same booted firmware
  state, observe the physical TPM bus, or obtain the TPM + disk pair. Without
  a PIN it provides no user-presence/possession proof beyond TPM possession.
  The manual passphrase protects at rest without trusting firmware measurements
  and has no re-enrollment failure mode, but requires physical console entry
  at every boot and is vulnerable to shoulder-surfing/keyboard compromise.
- **ARM64 and QEMU feasibility:** arm64 QEMU `virt` can expose a TPM2 via
  `swtpm`, and OVMF/AAVMF can expose TPM2 to the guest, but the current CI
  harness has no `swtpm`/TPM2 device, no AAVMF TPM2 validation, and the flash
  variable/TPM state lifecycle across fresh-NVRAM boots needs care. Enrolling
  TPM2 keyslots and testing firmware update/re-enrollment, PIN and recovery
  paths would require adding swtpm to CI and new encrypted-root QEMU scenarios
  on both architectures.
- **Future work (not claimed):** an explicit opt-in installer option (off by
  default), systemd-cryptenroll enrollment with PCR 7 Secure Boot policy,
  retention of the existing passphrase keyslot as recovery, initramfs TPM2
  tooling and `tpm2-device=auto` with passphrase fallback, recovery/re-enroll
  documentation, and QEMU `swtpm` tests on amd64 and arm64. Until then the
  documented unlock path remains the initramfs passphrase prompt.

## Cycle 11 security review notes

- **Encrypted backups:** `config backup`/`network backup` accept
  `--encrypt --passphrase-stdin` (AES-256-CBC with PBKDF2 200000 iterations via
  `openssl`). The passphrase is read from stdin only, passed to `openssl` via
  `-pass stdin`, never placed in argv or output, cleared after use, and
  archives are decrypt-and-compared before being published; the QEMU backup
  test checks the passphrase file is root-only and that no captured output
  contains the secret. Archives remain **unencrypted by default** and report
  `encrypted=yes|no`; plaintext archives contain config/credentials and must be
  protected by file mode 0600 and media custody.
- **Backup identity and destination checks:** archives carry a manifest
  (format/kind/schema/hostname/machine-id/root UUID). Restore refuses archives
  from another machine-id unless `--allow-foreign` is given (disaster recovery
  onto a new install prints a warning), preventing accidental wrong-system
  restores. Destination validation refuses group/world-writable directories,
  unsupported or missing filesystem types, read-only mounts and insufficient
  free space (with reserve), and performs an atomic write probe before creating
  archives. Pre-restore safety backups, archive path/type validation and
  rollback remain in place.
- **Recovery diagnostics and cleanup:** boot-repair failures print structured
  `FAIL reason=` and `FAIL-CLEANUP` state; the negative suite verifies
  wrong-disk/root, incomplete VG, malformed crypttab, wrong LUKS key, damaged
  GRUB config, interrupted repair/retry and unrelated disk preservation, and
  confirms no LUKS mappings/mounts/VG activations remain.
- **Process/service hardening:** cancellation SIGKILL escalation now probes the
  process group (grandchildren cannot escape), rlimit changes are read back
  from `/proc/<pid>/limits`, and cgroup memory/CPU limits are verified after
  application. No new privilege path, daemon or enabled unit was added.
- **Remaining residual risks:** backups are not encrypted unless requested;
  `--allow-foreign` deliberately allows cross-system restore; physical backup
  media, TPM2/PCR policies and physical firmware security remain unverified.

## Known limitations

- Physical hardware and firmware security (Secure Boot acceptance on real
  firmware, TPM, BIOS passwords) are not validated. TPM2 automatic unlock is
  evaluated but not implemented (see the TPM2 evaluation above); the LUKS2
  passphrase remains the only unlock mechanism, and no TPM2/PIN/recovery-key
  enrollment is shipped.
- Signed Secure Boot components are Debian upstream packages; there is no
  Astra signing workflow for custom kernels/GRUB. Existing Debian dual-boot
  preservation of `/EFI/debian/grub.cfg` uses an unsigned fallback chain.
- Physical access to an installed system or its disk is not protected beyond
  account passwords on standard installs (disk encryption is optional via the
  `luks`/`luks-lvm` installer layouts, and `/boot`/ESP remain unencrypted). The
  GRUB recovery shell entry is intentionally passwordless on the physical
  console for unencrypted installs (encrypted roots still require the LUKS2
  passphrase in initramfs); secure console access requires a bootloader/
  firmware password configured separately. Its boot selection is QEMU-verified
  on the standard layout; Secure Boot-enforced selection of the recovery entry
  itself is not separately run, though it uses the same signed boot chain as
  the normal entry.
- Storage management scope: fstab validation is structural/syntactic and
  device-availability based, not a full per-filesystem option verifier.
  Partition resize is limited to empty/ext2/3/4 partitions (offline); LVM
  shrink is limited to offline ext2/3/4 or empty LVs; xfs/btrfs grow is
  supported only when mounted with their tools; vfat/LUKS/LVM/RAID container
  partitions cannot be resized by `partition resize`. LVM-root (`lvm`) boot and
  LUKS encrypted-root install/boot are implemented and QEMU-verified on amd64
  and arm64 UEFI for `lvm`, `luks` and `luks-lvm`; Secure Boot enforcement of
  encrypted `luks-lvm` is QEMU-verified on amd64 (OVMF) and arm64 (AAVMF). TPM2
  automatic unlock is evaluated but not implemented (manual passphrase remains
  the only unlock mechanism; see the evaluation above); LUKS passphrase
  rotation UI, automated RAID replace-member/hot-spare/repair,
  Btrfs subvolume/LVM thin/snapshot management and physical storage/controller/
  NVMe/USB/LUKS/RAID behavior remain unverified. `astra-boot-repair` supports
  standard, separate `/boot`, LVM, LUKS and LUKS+LVM layouts in amd64 UEFI QEMU
  tests and `luks-lvm` on arm64; the Cycle 11 negative suite now exercises
  incomplete-VG, wrong-key/missing-encrypted-device, malformed-crypttab,
  damaged-boot-config, interrupted/retry and wrong-target scenarios in live
  QEMU without weakening the earlier static/unit audits. Destructive storage operations are QEMU-verified on amd64 and
  arm64 with disposable disk/loop images. Native tools can lose data on
  repair/format/partition/LV/LUKS-header/RAID changes; backups are the
  operator's responsibility. `storage recover` is read-only guidance and never
  performs automatic destructive recovery when device identity/state is
  uncertain.
- Tools that edit `/etc/passwd`/`group`/`shadow` without `/etc/.pwd.lock` can
  race `astra-ctl user restore`; account backups are root-only files on the
  same filesystem (not encrypted) and restoring older data requires deliberate
  `--force` when current data is valid.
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
