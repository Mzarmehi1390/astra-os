#!/usr/bin/env bash
# Build a bootable Astra OS live ISO with Debian live-build.
#
# Usage: scripts/build-iso.sh <amd64|arm64>
# Environment:
#   ASTRA_BUILD_DIR  override working directory (default build/iso-<arch>)
#   ASTRA_DIST_DIR   override output directory (default dist)
#   ASTRA_KEEP_WORK  set to 1 to keep an existing working directory
#
# Must run as root in an environment with live-build, dpkg-deb, cargo, xorriso,
# debootstrap and (for arm64 cross builds) qemu-user-static + binfmt registered.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${1:-amd64}"
VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
SUITE="${ASTRA_SUITE:-trixie}"
WORK="${ASTRA_BUILD_DIR:-$ROOT_DIR/build/iso-$ARCH}"
DIST="${ASTRA_DIST_DIR:-$ROOT_DIR/dist}"
PKG_DIR="$ROOT_DIR/build/packages/$ARCH"

case "$ARCH" in
  amd64)
    BOOTLOADERS="syslinux,grub-efi"
    BINARY_IMAGE="iso-hybrid"
    LIVE_CONSOLE="console=tty0 console=ttyS0,115200n8"
    ;;
  arm64)
    BOOTLOADERS="grub-efi"
    BINARY_IMAGE="iso-hybrid"
    # QEMU virt and many arm64 boards expose the PL011 UART as ttyAMA0; keep
    # ttyS0 too for 8250-based systems. ttyAMA0 is listed last so /dev/console
    # follows it when present.
    LIVE_CONSOLE="console=tty0 console=ttyS0,115200n8 console=ttyAMA0,115200n8"
    ;;
  *) echo "usage: $0 <amd64|arm64>" >&2; exit 2 ;;
esac

if [ "$(id -u)" -ne 0 ]; then
  echo "error: build-iso.sh must run as root (live-build uses chroot and loop mounts)" >&2
  exit 1
fi
for tool in lb dpkg-deb xorriso debootstrap; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: required tool not found: $tool" >&2; exit 1; }
done
if ! command -v cargo >/dev/null 2>&1; then
  echo "error: cargo is required to build astra-tui" >&2
  exit 1
fi

# Common live kernel command line for every boot entry we generate.
# 'persistence' is included: live-boot uses it when a persistence volume exists
# and silently continues without one when it does not.
COMMON_LIVE="boot=live components quiet $LIVE_CONSOLE username=astra hostname=astra user-fullname=Astra locales=en_US.UTF-8 keyboard-layouts=us timezone=UTC persistence astra.autotest=auto"
FAILSAFE_LIVE="boot=live components debug $LIVE_CONSOLE username=astra hostname=astra user-fullname=Astra locales=en_US.UTF-8 keyboard-layouts=us timezone=UTC persistence astra.autotest=auto"

if [ "${ASTRA_KEEP_WORK:-0}" != "1" ] || [ ! -d "$WORK/config" ]; then
  rm -rf "$WORK"
  mkdir -p "$WORK"
  cp -a "$ROOT_DIR/live-build/config/." "$WORK/config/"
else
  # Refresh static configuration while keeping downloaded package cache.
  cp -a "$ROOT_DIR/live-build/config/." "$WORK/config/"
  rm -rf "$WORK/config/packages.chroot"
