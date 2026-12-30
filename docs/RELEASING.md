# Astra OS Release Engineering and Release-Candidate Procedure

## Release-candidate status and evidence levels

A release candidate must state evidence honestly. The status matrix uses:
**Implemented**, **QEMU-verified**, **Physically verified**,
**Expected-unverified**, **Not implemented**.

| Area | Status | Evidence / limitation |
|---|---|---|
| amd64/arm64 packages and ISOs (live + installed userland, persistence, installer, TUI, PTY terminal, tools) | Implemented + QEMU-verified | Unit tests, amd64/arm64 builds and QEMU live/install/portable/dual-boot/LVM/Windows-like/recovery suites in CI |
| Secure Boot — amd64 installed + portable | Implemented + QEMU-verified | OVMF Secure Boot enforcement (`SecureBoot=1`), signed kernel package update, negative fallback test |
| Secure Boot — amd64 live ISO | Implemented + QEMU-verified | Signed live-build shim/GRUB chain booted under OVMF Secure Boot with live selftest |
| Secure Boot — arm64 installed + portable | Implemented + QEMU-verified | AAVMF Secure Boot enforcement, signed arm64 chain/kernel update, portable fallback, negative test |
| Secure Boot — arm64 live ISO | Implemented + QEMU-verified | Signed arm64 live-build shim/GRUB chain booted under AAVMF Secure Boot with live selftest |
| BIOS + UEFI installer, free/wipe modes, whole-disk safeguards | Implemented + QEMU-verified | Pre-write validation assertions, partition/data preservation, EFI preservation fixtures |
| Bootloader recovery — UEFI and BIOS | Implemented + QEMU-verified | UEFI: 6 injected failures + explicit `--root` + wrong-root negative test; advanced `lvm`/`luks`/`luks-lvm` separate-`/boot` damage, crypttab repair and locked-root no-key failure; dedicated negative boot-repair suite (wrong target/root, incomplete VG, malformed crypttab, wrong key/missing encrypted device, damaged config, interrupted/retry, unrelated-disk preservation, repaired boot) on amd64 and arm64 UEFI; BIOS: 3 injected failures; each repaired disk boots to login |
| Installer failure injection/rollback | Implemented + QEMU-verified (amd64 and arm64 UEFI) | Stage-injected failures for `standard`/`lvm`/`luks`/`luks-lvm`, logged-stage assertion, cleanup/state markers, temp-key/LUKS/VG rollback, preserved existing partitions and preflight failures on both architectures |
| Hardware diagnostics (`hwinfo`, `--machine`, redaction) | Implemented + QEMU-verified | Live and installed tests check machine keys, mode 0600, MAC redaction, required sections |
| Existing Debian dual-boot preservation | Implemented + QEMU-verified | Real Debian fixture; not physical Windows |
| Windows/BitLocker coexistence | Preservation only (fixture) | Windows-like GPT fixture; **not** real Windows/BitLocker functional verification |
| LVM/LUKS/RAID | LVM lifecycle/metadata, partition free/verify/resize/flags/type, LUKS keyslots/header, LVM-root/encrypted-root (`lvm`/`luks`/`luks-lvm`) install+boot, installer failure injection/rollback across layouts, advanced boot repair (including invalid crypttab, interrupted/repeated stress and backups), RAID create/assemble/stop/save-config/validate-config, config-corruption recovery, rebuild and boot persistence QEMU-verified; encrypted-root install+boot on amd64 and arm64 UEFI | LVM PV/VG/LV fixture preservation and `storage lvm` activation/deactivation tested; LVM-root and encrypted-root install+boot with separate `/boot` and initramfs unlock tested for `lvm`, `luks` and `luks-lvm` on amd64 and arm64; LUKS format/open/close/add-key/change-key/kill-slot/header backup/verify/restore tested; RAID lifecycle/degraded/rebuild tested on disposable loops and persistence across config-corruption/missing/restored-member reboots tested on disposable disks on amd64 and arm64; no Astra automated replace-member/hot-spare command |
| Storage safety/recovery | Implemented + QEMU-verified (amd64 and arm64 disposable disks) | fstab validation/atomic rollout/rollback, ext2/3/xfs/btrfs/vfat fsck/mkfs, partitions/GPT/MS-DOS, LUKS key privacy, LVM/LUKS/RAID lifecycle, structured read-only recovery diagnostics, swap, account DB backup/restore, missing-utility/interrupted/device-disappearance paths, installer failure-injection cleanup across layouts and preflight failures (amd64), advanced boot repair for `lvm`/`luks`/`luks-lvm` (amd64) and `luks-lvm` (arm64) |
| Interactive TUI storage workflows | Implemented + unit-tested + QEMU-verified (amd64 and arm64 UEFI) | Preview/confirm command specs for partition/LVM/LUKS/RAID operations, key-file-path-only LUKS handling, no passphrase in UI state; serial installed tests validate destructive create/resize/delete, LUKS, RAID and LVM confirmations/cancellations, invalid input, failed-job return, streamed recovery job, actual device state, transcript secret absence and unchanged disk after cancel; running background jobs are cancellable with Esc/Ctrl+C (process group termination) |
| Process/service/network/package/configuration management | Implemented + unit-tested + QEMU-verified (amd64 BIOS/UEFI and arm64 UEFI installed QEMU) | Process lifecycle (tree/filter/details/limits/nice/signals/terminate, verified rlimits), service lifecycle/failed diagnostics/cgroup limits (verified readback), NetworkManager profile static/DHCP/IPv6/DNS/route/backup/restore/rollback, package install/hold/unhold/purge/repos/validation/signature/cache/history/check/repair/lock guard, configuration verify/backup/restore/off-disk destination, and serial TUI workflows with job cancellation (process-group SIGTERM plus SIGKILL escalation); physical Wi-Fi association and real repository downloads remain unverified; safe service unit-file editing is not implemented |
| Encrypted backup and off-disk recovery | Implemented + QEMU-verified (separate virtual media, amd64 and arm64) | Optional AES-256-CBC/PBKDF2 config/network archive encryption with stdin-only passphrase, manifest kind/machine-id validation and `--allow-foreign`, destination permission/filesystem/free-space checks, private restore staging, pre-restore safety backup/rollback, wrong-passphrase/foreign/wrong-kind/destination failure tests; unencrypted by default, TUI backup unencrypted, physical media and remote destinations not implemented |
| GRUB recovery entry | Implemented + QEMU-verified (amd64 and arm64 UEFI) | `grub-reboot` next-entry selection, `init=/bin/bash`, rw ext4, installed kernel/initramfs, persisted marker and normal boot recovery; missing/restored recovery-generator checks; passwordless physical console documented; encrypted-root recovery selection not separately automated |
| Physical hardware compatibility | **Expected-unverified** | No physical machine tested; checklists/template in [HARDWARE-TESTING.md](HARDWARE-TESTING.md) |
| Disk encryption, firewall, custom Secure Boot signing | Partial | `luks`/`luks-lvm` installer layouts provide LUKS2 encrypted root with initramfs passphrase unlock (QEMU-verified on amd64 and arm64); Secure Boot + encrypted `luks-lvm` QEMU-verified on amd64 (OVMF) and arm64 (AAVMF); TPM2 automatic unlock evaluated but not implemented (manual passphrase only), firewall still not enabled, custom Secure Boot signing not implemented. Documented in [SECURITY.md](SECURITY.md) / [SECURE-BOOT.md](SECURE-BOOT.md) |
| Release publishing job | Implemented; not exercised automatically | Tag-triggered workflow waits for all validation jobs; no tag/release created by Cycles 4–11 |

