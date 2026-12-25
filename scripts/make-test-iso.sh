#!/usr/bin/env bash
# Create a test ISO from a production Astra OS ISO by adding the autotest
# trigger file /astra-autotest. The ISO filesystem and boot images are replayed
# unchanged; only the trigger file is added.
#
# Usage: scripts/make-test-iso.sh <input.iso> <output.iso> <trigger-content>
set -euo pipefail
IN="${1:?usage: make-test-iso.sh <input.iso> <output.iso> <trigger-content>}"
OUT="${2:?usage: make-test-iso.sh <input.iso> <output.iso> <trigger-content>}"
CONTENT="${3:?usage: make-test-iso.sh <input.iso> <output.iso> <trigger-content>}"
command -v xorriso >/dev/null 2>&1 || { echo "error: xorriso required" >&2; exit 1; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
printf '%s\n' "$CONTENT" > "$TMP/astra-autotest"
rm -f "$OUT"
xorriso -indev "$IN" -outdev "$OUT" \
  -map "$TMP/astra-autotest" /astra-autotest \
  -boot_image any replay 2>&1 | tail -n 8
test -s "$OUT"
echo "==> Test ISO: $OUT (trigger: $CONTENT)"
