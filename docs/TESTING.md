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
| Rust unit tests | `cargo test --manifest-path astra-tui/Cargo.toml` | Parsers, job streaming/stdin, TUI state/views, render of all modules/dialogs at 60×15/64×20/80×24/100×32/120×40, embedded PTY Bash integration, unexpected child exit detection/output drain, foreground-job close/reap, terminal benchmark, **Wi-Fi and user password stdin job (not argv/display)**, non-blocking package-search job completion, group/user input validation, admin/lock/unlock/DHCP/repair flows, storage swap/LUKS helpers and storage fsck/swap/fstab job specs and confirmations |
| Syntax | `bash tests/check-syntax.sh` | `bash -n` for scripts/hooks/Astra tools (including `storage-lib.sh` and storage/GRUB QEMU scripts), `sh -n` for profile and GRUB recovery generator |
| Config validation | `bash tests/config-validate.sh` | Versions, required files/docs, package policy (no X11/Wayland, `firmware-mediatek`, signed shim/GRUB lists, `lvm2`, `cryptsetup-bin`, `cryptsetup-initramfs`, `mdadm`, `xfsprogs`, `btrfs-progs`), boot cmdline, Secure Boot build metadata, installer pre-write/whole-disk/`--password-file`/`--storage-layout`/`--encryption-key-file`/crypttab/LUKS2/initramfs verification, hwinfo machine/redaction markers, boot-repair validation/kernel restore, autotest actions, benchmark status, HTTPS/peer verification/sysctls, core/storage markers/dispatchers, LVM/RAID monitoring units disabled, TUI storage/LVM/LUKS/RAID/recovery jobs, and QEMU storage/encrypted-root test wiring |
| Security audit | `bash tests/security-audit.sh` | Command-specific NOPASSWD sudoers, root lock, HTTPS/APT signature + Verify-Peer/Host, hardening sysctls, no SSH/graphical stack, networkd/LVM/RAID monitoring units disabled, diagnostic redaction/no credential files/no shadow-hash copying, mode 0600, PTY privilege drop/SUDO scrub, Wi-Fi/user password stdin, installer password-file/pre-write/whole-disk/temporary encryption key mode, keyless crypttab, key-file-only LUKS operations/no key material in argv/output, LUKS key-file permission checks, LUKS/header/LVM metadata backup modes, partition/LVM/LUKS/RAID dependency and unknown-array guards, boot-repair ownership, benchmark/recovery regression checks, last-admin/system-group/unlock/no-hash/lock guards, GRUB recovery no-password disclosure, no world-writable rootfs, release globs |
| Installer helper unit tests | `bash tests/unit/test-installer.sh` | Username/hostname/password/fullname validation, `read_password_file`, partition paths, parted free-region/table and ESP partition parsing, required-space computation, storage-layout predicates, keyless crypttab rendering, key-file permission classification (0400/0600/0644/0666/empty/missing) |
| Core helper unit tests | `bash tests/unit/test-core.sh` | Name/group/fullname/password validation, permission bits, account metadata/shadow/userdb audits, fstab audit/render, filesystem checker/argument mapping, parted free-region/partition path, GRUB audit including separate-`/boot` recovery entries, flock lock detection, LVM name/mapper helpers, LUKS1/LUKS2 keyslot parsing, GPT/msdos partition type validation, `/proc/mdstat` healthy/degraded summaries |
| ShellCheck | `shellcheck -x …` (CI) | Shell errors in scripts, tests, hooks and Astra utilities (including `storage-lib.sh`) |
| QEMU live boot | `tests/qemu/live-boot.sh` (CI amd64 BIOS/UEFI, arm64 UEFI) | Real ISO boots; live `astra-ctl hwinfo --machine` mode-0600/format/redaction check passes; `astra-selftest` passes |
| QEMU persistence | `tests/qemu/persistence.sh` (CI) | `astra-persistence create`, marker write, power cycle, `verify` and identical token |
| QEMU network | `tests/qemu/network.sh` + installed checks (CI) | No active `systemd-networkd`, loopback, DHCP/DNS/default route, static IPv4 via `nmcli`, DHCP restore, NetworkManager restart recovery through `astra-ctl network repair`, `astra-ctl network status` and invalid-subcommand failure on amd64 `e1000`; installed checks verify DHCP/DNS/route, inactive networkd, `network status` PASS and non-root repair denial |
| QEMU install | `tests/qemu/install.sh` (CI amd64 BIOS/UEFI wipe/free, arm64 UEFI wipe/free) | Unattended install with `--password-file`, `Pre-write validation OK`, installed boot/login/selftest, unattended + serial interactive first-boot, `astra-ctl` health/logs/report/repair/hwinfo/storage/network/user (`USER-CHECK`, user/group create/lock/unlock/delete/guards), boot-status clean and transient failed-unit failure/recovery, invalid-fstab storage failure/restore, dpkg-lock repair failure/retry, GRUB recovery entry presence, no SSH port 22, `astra-bench` complete boot status, embedded PTY terminal/job control/F10 cleanup, Bash hand-off |
| QEMU portable USB | `tests/qemu/portable.sh` (CI amd64+arm64; `SECUREBOOT=1` amd64+arm64) | USB install with host disk attached (SHA-256 unchanged), fresh-NVRAM fallback boot, staged package/user/group/config/token persistence on a second host layout, pre-write validation, signed chain under Secure Boot |
| QEMU dual-boot (existing Debian) | `tests/qemu/dualboot.sh` (CI amd64 UEFI) | Real Debian OS disk fixture; free-space install preserves partitions/EFI files/fallback loader, GRUB detects Debian, installed Astra passes full validation, existing Debian still boots via preserved fallback loader |
| QEMU Windows-like dual-boot | `tests/qemu/windows-dualboot.sh` (CI amd64 UEFI) | Windows-like GPT fixture (`EFI/Microsoft/Boot` placeholders, MSR, simulated Windows volume, BitLocker-style raw partition); all partitions/ESP files/fallback/raw bytes preserved; installed Astra passes full validation. Placeholder fixture only; not real Windows/BitLocker boot/decryption |
| QEMU LVM storage | `tests/qemu/lvm.sh` (CI amd64 UEFI, `LVM_TESTS=1`) | ESP + LVM PV/VG/LV fixture; installer logs detection, preserves PV partition/raw bytes, creates separate plain ext4 root; installed Astra passes full validation; `astra-ctl storage lvm status/activate/deactivate` tested on the preserved VG/LV with `/dev/mapper` verification and missing/invalid target failures |
| QEMU storage safety | `tests/qemu/storage.sh` + `storage-guest.sh` (CI amd64 UEFI) | Disposable installed disk `/dev/vda` + blank 2 GiB `/dev/vdb` + loop images only. Tests storage status/recovery diagnostics, fstab invalid fixtures/atomic add/remove/restore/rollback, ext4/vfat corruption/repair and ext2/3/xfs/btrfs mkfs+clean check/repair on loop devices, GPT/MS-DOS partition list/free/verify/create/delete, set-flag/set-type, filesystem-aware resize shrink/grow (empty + ext4), mounted/system-disk/holder guards, swap partition/file lifecycle, LVM PV/VG/LV create/extend/reduce/remove with filesystem resize, metadata backup/restore and missing-PV diagnostics on loop devices, LUKS2 dump/diagnose/add-key/change-key/kill-slot/header backup/verify/restore and key privacy/last-keyslot guards, RAID create/members/stop/explicit assemble/degraded diagnostics on loop devices, missing utilities/interrupted cleanup/device disappearance and account DB backup/tamper/force-guard/corrupt-current/restore/rollback workflows |
| QEMU LVM/encrypted root | `tests/qemu/encrypted-root.sh` (CI amd64 UEFI) | Installs `lvm`, `luks` and `luks-lvm` layouts unattended (encrypted layouts with a mode-0600 key file); verifies host partition layout (ESP 512 MiB, ext4 `/boot` 1024 MiB, root container/LVM partition); boots each installed system (unlocking LUKS2 through the initramfs prompt over serial for encrypted layouts); verifies root mapper (`cryptroot` or `astra-root`), separate `/boot`, no persisted key file, keyless crypttab/LUKS mapping (for `luks`/`luks-lvm`), LVM LV (for `lvm`/`luks-lvm`), `storage lvm`/`luks diagnose`, `storage fstab check`, `health` and `boot-status` |
| QEMU GRUB recovery entry | `tests/qemu/grub-recovery.sh` + `grub-recovery-boot.py` (CI amd64 UEFI) | Installs once, boots normally and verifies systemd/cmdline/kernel/initrd/recovery entry/signed EFI files and prerequisite-missing generator behavior, arms `grub-reboot`, boots with fresh UEFI NVRAM into `init=/bin/bash`, verifies bash PID 1, cmdline (`init=/bin/bash`, `root=UUID=`), ext4 root rw, installed kernel/initramfs, writes a marker, powers off, then boots normally and verifies persisted marker, systemd PID 1, normal cmdline and consumed `next_entry` |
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
11. `lvm-amd64` — LVM PV/VG/LV detection/preservation + installed validation +
    real `astra-ctl storage lvm` activation/deactivation on the fixture.
