# Astra OS Physical Hardware Validation Kit

Physical hardware validation cannot be completed inside QEMU. This kit is for
a human tester with real hardware. **No physical-hardware result is claimed
until it is recorded in the results template below or in a linked report.**

Evidence levels used everywhere in Astra OS documentation:

1. **Tested on QEMU** — verified only with emulated hardware/firmware.
2. **Tested on physical hardware** — verified by a tester on a real machine.
3. **Not tested** — implemented or expected, no evidence yet.
4. **Known incompatible** — a reproducible failure is recorded below.

## Safety rules

- Prefer booting the **live ISO only** first; do not install until live boot,
  networking and storage detection are acceptable.
- Never point the installer at a disk containing data you cannot lose. `wipe`
  mode erases the whole selected disk; `free` mode keeps existing partitions
  but a backup is still strongly recommended.
- On a Windows/BitLocker machine: suspend BitLocker protection or keep the
  recovery key available before changing firmware settings, boot order or
  installing a bootloader. Do not attempt to decrypt or unlock volumes from
  the live session unless you intend to.
- Secure Boot: current amd64 installed systems can use the Debian signed
  shim/GRUB chain; the **live ISO is unsigned** in this cycle, so a firmware
  with Secure Boot enforced will not boot the live ISO unless you temporarily
  disable Secure Boot or boot through a signed chain. Do not claim live Secure
  Boot support on hardware until recorded.
- Keep the machine on AC power; do not interrupt firmware or installer writes.

## Preflight checklist (before booting)

- [ ] Record machine model, CPU architecture (amd64/arm64), firmware version,
      Secure Boot state, RAM and storage controller model.
- [ ] Download the ISO and verify `sha256sum -c astra-os-0.1.0-<arch>.iso.sha256`
      and check `.buildinfo` commit/version.
- [ ] Write the ISO to a USB drive with `dd ... conv=fsync` or a verified
      imaging tool; label the drive.
- [ ] Back up important data and BitLocker recovery keys if dual-booting.
- [ ] Note firmware boot key (F12/Esc/F9) and how to disable/restore Secure
      Boot; keep a rescue USB.
- [ ] Record whether the machine uses UEFI or BIOS/CSM and GPT or MBR.

## Boot validation checklist (live ISO)

- [ ] Firmware menu shows the USB device; boot it in the intended firmware mode.
- [ ] GRUB menu appears with a 5-second timeout and boots Astra OS Live.
- [ ] Serial/VGA console reaches the login prompt and the Control Center
      (or `astra-tui`) starts.
- [ ] Run `astra-selftest`; record the final `ASTRA-SELFTEST:` result.
- [ ] `astra-ctl health` and `astra-ctl hwinfo /var/log/astra-hwinfo.txt`
      succeed; copy the report to a USB drive.
- [ ] Confirm firmware mode in `/sys/firmware/efi` (UEFI present or absent) and
      SecureBoot efivar state if UEFI.
- [ ] Check `systemctl --failed` shows no unexpected units.
- [ ] Test TUI navigation, embedded terminal (`Enter`, `exit`, F10) and
      full-screen Bash hand-off (`h`).

## Networking validation checklist

- [ ] `ip -brief addr`, `ip route`, `cat /etc/resolv.conf`.
- [ ] Wired Ethernet DHCP obtains an address, gateway and DNS.
- [ ] DNS resolution (`getent hosts deb.debian.org`) and HTTPS APT reachability
      (`sudo apt-get update` only if network is desired; this changes nothing
      outside package lists).
- [ ] `nmcli device status` shows the interface connected under NetworkManager
      and no `systemd-networkd` process is active.
- [ ] Static IPv4 can be applied from Network module (`a`) or `nmcli` and
      reverted to DHCP.
- [ ] Wi-Fi: `nmcli device wifi list`, `iw dev`, `rfkill list`; record chipset,
      driver (`readlink /sys/class/net/<if>/device/driver`), firmware package
      installed and whether association/DHCP works.
- [ ] Record kernel firmware messages (`sudo astra-ctl hwinfo ...` as root)
      including missing firmware warnings.

