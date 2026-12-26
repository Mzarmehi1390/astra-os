#!/bin/bash
# Shared QEMU integration-test helpers (sourced by the test scripts).
# shellcheck shell=bash

log() { printf '[qemu-test] %s\n' "$*"; }
die() { printf '[qemu-test] ERROR: %s\n' "$*" >&2; exit 1; }

find_iso() {
  local arch="$1" iso="${ISO:-}"
  if [ -z "$iso" ]; then
    iso="$(find "$REPO_ROOT/dist" -maxdepth 1 -type f -name "astra-os-*-${arch}.iso" 2>/dev/null | sort | head -n 1 || true)"
  fi
  [ -n "$iso" ] && [ -s "$iso" ] || die "ISO for $arch not found (set ISO=/path/to.iso or place it in dist/)"
  printf '%s\n' "$iso"
}

require_tools() {
  local t
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || die "required tool not found: $t"
  done
}

detect_firmware() {
  local arch="$1" f
  UEFI_CODE=""
  UEFI_VARS_TEMPLATE=""
  if [ "$arch" = "amd64" ]; then
    for base in /usr/share/OVMF /usr/share/edk2/x64 /usr/share/edk2-ovmf; do
      for code in OVMF_CODE_4M.fd OVMF_CODE.fd OVMF_CODE_4M.secboot.fd; do
        if [ -r "$base/$code" ]; then
          case "$code" in
            *4M.secboot.fd) vars="OVMF_VARS_4M.fd" ;;
            *4M.fd) vars="OVMF_VARS_4M.fd" ;;
            *) vars="OVMF_VARS.fd" ;;
          esac
          if [ -r "$base/$vars" ]; then UEFI_CODE="$base/$code"; UEFI_VARS_TEMPLATE="$base/$vars"; return 0; fi
        fi
      done
    done
  elif [ "$arch" = "arm64" ]; then
    for base in /usr/share/AAVMF /usr/share/qemu-efi-aarch64 /usr/share/edk2/aarch64; do
      # Prefer the non-Secure-Boot firmware: Astra's ISO uses unsigned GRUB.
      for code in AAVMF_CODE.no-secboot.fd AAVMF_CODE.fd AAVMF_CODE.ms.fd QEMU_EFI.fd; do
        [ -r "$base/$code" ] || continue
        for vars in AAVMF_VARS.fd AAVMF_VARS.no-secboot.fd AAVMF_VARS.ms.fd; do
          if [ -r "$base/$vars" ]; then UEFI_CODE="$base/$code"; UEFI_VARS_TEMPLATE="$base/$vars"; return 0; fi
        done
      done
    done
  fi
  return 1
}

# Locate UEFI firmware with Secure Boot support and Microsoft keys (OVMF
# secboot + ms vars, or AAVMF ms/secboot). Sets UEFI_CODE/UEFI_VARS_TEMPLATE.
detect_secureboot_firmware() {
  local arch="$1"
  UEFI_CODE=""
  UEFI_VARS_TEMPLATE=""
  if [ "$arch" = "amd64" ]; then
    for base in /usr/share/OVMF /usr/share/edk2/x64 /usr/share/edk2-ovmf /usr/share/ovmf; do
      for code in OVMF_CODE_4M.secboot.fd OVMF_CODE.secboot.fd; do
        [ -r "$base/$code" ] || continue
        for vars in OVMF_VARS_4M.ms.fd OVMF_VARS_4M.fd OVMF_VARS.ms.fd OVMF_VARS.fd; do
          if [ -r "$base/$vars" ]; then
            UEFI_CODE="$base/$code"
            UEFI_VARS_TEMPLATE="$base/$vars"
            return 0
          fi
        done
      done
    done
  elif [ "$arch" = "arm64" ]; then
    for base in /usr/share/AAVMF /usr/share/qemu-efi-aarch64 /usr/share/edk2/aarch64; do
      for code in AAVMF_CODE.ms.fd AAVMF_CODE.secboot.fd; do
        [ -r "$base/$code" ] || continue
        for vars in AAVMF_VARS.ms.fd AAVMF_VARS.secboot.fd; do
          if [ -r "$base/$vars" ]; then
            UEFI_CODE="$base/$code"
            UEFI_VARS_TEMPLATE="$base/$vars"
            return 0
          fi
        done
      done
    done
  fi
  return 1
}

# Build the common QEMU argument list into the array named by $6.
# Usage: build_qemu_args <arch> <bios|uefi> <serial_file|stdio> <varname>
build_qemu_args() {
  local arch="$1" firmware="$2" serial="$3"
  local -n _args="$4"
  _args=()
  if [ "$arch" = "amd64" ]; then
    local accel
    if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
      accel=(-accel kvm -cpu host)
    else
      accel=(-accel tcg,thread=multi -cpu max)
    fi
    if [ "${ASTRA_SECUREBOOT:-0}" = "1" ] && [ "$firmware" = "uefi" ]; then
      _args=(qemu-system-x86_64 "${accel[@]}" -machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on -m 2048 -smp 2 -boot order=d -no-reboot -display none -monitor none)
    else
      _args=(qemu-system-x86_64 "${accel[@]}" -m 2048 -smp 2 -boot order=d -no-reboot -display none -monitor none)
    fi
  elif [ "$arch" = "arm64" ]; then
    # cortex-a57 is a stable generic ARMv8 model for TCG; current AAVMF builds
    # hang during CPU init with -cpu max under emulation.
    # -nic none avoids QEMU instantiating a default virtio-net device and
    # loading "efi-virtio.rom", which Ubuntu's qemu-system-arm may not ship.
    _args=(qemu-system-aarch64 -machine virt -cpu cortex-a57 -accel tcg,thread=multi -m 2048 -smp 2 -no-reboot -display none -monitor none -nic none)
  else
    die "unsupported QEMU arch: $arch"
  fi
  if [ "$serial" = "stdio" ]; then
    _args+=(-serial stdio)
  else
    _args+=(-serial "file:$serial")
  fi
  if [ "$firmware" = "uefi" ]; then
    if [ "${ASTRA_SECUREBOOT:-0}" = "1" ]; then
      detect_secureboot_firmware "$arch" || die "Secure Boot UEFI firmware not found for $arch (install OVMF/AAVMF with Secure Boot support)"
    else
      detect_firmware "$arch" || die "UEFI firmware not found for $arch"
    fi
    [ -n "${UEFI_VARS_WORK:-}" ] || die "UEFI_VARS_WORK not set"
    echo "[qemu-test] UEFI firmware: $UEFI_CODE (vars: $UEFI_VARS_WORK, secureboot=${ASTRA_SECUREBOOT:-0})" >&2
    _args+=(
      -drive "if=pflash,format=raw,unit=0,readonly=on,file=$UEFI_CODE"
      -drive "if=pflash,format=raw,unit=1,file=$UEFI_VARS_WORK"
    )
  fi
}

