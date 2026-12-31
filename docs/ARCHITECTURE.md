# Astra OS Architecture

Astra OS follows **reuse — integrate — configure — develop**: mature Debian
Stable components are integrated and configured; custom code exists only for
what Debian does not provide out of the box (the Astra Control Center, Astra
branding/defaults, installer orchestration and test tooling).

## Layers

| Layer | Where | Responsibility |
|---|---|---|
| Base OS | Debian Trixie packages via `live-build` | Kernel, initramfs, systemd, coreutils, APT/DPKG, networking, firmware |
| Live system | `live-boot`, `live-config`, `live-build` | Overlay root, autologin, persistence, hybrid ISO generation |
| Boot and firmware | `lb config --bootloaders`, packages, installer `grub-install` | BIOS/UEFI ISO boot; installed GRUB for `i386-pc`, `x86_64-efi` or `arm64-efi` |
| Package configuration | `live-build/config/package-lists`, `live-build/packages/<arch>.list`, preseed | Explicit, minimal package set; no X11/Wayland; noninteractive build; stock Debian kernel/firmware packages (including `firmware-mediatek` for MediaTek Wi-Fi) and signed shim/GRUB packages on both architectures |
| Astra packages | `packages/astra-*` | Real `.deb` packages built by `scripts/build-packages.sh` |
| System utilities | `astra-base-files/rootfs/usr/bin` and `usr/lib/astra` | `astra-ctl` (info/health/boot-status/logs/report/hwinfo/storage/network/user/repair/bench), `astra-selftest`, `astra-autotest`, `astra-persistence`, `astra-bench`, `astra-firstboot`, `astra-network-test`, `astra-boot-repair`; shared pure audit helpers in `usr/lib/astra/core-lib.sh`, operational storage/account-recovery commands in `usr/lib/astra/storage-lib.sh`, and the boot RAID assembler `usr/lib/astra/raid-boot-assemble.sh` |
| System defaults | `astra-base-files/rootfs` | `os-release`, issue/motd, HTTPS APT sources, systemd presets (including the `astra-raid-assemble.service` oneshot), journald/sysctl/GRUB defaults, GRUB single-user recovery entry, sudoers policy |
| Control Center | `astra-tui/` (Rust) | Text UI, system data collection, background jobs with stdin support, embedded PTY terminal, full-screen shell hand-off |
| Installer | `packages/astra-installer` | Text UI and orchestration of parted/mkfs/rsync/chroot/grub with space validation, recovery logging and verification |
| Build infrastructure | `scripts/`, `.github/workflows/` | Reproducible ISO/package builds, CI, QEMU verification, dual-boot fixture builder and benchmarks |
| Tests | `tests/` | Syntax, configuration, unit, installer helper, QEMU live/install/persistence/portable/network/dual-boot integration and benchmark suites |

## Build pipeline

`scripts/build-iso.sh <arch>` performs:

1. **Native packages** — `scripts/build-packages.sh` compiles `astra-tui` via
   `scripts/build-tui.sh` (native or cross with `aarch64-linux-gnu-gcc`) and
   stages `astra-base-files`, `astra-tui` and `astra-installer` as `.deb`
   files under `build/packages/<arch>/`, with generated conffile lists,
   explicit modes, version substitution and optional reproducible timestamps.
2. **Live configuration** — copies `live-build/config` into a working
   directory and customises live-build's own bootloader templates before the
   ISO is generated: Astra menu labels, a minimal text-mode GRUB `config.cfg`
   (`set default=0`, `set timeout=5`, `set timeout_style=menu`,
   `terminal_output console`) replacing upstream's optional video/font/theme
   probes (which stall on headless firmware, notably arm64 UEFI), GRUB
   `unicode.pf2`, and `.astra-build-info` via `config/includes.binary`. It
   then installs the `.deb` files as live-build local packages
   (`config/packages.chroot`) and the architecture package list, and invokes
   `lb config` with the Debian Trixie mirror, `iso-hybrid`, bootloaders
   (`syslinux,grub-efi` on amd64, `grub-efi` on arm64), signed UEFI Secure
   Boot (`--uefi-secure-boot enable` with `shim-signed` and
   `grub-efi-<arch>-signed` in the package lists), zstd SquashFS, no
   recommends/indices, and the shared live kernel command line. The build
   asserts live-build reported `UEFI Secure Boot support enabled` and records
   `uefi_secure_boot=enabled` in the ISO provenance and `.buildinfo`.
3. **`lb build`** — Debian Live bootstraps the chroot, installs packages,
   copies local packages, runs preseed and chroot hooks, builds the SquashFS
   root and the hybrid ISO, and runs the binary branding hook.
4. **Chroot hook (`9000-astra-finalize.hook.chroot`)** — installs the
   authoritative `/usr/lib/os-release` and `/etc/os-release` symlink, APT
   sources, locale/timezone/keyboard/hosts, GRUB defaults, service policy
   (disables periodic APT/man-db timers, NetworkManager-wait-online,
   ModemManager, e2scrub, `systemd-networkd` service/socket/wait-online units
   and removes their wants symlinks since NetworkManager owns networking;
   enables `astra-loopback.service`, the autotest unit and the
   `astra-raid-assemble.service` oneshot), cleans package
   lists/caches and asserts that Astra binaries, storage tools and
   `/usr/lib/astra/raid-boot-assemble.sh` are present.
5. **Binary hook (`9500-astra-branding.hook.binary`)** — secondary branding
   of the binary tree and provenance; it is safe to run from the binary tree
   root. Boot-menu branding and timeouts that must reach the ISO are applied
   in step 2, because live-build runs binary hooks after creating the ISO.
6. **Output** — `dist/astra-os-<version>-<arch>.iso`, `.sha256` and
   `.buildinfo`; the build checks that `.astra-build-info` is present on the
   produced ISO.

Builds run in CI inside a privileged `debian:trixie` container so the build
environment matches the target distribution. arm64 is a separate architecture
target: packages, kernel flavour, GRUB modules and bootloader settings are
architecture-specific; arm64 builds use Debian's foreign bootstrap with
`qemu-user-static`/binfmt.

QEMU validation runs on x86_64 hosts. amd64 tests use KVM when available and
otherwise fall back to TCG; arm64 tests run under TCG on QEMU `virt` with
`-cpu cortex-a57` (current AAVMF firmware hangs during CPU init with
`-cpu max`), AAVMF non-Secure-Boot firmware, virtio-blk disks, a virtio-scsi
CD-ROM and no default NIC (except amd64 network/installed tests, which use an
explicit QEMU user-mode `e1000` NIC). Portable USB tests attach the target as
USB mass storage through `qemu-xhci` + `usb-storage` and boot the installed
disk with fresh UEFI NVRAM to force the removable fallback loader. The
dual-boot test uses a real Debian OS disk image built inside a privileged
`debian:trixie` container and boots both OSes with UEFI firmware.

