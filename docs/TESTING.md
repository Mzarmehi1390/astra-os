# Astra OS Testing and Verification Status

Astra OS distinguishes evidence levels:

- **Compiled** — the component compiles (Rust tests/build).
- **Built** — packages/ISO were produced by the real build pipeline.
- **Boot-tested** — firmware/bootloader loaded the kernel and the live system
  reached userspace and completed the boot self-test in QEMU.
- **Functionally tested** — installation, persistence, TUI rendering,
  management commands and self-tests were executed and passed in a booted
  system.
- **Hardware-validated** — tested on physical hardware (not yet performed).

## Local / CI suites

| Suite | Command | What it validates |
|---|---|---|
| Rust unit tests | `cargo test --manifest-path astra-tui/Cargo.toml` | Parsers (CPU/memory, dpkg, apt search, nmcli, systemd services, lsblk, ps, passwd/group, locale, IPv4/CIDR, users/password validation), job streaming/stdin, TUI state/views, render of every module/dialog/sub-view on `TestBackend` |
| Syntax | `bash tests/check-syntax.sh` | `bash -n` for scripts/hooks/Astra tools, `sh -n` for the login profile snippet |
| Config validation | `bash tests/config-validate.sh` | Versions, required files/docs, package list policy (no X11/Wayland), boot cmdline, installer safeguards/space check/interrupt handling, persistence/benchmark/first-boot hooks, HTTPS/signature/sysctl hardening |
| Installer helpers | `bash tests/unit/test-installer.sh` | Username/hostname/password/fullname validation, partition path naming, `parted` free-region parsing, table type parsing, required-space computation |
| ShellCheck | `shellcheck -x …` (CI) | Shell errors in scripts, tests, hooks and Astra utilities |
| QEMU live boot | `tests/qemu/live-boot.sh` (CI) | amd64/arm64 ISOs boot through real firmware/bootloader; `astra-selftest` passes in the booted system |
| QEMU persistence | `tests/qemu/persistence.sh` (CI) | Live system creates a persistence volume with `astra-persistence create`, writes a marker, powers off, boots again, verifies configuration with `astra-persistence verify` and reads the same marker |
| QEMU install | `tests/qemu/install.sh` (CI) | Unattended whole-disk and free-space installations (BIOS/UEFI), then installed boot, login, selftest, first-boot validation, benchmark, TUI and real Bash hand-off |
| QEMU benchmark | `tests/qemu/benchmark.sh` (CI) | Boots a trigger ISO, runs `astra-bench` in the guest and requires all real metric markers |

## CI pipeline (`.github/workflows/ci.yml`)

1. `unit` — Rust tests, shell syntax, config validation, installer helper tests,
   ShellCheck. Blocks ISO builds.
2. `build-amd64` / `build-arm64` — separate jobs that build native packages and
   the full ISO inside a privileged Debian Trixie container
   (`scripts/ci-docker-build.sh`) and upload ISO, checksum and build-info
   artifacts.
3. `qemu-boot-amd64` — BIOS and UEFI live boot/selftest, persistence
   create/write/verify round-trip, and a live benchmark run.
4. `qemu-install-amd64` — whole-disk and free-space installs on BIOS and UEFI,
   then installed boot, login, selftest, first-boot unattended validation,
   installed benchmark, TUI navigation and Bash shell hand-off.
5. `qemu-arm64` — UEFI live boot/selftest, persistence create/write/verify,
   whole-disk UEFI install, free-space UEFI install, installed boot/TUI/shell
   checks and a live arm64 benchmark run.
6. `release` — on `v*` tags, publishes ISOs, checksums and build-info after
   all validation jobs pass (defined; not yet exercised because no tag has
   been pushed).

## Current status

