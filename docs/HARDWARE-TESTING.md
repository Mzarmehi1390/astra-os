# Astra OS Physical Hardware Validation Kit

Physical hardware validation cannot be completed inside QEMU. This kit is for
a human tester with real hardware. **No physical-hardware result is claimed
until it is recorded in the results template below or in a linked report.**
Cycle 4 added the required diagnostic fields and machine-readable output; no
physical machine was available in the build environment; all automatic results
in this repository (Cycles 1–11) come from QEMU.

## Evidence levels

Every hardware or firmware statement in Astra OS documentation uses one of
these levels, and the release-candidate status matrix uses the same terms:

1. **Implemented** — code and configuration exist in the repository; not
   necessarily executed on hardware.
2. **QEMU-verified** — exercised end to end under QEMU/OVMF/AAVMF firmware.
   This validates the OS and boot chain, not physical drivers or firmware.
3. **Physically verified** — verified by a tester on a named real machine,
   with details and reports recorded below.
4. **Expected but unverified** — reasonable expectation from upstream Debian
   packages/kernel drivers, with no test evidence on physical hardware.
5. **Not implemented** — intentionally out of scope (record why).

Device or interface **presence does not prove support**: a listed NIC,
Wi-Fi card, disk or keyboard may lack firmware, a bound driver, or working
input. Record driver binding, firmware messages and an actual functional test.

## Safety rules

- Prefer booting the **live ISO only** first; do not install until live boot,
  networking and storage detection are acceptable.
- Never point the installer at a disk containing data you cannot lose. `wipe`
  mode erases the whole selected disk; `free` mode keeps existing partitions
  but a backup is still strongly recommended. Before the first destructive
  write the installer re-validates the target device, size, mount state, live
  medium and (for free-space installs) the unchanged free region/ESP; if the
  layout changed since the plan was displayed it stops safely.
- The installer accepts only whole disks. Logical volumes and partitions are
  rejected as install targets, so an LV cannot be mistaken for a physical disk.
- In `free` mode the installer now refuses a target disk that has mounted
  partitions; unmount them first.
- On a Windows/BitLocker machine: suspend BitLocker protection or keep the
  recovery key available before changing firmware settings, boot order or
  installing a bootloader. Do not attempt to decrypt or unlock volumes from
  the live session unless you intend to. Only a Windows-like fixture
  (placeholder EFI files, MSR, simulated Windows partition, BitLocker-style raw
  bytes) was tested in QEMU; real Windows/BitLocker was not booted.
- Existing LVM/LUKS/RAID partitions are preserved in free-space installs; the
  installer does not activate existing volumes. Non-standard installer layouts
  (`lvm`, `luks`, `luks-lvm`) create new containers only on the selected disk's
  wipe/free target and require a LUKS2 passphrase for encrypted layouts. Use a
  disposable disk and record the recovery key/passphrase before testing
  encryption; the passphrase is not stored on the target. Do not test on
  volumes with valuable data unless backed up.
- Secure Boot: both ISO architectures are built with Debian's Microsoft-signed
  shim and Debian-signed GRUB (QEMU-verified under enforcement; physical
  firmware is unverified). Firmware with custom/outdated Secure Boot key
  databases may reject the shim; keep Secure Boot disable/restore instructions
  and a rescue USB. In an existing Debian dual-boot where
  `/EFI/debian/grub.cfg` belongs to another OS, Astra preserves it and falls
  back to an **unsigned** EFI/astra chain, which will not boot with Secure Boot
  enforcement; record which chain your test used.
- Keep the machine on AC power; do not interrupt firmware or installer writes.
- Never include passwords, shadow files, private keys, Wi-Fi connection
  profiles or a full serial number in a report you publish. `astra-ctl hwinfo`
  redacts MAC addresses, Wi-Fi SSIDs and NetworkManager connection names, and
  does not print serial numbers, but review the report before sharing (it can
  include model names, IP addresses, mount points, filesystem labels/UUIDs and
  boot command lines).

## Preflight checklist (before booting)

