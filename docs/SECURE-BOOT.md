# Astra OS Secure Boot Status

## Summary (Cycle 4)

Secure Boot uses **upstream Debian signed components only**: the
Microsoft-signed Debian shim (`shim-signed`), Debian-signed GRUB
(`grub-efi-amd64-signed` / `grub-efi-arm64-signed`) and Debian-signed kernel
packages. No custom keys, no MOK enrollment and no replacement bootloader are
required on standard firmware that trusts the Microsoft UEFI CA and Debian's
signed chain.

| Platform / artifact | Status | Evidence / limitation |
|---|---|---|
| amd64 installed UEFI | **QEMU-verified** | Installed system boots under OVMF Secure Boot with fresh Microsoft-keyed NVRAM (`SecureBoot=1`), full installed validation, signed Debian kernel package reinstall + GRUB update and subsequent Secure Boot boot, negative corrupted-fallback test |
| amd64 live ISO | **QEMU-verified** (Cycle 4) | Live ISO built with signed shim + signed GRUB; booted under OVMF Secure Boot enforcement with fresh Microsoft-keyed NVRAM, `SecureBoot=1`, and full live `astra-selftest` passed |
| amd64 portable USB | **QEMU-verified** | Same signed chain and removable fallback loader; boots under Secure Boot with fresh NVRAM and preserved persistence |
| arm64 installed UEFI | **QEMU-verified** (Cycle 4) | Installed system boots under AAVMF Secure Boot with fresh Microsoft-keyed NVRAM (`SecureBoot=1`), full installed validation, signed Debian arm64 kernel package reinstall + GRUB update and subsequent boot, negative test |
| arm64 live ISO | **QEMU-verified** (Cycle 4) | Live ISO built with `shimaa64.efi.signed` + signed arm64 GRUB; boots under AAVMF Secure Boot enforcement (`SecureBoot=1`) and passes live selftest |
| arm64 portable USB | **QEMU-verified** (Cycle 4) | Same signed arm64 chain and signed removable fallback loader under AAVMF Secure Boot with fresh NVRAM |
| Physical hardware (both architectures) | **Physically unverified** | No physical machine was tested; firmware key databases, boot order and vendor quirks vary. See [HARDWARE-TESTING.md](HARDWARE-TESTING.md) |

The final Cycle 4 CI run evidence (jobs, commit, checks) is recorded in
[TESTING.md](TESTING.md); only QEMU evidence exists so far.

## Live ISO EFI structure (amd64 and arm64)

The ISO is built with Debian live-build's signed Secure Boot mode
(`scripts/build-iso.sh` passes `--uefi-secure-boot enable` for both
architectures, and the build fails if live-build does not report
`UEFI Secure Boot support enabled`).

- Package lists include `shim-signed` and the architecture-signed GRUB package
  (`grub-efi-amd64-signed` on amd64, `grub-efi-arm64-signed` on arm64) so both
  the ISO EFI image and the live root filesystem contain the signed chain
  needed by the installer and boot repair.
- The ISO El Torito EFI image contains the signed shim as
  `EFI/boot/bootx64.efi` / `EFI/boot/bootaa64.efi`, the signed removable GRUB
  image as `EFI/boot/grubx64.efi` / `EFI/boot/grubaa64.efi`, and the early
  `boot/grub/grub.cfg` that searches for `/.disk/info`, sets `root`/`prefix`
  and loads `/boot/grub/grub.cfg` from the ISO.
- The ISO `grub.cfg` menu entries load the live kernel/initramfs on the ISO;
  the live root filesystem is SquashFS with persistence/installer/recovery
  tooling unchanged.
- `tests/qemu/secureboot.sh` boots the actual production ISO (with only the
  `/astra-autotest` trigger added) under enforced Secure Boot, requires the
  `SecureBoot=1` efivar and runs `astra-selftest` in the live system. The build
  metadata records `uefi_secure_boot=enabled` in `.buildinfo` and the ISO
  provenance file; `scripts/verify-release-artifacts.sh` enforces it.

## Installed and portable chain details

1. The installer detects when the target contains
   `/usr/lib/shim/shim<arch>.efi.signed` and
   `/usr/lib/grub/<platform>-efi-signed/grub<arch>.efi.signed`.
2. It installs GRUB EFI modules for the target architecture, copies the signed
   shim and signed GRUB to `EFI/astra` and `EFI/debian`, writes an early
   `/EFI/debian/grub.cfg` (also copied to `/EFI/astra/grub.cfg`) that searches
   for the root filesystem by UUID and loads `/boot/grub/grub.cfg`, adds an
   NVRAM entry pointing at the signed shim, and installs a signed removable
   fallback loader (`EFI/BOOT/BOOTX64.EFI`/`BOOTAA64.EFI` = signed shim,
   matching `grubx64.efi`/`grubaa64.efi` = signed GRUB) on wipe/portable
   installs when no other fallback loader must be preserved.
3. Signed Debian kernel packages are loaded through the shim/GRUB
   verification path. The Secure Boot test reinstalls the signed kernel
   package (`linux-image-<arch>` and the running version), regenerates GRUB
   and boots again under enforcement.
