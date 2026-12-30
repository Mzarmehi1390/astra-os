# Astra OS Secure Boot Status

## Summary (Cycle 11)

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
| amd64 Secure Boot + encrypted `luks-lvm` root | **QEMU-verified** (Cycle 8) | Installed signed-chain LUKS+LVM system with separate `/boot` boots under OVMF Secure Boot enforcement with fresh Microsoft-keyed NVRAM, prompts for and accepts the LUKS2 passphrase in initramfs, verifies `SecureBoot=1`, signed shim presence, LVM/crypttab/mapper/health checks |
| arm64 Secure Boot + encrypted `luks-lvm` root | **QEMU-verified** (Cycle 9) | Installed signed-chain LUKS+LVM system with separate `/boot` boots under AAVMF Secure Boot enforcement with fresh Microsoft-keyed NVRAM, prompts for and accepts the LUKS2 passphrase in initramfs, verifies `SecureBoot=1`, signed arm64 shim presence, LVM/crypttab/mapper/health checks |
| arm64 encrypted root (`lvm`, `luks`, `luks-lvm`) | **QEMU-verified** (Cycle 8/9) | Separate `/boot` + ESP layout and initramfs unlock verified for all three layouts under normal AAVMF firmware; `luks-lvm` also verified under AAVMF Secure Boot enforcement (Cycle 9). Advanced boot repair and RAID persistence now also run on arm64 (see [TESTING.md](TESTING.md)) |
| GRUB recovery entry (amd64 and arm64 UEFI) | **QEMU-verified without Secure Boot enforcement** (Cycle 11) | Recovery-entry selection via `grub-reboot` into `init=/bin/bash`, normal-boot return and the missing/restored recovery-generator checks run on both architectures with the same installed signed GRUB/kernel chain; a dedicated Secure-Boot-enforced recovery-entry boot and encrypted-root recovery selection are not separately automated |
| Physical hardware (both architectures) | **Physically unverified** | No physical machine was tested; firmware key databases, boot order and vendor quirks vary. Secure Boot + encrypted root physical behavior is also unverified. See [HARDWARE-TESTING.md](HARDWARE-TESTING.md) |

The final Cycle 11 CI run evidence (jobs, commit, checks) is recorded in
[TESTING.md](TESTING.md); only QEMU evidence exists so far. Cycle 11 does not
change the Secure Boot chain or encrypted-root boot path; it adds arm64 GRUB
recovery-entry selection checks and separate-media encrypted backup/restore
tests (backup encryption protects archives at rest independently of Secure
Boot and does not protect the passphrase or boot chain).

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
   kernel/initramfs restoration from the matching live system, and Cycle 8/9
   extend it to separate `/boot`, LVM, LUKS and LUKS+LVM layouts with unsigned/
   signed chain restoration, keyless crypttab repair and `lsinitramfs` content
   verification. Existing grub.cfg/early EFI configs are copied to
   `.astra-boot-repair.bak` (logged as `ASTRA-BOOT-REPAIR: BACKUP`) before
   overwrite; invalid crypttabs are backed up before rebuild. `INT`/`TERM`/`HUP`
   traps clean up mounts/activation and report interrupted completion; an
   interrupted repair followed by repeated successful repairs is QEMU-tested.
   Persistent changes require `--yes` or interactive confirmation; cancellations
   leave Secure Boot/GRUB files unchanged. Backups stay on the target disk.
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
   disabling Secure Boot. Physical-console recovery paths (LUKS passphrase
   prompt, passwordless GRUB recovery shell entry, live-medium repair) are
   documented in [USER-GUIDE.md](USER-GUIDE.md) and [SECURITY.md](SECURITY.md).
   Key updates follow Debian package updates (`shim-signed`,
   `grub-efi-*-signed`, signed kernel packages).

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
- `tests/qemu/encrypted-root.sh` with `ASTRA_SECUREBOOT=1` on amd64 and arm64
  (`luks-lvm` only): signed-chain LUKS+LVM installation with separate `/boot`
  and ESP, then boot under OVMF/AAVMF Secure Boot enforcement with fresh
  Microsoft-keyed NVRAM, verifying `SecureBoot=1`, the signed shim
  (`shimx64.efi`/`shimaa64.efi`), initramfs passphrase unlock,
  LVM/crypttab/mapper/health checks.
- `tests/qemu/encrypted-root.sh` on arm64 (`lvm`, `luks`, `luks-lvm`) with
  normal AAVMF firmware (Secure Boot off): installs and boots each layout and
  verifies initramfs unlock and separate `/boot`; `luks-lvm` is additionally
  verified under Secure Boot enforcement above.
