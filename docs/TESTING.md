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
| Rust unit tests | `cargo test --manifest-path astra-tui/Cargo.toml` | Parsers (CPU/memory, dpkg, apt search, nmcli, systemd services, lsblk, ps, passwd/group, locale, IPv4/CIDR, users/password validation), job streaming/stdin, TUI state/views, render of every module/dialog/sub-view at 60×15/64×20/80×24/100×32/120×40, real PTY Bash spawn/input/output/resize/job-control integration, foreground-job close/reap and embedded terminal startup/round-trip benchmark |
| Syntax | `bash tests/check-syntax.sh` | `bash -n` for scripts/hooks/Astra tools, `sh -n` for the login profile snippet |
| Config validation | `bash tests/config-validate.sh` | Versions, required files/docs, package list policy (no X11/Wayland), boot cmdline, installer safeguards/space/LVM/Secure Boot chain checks, persistence/benchmark/first-boot/portable/network/boot-repair hooks, benchmark metric markers, HTTPS/signature/sysctl hardening, hardware/Secure Boot/release docs |
| Security audit | `bash tests/security-audit.sh` | Command-specific NOPASSWD sudoers, root lock, HTTPS/APT signature enforcement, hardening sysctls, no SSH/graphical stack, networkd disabled, diagnostic umask/mktemp, PTY privilege drop/SUDO scrub, no world-writable rootfs files, release artifact globs |
| Installer helpers | `bash tests/unit/test-installer.sh` | Username/hostname/password/fullname validation, partition path naming, `parted` free-region parsing, table type parsing, required-space computation |
| ShellCheck | `shellcheck -x …` (CI) | Shell errors in scripts, tests, hooks and Astra utilities |
| QEMU live boot | `tests/qemu/live-boot.sh` (CI) | amd64/arm64 ISOs boot through real firmware/bootloader; `astra-selftest` passes in the booted system |
| QEMU persistence | `tests/qemu/persistence.sh` (CI) | Live system creates a persistence volume with `astra-persistence create`, writes a marker, powers off, boots again, verifies configuration with `astra-persistence verify` and reads the same marker |
| QEMU network | `tests/qemu/network.sh` (CI) + installed checks | No active `systemd-networkd`, loopback up, DHCP address/gateway/DNS/default route, static IPv4 via `nmcli`, DHCP restore, NetworkManager restart recovery on an emulated `e1000` NIC (amd64 live); installed amd64 systems also verify DHCP/DNS/route and inactive networkd |
| QEMU install | `tests/qemu/install.sh` (CI) | Unattended whole-disk and free-space installations (BIOS/UEFI), then installed boot, login, selftest, unattended and serial-driven interactive whiptail first-boot, end-to-end `astra-ctl` (health/logs/report/repair/hwinfo), `astra-persistence`/`astra-bench`/`astra-firstboot` tool and error/permission/invalid-input checks, benchmark, embedded PTY terminal (commands, job control, PTY size, exit, F10 cleanup) and full-screen Bash hand-off |
| QEMU portable USB | `tests/qemu/portable.sh` (CI, amd64+arm64; `SECUREBOOT=1` amd64) | USB mass-storage install from live ISO with unrelated internal disk attached; boot with fresh NVRAM forcing removable fallback loader; stage and verify a local package, user, group, config file and token across reboot; simulate a second internal-disk layout; verify host disks' SHA-256 hashes unchanged; Secure Boot variant enforces `SecureBoot=1` with fresh Microsoft-keyed NVRAM |
| QEMU dual-boot (existing Debian) | `tests/qemu/dualboot.sh` (CI, amd64 UEFI) | Real existing Debian OS disk fixture built by `scripts/build-dualboot-os.sh`; free-space Astra install must leave existing partitions and every existing ESP file byte-identical and preserve the fallback loader; installed Astra's GRUB must contain the detected Debian entry and pass full validation; existing Debian OS must still boot via its preserved fallback loader with fresh NVRAM |
| QEMU Windows-like dual-boot | `tests/qemu/windows-dualboot.sh` (CI, amd64 UEFI) | Windows-like GPT fixture (`scripts/build-windows-fixture.sh`: ESP with `EFI/Microsoft/Boot` placeholder files, MSR, simulated Windows volume, BitLocker-style raw partition); free-space install preserves all partition entries, all pre-existing ESP files, fallback loader and raw Windows/MSR/BitLocker partition bytes; installed Astra passes full validation. Placeholder EFI files; does not boot real Windows or decrypt BitLocker |
| QEMU LVM storage | `tests/qemu/lvm.sh` (CI, amd64 UEFI) | Fixture with ESP + existing LVM PV/VG/LV (`scripts/build-lvm-fixture.sh`); installer logs LVM detection, preserves PV partition bytes, creates a separate plain ext4 root partition, installed Astra passes full validation; LVM activation/mounting and LUKS/RAID are preservation-only |
| QEMU Secure Boot | `tests/qemu/secureboot.sh` + `SECUREBOOT=1 portable.sh` (CI, amd64 UEFI) | Signed shim/GRUB chain verification in installer log; full installed validation under OVMF Secure Boot with fresh Microsoft-keyed NVRAM (efivar `SecureBoot=1`, removable signed fallback); signed Debian kernel package reinstall + GRUB update and subsequent Secure Boot boot; negative test with corrupted fallback loader; portable USB under Secure Boot. Live ISO remains unsigned; arm64 Secure Boot not yet implemented |
| QEMU bootloader recovery | `tests/qemu/recovery.sh` (CI, amd64 UEFI) | Deliberately breaks installed boot in 5 scenarios (missing grub.cfg, invalid root UUID, broken initramfs reference, missing EFI loaders, incomplete bootloader install); live `astra-boot-repair` restores bootloaders/GRUB config; repaired disk boots to login under fresh UEFI NVRAM and powers off cleanly |
| Release integrity | `scripts/verify-release-artifacts.sh` (CI `release-integrity`) | Verifies both ISO artifacts, matching SHA-256 files, buildinfo fields (version/commit/arch/size/sha/UTC), and rejects unexpected/temp release artifacts before a tag-triggered release |
| QEMU benchmark | `tests/qemu/benchmark.sh` (CI) | Boots a trigger ISO, runs `astra-bench` in the guest and requires all real metric markers including standardized idle samples, active memory, boot time, and embedded terminal startup/round-trip |