## USB portability checklist

- [ ] From live session, install to a USB disk (wipe mode) with an internal
      disk attached; confirm internal disk partitions/data are untouched.
- [ ] Boot the installed USB disk on the same machine with NVRAM entry and,
      if possible, after clearing/reordering the UEFI boot entry to test the
      removable fallback loader.
- [ ] Boot the USB disk on a second machine (different internal disk layout if
      available) with firmware Secure Boot state recorded.
- [ ] Install a package or create a user/file, power off, reboot and verify
      persistence.
- [ ] Record firmware quirks and any required manual boot entry.

## Storage compatibility checklist

- [ ] Record `lsblk -o NAME,PATH,TRAN,TYPE,SIZE,MODEL,FSTYPE,LABEL,UUID`.
- [ ] Test detection of SATA/AHCI, NVMe and USB disks; note controller driver.
- [ ] If existing LVM/LUKS/RAID partitions exist: confirm installer free-space
      summary reports them and does not modify them; verify partition tables
      and data after install. (Astra does not activate LVM/LUKS/RAID.)
- [ ] Verify `/etc/fstab` uses UUIDs and `/boot/efi` mounts on UEFI.
- [ ] Record any unsupported controller or partition layout under "Known
      incompatible hardware".

## Recovery checklist

- [ ] Boot a live ISO and run `sudo astra-ctl report /tmp/report.txt`;
      inspect errors and failed units.
- [ ] Confirm `astra-boot-repair --disk /dev/sdX` (from live ISO) repairs a
      missing `/boot/grub/grub.cfg` or missing Astra EFI files; back up disk
      image first if valuable.
- [ ] Verify firmware boot menu entries after installation (Astra entry and
      other OS entries preserved).
- [ ] If booting fails: record exact firmware message, whether GRUB appeared,
      `ls /boot` and `/boot/efi` contents via live session, and whether
      `astra-boot-repair` restored boot.

## Data collection commands

```sh
# Full hardware/firmware report (mode 0600 when written to a file):
sudo astra-ctl hwinfo /var/log/astra-hwinfo.txt
# Also: astra-ctl info, astra-ctl health, astra-ctl report, astra-selftest
sudo systemctl --failed --no-pager --plain
sudo dmesg | grep -iE 'firmware|microcode|error|pcie|usb' | tail -n 80
lspci -nnk
lsusb
lsblk -o NAME,TRAN,TYPE,SIZE,MODEL,FSTYPE,LABEL,UUID,MOUNTPOINTS
ip -brief addr; ip route; nmcli device status; iw dev; rfkill list
sudo fwupdmgr get-devices 2>/dev/null || true
uname -a; cat /proc/cmdline
```

Copy `/var/log/astra-hwinfo.txt` (and reports) to external storage; note that
reports can contain machine identifiers and network addresses—review before
sharing publicly.

## Results template

```text
Date (UTC):
Tester:
Machine / board model:
Architecture: amd64 / arm64
Firmware: vendor/version; UEFI or BIOS; Secure Boot: on / off / unsupported
CPU / RAM:
Storage controllers / disks:
Network devices / Wi-Fi chipset + driver:
Astra ISO: version, arch, sha256, buildinfo commit:
Boot media: USB model / optical / VM
Live boot: PASS / FAIL / PARTIAL — notes:
Secure Boot live ISO: PASS / FAIL / N/A — notes:
Secure Boot installed system: PASS / FAIL / N/A — notes:
Installed (internal disk): PASS / FAIL / PARTIAL — notes:
Portable USB (second machine if tested): PASS / FAIL / N/A — notes:
Networking: wired DHCP/DNS/static PASS/FAIL; Wi-Fi PASS/FAIL/N/A — notes:
Storage compatibility: PASS / FAIL / PARTIAL — notes:
Recovery test: PASS / FAIL / N/A — notes:
Suspected known incompatible hardware:
Report files attached:
```

## Known incompatible / problematic hardware

_None recorded yet; add entries only with concrete evidence._