4. `astra-boot-repair` restores the same signed shim/GRUB/early config when it
   finds the signed sources in the installed target and no conflicting
   `/EFI/debian/grub.cfg`; its PASS line includes `chain=signed`. UEFI recovery
   tests assert this for every repaired scenario, including missing
   kernel/initramfs restoration from the matching live system.
5. **Other-OS compatibility**: if an existing `/EFI/debian/grub.cfg` is present
   (for example an existing Debian installation in the dual-boot fixture), the
   installer preserves it and uses the unsigned `EFI/astra` chain so existing
   EFI files remain byte-identical. That fallback chain is **not signed** and
   will not boot with Secure Boot enforcement enabled; record this limitation
   on dual-boot machines. Windows-like fixtures preserve `EFI/Microsoft` files
   and an existing fallback loader.
6. **Key enrollment/recovery**: no custom keys or MOK enrollment are used.
   Recovery is through `astra-boot-repair` from a live ISO (boot the live ISO
   with Secure Boot disabled if needed to perform repair) or by temporarily
   disabling Secure Boot. Key updates follow Debian package updates
   (`shim-signed`, `grub-efi-*-signed`, signed kernel packages).

## Validation evidence

- `tests/qemu/secureboot.sh amd64`: live ISO under OVMF Secure Boot
  enforcement (`SecureBoot=1` + selftest); signed-chain installer log; full
  installed validation under Secure Boot with fresh Microsoft-keyed NVRAM;
  signed kernel package reinstall + GRUB update; post-update Secure Boot boot;
  negative boot with corrupted fallback loader.
- `tests/qemu/secureboot.sh arm64`: the same phases with AAVMF Secure Boot
  firmware and arm64 signed components/kernel package.
- `tests/qemu/portable.sh` with `SECUREBOOT=1` on amd64 and arm64: portable USB
  install and staged-persistence rounds booted under Secure Boot with fresh
  NVRAM (signed removable fallback loader).
- Ordinary non-enforced UEFI runs (BIOS/UEFI live, install, dual-boot, LVM,
  Windows-like fixture, recovery, disposable-disk storage and GRUB recovery
  entry boot selection) continue to exercise the same signed chain where
  present. The GRUB recovery shell entry uses the same installed signed
  kernel/initramfs and signed GRUB chain; its QEMU boot-selection test runs
  on amd64 UEFI without Secure Boot enforcement (the signed chain itself is
  verified separately under enforcement by the Secure Boot jobs) and does not
  change Secure Boot variables or keys.

## Limitations and residual risks

- Physical firmware Secure Boot acceptance and variable behavior are
  unverified; firmware with non-standard key databases may reject the shim.
- No custom signing workflow: custom kernels/GRUB must be signed with a key
  trusted by the firmware/key database to boot under enforcement.
- Existing `/EFI/debian/grub.cfg` dual-boot fallback is unsigned (see above).
- Negative testing covers a corrupted fallback loader; granular tamper tests
  (swapping individual signed binaries, revoked certificates, MOK/db changes)
  are not automated.
- Windows/BitLocker Secure Boot coexistence depends on firmware key databases
  and boot order; only a Windows-like ESP preservation fixture was tested, not
  a real Windows/BitLocker system.
- Disabling Secure Boot or enrolling custom keys changes the trust model; the
  signed chain proves boot integrity to firmware, not that the running kernel
  or userland has no vulnerabilities.

## Encrypted and separate-/boot layouts (Cycle 7)

LUKS/LVM installer layouts keep `/boot` as a separate unencrypted ext4
partition so GRUB can load kernels and initramfs images before the root
filesystem is unlocked. The signed Debian shim/GRUB chain is unchanged; the
only difference is the early config written to `/EFI/debian/grub.cfg` (and
`/EFI/astra/grub.cfg`): it searches for the separate `/boot` filesystem UUID
and sets `prefix=($root)/grub`, then `configfile ($root)/grub/grub.cfg`. The
generated GRUB menu passes the encrypted/LVM root filesystem UUID on the kernel
command line and loads the initramfs that unlocks LUKS2 (and activates LVM for
`luks-lvm`) via a keyless `/etc/crypttab`.

Compatibility evaluation:

- **amd64 Secure Boot**: design-compatible (same signed shim/GRUB, ext2/ext4
  boot filesystem support and early-config mechanism already verified under
  enforcement on the standard layout). LVM-root boot (`lvm`) and
  encrypted-root install+boot (`luks` and `luks-lvm`) are QEMU-verified on
  amd64 UEFI with Secure Boot off; Secure Boot enforcement combined with
  separate-`/boot`/encrypted root was not separately run in Cycle 7.
- **arm64 Secure Boot**: the same package set and early-config design are
  present, and arm64 Secure Boot standard-layout validation still passes;
  arm64 LVM/encrypted-root boot (with or without Secure Boot enforcement) is
  not separately QEMU-verified. Physical firmware is unverified on both
  architectures.

The initramfs and `/boot` files are not covered by disk encryption; only the
root filesystem is encrypted. GRUB's `41_astra_recovery` entry also handles
separate `/boot` (searching the boot filesystem UUID while passing the root
UUID to the kernel) and, on encrypted layouts, the initramfs still asks for the
LUKS2 passphrase before the recovery shell starts.