- [ ] Record machine model, CPU architecture (amd64/arm64), firmware vendor and
      version, firmware mode (UEFI/BIOS), Secure Boot state (on/off/unsupported)
      and Secure Boot key database/vendor customizations.
- [ ] Record CPU model, logical CPU count, RAM, storage controller models and
      attached disks (SATA/NVMe/USB).
- [ ] Download the ISO and verify
      `sha256sum -c astra-os-0.1.0-<arch>.iso.sha256`; check `.buildinfo`
      version, commit, architecture and `uefi_secure_boot=enabled`.
- [ ] Write the ISO to a USB drive with `dd ... conv=fsync` or a verified
      imaging tool; label the drive.
- [ ] Back up important data and BitLocker recovery keys if dual-booting.
- [ ] Note the firmware boot key (F12/Esc/F9), how to disable/restore Secure
      Boot, and how to boot the firmware shell/setup.
- [ ] Record whether the machine uses UEFI or BIOS/CSM and GPT or MBR.

## Boot and firmware validation checklist

- [ ] Firmware menu shows the USB device; boot it in the intended firmware mode.
- [ ] GRUB menu appears with a 5-second timeout and boots Astra OS Live.
- [ ] With Secure Boot enabled in firmware, confirm the signed live chain boots
      to the live login/console (amd64 and arm64). If it fails, record the exact
      firmware error and whether disabling Secure Boot works.
- [ ] At a live prompt run:
      `od -An -t u1 -j 4 -N 1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c`
      and record whether the value is `1`. This tests the efivar; the actual
      boot evidence is reaching userspace under enforcement.
- [ ] Confirm firmware mode in `/sys/firmware/efi` (present or absent),
      `SetupMode`/`SecureBoot` efivars and efivarfs mount availability; record
      if efivars are unreadable.
- [ ] Record bootloader identification (`/boot/grub/grub.cfg`, EFI loaders
      under `/boot/efi/EFI/{astra,BOOT}` or live `/boot/grub/efi.img`) and any
      firmware/boot errors from `dmesg` (run `sudo astra-ctl hwinfo`).
- [ ] Serial/VGA console reaches the login prompt and the Control Center
      (or `astra-tui`) starts.
- [ ] Run `astra-selftest`; record the final `ASTRA-SELFTEST:` result.
- [ ] Run `astra-ctl health` and check `systemctl --failed` has no unexpected
      units.
- [ ] Test TUI navigation, embedded terminal (`Enter`, `exit`, F10) and
      full-screen Bash hand-off (`h`).

## CPU, architecture and memory checklist

- [ ] Record CPU model and architecture from `lscpu`/`uname -m` and
      `astra-ctl hwinfo --machine` (`cpu_model`, `cpu_architecture`).
- [ ] Record selected CPU feature flags (`cpu_flags`: vmx/svm, aes, sha_ni,
      avx/avx2, sse4_2, lm, hypervisor; arm64 asimd/fp) and
      `virtualization_hardware`/`hypervisor`.
- [ ] Record memory total/available/free from `astra-ctl hwinfo --machine`
      (`mem_total_kib`, `mem_available_kib`, `mem_free_kib`) and confirm the
      system boots with at least 2 GiB RAM.
- [ ] If testing virtualization/nested guests, record whether VMX/SVM is
      exposed and whether firmware enables it; do not claim support from CPU
      flag presence alone.

## Input, console and terminal checklist

- [ ] List input devices (`/sys/class/input/input*/name` or hwinfo) and record
      detected keyboards/pointing candidates. Presence is not proof of input.
- [ ] On the real console type characters, arrows, Tab, Enter, Esc, Backspace
      and Ctrl/Alt combos; verify responsive echo and no stuck keys.
- [ ] In `astra-tui`: navigate every module with arrow keys/PageUp/PageDown,
      open dialogs (`Enter`, `Esc`), open the embedded terminal (`Enter`), run a
      command with output and job control (`sleep 20 &`, `jobs`, `kill %1`),
      check `stty size` matches the pane, exit and verify F10 closes the PTY.
