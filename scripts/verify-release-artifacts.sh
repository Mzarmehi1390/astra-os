#!/bin/bash
# Verify release artifact integrity: both ISOs, matching SHA-256 files and
# buildinfo metadata consistent with VERSION and the built commit.
# Usage: scripts/verify-release-artifacts.sh [dist-dir]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="${1:-$ROOT/dist}"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
EXPECT_COMMIT="${EXPECT_COMMIT:-$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || true)}"
fail=0
err() { echo "verify-release-artifacts: FAIL: $*" >&2; fail=1; }
ok() { echo "verify-release-artifacts: ok: $*"; }

[ -d "$DIST" ] || { echo "dist directory not found: $DIST" >&2; exit 1; }
[ -n "$EXPECT_COMMIT" ] || err "cannot determine expected commit (set EXPECT_COMMIT)"

for arch in amd64 arm64; do
  iso="$DIST/astra-os-$VERSION-$arch.iso"
  sha_file="$iso.sha256"
  bi_file="$DIST/astra-os-$VERSION-$arch.buildinfo"
  [ -s "$iso" ] || { err "missing ISO: $iso"; continue; }
  [ -s "$sha_file" ] || { err "missing checksum file: $sha_file"; continue; }
  [ -s "$bi_file" ] || { err "missing buildinfo: $bi_file"; continue; }

  if ! ( cd "$DIST" && sha256sum -c "$(basename "$sha_file")" >/dev/null 2>&1 ); then
    err "checksum verification failed for $(basename "$iso")"
  else
    ok "checksum verifies: $(basename "$iso")"
  fi
  actual_sha="$(sha256sum "$iso" | awk '{print $1}')"
  actual_bytes="$(stat -c '%s' "$iso")"
  grep -qx "$actual_sha  astra-os-$VERSION-$arch.iso" "$sha_file" || err "sha256 file content format mismatch"
  [ "$actual_bytes" -gt 100000000 ] || err "ISO suspiciously small ($actual_bytes bytes): $iso"

  for kv in "name=Astra OS" "version=$VERSION" "architecture=$arch" "suite=trixie" "uefi_secure_boot=enabled" "iso=astra-os-$VERSION-$arch.iso" "iso_bytes=$actual_bytes" "iso_sha256=$actual_sha"; do
    grep -qxF "$kv" "$bi_file" || err "buildinfo $(basename "$bi_file") missing '$kv'"
  done
  grep -qE '^built_utc=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$bi_file" || err "buildinfo built_utc invalid"
  bi_commit="$(awk -F= '/^commit=/ {print $2; exit}' "$bi_file")"
  if [ "$bi_commit" != "$EXPECT_COMMIT" ]; then
    err "buildinfo commit '$bi_commit' does not match expected commit '$EXPECT_COMMIT' ($arch)"
  else
    ok "buildinfo commit matches $EXPECT_COMMIT ($arch)"
  fi
done

extra="$(find "$DIST" -maxdepth 1 -type f \( -name 'astra-os-*' -o -name '*.iso' \) \
  ! -name "astra-os-$VERSION-amd64.iso" ! -name "astra-os-$VERSION-amd64.iso.sha256" ! -name "astra-os-$VERSION-amd64.buildinfo" \
  ! -name "astra-os-$VERSION-arm64.iso" ! -name "astra-os-$VERSION-arm64.iso.sha256" ! -name "astra-os-$VERSION-arm64.buildinfo" -print 2>/dev/null || true)"
if [ -n "$extra" ]; then
  err "unexpected release artifacts in dist: $extra"
else
  ok "no temporary/test release artifacts found"
fi

if [ "$fail" -eq 0 ]; then
  echo "verify-release-artifacts: PASS (version $VERSION, commit $EXPECT_COMMIT)"
else
  echo "verify-release-artifacts: FAILED" >&2
  exit 1
fi
