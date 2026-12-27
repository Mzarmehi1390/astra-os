#!/usr/bin/env bash
# Build the Astra OS native .deb packages for one target architecture.
# Usage: scripts/build-packages.sh <amd64|arm64> [output-directory]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${1:-amd64}"
OUT="${2:-$ROOT_DIR/build/packages/$ARCH}"
VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"

case "$ARCH" in
  amd64|arm64) ;;
  *) echo "usage: $0 <amd64|arm64> [output-directory]" >&2; exit 2 ;;
esac

command -v dpkg-deb >/dev/null 2>&1 || { echo "error: dpkg-deb is required" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT" "$ROOT_DIR/build/pkg-stage/$ARCH"

echo "==> Building astra-tui for $ARCH"
TUI_BIN="${ASTRA_TUI_BIN:-$ROOT_DIR/build/tui/$ARCH/astra-tui}"
if [ ! -x "$TUI_BIN" ]; then
  bash "$ROOT_DIR/scripts/build-tui.sh" "$ARCH" "$TUI_BIN"
fi

stage_package() {
  local name="$1"
  local pkg_arch="$2"
  local stage="$ROOT_DIR/build/pkg-stage/$ARCH/$name"
  local src="$ROOT_DIR/packages/$name"

  rm -rf "$stage"
  mkdir -p "$stage/DEBIAN"
  if [ -d "$src/rootfs" ]; then
    cp -a "$src/rootfs/." "$stage/"
  fi
  cp -a "$src/DEBIAN/." "$stage/DEBIAN/"
  cp "$stage/DEBIAN/control" "$stage/DEBIAN/control.in"
  sed -i -e "s/@VERSION@/$VERSION/g" -e "s/@ARCH@/$pkg_arch/g" "$stage/DEBIAN/control"
  rm -f "$stage/DEBIAN/control.in"

  # Version substitution in textual configuration and data files.
  while IFS= read -r -d '' f; do
    if grep -Iq . "$f" 2>/dev/null; then
      sed -i "s/@VERSION@/$VERSION/g" "$f"
    fi
  done < <(find "$stage" -type f -print0)

  if [ "$name" = "astra-tui" ]; then
    install -d -m 0755 "$stage/usr/bin"
    install -m 0755 "$TUI_BIN" "$stage/usr/bin/astra-tui"
  fi

  # Executable bits are managed here so the build does not depend on how the
  # repository checkout was unpacked.
  for dir in usr/bin usr/sbin usr/lib/astra usr/libexec/astra; do
    if [ -d "$stage/$dir" ]; then
      find "$stage/$dir" -type f -exec chmod 0755 {} +
    fi
  done
  if [ -d "$stage/etc/sudoers.d" ]; then
    find "$stage/etc/sudoers.d" -type f -exec chmod 0440 {} +
  fi
  if [ -d "$stage/etc/grub.d" ]; then
    find "$stage/etc/grub.d" -type f -exec chmod 0755 {} +
  fi
  for script in postinst prerm postrm preinst; do
    if [ -f "$stage/DEBIAN/$script" ]; then
      chmod 0755 "$stage/DEBIAN/$script"
    fi
  done
  chmod 0644 "$stage/DEBIAN/control"

  # Every regular file shipped under /etc is a dpkg conffile.
  if [ -d "$stage/etc" ]; then
    find "$stage/etc" -type f -printf '/%P\n' 2>/dev/null | sed 's|^/|/etc/|' | sort > "$stage/DEBIAN/conffiles" || true
    if [ -s "$stage/DEBIAN/conffiles" ]; then
      chmod 0644 "$stage/DEBIAN/conffiles"
    else
      rm -f "$stage/DEBIAN/conffiles"
    fi
  fi

  # Deterministic timestamps when a reproducible-build epoch is provided.
  if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    find "$stage" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
  fi

  local out="$OUT/${name}_${VERSION}_${pkg_arch}.deb"
  dpkg-deb --root-owner-group --build "$stage" "$out" >/dev/null
  echo "==> Package: $(basename "$out") ($(stat -c '%s' "$out") bytes)"
}

stage_package astra-base-files all
stage_package astra-tui "$ARCH"
stage_package astra-installer all

( cd "$OUT" && sha256sum ./*.deb > SHA256SUMS )
echo "==> Packages written to $OUT"