## Live boot and persistence

`lb config --bootappend-live` sets:

```
boot=live components quiet console=tty0 console=ttyS0,115200n8
username=astra hostname=astra user-fullname=Astra locales=en_US.UTF-8
keyboard-layouts=us timezone=UTC persistence astra.autotest=auto
```

On arm64 the command line additionally appends `console=ttyAMA0,115200n8` last
so PL011 UARTs (as on QEMU `virt`) receive `/dev/console`.

- `live-boot` finds `/live/filesystem.squashfs` on the medium and builds an
  overlay root.
- `live-config` creates user `astra`, grants passwordless sudo (Debian Live
  default), sets hostname/locale/keyboard, and configures tty1 autologin.
- `persistence` enables Debian Live persistence volumes (filesystem/partition
  label `persistence` with `persistence.conf`). live-boot continues without
  persistence when no volume is present.
- `console=ttyS0` also starts a serial getty and sends console output to
  serial for headless use and automated tests.

## Control Center design

`astra-tui` is a Rust 2021 binary built on Ratatui 0.29 and Crossterm 0.28;
it uses only 16 ANSI colours for Linux virtual-console compatibility.

- `model.rs` — data types and pure parsers for `os-release`, `/proc/stat`,
  `/proc/meminfo`, `df`, `dpkg-query`, `apt-cache search`, `nmcli`,
  `systemctl`, `lsblk`, `ps`, `/etc/passwd` and `/etc/group` (including
  primary/supplementary membership checks), `localectl`,
  `ip route`/`resolv.conf`, IPv4/CIDR validation and account/password
  validation; all covered by unit tests.
- `system.rs` — read-only collectors reading real files/`/proc`/`/sys` or
  invoking real tools. Dynamic overview refresh only reads `/proc`.
- `jobs.rs` — launches commands in a worker thread, streams stdout/stderr
  lines over an `mpsc` channel, optionally feeds stdin (used for user
  password operations and Wi-Fi), and reports the exit status. Privileged jobs
  are prefixed with `sudo -n --` when not already root. Package search now runs
  as a background job and populates the search view on success rather than
  blocking the UI thread.
- `app.rs` — state machine: 9 modules, sub-views for package search, running
  processes and user accounts, modal input/confirm/message/help/job/terminal
  modes, validation, keybindings and action dispatch. User/group mutations go
  through `astra-ctl user` with passwords on stdin; last-administrator and
  root/current-login deletion guards are enforced in both layers.
- `ui.rs` — rendering with a responsive layout (minimum 64×20; sidebar width
  24 at ≥100 columns, 22 at ≥80, 18 below; shared `main_content_size()` used
  by both rendering and PTY sizing), scrollable tables, dialogs,
  loading/empty/error states, and `selftest_render()` which draws every module
  on a Ratatui `TestBackend`. Tests cover 60×15 too-small, 64×20 minimum,
  80×24 and 120×40 wide layouts.
- `terminal.rs` — embedded PTY terminal built on the mature `portable-pty`
  0.9 crate (PTY spawn/read/write/resize/wait) and `vt100` 0.15 parser
  (ANSI/control sequences, scrollback, alternate screen, application cursor),
  rendered with a 16-colour mapping for Linux console compatibility; key input
  is encoded to terminal byte sequences, resizing follows `main_content_size`,
  and closing attempts graceful `exit`, then SIGHUP, then kill/wait. Spawned
  as root with `SUDO_USER`, Bash drops privileges with `setpriv --init-groups`.
- `shell.rs` — full-screen Bash hand-off: suspends raw mode/alternate screen,
  starts `/bin/bash -l` in a new process group made the terminal's foreground
  group (`setpgid` + `tcsetpgrp`) so job control and signals work, and resumes
  the TUI when Bash exits. If the TUI runs as root after a `sudo` launch, Bash
  drops privileges to the invoking account with `initgroups`/`setgid`/`setuid`.
- `views.rs` — shared hardware text lines and maintenance/settings lists.

No simulated data or placeholder controls exist: unavailable commands are
shown as errors; background jobs show real streaming output and exit status.
System management covers packages (installed filter, non-blocking repository
search, install/remove/update/upgrade, policy/metadata details), networking
(device and Wi-Fi status, connect/disconnect/scan/radio, interface/route/DNS
diagnostics, gateway ping, static IPv4, DHCP restore, NetworkManager repair),
services and processes (systemd start/stop/restart/enable/disable, status and
journal details via background job, real `ps` listing and guarded
SIGTERM/SIGKILL), storage (block-device table with active swap status;
mount/unmount/details with system-mount protection; read-only fsck `F`,
guarded unmounted repair `R` with confirmation and offline-root guidance,
swap status `w`, confirmed swap enable/disable `e`, full storage health `s`
and fstab validation `f` as non-blocking jobs; plus preview-and-confirm
operations for partition create/resize/delete `p`/`z`/`x`, LVM PV create `P`,
LVM deactivate `V`, LUKS open/close/format `O`/`C`/`K` using key-file paths
only, and RAID create/stop/detail `N`/`S`/`M` — each shows the exact
`astra-ctl` command and runs it as a job, with validation and dependency
checks delegated to `astra-ctl` and no secret material in TUI state or argv),
settings (hostname, timezone,
NTP, keyboard, locale), users and
permissions (list, create, password, lock/unlock, add/remove group,
create/delete group, delete with last-admin guard, id/stat/passwd details),
maintenance (update, upgrade, clean, autoremove, package repair, boot/failure
diagnostics, storage check, account database backup, log view, health check,
diagnostic report, journal vacuum, fstrim, power), and the embedded Bash
terminal plus full-screen hand-off.

### Integrated terminal decision

The Shell module provides both an embedded PTY terminal (`Enter`) and the
original full-screen Bash hand-off (`h`). The embedded terminal uses the
mature `portable-pty` crate for real PTY creation/I/O/resize/signals and the
mature `vt100` crate for terminal parsing and screen state rather than
hand-writing a VT emulator. `vt100` 0.15.2 is pinned because 0.16 requires
`unicode-width ^0.2.1`, conflicting with Ratatui 0.29's exact
`unicode-width =0.2.0`; 0.15.2 uses `unicode-width ^0.1.10` so Cargo can
resolve both.