fi
# Git checkouts vary in whether executable bits survived; live-build only runs
# executable hooks, so set the bits explicitly in the build tree.
chmod +x "$WORK"/config/hooks/live/*.hook.* "$WORK"/config/hooks/normal/*.hook.* 2>/dev/null || true

# Customise live-build's bootloader templates BEFORE the ISO is generated:
# deterministic menu timeouts (so UEFI/BIOS boot unattended) and Astra branding.
if [ -d /usr/share/live/build/bootloaders ]; then
  rm -rf "$WORK/config/bootloaders"
  cp -a /usr/share/live/build/bootloaders "$WORK/config/bootloaders"
  while IFS= read -r -d '' f; do
    sed -i \
      -e 's/Debian GNU\/Linux/Astra OS/g' \
      -e 's/Debian Live/Astra OS Live/g' \
      -e 's/^timeout [0-9][0-9]*/timeout 50/' \
      -e 's/^set timeout=.*/set timeout=5/' \
      -e 's/^set default=.*/set default=0/' \
      "$f"
  done < <(find "$WORK/config/bootloaders" -type f \( -name '*.cfg' -o -name '*.conf' -o -name '*.txt' -o -name '*.html' \) -print0)
  # live-build's GRUB config.cfg probes optional video/font/theme modules that
  # fail or hang on headless firmware (notably arm64 UEFI with AAVMF). Replace
  # it with a minimal text-mode menu; the generated grub.cfg keeps all
  # menuentries and kernel command lines.
  while IFS= read -r -d '' f; do
    if grep -qE 'feature_default_font_path|^[[:space:]]*set default=' "$f"; then
      printf '%s\n' \
        'set default=0' \
        'set timeout=5' \
        'set timeout_style=menu' \
        'terminal_output console' > "$f"
      echo "==> Replaced GRUB template with minimal text-mode config: ${f#"$WORK/config/bootloaders/"}"
    fi
  done < <(find "$WORK/config/bootloaders" -type f -name 'config.cfg' -print0)
  echo "==> Customised live-build bootloader templates (5s timeout, Astra branding)"
else
  echo "warning: /usr/share/live/build/bootloaders not found; boot menus keep upstream defaults" >&2
fi

# GRUB EFI configurations load this font for the graphical/text menu; ship it
# at the ISO path they expect.
if [ -f /usr/share/grub/unicode.pf2 ]; then
  mkdir -p "$WORK/config/includes.binary/boot/grub/fonts"
  cp /usr/share/grub/unicode.pf2 "$WORK/config/includes.binary/boot/grub/fonts/unicode.pf2"
  echo "==> Added GRUB unicode.pf2 font to the ISO includes"
else
  echo "warning: /usr/share/grub/unicode.pf2 not found in build environment" >&2
fi

