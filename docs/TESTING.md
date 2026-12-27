# Astra OS Testing and Verification Status

Astra OS distinguishes evidence levels everywhere:

- **Implemented** — code/configuration exists; not necessarily executed.
- **Compiled** — Rust code compiles/tests.
- **Built** — `.deb` packages and ISO were produced by the real build pipeline.
- **Boot-tested** — firmware/bootloader loaded the kernel and the live or
  installed system reached userspace and completed its self-test in QEMU.
- **QEMU-verified / Functionally tested** — installation, persistence, TUI,
  recovery, Secure Boot, management commands and tests passed in booted QEMU
  systems.
- **Physically verified** — tested on a named physical machine (not yet
  performed; see [HARDWARE-TESTING.md](HARDWARE-TESTING.md)).
- **Expected-unverified** — relies on upstream drivers/packages without
  physical evidence.
- **Not implemented** — out of scope and documented.

QEMU results validate the OS, packages, boot chain and firmware interactions
in OVMF/AAVMF; they do not prove physical hardware compatibility.

## Local / CI suites

| Suite | Command / CI | What it validates |
|---|---|---|
| Rust unit tests | `cargo test --manifest-path astra-tui/Cargo.toml` | Parsers, job streaming/stdin, TUI state/views, render of all modules/dialogs at 60×15/64×20/80×24/100×32/120×40, embedded PTY Bash integration, unexpected child exit detection/output drain, foreground-job close/reap, terminal benchmark, **Wi-Fi and user password stdin job (not argv/display)**, non-blocking package-search job completion, group/user input validation, admin/lock/unlock/DHCP/repair flows |
| Syntax | `bash tests/check-syntax.sh` | `bash -n` for scripts/hooks/Astra tools, `sh -n` for profile and GRUB recovery generator |
| Config validation | `bash tests/config-validate.sh` | Versions, required files/docs, package policy (no X11/Wayland, `firmware-mediatek`, signed shim/GRUB lists), boot cmdline, `--uefi-secure-boot enable` + build assertion + `uefi_secure_boot=enabled`, installer pre-write/whole-disk/`--password-file`, hwinfo machine/redaction markers, boot-repair validation/kernel restore, autotest actions, benchmark status, HTTPS/peer verification/sysctls, Cycle 5 core-lib/audit/network/storage/user/boot-status/GRUB-recovery markers and QEMU test assertions |
| Security audit | `bash tests/security-audit.sh` | Command-specific NOPASSWD sudoers, root lock, HTTPS/APT signature + Verify-Peer/Host, hardening sysctls, no SSH/graphical stack, networkd disabled, diagnostic redaction/no credential files/no shadow-hash copying, mode 0600, PTY privilege drop/SUDO scrub, Wi-Fi/user password stdin, installer password-file/pre-write/whole-disk, boot-repair ownership, no SSH listener, benchmark/recovery regression checks, last-admin/system-group/unlock/no-hash/lock guards, GRUB recovery no-password disclosure, no world-writable rootfs, release globs |
| Installer helper unit tests | `bash tests/unit/test-installer.sh` | Username/hostname/password/fullname validation, `read_password_file` (first line, CR, empty/unreadable, special chars), partition paths, parted free-region/table parsing, required-space computation |
| Core helper unit tests | `bash tests/unit/test-core.sh` | Name/group/fullname/password validation, writable permission bits, shadow lock-state parsing (no hash output), passwd/group/shadow consistency audit (duplicate names/UID 0/missing primary group/orphan members/shadow mismatch), fstab syntax audit, GRUB reference audit, real flock lock detection, GRUB recovery entry generation/skip cases |
| ShellCheck | `shellcheck -x …` (CI) | Shell errors in scripts, tests, hooks and Astra utilities |
| QEMU live boot | `tests/qemu/live-boot.sh` (CI amd64 BIOS/UEFI, arm64 UEFI) | Real ISO boots; live `astra-ctl hwinfo --machine` mode-0600/format/redaction check passes; `astra-selftest` passes |
| QEMU persistence | `tests/qemu/persistence.sh` (CI) | `astra-persistence create`, marker write, power cycle, `verify` and identical token |
| QEMU network | `tests/qemu/network.sh` + installed checks (CI) | No active `systemd-networkd`, loopback, DHCP/DNS/default route, static IPv4 via `nmcli`, DHCP restore, NetworkManager restart recovery through `astra-ctl network repair`, `astra-ctl network status` and invalid-subcommand failure on amd64 `e1000`; installed checks verify DHCP/DNS/route, inactive networkd, `network status` PASS and non-root repair denial |
| QEMU install | `tests/qemu/install.sh` (CI amd64 BIOS/UEFI wipe/free, arm64 UEFI wipe/free) | Unattended install with `--password-file`, `Pre-write validation OK`, installed boot/login/selftest, unattended + serial interactive first-boot, `astra-ctl` health/logs/report/repair/hwinfo/storage/network/user (`USER-CHECK`, user/group create/lock/unlock/delete/guards), boot-status clean and transient failed-unit failure/recovery, invalid-fstab storage failure/restore, dpkg-lock repair failure/retry, GRUB recovery entry presence, no SSH port 22, `astra-bench` complete boot status, embedded PTY terminal/job control/F10 cleanup, Bash hand-off |
| QEMU portable USB | `tests/qemu/portable.sh` (CI amd64+arm64; `SECUREBOOT=1` amd64+arm64) | USB install with host disk attached (SHA-256 unchanged), fresh-NVRAM fallback boot, staged package/user/group/config/token persistence on a second host layout, pre-write validation, signed chain under Secure Boot |
| QEMU dual-boot (existing Debian) | `tests/qemu/dualboot.sh` (CI amd64 UEFI) | Real Debian OS disk fixture; free-space install preserves partitions/EFI files/fallback loader, GRUB detects Debian, installed Astra passes full validation, existing Debian still boots via preserved fallback loader |
| QEMU Windows-like dual-boot | `tests/qemu/windows-dualboot.sh` (CI amd64 UEFI) | Windows-like GPT fixture (`EFI/Microsoft/Boot` placeholders, MSR, simulated Windows volume, BitLocker-style raw partition); all partitions/ESP files/fallback/raw bytes preserved; installed Astra passes full validation. Placeholder fixture only; not real Windows/BitLocker boot/decryption |
| QEMU LVM storage | `tests/qemu/lvm.sh` (CI amd64 UEFI) | ESP + LVM PV/VG/LV fixture; installer logs detection, preserves PV partition/raw bytes, creates separate plain ext4 root, installed Astra passes full validation. LVM activation/mounting and LUKS/RAID are preservation-only |
| QEMU Secure Boot | `tests/qemu/secureboot.sh` (CI amd64 UEFI + arm64 UEFI) | Live ISO under enforced Secure Boot (`SecureBoot=1`) + live selftest; installer signed-chain verification; full installed validation under enforced Secure Boot with fresh Microsoft-keyed NVRAM; signed kernel package reinstall + GRUB update; post-update Secure Boot boot; corrupted-fallback negative test. Portable USB SB run included in both jobs |
| QEMU UEFI recovery | `tests/qemu/recovery.sh` (CI amd64 UEFI) | Six boot failures (missing grub.cfg, invalid root UUID, broken initramfs reference, missing EFI loaders with explicit `--root /dev/vda2`, incomplete bootloader, missing kernel+initramfs); live `astra-boot-repair` repairs each, asserts `firmware=uefi chain=signed`, repaired disk boots to login under fresh NVRAM; wrong `--root` (ESP) fails safely with clear error and system still boots |
| QEMU BIOS recovery | `tests/qemu/recovery-bios.sh` (CI amd64 BIOS) | Three BIOS failures (missing grub.cfg, invalid root UUID, zeroed MBR/embedding area + removed /boot/grub); live `astra-boot-repair` restores `i386-pc` GRUB, asserts `firmware=bios chain=standard`; repaired disk boots to login |
| Release integrity | `scripts/verify-release-artifacts.sh` (CI `release-integrity`) | Both ISOs, checksums, buildinfo fields (version/commit/arch/suite/`uefi_secure_boot=enabled`/size/sha/UTC), rejects unexpected/test artifacts before tag release |
| QEMU benchmark | `tests/qemu/benchmark.sh` (CI amd64 BIOS, arm64 UEFI) + `installed-login.py` | Runs `astra-bench` in guest; requires standardized idle samples, active memory, terminal metrics and valid boot-time semantics (`boot_time_status=complete` + positive numeric `boot_time_ms` on installed; `incomplete`/`unavailable` + `unavailable` on live early autotest; never `0`) |