The embedded session runs real `/bin/bash -l` inside the main TUI pane with
interactive input/output, ANSI colours mapped down to the 16-colour palette,
scrollback (`Shift+PgUp`/`Shift+PgDn`), job control and resizing synchronized
with the pane (`main_content_size`). `exit` ends the shell and returns to the
Shell screen; `F10` closes the session with a graceful `exit`, then SIGHUP,
then kill/wait and reap; dropping the session also terminates/reaps the child
so no shell or zombie is left behind. The full-screen hand-off remains
available for programs that need the entire console; it temporarily leaves the
alternate screen, runs Bash on the real controlling terminal, and resumes the
TUI on exit. This keeps both everyday embedded command work and full-screen
console applications supported without replacing the TUI or adding a desktop
terminal stack.

## Installer design

`astra-installer` is a Bash orchestrator with whiptail dialogs and a separately
unit-tested helper library (`installer-lib.sh`). It never implements
filesystems, partitioning, bootloading or copying itself:

- Disk discovery and checks: `lsblk`, `blockdev`, `parted -m print`,
  `parted -m print free`, `blkid`, `findmnt`, `udevadm`, plus live-source,
  transport, mounted-partition and required-space (live root size + 512 MiB
  margin, minimum floors) checks. Only whole disks (`TYPE=disk`) are accepted;
  logical volumes/partitions are rejected so an LV cannot be mistaken for a
  physical disk. Immediately before any destructive write,
  `validate_disk_before_write` re-checks the target device, size, live/mount
  state and (free mode) unchanged free region/ESP, and logs
  `Pre-write validation OK`; changed/ambiguous layouts fail safely.
- Wipe: `wipefs`, `parted mklabel/mkpart/set`, `mkfs.vfat`, `mkfs.ext4`;
  non-standard layouts create an additional 1 GiB ext4 `/boot` and a
  root/container partition (LVM PV, LUKS2, or LUKS2 -> LVM PV).
- Free-space install: parse `parted` machine output for the largest free
  region, add one partition (standard) or `/boot` + root/container partitions
  (non-standard), reuse an existing GPT ESP on UEFI, preserve all existing ESP
  files and any existing fallback loader unchanged, and run `os-prober` to show
  detected operating systems before confirmation.
- Storage layouts: `standard`, `lvm`, `luks`, `luks-lvm`; prerequisite checks
  validate tools (`lvm2`, `cryptsetup`), key file permissions/emptiness and
  free-space/partition-slot requirements. LUKS2 formatting/opening and
  VG/LV creation use `cryptsetup` and `pvcreate`/`vgcreate`/`lvcreate` with
  `--config 'devices { use_devicesfile = 0 }'`; no passphrase is placed in
  argv/logs and interactive passphrases live only in a mode-0600 `/run` temp
  file removed by the cleanup trap.
- Copy: `rsync -aHAXx` of the running overlay root with explicit excludes for
  runtime directories, live mounts, the ephemeral live user home, machine-id
  and the target ESP. In free-space mode the mounted existing ESP is left
  untouched (no cleanup of its existing bootloader/OS files); wipe mode
  formats the ESP and clears any live leftovers.
- Target configuration: live user/sudo/autologin cleanup, hostname/hosts,
  fresh machine-id, fstab UUID entries (root, optional separate `/boot`, ESP),
  keyless `/etc/crypttab` for encrypted layouts, `adduser` + `chpasswd` +
  `usermod` (unattended passwords may come from `--password-file`), locked root
  password (`passwd -l root`), bind-mounted `/dev /proc /run` and recursively
  bound `/sys` (so efivarfs is visible and `grub-install` can add an NVRAM boot
  entry), target initramfs regeneration with
  `update-initramfs.orig.initramfs-tools` when live-tools provides the wrapper
  (after verifying `cryptsetup-initramfs`/`lvm2` are installed in the target for
  those layouts and requiring `cryptroot/crypttab` in every encrypted-layout
  initrd), `grub-install`, `update-grub`
  (with `os-prober`, which also emits the packaged GRUB `41_astra_recovery`
  single-user recovery entry and supports separate `/boot`), a UEFI fallback
  loader at `/EFI/BOOT/BOOTX64.EFI` (amd64) or `BOOTAA64.EFI` (arm64) for
  whole-disk installs or when no existing fallback exists, and the
  `/etc/astra/first-boot` marker. LUKS passphrases are normalized to a
  no-trailing-newline mode-0600 `/run` temp file (interactive input or first
  line of `--encryption-key-file`) so keyslot creation matches the initramfs
  unlock prompt; the temp file is removed by cleanup.
- Secure Boot chain (amd64 and arm64): when signed packages are present and
  no other OS's `/EFI/debian/grub.cfg` exists, the installer installs Debian's
  Microsoft-signed shim and Debian-signed GRUB under `EFI/astra` and
  `EFI/debian`, writes an early config at `/EFI/debian/grub.cfg` searching for
  the boot filesystem UUID (the root UUID for standard layout, the separate
  `/boot` UUID for `lvm`/`luks`/`luks-lvm`) and pointing to the matching
  `/grub` or `/boot/grub` prefix, installs a signed removable fallback loader
  when no other fallback exists, and creates an NVRAM entry pointing at the
  signed shim. Existing `/EFI/debian/grub.cfg` from another OS is preserved by
  falling back to the unsigned `EFI/astra` chain.
- Storage detection and layout: reports existing LVM physical volumes, LUKS and
  Linux RAID member partitions in interactive summaries and logs; free-space
  installs preserve them byte-for-byte and never activate/format existing
  volumes. Non-standard layouts create new LVM/LUKS containers only on the new
  data partition; the disk picker still lists whole disks only.
- Boot repair: `astra-boot-repair --disk DEV` or `--root PART` (live ISO)
  supports standard ext4, separate `/boot`, LVM, LUKS and LUKS+LVM layouts. It
  detects the installed Astra root (direct filesystem, LUKS container opened
  with `--key-file`/interactive prompt, LVM PV, or LUKS→LVM), validates that
  VGs are complete and all PVs/`/boot`/ESP belong to the selected disk, mounts
  the root read-only and prints a machine-readable `ASTRA-BOOT-REPAIR: REPORT`
  line, then requires `--yes` or an interactive `y` confirmation before any
  persistent write. It mounts separate `/boot` and ESP, binds virtual
  filesystems, repairs or verifies a keyless `/etc/crypttab` entry (with
  backup), restores missing kernel/initramfs from the matching live system,
  regenerates initramfs through the target's original command and verifies
  with `lsinitramfs` that cryptroot/LVM tooling is present, restores the signed
  Debian shim/GRUB chain (or unsigned/BIOS chain) and early config for the
  boot filesystem UUID/prefix, runs the target's `update-grub`, and verifies
  grub.cfg/kernel/initramfs/EFI files. Before overwriting an existing
  `/boot/grub/grub.cfg` or early signed EFI GRUB config (and before replacing
  an invalid crypttab), it copies the existing file to
  `<path>.astra-boot-repair.bak` and logs `ASTRA-BOOT-REPAIR: BACKUP ...`.
  `INT`/`TERM`/`HUP` traps mark the repair interrupted and run cleanup
  (unmount, deactivate only the VG it activated, close only the LUKS mapping
  it opened, remove the mount directory) with
  `ASTRA-BOOT-REPAIR: INTERRUPTED cleanup=complete`. Cleanup leaves unrelated
  OSes untouched; repeated repairs are idempotent and tested after an
  interrupted run.
