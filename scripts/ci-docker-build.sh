#!/bin/bash
# Runs inside a privileged Debian trixie container to build an Astra ISO.
set -euo pipefail
ARCH="${ARCH:?ARCH must be amd64 or arm64}"
echo "==> Debian container: $(cat /etc/debian_version), arch $(dpkg --print-architecture), target $ARCH"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates git curl build-essential pkg-config \
  live-build debootstrap xorriso squashfs-tools \
  syslinux-common isolinux extlinux mtools dosfstools \
  grub-efi-amd64-bin grub-pc-bin grub2-common \
  qemu-user-static binfmt-support \
  gcc-aarch64-linux-gnu libc6-dev-arm64-cross \
  zstd xz-utils file bzip2 unzip cpio
git config --global --add safe.directory /work || true

# Use rustup so the toolchain is current and includes the arm64 sysroot for
# cross-compiling astra-tui.
export RUSTUP_HOME=/root/.rustup CARGO_HOME=/root/.cargo
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs -o /tmp/rustup-init.sh
sh /tmp/rustup-init.sh -y --profile minimal --default-toolchain stable --no-modify-path
export PATH="/root/.cargo/bin:$PATH"
if [ "$ARCH" = "arm64" ]; then
  rustup target add aarch64-unknown-linux-gnu
fi
rustc --version
cargo --version

bash ./scripts/build-iso.sh "$ARCH"
