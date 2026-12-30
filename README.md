# Astra OS

A lightweight, complete, text-only Linux distribution built on Debian Stable
(Trixie), with a professional terminal control center (including an embedded
PTY-backed Bash terminal), APT/DPKG package management, Debian Live
persistence, a text-mode installer for internal, portable USB and dual-boot
disks (including Windows-like/LVM fixture validation), BIOS and UEFI
bootloader recovery tooling for standard, separate-`/boot`, LVM, LUKS and
LUKS+LVM layouts, guarded storage diagnostics/repair and recovery
workflows (fstab rollback, filesystem checks, swap, partitions with resize/flags,
LUKS keyslots and header backup/restore, LVM creation/resize/metadata recovery,
RAID management and persistent boot assembly, encrypted-root installation on
amd64 and arm64, account-database backup/restore),
process, systemd service, NetworkManager profile/Wi-Fi and APT/DPKG package
management with cancellable background TUI jobs and guarded configuration
backup/restore with optional AES-256/PBKDF2 encryption and backup-manifest
identity checks, failure-focused boot-repair and ARM64 installer failure
matrices, ARM64 GRUB recovery-entry boot validation, deterministic partition
table/device convergence for existing storage/installer paths,
signed Secure Boot live/installed/portable chains for amd64 and arm64 and
Secure Boot with an encrypted root on amd64 and arm64 (QEMU-verified; physical
hardware unverified), TPM2 automatic-unlock evaluation (manual passphrase
retained; not implemented), redacted machine-readable hardware diagnostics and
reproducible QEMU validation.

Astra OS has **no desktop environment, no X11 and no Wayland**. It boots to a
fast console: `systemd` manages the system, NetworkManager manages networking,
and the **Astra Control Center** (`astra-tui`) is the primary interface on
`tty1`. Full Bash access is available from the Control Center's Shell module
and from normal getty logins on `tty2` and above.

## What is in the box

