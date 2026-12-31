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
| Rust unit tests | `cargo test --manifest-path astra-tui/Cargo.toml` | Parsers, job streaming/stdin, **process-group job cancellation (SIGTERM plus group-present probe and SIGKILL escalation for stubborn grandchildren)**, TUI state/views, render of all modules/dialogs at 60×15/64×20/80×24/100×32/120×40, embedded PTY Bash integration, unexpected child exit detection/output drain, foreground-job close/reap, terminal benchmark, **Wi-Fi and user password stdin job (not argv/display)**, non-blocking package-search job completion, group/user input validation, admin/lock/unlock/DHCP/repair flows, storage swap/LUKS helpers, storage fsck/swap/fstab job specs and confirmations, advanced storage workflow specs/preview/validation (partition create/delete/resize, LVM PV/deactivate, LUKS open/close/format with key-file paths, RAID create/stop/detail/members), and Cycle 10 process tree/filter, saved-connection parsing, IPv6/DNS/connection/unit/package/host/signal/niceness/profile validators and process/service/network/package job specs |
| Syntax | `bash tests/check-syntax.sh` | `bash -n` for scripts/hooks/Astra tools (including `storage-lib.sh`, `raid-boot-assemble.sh` and storage/GRUB/recovery QEMU scripts), `sh -n` for profile and GRUB recovery generator |
| Config validation | `bash tests/config-validate.sh` | Versions, required files/docs, package policy (no X11/Wayland, `firmware-mediatek`, signed shim/GRUB lists, `lvm2`, `cryptsetup-bin`, `cryptsetup-initramfs`, `mdadm`, `xfsprogs`, `btrfs-progs`, `openssl`), boot cmdline, Secure Boot build metadata, installer pre-write/whole-disk/`--password-file`/`--storage-layout`/`--encryption-key-file`/crypttab/LUKS2/initramfs verification, failure-injection stage hooks and cleanup/state/recovery markers, hwinfo machine/redaction markers, boot-repair layout/confirmation/keyless-crypttab/initramfs/backup/signal markers, autotest actions (including install-fail/preflight-fail/damage-crypttab/boot-repair-luks/boot-repair-stress/boot-repair-negative), benchmark status, HTTPS/peer verification/sysctls, core/storage markers/dispatchers, RAID config save/validate/corruption/rebuild/boot-assembly unit/preset/hook wiring, LVM/RAID monitoring units disabled, TUI storage/LVM/LUKS/RAID/recovery/advanced workflows, TUI LUKS/RAID/LVM confirmation and failed-job serial checks, ARM64 parity jobs, installer failure layout matrix and QEMU test wiring (amd64 and arm64), and Cycle 10 system-lib process/service/network/package/config markers, guards, TUI integration hooks and QEMU system-test wiring; Cycle 11 assertions cover partition-table convergence helpers/regression markers, installer bounded settle and LVM retry/stage-log verification, arm64 failure-matrix/GRUB-recovery jobs, negative boot-repair action and markers, encrypted backup helpers/flags/manifest/destination checks, backup-media QEMU wiring and the completeness audit document |
| Security audit | `bash tests/security-audit.sh` | Command-specific NOPASSWD sudoers, root lock, HTTPS/APT signature + Verify-Peer/Host, hardening sysctls, no SSH/graphical stack, networkd/LVM/RAID monitoring units disabled, diagnostic redaction/no credential files/no shadow-hash copying, mode 0600, PTY privilege drop/SUDO scrub, Wi-Fi/user password stdin, installer password-file/pre-write/whole-disk/temporary encryption key mode, keyless crypttab, key-file-only LUKS operations/no key material in argv/output, LUKS key-file permission checks, LUKS/header/LVM metadata backup modes, partition/LVM/LUKS/RAID dependency and unknown-array guards, boot-repair ownership/key-file permission/keyless crypttab/confirmation/backups/interrupted-cleanup checks, RAID boot assembler no-secret/no-forced-degraded checks and incomplete-member guard, installer cleanup state reporting and temp-key cleanup assertion, TUI key-file-path-only/no-passphrase-state/transcript-secret checks, benchmark/recovery regression checks, last-admin/system-group/unlock/no-hash/lock guards, GRUB recovery no-password disclosure, no world-writable rootfs, release globs, and Cycle 10 process PID-1/root guards, confirmation guard, no nmcli secret-field requests, stdin-only Wi-Fi passwords, root-only 0600 network/config backup archives, destination/archive validation, restore rollback and process-group job isolation; Cycle 11 adds backup passphrase stdin-only/no-env/no-argv checks, manifest/foreign-system validation, destination permission/read-only/free-space probes, private restore staging, encrypted-backup verification markers, `openssl` package presence, boot-repair FAIL/FAIL-CLEANUP markers, negative-suite markers/scenarios, grandchild SIGKILL escalation checks, cgroup/rlimit verification and bounded `udevadm settle` checks |
| Installer helper unit tests | `bash tests/unit/test-installer.sh` | Username/hostname/password/fullname validation, `read_password_file`, partition paths, parted free-region/table and ESP partition parsing, required-space computation, storage-layout predicates, keyless crypttab rendering, key-file permission classification (0400/0600/0644/0666/empty/missing) |
| Core helper unit tests | `bash tests/unit/test-core.sh` | Name/group/fullname/password validation, permission bits, account metadata/shadow/userdb audits, fstab audit/render, filesystem checker/argument mapping, parted free-region/partition path, GRUB audit including separate-`/boot` recovery entries, flock lock detection, LVM name/mapper helpers, LUKS1/LUKS2 keyslot parsing, GPT/msdos partition type validation, `/proc/mdstat` healthy/degraded summaries |
| System-lib unit tests | `bash tests/unit/test-system.sh` | Process PID/signal/niceness validation and PID-1/self mutation guard, unit/package/connection/SSID/IPv4/IPv6-CIDR/DNS/hostname validation, backup destination rejection, DNS list normalization, backup passphrase validation, and duration-expression normalization (`500ms`, `1.5s`, raw microseconds; rejects `infinity`) |
| ShellCheck | `shellcheck -x …` (CI) | Shell errors in scripts, tests, hooks and Astra utilities (including `storage-lib.sh` and `system-lib.sh`) |
| QEMU live boot | `tests/qemu/live-boot.sh` (CI amd64 BIOS/UEFI, arm64 UEFI) | Real ISO boots; live `astra-ctl hwinfo --machine` mode-0600/format/redaction check passes; `astra-selftest` passes |
| QEMU persistence | `tests/qemu/persistence.sh` (CI) | `astra-persistence create`, marker write, power cycle, `verify` and identical token |
| QEMU network | `tests/qemu/network.sh` + installed checks (CI) | No active `systemd-networkd`, loopback, DHCP/DNS/default route, static IPv4 via `nmcli`, DHCP restore, NetworkManager restart recovery through `astra-ctl network repair`, `astra-ctl network status` and invalid-subcommand failure on amd64 `e1000`; installed checks verify DHCP/DNS/route, inactive networkd, `network status` PASS and non-root repair denial |
| QEMU install | `tests/qemu/install.sh` (CI amd64 BIOS/UEFI wipe/free, arm64 UEFI wipe/free) | Unattended install with `--password-file`, `Pre-write validation OK`, installed boot/login/selftest, unattended + serial interactive first-boot, `astra-ctl` health/logs/report/repair/hwinfo/storage/network/user (`USER-CHECK`, user/group create/lock/unlock/delete/guards), boot-status clean and transient failed-unit failure/recovery, invalid-fstab storage failure/restore, dpkg-lock repair failure/retry, GRUB recovery entry presence, no SSH port 22, `astra-bench` complete boot status, embedded PTY terminal/job control/F10 cleanup, Bash hand-off, interactive TUI storage workflow (partition-create input rejection, Esc cancel, failed-job return, streamed recovery job, unchanged disk table), and Cycle 10/11 system-management CLI/TUI suites: process list/tree/show/limits/zombies/orphans/diagnostics/nice/signals/terminate (TERM+KILL), disposable service start/show/journal/deps/boot-info/reload/stop/restart/enable/disable/mask/unmask/cgroup limits (memory/CPU readback verified)/failed diagnostics, package local install/show/deps/preview/hold/unhold/purge/list/search/repos/validate/signature/cache/history/check/repair/lock guard, NetworkManager profile create/modify static IPv4/DHCP/IPv6/DNS/routes/autoconnect/rename/delete/Wi-Fi profile/diagnostics/backup/restore/rollback, config verify/incomplete detection/backup/restore/off-disk tmpfs destination/validation, and serial-driven TUI process/service/network/package/maintenance/cancellation workflows |
| QEMU system management (Cycle 10) | `install.sh` + `installed-login.py` with `SYSTEM_MANAGEMENT_TESTS=1` (amd64 BIOS/UEFI and arm64 UEFI) | Process lifecycle and permission boundaries, service lifecycle and failed-service diagnostics, network profile/static/DHCP/IPv6/DNS/route/backup/restore, package install/remove/purge/hold/unhold/repositories/signature/cache/repair/lock guard, configuration completeness/backup/restore/off-disk destinations and TUI interactive operations with Esc job cancellation |
| QEMU installer failure injection | `tests/qemu/install-failure.sh` (CI `install-failure-amd64` (luks-lvm + preflight), `install-failure-matrix-amd64` standard/lvm/luks; `install-failure-arm64` (luks-lvm + preflight), `install-failure-matrix-arm64` standard/lvm/luks) | Free-space installs on disposable disks holding existing ESP/data partitions; injects every applicable stage per layout: `partition`, `filesystem`, `lvm`, `luks_format`, `luks_open`, `packages`, `initramfs`, `grub`, `final`; verifies `ASTRA-INSTALLER: FAILURE/CLEANUP/STATE/RECOVERY` lines plus that the injected failure stage was actually logged in `/var/log/astra-installer.log` (`installer_stage_mismatch` detection), no mounts or temp keys, inactive LUKS/VG, existing partitions and ESP/data markers unchanged, and recovery guidance stating unrelated partitions/boot entries were untouched; preflight failures (disk too small, missing ESP, encrypted free-space too small) leave the disk unchanged. Runs the same matrix on amd64 UEFI and arm64 UEFI with architecture-specific QEMU binaries/timeouts |
| QEMU portable USB | `tests/qemu/portable.sh` (CI amd64+arm64; `SECUREBOOT=1` amd64+arm64) | USB install with host disk attached (SHA-256 unchanged), fresh-NVRAM fallback boot, staged package/user/group/config/token persistence on a second host layout, pre-write validation, signed chain under Secure Boot |
| QEMU dual-boot (existing Debian) | `tests/qemu/dualboot.sh` (CI amd64 UEFI) | Real Debian OS disk fixture; free-space install preserves partitions/EFI files/fallback loader, GRUB detects Debian, installed Astra passes full validation, existing Debian still boots via preserved fallback loader |
| QEMU Windows-like dual-boot | `tests/qemu/windows-dualboot.sh` (CI amd64 UEFI) | Windows-like GPT fixture (`EFI/Microsoft/Boot` placeholders, MSR, simulated Windows volume, BitLocker-style raw partition); all partitions/ESP files/fallback/raw bytes preserved; installed Astra passes full validation. Placeholder fixture only; not real Windows/BitLocker boot/decryption |
| QEMU LVM storage | `tests/qemu/lvm.sh` (CI amd64 UEFI, `LVM_TESTS=1`) | ESP + LVM PV/VG/LV fixture; installer logs detection, preserves PV partition/raw bytes, creates separate plain ext4 root; installed Astra passes full validation; `astra-ctl storage lvm status/activate/deactivate` tested on the preserved VG/LV with `/dev/mapper` verification and missing/invalid target failures |
| QEMU storage safety | `tests/qemu/storage.sh` + `storage-guest.sh` (CI amd64 + arm64 UEFI, with TUI safety over `/dev/vdc`) | Disposable installed disk `/dev/vda` + blank 2 GiB `/dev/vdb` + 1 GiB `/dev/vdc` + loop images only. Tests storage status/recovery diagnostics, fstab invalid fixtures/atomic add/remove/restore/rollback, ext4/vfat corruption/repair and ext2/3/xfs/btrfs mkfs+clean check/repair on loop devices, GPT/MS-DOS partition list/free/verify/create/delete, set-flag/set-type, filesystem-aware resize shrink/grow (empty + ext4), **partition-table convergence regression (`partx -d` removing the kernel partition view three times; `partition verify` must converge and restore the `/dev/loopXp1` node)**, mounted/system-disk/holder guards, swap partition/file lifecycle, LVM PV/VG/LV create/extend/reduce/remove with filesystem resize, metadata backup/restore and missing-PV diagnostics on loop devices, LUKS2 dump/diagnose/add-key/change-key/kill-slot/header backup/verify/restore and key privacy/last-keyslot guards, RAID create/members/stop/explicit assemble/degraded diagnostics on loop devices, missing utilities/interrupted cleanup/device disappearance and account DB backup/tamper/force-guard/corrupt-current/restore/rollback workflows. TUI workflows driven over serial on `/dev/vdc` verify partition create/resize/delete, LUKS format/open/close, RAID create/stop and LVM PV creation/LV deactivation previews with confirm/cancel, invalid input/Esc cancel, failed-job modal and return to UI, real device state, transcript secret absence and unchanged disk after cancel |
| QEMU LVM/encrypted root | `tests/qemu/encrypted-root.sh` (CI amd64 UEFI + arm64 UEFI; both also `ASTRA_SECUREBOOT=1 luks-lvm`) | Installs `lvm`, `luks` and `luks-lvm` layouts unattended (encrypted layouts with a mode-0600 key file); verifies host partition layout (ESP 512 MiB, ext4 `/boot` 1024 MiB, root container/LVM partition); boots each installed system (unlocking LUKS2 through the initramfs prompt over serial for encrypted layouts); verifies root mapper (`cryptroot` or `astra-root`), separate `/boot`, no persisted key file, keyless crypttab/LUKS mapping (for `luks`/`luks-lvm`), LVM LV (for `lvm`/`luks-lvm`), `storage lvm`/`luks diagnose`, `storage fstab check`, `health` and `boot-status`. On amd64 (OVMF) and arm64 (AAVMF) `luks-lvm` with Secure Boot enforcement verifies `SecureBoot=1`, signed shim/GRUB presence and full unlock/boot checks with fresh Microsoft-keyed NVRAM. arm64 also runs all three layouts with normal AAVMF firmware (Secure Boot off) |
| QEMU advanced storage boot repair | `tests/qemu/recovery-storage.sh` (CI amd64 UEFI all layouts + arm64 UEFI `luks-lvm`) | Installs `lvm`, `luks` and `luks-lvm`; damages separate `/boot` (removes grub.cfg, kernel, initramfs); for `luks-lvm` replaces `/etc/crypttab` with an invalid entry; for `luks` first verifies no-key boot-repair of a locked root fails with `provide --key-file`; on `lvm` runs `boot-repair-stress` (TERM after mount, cleanup verification, two successful repeated repairs, backup checks, normal boot); repairs with `astra-boot-repair --yes` (key-file for LUKS), asserts `REPORT` layout, PASS line (`firmware=uefi chain=signed layout=... initramfs=verified`), crypttab state (`not-required`/`ok`/`repair` + rebuild marker), backup markers, then boots each repaired system (unlock prompt, installed encrypted-root checks and boot configuration backup files) |
| QEMU RAID persistence | `tests/qemu/raid-persistence.sh` + `raid-persistence-guest.sh` (CI amd64 + arm64 UEFI) | Installs Astra once, attaches two disposable disks; creates a RAID1 array, writes a marker, runs `raid save-config --yes`, validates the Astra managed block, rejects an invalid config, corrupts the managed UUID, verifies validation failure and backup restoration, verifies incomplete member-list rejection, stops and reassembles the array cleanly, reboots with both members to verify boot assembly and data, fails/removes a member, verifies degraded diagnostics and degraded-mode data mount, re-adds/rebuilds to clean `[UU]` and verifies data integrity, boots with one member missing and verifies the documented behavior (array inactive with explicit `incomplete` log or already-degraded `[U_]` with failed-slot diagnostics), reboots after restoring the member and verifies the clean array and intact marker |
| QEMU GRUB recovery entry | `tests/qemu/grub-recovery.sh` + `grub-recovery-boot.py` (CI `recovery-entry-amd64` and `recovery-entry-arm64`) | Installs once, boots normally and verifies systemd/cmdline/kernel/initrd/recovery entry/signed EFI files (`shimx64.efi`/`shimaa64.efi`, `grubx64.efi`/`grubaa64.efi`) and prerequisite-missing generator behavior (removing `/etc/grub.d/41_astra_recovery` and running `update-grub` must produce a valid grub.cfg without the recovery entry; restoring yields exactly one recovery entry), arms `grub-reboot`, boots with fresh UEFI NVRAM into `init=/bin/bash`, verifies bash PID 1, cmdline (`init=/bin/bash`, `root=UUID=`), ext4 root rw, installed kernel/initramfs, writes a marker, powers off, then boots normally and verifies persisted marker, systemd PID 1, normal cmdline and consumed `next_entry`. Runs on amd64 and arm64 UEFI; encrypted-root recovery selection and a dedicated Secure-Boot-enforced recovery-entry run are not separately automated (the entry shares the signed chain verified by Secure Boot jobs) |
| QEMU backup media and encrypted recovery | `tests/qemu/backup-media.sh` + `installed-login.py` (`BACKUP_MEDIA_TESTS=1`) (CI `backup-media-amd64`, `backup-media-arm64`) | Installs Astra on `/dev/vda`, attaches a separate ext4 backup disk `/dev/vdb` and an unrelated raw marker disk `/dev/vdc`. Verifies unencrypted and AES-256-CBC/PBKDF2 encrypted config and network backup/restore with stdin-only passphrase (never argv/logs/output/archives), wrong/missing passphrase failures, manifest kind/foreign-system rejection and `--allow-foreign` override, destination safety failures (world-writable directory, tiny tmpfs free space, read-only tmpfs), restore safety backup/rollback, unrelated `/dev/vdc` bytes preserved, and private temporary files. Uses disposable virtual disks only; physical external media is not claimed |
| QEMU negative boot-repair integration | `tests/qemu/boot-repair-negative.sh` + `boot-repair-negative` autotest action (CI `boot-repair-negative-amd64`, `boot-repair-negative-arm64`) | Installs a LUKS+LVM baseline (`luks-lvm`) and attaches unrelated + fixture disks; runs eight failure-focused scenarios: wrong target disk, wrong root partition, incomplete VG (second PV wiped), malformed crypttab repair with backup and second-attempt validation, wrong key/missing encrypted device, damaged boot config repair with backup, interrupted repair then retry, and unrelated-disk preservation. Asserts explicit `ASTRA-BOOT-REPAIR: FAIL`/`FAIL-CLEANUP` markers, rollback/backup markers, diagnosable state, no silent success, unrelated disk bytes preserved, and finally boots the repaired system with fresh NVRAM (`BOOT_CHECK_ONLY=1`, LUKS key file); expects `ASTRA-BOOT-REPAIR-NEGATIVE: PASS cases=8 failures=0` |
| QEMU Secure Boot | `tests/qemu/secureboot.sh` (CI amd64 UEFI + arm64 UEFI) and `encrypted-root.sh` with `ASTRA_SECUREBOOT=1` (amd64 + arm64 `luks-lvm`) | Live ISO under enforced Secure Boot (`SecureBoot=1`) + live selftest; installer signed-chain verification; full installed validation under enforced Secure Boot with fresh Microsoft-keyed NVRAM; signed kernel package reinstall + GRUB update; post-update Secure Boot boot; corrupted-fallback negative test. Portable USB SB run included in both jobs. The amd64 and arm64 encrypted-root jobs verify signed-chain LUKS+LVM install and boot under OVMF/AAVMF Secure Boot enforcement with the initramfs unlock prompt |
| QEMU UEFI recovery | `tests/qemu/recovery.sh` (CI amd64 UEFI) | Six boot failures (missing grub.cfg, invalid root UUID, broken initramfs reference, missing EFI loaders with explicit `--root /dev/vda2`, incomplete bootloader, missing kernel+initramfs); live `astra-boot-repair` repairs each, asserts `firmware=uefi chain=signed`, repaired disk boots to login under fresh NVRAM; wrong `--root` (ESP) fails safely with clear error and system still boots |
| QEMU BIOS recovery | `tests/qemu/recovery-bios.sh` (CI amd64 BIOS) | Three BIOS failures (missing grub.cfg, invalid root UUID, zeroed MBR/embedding area + removed /boot/grub); live `astra-boot-repair` restores `i386-pc` GRUB, asserts `firmware=bios chain=standard`; repaired disk boots to login |
| Release integrity | `scripts/verify-release-artifacts.sh` (CI `release-integrity`) | Both ISOs, checksums, buildinfo fields (version/commit/arch/suite/`uefi_secure_boot=enabled`/size/sha/UTC), rejects unexpected/test artifacts before tag release |
| QEMU benchmark | `tests/qemu/benchmark.sh` (CI amd64 BIOS, arm64 UEFI) + `installed-login.py` | Runs `astra-bench` in guest; requires standardized idle samples, active memory, terminal metrics and valid boot-time semantics (`boot_time_status=complete` + positive numeric `boot_time_ms` on installed; `incomplete`/`unavailable` + `unavailable` on live early autotest; never `0`) |