## CI pipeline (`.github/workflows/ci.yml`)

1. `unit` — Rust tests, shell syntax, config validation, installer helper tests,
   ShellCheck. Blocks ISO builds.
2. `build-amd64` / `build-arm64` — separate jobs that build native packages and
   the full ISO inside a privileged Debian Trixie container
   (`scripts/ci-docker-build.sh`) and upload ISO, checksum and build-info
   artifacts.
3. `qemu-boot-amd64` — BIOS and UEFI live boot/selftest, persistence
   create/write/verify round-trip, live benchmark and live NetworkManager
   verification on an explicit `e1000` NIC.
4. `qemu-install-amd64` — whole-disk and free-space installs on BIOS and UEFI,
   then installed boot, login, selftest, unattended and interactive first-boot
   validation, end-to-end tools, installed benchmark and network checks,
   embedded terminal and Bash shell hand-off.
5. `portable-amd64` / `portable-arm64` — portable USB installation, fallback
   boot with fresh NVRAM on two host-disk layouts, staged package/user/config
   persistence and host-disk SHA-256 integrity.
6. `dualboot-amd64` — builds a real existing Debian OS disk image in a
   privileged container, verifies free-space Astra install preserves existing
   partitions/EFI files and fallback loader, validates installed Astra and its
   GRUB detection of the other OS, then boots the existing OS from its
   preserved fallback loader (its boot-proof service writes
   `OTHER-OS-BOOT: PASS marker=other-os-marker`).
7. `secureboot-amd64` — Secure Boot signed chain install verification, full
   installed validation under OVMF Secure Boot with fresh Microsoft-keyed
   NVRAM (`SecureBoot=1`), signed kernel package reinstall + post-update boot,
   corrupted-fallback negative test, and portable USB fallback boot under
   Secure Boot.
8. `windows-dualboot-amd64` — builds a Windows-like GPT fixture in a
   privileged container and verifies ESP/Microsoft EFI file, partition entry,
   fallback loader and Windows/MSR/BitLocker-style raw partition preservation,
   plus installed Astra validation.
9. `lvm-amd64` — builds an LVM PV/VG/LV fixture and verifies installer
   detection/logging, PV raw byte preservation, separate plain ext4 root and
   installed Astra validation.
10. `recovery-amd64` — deliberately breaks installed boot in five ways and
    verifies live `astra-boot-repair` repairs each one and the disk boots to a
    login prompt under fresh NVRAM.