| Component | Implementation |
|---|---|
| Base | Debian Stable (Trixie) via `debootstrap` + Debian Live `live-build` |
| Kernel / init | Debian `linux-image` + `initramfs-tools` + `live-boot` |
| Init / services | `systemd`, systemd presets, lean service policy |
| Packages | `apt`, `dpkg`, Debian repositories (`main`, `contrib`, `non-free-firmware`) |
| Networking | `network-manager`, `wpasupplicant`, `iproute2` (Wi-Fi controls via `nmcli` with passwords via stdin; duplicate `systemd-networkd` disabled; `astra-loopback.service` sets up loopback; firmware packages cover Intel/Atheros/Broadcom/Realtek/free and MediaTek Wi-Fi) |
| Live boot | `live-boot`, `live-config`; 5-second boot menu; persistence volume support |
| Storage | Discovery with `lsblk`, `blkid`, `findmnt`, `mount`, `umount`, `swapon`/`swapoff`; partitioning with `parted`/`sfdisk`, `e2fsprogs`, `dosfstools`, `xfsprogs`, `btrfs-progs`, `lvm2`, `cryptsetup-bin`/`cryptsetup-initramfs`, `mdadm`. `astra-ctl storage` provides structured fstab validation with atomic backup/rollback, read-only/repair filesystem checks (ext2/3/4, vfat, xfs, btrfs), ext2/3/4/vfat/xfs/btrfs/swap mkfs, swap partition/file operations, partition list/free/verify/create/delete/resize/set-flag/set-type with dependency guards, LVM PV/VG/LV creation/inspection/activation/extend/reduce/remove, metadata backup/restore and missing-PV diagnostics, LUKS2 format/open/close/keyslot add/change/kill/header backup/verify/restore/diagnostics, explicit RAID create/assemble/stop/status/member diagnostics plus managed-block `mdadm.conf` save/validate and boot assembly, structured read-only recovery diagnostics with root-layout classification, and account-database backup/restore validation. The installer supports `standard`, `lvm`, `luks` and `luks-lvm` layouts (the latter with separate unencrypted `/boot`). Destructive operations require explicit device selection, preview and confirmation and protect running root/boot disks and dependent DM/LVM/RAID holders |
| Bootloader | GRUB (BIOS `i386-pc` and UEFI `x86_64-efi` on amd64; UEFI `arm64-efi` on arm64); signed Debian shim + signed GRUB Secure Boot chain in the live ISO and on installed/portable systems for amd64 and arm64 (QEMU-verified); removable fallback loader; existing-OS fallback preserved in free-space installs; `astra-boot-repair` recovers standard, separate-`/boot`, LVM, LUKS and LUKS+LVM installed layouts from UEFI or BIOS, validates/unlocks the installed root, repairs keyless crypttab, verifies initramfs contents, restores missing kernel/initramfs and signed chain, requires `--yes` or an interactive confirmation for persistent changes; installed GRUB menu includes a single-user recovery shell entry (`init=/bin/bash`, physical console, no password) verified end-to-end through GRUB boot selection in QEMU; separate `/boot` layouts update the recovery entry and signed early config to search the boot filesystem |
| Control Center | Rust + Ratatui + Crossterm (`astra-tui`), with an embedded PTY-backed Bash terminal (`portable-pty` + `vt100`), full-screen Bash hand-off, cancellable background jobs (Esc/Ctrl+C terminate the job process group) and full TUI access to process, service, network-profile, package, storage and recovery workflows |
| Installer | Text-mode `astra-installer` (whiptail + mature system tools) with dynamic space validation, whole-disk/LV safeguards, pre-write device/layout revalidation, dual-boot detection, LVM/LUKS preservation notes, portable USB installation, `--password-file` unattended credentials, `--storage-layout standard|lvm|luks|luks-lvm`, `--encryption-key-file` for unattended LUKS2 passphrases (mode-0600 key file; first line normalized to a no-newline temporary key file; group/other-writable refused; no secret in argv/logs), separate ext4 `/boot`, keyless `/etc/crypttab`, initramfs cryptroot verification, post-install verification, and machine-readable post-cleanup/rollback state reporting (failure-injection stages exercised by QEMU tests) |
| Management CLI | `astra-ctl` (including redacted human and `--machine` `hwinfo` hardware reports, `boot-status`, `storage` status/recover/fstab/fsck/mkfs/swap/partition/lvm/luks/raid including `raid save-config|validate-config`, `network` status/repair/diag/devices/connections/profiles/Wi-Fi/connectivity/backup/restore, `process` list/search/tree/show/limits/zombies/orphans/diagnostics/terminate/signal/nice/limit/cgroup-set, `service` list/show/deps/boot-info/journal/failed/start/stop/restart/reload/enable/disable/mask/unmask, `package` list/search/show/deps/holds/hold/unhold/preview/install/remove/purge/update/upgrade/full-upgrade/autoremove/check/repair/repos/validate-repos/signature/cache/history, `config` verify/backup/restore, local `user` management/audit plus `user backup|backups|restore`, and package repair with lock detection), `astra-selftest`, `astra-autotest` (including failure-injection, preflight-failure, crypttab-damage and LUKS boot-repair test actions), `astra-persistence`, `astra-bench` (standardized multi-sample metrics with explicit boot-time status), `astra-firstboot`, `astra-network-test`, `astra-boot-repair` |
| First boot & recovery | One-time `astra-firstboot` setup wizard (interactive and unattended); health checks and user/fstab/boot/storage consistency audits, diagnostic reports, package/boot repair, GRUB single-user recovery shell entry QEMU-boot-tested via `grub-reboot`, validated fstab backup/rollback, filesystem repair verification, account-database backup and guarded restore, structured `storage recover` diagnostics (root layout, missing devices, safe operations, manual interventions, backup requirements), BIOS+UEFI and advanced-layout recovery evidence, persistent logs and recovery guidance |
| Packaging | Native `.deb` packages: `astra-base-files`, `astra-tui`, `astra-installer`; runtime storage operations reuse Debian `lvm2`, `cryptsetup-bin`/`cryptsetup-initramfs`, `mdadm`, `xfsprogs`, `btrfs-progs` (LVM/RAID monitoring services disabled). One lightweight enabled oneshot unit, `astra-raid-assemble.service`, assembles only arrays listed in the Astra managed block of `/etc/mdadm/mdadm.conf` at boot and exits immediately when unconfigured |
| Automation | GitHub Actions: unit tests, security audit, ShellCheck, amd64/arm64 ISO builds with `uefi_secure_boot=enabled` metadata, release integrity, QEMU live/install/persistence/portable-USB/network/dual-boot/Windows-like/LVM+activation/Secure-Boot (amd64+arm64)/benchmark tests, BIOS+UEFI bootloader recovery and advanced storage boot repair, disposable-disk storage safety/recovery fixtures including LVM lifecycle/metadata, LUKS keyslots/header, RAID lifecycle/rebuild and filesystem coverage, encrypted-root install+boot with initramfs unlock on amd64 and arm64 (`lvm`, `luks`, `luks-lvm`), Secure Boot encrypted-root (`luks-lvm`) on amd64 and arm64, installer failure injection/rollback across all layouts and nine stages plus preflight failures, interactive TUI destructive storage workflows and interactive TUI process/service/network/package/recovery workflows with job cancellation, installed process/service/network/package/config-recovery CLI checks on amd64 and arm64, and GRUB recovery-entry boot selection |

