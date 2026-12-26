# Astra OS User Guide

## 1. Booting the live medium

Astra OS boots from a USB drive written from the hybrid ISO. On amd64 the
same ISO boots on BIOS and UEFI systems. On arm64 only UEFI boot is supported;
use a UEFI-capable board or a UEFI virtual machine with the generic arm64
image. ARM64 hardware is fragmented: generic UEFI systems (including QEMU
`virt` with AAVMF/EDK2 firmware) are the supported target; device-specific
firmware, device trees or boot flows are not claimed.

Boot menu entries:

- **Astra OS Live** — normal live session.
- **Astra OS Live (failsafe)** — verbose boot with debugging output.

The live boot command line enables both the VGA console (`tty0`) and serial
consoles (`ttyS0`, 115200 baud; plus `ttyAMA0` on arm64 for PL011 UARTs such
as QEMU `virt`), and includes the `persistence` option. `live-boot` uses a
persistence volume when one exists and boots normally without one when it
does not. Installed systems use the same console setup through
`/etc/default/grub`.

The live session logs in automatically on `tty1` as user `astra` and starts
the Control Center. Other virtual terminals (`Ctrl+Alt+F2` …) give a normal
login prompt. The live user has passwordless `sudo`, as is standard for
Debian Live.

## 2. The Astra Control Center

The Control Center (`astra-tui`) is a keyboard-only terminal interface. It
starts automatically on `tty1` after login (live or installed). To skip it and
get a normal login shell, set `ASTRA_NO_TUI=1` before login (for example from
the shell on `tty2`, put `export ASTRA_NO_TUI=1` in `~/.profile`).

### Navigation

| Key | Action |
|---|---|
| `1` … `9` | Jump directly to a module |
| `←` `→` / `Tab` `Shift+Tab` | Previous / next module |
| `↑` `↓` `PgUp` `PgDn` `Home` `End` | Move selection or scroll |
| `Enter` | Activate selected item |
| `r` | Refresh data from the system |
| `Esc` | Cancel dialog / clear filter |
| `F1` or `?` | Keyboard reference |
| `q` or `Ctrl+C` | Quit the Control Center |

### Modules

- **Overview** — real-time OS identity, hostname, kernel, uptime, CPU usage,
  memory and root-disk meters, network addresses, failed systemd units and
  installed package count. On a live medium, press `i` to start the installer.
- **Hardware** — CPU, memory, firmware/DMI identity, kernel command line, root
  filesystem, network addresses, PCI and USB device lists.
- **Packages** — installed packages from `dpkg-query`. `/` filters installed
  packages (`c` or `Esc` clears), `s` searches available packages in the
  configured repositories (press `u` first if package lists are missing),
  `Enter` installs the selected search result, `i` installs by name, `x`
  removes the selected installed package, `v` shows APT policy/repository and
  package metadata, `u` updates package lists and `U` upgrades packages.
  Package lists are not shipped in the image (to keep it small), so press `u`
  once before searching or installing new packages.
- **Network** — NetworkManager devices and Wi-Fi networks. `c` connects to the
  selected network (asks for a password for secured networks), `d` disconnects
  the active connection, `s` rescans Wi-Fi, `w` toggles the Wi-Fi radio, `i`
  shows real interface, route, DNS and NetworkManager diagnostics, `g` pings
  the default IPv4 gateway, and `a` configures a validated static IPv4
  address/prefix and optional gateway on the active connection via `nmcli`
  (and brings the connection up). Wired connections are brought up
  automatically by NetworkManager.
- **Services** — systemd services with active and enablement states. `s` start,
  `x` stop, `t` restart, `e` enable, `d` disable; `/` and `c` filter the list.
  Stopping, restarting and disabling ask for confirmation. Press `p` to switch
  to the **Processes** view, which lists real processes sorted by CPU with
  user, CPU%, memory%, RSS, state and command. `k` sends SIGTERM and `K` sends
  SIGKILL after confirmation; PID 1 and the Control Center process itself are
  protected. Press `p` again or `Esc` to return to services.
