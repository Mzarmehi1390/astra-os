# Astra OS Hardware and Firmware Compatibility

This document separates what has been **verified in QEMU**, what is
**implemented but unverified on physical hardware**, and what is
**expected** from upstream Debian packages/kernel drivers. Nothing on physical
hardware has been validated yet (Cycles 1–11 had no physical machine available).
Device or interface presence in a report is **not** proof of hardware support.

## Verification status

| Platform / firmware | Status | Evidence |
|---|---|---|
| amd64, BIOS (SeaBIOS) | QEMU-verified | Live ISO boot/selftest, persistence across reboot, whole-disk and free-space installation, installed boot/login/validation, NetworkManager checks, process/service/network-profile/package/configuration management CLI and TUI workflows with job cancellation, BIOS bootloader recovery scenarios, standardized benchmarks |
| amd64, UEFI (OVMF, Secure Boot off) | QEMU-verified | Live ISO boot/selftest, whole-disk and free-space installation, installed boot, portable USB install/boot via removable fallback with fresh NVRAM, real Debian OS dual-boot, Windows-like/BitLocker-style fixture preservation, LVM PV/VG/LV detection/preservation + `astra-ctl storage lvm` activation/deactivation on fixture, disposable-disk storage safety/recovery fixtures (fstab/fsck/mkfs for ext2/3/4/vfat/xfs/btrfs/swap, partitions including resize/flags/type with partition-table convergence regression, LVM lifecycle/metadata/missing-PV, LUKS keyslots/header, RAID create/assemble/stop/degraded/rebuild, recovery diagnostics, account DB), installer failure injection/rollback across all four layouts/stages and preflight failures, encrypted-root install+boot with initramfs unlock (`lvm`, `luks`, `luks-lvm`), advanced boot repair per layout (separate `/boot`, invalid crypttab, locked-LUKS failure, interrupted/repeated repair stress, backups and initramfs verification), dedicated negative boot-repair suite (wrong disk/root, incomplete VG, malformed crypttab, wrong key, damaged config, interrupted/retry, unrelated-disk preservation), separate-media encrypted config/network backup and restore, RAID persistence/config-corruption/rebuild/normal/missing-member/restored-member boot behavior, TUI destructive storage confirmations/cancellations and failed-job return, process/service/network-profile/package/config-recovery CLI and TUI workflows with cancellable background jobs and verified rlimit/cgroup limits, GRUB recovery-entry boot selection via `grub-reboot` with missing/restored generator checks, standard UEFI/BIOS bootloader recovery scenarios, network checks, benchmark |
| amd64, UEFI Secure Boot (OVMF secboot + Microsoft-keyed NVRAM) | QEMU-verified | **Live ISO** boots under Secure Boot enforcement (`SecureBoot=1`) and passes selftest; installed signed shim/GRUB/kernel chain boots with `SecureBoot=1`, full installed validation, signed kernel package reinstall/GRUB update and subsequent boot; portable USB fallback boot under Secure Boot; corrupted-fallback negative test; signed-chain encrypted `luks-lvm` root install+boot with initramfs unlock under Secure Boot enforcement. **Physical firmware unverified** |
| arm64, UEFI (`qemu-system-aarch64 -machine virt -cpu cortex-a57`, AAVMF) | QEMU-verified | Live ISO boot/selftest, persistence across reboot, whole-disk and free-space installation, installed boot/login/validation, portable USB install/boot, benchmark, `lvm`/`luks`/`luks-lvm` encrypted/LVM-root install+boot with separate `/boot` and initramfs unlock, disposable-disk storage safety/TUI workflows, advanced boot repair (`luks-lvm`), negative boot-repair suite, installer failure matrix (`standard`/`lvm`/`luks`/`luks-lvm` + preflight), GRUB recovery-entry boot selection with missing/restored generator checks, separate-media encrypted backup/restore, RAID persistence/config-corruption/rebuild/missing/restored-member recovery, process/service/network-profile/package/configuration management CLI and TUI workflows with job cancellation and verified rlimit/cgroup limits (Cycle 11). QEMU tests use `-nic none`; network not exercised |
| arm64, UEFI Secure Boot (AAVMF Microsoft-keyed NVRAM) | QEMU-verified | Live ISO and installed system boot under Secure Boot enforcement (`SecureBoot=1`) with Debian's signed arm64 shim/GRUB and signed kernel, full installed validation, signed kernel package reinstall/update, portable USB fallback boot and corrupted-fallback negative test; signed-chain encrypted `luks-lvm` root install+boot with initramfs unlock under AAVMF Secure Boot enforcement (Cycle 9). **Physical board firmware unverified** |
| amd64 physical PCs | Physically **not verified** | Use the kit in [HARDWARE-TESTING.md](HARDWARE-TESTING.md); no physical results recorded yet |
| arm64 physical boards | Physically **not verified** | No board-specific firmware, device tree or peripheral testing has been run |