## Storage safety summary

- **Discovery/status:** `lsblk`, `blkid`, `findmnt`, `/proc/swaps`, LVM, LUKS
  and `/proc/mdstat` state; no storage daemon runs at boot (LVM/LUKS/RAID
  monitoring units are disabled; the RAID monitor timer is disabled too).
  The only enabled storage boot unit is the lightweight oneshot
  `astra-raid-assemble.service`, which exits immediately unless the Astra
  managed block exists in `/etc/mdadm/mdadm.conf`.
  `lvm2`, `cryptsetup-bin`, `cryptsetup-initramfs`, `mdadm`, `xfsprogs` and
  `btrfs-progs` are installed in the image.
- **fstab:** structured `list`/`check` (fields, source identifiers, duplicate
  mountpoints/sources, mountpoint directories, fstype compatibility, kernel
  support, mount options, swap sources/files, read-only root). `add`, `remove`
  and `restore` validate, back up to root-only `/var/backups/astra/fstab`,
  replace atomically, verify and roll back on failure.
- **Filesystem checks:** read-only checks and guarded offline repair for
  ext2/3/4, vfat, xfs and btrfs; repair only on unmounted filesystems with
  `--repair --yes`, then verified with a read-only check. Mounted ext/vfat get
  diagnostics only; xfs/btrfs require unmounting; root repair explains the
  offline live/rescue path. mkfs supports ext2/3/4, vfat, xfs, btrfs and swap.
- **Partitions:** list/free/verify/create/delete/resize/set-flag/set-type.
  Resize is offline and filesystem-aware for empty or ext2/3/4 partitions
  (clean-check, `resize2fs -P` minimum + 16 MiB margin for shrink); protects
  system/boot/EFI disks, mounted partitions, active swap and dependent
  DM/LVM/LUKS/RAID holders, and reports partial failures.
- **LVM:** status/inspect/diagnose; PV/VG/LV create/remove; VG extend; LV
  extend with optional filesystem-aware growth (ext2/3/4, mounted xfs/btrfs);
  offline LV shrink limited to ext2/3/4 (or empty) with clean-check, minimum
  size validation and 16 MiB margin; metadata backup/restore to root-only
  `/var/backups/astra/lvm` (mode 0600, automatic safety backup before restore);
  missing-PV/incomplete-metadata diagnostics and guidance with no automatic
  destructive repair.
- **LUKS:** LUKS2 format/open/close, inspect/dump, diagnose (locked/unlocked,
  crypttab, key-file checks), add-key/change-key/kill-slot (refuses removing the
  last keyslot), header backup/verify/restore (mode 0600, UUID verification,
  restore only while closed). Key file paths only in argv; contents never
  printed; world-writable key files are refused and group/other-readable files
  warn; no key file is stored on the installed disk.