- Recovery and failure reporting: `EXIT`/`ERR`/`INT`/`TERM` traps unmount
  recursively (with lazy fallback), deactivate a VG created by this install,
  close an opened LUKS mapping, remove the temporary passphrase file, retain
  the installer log on the target when possible and print recovery guidance;
  failure never claims success. Cleanup then inspects the real system and emits
  machine-readable `ASTRA-INSTALLER: CLEANUP mounts=... luks=... vg=...
  temp_key=... stage=...`, `STATE disk=... partitions=... luks=... vg=...
  stage=...` and on failure `RECOVERY stage=...` lines. Test-only
  `ASTRA_INSTALLER_FAIL_STAGE` stages (`partition`, `filesystem`, `lvm`,
  `luks_format`, `luks_open`, `packages`, `initramfs`, `grub`, `final`) inject
  failures after controlled operations for QEMU rollback validation across
  `standard`, `lvm`, `luks` and `luks-lvm` free-space installs plus preflight
  disk-too-small/missing-ESP/encrypted-free-space-too-small failures.
- Verification: root UUID, fstab, optional `/boot` UUID/entry, LUKS container
  type/UUID/mapping/keyless crypttab, LVM LV, initramfs cryptroot support
  (`lsinitramfs` when available), account/shadow, locked root state, sudo and
  `astra-tui` group membership, nonempty kernel/initramfs, GRUB config
  referencing the root UUID and kernel, GRUB/EFI files and fallback loader,
  first-boot marker, Astra binaries, and absence of live-config artefacts.
  Success is only reported after verification.

## Automated validation design

`astra-autotest.service` is enabled in the live image and runs
`astra-autotest` when the kernel command line has `astra.autotest=auto` and
the live medium contains `/astra-autotest`. Production ISOs have no trigger
file, so the script exits immediately. Test ISOs are created from production
ISOs with `scripts/make-test-iso.sh` (xorriso adds the trigger and replays the
boot image). Trigger actions: `selftest` (also validates the machine-readable
hwinfo report and MAC redaction), `install`, `install-free`, `install-lvm`,
`install-luks`, `install-luks-lvm`, `usb-install`
(passwords via mode-0600 file), `network-test`, `persistence-create`,
`persistence-write`, `persistence-check`, `benchmark`, `boot-repair`,
`boot-repair-root`, `boot-repair-luks`, `boot-repair-stress`, `install-fail`,
`install-preflight-fail`, `damage-crypttab`, `secureboot-check`; each powers
off after printing machine-readable markers. `install-fail` and
`install-preflight-fail` accept the storage layout as a third argument
(`standard|lvm|luks|luks-lvm`), and `damage-crypttab` supports `remove` and
`invalid` modes. QEMU harnesses parse the markers.

Dedicated harnesses under `tests/qemu/` cover: live boot/selftest
(`live-boot.sh`), persistence (`persistence.sh`), whole-disk/free-space
installation with full installed-system validation and interactive TUI storage
workflow checks (`install.sh` + `installed-login.py`), portable USB
installation/boot with host-disk SHA-256 guards and fresh UEFI NVRAM
(`portable.sh`, optional `SECUREBOOT=1` on both architectures), NetworkManager
DHCP/DNS/static/restart/networkd checks (`network.sh` and installed checks),
real existing-OS dual-boot validation (`dualboot.sh` +
`scripts/build-dualboot-os.sh`), Windows-like/BitLocker-style partition and ESP
preservation (`windows-dualboot.sh` + `scripts/build-windows-fixture.sh`), LVM
PV/VG/LV detection, preservation and activation (`lvm.sh` +
`scripts/build-lvm-fixture.sh`), disposable-disk storage safety/recovery
workflows (`storage.sh` + `storage-guest.sh`), installer failure injection and
rollback across controlled stages and preflight failures (`install-failure.sh`),
advanced storage boot repair per layout (`recovery-storage.sh`), RAID
configuration persistence and normal/missing-member/restored-member boot
behavior (`raid-persistence.sh` + `raid-persistence-guest.sh`), GRUB recovery
entry boot selection (`grub-recovery.sh` + `grub-recovery-boot.py`), encrypted
and LVM root installation/boot on amd64 and arm64 (`encrypted-root.sh`), Secure
Boot live ISO/installed enforcement/fallback/kernel reinstall/negative boot for
amd64 and arm64 plus encrypted `luks-lvm` on amd64 (`secureboot.sh`,
`encrypted-root.sh` with `ASTRA_SECUREBOOT=1`), UEFI boot-failure simulation and
repair (`recovery.sh`), BIOS boot-failure simulation and repair
(`recovery-bios.sh`), and benchmarks (`benchmark.sh`). Installed-system
validation exercises
`astra-ctl health/logs/report/repair/hwinfo` (human and machine output,
redaction, listening-socket check), `astra-bench` (requiring
`boot_time_status=complete` and numeric positive `boot_time_ms`),
`astra-persistence`, `astra-firstboot` (unattended and serial-driven
interactive whiptail), the embedded PTY terminal (commands, job control,
resize, exit, F10 cleanup, foreground-job close/reap unit test) and the
full-screen Bash hand-off, including invalid-input and permission/error paths.
`tests/security-audit.sh` statically verifies security defaults, and
`scripts/verify-release-artifacts.sh` validates release checksums/buildinfo
(including `uefi_secure_boot=enabled`) in CI before any tag-triggered
publication.

## System utilities, first boot and diagnostics

- `astra-firstboot` is a one-time setup wizard launched from the `tty1` login
  profile while `/etc/astra/first-boot` exists. It validates and applies
  hostname, timezone/NTP, locale and keyboard layout, displays network status
  and runs `astra-ctl health`. `--unattended` validates the same values and
  health without prompts and clears the marker; `--check` supports the narrow
  sudoers probe. Only `%astra-tui` members may run it as root through the
  explicit sudoers rule.