_Status is updated after each verified CI run; nothing is marked passed before
evidence exists. The results below are from the verified CI run for commit
`870239d` (CI run 46); the code is unchanged in the following documentation
commit._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / ShellCheck | Passed (CI, 42 s) | n/a (shared Rust + scripts) |
| Astra `.deb` packages built | Passed (CI ISO pipeline) | Passed (CI ISO pipeline) |
| ISO built | Passed — `astra-os-0.1.0-amd64.iso` | Passed — `astra-os-0.1.0-arm64.iso` |
| Boot-tested in QEMU (BIOS) | Passed — SeaBIOS + isolinux, 47/47 selftest checks | n/a (UEFI only) |
| Boot-tested in QEMU (UEFI) | Passed — OVMF + text-mode GRUB, 47/47 | Passed — AAVMF + text-mode GRUB, 47/47 |
| Persistence create + verify across power cycle | Passed — `astra-persistence` created volume, verify passed, marker survived | Passed — same flow under UEFI |
| Whole-disk install + installed boot | BIOS and UEFI: Passed (install, boot, login, selftest 47/47, first-boot validation, benchmark, TUI, Bash shell) | UEFI: Passed (same checks) |
| Free-space dual-boot install | BIOS (1 existing partition) and UEFI (2 existing): Passed — partitions preserved, one new root, installed boot + checks passed | UEFI (2 existing partitions): Passed — preserved, one new root, installed boot + checks passed |
| First-boot setup | Marker created by installer; unattended validation passed and marker cleared on all installed modes; interactive whiptail wizard shares validators/health but is not driven over serial in CI | Same |
| TUI interactive session | Passed — serial TUI navigation, Shell hand-off to real Bash, background job via `%1`, return to TUI | Passed — same serial checks |
| New TUI views/actions | Unit/render tests pass for users/groups, processes, package search/policy, storage details/mount logic, network diagnostics/IPv4 validation, locale, scrollable help; all data collectors use real tools | n/a (shared binaries; arch-specific collectors tested on arm64 in QEMU) |
| Benchmark measurements | Passed — live BIOS and installed BIOS/UEFI; see [PERFORMANCE.md](PERFORMANCE.md) | Passed — live UEFI and installed UEFI; see [PERFORMANCE.md](PERFORMANCE.md) |
| Security defaults | Root password locked and verified by installer; sudoers validated; HTTPS sources and sysctl hardening in built images; see [SECURITY.md](SECURITY.md) | Same |
| Physical hardware | Not tested | Not tested |

### Evidence highlights from the verified CI run

- Live selftest: `ASTRA-SELFTEST: PASS (47 checks)` on amd64 BIOS (~62 s),
  amd64 UEFI (~63 s) and arm64 UEFI (~42.6 s) under TCG.
- Persistence (amd64 BIOS and arm64 UEFI): `persistence-create` formatted the
  blank disk inside the live system; `persistence-write` stored a random
  token; after a full QEMU power cycle `persistence-check` reported
  `ASTRA-PERSISTENCE: VERIFY PASS` and
  `ASTRA-PERSISTENCE-TEST: PASS token=…` with the identical token.
- Installation (amd64 BIOS/UEFI wipe + free, arm64 UEFI wipe + free):
  `ASTRA-INSTALL-TEST: PASS mode=wipe|free disk=/dev/vda`; free-space checks
  reported all existing partitions preserved and exactly one new root
  partition created. Installed systems booted, logged in as the created
  administrator, passed `astra-selftest` (47/47), validated first boot with
  `sudo -n /usr/bin/astra-firstboot --unattended`,
  `ASTRA-FIRSTBOOT: PASS` removed the marker, ran `astra-bench` to
  `ASTRA-BENCH: DONE`, launched `astra-tui`, handed the console to interactive
  Bash with a background job and `kill %1`, returned to the TUI and powered
  off.
- Installer verification checked root UUID/fstab, locked root state, admin
  group membership, nonempty kernel/initramfs, GRUB UUID/kernel references,
  EFI files and fallback loader, first-boot marker, sudoers and Astra
  userland before reporting success.
- Live benchmarks completed on amd64 BIOS and arm64 UEFI with all required
  metrics present; installed benchmarks were collected for every installed
  test system. Results are recorded in [PERFORMANCE.md](PERFORMANCE.md).

## Known constraints

- QEMU tests run under TCG emulation unless KVM is available; they validate
  the OS, not real hardware drivers. Measurements are TCG upper bounds.
- The generic arm64 image targets UEFI systems (QEMU `virt` + AAVMF/EDK2 as
  the reference); board-specific firmware/device trees are not claimed.
- Secure Boot signing is not configured; tested firmware boots with Secure
  Boot disabled.
- Free-space dual-boot tests preserve an existing partition layout and add one
  root partition; they do not install and boot a second real operating system
  or verify `os-prober` menu entries for one.
- On the live medium the installer's target `update-initramfs` reports that it
  is disabled under live-tools; the live initramfs is copied to the target.
  Installed systems booted successfully in every tested QEMU installation.
- The interactive whiptail first-boot wizard is syntax-checked and shares the
  validated configuration/health functions with the unattended path, but the
  unattended path is the one exercised end-to-end in QEMU.
- `astra-ctl report`, `astra-ctl logs` and `astra-ctl repair` are covered by
  syntax/ShellCheck and share tested internal commands, but only
  `astra-ctl health` is executed in the QEMU flows so far; full end-to-end
  checks of report/log/repair are planned next.
- The release publishing job is defined but has not yet run (no `v*` tag has
  been pushed). Physical hardware validation has not been performed.
- Measured service inventory still shows `systemd-networkd` running alongside
  NetworkManager (~11 MiB RSS); disabling it is the next recorded optimization.