- **RAID:** explicit create/assemble/stop plus status/diagnose/detail/members;
  create and assemble refuse system-disk members and unknown/mismatched UUIDs;
  assemble requires an explicit UUID and member list and rejects incomplete
  lists without `--degraded`; degraded arrays, failed member slots and rebuild
  progress are diagnosed. `raid save-config --yes` writes active arrays to the
  Astra managed block of `/etc/mdadm/mdadm.conf` (validated, timestamped backup
  retained; corrupted-config recovery tested); `raid validate-config [--file
  FILE]` checks the block. At boot `astra-raid-assemble.service` assembles only
  configured UUIDs when all configured members are visible: a missing member
  leaves the array inactive with an explicit log instead of silently starting
  it degraded, and unknown arrays are never assembled. Disposable QEMU tests
  cover member failure/removal, degraded-mode data mount, re-add/rebuild and
  post-rebuild data integrity; there is no Astra automated replace-member/
  hot-spare command and no destructive RAID repair is automated.
- **Installer layouts:** `standard` (existing ext4 root), `lvm` (separate
  `/boot`, VG `astra`, LV root), `luks` (separate `/boot`, LUKS2 root unlocked
  at boot via initramfs prompt), `luks-lvm` (separate `/boot`, LUKS2 -> LVM ->
  root). The unattended passphrase comes from `--encryption-key-file` (mode
  0600); interactive installs use a mode-0600 temporary key file that is never
  copied to the target. `/etc/crypttab` contains no key path. A test-only
  `ASTRA_INSTALLER_FAIL_STAGE` hook injects failures after partition,
  filesystem, LVM, LUKS format/open, package copy, initramfs, GRUB and final
  verification stages; cleanup closes mappings, deactivates the created VG,
  unmounts, removes temporary keys and reports actual post-cleanup and target
  state plus recovery guidance.
- **Recovery:** `astra-ctl storage recover` is read-only and reports the root
  layout, missing fstab/boot/ESP devices, unclean/smaller root filesystems,
  missing boot storage, LVM missing PVs, LUKS locked/crypttab issues, degraded
  or configured-inactive RAID arrays, interrupted fstab temp files, and a
  structured report of what failed, affected devices, safe operations, manual
  interventions and backup requirements. Account-database backup/restore validates ownership,
  permissions, checksums and content; restores take `/etc/.pwd.lock`, keep a
  pre-restore safety backup, require `--force` to replace valid differing data,
  roll back on failure and never invent or print password hashes.
- **Boot repair:** `astra-boot-repair` accepts standard, separate-`/boot`,
  LVM, LUKS and LUKS+LVM layouts with UEFI or BIOS. It identifies and
  validates the installed Astra root (cross-disk VGs/ESP/`/boot` and incomplete
  VGs refused), unlocks a LUKS root with `--key-file` or interactively, repairs
  a missing/wrong keyless crypttab, regenerates and verifies initramfs contents,
  restores missing kernel/initramfs and the signed UEFI chain, and requires
  `--yes` or an interactive `y` confirmation before persistent changes. Before
  overwriting grub.cfg or early signed EFI config (and invalid crypttab), it
  keeps recoverable `.astra-boot-repair.bak` copies; INT/TERM/HUP traps clean up
  mounts/activation on interruption and repeated repair after an interrupted run
  is QEMU-tested. Installer failure injection covers standard, LVM, LUKS and
  LUKS+LVM layouts stage by stage plus preflight space/ESP failures, and TUI
  destructive storage confirmations/cancellations are exercised over serial
  with real device-state and secret-leak checks.