11. `qemu-arm64` — UEFI live boot/selftest, persistence create/write/verify,
    whole-disk UEFI install, free-space UEFI install, installed boot/TUI/
    terminal/shell checks, a live arm64 benchmark run.
12. `release-integrity` — downloads both architecture artifacts and runs
    `scripts/verify-release-artifacts.sh` (checksums, buildinfo fields,
    commit/version, unexpected artifacts).
13. `release` — on `v*` tags, publishes ISOs, checksums and build-info after
    all validation jobs including `release-integrity` pass (defined; not yet
    exercised because no tag has been pushed).

## Current status

_Status is updated after each verified CI run; nothing is marked passed before
evidence exists. Cycle 3 results are from the CI run for commit `5db2956`
(product code; the following change only fixed the Secure Boot negative-test
write permission and test tooling), with the final validation run recorded in
the repository's CI history._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / security audit / ShellCheck | Passed — 46 Rust tests (incl. foreground-job PTY close/reap), syntax, config validation, security audit, 44 installer helper tests, ShellCheck | n/a (shared Rust + scripts) |
| Astra `.deb` packages built + ISO built | Passed — signed Secure Boot packages included (`shim-signed`, `grub-efi-amd64-signed`) | Passed — unsigned arm64 chain (unchanged) |
| Boot-tested in QEMU (BIOS) | Passed — SeaBIOS, `ASTRA-SELFTEST: PASS (47 checks)` (~43 s) | n/a (UEFI only) |
| Boot-tested in QEMU (UEFI) | Passed — OVMF, 47/47 (~42 s) | Passed — AAVMF non-Secure-Boot, 47/47 (~56 s) |
| Persistence create + verify across power cycle | Passed — `astra-persistence create`, marker written, full power cycle, `VERIFY PASS` + identical token | Passed — same flow under UEFI |
| NetworkManager + networkd removal | Passed — live and installed amd64 on explicit QEMU `e1000`: networkd service/socket/process absent, loopback up, DHCP 10.0.2.15/24 + gateway 10.0.2.2 + DNS 10.0.2.3 + route, static IPv4 10.0.2.50/24, DHCP restore, NetworkManager restart recovery | Not exercised in QEMU (`-nic none`) |
| Whole-disk install + installed boot | BIOS and UEFI: Passed — install, boot, login, selftest 47/47, unattended + serial-driven interactive first-boot (hostname validation/change to astra-box, timezone, locale, keymap, network, health, completion), full tool suite, benchmark, embedded PTY terminal, Bash hand-off | UEFI: Passed — same full installed validation |
| Free-space dual-boot install | BIOS (1 existing partition) and UEFI (2 existing): Passed — partitions preserved, one new root, installed boot + full validation | UEFI (2 existing partitions): Passed — preserved, one new root, installed boot + full validation |
| Real existing-OS dual-boot | amd64 UEFI with a real Debian Trixie OS disk image: existing partitions and every existing ESP file byte-identical, existing fallback loader preserved, Astra loader installed alongside, GRUB menu lists `Debian GNU/Linux`, installed Astra passes full validation and boots, existing Debian OS still boots via its preserved fallback loader with fresh NVRAM, ESP unchanged across both boots | Not covered (amd64 UEFI only) |
| Portable USB installation | Passed — USB mass-storage install from live ISO with internal host disk attached (host SHA-256 unchanged), installed USB boots with fresh UEFI NVRAM through removable fallback loader, staged package/user/group/config/token persist across reboot, second internal-disk layout attached, host disks SHA-256 unchanged everywhere | Test uses the same flow on AAVMF with USB mass storage; boot retry added for TCG firmware enumeration flake; verified in final validation run |
| End-to-end tools and error paths | Passed on all installed amd64/arm64 systems: `astra-ctl health/report/logs/repair`, unwritable report path, missing journalctl PATH, non-root repair/persistence permission failures, invalid commands/options exit 2, `astra-persistence` installed status/verify failure, simulated interrupted package configuration (half-configured) repaired by `astra-ctl repair` to `ASTRA-REPAIR: PASS`, follow-up health `Summary: 0 failure` | Passed — same suite on arm64 installed systems |
| TUI interactive session | Passed — 64×20/80×24/100×32/120×40 render tests; serial TUI navigation, embedded PTY terminal (command output, job control `[1]`/`jobs`/`kill %1`, `stty size` matches pane, exit returns, F10 closes with background job cleanup), full-screen Bash hand-off (`h`) returns, quit | Passed — same serial TUI/terminal/shell checks on installed arm64 systems |
| Embedded terminal | Passed — real `/bin/bash -l` on PTY (`portable-pty`), `vt100` parsing, 16-colour mapping, resize, signals/job control, graceful/SIGHUP/kill/wait close, unit + booted-system tests, startup/round-trip benchmark metrics | Passed — same binary/tests on arm64 |
| Benchmark measurements | Passed — live BIOS, installed BIOS/UEFI wipe/free, portable USB; standardized 5-sample idle median/min/max, active memory, boot time and terminal metrics; see [PERFORMANCE.md](PERFORMANCE.md) | Passed — live UEFI and installed UEFI wipe/free; see [PERFORMANCE.md](PERFORMANCE.md) |
| Secure Boot (Cycle 3) | amd64 UEFI: installer signed chain verified; installed system booted under OVMF Secure Boot with fresh Microsoft-keyed NVRAM (efivar `SecureBoot=1`, removable signed fallback), passed full validation, reinstalled signed Debian kernel package + GRUB and booted again under Secure Boot; corrupted-fallback negative test and portable USB Secure Boot step in final validation run. Live ISO remains unsigned | Not implemented/verified (unsigned chain; limitation documented in [SECURE-BOOT.md](SECURE-BOOT.md)) |
| Windows-like dual-boot | amd64 UEFI fixture: all 4 partition entries preserved, every pre-existing `EFI/Microsoft/Boot` file and fallback loader byte-identical, Windows/MSR/BitLocker-style raw partition bytes unchanged; signed Astra chain added; installed Astra passed full validation. Placeholder EFI files; no real Windows boot/BitLocker decryption claimed | Not covered |
| LVM storage compatibility | amd64 UEFI fixture with existing PV/VG/LV: installer logged LVM PV detection, PV partition entry and raw bytes preserved, separate plain ext4 root created, installed Astra passed full validation. LVM activation/mounting not implemented | Not covered |
| Bootloader recovery | amd64 UEFI: all 5 deliberate failure scenarios (missing grub.cfg, invalid root UUID, broken initramfs reference, missing EFI loaders, incomplete bootloader install) repaired by live `astra-boot-repair`; each repaired disk booted to login under fresh UEFI NVRAM and powered off | Not covered |
| Release artifact integrity | Both amd64/arm64 ISOs, SHA-256 files and buildinfo validated against VERSION and source commit; no unexpected/test artifacts; CI `release-integrity` job passed | Same shared job |
| Security defaults + audit | Root password locked/verified; sudoers validated; HTTPS/signature enforcement; hardening sysctls; `security-audit.sh` passed; no duplicate networkd; see [SECURITY.md](SECURITY.md) and [SECURE-BOOT.md](SECURE-BOOT.md) | Same |
| Physical hardware | Not tested — kit prepared in [HARDWARE-TESTING.md](HARDWARE-TESTING.md) and `astra-ctl hwinfo` | Not tested |