Cycles 1–11 QEMU coverage is the executed evidence; the table's
"QEMU-verified" rows do not assert that a particular physical laptop, desktop,
NIC, Wi-Fi card, NVMe controller or arm64 board will work. Physical testing
remains pending for all rows.

## Firmware, kernel driver and firmware-package approach

Astra OS prefers mature Debian Stable packages, the stock Debian kernel and
upstream firmware packages. It does not ship replacement/out-of-tree NIC,
storage or input drivers. The image includes these non-free firmware packages
for concrete hardware classes:

| Hardware class | Kernel driver(s) (Debian kernel) | Firmware/user-space package | Reason / limits |
|---|---|---|---|
| Intel wired Ethernet | `e1000`, `e1000e`, `igb`, `igc` | none normally required | Stock kernel drivers; QEMU tested only with emulated `e1000` |
| Intel Wi-Fi | `iwlwifi` | `firmware-iwlwifi` (already present before Cycle 4) | Required for Intel wireless devices that request firmware; no physical Wi-Fi test |
| AMD wired Ethernet | `amd-xgbe`, `r8169` for Realtek designs, other stock drivers | `firmware-realtek` (already present) for Realtek PHYs/NICs | No AMD-specific replacement driver; physical NIC untested |
| Realtek Ethernet / Wi-Fi | `r8169`, `rtw88`, `rtw89`, `rtlwifi` | `firmware-realtek` (already present) | `r8169` often needs `rtl_nic` firmware; physical test still required |
| Qualcomm/Atheros Wi-Fi | `ath10k`, `ath11k`, `ath12k`, `ath9k` | `firmware-atheros` (already present) | Required by many ath10k/ath11k/ath12k devices |
| Broadcom Wi-Fi | `brcmfmac`, `brcmsmac` | `firmware-brcm80211` (already present) | Required for brcmfmac devices |
| MediaTek Wi-Fi/Ethernet/SoCs | `mt76`, `mt7915e`, `mt7921e`, `mt7922e`, `mt7925e` | **`firmware-mediatek` explicitly pinned in Cycle 4** | Concrete hardware class: MediaTek/Ralink Wi-Fi/Ethernet/SoC firmware (for example MT7921/MT7922 laptop Wi-Fi). Debian trixie package metadata: package 19,139.4 kB, installed 46,319.0 kB. live-build's automatic firmware-set inclusion already supplied firmware packages; the explicit package-list entry makes this requirement visible and testable. No physical Wi-Fi test |
| NVMe SSDs | `nvme` | none shipped; optional `nvme-cli` for health | Kernel generic driver; no NVMe hardware tested in QEMU (virtio-blk used) |
| SATA/AHCI | `ahci`, `libata` | none | Generic kernel path; only virtio-blk exercised in QEMU |
| USB storage/USB boot | `xhci_pci`, `usb_storage`, `uas` | none | USB mass storage tested in QEMU via xHCI; real firmware/USB quirks untested |
| Laptop keyboards / touchpads | `i8042`/`atkbd`, `hid`, `hid_multitouch`, `i2c_hid` (stock kernel) | none | Console keyboard input only; a touchpad is not a console pointer device. Enumeration is reported by hwinfo, functionality requires a physical input test |
| Disk health | optional `smartctl`/`nvme` | not shipped by default | `astra-ctl hwinfo` reports `tool_unavailable` unless installed; never claims health without tool output |
| Firmware updates | `fwupd` not shipped | optional operator install | Firmware flashing/updating is outside scope |

UEFI firmware varies widely in Secure Boot key databases, removable-media boot
order, efivarfs behavior and CSM/BIOS fallback. Only OVMF and AAVMF (with
Microsoft-keyed Secure Boot variables) were exercised; physical UEFI is
unverified.

### ARM64 board requirements

The arm64 image targets **generic UEFI arm64 systems** using Debian's
`arm64-efi` GRUB and Debian's generic arm64 kernel. It is not a board-specific
image:

- Firmware must provide UEFI boot and a standard EFI System Partition path
  (`\EFI\BOOT\BOOTAA64.EFI` for removable fallback).
- Board-specific U-Boot/SPI images, device trees, ACPI overrides, vendor
  firmware blobs and special bootloaders are **not included**.