- `41_astra_recovery` (installed under `/etc/grub.d`) adds the GRUB
  single-user recovery shell entry when a valid root UUID in `/etc/fstab` and
  a matching kernel/initramfs pair exist; it skips silently otherwise so
  `update-grub` never fails because of the optional entry. Its mode is set by
  the `astra-base-files` postinst and it has a POSIX-sh syntax check and unit
  test coverage.
- `astra-persistence status|verify|create` inspects persistence-labelled
  devices/mounts, verifies the live `/ union` configuration and can format an
  unmounted device as ext4 label `persistence` with `persistence.conf`.

## Storage operations architecture

Storage functionality is layered rather than reimplementing Linux storage:

- **Pure helpers (`core-lib.sh`, unit-tested):** fstab line/option/source/type
  audit and single-entry audit, add/remove rendering, account database
  metadata audit, mode helpers, filesystem checker/argument mapping,
  parted free-region parsing, partition path naming, LVM name/mapper helpers,
  LUKS keyslot parsing, partition type identifier validation and `/proc/mdstat`
  health summarization. These are shared with `astra-ctl`, `astra-tui` tests and
  the unit suite.
- **Operational library (`storage-lib.sh`, sourced by `astra-ctl`):**
  root-only commands that validate arguments, resolve block devices to their
  real `/dev` paths, capture device identity (`lsblk MAJ:MIN,SIZE,MODEL`),
  reject option-like/control-character/whitespace paths, inspect mount/swap/
  holder state with `findmnt`/`/proc/swaps`/`/sys/class/block/*/holders`,
  preview changes, require confirmation (`--yes` or interactive `y`), invoke
  mature tools, and verify resulting state. New Cycle 7 command families cover
  partition free/verify/resize/flags/type, LVM PV/VG/LV lifecycle and metadata
  backup/restore, LUKS keyslots/header backup/verify/restore/diagnostics, RAID
  create/assemble/stop/status/members and read-only `storage recover`.
  `astra-ctl storage` dispatches to it; `astra-ctl user backup|restore`
  dispatches to its account recovery functions.
- **Mature Linux tools only:** `lsblk`, `blkid`, `findmnt`, `mount`, `umount`,
  `parted`, `sfdisk`, `mkfs.ext2/3/4`, `mkfs.vfat`, `mkfs.xfs`, `mkfs.btrfs`,
  `mkswap`, `swapon`/`swapoff`, `e2fsck`, `resize2fs`, `dumpe2fs`, `fsck.vfat`,
  `xfs_repair`, `btrfs`, `pvs`/`vgs`/`lvs`/`pvcreate`/`pvremove`/`vgcreate`/
  `vgremove`/`vgextend`/`lvcreate`/`lvremove`/`lvextend`/`lvreduce`/
  `vgcfgbackup`/`vgcfgrestore`/`vgchange`/`lvchange` from `lvm2`,
  `cryptsetup` from `cryptsetup-bin`, `mdadm`, and `/proc/mdstat` for RAID.
  No low-level filesystem, partition-table, LVM, LUKS or RAID metadata formats
  are implemented in Astra code.
- **Device and system protection:** destructive operations refuse the running
  root/boot/EFI device (`storage_is_system_device`), system disks for
  partition-table changes (`storage_disk_is_system_disk`), mounted filesystems
  and active swap (`storage_mountpoints_of`, `/proc/swaps`), whole disks with
  existing partitions for whole-disk mkfs, option-shaped paths, and dependent
  device-mapper/LVM/RAID holders (`storage_block_holders`). Identity is
  rechecked immediately before destructive mkfs/LUKS/partition operations.
  Other-OS partitions are reported before partition changes; nothing on the
  running system disk is modified by the partition command.
- **fstab transaction:** validation is done on a temporary file in `/etc`
  before replacement; backups are created under `/var/backups/astra/fstab`
  (0700 root directory, 0600 files, `latest` symlink); `/etc/fstab` ownership
  and mode are copied to the temporary file; replacement is a single `mv` on
  the same filesystem; the resulting hash and post-apply validation are
  verified; on mismatch/validation failure the backup is restored through the
  same atomic temp-file path and a `ASTRA-FSTAB: rollback` marker is emitted.
- **Safe filesystem checking and resizing:** the filesystem type comes from
  `blkid`/`lsblk` before selecting the checker. Mounted repair is refused with
  an explanation; for root it prints the live-medium offline command. Repair
  requires `--repair --yes`, reports tool exit codes/output, and runs a
  read-only verification check afterwards. Unsupported filesystems and missing
  tools are reported explicitly rather than guessed. Partition resize and
  LVM shrink validate ext2/3/4 cleanliness and minimum size before changing
  boundaries; filesystem shrink precedes partition/LV shrink and partial
  failures report recovery guidance.
- **Encrypted-root unlock:** the installer and initramfs use a keyless
  `/etc/crypttab` entry and ask for the LUKS2 passphrase on the physical
  console at boot; `/boot` and the ESP remain unencrypted and Secure Boot
  verifies the shim/GRUB/kernel/initramfs chain. TPM2 automatic unlock was
  evaluated in Cycle 9 and deliberately not implemented or default-enabled: it
  would require TPM2 userspace/initramfs integration, a Secure Boot PCR policy
  with re-enrollment on firmware changes, a retained recovery passphrase
  keyslot, explicit opt-in configuration and swtpm/AAVMF/OVMF validation. No
  new package, daemon or crypttab field is added; the manual passphrase path
  remains the only documented and tested unlock mechanism (see SECURITY.md).