## CI pipeline (`.github/workflows/ci.yml`)

1. `unit` — Rust tests, shell syntax, config validation, security audit,
   installer helper tests, ShellCheck. Blocks ISO builds.
2. `build-amd64` / `build-arm64` — native packages and full ISO inside a
   privileged Debian Trixie container (`scripts/ci-docker-build.sh`) using
   `--uefi-secure-boot enable`; upload ISO, checksum and buildinfo artifacts.
3. `qemu-boot-amd64` — BIOS/UEFI live boot + hwinfo/selftest, persistence
   create/write/verify round-trip, live benchmark, NetworkManager verification.
4. `qemu-install-amd64` — whole-disk/free-space installs BIOS/UEFI + full
   installed validation, network, benchmark, terminal/TUI/shell.
5. `portable-amd64` — portable USB install/fallback/persistence/host safety.
6. `portable-arm64` — same on arm64/AAVMF.
7. `dualboot-amd64` — real existing Debian OS fixture dual-boot preservation
   and both OS boots.
8. `secureboot-amd64` — live ISO enforcement, signed chain install, installed
   validation, kernel update, post-update boot, negative fallback, portable
   USB SB fallback.
9. `secureboot-arm64` — same Secure Boot phases with AAVMF arm64 signed chain
   and portable USB SB fallback.
