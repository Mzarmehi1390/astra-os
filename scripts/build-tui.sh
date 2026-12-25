#!/usr/bin/env bash
# Build the Astra TUI for a target Debian architecture (amd64 or arm64).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${1:-amd64}"
OUT="${2:-$ROOT_DIR/build/tui/$ARCH/astra-tui}"

case "$ARCH" in
  amd64) RUST_TARGET="x86_64-unknown-linux-gnu" ;;
  arm64) RUST_TARGET="aarch64-unknown-linux-gnu" ;;
  *) echo "usage: $0 <amd64|arm64> [output-binary]" >&2; exit 2 ;;
esac

command -v cargo >/dev/null 2>&1 || { echo "error: cargo is required to build astra-tui" >&2; exit 1; }
HOST_TRIPLE="$(rustc -vV | awk '/^host: / {print $2}')"
CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT_DIR/build/cargo-target}"
export CARGO_TARGET_DIR

cd "$ROOT_DIR/astra-tui"
BUILD_ARGS=(build --release --target "$RUST_TARGET")
if [ -f Cargo.lock ]; then
  BUILD_ARGS+=(--locked)
fi

if [ "$RUST_TARGET" != "$HOST_TRIPLE" ]; then
  if [ "$ARCH" = "arm64" ]; then
    command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 || {
      echo "error: aarch64-linux-gnu-gcc is required for arm64 cross builds" >&2
      exit 1
    }
    export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER="${CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER:-aarch64-linux-gnu-gcc}"
  else
    echo "error: no cross-linker configuration for target $RUST_TARGET" >&2
    exit 1
  fi
fi

echo "==> Building astra-tui for $ARCH ($RUST_TARGET)"
cargo "${BUILD_ARGS[@]}"

BIN="$CARGO_TARGET_DIR/$RUST_TARGET/release/astra-tui"
test -x "$BIN"
mkdir -p "$(dirname "$OUT")"
install -m 0755 "$BIN" "$OUT"
echo "==> TUI binary: $OUT ($(stat -c '%s' "$OUT") bytes)"