- **LVM/LUKS/RAID boundaries:** LVM commands pass a full-device-scan override
  (`devices { use_devicesfile = 0 }`) so existing/imported PVs are visible;
  activation/deactivation verify both LV attributes and `/dev/mapper` nodes.
  Metadata backups live in root-only `/var/backups/astra/lvm` (0600 files);
  restore requires an inactive VG and takes an automatic safety backup.
  `lvm2`/`cryptsetup-bin`/`cryptsetup-initramfs`/`mdadm`/`xfsprogs`/
  `btrfs-progs` are in the common package list but LVM and RAID monitoring
  services are disabled by preset and chroot hook (no permanently running
  storage daemon). The lightweight oneshot `astra-raid-assemble.service` runs
  `/usr/lib/astra/raid-boot-assemble.sh` at boot; it is a no-op unless the
  Astra managed block exists in `/etc/mdadm/mdadm.conf` and only assembles
  configured UUIDs whose configured members are all visible (never degraded,
  never unknown arrays). `raid save-config` writes/validates that marked block
  atomically with a backup whose restoration is tested after config corruption;
  `raid validate-config` validates markers/array paths/UUIDs and rejects
  incomplete member lists without `--degraded`. LUKS uses LUKS2 and a key-file path only; key file
  permissions are validated (world-writable refused, readable warns); mapping
  names are validated; close refuses mounted/active-swap/holder-bearing
  mappings; keyslot management verifies old/new keys and refuses removing the
  last keyslot; header backups are atomic/mode 0600/UUID-verified and restore
  requires a closed container. RAID management is explicit (create/assemble/
  stop with UUID/member checks and holder/system guards); no destructive
  repair is automated. Member failure/removal, degraded-mode mounting,
  re-add/rebuild completion and post-rebuild data integrity are QEMU-tested
  with native `mdadm --manage` on disposable members; there is no Astra
  replace-member/hot-spare command and no automatic RAID repair. `storage
  recover` emits a structured read-only report
  classifying the root layout and listing what failed, affected devices,
  safe operations, manual interventions and backup requirements; RAID
  diagnostics also flag arrays configured in the Astra managed block that are
  not active at boot (for example due to a missing member).
- **Data-loss and failure behavior:** destructive commands are explicit and
  confirmed; `fsck --repair`, `mkfs`, partition/LVM/LUKS/RAID changes carry
  native tool risks (uncorrectable corruption or wrong device selection may
  lose data). Astra cleans up temporary files and incomplete swap-file/account/
  fstab/LUKS-header staging files, verifies final state, and reports nonzero
  failures with partial-state markers where a filesystem/LV operation can
  succeed partially. Account restore takes `/etc/.pwd.lock`, keeps a safety
  backup and rolls back on metadata/content/equality failure. `storage recover`
  is read-only guidance and never performs automatic destructive repair.

## Account database recovery architecture

`astra-ctl user backup` creates root-only timestamped backup directories under
`/var/backups/astra/accountdb` (0700 directory, 0600 files: `passwd`, `group`,
`shadow`, optional `gshadow`, `checksums.sha256`, `label`; `latest` symlink).
Backups validate current ownership/permissions (via
`core_account_metadata_audit`) and record hashes with `sha256sum`.
`astra-ctl user restore` validates the backup directory ownership/modes,
regular non-symlink files, manifest entries and checksums, audits content with
`core_userdb_audit`, refuses to overwrite valid differing data unless
`--force`, stages files in `/etc` with safe owner/mode while holding
`/etc/.pwd.lock` via `flock`, moves them atomically, verifies metadata,
content audit and byte equality, and rolls back from the pre-restore safety
backup on failure. Password hashes are copied byte-for-byte and never printed
or reconstructed. If no valid backup exists, current files are untouched and
the command prints a safe manual recovery path.

## Bootloader recovery entry architecture

`/etc/grub.d/41_astra_recovery` generates one `menuentry` titled
`Astra OS (recovery shell - single user, no password)` only when `/etc/fstab`
has a `UUID=` root entry and a matching installed `vmlinuz-*`/`initrd.img-*`
pair exists; otherwise it emits nothing and exits 0. The entry boots the
installed kernel/initramfs with `root=UUID=... rw init=/bin/bash` and the
console options from `/etc/default/grub` minus `quiet`. It is covered by the
signed GRUB chain on Secure Boot systems and does not alter the boot chain.
QEMU validation arms it with `grub-reboot` (`next_entry` in
`/boot/grub/grubenv`), boots with fresh UEFI NVRAM, verifies PID 1 `bash`,
`/proc/cmdline`, rw ext4 root, kernel/initramfs presence, writes a persistent
marker, powers off, then boots normally and verifies the marker, systemd PID 1,
normal cmdline/root state and that `next_entry` was consumed. The entry is
intentionally passwordless on the physical console; console security requires
a separately configured GRUB/firmware password (see SECURITY.md).
- `astra-ctl` provides `info`, `health`, `boot-status`, `logs`, `report`,
  `hwinfo`, `storage status|fstab|fsck|mkfs|swap|partition|lvm|luks|raid`,
  `network status|repair`,
  `user list|check|add|delete|passwd|lock|unlock|add-group|remove-group|create-group|delete-group|backup|backups|restore`,
  `repair`, `mode`, `version`, `selftest` and `bench`; `astra-ctl hwinfo
  [--machine] [file]`
  collects firmware/SecureBoot/EFI-variable state, bootloader identification,
  CPU flags/virtualization, memory, DMI (no serials), PCI, USB, storage
  transport/partition table/filesystem/optional health, network interfaces
  with driver/firmware-package hints, routes/DNS/NetworkManager state, input
  devices, console/terminal color/Unicode fields, listening sockets, firmware
  messages and modules for the physical hardware validation kit
  (`docs/HARDWARE-TESTING.md`), with MAC/SSID/connection-name redaction and a
  stable `ASTRA-HWINFO: key=value` machine format. `astra-bench` measures
  real memory, standardized idle CPU (1 s warm-up + 5 x 1 s samples with
  median/min/max), boot time from `systemd-analyze` only when complete
  (`boot_time_status=complete|incomplete|unavailable`; `boot_time_ms` numeric
  or `unavailable`), process/service counts, package/storage footprint, active
  memory during a headless TUI render, TUI startup/headless render time and
  embedded PTY terminal startup/round-trip time. `core-lib.sh` holds pure
  audit/validation helpers shared with unit tests: account/group/shadow
  consistency, fstab syntax, GRUB reference checks, file-write permission bits,
  lock-file detection, name/password validation and shadow lock-state parsing
  (without printing hashes). `astra-ctl health` and `boot-status` combine
  those checks with real system state; `astra-ctl repair` refuses to race a
  held dpkg/apt lock and verifies `dpkg --audit` is clean afterwards.
  `astra-ctl user` is the shared validated implementation used by both the CLI
  and the Control Center, and `astra-ctl network repair` restarts
  NetworkManager with an active-state wait; `astra-ctl storage` reports block
  devices, swap, LVM/LUKS/RAID diagnostics and validates fstab/device
  availability and root mount state, with the operational storage commands
  described above. `storage-lib.sh` holds those operational commands so
  `astra-ctl` stays a dispatcher; `core-lib.sh` also provides the pure fstab,
  account-metadata, fsck-mapping and parted-free-region helpers used by the
  unit tests.
  `astra-network-test` verifies
  the NetworkManager DHCP/DNS/route/static/restore/restart path (including
  `astra-ctl network status` and `network repair`) and absence of
  duplicate networkd units. `astra-boot-repair` restores GRUB
  configuration/loaders using the installed system's own tools and validates
  target/ESP ownership before writing.