## CI pipeline (`.github/workflows/ci.yml`)

The workflow defines 37 jobs (36 validation/build jobs plus the tag-only
release job); the installer failure matrices expand to three check runs each
(amd64 and arm64), so a green branch push reports 40 validation checks passed
and the release check skipped.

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
    (fstab, fsck/mkfs for ext2/3/4/vfat/xfs/btrfs, swap, partitions/resize
    with partition-table convergence regression, LUKS keyslots/header, LVM
    lifecycle/metadata/missing-PV, RAID lifecycle/degraded, recovery
    diagnostics, failure paths) plus serial-driven TUI destructive
    confirmation/cancellation/LUKS/RAID/LVM/failed-job workflows.
15. `storage-arm64` — the same storage safety/recovery and TUI workflow suite
    on arm64 UEFI/AAVMF.
16. `recovery-entry-amd64` — GRUB recovery entry boot selection via
    `grub-reboot`, recovery-environment verification, persistence marker and
    normal boot verification.
17. `recovery-entry-arm64` — the same GRUB recovery entry boot selection and
    generator missing/restore checks on arm64 UEFI/AAVMF.
18. `encrypted-root-amd64` — LVM/LUKS/LUKS+LVM root install+boot on
    disposable UEFI disks for `lvm`, `luks` and `luks-lvm`, initramfs LUKS
    unlock over serial, mapper/crypttab/LVM/health verification.
