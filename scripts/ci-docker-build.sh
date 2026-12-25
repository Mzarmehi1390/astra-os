#!/bin/bash
# Runs inside a privileged Debian trixie container to build an Astra ISO.
set -euo pipefail
ARCH="${ARCH:?ARCH must be amd64 or arm64}"
echo "==> Debian container: $(cat /etc/debian_version), arch $(dpkg --print-architecture), target $ARCH"
git config --global --add safe.directory /work || true
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates git build-essential pkg-config \
  live-build debootstrap xorriso squashfs-tools \
  syslinux-common isolinux extlinux mtools dosfstools \
  grub-efi-amd64-bin grub-pc-bin grub2-common \
  qemu-user-static binfmt-support \
  rustc cargo gcc-aarch64-linux-gnu \
  zstd xz-utils file bzip2 unzip cpio
./scripts/build-iso.sh "$ARCH"
