#!/bin/bash
# Pure helper functions for astra-installer. Kept separate so they can be
# unit-tested without touching disks.

# Validate a POSIX-style login name. Root and numeric-only names are rejected.
validate_username() {
  local name="${1:-}"
  case "$name" in
    root|daemon|bin|sys|sync|games|man|lp|mail|news|uucp|proxy|www-data|backup|list|irc|_apt|nobody|systemd-network|systemd-timesync) return 1 ;;
  esac
  [[ "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

# Validate an RFC 1123 hostname label (single label, no dots/trailing hyphen).
validate_hostname() {
  local name="${1:-}"
  [ -n "$name" ] || return 1
  [ "${#name}" -le 63 ] || return 1
  case "$name" in
    localhost|localhost.localdomain) return 1 ;;
  esac
  [[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]
}

# Read a password from the first line of a file (avoids argv exposure).
# Trailing CR is stripped; empty or unreadable files fail.
read_password_file() {
  local file="${1:-}" line=""
  [ -n "$file" ] && [ -r "$file" ] || return 1
  IFS= read -r line < "$file" || true
  line="${line%$'\r'}"
  [ -n "$line" ] || return 1
  printf '%s' "$line"
}

# Passwords must be at least six printable characters and single-line.
validate_password() {
  local pw="${1:-}"
  [ "${#pw}" -ge 6 ] || return 1
  case "$pw" in
    *$'\n'*|*$'\r'*|*$'\t'*) return 1 ;;
  esac
  return 0
}

# Validate a human name; commas and colons confuse GECOS/chpasswd parsing.
validate_fullname() {
  local name="${1:-}"
  [ -n "$name" ] || return 1
  [ "${#name}" -le 64 ] || return 1
  case "$name" in
    *:*|*$'\n'*|*$'\r'*) return 1 ;;
  esac
  return 0
}

# Only lsblk TYPE=disk is a physical/whole target; LVs, partitions and
# crypt devices must never be accepted as an install target.
is_whole_disk_type() {
  [ "${1:-}" = "disk" ]
}

# Partition device path for disk + partition number (sda1, nvme0n1p1, ...).
part_path() {
  local disk="$1" num="$2"
  case "$disk" in
    *[0-9]) printf '%sp%s\n' "$disk" "$num" ;;
    *)      printf '%s%s\n' "$disk" "$num" ;;
  esac
}

# Partition table type from machine-readable parted output (gpt, msdos, ...).
partition_table_type() {
  local disk="$1"
  parted -m -s "$disk" print 2>/dev/null | awk -F: 'NR == 2 { gsub(/;/, "", $6); print $6 }'
}

# Partition number of the first GPT partition in `parted -m` output (stdin)
# carrying the ESP flag and a FAT filesystem. Prints nothing when none exists.
esp_partition_number_from_parted() {
  awk -F: '
    $1 ~ /^[0-9]+$/ {
      fs = tolower($5); gsub(/;/, "", fs); gsub(/[[:space:]]/, "", fs)
      flags = $7; gsub(/;/, "", flags); gsub(/[[:space:]]/, "", flags)
      if (!found && flags ~ /(^|,)esp(,|$)/ && fs ~ /^fat(12|16|32)?$/) {
        print $1
        found = 1
      }
    }'
}

# Extract the largest free region from `parted -m -s DEV unit MiB print free`.
# Prints: "<start_mib> <end_mib> <size_mib>" or nothing when no free space.
largest_free_region() {
  awk -F: '
    /^BYT;/ { next }
    NF >= 5 {
      f5 = $5
      gsub(/;/, "", f5)
      if (f5 == "free") {
        start = $2; end = $3; size = $4
        gsub(/[^0-9.]/, "", start)
        gsub(/[^0-9.]/, "", end)
        gsub(/[^0-9.]/, "", size)
        if (start != "" && end != "" && size != "" && (size + 0) > best) {
          best = size + 0; best_start = start; best_end = end; found = 1
        }
      }
    }
    END { if (found) printf "%s %s %s\n", best_start, best_end, best }'
}

# True when a numeric value is at least a threshold (awk handles decimals).
size_at_least() {
  awk -v value="${1:-0}" -v minimum="${2:-0}" 'BEGIN { exit !((value + 0) >= (minimum + 0)) }'
}

# Required space in MiB: source size plus margin, never below a floor.
required_space_mib() {
  awk -v source="${1:-0}" -v extra="${2:-0}" -v minimum="${3:-0}" 'BEGIN {
    need = source + extra
    if (need < minimum) need = minimum
    printf "%.0f\n", need
  }'
}

# Installer storage layouts. The standard layout keeps the historical single
# ext4 root (plus ESP on UEFI); the others create a separate /boot and place
# the root filesystem in LVM, LUKS2, or LVM inside LUKS2.
validate_storage_layout() {
  case "${1:-}" in
    standard|lvm|luks|luks-lvm) return 0 ;;
    *) return 1 ;;
  esac
}

storage_layout_separate_boot() {
  case "${1:-standard}" in
    lvm|luks|luks-lvm) return 0 ;;
    *) return 1 ;;
  esac
}

storage_layout_uses_lvm() {
  case "${1:-standard}" in
    lvm|luks-lvm) return 0 ;;
    *) return 1 ;;
  esac
}

storage_layout_uses_luks() {
  case "${1:-standard}" in
    luks|luks-lvm) return 0 ;;
    *) return 1 ;;
  esac
}

# Crypttab entry used by encrypted-root installs (no key file persisted).
luks_crypttab_entry() {
  local name="${1:-}" uuid="${2:-}"
  [[ "$name" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || return 1
  [[ "$uuid" =~ ^[0-9A-Fa-f-]{36}$ ]] || return 1
  printf '%s UUID=%s none luks,initramfs\n' "$name" "$uuid"
}

# Report a key-file permission issue without reading or printing its contents.
# Prints one of: not-a-regular-file, unreadable, empty, world-writable,
# readable-by-group-or-other, invalid-mode; prints nothing when mode is 0600/0400.
key_file_permission_issue() {
  local file="${1:-}" mode="" mid last
  [ -f "$file" ] || { echo "not-a-regular-file"; return 0; }
  [ -r "$file" ] || { echo "unreadable"; return 0; }
  [ -s "$file" ] || { echo "empty"; return 0; }
  mode="$(stat -c '%a' "$file" 2>/dev/null || true)"
  [[ "$mode" =~ ^[0-7]{3,4}$ ]] || { echo "invalid-mode"; return 0; }
  mode="${mode: -3}"
  mid=$(( 8#${mode:1:1} ))
  last=$(( 8#${mode:2:1} ))
  if [ $(( last & 2 )) -ne 0 ]; then
    echo "world-writable"
  elif [ $(( mid & 2 )) -ne 0 ]; then
    echo "group-writable"
  elif [ $(( mid & 4 )) -ne 0 ] || [ $(( last & 4 )) -ne 0 ]; then
    echo "readable-by-group-or-other"
  fi
}