19. `encrypted-root-arm64` — same `lvm`/`luks`/`luks-lvm` install+boot on
    disposable arm64 UEFI disks with AAVMF firmware (Secure Boot off).
20. `secureboot-encrypted-amd64` — signed-chain `luks-lvm` install+boot under
    OVMF Secure Boot enforcement with fresh Microsoft-keyed NVRAM, initramfs
    unlock, signed chain presence and encrypted-root checks.
21. `secureboot-encrypted-arm64` — the same signed-chain `luks-lvm` Secure Boot
    enforcement test under AAVMF with fresh Microsoft-keyed NVRAM.
22. `install-failure-amd64` — installer failure injection for the nine
    `luks-lvm` stages plus preflight disk-too-small/missing-ESP/encrypted
    free-space-too-small failures, cleanup-state, logged-stage and
    existing-partition preservation assertions.
23. `install-failure-matrix-amd64` — matrix over `standard`, `lvm` and `luks`
    layouts injecting each applicable stage and verifying clean rollback and
    preserved existing partitions.
24. `install-failure-arm64` — the nine-stage `luks-lvm` failure injection and
    preflight failures on arm64 UEFI.
25. `install-failure-matrix-arm64` — matrix over `standard`, `lvm` and `luks`
    layouts on arm64 UEFI.