12. `recovery-amd64` — six UEFI boot failures + explicit/wrong root recovery
    scenarios and repaired boot checks.
13. `recovery-bios-amd64` — three BIOS boot failures, GRUB repair and repaired
    boot checks.
14. `storage-amd64` — disposable-disk storage safety/recovery QEMU suite
    (fstab, fsck/mkfs for ext2/3/4/vfat/xfs/btrfs, swap, partitions/resize,
    LUKS keyslots/header, LVM lifecycle/metadata/missing-PV, RAID lifecycle/
    degraded, recovery diagnostics, failure paths).
15. `recovery-entry-amd64` — GRUB recovery entry boot selection via
    `grub-reboot`, recovery-environment verification, persistence marker and
    normal boot verification.
16. `encrypted-root-amd64` — LVM/LUKS/LUKS+LVM root install+boot on
    disposable UEFI disks for `lvm`, `luks` and `luks-lvm`, initramfs LUKS
    unlock over serial, mapper/crypttab/LVM/health verification.
17. `qemu-arm64` — UEFI live boot/selftest/hwinfo, persistence, whole-disk and
    free-space installs + full installed validation, live benchmark.
18. `release-integrity` — verifies both architecture artifacts/checksums/
    buildinfo including `uefi_secure_boot=enabled`.