- Installed-system validation in `installed-login.py` drives the serial
  console through selftest, first boot (unattended and interactive whiptail),
  `astra-ctl` end-to-end commands with error/permission/invalid-input cases
  (including `boot-status` clean and transient failed-unit recovery, `storage`
  clean/invalid-fstab failure and restore, `network status`/repair, `user`
  create/password/lock/unlock/group/delete/guards/consistency audit and
  dpkg-lock repair failure), `astra-persistence`, `astra-bench`, the embedded
  terminal and the Bash hand-off, and asserts the GRUB recovery shell entry.
  Its `storage-guest.sh` mode runs on a disposable installed system with a
  blank 2 GiB `/dev/vdb` and loop devices: storage status, fstab invalid
  fixtures and atomic add/remove/restore/rollback, ext4/vfat/xfs/btrfs/ext2/
  ext3 fsck/mkfs checks, GPT and MS-DOS partition create/delete/free/verify/
  flags/type/resize with mounted/active-swap/system-disk/holder guards, swap
  partition/file lifecycle, LVM create/extend/resize/reduce/remove and metadata
  backup/restore/missing-PV diagnostics, LUKS keyslots/passphrase change/header
  backup/verify/restore and locked/unlocked diagnostics, RAID create/members/
  stop/explicit assemble/degraded diagnostics, read-only recovery diagnostics,
  missing-utility paths, device disappearance, and account database
  backup/validation/tampered-backup/force-guard/corrupt-current/rollback
  recovery. `encrypted-root.sh` installs `lvm`, `luks` and `luks-lvm` layouts on
  disposable UEFI disks on amd64 and arm64, boots the LVM-root system directly
  and boots encrypted systems through the initramfs LUKS prompt to verify
  mapper/crypttab/LVM/health; with `ASTRA_SECUREBOOT=1` on amd64 it boots an
  installed `luks-lvm` system under Secure Boot enforcement with fresh
  Microsoft-keyed NVRAM and verifies the signed chain and unlock path.
  `install-failure.sh` injects failures after each applicable installer stage
  for `standard`/`lvm`/`luks`/`luks-lvm` on free-space targets with existing
  ESP/data partitions and verifies cleanup (no mounts, inactive LUKS/VG, no
  temp keys), structured recovery output, preserved existing partitions and
  preflight disk-too-small/missing-ESP/encrypted-free-space-too-small failures.
  `recovery-storage.sh` damages separate `/boot` (and crypttab for `luks-lvm`,
  using an invalid entry) on `lvm`/`luks`/`luks-lvm` installs, runs an
  interrupted/repeated repair stress path on `lvm` (TERM after mount, cleanup
  checks, two successful repairs and backups), checks the no-key locked-LUKS
  failure, repairs with `astra-boot-repair`, asserts layout/crypttab/initramfs/
  signed chain/backup output and boots each repaired system verifying backups.
  `raid-persistence.sh` installs once, then reboots with two disposable disks
  to create/persist a RAID1 array, verify config backup/corruption recovery and
  incomplete member-list guards, verify boot assembly and data, fail/remove a
  member, verify degraded diagnostics/data, re-add/rebuild to clean `[UU]` with
  data intact, boot with one member missing (documented inactive/manual or
  degraded reporting), and boot after restoring the member.
  `lvm.sh` with `LVM_TESTS=1`
  verifies LVM status, VG/LV activation/deactivation and mapper devices on the
  preserved fixture. The GRUB recovery harness (`grub-recovery.sh` +
  `grub-recovery-boot.py`) verifies recovery entry boot selection via
  `grub-reboot` and normal boot recovery. The interactive TUI's storage/user/
  group/network actions use the same tested `astra-ctl` operations; installed
  QEMU tests drive the TUI storage view interactively over serial to validate
  partition-create/resize/delete, LUKS format/open/close, RAID create/stop and
  LVM PV/deactivation previews with confirm/cancel, invalid input, Esc cancel,
  failed-job display and return to the UI, streamed read-only recovery output,
  actual device-state verification, transcript secret absence and unchanged
  disk state after cancel, in addition to Rust unit/render tests. Background
  TUI jobs run in their own process group; Esc or Ctrl+C cancels a running job
  (SIGTERM to the group, SIGKILL fallback after 2 seconds), shows a cancelled
  result and returns to a responsive UI.
- Installed-system validation also runs the Cycle 10 system-management tests in
  `install.sh` runs (amd64 BIOS/UEFI and arm64 UEFI): process listing/tree/
  details/limits/nice/signals/terminate/diagnostics, disposable systemd service
  lifecycle/journal/deps/boot-info/failed diagnostics/cgroup limits, package
  install/show/preview/hold/unhold/purge/repos/validate/signature/cache/history/
  check/repair/lock guards, NetworkManager profile create/modify/rename/delete/
  static IPv4/DHCP/IPv6/DNS/routes/Wi-Fi profile/diagnostics/backup/restore and
  rollback, configuration verify/incomplete detection/backup/restore with
  off-disk destination validation, plus serial-driven TUI process, service,
  network-profile, package, maintenance-backup and job-cancellation workflows.

## System management architecture (Cycle 10)

`packages/astra-base-files/rootfs/usr/lib/astra/system-lib.sh` implements the
operational subsystems behind `astra-ctl process|service|package|config` and the
extended `astra-ctl network` subcommands; `astra-ctl` remains a thin dispatcher
and the existing `storage`/`user` implementation is unchanged. All low-level
work is delegated to mature Linux tools: `/proc`, `ps`, `kill`, `renice`,
`prlimit`, `systemctl`/`journalctl`, `nmcli`/`ip`/`ping`, `apt-get`/`dpkg`/
`apt-mark`/`apt-cache`/`apt-config`, and `tar`.

- **Input and privilege boundaries:** unit names, package names, connection
  profile names, SSIDs, IPv4/IPv6 addresses and CIDRs, gateways, DNS lists,
  routes, ping hosts, signals, niceness ranges and process/unit/package IDs are
  validated before use. Read-only queries work for normal users; mutations
  require root (`system_require_root`), disruptive actions require `--yes` or
  an interactive confirmation (`system_confirm`), and process mutations refuse
  PID 1 and the calling `astra-ctl` process. Commands execute via argv arrays,
  never shell interpolation of user input.
- **Secrets:** Wi-Fi passwords are read from stdin, passed once through
  `nmcli --ask` via a pipeline (no argv expansion) and unset afterwards.
  `nmcli` is never asked for secret fields in diagnostics or connection details.
  Network and configuration backup archives are root-only mode-0600 tar files
  containing credentials; restore validates every archive path against an
  allowlist (no absolute paths, `..`, links, devices or unexpected files),
  takes a pre-restore safety backup, replaces files atomically and rolls back
  when NetworkManager fails to become active.
