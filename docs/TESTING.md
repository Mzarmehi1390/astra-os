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
| Rust unit tests | `cargo test --manifest-path astra-tui/Cargo.toml` | Parsers, job streaming/stdin, TUI state/views, render of all modules/dialogs at 60×15/64×20/80×24/100×32/120×40, embedded PTY Bash integration, unexpected child exit detection/output drain, foreground-job close/reap, terminal benchmark, **Wi-Fi and user password stdin job (not argv/display)**, non-blocking package-search job completion, group/user input validation, admin/lock/unlock/DHCP/repair flows, storage swap/LUKS helpers, storage fsck/swap/fstab job specs and confirmations, and advanced storage workflow specs/preview/validation (partition create/delete/resize, LVM PV/deactivate, LUKS open/close/format with key-file paths, RAID create/stop/detail/members) |
| Syntax | `bash tests/check-syntax.sh` | `bash -n` for scripts/hooks/Astra tools (including `storage-lib.sh`, `raid-boot-assemble.sh` and storage/GRUB/recovery QEMU scripts), `sh -n` for profile and GRUB recovery generator |
| Config validation | `bash tests/config-validate.sh` | Versions, required files/docs, package policy (no X11/Wayland, `firmware-mediatek`, signed shim/GRUB lists, `lvm2`, `cryptsetup-bin`, `cryptsetup-initramfs`, `mdadm`, `xfsprogs`, `btrfs-progs`), boot cmdline, Secure Boot build metadata, installer pre-write/whole-disk/`--password-file`/`--storage-layout`/`--encryption-key-file`/crypttab/LUKS2/initramfs verification, failure-injection stage hooks and cleanup/state/recovery markers, hwinfo machine/redaction markers, boot-repair layout/confirmation/keyless-crypttab/initramfs markers, autotest actions (including install-fail/preflight-fail/damage-crypttab/boot-repair-luks), benchmark status, HTTPS/peer verification/sysctls, core/storage markers/dispatchers, RAID config save/validate and boot-assembly unit/preset/hook wiring, LVM/RAID monitoring units disabled, TUI storage/LVM/LUKS/RAID/recovery/advanced workflows, and QEMU storage/encrypted-root/failure/repair/RAID test wiring and Cycle 8 CI jobs |
| Security audit | `bash tests/security-audit.sh` | Command-specific NOPASSWD sudoers, root lock, HTTPS/APT signature + Verify-Peer/Host, hardening sysctls, no SSH/graphical stack, networkd/LVM/RAID monitoring units disabled, diagnostic redaction/no credential files/no shadow-hash copying, mode 0600, PTY privilege drop/SUDO scrub, Wi-Fi/user password stdin, installer password-file/pre-write/whole-disk/temporary encryption key mode, keyless crypttab, key-file-only LUKS operations/no key material in argv/output, LUKS key-file permission checks, LUKS/header/LVM metadata backup modes, partition/LVM/LUKS/RAID dependency and unknown-array guards, boot-repair ownership/key-file permission/keyless crypttab/confirmation, RAID boot assembler no-secret/no-forced-degraded checks, installer cleanup state reporting and temp-key cleanup assertion, TUI key-file-path-only/no-passphrase-state checks, benchmark/recovery regression checks, last-admin/system-group/unlock/no-hash/lock guards, GRUB recovery no-password disclosure, no world-writable rootfs, release globs |
| Installer helper unit tests | `bash tests/unit/test-installer.sh` | Username/hostname/password/fullname validation, `read_password_file`, partition paths, parted free-region/table and ESP partition parsing, required-space computation, storage-layout predicates, keyless crypttab rendering, key-file permission classification (0400/0600/0644/0666/empty/missing) |
| Core helper unit tests | `bash tests/unit/test-core.sh` | Name/group/fullname/password validation, permission bits, account metadata/shadow/userdb audits, fstab audit/render, filesystem checker/argument mapping, parted free-region/partition path, GRUB audit including separate-`/boot` recovery entries, flock lock detection, LVM name/mapper helpers, LUKS1/LUKS2 keyslot parsing, GPT/msdos partition type validation, `/proc/mdstat` healthy/degraded summaries |
| ShellCheck | `shellcheck -x …` (CI) | Shell errors in scripts, tests, hooks and Astra utilities (including `storage-lib.sh`) |
| QEMU live boot | `tests/qemu/live-boot.sh` (CI amd64 BIOS/UEFI, arm64 UEFI) | Real ISO boots; live `astra-ctl hwinfo --machine` mode-0600/format/redaction check passes; `astra-selftest` passes |
| QEMU persistence | `tests/qemu/persistence.sh` (CI) | `astra-persistence create`, marker write, power cycle, `verify` and identical token |
| QEMU network | `tests/qemu/network.sh` + installed checks (CI) | No active `systemd-networkd`, loopback, DHCP/DNS/default route, static IPv4 via `nmcli`, DHCP restore, NetworkManager restart recovery through `astra-ctl network repair`, `astra-ctl network status` and invalid-subcommand failure on amd64 `e1000`; installed checks verify DHCP/DNS/route, inactive networkd, `network status` PASS and non-root repair denial |
| QEMU install | `tests/qemu/install.sh` (CI amd64 BIOS/UEFI wipe/free, arm64 UEFI wipe/free) | Unattended install with `--password-file`, `Pre-write validation OK`, installed boot/login/selftest, unattended + serial interactive first-boot, `astra-ctl` health/logs/report/repair/hwinfo/storage/network/user (`USER-CHECK`, user/group create/lock/unlock/delete/guards), boot-status clean and transient failed-unit failure/recovery, invalid-fstab storage failure/restore, dpkg-lock repair failure/retry, GRUB recovery entry presence, no SSH port 22, `astra-bench` complete boot status, embedded PTY terminal/job control/F10 cleanup, Bash hand-off, and interactive TUI storage workflow (partition-create input rejection, Esc cancel, streamed recovery job, unchanged disk table) |
| QEMU installer failure injection | `tests/qemu/install-failure.sh` (CI amd64 UEFI) | Free-space `luks-lvm` install on a disposable disk holding existing ESP/data partitions; injects failures after `partition`, `filesystem`, `lvm`, `luks_format`, `luks_open`, `packages`, `initramfs`, `grub`, `final`; verifies `ASTRA-INSTALLER: FAILURE/CLEANUP/STATE/RECOVERY` lines, no mounts or temp keys, inactive LUKS/VG, existing partitions and ESP/data markers unchanged; preflight failures (disk too small, missing ESP) leave the disk unchanged |
| QEMU portable USB | `tests/qemu/portable.sh` (CI amd64+arm64; `SECUREBOOT=1` amd64+arm64) | USB install with host disk attached (SHA-256 unchanged), fresh-NVRAM fallback boot, staged package/user/group/config/token persistence on a second host layout, pre-write validation, signed chain under Secure Boot |
| QEMU dual-boot (existing Debian) | `tests/qemu/dualboot.sh` (CI amd64 UEFI) | Real Debian OS disk fixture; free-space install preserves partitions/EFI files/fallback loader, GRUB detects Debian, installed Astra passes full validation, existing Debian still boots via preserved fallback loader |
| QEMU Windows-like dual-boot | `tests/qemu/windows-dualboot.sh` (CI amd64 UEFI) | Windows-like GPT fixture (`EFI/Microsoft/Boot` placeholders, MSR, simulated Windows volume, BitLocker-style raw partition); all partitions/ESP files/fallback/raw bytes preserved; installed Astra passes full validation. Placeholder fixture only; not real Windows/BitLocker boot/decryption |
| QEMU LVM storage | `tests/qemu/lvm.sh` (CI amd64 UEFI, `LVM_TESTS=1`) | ESP + LVM PV/VG/LV fixture; installer logs detection, preserves PV partition/raw bytes, creates separate plain ext4 root; installed Astra passes full validation; `astra-ctl storage lvm status/activate/deactivate` tested on the preserved VG/LV with `/dev/mapper` verification and missing/invalid target failures |
| QEMU storage safety | `tests/qemu/storage.sh` + `storage-guest.sh` (CI amd64 UEFI) | Disposable installed disk `/dev/vda` + blank 2 GiB `/dev/vdb` + loop images only. Tests storage status/recovery diagnostics, fstab invalid fixtures/atomic add/remove/restore/rollback, ext4/vfat corruption/repair and ext2/3/xfs/btrfs mkfs+clean check/repair on loop devices, GPT/MS-DOS partition list/free/verify/create/delete, set-flag/set-type, filesystem-aware resize shrink/grow (empty + ext4), mounted/system-disk/holder guards, swap partition/file lifecycle, LVM PV/VG/LV create/extend/reduce/remove with filesystem resize, metadata backup/restore and missing-PV diagnostics on loop devices, LUKS2 dump/diagnose/add-key/change-key/kill-slot/header backup/verify/restore and key privacy/last-keyslot guards, RAID create/members/stop/explicit assemble/degraded diagnostics on loop devices, missing utilities/interrupted cleanup/device disappearance and account DB backup/tamper/force-guard/corrupt-current/restore/rollback workflows |
| QEMU LVM/encrypted root | `tests/qemu/encrypted-root.sh` (CI amd64 UEFI + arm64 UEFI; amd64 also `ASTRA_SECUREBOOT=1 luks-lvm`) | Installs `lvm`, `luks` and `luks-lvm` layouts unattended (encrypted layouts with a mode-0600 key file); verifies host partition layout (ESP 512 MiB, ext4 `/boot` 1024 MiB, root container/LVM partition); boots each installed system (unlocking LUKS2 through the initramfs prompt over serial for encrypted layouts); verifies root mapper (`cryptroot` or `astra-root`), separate `/boot`, no persisted key file, keyless crypttab/LUKS mapping (for `luks`/`luks-lvm`), LVM LV (for `lvm`/`luks-lvm`), `storage lvm`/`luks diagnose`, `storage fstab check`, `health` and `boot-status`. On amd64 `luks-lvm` with Secure Boot enforcement it additionally verifies `SecureBoot=1`, signed shim/GRUB presence and full unlock/boot checks under OVMF secboot with fresh Microsoft-keyed NVRAM. arm64 runs with normal AAVMF firmware (Secure Boot off) |
| QEMU advanced storage boot repair | `tests/qemu/recovery-storage.sh` (CI amd64 UEFI) | Installs `lvm`, `luks` and `luks-lvm`; damages separate `/boot` (removes grub.cfg, kernel, initramfs); for `luks-lvm` removes `/etc/crypttab`; for `luks` first verifies no-key boot-repair of a locked root fails with `provide --key-file`; repairs with `astra-boot-repair --yes` (key-file for LUKS), asserts `REPORT` layout, PASS line (`firmware=uefi chain=signed layout=... initramfs=verified`), crypttab state (`not-required`/`ok`/`repair` + rebuild marker), then boots each repaired system (unlock prompt and installed encrypted-root checks) |
| QEMU RAID persistence | `tests/qemu/raid-persistence.sh` + `raid-persistence-guest.sh` (CI amd64 UEFI) | Installs Astra once, attaches two disposable disks; creates a RAID1 array, writes a marker, runs `raid save-config --yes`, validates the Astra managed block, rejects an invalid config, stops the cleanly assembled array and reboots with both members to verify boot assembly and data; boots with one member missing and verifies the documented behavior (array inactive with explicit `incomplete` log or already-degraded `[U_]` with failed-slot diagnostics); reboots after restoring the member and verifies the clean array and intact marker |
| QEMU GRUB recovery entry | `tests/qemu/grub-recovery.sh` + `grub-recovery-boot.py` (CI amd64 UEFI) | Installs once, boots normally and verifies systemd/cmdline/kernel/initrd/recovery entry/signed EFI files and prerequisite-missing generator behavior, arms `grub-reboot`, boots with fresh UEFI NVRAM into `init=/bin/bash`, verifies bash PID 1, cmdline (`init=/bin/bash`, `root=UUID=`), ext4 root rw, installed kernel/initramfs, writes a marker, powers off, then boots normally and verifies persisted marker, systemd PID 1, normal cmdline and consumed `next_entry` |
| QEMU Secure Boot | `tests/qemu/secureboot.sh` (CI amd64 UEFI + arm64 UEFI) and `encrypted-root.sh` with `ASTRA_SECUREBOOT=1` (amd64 `luks-lvm`) | Live ISO under enforced Secure Boot (`SecureBoot=1`) + live selftest; installer signed-chain verification; full installed validation under enforced Secure Boot with fresh Microsoft-keyed NVRAM; signed kernel package reinstall + GRUB update; post-update Secure Boot boot; corrupted-fallback negative test. Portable USB SB run included in both jobs. The amd64 encrypted-root job verifies signed-chain LUKS+LVM install and boot under OVMF Secure Boot enforcement with the initramfs unlock prompt |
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
17. `encrypted-root-arm64` — same `lvm`/`luks`/`luks-lvm` install+boot on
    disposable arm64 UEFI disks with AAVMF firmware (Secure Boot off).