- [ ] Use full-screen Bash hand-off (`h`) and return with `exit`.
- [ ] Record console TTY and dimensions (`stty size`), `TERM`, terminal colors
      (`tput colors`), longname (`tput longname`), locale charmap
      (`locale charmap`) and whether UTF-8/Unicode rendering works
      (`unicode_capable`, `color_support` in hwinfo).
- [ ] Check laptop keyboard special keys (brightness/volume may be
      unsupported in text mode; record actual behavior) and note that a
      touchpad is not a pointer device in a text console—record enumeration
      only unless a graphical environment is added separately.

## Networking validation checklist

- [ ] Record interfaces and driver binding:
      `ip -brief addr`, `ip route`, `nmcli device status`,
      `readlink /sys/class/net/<if>/device/driver`, firmware package installed
      (`dpkg -l 'firmware-*'`) and hwinfo `net.<n>.*` fields.
- [ ] Wired Ethernet: confirm link/carrier, DHCP address, default route and DNS
      (`ip -4 route show default`, nameserver in `/etc/resolv.conf`), DNS
      resolution (`getent hosts deb.debian.org`) and HTTPS APT reachability
      (`sudo apt-get update` only if network changes are acceptable; it only
      refreshes package lists).
- [ ] Confirm `NetworkManager` is active, no `systemd-networkd` service or
      process runs, and hwinfo reports DHCP/DNS/route/NetworkManager state.
- [ ] Static IPv4 can be applied from the Network module (`a`) or `nmcli` and
      reverted to DHCP.
- [ ] Wi-Fi: `nmcli device wifi list`, `iw dev` (hwinfo redacts SSID/MAC),
      `rfkill list`; record chipset, driver, firmware package and whether
      scanning, association, DHCP and DNS work. In the TUI the password is
      passed to `nmcli --ask` via stdin; at a shell prefer
      `nmcli --ask device wifi connect "SSID"` rather than putting a password
      in argv.
- [ ] Record kernel firmware messages (`sudo astra-ctl hwinfo` as root)
      including missing firmware warnings. A firmware package installed or an
      interface listed does not prove that particular hardware works.
- [ ] Record any unsupported NIC/Wi-Fi chipset under "Known incompatible /
      problematic hardware" with the exact driver, firmware package and error.

## Storage compatibility checklist

- [ ] Record `lsblk -o NAME,PATH,TRAN,TYPE,SIZE,MODEL,ROTA,PTTYPE,FSTYPE,LABEL,UUID,MOUNTPOINTS`
      (or hwinfo) for SATA/AHCI, NVMe, USB and any other block devices.
- [ ] Record controller drivers (`lspci -nnk`, `/sys/class/scsi_host/*/proc_name`,
      kernel modules) and confirm partition table type (GPT/MBR) and
      filesystems per disk/partition in hwinfo machine fields.
- [ ] Disk health: hwinfo reports `disk.<n>.health` as `passed`, `failed`,
      `unknown` or `tool_unavailable`. `smartctl`/`nvme` are **not installed by
      default**; if health evidence is required, install `smartmontools` or
      `nvme-cli` first and record the command/result. `tool_unavailable` is not
      a health claim.
- [ ] USB storage: confirm USB transport (`TRAN=usb`), partition creation and
      boot from a USB target works on the machine's firmware.
- [ ] If existing LVM/LUKS/RAID partitions exist: confirm installer free-space
      summary/log reports them and does not modify them; verify partition table
      entries and raw data after install. On disposable disks/loop devices,
      exercise:
      - partitions: `partition list|free|verify|create|delete|resize|set-flag|
        set-type` (resize is offline ext2/3/4 or empty; guards protect system
        disk/mounted/active swap/holders);
      - LVM: `lvm status|inspect|diagnose|create-pv|create-vg|create-lv|
        extend-vg|extend-lv --resize-fs|deactivate|reduce-lv|remove-lv|
        remove-vg|remove-pv|backup-metadata|restore-metadata|activate`;
      - LUKS2: key file mode 0600, `luks format|open|close|dump|diagnose|
        add-key|change-key|kill-slot|backup-header|verify-header|restore-header`
        (restore only while closed; key contents never in argv/logs);
      - RAID: `raid status|diagnose|detail|members|create|assemble|stop` with
        explicit UUID/member lists (never auto-assembles unknown arrays);
      - filesystems: ext2/3/4, vfat, swap, xfs, btrfs `mkfs`/`fsck` (xfs/btrfs
        must be unmounted for checks/repair);
      - recovery: read-only `astra-ctl storage recover` on clean and simulated
        missing-device conditions. Record physical NVMe/SATA/USB behavior.
