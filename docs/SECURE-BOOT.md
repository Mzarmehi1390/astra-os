# Astra OS Secure Boot Status

## Summary

**Secure Boot is not implemented or verified.** Astra OS currently boots with
Secure Boot disabled. Passing UEFI boot tests in QEMU (OVMF/AAVMF) is not
evidence of Secure Boot support: the QEMU tests deliberately use
non-Secure-Boot firmware (`OVMF_CODE_4M.fd` on amd64 and
`AAVMF_CODE.no-secboot.fd` / non-ms AAVMF on arm64).

## Current boot chain

- **amd64 UEFI**: unsigned GRUB `x86_64-efi` installed by the Astra installer
  at `EFI/astra/grubx64.efi` (plus an NVRAM entry and, on whole-disk installs,
  a copy at `EFI/BOOT/BOOTX64.EFI`). The installed system's `/boot/vmlinuz-*`
  is copied from the Astra ISO build.
- **arm64 UEFI**: unsigned GRUB `arm64-efi` at `EFI/astra/grubaa64.efi`
  (fallback `EFI/BOOT/BOOTAA64.EFI`).
- **Live ISO**: unsigned GRUB EFI images from Debian Live (`live-build`).
- **BIOS**: GRUB `i386-pc` with MBR boot code; Secure Boot is a UEFI feature.

With Secure Boot enforcement enabled, firmware will reject these unsigned
binaries. No signing step, key management, MOK enrollment or shim chain is
currently included in the build, installer or tests.

## What Debian Secure Boot requires

Debian supports UEFI Secure Boot through the Microsoft-signed `shim` chain:

1. `shim-signed` (`/EFI/debian/shimx64.efi`) verified by the firmware's
   Microsoft UEFI CA certificate.
2. The signed GRUB binary (`grub-efi-amd64-signed`, `grubx64.efi`) verified by
   shim using Debian's embedded certificate.
3. A signed kernel and modules, or an explicitly trusted key. Debian's signed
   kernel packages and module signing must match the GRUB/shim trust chain.
4. On arm64 the equivalent signed `shim-signed` / `grub-efi-arm64-signed`
   packages and arm64 firmware trust chain.

For Astra OS this would additionally require:

- Building or shipping signed `shim-signed` and signed GRUB EFI binaries, and
  installing them instead of the unsigned `grub-efi-amd64` output.
- Ensuring the live ISO's EFI boot image is signed (or documented as
  Secure-Boot-disabled only) and that the installer does not overwrite the
  signed chain with unsigned GRUB.
- A signing/verification workflow if Astra-specific keys are used, including
  enrolling a MOK or adding the key to firmware, and handling key rotation.
- QEMU tests using Secure Boot firmware variants (`OVMF_CODE_4M.secboot.fd`
  with Secure Boot enabled, and the corresponding arm64 firmware) plus
  negative tests with enforcement on.

## Limitations and status

- Not implemented: no signed shim/GRUB/kernel chain, no key enrollment, no
  Secure Boot test job.
- Not claimed: "supports UEFI" and "supports Secure Boot" are different
  statements; only UEFI boot with Secure Boot disabled is verified.
- Documented requirements: see the Debian Secure Boot packages above and
  [HARDWARE.md](HARDWARE.md) for firmware test coverage.

Secure Boot will only be documented as supported after a signed boot chain is
built and validated end to end with enforcement enabled in QEMU (and
ideally on physical hardware).