- **Storage** — `lsblk` block-device view with sizes, filesystem types,
  labels, models and mountpoints. `m` mounts the selected unmounted filesystem
  under `/mnt/astra/<name>`, `u` safely unmounts a single non-system
  mountpoint after confirmation (root, `/boot`, `/boot/efi` and live-medium
  mounts are protected), and `v` shows detailed `lsblk`/`blkid`/`df` output
  for the selected device.
- **Settings** — hostname (`hostnamectl set-hostname`), timezone
  (`timedatectl set-timezone`), NTP (`timedatectl set-ntp`), console keyboard
  layout (`localectl set-keymap`), system locale (`localectl set-locale`) and
  **Users and permissions** (Enter on that row). Inputs are validated against
  the system's own timezone, keymap and locale lists. In the Users view: `n`
  creates an account (username, full name, masked password; uses `adduser`
  and `chpasswd` via stdin), `p` sets a password, `g` adds a supplementary
  group (`usermod -aG`, warns for `sudo`/`astra-tui`), `x` deletes the
  selected non-root, non-current account and home directory (`userdel -r`)
  after confirmation, and `v` shows identity, groups and home permissions.
  `Esc` returns to Settings.
- **Maintenance** — update package lists, upgrade packages, clean the APT
  cache, autoremove unused packages, repair package state (`astra-ctl repair`
  → `dpkg --configure -a`, `apt-get -f install -y`, `apt-get check`), view
  recent error-priority system logs, run a system health check, generate a
  diagnostic report, vacuum the journal to 32 MiB, trim mounted filesystems,
  reboot and power off. Destructive or disruptive actions ask for
  confirmation.
- **Shell** — press `Enter` to hand the real console to a Bash login shell.
  Job control, line editing, colour output and resizing work normally. Type
  `exit` or press `Ctrl+D` to return to the Control Center. The Control Center
  does not emulate a terminal; it temporarily leaves its alternate screen,
  runs Bash with a real controlling terminal, and resumes afterwards.

### Privileges

System-changing actions require root. The Control Center uses passwordless
`sudo` only for `/usr/bin/astra-tui` and `/usr/bin/astra-firstboot`, granted to
members of the `astra-tui` group. The installer adds the administrator to this
group. The Shell module
starts Bash as the account that launched the Control Center: when the TUI was
started as root via `sudo`, Bash drops privileges back to that account with
`initgroups`/`setgid`/`setuid`, so normal shell work is unprivileged; use
`sudo` for admin commands there. Bash runs in its own foreground process
group on the real terminal, so job control and signals behave normally.

Passwords entered in the Control Center or first-boot wizard are passed to
`chpasswd` over stdin, not on the command line. The installer locks direct
`root` password login on installed systems; administrators use their named
account with `sudo`. See [SECURITY.md](SECURITY.md) for the full trust model
and hardening defaults.

If the Control Center is started directly without root or the `astra-tui`
group, browsing modules still works; changing actions display an error asking
you to start it as root.

## 2b. First-boot setup

Installed systems carry `/etc/astra/first-boot`. On the first `tty1` login,
`astra-firstboot` runs before the Control Center and guides through hostname,
timezone (and enabling NTP), system locale, console keyboard layout, network
status and system health validation. Cancelling leaves the marker so setup is
offered again on the next login. After completion the marker is removed,
`/etc/astra/firstboot-complete` records the timestamp and version, and the
Control Center starts.

`astra-firstboot --unattended` validates the current values and health without
prompts (used by automated tests); `astra-firstboot --check` verifies the tool.
All settings remain editable later in Settings and Network.

## 3. Installation

Start `astra-installer` from the live session (`i` on Overview, or the command
in Bash). The installer uses mature tools: `parted`, `wipefs`, `mkfs.ext4`,
`mkfs.vfat`, `rsync`, `chroot`, `grub-install`, `update-grub` and `os-prober`.

### Modes

