# Astra OS Testing and Verification Status

Astra OS distinguishes evidence levels:

- **Compiled** — the component compiles (Rust tests/build).
- **Built** — packages/ISO were produced by the real build pipeline.
- **Boot-tested** — firmware/bootloader loaded the kernel and the live system
  reached userspace and completed the boot self-test in QEMU.
- **Functionally tested** — installation, persistence, TUI rendering and
  self-tests were executed and passed in a booted system.
- **Hardware-validated** — tested on physical hardware (not yet performed).

## Local / CI suites

| Suite | Command | What it validates |
|---|---|---|
| Rust unit tests | `cargo test --manifest-path astra-tui/Cargo.toml` | Parsers, validation, job streaming, TUI state, render of every module/dialog on `TestBackend` |
| Syntax | `bash tests/check-syntax.sh` | `bash -n` for scripts/hooks, `sh -n` for the login profile snippet |
| Config validation | `bash tests/config-validate.sh` | Versions, required files/docs, package list policy (no X11/Wayland), boot cmdline, installer safeguards |
| Installer helpers | `bash tests/unit/test-installer.sh` | Username/hostname/password/fullname validation, partition path naming, `parted` free-region parsing, table type parsing |
| ShellCheck | `shellcheck -x …` (CI) | Shell errors in scripts and hooks |
| QEMU live boot | `tests/qemu/live-boot.sh` (CI) | amd64/arm64 ISOs boot through real firmware/bootloader; `astra-selftest` passes in the booted system; persistence write/read across reboot (amd64) |
| QEMU install | `tests/qemu/install.sh` (CI) | Unattended whole-disk and free-space installation from the live ISO, then boot of the installed disk; submitted credentials work, `astra-selftest` passes, TUI launches and the real Bash shell hand-off works |

## CI pipeline (`.github/workflows/ci.yml`)

1. `unit` — Rust tests, shell syntax, config validation, installer helper tests,
   ShellCheck. Blocks ISO builds.
2. `build-amd64` / `build-arm64` — separate jobs that build native packages and
   the full ISO inside a privileged Debian Trixie container
   (`scripts/ci-docker-build.sh`) and upload ISO, checksum and build-info
   artifacts.
3. `qemu-boot-amd64` — downloads the amd64 ISO artifact and runs QEMU live
   boot + in-guest selftest under BIOS and UEFI, then a persistence
   write/reboot/read round-trip.
4. `qemu-install-amd64` — whole-disk and free-space dual-boot installs (BIOS
   and UEFI), then boots the installed disk and verifies login, selftest, TUI
   navigation and the real Bash shell hand-off.
5. `qemu-arm64` — UEFI live boot + in-guest selftest and whole-disk UEFI
   install, installed boot and TUI/shell checks under arm64 emulation.
6. `release` — on `v*` tags, publishes ISOs, checksums and build-info after
   all validation jobs pass (defined; not yet exercised because no tag has
   been pushed).

## Current status

_Status is updated after each verified CI run; nothing is marked passed before
evidence exists. The results below are from the verified CI run for commit
`f5aa1fa` (run 41)._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / ShellCheck | Passed (CI) | n/a (shared Rust + scripts) |
| Astra `.deb` packages built | Passed (CI ISO pipeline) | Passed (CI ISO pipeline) |
| ISO built | Passed — `astra-os-0.1.0-amd64.iso` | Passed — `astra-os-0.1.0-arm64.iso` |
| Boot-tested in QEMU (BIOS) | Passed — SeaBIOS + isolinux, 43/43 selftest checks | n/a (UEFI only) |
| Boot-tested in QEMU (UEFI) | Passed — OVMF + text-mode GRUB, 43/43 selftest checks | Passed — AAVMF + text-mode GRUB, 43/43 selftest checks |
| Live selftest (booted OS) | Passed — 43 checks under BIOS and UEFI | Passed — 43 checks under UEFI |
| Persistence across reboot | Passed — marker written, full power cycle, marker read back | Not covered by QEMU harness |
| Whole-disk install + installed boot | BIOS and UEFI: Passed (install, boot, login, selftest, TUI, Bash shell) | UEFI: Passed (install, boot, login, selftest, TUI, Bash shell) |
| Free-space dual-boot install | BIOS (1 existing partition) and UEFI (2 existing partitions): Passed — partitions preserved, one new root created, install and installed boot passed | Not covered by QEMU harness |
| TUI interactive session | Passed — launched over serial, module switching, Shell module handed real console to Bash, background job via `%1` job spec, returned to TUI | Passed — same serial TUI/shell/job-control checks on the installed system |
| Physical hardware | Not tested | Not tested |

