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
| Package configuration | `live-build/config/package-lists`, `live-build/packages/<arch>.list`, preseed | Explicit, minimal package set; no X11/Wayland; noninteractive build |
| Astra packages | `packages/astra-*` | Real `.deb` packages built by `scripts/build-packages.sh` |
| System utilities | `astra-base-files/rootfs/usr/bin` | `astra-ctl` (info/health/logs/report/repair/bench), `astra-selftest`, `astra-autotest`, `astra-persistence`, `astra-bench`, `astra-firstboot` |
| System defaults | `astra-base-files/rootfs` | `os-release`, issue/motd, HTTPS APT sources, systemd presets, journald/sysctl/GRUB defaults, sudoers policy |
| Control Center | `astra-tui/` (Rust) | Text UI, system data collection, background jobs with stdin support, shell hand-off |
| Installer | `packages/astra-installer` | Text UI and orchestration of parted/mkfs/rsync/chroot/grub with space validation, recovery logging and verification |
| Build infrastructure | `scripts/`, `.github/workflows/` | Reproducible ISO/package builds, CI, QEMU verification and benchmarks |
| Tests | `tests/` | Syntax, configuration, unit, installer helper, QEMU integration and benchmark suites |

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
   (`syslinux,grub-efi` on amd64, `grub-efi` on arm64), unsigned EFI GRUB
   (`--uefi-secure-boot disable`), zstd SquashFS, no recommends/indices, and
   the shared live kernel command line.
3. **`lb build`** — Debian Live bootstraps the chroot, installs packages,
   copies local packages, runs preseed and chroot hooks, builds the SquashFS
   root and the hybrid ISO, and runs the binary branding hook.
4. **Chroot hook (`9000-astra-finalize.hook.chroot`)** — installs the
   authoritative `/usr/lib/os-release` and `/etc/os-release` symlink, APT
   sources, locale/timezone/keyboard/hosts, GRUB defaults, service policy
   (disables periodic APT/man-db timers, NetworkManager-wait-online,
   ModemManager, e2scrub; enables the autotest unit), cleans package
   lists/caches and asserts that Astra binaries and packages are present.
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
CD-ROM and no default NIC.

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
  `systemctl`, `lsblk`, `ps`, `/etc/passwd` and `/etc/group`, `localectl`,
  `ip route`/`resolv.conf`, IPv4/CIDR validation and account/password
  validation; all covered by unit tests.
- `system.rs` — read-only collectors reading real files/`/proc`/`/sys` or
  invoking real tools. Dynamic overview refresh only reads `/proc`.
- `jobs.rs` — launches commands in a worker thread, streams stdout/stderr
  lines over an `mpsc` channel, optionally feeds stdin (used for `chpasswd`),
  and reports the exit status. Privileged jobs are prefixed with `sudo -n --`
  when not already root.
- `app.rs` — state machine: 9 modules, sub-views for package search, running
  processes and user accounts, modal input/confirm/message/help/job modes,
  validation, keybindings and action dispatch.
- `ui.rs` — rendering, responsive 80×24 minimum layout, scrollable tables,
  dialogs, loading/empty/error states, and `selftest_render()` which draws
  every module on a Ratatui `TestBackend`.
- `shell.rs` — suspends raw mode/alternate screen, starts `/bin/bash -l` in a
  new process group made the terminal's foreground group (`setpgid` +
  `tcsetpgrp`) so job control and signals work, and resumes the TUI when Bash
  exits. If the TUI runs as root after a `sudo` launch, Bash drops privileges
  to the invoking account with `initgroups`/`setgid`/`setuid`.
- `views.rs` — shared hardware text lines and maintenance/settings lists.

No simulated data or placeholder controls exist: unavailable commands are
shown as errors; background jobs show real streaming output and exit status.
System management covers packages (installed filter, repository search,
install/remove/update/upgrade, policy/metadata details), networking (device
and Wi-Fi status, connect/disconnect/scan/radio, interface/route/DNS
diagnostics, gateway ping, static IPv4), services and processes (systemd
start/stop/restart/enable/disable plus real `ps` listing and guarded
SIGTERM/SIGKILL), storage (mount/unmount/details with system-mount
protection), settings (hostname, timezone, NTP, keyboard, locale), users and
permissions (list, create, password, group membership, delete, id/stat
details), maintenance (update, upgrade, clean, autoremove, package repair,
log view, health check, diagnostic report, journal vacuum, fstrim, power).

### Integrated terminal decision