The latest CI run and per-job evidence are recorded in
[TESTING.md](TESTING.md); benchmark methodology/results are in
[PERFORMANCE.md](PERFORMANCE.md); hardware compatibility rationale is in
[HARDWARE.md](HARDWARE.md). No tag or GitHub release is created by the
validation cycle itself.

## Artifacts

A release candidate consists of six files, all generated by the same commit
and workflow run:

- `dist/astra-os-<version>-amd64.iso`
- `dist/astra-os-<version>-amd64.iso.sha256`
- `dist/astra-os-<version>-amd64.buildinfo`
- `dist/astra-os-<version>-arm64.iso`
- `dist/astra-os-<version>-arm64.iso.sha256`
- `dist/astra-os-<version>-arm64.buildinfo`

`.buildinfo` records version, architecture, Debian suite, source commit,
`uefi_secure_boot=enabled`, ISO name, byte size, ISO SHA-256 and build time
(UTC). Test ISOs created by `scripts/make-test-iso.sh` are temporary CI
harness files and are never uploaded or published.

## Automated validation before publishing

`.github/workflows/ci.yml` builds both architectures and runs:

- unit tests (Rust, installer helper including `read_password_file`), shell
  syntax, config validation, security audit, ShellCheck;
- QEMU live boot/selftest (including live machine-readable hwinfo/redaction
  check), persistence, benchmark (with explicit boot-time completion status)
  and NetworkManager checks (amd64);