- **Package and network safety:** package mutations check all dpkg/apt lock
  files using the shared `core_lock_file_busy` helper and require free space on
  `/`; install verifies `dpkg-query` state and supports local `.deb` packages
  (apt-get with a `dpkg -i` fallback when offline). Network profile modification
  only reactivates a profile that is currently active; archive restore and
  configuration restore leave unrelated files and disk partitions untouched.
- **TUI integration and responsiveness:** `astra-tui` adds saved-connection and
  process-tree/filter views, process details/niceties/signals/diagnostics,
  service reload/mask/unmask/boot-info/dependencies/journal/failed workflows,
  package purge/hold/unhold/full-upgrade/preview/repair/repos/validation/
  signature/cache/history/dependency workflows and maintenance configuration
  backups. Jobs spawn in a dedicated process group and expose a `JobHandle`
  cancellation API; `Mode::Job` accepts Esc/Ctrl+C, terminates the group with
  SIGTERM then SIGKILL fallback, records the cancelled outcome and reloads the
  module. Expensive system data (process list, services, packages, network)
  is refreshed on module entry or explicit `r`; there is no continuous polling
  loop and no new daemon, timer, package or enabled unit.

## Reliability, encrypted backup and parity architecture (Cycle 11)

- **Device readiness convergence:** `storage_refresh_partition_table` in
  `storage-lib.sh` is the single bounded convergence loop (`partprobe` for an
  atomic partition-table re-read, `partx -a` to add missing partitions and
  targeted `partx -d --nr` only for extra kernel partition numbers after a
  successful table read, udev change
  events for missing nodes,
  `udevadm settle --timeout`, numeric on-disk/kernel partition-number compare,
  partition-size comparison within 2 MiB and `/dev` node checks) used by
  partition create/delete/resize/flag/type and by `partition verify`. It
  avoids `partx -u` because that deletes and re-adds every partition and can
  race with udev probing and drop one. `storage_wait_block` and the
  installer's `wait_for_partition` settle udev before accepting a node and
  bound every settle call; installer LVM steps use `run_step_retry 3` for
  transient device races. A deterministic loop-device stale-kernel-view
  regression removes the kernel partition view with `partx -d` and requires
  `partition verify` to converge three times per storage run.
- **Backup format and encryption:** config/network archives now include a root
  `astra-backup-manifest.txt` (format/kind/schema/hostname/machine-id/root UUID)
  and optional AES-256-CBC/PBKDF2 encryption via `openssl enc` with the
  passphrase supplied on stdin only (never argv) and verified by
  decrypt-and-compare before publication. Restore detects `Salted__`, decrypts
  in a private `/run` staging directory, validates the archive allowlist, checks
  manifest kind/schema/machine-id (refusing foreign systems unless
  `--allow-foreign`), then creates the pre-restore safety backup before atomic
  apply and rollback. Destination validation checks directory permissions,
  supported local filesystem type, read-only mount, free space with reserve and
  an atomic write probe. Unencrypted remains the default and markers distinguish
  `encrypted=yes|no`.
- **Recovery testing architecture:** `astra-boot-repair` now emits
  `ASTRA-BOOT-REPAIR: FAIL reason=...` and a post-cleanup `FAIL-CLEANUP` state
  line. The live ISO `boot-repair-negative` action drives one VM boot through
  wrong target/root, incomplete VG fixture, malformed crypttab repair, wrong
  key, damaged GRUB config, interrupted repair/retry and unrelated-disk
  preservation, followed by a host-side boot check of the repaired system.
  Installer failure injection (`install-failure.sh`) is architecture-neutral
  and runs on amd64 and arm64 UEFI; GRUB recovery-entry selection/boot runs on
  both architectures with an added missing-generator normal-boot check.
- **TUI cancellation and limits:** `JobHandle` cancellation probes the process
  group with `kill(-pgid, 0)` after the 2-second SIGTERM grace period and sends
  SIGKILL if any member (including grandchildren that outlive the direct child)
  remains. `process limit` verifies `/proc/<pid>/limits`, and
  `process cgroup-set` verifies MemoryMax and normalized CPUQuotaPerSecUSec
  after applying systemd properties. No daemon, timer or enabled unit was added;
  `openssl` is the only added package for optional encrypted backups.

## Architecture support policy

- **amd64**: native Debian architecture; BIOS and UEFI ISO boot; installments
  support BIOS (`i386-pc`) and UEFI (`x86_64-efi`). Storage operations and TUI
  destructive confirmations, the LVM/encrypted-root install/boot tests (`lvm`,
  `luks`, `luks-lvm`), installer failure injection/rollback across all four
  layouts, advanced boot repair per layout (including interrupted/repeated LVM
  repair stress and backups), RAID boot persistence/config-corruption/rebuild,
  process/service/network-profile/package/configuration CLI and TUI system
  management workflows with job cancellation, Secure Boot with an encrypted
  `luks-lvm` root, and the GRUB recovery-entry boot-selection QEMU tests are
  amd64-UEFI-verified (installed-system management tests run on both BIOS and
  UEFI in `install.sh`).
- **arm64**: separate target built by foreign bootstrap; UEFI-only boot with
  GRUB `arm64-efi`, generic arm64 kernel and Debian firmware packages. Not
  every ARM64 device is supported: device-tree/board-specific firmware and
  boot flows are outside the generic UEFI image. Verification is performed in
  QEMU with AAVMF/UEFI firmware; standard ext4 and `lvm`/`luks`/`luks-lvm`
  install+boot, destructive CLI storage and TUI workflows, process/service/
  network-profile/package/configuration CLI and TUI system management workflows
  with job cancellation, representative advanced boot repair (`luks-lvm`),
  RAID persistence/config-corruption/rebuild, and Secure Boot with an encrypted
  `luks-lvm` root (fresh Microsoft-keyed AAVMF NVRAM) are QEMU-verified on
  arm64 (subject to the exact job results recorded in
  [TESTING.md](TESTING.md)). Installer failure injection/matrix, GRUB
  recovery-entry boot selection, encrypted backup/restore on separate virtual
  media and the negative boot-repair scenario suite now run on arm64 as well as
  amd64; physical hardware and physical Wi-Fi remain unverified.

Compilation, ISO build, boot test, functional test and physical-hardware test
are distinct levels of evidence and are tracked separately in
[TESTING.md](TESTING.md), [HARDWARE.md](HARDWARE.md) and
[SECURE-BOOT.md](SECURE-BOOT.md).