- Ordinary non-enforced UEFI runs (BIOS/UEFI live, install, dual-boot, LVM,
  Windows-like fixture, recovery, disposable-disk storage and GRUB recovery
  entry boot selection) continue to exercise the same signed chain where
  present. The GRUB recovery shell entry uses the same installed signed
  kernel/initramfs and signed GRUB chain; its QEMU boot-selection test runs
  on amd64 and arm64 UEFI without Secure Boot enforcement (the signed chain
  itself is verified separately under enforcement by the Secure Boot jobs) and
  does not change Secure Boot variables or keys. Cycle 11 also verifies
  architecture-specific signed EFI loader names (`shimx64.efi`/`shimaa64.efi`,
  `grubx64.efi`/`grubaa64.efi`) and that removing
  `/etc/grub.d/41_astra_recovery` plus `update-grub` yields a valid grub.cfg
  without the recovery entry while restoring it yields exactly one.

## Limitations and residual risks

- Physical firmware Secure Boot acceptance and variable behavior are
  unverified; firmware with non-standard key databases may reject the shim.
  Secure Boot combined with an encrypted root is QEMU-verified on amd64
  (OVMF) and arm64 (AAVMF) for `luks-lvm` only; arm64 advanced boot repair runs
  on the representative `luks-lvm` layout and RAID persistence now runs on
  arm64 UEFI; physical firmware/storage remains unverified.
- No TPM or automatic trusted-unlock mechanism is implemented or claimed; LUKS
  unlock requires the passphrase on the physical console, and Secure Boot does
  not protect the encrypted root contents or the passphrase itself. TPM2
  automatic unlock was evaluated in Cycles 9 and 11 and deliberately left
  unimplemented and not default-enabled: it needs TPM2 initramfs userspace, a
  PCR policy tied to Secure Boot/firmware state, recovery passphrase keyslot
  handling, re-enrollment after firmware/Secure Boot changes, explicit opt-in
  configuration and `swtpm`/AAVMF/OVMF validation. See
  [SECURITY.md](SECURITY.md) and [COMPLETENESS-AUDIT.md](COMPLETENESS-AUDIT.md)
  for the TPM2 evaluation and blockers.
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

## Encrypted and separate-/boot layouts (Cycle 7, updated in Cycle 8)

LUKS/LVM installer layouts keep `/boot` as a separate unencrypted ext4
partition so GRUB can load kernels and initramfs images before the root
filesystem is unlocked. The signed Debian shim/GRUB chain is unchanged; the
only difference is the early config written to `/EFI/debian/grub.cfg` (and
`/EFI/astra/grub.cfg`): it searches for the separate `/boot` filesystem UUID
and sets `prefix=($root)/grub`, then `configfile ($root)/grub/grub.cfg`. The
generated GRUB menu passes the encrypted/LVM root filesystem UUID on the kernel
command line and loads the initramfs that unlocks LUKS2 (and activates LVM for
`luks-lvm`) via a keyless `/etc/crypttab`.

Compatibility and verification status:

- **amd64 Secure Boot**: QEMU-verified in Cycle 8 for `luks-lvm` under OVMF
  Secure Boot enforcement with fresh Microsoft-keyed NVRAM (`SecureBoot=1`),
  initramfs unlock and full root/LVM/crypttab/health checks. The same signed
  shim/GRUB/early-config mechanism was already verified for standard installs.
- **amd64 encrypted/LVM root without Secure Boot enforcement**: `lvm`, `luks`
  and `luks-lvm` install+boot QEMU-verified on amd64 UEFI, including advanced
  boot repair (separate `/boot` damage, crypttab rebuild, initramfs content
  verification and signed-chain restoration).
- **arm64 Secure Boot**: standard-layout signed chain is QEMU-verified; Cycle 9
  additionally verifies signed-chain `luks-lvm` under AAVMF Secure Boot
  enforcement with fresh Microsoft-keyed NVRAM (initramfs unlock, signed shim,
  LVM/crypttab/mapper/health checks). arm64 encrypted-root (`lvm`, `luks`,
  `luks-lvm`) is QEMU-verified without enforcement as well; arm64 boot repair
  (`luks-lvm`) and RAID persistence are QEMU-verified in Cycle 9.
- **Physical firmware**: unverified on both architectures. No TPM/automatic
  trusted unlock is implemented or claimed; the passphrase is entered on the
  physical console at boot.

What Secure Boot protects and what it does not:

- **Protected by the signed chain**: the shim, GRUB, early config, kernel and
  initramfs (on the ESP and unencrypted `/boot`) are verified before execution,
  and the same chain is used for the passwordless GRUB recovery shell entry
  and normal boots.
- **Not protected by Secure Boot**: the encrypted root contents; possession of
  the LUKS passphrase; a physical-console user who can read the passphrase
  prompt or choose recovery entries (unless a GRUB/firmware password is also
  configured); and live-medium repair operations after booting a separate
  medium. Recovery paths that need the physical console include the initramfs
  unlock prompt, the recovery shell (which still asks for the LUKS passphrase
  on encrypted layouts), and boot-repair from the live medium.

The initramfs and `/boot` files are not covered by disk encryption; only the
root filesystem is encrypted. GRUB's `41_astra_recovery` entry also handles
separate `/boot` (searching the boot filesystem UUID while passing the root
UUID to the kernel) and, on encrypted layouts, the initramfs still asks for the
LUKS2 passphrase before the recovery shell starts.