- whole-disk/free-space installations on BIOS/UEFI and full installed-system
  validation (amd64); UEFI live/persistence/install/benchmark (arm64);
- portable USB installation/boot on amd64 and arm64;
- real existing-OS dual-boot, Windows-like fixture dual-boot, LVM storage
  (fixture preservation + `storage lvm` activation), disposable-disk storage
  safety/recovery and TUI workflows (amd64 and arm64), GRUB recovery-entry
  boot selection (amd64 and arm64, including recovery-generator
  missing/restored checks), Secure Boot on amd64 **and arm64** (live ISO,
  installed, kernel update, portable fallback, negative fallback), UEFI and
  BIOS bootloader recovery, encrypted/LVM-root install+boot on amd64 and arm64
  (`lvm`, `luks`, `luks-lvm`), Secure Boot + encrypted `luks-lvm` on amd64 and
  arm64, installer failure injection/rollback across `standard`/`lvm`/`luks`/
  `luks-lvm` and preflight failures (amd64 **and arm64**), dedicated negative
  boot-repair scenarios (amd64 and arm64), encrypted/unencrypted config and
  network backup/restore on separate virtual backup media (amd64 and arm64),
  advanced storage boot repair (amd64 layouts + interrupted/repeated stress;
  arm64 `luks-lvm`), and RAID configuration persistence/corruption
  recovery/rebuild/normal/missing-member/restored-member boot behavior (amd64
  and arm64);
- `release-integrity` — downloads both ISO artifacts and runs
  `scripts/verify-release-artifacts.sh`, checking checksums, file sizes,
  buildinfo consistency with `VERSION`, source commit and
  `uefi_secure_boot=enabled`, and that no temporary/test artifacts are present.

The release job only runs for `v*` tags and depends on all validation jobs
including `release-integrity`. No tag is created automatically.

## Release-candidate checklist (manual, before tagging)

1. **Support and limitations**: confirm `README.md`, `HARDWARE.md`,
   `SECURE-BOOT.md`, `TESTING.md`, `PERFORMANCE.md`, `SECURITY.md`,
   `COMPLETENESS-AUDIT.md` and this document accurately describe what is
   implemented, QEMU-verified, physically verified, expected-unverified and not
   implemented. Never claim physical hardware validation without recorded
   physical results; never claim real Windows/BitLocker compatibility from
   fixtures; never claim LVM/LUKS/RAID or boot-repair/encrypted-root/backup
   management beyond the implemented and tested operations recorded in
   `TESTING.md` (including the verified amd64/arm64 Secure Boot + encrypted
   `luks-lvm` scope, arm64 installer-matrix/GRUB-recovery/negative-boot-repair/
   backup scope, unencrypted-by-default backups, unimplemented TPM2 and service
   unit-file editing, and pending physical validation); never claim Secure Boot
   for unsigned paths or TPM/automatic unlock.
2. **Install requirements**: minimum RAM/free space, GPT/msdos requirements,
   UEFI/BIOS modes, ESP reuse, live-source/mounted-disk restrictions and arm64
   generic-UEFI scope are stated.