- [ ] On a disposable disk, install `lvm`, `luks` and `luks-lvm` layouts via
      interactive and unattended (`--storage-layout ... --encryption-key-file
      FILE`) paths; confirm separate `/boot`, ESP, keyless `/etc/crypttab`, that
      boot asks for the LUKS2 passphrase (for encrypted layouts), root mounts
      on the expected mapper, `astra-ctl health`/`boot-status`/`storage luks
      diagnose` pass, and that no key file was copied to the target. Record
      firmware-specific GRUB/unlock behavior. QEMU coverage: amd64 and arm64
      UEFI for `lvm`/`luks`/`luks-lvm` (arm64 also without Secure Boot);
      Secure Boot + encrypted `luks-lvm` QEMU-verified on amd64 (OVMF) and
      arm64 (AAVMF) with fresh Microsoft-keyed NVRAM. TPM2/automatic unlock is
      evaluated but not implemented, so a TPM2 boot automation path must be
      tested manually only after explicit future enrollment work. On a physical
      machine also record firmware updates/Secure Boot key changes and whether
      the passphrase prompt still succeeds after them.
- [ ] After changing Secure Boot state or firmware keys on an encrypted
      install, boot both with Secure Boot enabled (if the signed chain is
      trusted) and disabled; confirm the LUKS2 passphrase prompt still unlocks
      the root, and record any firmware-specific failure. (There is no TPM2
      automatic unlock in Cycles 1–10; firmware changes cannot invalidate a PCR
      policy because none is enrolled.)
- [ ] On a real TPM2 machine (only if future explicit TPM2 enrollment is
      added/tested), record TPM device/PCR policy, recovery keyslot behavior
      after clearing the TPM and after a firmware update; do not assume TPM2
      works in Cycles 1–10 because it is not implemented or default-enabled.
- [ ] On a disposable disk with two spare members, create a RAID1 array,
      write data, run `sudo astra-ctl storage raid save-config --yes`, validate
      with `validate-config`, reboot and verify boot assembly/data; repeat with
      one member absent (record whether the array is inactive with an explicit
      `/run/astra-raid-assemble.log` message or already degraded by udev) and
      after restoring the member. Confirm unknown arrays are not assembled and
      no degraded array is forced by the Astra assembler.
- [ ] Verify `/etc/fstab` uses UUIDs and `/boot/efi` mounts on UEFI (and a
      separate `/boot` entry for non-standard layouts); run
      `astra-ctl storage fstab check`, read-only `sudo astra-ctl storage recover`
      (inspect the structured report) and, on a disposable/unmounted partition,
      read-only `sudo astra-ctl storage fsck DEVICE` before considering
      `--repair --yes`. Check `sudo astra-ctl user backup` and
      `sudo astra-ctl user backups` create a root-only validated account backup.
- [ ] On a disposable system with a separate backup disk or mounted removable
      filesystem, exercise config and network backup/restore
      (`astra-ctl config backup FILE --dest DIR [--encrypt --passphrase-stdin]`
      and `astra-ctl network backup --dest DIR [--encrypt
      --passphrase-stdin]`, then `restore` with `--passphrase-stdin` and
      `--allow-foreign` only when crossing machines). Confirm the passphrase is
      read from stdin (not argv/logs), destination permission/filesystem/free
      space checks, wrong-passphrase and wrong-system/kind rejection, the
      pre-restore safety backup and that unrelated disks are untouched.
      Archives are unencrypted by default; record physical media behavior.
- [ ] Boot the GRUB recovery shell entry (`init=/bin/bash`) once and confirm
      `cat /proc/cmdline`, `findmnt -o FSTYPE,OPTIONS /` (ext4 rw), installed
      kernel/initramfs, and a normal boot afterwards; set a GRUB/firmware
      password if physical console access must be restricted. Also check the
      entry is present exactly once and that removing
      `/etc/grub.d/41_astra_recovery` + `update-grub` does not break normal
      boot (restore the generator afterwards).