18. `secureboot-encrypted-amd64` — signed-chain `luks-lvm` install+boot under
    OVMF Secure Boot enforcement with fresh Microsoft-keyed NVRAM, initramfs
    unlock, signed chain presence and encrypted-root checks.
19. `install-failure-amd64` — installer failure injection after nine stages
    plus preflight disk-too-small/missing-ESP failures, cleanup-state and
    existing-partition preservation assertions.
20. `recovery-storage-amd64` — advanced boot repair for `lvm`, `luks` and
    `luks-lvm` with separate `/boot`, crypttab damage, locked-LUKS no-key
    failure, signed-chain/initramfs verification and repaired boot checks.
21. `raid-persistence-amd64` — RAID1 `mdadm.conf` save/validate, boot assembly,
    missing-member behavior and restored-member recovery across reboots.
22. `qemu-arm64` — UEFI live boot/selftest/hwinfo, persistence, whole-disk and
    free-space installs + full installed validation, live benchmark.
23. `release-integrity` — verifies both architecture artifacts/checksums/
    buildinfo including `uefi_secure_boot=enabled`.
24. `release` — only on `v*` tags, depends on every validation job;
    publishes six artifacts (not exercised without a tag).

## Current status

_Cycle 8 validation evidence: product-code commit `c4d220c` passed the full CI
pipeline in run https://github.com/Mzarmehi1390/astra-os/actions/runs/52455051340
— 24 jobs passed, `Publish GitHub release` skipped as expected on a branch
push (no tag/release). The final documentation commit following it changed
documentation only; the same product code and tests were re-validated in CI._