26. `backup-media-amd64` — encrypted/unencrypted config and network backup and
    restore on separate ext4 backup media, stdin-only passphrase checks,
    manifest/foreign/kind validation and destination failure scenarios.
27. `backup-media-arm64` — the same separate-media encrypted backup/restore
    suite on arm64 UEFI.
28. `boot-repair-negative-amd64` — dedicated live-QEMU negative boot-repair
    suite (wrong disk/root, incomplete VG, malformed crypttab, wrong key,
    damaged config, interrupted/retry, unrelated-disk preservation, repaired
    boot).
29. `boot-repair-negative-arm64` — the same negative boot-repair suite on
    arm64 UEFI.
30. `recovery-storage-amd64` — advanced boot repair for `lvm`, `luks` and
    `luks-lvm` with separate `/boot`, invalid crypttab repair, locked-LUKS
    no-key failure, interrupted/repeated LVM repair stress with cleanup and
    backups, signed-chain/initramfs verification and repaired boot checks.
31. `recovery-storage-arm64` — advanced boot repair on arm64 UEFI for the
    representative `luks-lvm` layout (invalid crypttab, signed chain, backups,
    repaired boot).
32. `raid-persistence-amd64` — RAID1 `mdadm.conf` save/validate backup and
    corruption recovery, incomplete member-list guard, boot assembly, member
    failure/degraded data/re-add/rebuild, missing-member behavior and
    restored-member recovery across reboots.
33. `raid-persistence-arm64` — the same RAID persistence and degraded recovery
    suite on arm64 UEFI/AAVMF.
34. `qemu-arm64` — UEFI live boot/selftest/hwinfo, persistence, whole-disk and
    free-space installs + full installed validation, live benchmark.
35. `release-integrity` — verifies both architecture artifacts/checksums/
    buildinfo including `uefi_secure_boot=enabled`.
36. `release` — only on `v*` tags, depends on every validation job;
    publishes six artifacts (not exercised without a tag).

## Current status