ASTRA_COMMIT="$(git -C "$ROOT_DIR" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"
export ASTRA_VERSION="$VERSION" ASTRA_ARCH="$ARCH" ASTRA_SUITE="$SUITE" ASTRA_COMMIT
mkdir -p "$WORK/config/includes.binary"
{
  echo "name=Astra OS"
  echo "version=$VERSION"
  echo "architecture=$ARCH"
  echo "suite=$SUITE"
  echo "commit=$ASTRA_COMMIT"
  echo "uefi_secure_boot=enabled"
  echo "built_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$WORK/config/includes.binary/.astra-build-info"

echo "==> Building Astra native packages ($ARCH)"
bash "$ROOT_DIR/scripts/build-packages.sh" "$ARCH" "$PKG_DIR"
mkdir -p "$WORK/config/packages.chroot"
cp "$PKG_DIR"/*.deb "$WORK/config/packages.chroot/"
cp "$ROOT_DIR/live-build/packages/$ARCH.list" "$WORK/config/package-lists/astra-arch.list.chroot"

cd "$WORK"
LB_EXTRA=()
if [ "$ARCH" != "$(dpkg --print-architecture)" ]; then
  QEMU_STATIC="$(command -v qemu-aarch64-static || true)"
  if [ -z "$QEMU_STATIC" ]; then
    echo "error: qemu-aarch64-static is required for $ARCH cross builds" >&2
    exit 1
  fi
  if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    echo "error: binfmt_misc entry qemu-aarch64 is not registered" >&2
    exit 1
  fi
  # live-build passes these to debootstrap and installs the static emulator
  # inside the foreign chroot.
  LB_EXTRA+=(--bootstrap-qemu-arch aarch64 --bootstrap-qemu-static "$QEMU_STATIC")
fi

echo "==> Configuring live-build for $ARCH (Debian $SUITE)"
lb config noauto \
  --mode debian \
  --distribution "$SUITE" \
  --architecture "$ARCH" \
  --binary-images "$BINARY_IMAGE" \
  --bootloaders "$BOOTLOADERS" \
  --linux-packages linux-image \
  --linux-flavours "$ARCH" \
  --archive-areas "main contrib non-free-firmware" \
  --parent-archive-areas "main contrib non-free-firmware" \
  --apt-recommends false \
  --apt-indices false \
  --debian-installer none \
  --memtest none \
  --win32-loader false \
  --initsystem systemd \
  --initramfs live-boot \
  --binary-filesystem fat32 \
  --chroot-filesystem squashfs \
  --chroot-squashfs-compression-type zstd \
  --checksums sha256 \
  --bootappend-live "$COMMON_LIVE" \
  --bootappend-live-failsafe "$FAILSAFE_LIVE" \
  --image-name "astra-os-${VERSION}-${ARCH}" \
  --iso-application "Astra OS" \
  --iso-preparer "Astra OS build system" \
  --iso-publisher "Astra OS" \
  --iso-volume "ASTRA_OS_${VERSION}_${ARCH}" \
  --uefi-secure-boot enable \
  "${LB_EXTRA[@]}"

echo "==> Running live-build (this downloads Debian $SUITE packages)"
lb build 2>&1 | tee "$WORK/astra-build.log"

if ! grep -q 'UEFI Secure Boot support enabled' "$WORK/astra-build.log"; then
  echo "error: live-build did not report UEFI Secure Boot support enabled (signed shim/GRUB missing?)" >&2
  exit 1
fi
echo "==> Verified live-build used the signed UEFI Secure Boot shim/GRUB chain"

ISO_SRC="$(find "$WORK" -maxdepth 1 -type f -name '*.iso' ! -name '*test*' | head -n 1 || true)"
if [ -z "$ISO_SRC" ] || [ ! -s "$ISO_SRC" ]; then
  echo "error: live-build finished without producing an ISO in $WORK" >&2
  exit 1
fi

# Confirm that pre-ISO customisation reached the produced image.
if command -v xorriso >/dev/null 2>&1; then
  rm -f "$WORK/iso-build-info" "$WORK/iso-grub.cfg"
  xorriso -indev "$ISO_SRC" -osirrox on -extract /.astra-build-info "$WORK/iso-build-info" >/dev/null 2>&1 || true
  if [ -s "$WORK/iso-build-info" ]; then
    echo "==> ISO provenance: $(tr '\n' ' ' < "$WORK/iso-build-info")"
  else
    echo "warning: .astra-build-info was not found on the ISO" >&2
  fi
  xorriso -indev "$ISO_SRC" -osirrox on -extract /boot/grub/grub.cfg "$WORK/iso-grub.cfg" >/dev/null 2>&1 || true
  if [ -s "$WORK/iso-grub.cfg" ]; then
    grep -E '^set (timeout|default)' "$WORK/iso-grub.cfg" | head -n 4 | sed 's/^/==> ISO GRUB: /' || true
  fi
fi

mkdir -p "$DIST"
ISO_OUT="$DIST/astra-os-${VERSION}-${ARCH}.iso"
install -m 0644 "$ISO_SRC" "$ISO_OUT"
( cd "$DIST" && sha256sum "astra-os-${VERSION}-${ARCH}.iso" > "astra-os-${VERSION}-${ARCH}.iso.sha256" )

cat > "$DIST/astra-os-${VERSION}-${ARCH}.buildinfo" <<EOF
name=Astra OS
version=$VERSION
architecture=$ARCH
suite=$SUITE
commit=$ASTRA_COMMIT
uefi_secure_boot=enabled
iso=astra-os-$VERSION-$ARCH.iso
iso_bytes=$(stat -c '%s' "$ISO_OUT")
iso_sha256=$(sha256sum "$ISO_OUT" | awk '{print $1}')
built_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

echo "==> ISO: $ISO_OUT ($(stat -c '%s' "$ISO_OUT") bytes)"
echo "==> SHA256: $(awk '{print $1}' "$DIST/astra-os-${VERSION}-${ARCH}.iso.sha256")"