# Append a target disk (virtio-blk, visible as /dev/vda in the guest).
add_disk_args() {
  local disk="$1" fmt="$2" id="$3"
  local -n _args="$4"
  _args+=(
    -drive "if=none,id=$id,file=$disk,format=$fmt,cache=writeback"
    -device "virtio-blk-pci,drive=$id"
  )
}

# Append a removable USB disk (USB mass storage via xHCI, visible as /dev/sdX
# with transport "usb" in the guest). Used by portable-install tests.
add_usb_disk_args() {
  local disk="$1" fmt="$2" id="$3"
  local -n _args="$4"
  _args+=(
    -drive "if=none,id=$id,file=$disk,format=$fmt,cache=writeback"
    -device "qemu-xhci,id=xhci-$id"
    -device "usb-storage,drive=$id,bus=xhci-$id.0"
  )
}

# Append a read-only ISO as CD-ROM (/dev/sr0 in the guest).
add_cdrom_args() {
  local iso="$1"
  local -n _args="$2"
  if [ "$QEMU_ARCH" = "amd64" ]; then
    _args+=(-drive "file=$iso,format=raw,media=cdrom,readonly=on")
  else
    _args+=(
      -drive "file=$iso,if=none,id=cd0,format=raw,media=cdrom,readonly=on"
      -device virtio-scsi-pci,id=scsi0
      -device scsi-cd,drive=cd0,bus=scsi0.0
    )
  fi
}

# Wait for a regex marker in a serial log while a QEMU process runs.
# Usage: wait_for_guest_marker <pid> <serial_file> <marker_ere> <fail_ere> <timeout_seconds>
wait_for_guest_marker() {
  local pid="$1" serial="$2" marker="$3" fail_re="$4" timeout="$5"
  local start elapsed
  start="$(date +%s)"
  while :; do
    if [ -f "$serial" ] && grep -aqE "$marker" "$serial"; then
      return 0
    fi
    if [ -f "$serial" ] && [ -n "$fail_re" ] && grep -aqE "$fail_re" "$serial"; then
      return 2
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
      if [ -f "$serial" ] && grep -aqE "$marker" "$serial"; then return 0; fi
      return 1
    fi
    elapsed=$(( $(date +%s) - start ))
    if [ "$elapsed" -ge "$timeout" ]; then
      return 3
    fi
    sleep 2
  done
}

show_serial_tail() {
  local serial="$1" lines="${2:-100}"
  if [ -f "$serial" ]; then
    echo "----- serial log (last $lines lines) -----" >&2
    tail -n "$lines" "$serial" | tr -d '\000' | sed 's/\r$//' >&2 || true
    echo "----- end serial log -----" >&2
  else
    echo "(no serial log at $serial)" >&2
  fi
}

# Compact dump of the ISO's boot configuration, used when a boot test fails.
dump_iso_boot_config() {
  local iso="$1" tmp
  tmp="$(mktemp -d)"
  xorriso -indev "$iso" -osirrox on -extract /boot "$tmp/boot" >/dev/null 2>&1 || true
  echo "----- ISO boot files -----" >&2
  find "$tmp/boot" -maxdepth 3 -type f 2>/dev/null | sed "s|$tmp/||" | sort | head -n 20 >&2 || true
  for f in boot/grub/config.cfg boot/grub/loopback.cfg boot/grub/theme.cfg; do
    [ -f "$tmp/$f" ] || continue
    echo "----- $f: key settings -----" >&2
    grep -nE 'timeout|default|theme|loadfont|terminal|menuentry|linux |initrd|search|set root|prefix' "$tmp/$f" | head -n 18 >&2 || true
  done
  if [ -f "$tmp/boot/grub/config.cfg" ]; then
    echo "----- config.cfg first 16 lines -----" >&2
    sed -n '1,16p' "$tmp/boot/grub/config.cfg" >&2 || true
  fi
  if [ -f "$tmp/boot/grub/efi.img" ]; then
    echo "----- efi.img strings -----" >&2
    strings "$tmp/boot/grub/efi.img" | grep -E 'config\.cfg|timeout|vmlinuz|search|grub\.cfg|/EFI/|BOOTX64|prefix' | head -n 14 >&2 || true
  fi
  chmod -R u+w "$tmp" 2>/dev/null || true
  rm -rf "$tmp" 2>/dev/null || true
  echo "----- end ISO boot dump -----" >&2
}

wait_or_kill() {
  local pid="$1" seconds="$2" i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$seconds" ]; do
    sleep 1
    i=$((i + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    sleep 1
    kill -9 "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null || true
}