- [ ] Record any unsupported controller or partition layout under "Known
      incompatible / problematic hardware".

## USB portability checklist

- [ ] From a live session, install to a USB disk (wipe mode) with an internal
      disk attached; confirm internal disk partitions/data are untouched.
- [ ] Boot the installed USB disk on the same machine with the NVRAM entry
      and, if possible, after clearing/reordering the UEFI boot entry to test
      the removable fallback loader.
- [ ] Boot the USB disk on a second machine (different internal disk layout if
      available) with firmware Secure Boot state recorded.
- [ ] Install a package or create a user/file, power off, reboot and verify
      persistence.
- [ ] Record firmware quirks and any required manual boot entry.

## Recovery checklist

- [ ] Boot a live ISO and run `sudo astra-ctl report /tmp/report.txt`;
      inspect errors and failed units.
- [ ] Confirm `sudo astra-boot-repair --disk /dev/sdX --yes` (and `--root
      /dev/sdX2 --yes`, `--key-file FILE --yes` for locked LUKS/LUKS+LVM roots)
      repairs a missing `/boot/grub/grub.cfg`, invalid root UUID, broken
      initramfs reference, missing kernel/initramfs (restored from the matching
      live system), missing EFI loaders, interrupted bootloader installs, BIOS
      GRUB boot code, and separate `/boot`/LVM/LUKS/LUKS+LVM layouts including
      missing crypttab and initramfs verification; an interactive `y`/`N`
      confirmation must leave the target unchanged on cancel; `--root /dev/sdX2`
      must reject a partition that is not an Astra root and must refuse an ESP
      that belongs to a different disk. Also test one failure path (for example
      a missing LUKS key or wrong `--root`) and confirm the explicit
      `ASTRA-BOOT-REPAIR: FAIL`/`FAIL-CLEANUP` diagnostics, cleanup (no stray
      mounts/active LUKS/VG) and preserved unrelated partitions; QEMU covers
      wrong target/root, incomplete VG, malformed crypttab, wrong key/missing
      encrypted device, damaged config and interrupted/retry on disposable
      disks.
- [ ] Verify firmware boot menu entries after installation (Astra entry and
      other OS entries preserved).
- [ ] If booting fails: record the exact firmware message, whether GRUB
      appeared, `ls /boot` and `/boot/efi` contents via a live session, and
      whether `astra-boot-repair` restored boot (including `chain=signed` for
      UEFI Secure Boot installs). Record whether Secure Boot was enabled and,
      on encrypted layouts, whether the LUKS passphrase and physical console
      recovery path worked; note any firmware key-database/driver limitation.

## Data collection commands

```sh
# Human-readable hardware/firmware report (mode 0600 when written to a file):
sudo astra-ctl hwinfo /var/log/astra-hwinfo.txt
# Machine-readable key=value report (mode 0600):
sudo astra-ctl hwinfo --machine /var/log/astra-hwinfo-machine.txt
# Other diagnostics: astra-ctl info, health, report; astra-selftest
sudo systemctl --failed --no-pager --plain
sudo dmesg | grep -iE 'firmware|microcode|error|pcie|usb' | tail -n 80
lspci -nnk
lsusb
lsblk -o NAME,TRAN,TYPE,SIZE,MODEL,ROTA,PTTYPE,FSTYPE,LABEL,UUID,MOUNTPOINTS
ip -brief addr; ip route; nmcli -t -f DEVICE,TYPE,STATE device status; rfkill list
sudo ss -lntup
uname -a; cat /proc/cmdline
# Optional disk health (not shipped by default):
sudo apt-get install smartmontools nvme-cli && sudo smartctl -H /dev/sdX
```