### Evidence highlights from the verified CI run

- amd64 live system: `ASTRA-SELFTEST: PASS (43 checks)` via BIOS
  (SeaBIOS) and via UEFI (OVMF), each reaching poweroff cleanly.
- amd64 persistence: `ASTRA-PERSISTENCE-TEST: PASS` with the same marker
  token before and after a full QEMU power cycle using a
  `persistence`-labelled ext4 volume with `persistence.conf` (`/ union`).
- amd64 installs: `ASTRA-INSTALL-TEST: PASS mode=wipe disk=/dev/vda` and
  `mode=free disk=/dev/vda` for both BIOS and UEFI. Free-space checks verified
  all existing partitions were byte-identical after installation and exactly
  one new root partition was created (`1 existing` on BIOS, `2 existing` on
  UEFI). Installed systems booted to a login prompt, accepted the created
  account, passed `astra-selftest` (43/43), launched `astra-tui`, handed the
  console to interactive Bash from the Shell module, ran a background job and
  `kill %1`, returned to the TUI, and powered off via `sudo poweroff`.
- arm64 live system: booted via UEFI (AAVMF non-Secure-Boot firmware) and
  reported `ASTRA-SELFTEST: PASS (43 checks)` on the arm64 kernel.
- arm64 install: whole-disk UEFI unattended install reported
  `ASTRA-INSTALL-TEST: PASS mode=wipe disk=/dev/vda`; the installed disk then
  booted via UEFI to the login prompt, passed `astra-selftest` and completed
  the TUI/Bash job-control checks (`installed-login: PASS`).
- arm64 QEMU details: `-cpu max` hung AAVMF during CPU initialisation under
  TCG, so tests use `-cpu cortex-a57`; the default live-build GRUB config
  failed on arm64 UEFI due to missing optional video/font modules, so Astra
  ships a minimal text-mode GRUB `config.cfg` (also used on amd64 UEFI, where
  it was revalidated).
- UEFI installs use a recursive `/sys` bind so `efivarfs` is visible in the
  target chroot for NVRAM entry creation, and install a removable-name
  fallback loader (`BOOTX64.EFI` / `BOOTAA64.EFI`) on whole-disk installs or
  when no other OS fallback exists.

## Known constraints

- QEMU tests run under emulation (TCG) unless KVM is available on the runner;
  they validate the OS, not real hardware drivers.
- The generic arm64 image targets UEFI systems (QEMU `virt` + AAVMF/EDK2 as
  the reference); board-specific firmware/device trees are not claimed.
  Persistence and free-space installs are not separately executed in the arm64
  QEMU harness.
- Secure Boot signing is not configured; tested firmware boots with Secure
  Boot disabled. On amd64, UEFI installation was tested with Secure Boot off.
- Free-space dual-boot tests preserve an existing partition layout and add one
  root partition; they do not install and boot a second real operating system
  or verify `os-prober` menu entries for one.
- On the live medium the installer's target `update-initramfs` reports that it
  is disabled under live-tools; the live initramfs is copied to the target.
  Installed systems booted successfully in every tested QEMU installation
  (amd64 BIOS/UEFI whole-disk + free-space, arm64 UEFI whole-disk).
- The release publishing job is defined but has not yet run (no `v*` tag has
  been pushed). Physical hardware validation has not been performed.