### Evidence highlights from Cycle 3

- Secure Boot amd64: installer log reported `Secure Boot chain verified`;
  installed system under OVMF Secure Boot with fresh Microsoft-keyed NVRAM
  reported `SecureBoot=1` via efivar, completed full validation, reinstalled
  the Debian signed kernel package (`apt-get update` + `--reinstall
  linux-image-amd64 linux-image-$(uname -r)`), regenerated GRUB and booted
  again under Secure Boot. Live ISO remains unsigned (documented limitation).
- Windows-like fixture: `ASTRA-INSTALL-TEST: PASS mode=free disk=/dev/vda`
  with 4 existing partitions preserved, byte-identical pre-existing ESP files
  and Windows/MSR/BitLocker-style partition bytes, signed Astra chain added,
  installed Astra passed full validation.
- LVM fixture: installer logged `LVM physical volumes ... /dev/vda2`;
  partition entry and PV raw bytes unchanged; new plain ext4 root partition;
  installed Astra passed full validation.
- Recovery: `ASTRA-BOOT-REPAIR-TEST: PASS` for all five damaged-boot
  scenarios, followed by successful login and clean poweroff under fresh UEFI
  NVRAM.
- Benchmarks: standardized 5-sample idle medians 2.94% live amd64 / 2.43%
  live arm64, 1.46–1.94% installed; active memory, installed boot time
  (22–34 s TCG), TUI render and embedded terminal metrics collected; see
  [PERFORMANCE.md](PERFORMANCE.md).