_Cycle 8 completes cross-architecture storage integration and recovery:
standard ext4/LVM/LUKS/LUKS+LVM install+boot on arm64 UEFI as well as amd64,
Secure Boot with encrypted `luks-lvm` root on amd64, installer failure injection
and clean rollback across nine controlled stages plus preflight failures,
`astra-boot-repair` support for separate `/boot`, LVM, LUKS and LUKS+LVM
(including crypttab repair, locked-root key-file handling and initramfs content
verification), persistent managed-block RAID configuration and boot assembly
with missing-member behavior, structured read-only recovery reports, and TUI
storage mutation/recovery workflows with preview/confirmation and key-file-path
only LUKS handling. Evidence levels for Cycle 8: **implemented + unit-tested**
(all new shell helpers, installer stages, boot-repair paths, RAID assembler and
TUI helpers; Rust unit tests, shell syntax, config/security audits);
**QEMU-verified on amd64 UEFI with disposable disks** for the new installer
failure/rollback suite, advanced boot repair per layout, RAID persistence across
reboots, interactive TUI storage workflow, Secure Boot + encrypted `luks-lvm`
root, and all prior suites; **QEMU-verified on arm64 UEFI** for `lvm`, `luks`
and `luks-lvm` install+boot with normal AAVMF firmware (not Secure Boot) and
standard ext4 install/free; **built for both architectures**; and **not
physically verified**. arm64 Secure Boot combined with an encrypted root,
arm64 destructive CLI storage fixtures (partition/LVM/LUKS/RAID lifecycle),
arm64 advanced boot repair/RAID persistence, TPM/automatic trusted unlock and
physical storage/RAID hardware remain unverified. No release/tag was created._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / security audit / ShellCheck | Shared; Cycle 8 adds RAID config/parse helpers, boot-repair layout checks, installer failure stages/cleanup reporting, new QEMU script syntax, TUI advanced storage workflow tests, and new safety/secret assertions | n/a (shared) |
| Packages + ISO built with signed Secure Boot chain | Built with `uefi_secure_boot=enabled` (same 363 packages as Cycle 7; one added enabled oneshot `astra-raid-assemble.service`) | Built with `uefi_secure_boot=enabled`; same package/tooling availability (361 packages) |
| Live boot/selftest + live hwinfo machine/redaction | QEMU-verified BIOS + UEFI; live hwinfo check passed | QEMU-verified UEFI; live hwinfo check passed |
| Persistence across power cycle | QEMU-verified BIOS | QEMU-verified UEFI |
| NetworkManager/networkd | QEMU-verified live + installed on `e1000`; `astra-ctl network status/repair` and invalid-subcommand failure | Not exercised in QEMU (`-nic none`); installed check covers `astra-ctl network status` with NetworkManager active |
| Whole-disk/free-space install + installed validation | QEMU-verified; includes boot-status failure/recovery, user/group lifecycle, fstab storage failure/restore, dpkg lock repair, GRUB recovery entry assertions and interactive TUI storage workflow | QEMU-verified UEFI wipe/free; same installed validation (no network test on arm64) |
| Installer failure injection/rollback | QEMU-verified on amd64 UEFI: nine injected stages, cleanup state, temp-key removal, inactive LUKS/VG, preserved existing ESP/data partitions, preflight disk-too-small and missing-ESP failures | Not separately run (same installer packaged/built) |
| Storage safety/recovery fixtures | QEMU-verified on disposable `/dev/vdb`/loop disks: all operations listed in the storage-safety row above, recovery diagnostics and failure guards | Same code/packages built and unit-tested; destructive CLI storage QEMU fixture not separately run |
| Partition/LVM/LUKS/RAID/FS coverage | QEMU-verified: partition free/verify/resize/set-flag/set-type; LVM lifecycle/metadata/missing PV; LUKS keyslots/passphrase/header; RAID create/assemble/stop/degraded; ext2/3/xfs/btrfs mkfs/fsck; ext4/vfat corruption repair | Not covered in QEMU |
| LVM fixture preservation | QEMU-verified PV preservation + `storage lvm` status/activate/deactivate on fixture | Not covered in QEMU |
| RAID boot persistence/recovery | QEMU-verified: managed `mdadm.conf` save/validate, invalid-config rejection, boot assembly with both members, missing-member documented behavior (inactive with explicit incomplete log or degraded with failed-slot reporting), restored-member recovery, data marker verification, and `storage recover` reporting active/configured-inactive/degraded RAID arrays | Not separately run |
| LVM/encrypted root install + boot | QEMU-verified on amd64 UEFI for `lvm`, `luks` and `luks-lvm` (separate `/boot`, LVM-root boot and initramfs LUKS unlock prompt over serial, mapper/crypttab/LVM/health checks) | QEMU-verified on arm64 UEFI for `lvm`, `luks` and `luks-lvm` with normal AAVMF firmware (separate `/boot`, initramfs unlock, mapper/crypttab/LVM/health checks); Secure Boot + encrypted root not run |
| Portable USB | QEMU-verified install/fallback/persistence; host SHA-256 unchanged; Secure Boot variant | QEMU-verified install/fallback/persistence; Secure Boot variant under AAVMF |
| Existing Debian dual-boot | QEMU-verified real Debian fixture | Not covered |
| Windows-like fixture | QEMU-verified preservation (not real Windows/BitLocker) | Not covered |
| Secure Boot — live ISO | QEMU-verified under OVMF enforcement (`SecureBoot=1`, selftest) | QEMU-verified under AAVMF enforcement (`SecureBoot=1`, selftest) |
| Secure Boot — installed/portable/kernel update | QEMU-verified (signed chain, kernel package reinstall, negative test, portable SB); standard layout. Secure Boot + encrypted `luks-lvm` root QEMU-verified under OVMF with fresh Microsoft-keyed NVRAM, initramfs unlock and signed chain verification | QEMU-verified (signed arm64 chain, kernel reinstall, negative test, portable SB); encrypted-root Secure Boot not separately verified |
| Advanced storage boot repair | QEMU-verified on amd64 UEFI for `lvm`, `luks` and `luks-lvm`: separate `/boot` damage, crypttab damage/repair, locked-LUKS no-key failure, signed chain/initramfs verification, repaired boot; standard UEFI/BIOS recovery suites still pass with `--yes` | Not separately run (same boot-repair packaged/built); standard UEFI/BIOS boot repair tests are amd64 |
| UEFI bootloader recovery | QEMU-verified six standard scenarios + explicit root + wrong-root fail-safe, `chain=signed` asserted; plus Cycle 8 advanced layout suite | Not covered |
| BIOS bootloader recovery | QEMU-verified three scenarios including zeroed MBR/embedding area (standard layout) | n/a (UEFI only) |
| GRUB recovery entry boot selection | QEMU-verified standard layout; generator unit-tested with separate `/boot`; encrypted-root recovery entry boot not separately QEMU-tested | Generator unit-tested; boot selection not separately run |
| Interactive TUI storage workflows | QEMU-verified over serial: storage view, partition-create prompt invalid input rejection, Esc cancel, streamed read-only recovery job, unchanged disk table; Rust unit tests cover preview/confirm specs for partition/LVM/LUKS/RAID actions | Shared Rust/unit coverage; serial TUI storage workflow runs in amd64 installed test only |
| Recovery diagnostics | QEMU-verified read-only structured report (root layout, devices, safe operations, manual interventions, backup requirements, active/degraded/configured-inactive RAID) on clean/invalid-fstab systems, RAID persistence phases and failure tests | Shared code/unit tests; not separately exercised in arm64 QEMU |
| Benchmark semantics | Live: `boot_time_status=incomplete` + `unavailable` (never 0); installed: `complete` + positive numeric ms | Same |
| Release artifact integrity | Shared job verifies both architectures/checksums/buildinfo/`uefi_secure_boot=enabled` | Same |
| Security defaults + audit | Static audit, installer safeguards, redaction, key-file-only LUKS, APT verification, root lock, boot-repair/RAID/TUI secret and safety guards passed | Same shared |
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
  boot/BitLocker decryption is not claimed. Storage operations (partitions
  including resize/flags/type, LVM lifecycle/resizing/metadata/missing-PV, LUKS
  keyslots/header, RAID create/assemble/stop/degraded, ext2/3/xfs/btrfs
  mkfs/fsck, recovery diagnostics) are QEMU-verified on amd64 UEFI with
  disposable `/dev/vdb` and loop devices; installer failure injection, advanced
  boot repair and RAID persistence are QEMU-verified on amd64 UEFI; LVM-root and
  encrypted-root install+boot are QEMU-verified on amd64 and arm64 UEFI for
  `lvm`, `luks` and `luks-lvm` (arm64 with normal AAVMF firmware). Secure Boot
  combined with an encrypted root is QEMU-verified on amd64 for `luks-lvm` only;
  arm64 Secure Boot + encrypted root, arm64 destructive CLI storage fixtures,
  arm64 advanced boot repair/RAID persistence and physical storage hardware are
  not verified. `astra-boot-repair` supports standard, separate `/boot`, LVM,
  LUKS and LUKS+LVM layouts on amd64 UEFI recovery tests; arm64 boot repair is
  not separately run. BIOS dual-boot with a real second OS is not validated.
  TUI storage mutation/recovery workflows are covered by Rust unit tests and an
  interactive serial test of partition-create input validation, cancellation
  and a read-only recovery job; interactive execution of every destructive TUI
  LUKS/RAID/LVM confirmation is not separately serial-automated, but delegates
  to the same tested `astra-ctl` commands.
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
  been pushed). No tag or GitHub release was created in Cycles 1–8.