- **Testing:** QEMU fixtures use disposable disks only (including `/dev/vdb`,
  `/dev/vdc` and loop images); host storage is never modified. Cycle 10 QEMU
  runs the installed process/service/network/package/configuration CLI and TUI
  workflows with job cancellation on amd64 (BIOS/UEFI) and arm64 UEFI; Cycle 9
  QEMU
  validates encrypted/LVM-root (`lvm`, `luks`, `luks-lvm`) install+boot on
  amd64 and arm64 UEFI, Secure Boot with an encrypted `luks-lvm` root on both
  amd64 (OVMF) and arm64 (AAVMF) with fresh Microsoft-keyed NVRAM, installer
  failure injection across `standard`/`lvm`/`luks`/`luks-lvm` plus preflight
  failures, advanced boot repair per layout (invalid crypttab, interrupted/
  repeated LVM repair, backups) including arm64 `luks-lvm`, RAID configuration
  backup/corruption recovery, degraded data, member rebuild and
  missing/restored-member boot on amd64 and arm64, arm64 disposable-disk
  storage coverage, and TUI destructive confirmations/cancellations, LUKS/RAID/
  LVM jobs, failed-job return and transcript secret hygiene over serial on both
  architectures. TPM2 automatic unlock remains evaluated but unimplemented
  (manual LUKS2 passphrase only); physical storage/hardware remains unverified.

## System management and recovery (Cycle 10)

- **Processes:** real `/proc`/`ps` listing with PID, PPID, user, state, CPU,
  memory, RSS, niceness and command; search/filter, tree view, detailed
  `/proc` status/cgroup/limits view, zombies and terminal-orphan detection,
  resource diagnostics, graceful termination (SIGTERM wait) and forced
  termination (SIGKILL), allowlisted signal delivery, niceness changes, RLIMIT
  changes via `prlimit`, and systemd cgroup limits (`MemoryMax`/`CPUQuota`) for
  service/scope units. PID 1 and self are protected and mutations require root.
- **Services:** list/search, details, dependencies, boot-time state, journal
  view, failed-service diagnostics and exit status, start/stop/restart/reload,
  enable/disable, mask/unmask. Stop/restart/reload/disable/mask require
  confirmation; actions run as asynchronous jobs through `astra-ctl service`.
- **Network:** NetworkManager device/connection listing, profile create/rename/
  delete/up/down, autoconnect enable/disable, validated static IPv4/static IPv6/
  gateway/DNS/routes/DHCP configuration, Wi-Fi list/connect/disconnect/forget
  (passwords via stdin with `--ask`, never in argv/logs/diagnostics), full
  diagnostics without secret fields, visible-network scan and backup/restore of
  root-only NetworkManager profiles with archive validation, pre-restore safety
  backup and rollback if NetworkManager fails to become active.
- **Packages:** installed listing/search, package details and dependency
  diagnostics, install (repository or local `.deb`), remove, purge, update,
  upgrade, full upgrade (`dist-upgrade`), preview simulation, hold/unhold,
  interrupted/broken package check and repair, repository list/validation,
  APT signature diagnostics, cache info/clean/autoclean and package history.
  Mutations check package-manager locks and free disk space and never bypass
  APT/DPKG; interrupted operations recover through `astra-ctl repair`.
- **Recovery:** background TUI jobs run in their own process group and can be
  cancelled with Esc/Ctrl+C (TERM then KILL fallback), returning to a healthy
  TUI; configuration verify detects incomplete first-boot, package, boot and
  fstab state; configuration backup/restore covers critical system files with
  mode-0600 archives, validated destinations (`/mnt`, `/media`, `/run/media` or
  another mounted filesystem for off-disk backups), pre-restore safety backups
  and rollback on failure. No new package, daemon, timer or enabled unit is
  added; TUI/process queries use manual refresh rather than polling.

## Reliability, parity and encrypted recovery (Cycle 11)

- **CI stability:** storage partition operations and installer partition/LVM
  steps converge the on-disk partition table with kernel/udev block devices
  using bounded `partprobe`/`partx`/`udevadm settle --timeout` loops; a
  deterministic loop-device stale-kernel-view regression repeats 3 cycles per
  storage run. Installer LVM steps retry transient device races, and the
  install-failure test verifies the injected stage appears in the installer log.
- **ARM64 completeness:** the full installer failure matrix
  (`standard`/`lvm`/`luks`/`luks-lvm`, every injected stage plus preflight
  failures) now runs on arm64 UEFI as well as amd64; ARM64 UEFI GRUB
  recovery-entry discovery/selection/boot is QEMU-verified (amd64 covers the
  signed-chain variant); missing recovery-generator configuration is checked
  without breaking normal boot configuration.