_Cycle 11 validation evidence: the Cycle 11 code/test commit `972433a` passed
the full CI pipeline in run
https://github.com/Mzarmehi1390/astra-os/actions/runs/52857981687 — 40
validation checks passed and `Publish GitHub release` was skipped as expected
on a branch push (no tag, release or RC was created). All existing and new
jobs passed on this run, including the new `recovery-entry-amd64`/
`recovery-entry-arm64`, `install-failure-arm64`, `install-failure-matrix-arm64`
(three layouts), `backup-media-amd64`/`backup-media-arm64`,
`boot-repair-negative-amd64`/`boot-repair-negative-arm64` and the Cycle 11
unit/static checks; `QEMU installation tests (amd64)` (43m05s) and `QEMU
validation (arm64)` (36m54s) passed the expanded process/rlimit/cgroup and
TUI suites. Evidence levels: **implemented + unit/static-tested** (bounded
partition-table convergence with deterministic stale-view regression;
installer retry and logged-stage assertions; backup encryption/manifest/
destination helpers; passphrase/duration unit tests; grandchild SIGKILL
escalation in Rust unit tests; boot-repair failure/cleanup markers);
**QEMU-verified on amd64 (BIOS and UEFI) and arm64 UEFI** for the new
installer failure matrices, GRUB recovery-entry selection and missing/restored
generator checks, separate-media encrypted/unencrypted backup/restore and
destination/manifest failures, the dedicated negative boot-repair suite
(8 failure-focused cases plus repaired boot), partition convergence
regression, and verified rlimit/cgroup limits; **built for both
architectures**; **not verified:** physical hardware, physical external backup
media, physical Wi-Fi, TPM2 unlock (evaluated, explicitly unimplemented) and
safe service unit-file editing (not implemented). The measured Cycle 11
benchmark results are recorded in [PERFORMANCE.md](PERFORMANCE.md)._

_Cycle 10 validation evidence (previous baseline): the Cycle 10 code/test commit `2a12872` passed
unit/static validation, both ISO builds, the amd64 installed-system suite
(`QEMU installation tests (amd64)`, 41m32s, BIOS/UEFI wipe and free-space
installs with the Cycle 10 CLI/TUI tests and installed benchmarks) and the
arm64 installed-system suite (`QEMU validation (arm64)`, 29m54s, UEFI wipe and
free-space installs with the same suite and benchmarks), together with all
other amd64/arm64 QEMU validation jobs in run
https://github.com/Mzarmehi1390/astra-os/actions/runs/52788243410 (30 passed,
`Publish GitHub release` skipped on branch pushes; the unrelated pre-existing
`Installer failure matrix (lvm, amd64 UEFI)` stage-timing flake was re-run on
the documentation commit; no tag, release or RC was created).
Cycle 10 closes operational management gaps across process, service,
NetworkManager, package and configuration-recovery areas. Evidence levels:
**implemented + unit-tested** (`system-lib.sh` validation/parser helpers in
`tests/unit/test-system.sh`, Rust unit tests for process tree/filter,
saved-connection parsing, new validators and job specs, process-group job
cancellation, config/security assertion scripts); **QEMU-verified on amd64
(BIOS and UEFI) and arm64 UEFI installed systems** (`install.sh` runs with
`SYSTEM_MANAGEMENT_TESTS=1`) for process lifecycle/permission boundaries,
service lifecycle/failed-service diagnostics/cgroup limits, network profile
static IPv4/DHCP/IPv6/DNS/route lifecycle/backup/restore/rollback, package
local install/show/preview/hold/unhold/purge/repos/validate/signature/cache/
history/check/repair/lock guard, configuration verify/incomplete detection/
backup/restore/off-disk tmpfs destination/archive validation, and serial TUI
process/service/network/package/maintenance backup/Esc job-cancellation
workflows. **Not verified:** physical hardware, physical Wi-Fi association
(QEMU has wired NICs or `-nic none`; Wi-Fi profile creation and the stdin
password path are exercised/asserted without a radio), arm64 installer-failure
matrix and GRUB recovery-entry boot selection, live negative boot-repair
branches, TPM2 unlock (evaluated, not implemented), and physical off-disk
media beyond a tmpfs mount._

_Cycle 9 validation evidence (previous baseline): the Cycle 9 code/test commit
`6815dcb` passed the full CI pipeline in run
https://github.com/Mzarmehi1390/astra-os/actions/runs/52637865229 —
31 validation checks passed, `Publish GitHub release` skipped as expected on
a branch push (no tag/release). The `Portable USB installation and boot
(amd64)` job hit an unrelated QEMU USB-storage I/O hang in the installer's
partition step on its first attempt and passed on rerun within the same run.
The final Cycle 9 documentation commit following it changed documentation
only._

_Cycle 9 closes cross-architecture parity and recovery hardening gaps:
`storage.sh` now runs the full disposable-disk storage/TUI suite on arm64 as
well as amd64; `secureboot-encrypted-arm64` verifies signed-chain LUKS+LVM root
install+boot under AAVMF Secure Boot enforcement with fresh Microsoft-keyed
NVRAM; `recovery-storage.sh` runs on arm64 (`luks-lvm`) and on amd64 all
layouts with invalid crypttab repair, interrupted/repeated LVM repair stress,
`.astra-boot-repair.bak` backup verification on the booted system and TERM
cleanup; `raid-persistence.sh` runs on arm64 and covers config backup/corruption
recovery, incomplete member-list rejection, member failure/removal,
degraded-mode data mount, re-add/rebuild and post-rebuild data integrity;
installer failure injection covers `standard`, `lvm`, `luks` and `luks-lvm`
stage matrices plus encrypted free-space preflight failure; TUI serial tests
exercise partition/LUKS/RAID/LVM destructive confirmations and cancellations,
invalid input, failed-job return, actual device state and transcript secret
hygiene on both architectures. TPM2 automatic unlock was evaluated and
deliberately left unimplemented (manual LUKS2 passphrase remains the only
unlock mechanism). Evidence levels for Cycle 9: **implemented + unit-tested**
(boot-repair backups/traps, autotest layout/stress actions, RAID/TUI test
helpers, config/security assertions); **QEMU-verified on amd64 UEFI with
disposable disks** for storage/TUI destructive workflows, installer failure
matrix/preflight, all-layout boot repair + stress/backups, RAID
persistence/corruption/rebuild, encrypted/LVM roots and Secure Boot + encrypted
`luks-lvm`; **QEMU-verified on arm64 UEFI** for storage/TUI destructive
workflows, `luks-lvm` boot repair, RAID persistence/corruption/rebuild,
standard + `lvm`/`luks`/`luks-lvm` encrypted roots and Secure Boot + encrypted
`luks-lvm`; **built for both architectures**; and **not physically verified**.
Not covered: physical hardware/firmware, TPM2/PCR unlock (evaluated, not
implemented), arm64 installer failure matrix, arm64 GRUB recovery-entry boot
selection, live incomplete-VG/missing-LUKS-device boot-repair negative
scenarios, automated RAID replace-member/hot-spare, and in-UI cancellation of a
running TUI job (added in Cycle 10). No release/tag/RC was created._