19. `release` — only on `v*` tags, depends on every validation job;
    publishes six artifacts (not exercised without a tag).

## Current status

_Cycle 7 completes advanced storage and encryption: partition free/verify/
resize/flags/type management, LVM PV/VG/LV lifecycle with filesystem-aware
resize and metadata backup/restore/missing-PV diagnostics, LUKS keyslot/
passphrase/header backup/verify/restore and diagnosis, RAID create/assemble/
stop/members/degraded diagnostics, ext2/3/4/vfat/xfs/btrfs/swap coverage,
read-only `storage recover`, installer `standard|lvm|luks|luks-lvm` layouts
with separate `/boot`, LVM-root boot and encrypted-root unlock+boot, TUI
LVM/LUKS/RAID/recovery jobs, and disposable QEMU tests including
LVM/LUKS/LUKS+LVM install+boot with initramfs unlock. Evidence levels for
Cycle 7: **implemented + unit-tested** (all new core/installer helpers, shell
syntax, config/security audit, TUI status job specs), **QEMU-verified on amd64
UEFI with disposable disks** (every destructive/repair/encryption/RAID
operation exercised in `storage-guest.sh`; `lvm`, `luks` and `luks-lvm`
install+boot in `encrypted-root.sh`), **built for both architectures** (ISO
builds include the new packages), and **not physically verified**; arm64
destructive storage fixtures, arm64 LVM/encrypted-root boot are not separately
run, `astra-boot-repair` does not yet handle separate `/boot` or LUKS/LVM
roots, and physical hardware/RAID controllers remain unverified._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / security audit / ShellCheck | Shared; Cycle 7 adds core LVM/LUKS/mdstat/partition-type helpers, installer layout/key-file helpers, storage-lib dependency/content/unknown-array guards and QEMU script syntax checks | n/a (shared) |
| Packages + ISO built with signed Secure Boot chain | Built with `uefi_secure_boot=enabled` (includes `lvm2`, `cryptsetup-bin`, `cryptsetup-initramfs`, `mdadm`, `xfsprogs`, `btrfs-progs`; LVM/RAID monitoring units disabled) | Built with `uefi_secure_boot=enabled`; same package/tooling availability |
| Live boot/selftest + live hwinfo machine/redaction | QEMU-verified BIOS + UEFI; live hwinfo check passed | QEMU-verified UEFI; live hwinfo check passed |
| Persistence across power cycle | QEMU-verified BIOS | QEMU-verified UEFI |
| NetworkManager/networkd | QEMU-verified live + installed on `e1000`; Cycle 5 exercises `astra-ctl network status/repair` and invalid-subcommand failure | Not exercised in QEMU (`-nic none`); installed check covers `astra-ctl network status` with NetworkManager active |
| Whole-disk/free-space install + installed validation | QEMU-verified; Cycle 5 adds boot-status failed-unit failure/recovery, user/group lifecycle CLI, fstab storage failure/restore, dpkg lock repair failure and GRUB recovery entry assertions | QEMU-verified UEFI wipe/free; same installed validation (no network test on arm64) |
| Storage safety/recovery fixtures | QEMU-verified on disposable `/dev/vdb`/loop disks: all operations listed in the storage-safety row above, plus recovery diagnostics and failure guard checks | Same code/packages built and unit-tested; destructive storage QEMU fixture not separately run |
| Partition/LVM/LUKS/RAID/FS coverage | QEMU-verified: partition free/verify/resize/set-flag/set-type; LVM lifecycle/metadata/missing PV; LUKS keyslots/passphrase/header; RAID create/assemble/stop/degraded; ext2/3/xfs/btrfs mkfs/fsck; ext4/vfat corruption repair | Not covered in QEMU |
| LVM fixture preservation | QEMU-verified PV preservation + `storage lvm` status/activate/deactivate on fixture | Not covered in QEMU |
| LVM/encrypted root install + boot | QEMU-verified on amd64 UEFI for `lvm`, `luks` and `luks-lvm` (separate `/boot`, LVM-root boot and initramfs LUKS unlock prompt over serial, mapper/crypttab/LVM/health checks) | Not separately QEMU-verified; same packages/Secure Boot early-config design |
| Portable USB | QEMU-verified install/fallback/persistence; host SHA-256 unchanged; Secure Boot variant | QEMU-verified install/fallback/persistence; Secure Boot variant under AAVMF |
| Existing Debian dual-boot | QEMU-verified real Debian fixture | Not covered |
| Windows-like fixture | QEMU-verified preservation (not real Windows/BitLocker) | Not covered |
| Secure Boot — live ISO | QEMU-verified under OVMF enforcement (`SecureBoot=1`, selftest) | QEMU-verified under AAVMF enforcement (`SecureBoot=1`, selftest) |
| Secure Boot — installed/portable/kernel update | QEMU-verified (signed chain, kernel package reinstall, negative test, portable SB); standard layout. Separate-`/boot` early config design is shared but encrypted-root Secure Boot is not separately QEMU-verified | QEMU-verified (signed arm64 chain, kernel reinstall, negative test, portable SB); encrypted-root Secure Boot not separately verified |
| UEFI bootloader recovery | QEMU-verified six scenarios + explicit root + wrong-root fail-safe, `chain=signed` asserted (standard layout) | Not covered |
| BIOS bootloader recovery | QEMU-verified three scenarios including zeroed MBR/embedding area (standard layout) | n/a (UEFI only) |
| GRUB recovery entry boot selection | QEMU-verified standard layout; generator unit-tested with separate `/boot`; encrypted-root recovery entry boot not separately QEMU-tested | Generator unit-tested; boot selection not separately run |
| Benchmark semantics | Live: `boot_time_status=incomplete` + `unavailable` (never 0); installed: `complete` + positive numeric ms | Same |
| Release artifact integrity | Shared job verifies both architectures/checksums/buildinfo/`uefi_secure_boot=enabled` | Same |
| Security defaults + audit | Static audit, installer safeguards, redaction, key-file-only LUKS, APT verification, root lock and storage/account guards passed | Same shared |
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
  OS. Windows/BitLocker fixtures are preservation-only; real Windows
  boot/BitLocker decryption is not claimed. Cycle 7 storage operations
  (partitions including resize/flags/type, LVM lifecycle/resizing/metadata/
  missing-PV, LUKS keyslots/header, RAID create/assemble/stop/degraded,
  ext2/3/xfs/btrfs mkfs/fsck, recovery diagnostics) are QEMU-verified on
  amd64 UEFI with disposable `/dev/vdb` and loop devices. LVM-root and
  encrypted-root install+boot are QEMU-verified on amd64 UEFI for `lvm`,
  `luks` and `luks-lvm`; arm64 LVM/encrypted-root boot, arm64 destructive
  storage fixtures and physical storage hardware are not verified.
  `astra-boot-repair` remains scoped to
  standard single-root layouts (separate `/boot` and LUKS/LVM roots are not
  repaired by it). BIOS dual-boot with a real second OS is not validated.
  LVM/LUKS/RAID CLI operations are not exposed as TUI mutation dialogs beyond
  status/recovery jobs and existing fsck/swap/mount actions; the TUI runs the
  tested `astra-ctl` helpers.