- **Dedicated negative recovery suite:** a live-ISO QEMU suite exercises wrong
  target disk, wrong root partition, incomplete VG fixture, malformed crypttab
  repair with backup, wrong LUKS key/missing encrypted device, damaged GRUB
  configuration (second attempt after failure), interrupted repair with clean
  retry, and verifies unrelated disk bytes and bootability after repair.
  `astra-boot-repair` emits structured `FAIL reason=` and `FAIL-CLEANUP`
  diagnostics.
- **Encrypted backups and off-disk recovery:** optional
  `--encrypt --passphrase-stdin` AES-256-CBC/PBKDF2 encryption for config and
  network backups (via `openssl`, passphrase stdin-only, verified by
  decrypt-and-compare), archive manifests (`astra-backup-manifest.txt`) with
  kind/schema/machine-id identity checks and `--allow-foreign` for
  disaster-recovery restore onto a new system, destination permission/filesystem/
  read-only/free-space/writability validation, and a separate-virtual-media QEMU
  suite. Unencrypted archives remain the default and clearly distinguished
  (`encrypted=yes|no`).
- **Process/service hardening:** TUI cancellation now escalates SIGKILL against
  the whole process group whenever any member survives SIGHUP-free SIGTERM
  (grandchild regression test), rlimit changes are verified against
  `/proc/<pid>/limits` (nofile/nproc), and systemd cgroup memory/CPU quota
  changes are read back and verified (`reason=memory-verify`/`cpu-verify`).
- **Audit and limits:** [docs/COMPLETENESS-AUDIT.md](docs/COMPLETENESS-AUDIT.md)
  records the capability matrix. TPM2 remains explicitly unimplemented; manual
  LUKS2 passphrase unlock is unchanged.

## Repository layout

```
VERSION                          Release version (0.1.0)
astra-tui/                       Rust Control Center + unit tests
packages/astra-base-files/       OS identity, defaults, astra-ctl/selftest/autotest
packages/astra-tui/              Debian packaging for the Control Center binary
packages/astra-installer/        Text-mode installer and its helper library
live-build/                      Debian Live configuration (packages, hooks, preseed)
scripts/build-iso.sh             Reproducible ISO build entry point
scripts/build-packages.sh        Builds all Astra .deb packages for one architecture
scripts/build-tui.sh             Builds astra-tui natively or cross-compiled
scripts/build-dualboot-os.sh     Builds a real existing-Debian-OS disk fixture
scripts/build-windows-fixture.sh Builds a Windows-like/BitLocker-style GPT fixture
scripts/build-lvm-fixture.sh     Builds an LVM PV/VG/LV storage fixture
scripts/verify-release-artifacts.sh  Validates ISOs, checksums and buildinfo
scripts/make-test-iso.sh         Adds an automation trigger to a copy of an ISO
tests/                           Syntax, security, config, unit, installer and QEMU test suites
docs/                            User guide, architecture, testing, hardware, hardware kit, Secure Boot and release docs
.github/workflows/ci.yml         CI build and test pipeline
```

## Quick start with the release ISO

1. Download `astra-os-0.1.0-amd64.iso` or `astra-os-0.1.0-arm64.iso` and its
   `.sha256` file.