- **Erase disk (wipe)** — erases the whole selected disk.
  - UEFI: GPT with a 512 MiB FAT32 EFI System Partition and an ext4 root
    partition using the remaining space.
  - BIOS: msdos table with one bootable ext4 root partition; GRUB is installed
    to the disk boot sector.
- **Use unallocated space (free / dual boot)** — keeps every existing
  partition untouched and creates one new ext4 root partition inside the
  largest contiguous free region. Requirements:
  - free space equal to the live system size plus a 512 MiB safety margin
    (never less than 3 GiB), measured at install time;
  - UEFI: a GPT disk with an existing EFI System Partition (reused, not
    formatted);
  - BIOS: an msdos partition table.
  Shrink an existing partition from your current OS first if there is no free
  space. Before writing, the installer runs `os-prober` and lists detected
  operating systems in the confirmation summary. During installation the
  target's firmware boot entries are added under the name `astra`, and
  `update-grub` runs with `os-prober` enabled so existing operating systems
  appear in the GRUB menu. On UEFI systems the installer also installs the
  standard fallback loader (`/EFI/BOOT/BOOTX64.EFI` on amd64,
  `/EFI/BOOT/BOOTAA64.EFI` on arm64) for whole-disk installs, or when no other
  fallback loader exists, so firmware can boot Astra even if its NVRAM entry is
  missing or reordered; dual-boot systems keep an existing fallback loader.

### Portable USB installations

Select a USB disk for `wipe` mode to create a self-contained portable Astra OS
on that disk (or use `free` mode to preserve existing partitions on it). The
disk's transport (`usb`, `sata`, `nvme`, …) is shown before installation. Only
the selected disk is modified; the host computer's disks are untouched. On
UEFI systems the removable fallback loader and BIOS boot code make the disk
bootable on other computers, while an NVRAM entry is added on the current
computer. A portable USB install keeps installed packages, files, settings and
accounts across reboots like an internal installation.

### Safeguards

- Only block devices reported as disks are offered; the disk hosting the
  running live medium is rejected (booting with `toram` avoids that).
- The disk's model, size, transport, partition table and current layout are
  shown before any write, together with the required space computed from the
  actual live root size.
- Whole-disk mode requires an explicit confirmation and typing the disk path;
  unattended mode requires both `--unattended` and `--yes`.
- Long operations are logged to `/var/log/astra-installer.log` (and copied to
  the installed system, including on failed attempts when the target is still
  mounted). `SIGINT`/`SIGTERM` and errors trigger clean recursive unmounts and
  print recovery guidance; the live system is never modified.
- After configuration the installer verifies the root UUID, fstab, administrator
  account and locked root password, `sudo`, `astra-tui` and `astra-firstboot`
  group membership, kernel/initramfs images, GRUB menu references to the root
  UUID and a kernel, GRUB/EFI files and fallback loader, `sudoers`, first-boot
  marker and Astra userland before reporting success.
- Installed systems get a fresh machine-id, a normal login prompt on `tty1`
  (no live autologin), locked root password login, a standard sudo setup, and
  the narrow `astra-tui` group rules.

The installer does not configure Secure Boot keys. On amd64, GRUB EFI binaries
are installed; if firmware enforces Secure Boot, disable it or enroll the
installed GRUB through firmware setup. BIOS+UEFI dual-firmware installations
on a single amd64 disk are not performed: boot the installer in the firmware
mode you intend to use.

### Unattended installation (automation/repair)

```sh
sudo astra-installer --unattended --yes --mode wipe --disk /dev/vda \
  --hostname astra --fullname "Astra User" --username astra --password 'secret'
```

Use `--mode free` to install into free space. Unattended mode never reboots.

## 4. Live persistence

Debian Live `live-boot` provides persistence. The boot command line includes
`persistence`, so any partition/filesystem labelled `persistence` with a valid
`persistence.conf` is used automatically. Astra includes
`astra-persistence` to inspect, verify and create persistence volumes:

```sh
sudo astra-persistence status          # devices, active mount, config
sudo astra-persistence verify          # verify the running live persistence
sudo astra-persistence create /dev/sdX2 --yes   # ERASES /dev/sdX2
```

