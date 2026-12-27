#!/bin/bash
# Syntax-check every shell script in the repository.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
failed=0
while IFS= read -r -d '' f; do
  if ! bash -n "$f"; then echo "SYNTAX ERROR: $f" >&2; failed=1; fi
done < <(
  find scripts tests live-build -type f \( -name '*.sh' -o -name '*.hook.*' \) -print0
  find packages -type f \( -path '*/rootfs/usr/bin/astra-*' -o -path '*/rootfs/usr/sbin/astra-*' -o -path '*/rootfs/usr/lib/astra/*' \) -print0
)
# The profile snippet is sourced by POSIX login shells.
if ! sh -n packages/astra-base-files/rootfs/etc/profile.d/astra-tui.sh; then
  echo "SYNTAX ERROR: profile.d/astra-tui.sh" >&2; failed=1
fi
# The GRUB recovery menuentry generator is a POSIX sh script run by update-grub.
if ! sh -n packages/astra-base-files/rootfs/etc/grub.d/41_astra_recovery; then
  echo "SYNTAX ERROR: etc/grub.d/41_astra_recovery" >&2; failed=1
fi
if [ "$failed" -eq 0 ]; then echo "check-syntax: PASS"; else exit 1; fi