2. Verify: `sha256sum -c astra-os-0.1.0-amd64.iso.sha256`.
3. Write to a USB drive (destroys the drive's contents):
   `sudo dd if=astra-os-0.1.0-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync`
4. Boot the USB drive in BIOS or UEFI mode. On amd64 the hybrid ISO boots both.
   The ISO includes the signed Secure Boot chain on both architectures
   (QEMU-verified; physical firmware is unverified—if a particular machine
   rejects it, record the firmware error and boot with Secure Boot disabled).
   On arm64, boot in UEFI mode from a UEFI-capable board or VM (see
   [docs/USER-GUIDE.md](docs/USER-GUIDE.md) for hardware notes).
5. Live boot logs in automatically on `tty1` as `astra` and starts the Control
   Center. Press **i** on Overview (or run `astra-installer` in Bash) to install
   to a disk.
6. After an installation, the first `tty1` login runs the one-time
   `astra-firstboot` setup wizard (hostname, timezone/NTP, locale, keyboard,
   network status and health check) before starting the Control Center.

See [docs/USER-GUIDE.md](docs/USER-GUIDE.md) for persistence, installation
modes, portable USB, dual-boot and recovery use, keybindings and
troubleshooting, plus [docs/SECURITY.md](docs/SECURITY.md),
[docs/HARDWARE.md](docs/HARDWARE.md),
[docs/HARDWARE-TESTING.md](docs/HARDWARE-TESTING.md),
[docs/SECURE-BOOT.md](docs/SECURE-BOOT.md),
[docs/RELEASING.md](docs/RELEASING.md) and
[docs/PERFORMANCE.md](docs/PERFORMANCE.md).

## Building from source

Requirements: a privileged environment (root or Docker `--privileged`) with
Debian Trixie `live-build`, `debootstrap`, `xorriso`, `squashfs-tools`, Rust
and Cargo (and `qemu-user-static` + `gcc-aarch64-linux-gnu` for arm64).

```sh
sudo bash scripts/build-iso.sh amd64     # writes dist/astra-os-0.1.0-amd64.iso
sudo bash scripts/build-iso.sh arm64     # cross build; needs binfmt + qemu-user-static
```

The ISO is assembled entirely by Debian Live. Astra's own `.deb` packages are
built first and installed into the live root filesystem through live-build's
local package mechanism. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

Run the local test suites without building an ISO:

```sh
cargo test --manifest-path astra-tui/Cargo.toml
bash tests/check-syntax.sh
bash tests/config-validate.sh
bash tests/security-audit.sh
bash tests/unit/test-installer.sh
bash tests/unit/test-core.sh
bash tests/unit/test-system.sh
```

## Status and verification

The status of each capability — compiled, built, boot-tested, installed and
functionally tested — is recorded honestly in [docs/TESTING.md](docs/TESTING.md)
and updated by CI runs. Cycle 10 evidence levels distinguish implemented,
unit-tested, integration-tested, QEMU-verified and physically unverified
capabilities; process/service/network-profile/package/config-recovery CLI and
TUI workflows, cancellable background jobs, arm64 and amd64 storage safety/TUI
destructive workflows, advanced boot repair (all layouts on amd64, `luks-lvm`
on arm64), RAID persistence/config-corruption/rebuild on both architectures,
installer failure matrix on amd64 and arm64 UEFI, ARM64 GRUB recovery-entry
boot selection, encrypted backup/restore on separate virtual media, negative
boot-repair scenarios, and Secure Boot + encrypted `luks-lvm` on amd64 and
arm64 are QEMU-verified, while physical hardware, physical Wi-Fi association,
TPM2/PCR unlock (evaluated, not implemented) and physical off-disk media remain
unverified. The structured capability audit is in
[docs/COMPLETENESS-AUDIT.md](docs/COMPLETENESS-AUDIT.md).
Measured resource usage and TUI/terminal responsiveness
are recorded with their methodology in [docs/PERFORMANCE.md](docs/PERFORMANCE.md).
Hardware compatibility evidence levels are documented in
[docs/HARDWARE.md](docs/HARDWARE.md) and the physical test kit in
[docs/HARDWARE-TESTING.md](docs/HARDWARE-TESTING.md); Secure Boot status
(signed live/installed/portable chains and encrypted `luks-lvm` roots on amd64
and arm64, QEMU-verified, physical firmware unverified) is in
[docs/SECURE-BOOT.md](docs/SECURE-BOOT.md).
Release procedure, RC checklist and artifact validation are in
[docs/RELEASING.md](docs/RELEASING.md). The security model, hardening defaults,
audit results and residual limitations are documented in
[docs/SECURITY.md](docs/SECURITY.md). Physical validation, the only remaining
hardware evidence gap, is explicitly tracked as pending.
A component is not claimed as working unless a test or build produced evidence
for it.

## License

MIT — see [LICENSE](LICENSE). Debian packages included in the image retain
their own licenses.