| Area | amd64 | arm64 |
|---|---|---|
| Unit tests / static validation / security audit / ShellCheck | Shared; Cycle 9 adds boot-repair backup/signal/interrupted-cleanup assertions, installer layout matrix/preflight and TUI safety assertions, RAID incomplete-member/config/rebuild checks, arm64 job wiring and transcript secret-hygiene assertions | n/a (shared) |
| Packages + ISO built with signed Secure Boot chain | Built with `uefi_secure_boot=enabled`; Cycle 11 adds `openssl` explicitly to the package list (already present as a dependency; measured 363 packages / 1,452,713 KiB in the Cycle 11 benchmark; no new enabled unit or daemon) | Built with `uefi_secure_boot=enabled`; same package/tooling availability including `openssl` (measured 361 packages / 1,831,053 KiB in the Cycle 11 benchmark) |
| Live boot/selftest + live hwinfo machine/redaction | QEMU-verified BIOS + UEFI; live hwinfo check passed | QEMU-verified UEFI; live hwinfo check passed |
| Persistence across power cycle | QEMU-verified BIOS | QEMU-verified UEFI |
| NetworkManager/networkd | QEMU-verified live + installed on `e1000`; `astra-ctl network status/repair` and invalid-subcommand failure | Not exercised in QEMU (`-nic none`); installed check covers `astra-ctl network status` with NetworkManager active |
| Whole-disk/free-space install + installed validation | QEMU-verified; includes boot-status failure/recovery, user/group lifecycle, fstab storage failure/restore, dpkg lock repair, GRUB recovery entry assertions and interactive TUI storage workflow | QEMU-verified UEFI wipe/free; same installed validation (no network test on arm64) |
| Installer failure injection/rollback | QEMU-verified on amd64 UEFI (Cycles 8–10): all applicable injected stages for `standard`, `lvm`, `luks` and `luks-lvm`, cleanup state, temp-key removal, inactive LUKS/VG, preserved existing ESP/data partitions and recovery guidance; preflight disk-too-small, missing-ESP and encrypted free-space-too-small failures. Cycle 11 adds logged-stage verification (`installer_stage_mismatch`) and bounded partition readiness/LVM step retries | Cycle 11 adds the full installer failure matrix (`standard`, `lvm`, `luks`, `luks-lvm` + preflight) on arm64 UEFI (`install-failure-arm64`, `install-failure-matrix-arm64`) |
| Encrypted backup/off-disk recovery | Implemented + unit/static-tested + QEMU-verified in Cycle 11 (`backup-media-amd64`): optional AES-256-CBC/PBKDF2 encryption, stdin-only passphrases, manifest kind/machine-id checks, `--allow-foreign`, destination permission/filesystem/free-space/writability checks, atomic apply and pre-restore safety backup/rollback, separate ext4 backup media, unrelated disk preservation | QEMU-verified in Cycle 11 with the same suite on arm64 UEFI (`backup-media-arm64`); physical external media remains unverified |
| Storage safety/recovery fixtures | QEMU-verified on disposable `/dev/vdb`/`/dev/vdc`/loop disks: all operations listed in the storage-safety row above, recovery diagnostics, failure guards and TUI destructive confirmation/cancellation/LUKS/RAID/LVM workflows | QEMU-verified in Cycle 9 with the same disposable-disk suite and TUI workflows on arm64 UEFI |
| Partition/LVM/LUKS/RAID/FS coverage | QEMU-verified: partition free/verify/resize/set-flag/set-type; LVM lifecycle/metadata/missing PV; LUKS keyslots/passphrase/header; RAID create/assemble/stop/degraded; ext2/3/xfs/btrfs mkfs/fsck; ext4/vfat corruption repair | QEMU-verified in Cycle 9 (same disposable-disk/loop coverage on arm64 UEFI) |
| LVM fixture preservation | QEMU-verified PV preservation + `storage lvm` status/activate/deactivate on fixture | Not covered in QEMU |
| RAID boot persistence/recovery | QEMU-verified in Cycle 9: managed `mdadm.conf` save/validate, invalid-config rejection, config corruption/backup restoration, incomplete member-list guard, boot assembly with both members, member fail/remove degraded diagnostics and degraded-mode data, re-add/rebuild to clean `[UU]` and data integrity, missing-member documented behavior (inactive with explicit incomplete log or degraded with failed-slot reporting), restored-member recovery, data marker verification, and `storage recover` reporting active/configured-inactive/degraded RAID arrays | QEMU-verified in Cycle 9 (same RAID persistence/config-corruption/rebuild suite on arm64 UEFI) |
| LVM/encrypted root install + boot | QEMU-verified on amd64 UEFI for `lvm`, `luks` and `luks-lvm` (separate `/boot`, LVM-root boot and initramfs LUKS unlock prompt over serial, mapper/crypttab/LVM/health checks); signed-chain `luks-lvm` also under OVMF Secure Boot enforcement | QEMU-verified on arm64 UEFI for `lvm`, `luks` and `luks-lvm` with normal AAVMF firmware; signed-chain `luks-lvm` also QEMU-verified under AAVMF Secure Boot enforcement (Cycle 9) |
| Portable USB | QEMU-verified install/fallback/persistence; host SHA-256 unchanged; Secure Boot variant | QEMU-verified install/fallback/persistence; Secure Boot variant under AAVMF |
| Existing Debian dual-boot | QEMU-verified real Debian fixture | Not covered |
| Windows-like fixture | QEMU-verified preservation (not real Windows/BitLocker) | Not covered |
| Secure Boot — live ISO | QEMU-verified under OVMF enforcement (`SecureBoot=1`, selftest) | QEMU-verified under AAVMF enforcement (`SecureBoot=1`, selftest) |
| Secure Boot — installed/portable/kernel update | QEMU-verified (signed chain, kernel package reinstall, negative test, portable SB); standard layout. Secure Boot + encrypted `luks-lvm` root QEMU-verified under OVMF with fresh Microsoft-keyed NVRAM, initramfs unlock and signed chain verification | QEMU-verified (signed arm64 chain, kernel reinstall, negative test, portable SB); Secure Boot + encrypted `luks-lvm` root QEMU-verified under AAVMF with fresh Microsoft-keyed NVRAM, initramfs unlock and signed chain verification (Cycle 9) |
| Advanced storage boot repair | QEMU-verified on amd64 UEFI for `lvm`, `luks` and `luks-lvm`: separate `/boot` damage, invalid crypttab repair with backup, locked-LUKS no-key failure, interrupted/repeated LVM repair stress with cleanup and backups, signed chain/initramfs verification, repaired boot and backup files; standard UEFI/BIOS recovery suites still pass with `--yes`. Cycle 11 adds the dedicated negative suite (`boot-repair-negative-amd64`): wrong target disk/root, incomplete VG, malformed crypttab, wrong key/missing encrypted device, damaged config, interrupted/retry, unrelated-disk preservation, explicit FAIL/FAIL-CLEANUP markers and repaired boot | QEMU-verified on arm64 UEFI in Cycle 9 for `luks-lvm` (separate `/boot` damage, invalid crypttab, signed chain, backups, repaired boot); Cycle 11 adds the same dedicated negative boot-repair suite (`boot-repair-negative-arm64`); all-layout positive stress/negative matrix remains amd64 |
| UEFI bootloader recovery | QEMU-verified six standard scenarios + explicit root + wrong-root fail-safe, `chain=signed` asserted; plus Cycle 8 advanced layout suite | Not covered |
| BIOS bootloader recovery | QEMU-verified three scenarios including zeroed MBR/embedding area (standard layout) | n/a (UEFI only) |
| GRUB recovery entry boot selection | QEMU-verified standard layout; Cycle 11 verifies signed shim/GRUB file names and missing/restored recovery-generator behavior; encrypted-root recovery entry boot not separately QEMU-tested | QEMU-verified in Cycle 11 with the same recovery-entry selection and generator checks on arm64 UEFI/AAVMF; encrypted-root recovery selection not separately automated |
| Interactive TUI storage workflows | QEMU-verified over serial in Cycle 9: partition create/resize/delete, LUKS format/open/close, RAID create/stop and LVM PV creation/LV deactivation previews with confirm/cancel, invalid input/Esc cancel, failed-job modal and return to UI, streamed read-only recovery job, actual device-state verification, transcript secret absence and unchanged disk after cancel; Rust unit tests cover preview/confirm specs | QEMU-verified over serial in Cycle 9 with the same TUI destructive workflows on arm64 UEFI |
| Process management (Cycle 10) | Implemented + unit-tested + QEMU-verified on amd64 BIOS/UEFI installed systems: `/proc`/`ps` listing/search/tree/show/details/limits/zombies/orphans/diagnostics, graceful and forced termination, signals, niceness, rlimit changes verified against `/proc/<pid>/limits` (nofile/nproc), PID-1/self/root guards, TUI process view with filter/tree/details/nice/signal/diagnostics/kill | QEMU-verified on arm64 UEFI installed systems with the same CLI/TUI process suite (no architecture-specific code) |
| Service management (Cycle 10) | Implemented + unit-tested + QEMU-verified on amd64 BIOS/UEFI: list/filter/show/deps/boot-info/journal/failed diagnostics, start/stop/restart/reload/enable/disable/mask/unmask confirmations, systemd cgroup property limits (memory/CPU readback verified, invalid/zero quota rejected), failed-service exit-status recovery, TUI service actions and diagnostics | QEMU-verified on arm64 UEFI installed systems with the same service CLI/TUI suite |
| Network management (Cycle 10) | Implemented + unit-tested + QEMU-verified on amd64 (e1000 DHCP) for profile create/show/modify static IPv4/DHCP/IPv6/DNS/routes/autoconnect/rename/delete, active-connection DHCP reapply, diagnostics, Wi-Fi profile creation, backup/restore validation/rollback and CLI/TUI connection management | QEMU-verified on arm64 UEFI (`-nic none`) for profile/diagnostic/backup/restore/TUI workflows; live active DHCP reapply and physical Wi-Fi association are not exercised on arm64 |
| Package management (Cycle 10) | Implemented + unit-tested + QEMU-verified on amd64 BIOS/UEFI: list/search/show/deps/preview/local install/hold/unhold/purge/repos/validate/signature/cache/history/check/repair and package-lock guard, TUI hold/unhold/purge; repository package downloads and physical media are not exercised offline | QEMU-verified on arm64 UEFI with the same offline package lifecycle/lock/TUI suite (no repository network on arm64 QEMU) |
| Recovery and configuration backup (Cycle 10) | Implemented + unit-tested + QEMU-verified on amd64 BIOS/UEFI: configuration verify/incomplete detection, mode-0600 config backup/restore on default and tmpfs off-disk destination, archive validation, rollback/safety backups, network backup/restore, TUI job cancellation (Esc) with process-group cleanup and cancellation result, maintenance backup/verify jobs. Cycle 11 adds optional encrypted backups, archive manifest/kind/foreign-system checks, destination safety checks, private restore staging and separate-media QEMU verification | QEMU-verified on arm64 UEFI with the same configuration/network recovery and TUI cancellation workflows, plus the Cycle 11 separate-media encrypted backup suite |
| Recovery diagnostics | QEMU-verified read-only structured report (root layout, devices, safe operations, manual interventions, backup requirements, active/degraded/configured-inactive RAID) on clean/invalid-fstab systems, RAID persistence phases and failure tests | Shared code/unit tests + storage/RAID QEMU suites now run on arm64 UEFI |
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
  amd64 and arm64 including an encrypted `luks-lvm` root; physical firmware key
  databases/acceptance are unverified. Existing `/EFI/debian/grub.cfg`
  dual-boot preservation falls back to an unsigned chain. Custom kernels need
  Debian/firmware-trusted signing.