3. **Data-loss warnings**: wipe/free explanation, whole-disk-only target,
   free-mode unchanged-layout pre-write revalidation, BitLocker recovery-key
   warning, LVM/LUKS/RAID preservation/management scope, storage operation
   data-loss risks (mkfs, partition delete, fsck --repair, LUKS format, swap
   file creation) and portable USB scope are present.
4. **Secure Boot limits**: record the exact per-architecture/per-artifact
   status from `SECURE-BOOT.md` (live ISO, installed, portable; unsigned
   dual-boot fallback when `/EFI/debian/grub.cfg` is preserved; no custom key
   signing; physical firmware unverified).
5. **Hardware status**: confirm physical validation remains explicitly
   unverified unless completed results are attached using
   `HARDWARE-TESTING.md`; list known incompatible hardware only with evidence.
6. **CI evidence**: ensure `main` is green at the candidate commit (unit,
   both ISO builds, all QEMU/portable/dual-boot/Windows-like/LVM/storage/
   GRUB-recovery-entry amd64+arm64/Secure Boot amd64+arm64/recovery/
   encrypted-root amd64 and arm64/Secure Boot encrypted/installer failure
   amd64 and arm64/negative boot-repair amd64 and arm64/encrypted backup media
   amd64 and arm64/advanced boot repair/RAID persistence/release-integrity
   jobs) and record the CI run URL and final commit SHA in
   `TESTING.md`/release notes.
7. **Build metadata and checksums**: confirm `VERSION` matches
   `astra-tui/Cargo.toml` and docs; download both architecture artifacts from
   the CI run into `dist/` and run:
   ```sh
   bash scripts/verify-release-artifacts.sh dist
   ```
   (`EXPECT_COMMIT=<short12> bash scripts/verify-release-artifacts.sh dist`
   verifies artifacts built from a specific commit.) Check `.buildinfo`
   includes `uefi_secure_boot=enabled` and the expected source commit.
8. **Recovery evidence**: confirm UEFI + BIOS recovery jobs passed, signed
   chain assertions passed, advanced boot repair for separate-`/boot`/LVM/LUKS/
   LUKS+LVM layouts passed, negative boot-repair scenarios on amd64 and arm64
   passed with explicit FAIL/FAIL-CLEANUP diagnostics and cleanup, encrypted
   backup/restore on separate media passed, GRUB single-user recovery-entry
   boot selection passed in QEMU on amd64 and arm64, and document manual
   recovery instructions
   (`astra-boot-repair --disk`/`--root --yes` with `--key-file` for LUKS,
   storage/fstab/account recovery, encrypted backup/restore with
   `--passphrase-stdin` and `--allow-foreign` disaster recovery,
   `storage raid save-config`/`validate-config`
   and boot-assembly behavior, Secure Boot disable fallback) in the release
   notes/user guide.
9. **Security review**: review `SECURITY.md` residual risks (coarse TUI root
   boundary, optional `--password` argv compatibility, no default encryption/
   firewall, upstream Debian Secure Boot keys, no formal pentest) and include
   applicable limitations in release notes.
10. **RC smoke boot**: when physical hardware is available, run the physical
    checklist on both architectures/at least one BIOS and one UEFI machine;
    otherwise keep physical validation marked pending. Perform release-candidate
    smoke boots of both ISOs in QEMU (live selftest, installed boot).
11. **Tagging and publication**: only with explicit maintainer approval create
    and push a `v<version>` tag. The workflow then publishes the six artifacts
    through GitHub Releases (`gh release create --generate-notes`). Do not
    create a tag or release from a validation cycle unless authorized.
12. **After publishing**: verify the release page contains both architectures
    and the checksums match the CI artifacts; update `TESTING.md` with the
    tag/run evidence.

## Safety properties

- No network calls or release publication occur on ordinary pushes.
- Release publication requires a tag and waits for every validation job,
  including the additional arm64 Secure Boot and BIOS recovery jobs.
- Artifact checksums are generated from the installed ISO file in the build
  directory and checked again before publication.
- Temporary test artifacts (`*test*`, `*.img`, fixture reports) are outside
  the published globs; `release-integrity` also rejects unexpected `astra-os-*`
  files in `dist/`.
- No Git tag or GitHub release was created during Cycles 1–11.