10. `windows-dualboot-amd64` — Windows-like fixture preservation + installed
    validation.
11. `lvm-amd64` — LVM PV/VG/LV detection/preservation + installed validation.
12. `recovery-amd64` — six UEFI boot failures + explicit/wrong root recovery
    scenarios and repaired boot checks.
13. `recovery-bios-amd64` — three BIOS boot failures, GRUB repair and repaired
    boot checks.
14. `qemu-arm64` — UEFI live boot/selftest/hwinfo, persistence, whole-disk and
    free-space installs + full installed validation, live benchmark.
15. `release-integrity` — verifies both architecture artifacts/checksums/
    buildinfo including `uefi_secure_boot=enabled`.
16. `release` — only on `v*` tags, depends on every validation job including
    both new Cycle 4 jobs; publishes six artifacts (not exercised in Cycle 4;
    no tag/release created).

## Current status

_Cycle 5 adds core-system auditing/management helpers (`core-lib.sh`,
`astra-ctl boot-status/storage/network/user`), the GRUB single-user recovery
entry, non-blocking TUI package search, expanded TUI user/group/lock and
network recovery actions, package-lock-safe repair, new unit/QEMU failure-path
tests, and the accompanying documentation. The Cycle 5 implementation commit's
CI run is the validation record for these additions (unit/static, both
architecture ISO builds, live/install/portable/dual-boot/Windows-like/LVM/
Secure-Boot/UEFI+BIOS-recovery/arm64 QEMU jobs, release-integrity; the
tag-only release job remains skipped without a release/tag). Cycle 4 validation
run `52029590147` for product-code commit `1aaac4f` passed all 16 validation
jobs and skipped only the tag-triggered `release` job, as expected (no
tag/release created). The documentation and test-assertion follow-up commit
is validated by the same CI workflow in repository history. Physical hardware
remains unverified._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / security audit / ShellCheck | Passed in Cycle 4 unit job; Cycle 5 unit job adds core-lib audit/lock/GRUB-recovery tests and new Rust TUI/terminal tests | n/a (shared) |
| Packages + ISO built with signed Secure Boot chain | Built with `uefi_secure_boot=enabled`; live-build reported Secure Boot support enabled | Built with `uefi_secure_boot=enabled`; live-build reported Secure Boot support enabled |
| Live boot/selftest + live hwinfo machine/redaction | QEMU-verified BIOS + UEFI; live hwinfo check passed | QEMU-verified UEFI; live hwinfo check passed |
| Persistence across power cycle | QEMU-verified BIOS | QEMU-verified UEFI |
| NetworkManager/networkd | QEMU-verified live + installed on `e1000`; Cycle 5 exercises `astra-ctl network status/repair` and invalid-subcommand failure | Not exercised in QEMU (`-nic none`); installed check covers `astra-ctl network status` with NetworkManager active |
| Whole-disk/free-space install + installed validation | QEMU-verified in Cycle 4; Cycle 5 adds boot-status failed-unit failure/recovery, user/group lifecycle CLI, fstab storage failure/restore, dpkg lock repair failure and GRUB recovery entry assertions across installed runs | QEMU-verified UEFI wipe/free; same installed validation from Cycle 5 (no network test on arm64) |
| Portable USB | QEMU-verified install/fallback/persistence; host SHA-256 unchanged; Secure Boot variant | QEMU-verified install/fallback/persistence; Secure Boot variant under AAVMF |
| Existing Debian dual-boot | QEMU-verified real Debian fixture | Not covered |
| Windows-like fixture | QEMU-verified preservation (not real Windows/BitLocker) | Not covered |
| LVM storage | QEMU-verified PV preservation (no LVM activation/mounting) | Not covered |
| Secure Boot — live ISO | QEMU-verified under OVMF enforcement (`SecureBoot=1`, selftest) | QEMU-verified under AAVMF enforcement (`SecureBoot=1`, selftest) |
| Secure Boot — installed/portable/kernel update | QEMU-verified (signed chain, kernel package reinstall, negative test, portable SB) | QEMU-verified (signed arm64 chain, kernel reinstall, negative test, portable SB) |
| UEFI bootloader recovery | QEMU-verified six scenarios + explicit root + wrong-root fail-safe, `chain=signed` asserted | Not covered |
| BIOS bootloader recovery | QEMU-verified three scenarios including zeroed MBR/embedding area | n/a (UEFI only) |
| Benchmark semantics | Live: `boot_time_status=incomplete` + `unavailable` (never 0); installed: `complete` + positive numeric ms | Same |
| Release artifact integrity | Shared job verifies both architectures/checksums/buildinfo/`uefi_secure_boot=enabled` | Same |
| Security defaults + audit | Static audit, installer safeguards, redaction, Wi-Fi stdin, APT verification and root lock passed | Same shared |
| Physical hardware | Not tested; kit/template in [HARDWARE-TESTING.md](HARDWARE-TESTING.md); results pending | Not tested; board-specific firmware/DTBs not claimed |