- The real existing-OS dual-boot test covers amd64 UEFI with a Debian second
  OS. Windows/BitLocker fixtures are preservation-only; real Windows
  boot/BitLocker decryption is not claimed. Storage operations (partitions
  including resize/flags/type, LVM lifecycle/resizing/metadata/missing-PV, LUKS
  keyslots/header, RAID create/assemble/stop/degraded, ext2/3/xfs/btrfs
  mkfs/fsck, recovery diagnostics, TUI destructive workflows) are QEMU-verified
  on amd64 and arm64 UEFI with disposable `/dev/vdb`/`/dev/vdc` and loop
  devices. Installer failure injection across all four layouts is
  QEMU-verified on amd64 UEFI; advanced boot repair is verified on amd64 for
  all layouts and on arm64 for `luks-lvm`; RAID persistence, config-corruption
  recovery and member rebuild are verified on amd64 and arm64. LVM-root and
  encrypted-root install+boot are QEMU-verified on amd64 and arm64 for `lvm`,
  `luks` and `luks-lvm`, and Secure Boot with an encrypted `luks-lvm` root is
  QEMU-verified on both amd64 and arm64 with fresh Microsoft-keyed NVRAM. Not
  verified: physical storage/firmware hardware, TPM2/PCR unlock (evaluated but
  not implemented; Cycle 11 re-evaluated with explicit blockers in
  [COMPLETENESS-AUDIT.md](COMPLETENESS-AUDIT.md)), and BIOS dual-boot with a
  real second OS. Cycle 11's dedicated negative boot-repair QEMU suite
  (`boot-repair-negative-amd64`/`-arm64`) now exercises incomplete-VG,
  wrong-key/missing-LUKS-device, malformed-crypttab, damaged-boot-config,
  wrong-target/root, interrupted/retry and unrelated-disk-preservation branches
  live on disposable LUKS+LVM installations; unit/static checks remain for the
  positive/self-check helpers. TUI destructive confirmations/cancellations, invalid input, failed-job display, LUKS/RAID/LVM
  jobs and secret hygiene are serial-tested; Cycle 10 adds interactive TUI
  cancellation of a running background job (process group SIGTERM plus
  group-present probe and SIGKILL fallback for stubborn grandchildren) and TUI
  process/service/network/package/maintenance workflows. Process, service,
  network-profile, package and configuration-recovery CLI/TUI checks are
  QEMU-verified on amd64 and arm64 installed systems, with Cycle 11 rlimit and
  cgroup readback verification; physical Wi-Fi association, physical off-disk
  media and real package downloads are not exercised in the no-network/offline
  QEMU matrix.