- Portable USB validation is QEMU USB mass storage with OVMF/AAVMF, fresh NVRAM
  on every boot and two simulated host layouts; physical USB firmware behavior
  is not validated.
- Network validation uses QEMU's user-mode `e1000` NIC on amd64; Wi-Fi, real
  NICs and arm64 networking are not exercised in QEMU (arm64 uses `-nic none`).
- Physical hardware validation has not been performed; see
  [HARDWARE.md](HARDWARE.md) and [HARDWARE-TESTING.md](HARDWARE-TESTING.md).
- live-tools replaces `update-initramfs` with a wrapper that skips target
  regeneration while the live environment is mounted through `/run`. The
  installer invokes the original `update-initramfs.orig.initramfs-tools` when
  present in the target chroot (falling back to `update-initramfs`), so the
  installed kernel/initramfs pair is regenerated for the target layout. Encrypted
  layouts verify every target initrd lists `cryptroot/crypttab` via
  `lsinitramfs` before unmounting.
- The release publishing job is defined but has not yet run (no `v*` tag has
  been pushed). No tag or GitHub release was created in Cycles 1–5.
- The GRUB single-user recovery shell entry is generated by `update-grub`; its
  prerequisite handling and generator are unit-tested and checked inside
  installed QEMU. Cycle 6 adds QEMU boot selection via `grub-reboot`
  (`next_entry`), verification of `init=/bin/bash`, rw ext4 root, installed
  kernel/initramfs, persisted recovery marker, restored normal systemd boot,
  and consumed one-shot selection. It shares the signed GRUB/kernel chain used
  by the normal entry; Secure Boot still validates that chain when selected.
  The entry remains passwordless on the physical console.
- Cycle 6/7 `astra-ctl storage` and TUI storage actions are unit-tested and the
  CLI destructive/failure paths (including Cycle 7 LVM/LUKS/RAID/filesystem/
  resize/recovery flows and encrypted-root install/boot) are exercised in the
  disposable-disk QEMU suites; TUI keys are compiled/rendered/unit-tested and
  delegate to the same tested `astra-ctl` commands, but their interactive
  keystroke flows are not separately serial-automated beyond the existing TUI
  terminal/hand-off test. Physical storage media/drivers remain unverified.
- QEMU encrypted-root tests unlock through the initramfs serial prompt using a
  host-side mode-0600 key file and verify mapper/crypttab/LVM/health checks;
  they do not exercise physical TPM/HSM unlock, custom kernels or arm64
  encrypted boot.