- Some single-board computers need a board-specific UEFI/EDK2 port (or
  U-Boot's UEFI mode) to boot a generic arm64 ISO; that is outside this image
  and must be recorded as a board requirement/known limitation.
- QEMU `virt` with AAVMF (non-Secure-Boot and Microsoft-keyed Secure Boot) is
  the reference; no physical arm64 board was tested.

## Firmware and partition requirements

- **amd64**: BIOS/legacy boot uses an msdos partition table for free-space
  installs (whole-disk installs create it). UEFI boot requires a GPT disk with
  an existing FAT32 EFI System Partition (ESP, `esp` GPT type) for free-space
  installs; whole-disk UEFI installs create a 512 MiB ESP and format it.
- **arm64**: UEFI boot only. The installer refuses BIOS/legacy mode on arm64.
  Free-space installs require a GPT disk with an existing ESP.
- **Secure Boot**: both architectures ship Debian's signed shim and signed
  GRUB in the live ISO and installed/portable systems. QEMU tests enforce
  Secure Boot (`SecureBoot=1`) for live ISO, installed, kernel-package update
  and portable fallback on amd64/OVMF and arm64/AAVMF. Physical firmware and
  uncommon key databases remain unverified. In an existing Debian dual-boot
  whose `/EFI/debian/grub.cfg` is already present, Astra preserves it and uses
  its unsigned `EFI/astra` chain (does not boot with Secure Boot enforcement).
  See [SECURE-BOOT.md](SECURE-BOOT.md).
- **Windows/BitLocker**: a Windows-like GPT fixture (placeholder EFI files,
  MSR, simulated Windows volume, BitLocker-style raw partition) verified
  preservation only. Real Windows boot, real NTFS/BCD and real BitLocker
  volumes were not tested; keep recovery keys backed up before
  firmware/boot changes. See [USER-GUIDE.md](USER-GUIDE.md).
- **LVM/LUKS/RAID and encrypted root**: the installer supports `standard`,
  `lvm`, `luks` and `luks-lvm` layouts (the latter two require a passphrase at
  boot via the initramfs; separate unencrypted `/boot` and ESP are used). It
  also detects existing LVM physical volumes, LUKS and Linux RAID member
  partitions and preserves them in free-space installs. The image includes
  `lvm2`, `cryptsetup-bin`, `cryptsetup-initramfs`, `mdadm`, `xfsprogs` and
  `btrfs-progs`, with LVM/RAID monitoring services disabled and one lightweight
  oneshot `astra-raid-assemble.service` that only assembles configured managed
  arrays when all members are visible. `astra-ctl storage` provides partition
  resize/flags/type, LVM PV/VG/LV lifecycle and metadata backup/restore/
  missing-PV diagnostics, LUKS keyslot/passphrase/header backup/verify/restore/
  diagnostics, explicit RAID create/assemble/stop/diagnostics plus managed
  `mdadm.conf` save/validate, filesystem checks/repair for ext2/3/4, vfat, xfs
  and btrfs, structured read-only recovery diagnostics/preview (`storage
  recover`), and `astra-boot-repair` for standard, separate-`/boot`, LVM, LUKS
  and LUKS+LVM layouts, including boot-configuration backups and
  interrupted/repeated repair cleanup. QEMU verifies all of these on amd64 and
  arm64 disposable disks, verifies `lvm`/`luks`/`luks-lvm` installed boot with
  initramfs unlock on amd64 and arm64 UEFI, verifies Secure Boot + encrypted
  `luks-lvm` on amd64 (OVMF) and arm64 (AAVMF), and verifies installer
  failure/rollback (amd64 and arm64 failure matrices), advanced boot repair
  (all layouts amd64, `luks-lvm` arm64), the negative boot-repair suite
  (amd64 and arm64), separate-media encrypted backup/restore (amd64 and arm64)
  and RAID persistence/rebuild (amd64 and arm64). TPM2 automatic unlock was
  evaluated in Cycles 9 and 11 but not implemented (manual LUKS2 passphrase
  only; blockers in [COMPLETENESS-AUDIT.md](COMPLETENESS-AUDIT.md)). Real
  NVMe/SATA/USB controllers, physical RAID arrays, physical backup media,
  physical LUKS/TPM unlock, physical Secure Boot firmware and physical storage
  remain unverified. The installer's LVM fixture preservation test is
  amd64-QEMU-verified; destructive CLI storage fixtures run on amd64 and arm64.
- **Physical hardware validation**: use [HARDWARE-TESTING.md](HARDWARE-TESTING.md)
  and `astra-ctl hwinfo` / `astra-ctl hwinfo --machine`; no physical results
  exist yet.
- **Portable USB**: UEFI installs write both an NVRAM boot entry and the
  removable fallback loader on the USB disk's ESP. Only the USB disk is
  modified; attached internal disks are verified unchanged by the portable
  test. Booting the USB disk on another machine with empty NVRAM relies on
  that firmware honoring the removable fallback path (QEMU-verified only).
- **Minimum resources**: 2 GiB RAM is used in all QEMU tests; the images are
  text-only (no X11/Wayland). Cycle 4 pins `firmware-mediatek` explicitly in
  the package list; the measured package count/size stayed at the Cycle 3
  level because live-build's automatic firmware inclusion already included it
  (see [PERFORMANCE.md](PERFORMANCE.md)). The installer requires at least 3 GiB
  of free space for a new root filesystem (including the copied live system
  and a safety margin).

## Known limitations

- No physical hardware validation (boot, suspend/resume, Wi-Fi, audio,
  printing, GPU, real firmware quirks) has been recorded. QEMU results do not
  prove driver or firmware compatibility on real machines.
- Wi-Fi/Ethernet driver-firmware hints in hwinfo are hints only; if firmware
  is missing, install the matching Debian firmware package and re-test. No
  replacement drivers are provided.
- QEMU arm64 tests use generic `virt` + `cortex-a57` and AAVMF; real arm64
  boards need UEFI firmware and may need board-specific setup outside this
  image.
- QEMU amd64 tests run under TCG unless KVM is available on the host; timings
  do not represent native hardware performance.
- Secure Boot on physical firmware is unverified; existing Debian dual-boot
  with `/EFI/debian/grub.cfg` falls back to an unsigned chain; custom kernels
  must be signed by a trusted key to boot under enforcement.
- BIOS free-space dual-boot installs support msdos partition tables only;
  UEFI free-space installs support GPT only. Free-space mode now rejects a
  target disk with mounted partitions and aborts if the layout changed after
  planning.
- Disk health reporting requires optional tools not shipped in the image.
- Storage safety/recovery commands, installer failure/rollback (amd64 and
  arm64), advanced boot repair (all layouts amd64, `luks-lvm` arm64), the
  negative boot-repair suite (amd64 and arm64), RAID boot
  persistence/rebuild (amd64 and arm64), LVM/encrypted-root installation
  (amd64 and arm64) and separate-media encrypted backup/restore (amd64 and
  arm64 virtual disks) are QEMU-verified on disposable images; physical
  NVMe/SATA/USB controllers, physical backup media, physical RAID arrays,
  physical Secure Boot firmware and TPM/automatic LUKS unlock (evaluated, not
  implemented) remain unverified. `astra-boot-repair` handles separate `/boot`
  and LUKS/LVM/LUKS+LVM roots on amd64 UEFI QEMU, with arm64 `luks-lvm`
  coverage; Cycle 11 negative scenarios exercise incomplete-VG,
  missing-LUKS-device, malformed-crypttab, damaged-boot-config,
  wrong-target/root and interrupted/retry branches in live QEMU on both
  architectures. Native repair/format/resize operations remain data-loss
  risks.

## Test entry points

- Live boot: `tests/qemu/live-boot.sh <amd64|arm64> <bios|uefi>`
- Installation: `tests/qemu/install.sh <amd64|arm64> <bios|uefi> <wipe|free>`
- Portable USB: `tests/qemu/portable.sh <amd64|arm64>` (`SECUREBOOT=1` for SB)
- Existing-OS dual-boot: `tests/qemu/dualboot.sh amd64 <disk.img>`
- Windows-like fixture: `tests/qemu/windows-dualboot.sh amd64 <disk.img>`
- LVM fixture: `tests/qemu/lvm.sh amd64 <disk.img>`
- Storage safety/recovery, TUI workflows and LVM/LUKS/RAID/filesystem fixtures:
  `tests/qemu/storage.sh <amd64|arm64>`
- LVM/encrypted-root install+boot (`lvm`, `luks`, `luks-lvm`):
  `tests/qemu/encrypted-root.sh <amd64|arm64>`; Secure Boot + encrypted
  `luks-lvm` on amd64 or arm64:
  `ASTRA_SECUREBOOT=1 bash tests/qemu/encrypted-root.sh <amd64|arm64> luks-lvm`
- Installer failure injection/rollback:
  `tests/qemu/install-failure.sh <amd64|arm64> [standard|lvm|luks|luks-lvm]`
- Negative boot-repair integration:
  `tests/qemu/boot-repair-negative.sh <amd64|arm64>`
- Encrypted backup and off-disk recovery:
  `tests/qemu/backup-media.sh <amd64|arm64>`
- Advanced storage boot repair:
  `tests/qemu/recovery-storage.sh <amd64|arm64> [lvm|luks|luks-lvm]`
- RAID persistence/recovery: `tests/qemu/raid-persistence.sh <amd64|arm64>`
- GRUB recovery entry boot selection: `tests/qemu/grub-recovery.sh <amd64|arm64>`
- Secure Boot: `tests/qemu/secureboot.sh <amd64|arm64>`
- UEFI recovery: `tests/qemu/recovery.sh amd64`
- BIOS recovery: `tests/qemu/recovery-bios.sh amd64`
- Networking: `tests/qemu/network.sh amd64 bios`
- Benchmarks: `tests/qemu/benchmark.sh <amd64|arm64> <bios|uefi>`