- Portable USB validation is QEMU USB mass storage with OVMF/AAVMF, fresh NVRAM
  on every boot and two simulated host layouts; physical USB firmware behavior
  is not validated.
- Network validation uses QEMU's user-mode `e1000` NIC on amd64; Wi-Fi, real
  NICs and arm64 networking are not exercised live in QEMU (arm64 uses
  `-nic none`). Cycle 10 network profile lifecycle (create/modify/static IPv4/
  DHCP/IPv6/DNS/routes/rename/delete), Wi-Fi profile creation, backup/restore
  validation/rollback and diagnostics are QEMU-verified without a radio;
  physical Wi-Fi association and real wireless drivers remain unverified.
- Configuration and network backups are mode-0600 root-only tar archives on the
  selected filesystem; Cycle 10 verified off-disk backup to a mounted tmpfs
  destination and Cycle 11 adds optional AES-256-CBC/PBKDF2 archive encryption
  (stdin-only passphrase, not encrypted by default), archive manifest
  kind/machine-id checks, destination permission/filesystem/free-space/writability
  validation, private restore staging and separate-media QEMU coverage
  (`backup-media-amd64`/`-arm64`). The TUI backup action still creates
  unencrypted backups; encryption is CLI-only (`--encrypt --passphrase-stdin`).
  Physical external media behavior, remote/cloud destinations and mandatory
  encryption are not implemented or claimed. Restoring an old backup
  overwrites managed configuration paths (a pre-restore safety backup is kept)
  and does not roll back packages or unrelated files. Package operations in
  QEMU are offline/local; repository network downloads are exercised only by
  the installed-kernel update path in Secure Boot jobs.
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
  been pushed). No tag or GitHub release was created in Cycles 1–11.
- The GRUB single-user recovery shell entry is generated by `update-grub`; its
  prerequisite handling and generator are unit-tested and checked inside
  installed QEMU. Cycle 6 adds QEMU boot selection via `grub-reboot`
  (`next_entry`), verification of `init=/bin/bash`, rw ext4 root, installed
  kernel/initramfs, persisted recovery marker, restored normal systemd boot,
  and consumed one-shot selection. It shares the signed GRUB/kernel chain used
  by the normal entry; Secure Boot still validates that chain when selected.
  Cycle 11 runs the selection test on both amd64 and arm64 UEFI, verifies
  architecture-specific signed `shim`/`grub` EFI file names, and checks that
  removing `/etc/grub.d/41_astra_recovery` plus `update-grub` produces a valid
  grub.cfg without the recovery entry while restoring it yields exactly one.
  Encrypted-root recovery-entry selection and a dedicated Secure-Boot-enforced
  recovery-entry boot are not separately automated in QEMU. The entry remains
  passwordless on the physical console.
- Cycle 6/7/8/9/10/11 `astra-ctl storage`, `process`, `service`, `network`,
  `package`, `config` and TUI actions are unit-tested and the CLI
  destructive/failure paths (including LVM/LUKS/RAID/filesystem/resize/recovery
  flows, installer failure injection across layouts, encrypted-root install/boot,
  process/service/network/package/configuration workflows and TUI destructive
  confirmations on amd64 and arm64) are exercised in QEMU suites. Cycle 11 adds
  partition-table convergence and delayed-discovery regression coverage,
  encrypted backup/restore on separate media, the dedicated negative
  boot-repair suite, process-group SIGKILL escalation and verified rlimit/cgroup
  limits. TUI keys are compiled/rendered/unit-tested, delegate to the same
  tested `astra-ctl` commands, and serial tests exercise create/resize/delete,
  LUKS, RAID and LVM confirmations/cancellations, invalid input, failed-job
  return, streamed recovery output,
  process/service/network/package/maintenance workflows, job cancellation and
  transcript secret hygiene. Physical storage media/drivers remain unverified.
- QEMU encrypted-root tests unlock through the initramfs serial prompt using a
  host-side mode-0600 key file and verify mapper/crypttab/LVM/health checks;
  they do not exercise physical TPM/HSM unlock, automatic trusted unlock or
  custom kernels. TPM2 automatic unlock (including PCR policy, recovery keys,
  firmware-change re-enrollment and QEMU swtpm/AAVMF/OVMF feasibility) was
  evaluated in Cycles 9 and 11 and deliberately left unimplemented/opt-in-only
  (see SECURITY.md and COMPLETENESS-AUDIT.md). Secure Boot + encrypted
  `luks-lvm` is QEMU-verified on amd64 and arm64 with fresh Microsoft-keyed
  NVRAM.
- RAID boot assembly is a oneshot service operating only on the Astra managed
  block of `/etc/mdadm/mdadm.conf`, only when all configured members are
  visible. It does not force/start degraded arrays, auto-repair RAID metadata,
  replace members or replace native `mdadm` monitoring. Member fail/remove,
  degraded-mode data mount, re-add/rebuild and post-rebuild data integrity are
  QEMU-tested with native `mdadm --manage`; there is no Astra `replace-member`
  or hot-spare command. Config backups live on the same disk. Physical RAID
  controllers are unverified.
