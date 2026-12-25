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

if [ "$ARCH" = "arm64" ]; then
  # Register the aarch64 binfmt handler inside this privileged container so
  # live-build's foreign chroot can execute arm64 binaries.
  mkdir -p /proc/sys/fs/binfmt_misc
  if ! mountpoint -q /proc/sys/fs/binfmt_misc; then
    mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc || true
  fi
  update-binfmts --enable qemu-aarch64 || true
  ls -l /proc/sys/fs/binfmt_misc/ || true
fi

set +e
bash ./scripts/build-iso.sh "$ARCH"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "::group::Build failure diagnostics"
  log="/work/build/iso-$ARCH/astra-build.log"
  if [ -f "$log" ]; then
    echo "--- last 70 lines of astra-build.log ($(wc -l < "$log") lines) ---"
    tail -n 70 "$log" | sed 's/^/| /' || true
    echo "--- apt/dpkg failures ---"
    grep -n -E 'dpkg: error|Errors were encountered|E: |error:|failed' "$log" | tail -n 40 || true
  else
    echo "no build log at $log"
  fi
  for f in "/work/build/iso-$ARCH/chroot/var/log/dpkg.log" "/work/build/iso-$ARCH/chroot/var/log/apt/term.log"; do
    if [ -f "$f" ]; then
      echo "--- tail of $f ---"
      tail -n 35 "$f" | sed 's/^/| /' || true
    fi
  done
  echo "::endgroup::"
fi
exit "$rc"
