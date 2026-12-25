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
| QEMU live boot | `tests/qemu/live-boot.sh` (CI) | amd64/arm64 ISOs boot through real firmware/bootloader; `astra-selftest` passes in the booted system; persistence write/read across reboot |
| QEMU install | `tests/qemu/install.sh` (CI) | Unattended whole-disk installation from the live ISO, then boot of the installed disk; submitted credentials work and `astra-selftest` passes |

## CI pipeline (`.github/workflows/ci.yml`)

1. `unit` — Rust tests, shell syntax, config validation, installer helper tests,
   ShellCheck. Blocks ISO builds.
2. `build` matrix (`amd64`, `arm64`) — builds native packages and the full ISO
   inside a privileged Debian Trixie container (`scripts/ci-docker-build.sh`),
   uploads ISO, checksum and build-info artifacts.
3. `qemu-boot-amd64` — downloads the amd64 ISO artifact and runs QEMU live
   boot + in-guest selftest under BIOS and UEFI, then a persistence
   write/reboot/read round-trip.
4. `qemu-install-amd64` — whole-disk and free-space dual-boot installs (BIOS
   and UEFI), then boots the installed disk and verifies login, selftest, TUI
   navigation and the real Bash shell hand-off.
5. `qemu-arm64` — UEFI live boot + in-guest selftest and whole-disk install,
   installed boot and TUI/shell checks under arm64 emulation.
6. `release` — on `v*` tags, publishes ISOs, checksums and build-info after
   all validation jobs pass.

## Current status

_Status is updated after each verified CI run; nothing is marked passed before
evidence exists._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / ShellCheck | Passed (CI) | n/a (shared Rust + scripts) |
| Astra `.deb` packages built | Passed (CI ISO pipeline) | Passed (CI ISO pipeline) |
| ISO built | Passed — `astra-os-0.1.0-amd64.iso` (~883 MB) | Passed — `astra-os-0.1.0-arm64.iso` |
| Boot-tested in QEMU (BIOS) | Passed — SeaBIOS + isolinux, 43/43 selftest checks | n/a (UEFI only) |
| Boot-tested in QEMU (UEFI) | Passed — OVMF + GRUB, 43/43 selftest checks | Pending validation (ISO built) |
| Live selftest (booted OS) | Passed — 43 checks under BIOS and UEFI | Pending |
| Persistence across reboot | Passed — marker written, full power cycle, marker read back | Pending |
| Whole-disk install + installed boot | BIOS: Passed (install, boot, login, selftest, TUI, Bash shell). UEFI: install passed; installed-disk boot fix (efivarfs bind + fallback loader) under re-test | Pending |
| Free-space dual-boot install | Harness included; awaiting green run | Not covered by QEMU harness |
| TUI interactive session | Passed — launched over serial, module switching, Shell module handed real console to Bash, background job via `%1` job spec, returned to TUI | Pending |
| Physical hardware | Not tested | Not tested |

### Evidence highlights from QEMU runs (amd64)

- `ASTRA-SELFTEST: PASS (43 checks)` from the live system booted via BIOS
  (SeaBIOS) and via UEFI (OVMF), each reaching poweroff cleanly (~53–55 s
  under TCG).
- `ASTRA-PERSISTENCE-TEST: PASS` with the same marker token before and after
  a full QEMU power cycle using a `persistence`-labelled volume with
  `persistence.conf` (`/ union`).
- Installed (BIOS) system: login prompt `astra-test login:` accepted the
  account created by the installer; `astra-selftest` reported 43/43 checks;
  `astra-tui` launched on the serial console, opened the Shell module, Bash
  ran a background job (`sleep 20 &`, `jobs`, `kill %1`) and returned to the
  Control Center; `sudo poweroff` shut the VM down.
- UEFI installation: the installer wrote the EFI System Partition and GRUB
  files; the first installed-disk boot exposed a missing NVRAM/fallback boot
  path, fixed by making `efivarfs` visible in the target chroot (`--rbind
  /sys`) and installing the removable-name fallback loader.

## Known constraints

- QEMU tests run under emulation (TCG) unless KVM is available on the runner;
  they validate the OS, not real hardware drivers.
- The generic arm64 image targets UEFI systems (QEMU `virt` + AAVMF/EDK2 as
  the reference); board-specific firmware/device trees are not claimed.
- Secure Boot signing is not configured; tested firmware boots with Secure
  Boot disabled.
- Dual-boot installs in unallocated space preserve existing partitions and
  add GRUB menu entries via `os-prober`; no automated QEMU test with a second
  real OS is included unless listed above.