The human report includes: firmware mode, SecureBoot/SetupMode/EFI variable
availability and efivarfs status, bootloader identification, firmware/boot
dmesg errors (redacted), CPU model/flags/virtualization/hypervisor, memory,
DMI model/BIOS/board fields (no serials), PCI, USB, storage devices with
transport/partition table/filesystem/disk-health status, network interfaces
with driver/firmware-package hints, default routes/DNS/NetworkManager status,
input devices, console dimensions, terminal type/colors/longname, locale
charmap/Unicode/color support, listening sockets, failed units, modules and
kernel command line.

The machine-readable output (`--machine`) emits stable
`ASTRA-HWINFO: key=value` lines between `begin` and `end`, with format
`format=1`; values are single-token (whitespace replaced by `_`) and include
`firmware`, `secureboot`, `setup_mode`, `efi_vars`, `efivarfs_mounted`,
`bootloader`, `cpu_model`, `cpu_architecture`, `cpu_flags`,
`virtualization_hardware`, `hypervisor`, memory, DMI, `disk.<n>.*`,
`net.<n>.*`, `dns_server.*`, `nm_device.*`, `firmware_package.<n>`,
`input_device.*`, `console_rows/cols`, `terminal_type`, `terminal_colors`,
`unicode_capable`, `color_support`, `input_responsiveness=manual_test_required`,
`listening_tcp_count`/`listening_udp_count` and `failed_unit_count`.
Sensitive values are redacted by design: MAC addresses are replaced, Wi-Fi
SSIDs and NetworkManager connection names are not printed, and no credential
files or serial numbers are read. Review reports before public sharing; they
still contain model names, IP addresses, filesystem labels/UUIDs and the kernel
command line.

Copy `/var/log/astra-hwinfo*.txt` and reports to external storage. Keep the
machine-readable report with the result template below so results are
comparable between machines.

## Results template

```text
Date (UTC):
Tester:
Machine / board model:
Architecture: amd64 / arm64
Firmware: vendor/version; UEFI or BIOS; Secure Boot: on / off / unsupported;
          key database/customizations:
CPU / RAM / virtualization flags:
Storage controllers / disks (transport, table, filesystem, health tool/result):
Network devices / Wi-Fi chipset + driver + firmware package:
Keyboard / touchpad / input device names + manual input test result:
Console / TERM / dimensions / colors / Unicode / input responsiveness:
Astra ISO: version, arch, sha256, buildinfo commit, uefi_secure_boot field:
Boot media: USB model / optical / VM
Live boot: PASS / FAIL / PARTIAL — notes:
Secure Boot live ISO: PASS / FAIL / N/A — efivar value + firmware error notes:
Secure Boot installed system: PASS / FAIL / N/A — notes:
Installed (internal disk): PASS / FAIL / PARTIAL — notes:
Portable USB (second machine if tested): PASS / FAIL / N/A — notes:
Networking: wired DHCP/DNS/route/static PASS/FAIL; Wi-Fi PASS/FAIL/N/A — notes:
Storage compatibility: PASS / FAIL / PARTIAL — notes:
RAID persistence/recovery (config save/validate/backup restoration, incomplete member guard, boot assembly, degraded data, rebuild, missing/restored member): PASS / FAIL / N/A — notes:
Encrypted/off-disk backup and restore (separate media, passphrase stdin, destination/manifest checks): PASS / FAIL / N/A — notes:
Backup media (physical USB/disk, filesystem, free space, encryption passphrase handling): PASS / FAIL / N/A — notes:
Installer failure/rollback observation (stage, cleanup state, recovery guidance): PASS / FAIL / N/A — notes:
Secure Boot encrypted root (QEMU-verified on amd64 and arm64 for luks-lvm; physical firmware unverified): PASS / FAIL / N/A — notes:
TPM2 automatic unlock (not implemented/evaluated only): N/A / manual passphrase PASS / FAIL — notes:
Disk health command (if run):
Recovery test (BIOS/UEFI, scenario, chain=signed): PASS / FAIL / N/A — notes:
Listening sockets / services observed:
Evidence level: Implemented / QEMU-verified / Physically verified / Expected-unverified / Not implemented
Suspected known incompatible hardware:
Report files attached (human + machine hwinfo, report):
```

## Known incompatible / problematic hardware

_None recorded yet; add entries only with concrete evidence. No physical
hardware tests have been performed in Cycles 1–11._