## Known constraints

- QEMU tests run under TCG emulation unless KVM is available; they validate the
  OS and boot chains, not real hardware drivers. Measurements are TCG upper
  bounds, not native hardware performance.
- Generic arm64 image targets UEFI systems (QEMU `virt` + AAVMF reference);
  board-specific firmware/device trees/bootloaders are not claimed.
- Secure Boot is QEMU-verified (OVMF/AAVMF with Microsoft-keyed variables) on
  amd64 and arm64; physical firmware key databases/acceptance are unverified.
  Existing `/EFI/debian/grub.cfg` dual-boot preservation falls back to an
  unsigned chain. Custom kernels need Debian/firmware-trusted signing.
- The real existing-OS dual-boot test covers amd64 UEFI with a Debian second
  OS. Windows/BitLocker and LVM/LUKS/RAID are fixture preservation-only;
  real Windows boot/BitLocker decryption and LVM activation/decryption are not
  claimed. BIOS dual-boot with a real second OS is not validated.
- Portable USB validation is QEMU USB mass storage with OVMF/AAVMF, fresh NVRAM
  on every boot and two simulated host layouts; physical USB firmware behavior
  is not validated.
- Network validation uses QEMU's user-mode `e1000` NIC on amd64; Wi-Fi, real
  NICs and arm64 networking are not exercised in QEMU (arm64 uses `-nic none`).
- Physical hardware validation has not been performed; see
  [HARDWARE.md](HARDWARE.md) and [HARDWARE-TESTING.md](HARDWARE-TESTING.md).
- On the live medium the installer's target `update-initramfs` reports it is
  disabled under live-tools; the live initramfs is copied to the target and
  installed systems booted successfully in every tested QEMU installation.
- The release publishing job is defined but has not yet run (no `v*` tag has
  been pushed). No tag or GitHub release was created in Cycles 1–5.
- The GRUB single-user recovery shell entry is generated by `update-grub` and
  its presence/executable generator are asserted in installed QEMU tests and
  unit tests; the recovery entry itself is not selected interactively in QEMU
  (it uses the same signed kernel/initramfs as the normal entry). Secure Boot
  still validates the signed GRUB/kernel chain when it is selected.
- Cycle 5 `astra-ctl user` and TUI user/network actions are unit-tested and the
  CLI lifecycle/failure paths are exercised in installed QEMU; the new TUI
  keys are compiled/rendered/unit-tested and delegate to the same tested CLI
  helpers, but their interactive keystroke flows are not separately
  serial-automated beyond the existing TUI terminal/hand-off test.