- Security audit passed; release integrity job passed for both artifacts.

### Evidence highlights from Cycle 2 CI run

- Live selftest: `ASTRA-SELFTEST: PASS (47 checks)` on amd64 BIOS (~42.8 s),
  amd64 UEFI (~42.0 s), arm64 UEFI (~55.9 s) under QEMU TCG.
- Persistence (amd64 BIOS and arm64 UEFI): `persistence-create` formatted the
  blank disk in the guest; `persistence-write` stored a random token; after a
  full QEMU power cycle `persistence-check` reported
  `ASTRA-PERSISTENCE: VERIFY PASS` and the identical token.
- amd64 installations (BIOS/UEFI wipe + free) and arm64 installations
  (UEFI wipe + free): `ASTRA-INSTALL-TEST: PASS mode=wipe|free disk=/dev/vda`;
  free-space checks reported all existing partitions preserved and exactly one
  new root partition. Every installed system booted, logged in, passed
  `astra-selftest`, cleared first boot unattended, exercised `astra-ctl`
  health/report/logs/repair including a deliberately failed package
  configuration repaired to `ASTRA-REPAIR: PASS`, completed the interactive
  whiptail first-boot wizard over serial (including invalid hostname handling
  and applying `astra-box`), collected benchmarks, passed embedded PTY
  terminal tests (`TERM-READY-42`, job control, `TSIZE` panel size, exit, F10
  cleanup) and Bash hand-off (`HANDOFF-42`), then powered off.
- Portable USB (amd64): full log includes
  `ASTRA-USB-INSTALL-TEST: PASS device=/dev/sda transport=usb`; both installed
  rounds logged `Portable stage '…': host disk unchanged (sha256 verified)`;
  phase 3 verified the staged package/user/group/config/token, then ran and
  passed the entire installed validation suite on the USB system. Fresh NVRAM
  on each boot forced the removable fallback loader.
- Network: all six `ASTRA-NETWORK-TEST: ok` checks and
  `ASTRA-NETWORK-TEST: PASS`, plus `ASTRA-INSTALL-TEST` installed checks for
  DHCP/DNS/route and inactive networkd.
- Dual-boot: free-space partition/ESP preservation checks passed; installed
  Astra GRUB contained `Debian GNU/Linux`; the existing Debian OS booted and
  powered off cleanly with its proof service after the marker regex fix.
- Benchmarks: live amd64/arm64 and all installed modes reported
  `ASTRA-BENCH: DONE` with new `terminal_spawn_ready_ms` and
  `terminal_roundtrip_ms` metrics; results are recorded in
  [PERFORMANCE.md](PERFORMANCE.md).

## Known constraints

- QEMU tests run under TCG emulation unless KVM is available; they validate
  the OS, not real hardware drivers. Measurements are TCG upper bounds.
- The generic arm64 image targets UEFI systems (QEMU `virt` + AAVMF/EDK2 as
  the reference); board-specific firmware/device trees are not claimed.
- Secure Boot signing is not configured; tested firmware boots with Secure
  Boot disabled (see [SECURE-BOOT.md](SECURE-BOOT.md)).
- The real existing-OS dual-boot test covers amd64 UEFI with one Debian second
  OS on a GPT disk with an existing ESP and free space. Windows, BitLocker,
  LVM/RAID, secured boot chains and BIOS dual-boot with a real second OS are
  not validated; a simulated full failed-GRUB-update repair is not automated
  (recovery steps are documented in [USER-GUIDE.md](USER-GUIDE.md)).
- Portable USB validation is in QEMU with USB mass storage and OVMF/AAVMF
  firmware, fresh NVRAM on every boot and two simulated internal-disk layouts;
  physical USB firmware/BIOS behavior is not validated.
- Network validation uses QEMU's user-mode `e1000` NIC on amd64 (live and
  installed) and checks networkd is not active; Wi-Fi, real NICs and arm64
  networking are not exercised in QEMU (arm64 tests use `-nic none`).
- Physical hardware validation has not been performed; see
  [HARDWARE.md](HARDWARE.md) for the evidence matrix.
- On the live medium the installer's target `update-initramfs` reports that it
  is disabled under live-tools; the live initramfs is copied to the target.
  Installed systems booted successfully in every tested QEMU installation.
- The release publishing job is defined but has not yet run (no `v*` tag has
  been pushed).
