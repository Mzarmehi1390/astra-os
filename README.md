# Astra OS

A lightweight, complete, text-only Linux distribution built on Debian Stable
(Trixie), with a professional terminal control center (including an embedded
PTY-backed Bash terminal), APT/DPKG package management, Debian Live
persistence, a text-mode installer for internal, portable USB and dual-boot
disks (including Windows-like/LVM fixture validation), BIOS and UEFI
bootloader recovery tooling, signed Secure Boot live/installed/portable chains
for amd64 and arm64 (QEMU-verified; physical hardware unverified), redacted
machine-readable hardware diagnostics and reproducible QEMU validation.

Astra OS has **no desktop environment, no X11 and no Wayland**. It boots to a
fast console: `systemd` manages the system, NetworkManager manages networking,
and the **Astra Control Center** (`astra-tui`) is the primary interface on
`tty1`. Full Bash access is available from the Control Center's Shell module
and from normal getty logins on `tty2` and above.

## What is in the box

| Component | Implementation |
|---|---|
| Base | Debian Stable (Trixie) via `debootstrap` + Debian Live `live-build` |
| Kernel / init | Debian `linux-image` + `initramfs-tools` + `live-boot` |
| Init / services | `systemd`, systemd presets, lean service policy |
| Packages | `apt`, `dpkg`, Debian repositories (`main`, `contrib`, `non-free-firmware`) |
| Networking | `network-manager`, `wpasupplicant`, `iproute2` (Wi-Fi controls via `nmcli` with passwords via stdin; duplicate `systemd-networkd` disabled; `astra-loopback.service` sets up loopback; firmware packages cover Intel/Atheros/Broadcom/Realtek/free and MediaTek Wi-Fi) |
| Live boot | `live-boot`, `live-config`; 5-second boot menu; persistence volume support |
| Storage | `parted`, `gdisk`, `e2fsprogs`, `dosfstools`, `mtools`, `rsync`, `lsblk`; detects and preserves existing LVM PV/LUKS/RAID partitions without activating them |
| Bootloader | GRUB (BIOS `i386-pc` and UEFI `x86_64-efi` on amd64; UEFI `arm64-efi` on arm64); signed Debian shim + signed GRUB Secure Boot chain in the live ISO and on installed/portable systems for amd64 and arm64 (QEMU-verified); removable fallback loader; existing-OS fallback preserved in free-space installs; `astra-boot-repair` recovery tool for UEFI and BIOS (including missing kernel/initramfs restoration); installed GRUB menu includes a single-user recovery shell entry (`init=/bin/bash`, physical console, no password) |
| Control Center | Rust + Ratatui + Crossterm (`astra-tui`), with an embedded PTY-backed Bash terminal (`portable-pty` + `vt100`) and full-screen Bash hand-off |
| Installer | Text-mode `astra-installer` (whiptail + mature system tools) with dynamic space validation, whole-disk/LV safeguards, pre-write device/layout revalidation, dual-boot detection, LVM/LUKS preservation notes, portable USB installation, `--password-file` unattended credentials, and post-install verification |
| Management CLI | `astra-ctl` (including redacted human and `--machine` `hwinfo` hardware reports, `boot-status`, `storage`, `network status|repair`, local `user` management/audit and package repair with lock detection), `astra-selftest`, `astra-autotest`, `astra-persistence`, `astra-bench` (standardized multi-sample metrics with explicit boot-time status), `astra-firstboot`, `astra-network-test`, `astra-boot-repair` |
| First boot & recovery | One-time `astra-firstboot` setup wizard (interactive and unattended); health checks and user/fstab/boot consistency audits, diagnostic reports, package/boot repair, installed GRUB single-user recovery shell entry, BIOS+UEFI recovery evidence, persistent logs and recovery guidance |
| Packaging | Native `.deb` packages: `astra-base-files`, `astra-tui`, `astra-installer` |
| Automation | GitHub Actions: unit tests, security audit, ShellCheck, amd64/arm64 ISO builds with `uefi_secure_boot=enabled` metadata, release integrity, QEMU live/install/persistence/portable-USB/network/dual-boot/Windows-like/LVM/Secure-Boot (amd64+arm64)/benchmark tests, and BIOS+UEFI bootloader recovery |

## Repository layout