The Shell module hands the real controlling terminal to a real `/bin/bash -l`
instead of embedding a terminal emulator inside the TUI. On serial consoles
and SSH the controlling terminal is already a PTY, and on local consoles a
virtual terminal; the shell therefore receives correct PTY/terminal resizing
(`SIGWINCH`), signal handling, job control, line editing, colour and all
terminal control sequences without a second emulation layer. Embedding would
require an additional mature VT parser/emulator crate and duplicate input
encoding/resize handling inside the TUI while still being less faithful for
full-screen programs. The trade-off is that Bash occupies the screen until
`exit`/Ctrl+D returns to the Control Center rather than sharing a split pane;
this keeps the implementation small and reliable, and the user always has the
native Linux console plus getty shells on other virtual terminals.

## Installer design

`astra-installer` is a Bash orchestrator with whiptail dialogs and a separately
unit-tested helper library (`installer-lib.sh`). It never implements
filesystems, partitioning, bootloading or copying itself:

- Disk discovery and checks: `lsblk`, `blockdev`, `parted -m print`,
  `parted -m print free`, `blkid`, `findmnt`, `udevadm`, plus live-source,
  transport, mounted-partition and required-space (live root size + 512 MiB
  margin, minimum floors) checks.
- Wipe: `wipefs`, `parted mklabel/mkpart/set`, `mkfs.vfat`, `mkfs.ext4`.
- Free-space install: parse `parted` machine output for the largest free
  region, add one partition, reuse an existing GPT ESP on UEFI, and run
  `os-prober` to show detected operating systems before confirmation.
- Copy: `rsync -aHAXx` of the running overlay root with explicit excludes for
  runtime directories, live mounts, the ephemeral live user home, machine-id
  and the target ESP.
- Target configuration: live user/sudo/autologin cleanup, hostname/hosts,
  fresh machine-id, fstab UUID entries, `adduser` + `chpasswd` + `usermod`,
  locked root password (`passwd -l root`), bind-mounted `/dev /proc /run` and
  recursively bound `/sys` (so efivarfs is visible and `grub-install` can add
  an NVRAM boot entry), `update-initramfs`, `grub-install`, `update-grub`
  (with `os-prober`), a UEFI fallback loader at `/EFI/BOOT/BOOTX64.EFI`
  (amd64) or `BOOTAA64.EFI` (arm64) for whole-disk installs or when no
  existing fallback exists, and the `/etc/astra/first-boot` marker.
- Recovery: `EXIT`/`ERR`/`INT`/`TERM` traps unmount recursively (with lazy
  fallback), retain the installer log on the target when possible and print
  recovery guidance; failure never claims success.
- Verification: root UUID, fstab, account/shadow, locked root state, sudo and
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
boot image). Trigger actions: `selftest`, `install`, `install-free`,
`persistence-create`, `persistence-write`, `persistence-check`, `benchmark`;
each powers off after printing machine-readable markers. QEMU harnesses parse
the markers.

## System utilities, first boot and diagnostics

- `astra-firstboot` is a one-time setup wizard launched from the `tty1` login
  profile while `/etc/astra/first-boot` exists. It validates and applies
  hostname, timezone/NTP, locale and keyboard layout, displays network status
  and runs `astra-ctl health`. `--unattended` validates the same values and
  health without prompts and clears the marker; `--check` supports the narrow
  sudoers probe. Only `%astra-tui` members may run it as root through the
  explicit sudoers rule.
- `astra-persistence status|verify|create` inspects persistence-labelled
  devices/mounts, verifies the live `/ union` configuration and can format an
  unmounted device as ext4 label `persistence` with `persistence.conf`.
- `astra-ctl` provides `info`, `health`, `logs`, `report`, `repair`, `mode`,
  `version`, `selftest` and `bench`; `astra-bench` measures real memory, idle
  CPU, boot uptime, process/service counts, package/storage footprint and TUI
  startup/headless render time for reproducible performance records.

## Architecture support policy

- **amd64**: native Debian architecture; BIOS and UEFI ISO boot; instalments
  support BIOS (`i386-pc`) and UEFI (`x86_64-efi`).
- **arm64**: separate target built by foreign bootstrap; UEFI-only boot with
  GRUB `arm64-efi`, generic arm64 kernel and Debian firmware packages. Not
  every ARM64 device is supported: device-tree/board-specific firmware and
  boot flows are outside the generic UEFI image. Verification is performed in
  QEMU with AAVMF/UEFI firmware.

Compilation, ISO build, boot test and functional test are distinct levels of
evidence and are tracked separately in [TESTING.md](TESTING.md).
