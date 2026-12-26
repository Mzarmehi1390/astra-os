# Astra OS Hardware and Firmware Compatibility

This document separates what has been **verified in QEMU**, what has been
**verified on physical hardware**, and what is **expected but unverified**.
Nothing on physical hardware has been validated yet.

## Verification status

| Platform / firmware | Status | Evidence |
|---|---|---|
| amd64, BIOS (SeaBIOS) | Verified in QEMU | Live ISO boot/selftest, persistence across reboot, whole-disk and free-space installation, installed boot/login/validation, NetworkManager checks, benchmark |
| amd64, UEFI (OVMF, Secure Boot off) | Verified in QEMU | Live ISO boot/selftest, whole-disk and free-space installation, installed boot, portable USB install/boot via removable fallback with fresh NVRAM, dual-boot with a real second Debian OS, network checks, benchmark |
| arm64, UEFI (`qemu-system-aarch64 -machine virt -cpu cortex-a57`, AAVMF non-Secure-Boot) | Verified in QEMU | Live ISO boot/selftest, persistence across reboot, whole-disk and free-space installation, installed boot/login/validation, portable USB install/boot, benchmark (QEMU tests use `-nic none` for arm64; network configuration is not exercised there) |
| amd64 physical PCs | **Not verified** | No physical-hardware test has been run or recorded |
| arm64 physical boards | **Not verified** | No board-specific firmware, device tree or peripheral testing has been run |

### Expected but unverified

- Standard x86_64 PCs booting the amd64 ISO in BIOS/CSM or UEFI mode; UEFI
  systems with a normal GPT disk and FAT32 ESP.
- Installer target disks using AHCI SATA, NVMe, virtio-blk or USB mass storage
  (the block-device code paths are generic `lsblk`/`parted`/`blkid`, but only
  virtio-blk and USB mass storage have been exercised in QEMU).
- UEFI firmware that follows the UEFI removable-media boot path
  `\EFI\BOOT\BOOTX64.EFI` / `\EFI\BOOT\BOOTAA64.EFI`, which is what makes a
  portable USB installation boot on another computer with fresh NVRAM. Only
  OVMF and AAVMF have been tested.
- Generic arm64 UEFI systems (for example UEFI firmware on ARM servers or
  single-board computers). The image is built for generic arm64 with Debian's
  `arm64-efi` GRUB; no board-specific device trees, bootloaders, firmware
  blobs or kernel parameters are included.
- Real Ethernet/Wi-Fi hardware. The images include `network-manager`,
  `wpasupplicant` and common non-free firmware packages
  (`firmware-iwlwifi`, `firmware-atheros`, `firmware-brcm80211`,
  `firmware-realtek`, `firmware-linux-free`), but networking has only been
  verified with QEMU's emulated `e1000` NIC on amd64.

## Firmware and partition requirements

- **amd64**: BIOS/legacy boot uses a disk with an msdos partition table for
  free-space installs (whole-disk installs create it). UEFI boot requires a
  GPT disk with an existing FAT32 EFI System Partition (ESP, with the `esp`
  GPT type) for free-space installs; whole-disk UEFI installs create a 512 MiB
  ESP and format it.
- **arm64**: UEFI boot only. The installer refuses to run in BIOS/legacy mode
  on arm64. Free-space installs require a GPT disk with an existing ESP.
- **Secure Boot**: not supported or tested. All QEMU runs use firmware with
  Secure Boot disabled; see [SECURE-BOOT.md](SECURE-BOOT.md).
- **Portable USB**: UEFI installs write both an NVRAM boot entry and the
  removable fallback loader on the USB disk's ESP. Only the USB disk is
  modified; attached internal disks are verified unchanged by the portable
  test. Booting the USB disk on another machine with empty NVRAM relies on
  that machine's firmware honoring the removable fallback path.
- **Minimum resources**: 2 GiB RAM is used in all QEMU tests; the images are
  text-only (no X11/Wayland) and use roughly 1.3 GiB (amd64) / 1.7 GiB (arm64)
  of installed package size. The installer requires at least 3 GiB of free
  space for a new root filesystem (including the copied live system and a
  safety margin).

## Known limitations

- No physical hardware validation (boot, suspend/resume, Wi-Fi, audio,
  printing, GPU, real firmware quirks) has been recorded. QEMU results do not
  prove driver or firmware compatibility on real machines.
- QEMU arm64 tests use the generic `virt` machine with `cortex-a57` and
  AAVMF; real arm64 firmware/device trees may require additional setup.
- QEMU amd64 tests run under TCG unless KVM is available on the host; timings
  do not represent native hardware performance.
- Secure Boot is not part of the boot chain; unsigned GRUB/EFI binaries will
  not boot with Secure Boot enforcement enabled.
- BIOS free-space dual-boot installs support msdos partition tables only;
  UEFI free-space installs support GPT only.

## Test entry points

- Live boot: `tests/qemu/live-boot.sh <amd64|arm64> <bios|uefi>`
- Installation: `tests/qemu/install.sh <amd64|arm64> <bios|uefi> <wipe|free>`
- Portable USB: `tests/qemu/portable.sh <amd64|arm64>`
- Existing-OS dual-boot: `tests/qemu/dualboot.sh amd64 <disk.img>` (fixture
  built by `scripts/build-dualboot-os.sh`)
- Networking: `tests/qemu/network.sh amd64 bios`
- Benchmarks: `tests/qemu/benchmark.sh <amd64|arm64> <bios|uefi>`