```
VERSION                          Release version (0.1.0)
astra-tui/                       Rust Control Center + unit tests
packages/astra-base-files/       OS identity, defaults, astra-ctl/selftest/autotest
packages/astra-tui/              Debian packaging for the Control Center binary
packages/astra-installer/        Text-mode installer and its helper library
live-build/                      Debian Live configuration (packages, hooks, preseed)
scripts/build-iso.sh             Reproducible ISO build entry point
scripts/build-packages.sh        Builds all Astra .deb packages for one architecture
scripts/build-tui.sh             Builds astra-tui natively or cross-compiled
scripts/build-dualboot-os.sh     Builds a real existing-Debian-OS disk fixture
scripts/build-windows-fixture.sh Builds a Windows-like/BitLocker-style GPT fixture
scripts/build-lvm-fixture.sh     Builds an LVM PV/VG/LV storage fixture
scripts/verify-release-artifacts.sh  Validates ISOs, checksums and buildinfo
scripts/make-test-iso.sh         Adds an automation trigger to a copy of an ISO
tests/                           Syntax, security, config, unit, installer and QEMU test suites
docs/                            User guide, architecture, testing, hardware, hardware kit, Secure Boot and release docs
.github/workflows/ci.yml         CI build and test pipeline
```

## Quick start with the release ISO

1. Download `astra-os-0.1.0-amd64.iso` or `astra-os-0.1.0-arm64.iso` and its
   `.sha256` file.
2. Verify: `sha256sum -c astra-os-0.1.0-amd64.iso.sha256`.
3. Write to a USB drive (destroys the drive's contents):
   `sudo dd if=astra-os-0.1.0-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync`
4. Boot the USB drive in BIOS or UEFI mode. On amd64 the hybrid ISO boots both.
   The ISO includes the signed Secure Boot chain on both architectures
   (QEMU-verified; physical firmware is unverified—if a particular machine
   rejects it, record the firmware error and boot with Secure Boot disabled).
   On arm64, boot in UEFI mode from a UEFI-capable board or VM (see
   [docs/USER-GUIDE.md](docs/USER-GUIDE.md) for hardware notes).
5. Live boot logs in automatically on `tty1` as `astra` and starts the Control
   Center. Press **i** on Overview (or run `astra-installer` in Bash) to install
   to a disk.
6. After an installation, the first `tty1` login runs the one-time
   `astra-firstboot` setup wizard (hostname, timezone/NTP, locale, keyboard,
   network status and health check) before starting the Control Center.

See [docs/USER-GUIDE.md](docs/USER-GUIDE.md) for persistence, installation
modes, portable USB, dual-boot and recovery use, keybindings and
troubleshooting, plus [docs/SECURITY.md](docs/SECURITY.md),
[docs/HARDWARE.md](docs/HARDWARE.md),
[docs/HARDWARE-TESTING.md](docs/HARDWARE-TESTING.md),
[docs/SECURE-BOOT.md](docs/SECURE-BOOT.md),
[docs/RELEASING.md](docs/RELEASING.md) and
[docs/PERFORMANCE.md](docs/PERFORMANCE.md).

## Building from source

Requirements: a privileged environment (root or Docker `--privileged`) with
Debian Trixie `live-build`, `debootstrap`, `xorriso`, `squashfs-tools`, Rust
and Cargo (and `qemu-user-static` + `gcc-aarch64-linux-gnu` for arm64).

```sh
sudo bash scripts/build-iso.sh amd64     # writes dist/astra-os-0.1.0-amd64.iso
sudo bash scripts/build-iso.sh arm64     # cross build; needs binfmt + qemu-user-static
```

The ISO is assembled entirely by Debian Live. Astra's own `.deb` packages are
built first and installed into the live root filesystem through live-build's
local package mechanism. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

Run the local test suites without building an ISO:

```sh
cargo test --manifest-path astra-tui/Cargo.toml
bash tests/check-syntax.sh
bash tests/config-validate.sh
bash tests/security-audit.sh
bash tests/unit/test-installer.sh
bash tests/unit/test-core.sh
```

## Status and verification

The status of each capability — compiled, built, boot-tested, installed and
functionally tested — is recorded honestly in [docs/TESTING.md](docs/TESTING.md)
and updated by CI runs. Measured resource usage and TUI/terminal responsiveness
are recorded with their methodology in [docs/PERFORMANCE.md](docs/PERFORMANCE.md).
Hardware compatibility evidence levels are documented in
[docs/HARDWARE.md](docs/HARDWARE.md) and the physical test kit in
[docs/HARDWARE-TESTING.md](docs/HARDWARE-TESTING.md); Secure Boot status
(signed live/installed/portable chains on amd64 and arm64, QEMU-verified,
physical firmware unverified) is in [docs/SECURE-BOOT.md](docs/SECURE-BOOT.md).
Release procedure, RC checklist and artifact validation are in
[docs/RELEASING.md](docs/RELEASING.md). The security model, hardening defaults,
audit results and residual limitations are documented in
[docs/SECURITY.md](docs/SECURITY.md). Physical validation, the only remaining
hardware evidence gap, is explicitly tracked as pending.
A component is not claimed as working unless a test or build produced evidence
for it.

## License

MIT — see [LICENSE](LICENSE). Debian packages included in the image retain
their own licenses.