`create` formats the selected unmounted partition (or unpartitioned disk) as
ext4 with label `persistence` and writes `persistence.conf` containing
`/ union`; without `--yes` it asks for confirmation and shows the device size.
The live validation tests create the volume with this tool, reboot twice and
verify the marker and configuration with `astra-persistence verify`.

The equivalent manual steps for a second partition (`/dev/sdX2`; this erases
that partition) are:

```sh
sudo mkfs.ext4 -L persistence /dev/sdX2
sudo mkdir -p /mnt/persist
sudo mount /dev/sdX2 /mnt/persist
echo "/ union" | sudo tee /mnt/persist/persistence.conf
sudo umount /mnt/persist
```

With `/ union`, filesystem changes (packages installed, `/etc` edits, home
files) survive reboots. Use `nopersistence` at boot or a separate boot entry
if you want a clean live session. As documented by Debian Live, `/lib` and
`/lib/live` cannot be persisted separately; use `/ union` for full
persistence. Partitioning your USB drive is left to standard tools such as
`parted`/`gparted` so the existing ISO partition is preserved.

## 5. Networking

NetworkManager manages interfaces. Wired Ethernet uses DHCP automatically.
Wi-Fi is managed from the Network screen or with `nmcli`, for example:

```sh
nmcli device wifi list
nmcli device wifi connect "SSID" password "passphrase"
nmcli connection show --active
```

Static IPv4 can be configured from the Network screen (`a`, validated CIDR and
optional gateway, applied through `nmcli` and brought up immediately) or with
`nmcli`. The `i` key shows interface addresses, routes, DNS servers and
NetworkManager device details; `g` pings the default IPv4 gateway. VPN and
other advanced NetworkManager features remain available through `nmcli` in the
Shell module.

## 6. Software management

APT is configured for Debian Stable (Trixie) `main`, `contrib` and
`non-free-firmware`, plus `trixie-updates` and `trixie-security`, over HTTPS
with mandatory repository signature verification. Package lists are removed
from the image at build time; update them first:

```sh
sudo apt update
sudo apt install <package>
```

Astra's own packages are architecture-specific (`astra-tui`) or architecture
independent (`astra-base-files`, `astra-installer`) and are managed by
APT/DPKG like any other package (`dpkg -l 'astra-*'`).

For diagnostics, maintenance and repair:

```sh
astra-ctl health               # read-only system health checks
astra-ctl logs 200             # error-priority journal entries from this boot
astra-ctl report               # full diagnostic report to stdout
sudo astra-ctl report /var/log/astra-report.txt   # written with mode 0600
sudo astra-ctl repair          # dpkg --configure -a, apt-get -f install, apt-get check
astra-bench                    # reproducible resource and TUI measurements
```

## 7. Troubleshooting

- **Nothing on screen / serial only**: ensure the display is connected to the
  primary console; kernel messages go to `tty0` and `ttyS0` (115200 8N1). On
  serial, log in at the `ttyS0` prompt.
- **Control Center does not start**: check `tty1`, or run `astra-tui` from a
  shell; inspect `/var/log/astra-installer.log` for installation issues.
- **First-boot setup did not finish**: log in on `tty1` again or run
  `sudo astra-firstboot`; `astra-firstboot --unattended` validates the current
  settings and health without prompts.
- **Wi-Fi controls report a polkit or privilege error**: start `astra-tui`
  via `sudo astra-tui` or ensure the user is in the `astra-tui` group.
- **Installer refuses the target disk**: if it hosts the running live medium,
  boot with `toram` (copies the live image to RAM) or choose another disk.
- **Broken package state after an interrupted update**: run
  `sudo astra-ctl repair` or Maintenance → Repair package state.
- **Self-test**: run `astra-selftest` (or `astra-ctl selftest`); it prints
  machine-readable `ASTRA-SELFTEST:` lines and a final PASS/FAIL.
- **Security model and hardening**: see [SECURITY.md](SECURITY.md).
- **Performance measurements and methodology**: see
  [PERFORMANCE.md](PERFORMANCE.md).