- The GRUB single-user recovery shell entry is generated by `update-grub`; its
  prerequisite handling and generator are unit-tested and checked inside
  installed QEMU. Cycle 6 adds QEMU boot selection via `grub-reboot`
  (`next_entry`), verification of `init=/bin/bash`, rw ext4 root, installed
  kernel/initramfs, persisted recovery marker, restored normal systemd boot,
  and consumed one-shot selection. It shares the signed GRUB/kernel chain used
  by the normal entry; Secure Boot still validates that chain when selected.
  The entry remains passwordless on the physical console.
- Cycle 6/7/8 `astra-ctl storage` and TUI storage actions are unit-tested and
  the CLI destructive/failure paths (including LVM/LUKS/RAID/filesystem/
  resize/recovery flows, installer failure injection and encrypted-root
  install/boot on amd64 and arm64) are exercised in disposable-disk QEMU
  suites; TUI keys are compiled/rendered/unit-tested, delegate to the same
  tested `astra-ctl` commands, and an installed serial test exercises the
  storage view, partition-create input rejection/cancel and a streamed recovery
  job. Physical storage media/drivers remain unverified.
- QEMU encrypted-root tests unlock through the initramfs serial prompt using a
  host-side mode-0600 key file and verify mapper/crypttab/LVM/health checks;
  they do not exercise physical TPM/HSM unlock, automatic trusted unlock,
  custom kernels, or arm64 Secure Boot + encrypted root. Secure Boot + encrypted
  `luks-lvm` is QEMU-verified on amd64 only.
- RAID boot assembly is a oneshot service operating only on the Astra managed
  block of `/etc/mdadm/mdadm.conf`, only when all configured members are
  visible. It does not force/start degraded arrays, auto-repair RAID metadata,
  or replace native `mdadm` monitoring; physical RAID controllers are
  unverified.
