#!/bin/bash
# storage-lib.sh — operational storage, fstab, filesystem, LVM/LUKS/RAID,
# swap, partition and account-database recovery commands for astra-ctl.
# Mature Linux utilities perform all low-level operations; this library only
# validates inputs, previews changes, guards the running system and verifies
# resulting state.

STORAGE_BACKUP_DIR="/var/backups/astra/fstab"
STORAGE_LVM_BACKUP_DIR="/var/backups/astra/lvm"
STORAGE_LUKS_BACKUP_DIR="/var/backups/astra/luks"
ACCOUNT_BACKUP_DIR="/var/backups/astra/accountdb"
# Classic full-device LVM scanning: Astra must see existing PVs on attached or
# imported disks and in QEMU fixtures without a pre-built devices file.
STORAGE_LVM_CONFIG='devices { use_devicesfile = 0 }'

storage_usage() {
  cat <<'EOF'
Usage: astra-ctl storage <command> [arguments]

Commands:
  status | check                 Block devices, swap, LVM/LUKS/RAID status, fstab check
  recover [--fstab FILE]         Read-only storage recovery diagnostics and guidance
  fstab list [FILE]              Structured fstab entry listing
  fstab check [FILE]             Validate fstab, devices, mountpoints and options
  fstab add ENTRY --yes          Atomically add a validated fstab entry (backup + rollback)
  fstab remove MOUNTPOINT --yes  Atomically remove an fstab entry (backup + rollback)
  fstab restore BACKUP|latest --yes  Restore/roll back fstab from a backup
  fsck DEVICE [--repair --yes]   Read-only filesystem check, or explicit offline repair
  mkfs DEVICE --fstype ext2|ext3|ext4|vfat|xfs|btrfs|swap --label LABEL --yes
  partition list DISK            Inspect a disk partition table, partitions and guards
  partition free DISK            List free regions with 1 MiB alignment
  partition verify DISK          Verify partition table/kernel consistency and alignment
  partition create DISK --size MIB --role linux|swap|efi [--table gpt|msdos] --yes
  partition delete PARTITION --yes
  partition resize PARTITION --size MIB --yes
                                 Resize an empty or ext2/3/4 partition (filesystem-aware, offline)
  partition set-flag PARTITION --flag esp|boot|raid|lvm --state on|off --yes
  partition set-type PARTITION --code GUID|HEX --yes
  swap status                    Active swap devices/files and fstab swap entries
  swap enable PATH --yes         Activate a swap partition/device or swap file
  swap disable PATH --yes        Deactivate an active swap device/file
  swap create-file PATH SIZE_MIB --yes  Create, mkswap and protect a swap file
  lvm status                     PV/VG/LV overview
  lvm inspect [VG|VG/LV]         Detailed PV/VG/LV attributes and paths
  lvm diagnose                   Missing-PV/incomplete-metadata diagnostics and guidance
  lvm activate TARGET | deactivate TARGET
  lvm backup-metadata [--vg VG]  Back up VG metadata to /var/backups/astra/lvm (0600)
  lvm restore-metadata VG --file FILE --yes  Restore metadata for an inactive VG (auto safety backup)
  lvm create-pv DEVICE --yes | remove-pv DEVICE --yes
  lvm create-vg VG PV... --yes | remove-vg VG --yes | extend-vg VG PV... --yes
  lvm create-lv VG --name LV (--size MIB|--extents EXT) --yes
  lvm remove-lv VG/LV --yes      Remove an inactive LV
  lvm extend-lv VG/LV --size MIB [--resize-fs] --yes
  lvm reduce-lv VG/LV --size MIB --yes  Offline ext2/3/4-aware shrink
  luks status                    LUKS tools, containers and mappings
  luks diagnose [DEVICE]         Locked/unlocked state, crypttab and key-file diagnostics
  luks dump DEVICE               Show LUKS header/keyslot details and mappings
  luks format DEVICE --key-file FILE --yes
  luks open DEVICE NAME --key-file FILE | close NAME
  luks add-key DEVICE --key-file OLD --new-key-file NEW [--slot N] --yes
  luks change-key DEVICE --key-file OLD --new-key-file NEW [--slot N] --yes
  luks kill-slot DEVICE --slot N --key-file REMAINING_KEY --yes
  luks backup-header DEVICE [--file PATH] [--force] --yes
  luks verify-header DEVICE --file HEADER
  luks restore-header DEVICE --file HEADER [--force] --yes
  raid status                    Read-only /proc/mdstat and RAID diagnostics
  raid diagnose                  Degraded/failed/progress diagnostics and recovery guidance
  raid detail ARRAY | members DEVICE
  raid assemble /dev/mdN --uuid UUID --members DEV1,DEV2 [--degraded] --yes
  raid create /dev/mdN --level LEVEL --raid-devices N --members DEV1,DEV2 --yes
  raid stop /dev/mdN --yes
  raid save-config --yes         Write active array definitions to /etc/mdadm/mdadm.conf
  raid validate-config [--file FILE]  Validate the Astra managed RAID configuration block
EOF
}

storage_fail_count() {
  printf '%s\n' "${1:-}" | awk '/^FAIL / { n++ } END { print n + 0 }'
}

storage_warn_count() {
  printf '%s\n' "${1:-}" | awk '/^WARN / { n++ } END { print n + 0 }'
}

storage_require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "astra-ctl storage: must run as root" >&2
    return 1
  fi
}

storage_confirm() {
  local yes="${1:-0}" message="${2:-Proceed?}"
  if [ "$yes" -eq 1 ]; then
    return 0
  fi
  if [ -t 0 ]; then
    local answer=""
    printf '%s [y/N]: ' "$message"
    IFS= read -r answer || true
    case "$answer" in
      y|Y|yes|YES) return 0 ;;
      *) echo "Cancelled." >&2; return 1 ;;
    esac
  fi
  echo "$message" >&2
  echo "confirmation required; re-run with --yes" >&2
  return 1
}

storage_resolve_block() {
  local input="${1:-}" resolved
  if [ -z "$input" ]; then
    echo "device path required" >&2
    return 1
  fi
  case "$input" in
    -*|*' '*|*$'\n'*|*$'\r'*)
      echo "invalid device path '$input'" >&2
      return 1
      ;;
  esac
  if [ ! -e "$input" ]; then
    echo "device does not exist: $input" >&2
    return 1
  fi
  resolved="$(readlink -f -- "$input" 2>/dev/null || true)"
  case "$resolved" in
    /dev/*) ;;
    *) echo "not a /dev block device: $input" >&2; return 1 ;;
  esac
  if [ ! -b "$resolved" ]; then
    echo "not a block device: $input" >&2
    return 1
  fi
  printf '%s\n' "$resolved"
}

storage_identity() {
  local dev="$1" id
  id="$(lsblk -dn -o MAJ:MIN,SIZE,MODEL "$dev" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//')"
  [ -n "$id" ] || return 1
  printf '%s\n' "$id"
}

storage_mountpoints_of() {
  local dev="$1" canon out
  canon="$(readlink -f -- "$dev" 2>/dev/null || printf '%s' "$dev")"
  out="$(findmnt -rn -S "$dev" -o TARGET 2>/dev/null | awk 'NF { print $0 }')"
  if [ -n "$out" ]; then
    printf '%s\n' "$out"
    return 0
  fi
  findmnt -rn -o TARGET,SOURCE 2>/dev/null | awk -v d="$canon" -v orig="$dev" '$2 == d || $2 == orig { print $1 }'
}

storage_is_system_device() {
  local dev="$1" mp src canon
  for mp in / /boot /boot/efi; do
    src="$(findmnt -n -o SOURCE "$mp" 2>/dev/null | head -n 1 || true)"
    [ -n "$src" ] || continue
    canon="$(readlink -f -- "$src" 2>/dev/null || printf '%s' "$src")"
    [ "$canon" = "$dev" ] && return 0
    if lsblk -s -nrpo NAME "$src" 2>/dev/null | grep -qxF -- "$dev"; then
      return 0
    fi
  done
  return 1
}

storage_disk_is_system_disk() {
  local disk="$1" part resolved mp src
  while IFS= read -r part; do
    [ -n "$part" ] || continue
    [ -b "$part" ] || continue
    resolved="$(readlink -f -- "$part" 2>/dev/null || printf '%s' "$part")"
    if storage_is_system_device "$resolved"; then
      return 0
    fi
  done < <(lsblk -nrpo NAME "$disk" 2>/dev/null || true)
  for mp in / /boot /boot/efi; do
    src="$(findmnt -n -o SOURCE "$mp" 2>/dev/null | head -n 1 || true)"
    [ -n "$src" ] || continue
    if lsblk -s -nrpo NAME "$src" 2>/dev/null | grep -qxF -- "$disk"; then
      return 0
    fi
  done
  return 1
}

storage_disk_has_other_os() {
  local disk="$1"
  lsblk -nrpo PARTTYPE,FSTYPE "$disk" 2>/dev/null | awk '
    tolower($2) ~ /^(ntfs|ntfs3|exfat)$/ { found = 1 }
    tolower($1) == "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7" { found = 1 }
    END { exit !found }
  '
}

storage_disk_in_use() {
  local disk="$1" part mp
  while IFS= read -r part; do
    [ -n "$part" ] && [ -b "$part" ] || continue
    mp="$(storage_mountpoints_of "$part" || true)"
    [ -n "$mp" ] && return 0
    if swap_path_active "$part"; then
      return 0
    fi
  done < <(lsblk -nrpo NAME "$disk" 2>/dev/null || true)
  return 1
}

storage_blkid_type() {
  blkid -p -s TYPE -o value "$1" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true
}

storage_blkid_label() {
  blkid -p -s LABEL -o value "$1" 2>/dev/null | head -n 1 || true
}

storage_wait_block() {
  local dev="$1" want="$2" parent="${3:-}" i
  for i in $(seq 1 48); do
    if [ "$want" = "present" ]; then
      if [ -b "$dev" ]; then
        if command -v udevadm >/dev/null 2>&1; then
          udevadm settle --timeout="${ASTRA_UDEV_SETTLE_TIMEOUT:-10}" >/dev/null 2>&1 || true
        fi
        [ -b "$dev" ] && return 0
      fi
    else
      if [ ! -b "$dev" ]; then
        if command -v udevadm >/dev/null 2>&1; then
          udevadm settle --timeout="${ASTRA_UDEV_SETTLE_TIMEOUT:-10}" >/dev/null 2>&1 || true
        fi
        [ ! -b "$dev" ] && return 0
      fi
    fi
    if [ -n "$parent" ] && [ -b "$parent" ]; then
      if command -v partprobe >/dev/null 2>&1; then
        partprobe "$parent" >/dev/null 2>&1 || true
      fi
      if command -v partx >/dev/null 2>&1; then
        partx -a "$parent" >/dev/null 2>&1 || true
      fi
    fi
    if command -v udevadm >/dev/null 2>&1; then
      udevadm settle --timeout="${ASTRA_UDEV_SETTLE_TIMEOUT:-10}" >/dev/null 2>&1 || true
    fi
    sleep 0.25
  done
  [ "$want" = "present" ] && [ -b "$dev" ] && return 0
  [ "$want" = "absent" ] && [ ! -b "$dev" ] && return 0
  return 1
}

# Kernel partition numbers for a whole disk (sorted numerically).
storage_kernel_partition_numbers() {
  lsblk -nrpo PARTN "$1" 2>/dev/null | awk 'NF { print $1 }' | sort -n | tr '\n' ' '
}

# True when the on-disk table, kernel partitions, device nodes and partition
# sizes all agree within the 2 MiB alignment tolerance. A transient parted
# failure is reported as not converged so callers never mistake a failed read
# for an empty partition table (and never delete real kernel partitions).
storage_partition_state_converged() {
  local disk="$1" table_out table_nums kernel_nums num start end size_mib rest node actual_bytes
  table_out="$(parted -m -s "$disk" unit MiB print 2>/dev/null)" || return 1
  table_nums="$(printf '%s\n' "$table_out" | awk -F: '$1 ~ /^[0-9]+$/ { print $1 }' | sort -n | tr '\n' ' ')"
  kernel_nums="$(storage_kernel_partition_numbers "$disk")"
  [ "$table_nums" = "$kernel_nums" ] || return 1
  while IFS=: read -r num start end size_mib rest; do
    case "$num" in ''|*[!0-9]*) continue ;; esac
    node="$(core_partition_path "$disk" "$num")"
    [ -b "$node" ] || return 1
    size_mib="${size_mib//[^0-9.]/}"
    [ -n "$size_mib" ] || continue
    actual_bytes="$(lsblk -bdn -o SIZE "$node" 2>/dev/null | tr -d '[:space:]')"
    [ -n "$actual_bytes" ] || return 1
    awk -v a="$actual_bytes" -v m="$size_mib" 'BEGIN { e = m * 1048576; d = a - e; if (d < 0) d = -d; exit !(d <= 2 * 1048576) }' || return 1
  done < <(printf '%s\n' "$table_out" | awk -F: '$1 ~ /^[0-9]+$/')
  return 0
}

# Bounded convergence between the on-disk partition table and the kernel view
# (sysfs partition devices plus their /dev nodes). A stale or partly failed
# partition rescan after parted operations is repaired with an atomic
# partprobe (BLKRRPART), `partx -a` to add missing on-disk partitions, udev
# change events for missing nodes and `udevadm settle`. Avoid `partx -u` here:
# it deletes and re-adds every partition, which can race with udev probing and
# drop one. A failed parted read never deletes kernel partitions.
storage_refresh_partition_table() {
  local disk="$1" attempts="${2:-40}" i settle_timeout="${ASTRA_UDEV_SETTLE_TIMEOUT:-10}" num node
  local table_out table_nums kernel_nums missing
  for i in $(seq 1 "$attempts"); do
    if storage_partition_state_converged "$disk"; then
      return 0
    fi
    if command -v udevadm >/dev/null 2>&1; then
      udevadm settle --timeout="$settle_timeout" >/dev/null 2>&1 || true
    fi
    table_out="$(parted -m -s "$disk" unit MiB print 2>/dev/null)" || {
      sleep 0.25
      continue
    }
    table_nums="$(printf '%s\n' "$table_out" | awk -F: '$1 ~ /^[0-9]+$/ { print $1 }' | sort -n | tr '\n' ' ')"
    kernel_nums="$(storage_kernel_partition_numbers "$disk")"
    if [ "$table_nums" != "$kernel_nums" ]; then
      if command -v partprobe >/dev/null 2>&1; then
        partprobe "$disk" >/dev/null 2>&1 || true
      fi
      if command -v udevadm >/dev/null 2>&1; then
        udevadm settle --timeout="$settle_timeout" >/dev/null 2>&1 || true
      fi
      if command -v partx >/dev/null 2>&1; then
        # Add every missing on-disk partition; existing partitions just return
        # EBUSY and partx continues with the remaining ones. Remove kernel
        # partitions that are no longer in the successfully-read table.
        partx -a "$disk" >/dev/null 2>&1 || true
        for num in $kernel_nums; do
          case " $table_nums " in
            *" $num "*) ;;
            *) partx -d --nr "$num" "$disk" >/dev/null 2>&1 || true ;;
          esac
        done
        if command -v udevadm >/dev/null 2>&1; then
          udevadm settle --timeout="$settle_timeout" >/dev/null 2>&1 || true
        fi
      fi
    else
      # Partition numbers agree, but a node or size is stale. Re-emit change
      # events for missing nodes first (cheap), otherwise force a full
      # atomic partition-table re-read for size changes.
      missing=""
      for num in $table_nums; do
        node="$(core_partition_path "$disk" "$num")"
        if [ ! -b "$node" ]; then missing="$missing $num"; fi
      done
      if [ -n "$missing" ]; then
        if command -v partx >/dev/null 2>&1; then
          partx -a "$disk" >/dev/null 2>&1 || true
        fi
        if command -v udevadm >/dev/null 2>&1 && [ "$i" -lt 4 ]; then
          for num in $missing; do
            node="$(core_partition_path "$disk" "$num")"
            udevadm trigger --action=change --sysname-match="$(basename "$node")" >/dev/null 2>&1 || true
          done
          udevadm settle --timeout="$settle_timeout" >/dev/null 2>&1 || true
        elif command -v partprobe >/dev/null 2>&1; then
          partprobe "$disk" >/dev/null 2>&1 || true
          if command -v udevadm >/dev/null 2>&1; then
            udevadm settle --timeout="$settle_timeout" >/dev/null 2>&1 || true
          fi
        fi
      elif command -v partprobe >/dev/null 2>&1; then
        partprobe "$disk" >/dev/null 2>&1 || true
        if command -v udevadm >/dev/null 2>&1; then
          udevadm settle --timeout="$settle_timeout" >/dev/null 2>&1 || true
        fi
      fi
    fi
    sleep 0.25
  done
  storage_partition_state_converged "$disk"
}

storage_is_whole_disk_type() {
  case "${1:-}" in
    disk|loop) return 0 ;;
    *) return 1 ;;
  esac
}

storage_partition_numbers() {
  local disk="$1"
  parted -m -s "$disk" unit MiB print 2>/dev/null \
    | awk -F: '$1 ~ /^[0-9]+$/ { print $1 }'
}

storage_ensure_dm() {
  local module="${1:-dm_mod}"
  if [ ! -e /dev/mapper/control ]; then
    install -d -m 0755 /dev/mapper 2>/dev/null || true
    if command -v modprobe >/dev/null 2>&1; then
      modprobe "$module" >/dev/null 2>&1 || true
    fi
  fi
  if [ ! -c /dev/mapper/control ]; then
    if command -v modprobe >/dev/null 2>&1; then
      modprobe "$module" >/dev/null 2>&1 || true
    fi
    if [ ! -c /dev/mapper/control ]; then
      mknod /dev/mapper/control c 10 236 2>/dev/null || true
      chmod 0600 /dev/mapper/control 2>/dev/null || true
    fi
  fi
  command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
}

# Device-mapper or other block holders stacked on top of a device.
storage_block_holders() {
  local dev="$1" canon name dir entry
  canon="$(readlink -f -- "$dev" 2>/dev/null || printf '%s' "$dev")"
  name="${canon##*/}"
  dir="/sys/class/block/$name/holders"
  [ -d "$dir" ] || return 0
  for entry in "$dir"/*; do
    [ -e "$entry" ] && printf '%s\n' "${entry##*/}"
  done
}

storage_fstype_of() {
  local dev="$1" fstype
  fstype="$(storage_blkid_type "$dev")"
  if [ -z "$fstype" ]; then
    fstype="$(lsblk -dn -o FSTYPE "$dev" 2>/dev/null | tr -d '[:space:]')"
  fi
  printf '%s\n' "$fstype"
}

# Validate a key file path without reading its contents into output/argv.
# World-writable key files are refused; group/other-readable files warn.
storage_keyfile_check() {
  local file="$1" mode="" total
  if [ -z "$file" ] || [ ! -f "$file" ] || [ ! -r "$file" ] || [ ! -s "$file" ]; then
    echo "FAIL key file is missing, unreadable or empty: $file"
    return 1
  fi
  mode="$(stat -c '%a' "$file" 2>/dev/null || true)"
  if [ -n "$mode" ] && [[ "$mode" =~ ^[0-7]{3,4}$ ]]; then
    total=$(( 8#$mode ))
    if (( (total & 8#022) != 0 )); then
      echo "FAIL key file $file is writable by group/other (mode $mode; chmod 600 $file)"
      return 1
    fi
    if (( (total & 8#044) != 0 )); then
      echo "WARN key file $file is accessible by group/other (mode $mode; expected 600)"
    fi
  fi
  return 0
}

# Active cryptsetup mappings backed by DEVICE (reads device paths only).
storage_luks_mappings_for() {
  local dev="$1" canon entry name sdev scanon
  canon="$(readlink -f -- "$dev" 2>/dev/null || printf '%s' "$dev")"
  [ -d /dev/mapper ] || return 0
  for entry in /dev/mapper/*; do
    [ -e "$entry" ] || continue
    name="${entry##*/}"
    [ "$name" = "control" ] && continue
    sdev="$(cryptsetup status "$name" 2>/dev/null | awk '$1 == "device:" { print $2; exit }')"
    [ -n "$sdev" ] || continue
    scanon="$(readlink -f -- "$sdev" 2>/dev/null || printf '%s' "$sdev")"
    if [ "$scanon" = "$canon" ] || [ "$sdev" = "$dev" ]; then
      printf '%s\n' "$name"
    fi
  done
}

storage_luks_keyslot_count_of() {
  local dev="$1"
  cryptsetup luksDump "$dev" 2>/dev/null | core_luks_keyslot_count
}

storage_luks_first_free_slot() {
  local dev="$1" used slot=0
  used=" $(cryptsetup luksDump "$dev" 2>/dev/null | core_luks_active_slots | tr '\n' ' ') "
  while [ "$slot" -lt 32 ]; do
    case "$used" in
      *" $slot "*) slot=$((slot + 1)) ;;
      *) printf '%s\n' "$slot"; return 0 ;;
    esac
  done
  return 1
}

storage_ext_fs_bytes() {
  local dev="$1" bs blocks
  bs="$(dumpe2fs -h "$dev" 2>/dev/null | awk -F: '$1 == "Block size" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
  blocks="$(dumpe2fs -h "$dev" 2>/dev/null | awk -F: '$1 == "Block count" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
  [ -n "$bs" ] && [ -n "$blocks" ] || return 1
  printf '%s\n' $(( bs * blocks ))
}

storage_ext_min_bytes() {
  local dev="$1" out bs min_blocks
  out="$(resize2fs -P "$dev" 2>&1)" || { printf '%s\n' "$out" >&2; return 1; }
  min_blocks="$(printf '%s\n' "$out" | awk -F: '/Estimated minimum size of the filesystem:/ { gsub(/[^0-9]/, "", $2); print $2; exit }')"
  bs="$(dumpe2fs -h "$dev" 2>/dev/null | awk -F: '$1 == "Block size" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
  [ -n "$min_blocks" ] && [ -n "$bs" ] || return 1
  printf '%s\n' $(( min_blocks * bs ))
}

# Run a read-only e2fsck and print its output when not clean.
storage_ext_clean_check() {
  local dev="$1" out rc=0
  out="$(e2fsck -f -n "$dev" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "$out"
    return 1
  fi
  return 0
}

storage_lvm_lv_bytes() {
  local lv="$1" val
  val="$(lvs --config "$STORAGE_LVM_CONFIG" --noheadings --units b --nosuffix -o lv_size "$lv" 2>/dev/null | tr -d '[:space:]')"
  [ -n "$val" ] || return 1
  awk -v v="$val" 'BEGIN { printf "%.0f\n", v }'
}

# ---------------------------------------------------------------- status

storage_fstab_entries() {
  local file="${1:-/etc/fstab}"
  [ -r "$file" ] || return 1
  awk '$1 !~ /^[[:space:]]*#/ && NF >= 4 {
    printf "ENTRY line=%d source=%s mountpoint=%s fstype=%s options=%s dump=%s pass=%s\n", NR, $1, $2, $3, $4, $5, $6
  }' "$file"
}

storage_cmd_status() {
  local failures=0 warnings=0 issues line kind root_pct entries fstab="/etc/fstab"
  ok()   { printf 'OK   %s\n' "$*"; }
  warn() { printf 'WARN %s\n' "$*"; warnings=$((warnings + 1)); }
  fail() { printf 'FAIL %s\n' "$*"; failures=$((failures + 1)); }

  if ! core_available; then
    echo "FAIL core helper library is missing ($CORE_LIB)"
    echo "Summary: 1 failure(s), 0 warning(s)"
    return 1
  fi

  echo "Astra OS storage status"
  echo "Mode: $(astra_mode)"
  echo "Block devices:"
  if command -v lsblk >/dev/null 2>&1; then
    {
      echo "NAME PATH SIZE TYPE TRAN ROTA FSTYPE LABEL UUID PARTTYPE MOUNTPOINTS MODEL"
      lsblk -nrpo NAME,PATH,SIZE,TYPE,TRAN,ROTA,FSTYPE,LABEL,UUID,PARTTYPE,MOUNTPOINTS,MODEL 2>/dev/null || true
    } | sed 's/^/  /'
  else
    echo "  lsblk unavailable"
  fi
  echo "Swap:"
  if [ -r /proc/swaps ]; then
    sed 's/^/  /' /proc/swaps
  else
    echo "  /proc/swaps unavailable"
  fi
  if command -v swapon >/dev/null 2>&1; then
    swapon --show 2>/dev/null | sed 's/^/  /' || true
  fi
  echo "LVM:"
  storage_lvm_status 2>&1 | sed 's/^/  /' || true
  echo "LUKS:"
  storage_cmd_luks status 2>&1 | sed 's/^/  /' || true
  echo "RAID:"
  storage_raid_status 2>&1 | sed 's/^/  /' || true
  echo "Root filesystem usage:"
  df -hT / 2>&1 | sed 's/^/  /' || true
  root_pct="$(df -P / 2>/dev/null | awk 'NR == 2 { gsub(/%/, "", $5); print $5 }')"
  if [ -n "$root_pct" ] && [ "$root_pct" -ge 95 ]; then
    fail "root filesystem is ${root_pct}% full"
  elif [ -n "$root_pct" ] && [ "$root_pct" -ge 85 ]; then
    warn "root filesystem is ${root_pct}% full"
  fi
  echo "Filesystem table entries ($fstab):"
  if entries="$(storage_fstab_entries "$fstab")"; then
    if [ -n "$entries" ]; then
      printf '%s\n' "$entries" | sed 's/^/  /'
    else
      echo "  (no entries)"
    fi
  else
    echo "  (unreadable)"
  fi
  echo "Filesystem table and mount checks:"
  issues="$(collect_fstab_issues "$fstab")"
  if [ -z "$issues" ]; then
    echo "  OK all fstab and mount checks passed"
  else
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      kind="${line%% *}"
      case "$kind" in
        FAIL) echo "  $line"; failures=$((failures + 1)) ;;
        WARN) echo "  $line"; warnings=$((warnings + 1)) ;;
        OK) echo "  $line" ;;
      esac
    done <<< "$issues"
  fi
  echo "Summary: $failures failure(s), $warnings warning(s)"
  [ "$failures" -eq 0 ]
}

# ---------------------------------------------------------------- fstab

storage_fstab_backup() {
  local dir="$STORAGE_BACKUP_DIR" backup ts
  install -d -m 0700 "$dir" 2>/dev/null || return 1
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  backup="$(mktemp "$dir/fstab.${ts}.XXXXXX" 2>/dev/null)" || return 1
  if ! cat /etc/fstab > "$backup" 2>/dev/null; then
    rm -f "$backup"
    return 1
  fi
  chmod 0600 "$backup" 2>/dev/null || true
  if ln -s "$(basename "$backup")" "$dir/.latest.$$" 2>/dev/null; then
    mv -Tf "$dir/.latest.$$" "$dir/latest" 2>/dev/null || true
  fi
  printf '%s\n' "$backup"
}

storage_fstab_preserve_meta() {
  local reference="$1" target="$2"
  chmod --reference="$reference" "$target" 2>/dev/null || return 1
  chown --reference="$reference" "$target" 2>/dev/null || return 1
}

storage_fstab_rollback() {
  local backup="$1" reason="$2" tmp
  tmp="$(mktemp "/etc/.fstab-rollback.XXXXXX" 2>/dev/null)" || {
    echo "ASTRA-FSTAB: FAIL rollback_error=$reason backup=$backup" >&2
    return 1
  }
  if ! cat "$backup" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL rollback_error=$reason backup=$backup" >&2
    return 1
  fi
  chmod --reference=/etc/fstab "$tmp" 2>/dev/null || chmod 0644 "$tmp"
  chown --reference=/etc/fstab "$tmp" 2>/dev/null || chown 0:0 "$tmp"
  mv -f "$tmp" /etc/fstab || {
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL rollback_error=$reason backup=$backup" >&2
    return 1
  }
  echo "ASTRA-FSTAB: rollback reason=$reason backup=$backup"
  return 0
}

storage_fstab_apply_temp() {
  local tmp="$1" backup="$2" expected issues
  [ -r "$tmp" ] || { echo "ASTRA-FSTAB: FAIL proposed file unavailable" >&2; return 1; }
  expected="$(sha256sum "$tmp" | awk '{ print $1 }')"
  if ! storage_fstab_preserve_meta /etc/fstab "$tmp"; then
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL cannot preserve /etc/fstab ownership/mode" >&2
    return 1
  fi
  if ! mv -f "$tmp" /etc/fstab; then
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL atomic replace failed" >&2
    return 1
  fi
  if [ "$(sha256sum /etc/fstab | awk '{ print $1 }')" != "$expected" ]; then
    storage_fstab_rollback "$backup" "content_mismatch_after_replace" || true
    return 1
  fi
  issues="$(collect_fstab_issues /etc/fstab)"
  if [ "$(storage_fail_count "$issues")" -gt 0 ]; then
    printf '%s\n' "$issues" >&2
    storage_fstab_rollback "$backup" "post_apply_validation_failed" || true
    return 1
  fi
  if [ -n "$issues" ]; then
    printf '%s\n' "$issues" | sed 's/^/  /'
  fi
  return 0
}

storage_fstab_add() {
  local entry="" yes=0 issues backup tmp
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      -*) echo "astra-ctl storage fstab add: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -n "$entry" ]; then
          echo "astra-ctl storage fstab add: unexpected argument '$1'" >&2
          return 2
        fi
        entry="$1"
        ;;
    esac
    shift
  done
  storage_require_root || return 1
  core_available || { echo "astra-ctl storage fstab: core helper library is missing" >&2; return 1; }
  if [ -z "$entry" ]; then
    echo "astra-ctl storage fstab add: entry line required" >&2
    return 2
  fi
  case "$entry" in
    *$'\n'*|*$'\r'*) echo "astra-ctl storage fstab add: entry must be a single line" >&2; return 2 ;;
  esac
  issues="$(core_fstab_entry_audit "$entry")"
  if [ "$(storage_fail_count "$issues")" -gt 0 ]; then
    printf '%s\n' "$issues"
    echo "ASTRA-FSTAB: FAIL action=add entry_invalid"
    return 1
  fi
  echo "ASTRA-FSTAB: preview action=add entry=$entry"
  storage_confirm "$yes" "Add this entry to /etc/fstab?" || return 1
  backup="$(storage_fstab_backup)" || { echo "ASTRA-FSTAB: FAIL cannot create backup" >&2; return 1; }
  tmp="$(mktemp "/etc/.fstab.XXXXXX" 2>/dev/null)" || {
    echo "ASTRA-FSTAB: FAIL cannot create temporary file" >&2
    return 1
  }
  if ! core_fstab_render_add /etc/fstab "$entry" > "$tmp"; then
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL cannot render proposed fstab" >&2
    return 1
  fi
  issues="$(collect_fstab_issues "$tmp")"
  if [ "$(storage_fail_count "$issues")" -gt 0 ]; then
    printf '%s\n' "$issues"
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL action=add validation_failed backup=$backup"
    return 1
  fi
  storage_fstab_apply_temp "$tmp" "$backup" || return 1
  echo "ASTRA-FSTAB: PASS action=add backup=$backup"
  return 0
}

storage_fstab_remove() {
  local target="" yes=0 issues backup tmp
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      -*) echo "astra-ctl storage fstab remove: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -n "$target" ]; then
          echo "astra-ctl storage fstab remove: unexpected argument '$1'" >&2
          return 2
        fi
        target="$1"
        ;;
    esac
    shift
  done
  storage_require_root || return 1
  core_available || { echo "astra-ctl storage fstab: core helper library is missing" >&2; return 1; }
  if [ -z "$target" ]; then
    echo "astra-ctl storage fstab remove: mountpoint required" >&2
    return 2
  fi
  if ! awk -v mp="$target" '$1 !~ /^[[:space:]]*#/ && NF >= 2 && $2 == mp { found = 1 } END { exit !found }' /etc/fstab; then
    echo "ASTRA-FSTAB: FAIL action=remove mountpoint=$target not-found" >&2
    return 1
  fi
  echo "ASTRA-FSTAB: preview action=remove mountpoint=$target"
  storage_confirm "$yes" "Remove the fstab entry for $target?" || return 1
  backup="$(storage_fstab_backup)" || { echo "ASTRA-FSTAB: FAIL cannot create backup" >&2; return 1; }
  tmp="$(mktemp "/etc/.fstab.XXXXXX" 2>/dev/null)" || {
    echo "ASTRA-FSTAB: FAIL cannot create temporary file" >&2
    return 1
  }
  if ! core_fstab_render_remove /etc/fstab "$target" > "$tmp"; then
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL cannot render proposed fstab" >&2
    return 1
  fi
  issues="$(collect_fstab_issues "$tmp")"
  if [ "$(storage_fail_count "$issues")" -gt 0 ]; then
    printf '%s\n' "$issues"
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL action=remove validation_failed backup=$backup"
    return 1
  fi
  storage_fstab_apply_temp "$tmp" "$backup" || return 1
  if awk -v mp="$target" '$1 !~ /^[[:space:]]*#/ && NF >= 2 && $2 == mp { found = 1 } END { exit !found }' /etc/fstab; then
    storage_fstab_rollback "$backup" "entry_still_present" || true
    return 1
  fi
  echo "ASTRA-FSTAB: PASS action=remove backup=$backup"
  return 0
}

storage_fstab_restore() {
  local backup_arg="" yes=0 backup prev tmp issues
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      -*) echo "astra-ctl storage fstab restore: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -n "$backup_arg" ]; then
          echo "astra-ctl storage fstab restore: unexpected argument '$1'" >&2
          return 2
        fi
        backup_arg="$1"
        ;;
    esac
    shift
  done
  storage_require_root || return 1
  core_available || { echo "astra-ctl storage fstab: core helper library is missing" >&2; return 1; }
  if [ -z "$backup_arg" ]; then
    echo "astra-ctl storage fstab restore: backup file required" >&2
    return 2
  fi
  if [ "$backup_arg" = "latest" ]; then
    backup="$(readlink -f -- "$STORAGE_BACKUP_DIR/latest" 2>/dev/null || true)"
  else
    backup="$(readlink -f -- "$backup_arg" 2>/dev/null || true)"
  fi
  if [ -z "$backup" ] || [ ! -f "$backup" ] || [ ! -r "$backup" ]; then
    echo "ASTRA-FSTAB: FAIL action=restore backup=$backup_arg unreadable" >&2
    return 1
  fi
  issues="$(collect_fstab_issues "$backup")"
  if [ "$(storage_fail_count "$issues")" -gt 0 ]; then
    printf '%s\n' "$issues" >&2
    echo "ASTRA-FSTAB: FAIL action=restore backup=$backup validation_failed" >&2
    return 1
  fi
  if cmp -s "$backup" /etc/fstab; then
    echo "ASTRA-FSTAB: PASS action=restore backup=$backup already-matches"
    return 0
  fi
  echo "ASTRA-FSTAB: preview action=restore backup=$backup"
  storage_confirm "$yes" "Restore /etc/fstab from $backup (original saved first)?" || return 1
  prev="$(storage_fstab_backup)" || { echo "ASTRA-FSTAB: FAIL cannot back up current fstab" >&2; return 1; }
  tmp="$(mktemp "/etc/.fstab-restore.XXXXXX" 2>/dev/null)" || {
    echo "ASTRA-FSTAB: FAIL cannot create temporary file" >&2
    return 1
  }
  if ! cat "$backup" > "$tmp"; then
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL cannot read backup" >&2
    return 1
  fi
  issues="$(collect_fstab_issues "$tmp")"
  if [ "$(storage_fail_count "$issues")" -gt 0 ]; then
    printf '%s\n' "$issues" >&2
    rm -f "$tmp"
    echo "ASTRA-FSTAB: FAIL action=restore validation_failed" >&2
    return 1
  fi
  storage_fstab_apply_temp "$tmp" "$prev" || return 1
  echo "ASTRA-FSTAB: PASS action=restore backup=$backup previous_backup=$prev"
  return 0
}

storage_cmd_fstab() {
  local sub="${1:-check}" file="/etc/fstab" issues failures warnings
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    list)
      if [ "$#" -gt 0 ]; then file="$1"; fi
      if [ ! -r "$file" ]; then
        echo "ASTRA-FSTAB: FAIL list file=$file unreadable"
        return 1
      fi
      echo "Filesystem table: $file"
      storage_fstab_entries "$file"
      return 0
      ;;
    check)
      if [ "$#" -gt 0 ]; then file="$1"; fi
      if [ ! -r "$file" ]; then
        echo "ASTRA-FSTAB: FAIL check file=$file unreadable"
        return 1
      fi
      echo "Filesystem table: $file"
      issues="$(collect_fstab_issues "$file")"
      if [ -n "$issues" ]; then
        printf '%s\n' "$issues"
      else
        echo "OK   all fstab and mount checks passed"
      fi
      failures="$(storage_fail_count "$issues")"
      warnings="$(storage_warn_count "$issues")"
      if [ "$failures" -eq 0 ]; then
        echo "ASTRA-FSTAB: PASS file=$file failures=0 warnings=$warnings"
        return 0
      fi
      echo "ASTRA-FSTAB: FAIL file=$file failures=$failures warnings=$warnings"
      return 1
      ;;
    add) storage_fstab_add "$@" ;;
    remove) storage_fstab_remove "$@" ;;
    restore) storage_fstab_restore "$@" ;;
    -h|--help|help)
      cat <<'EOF'
Usage: astra-ctl storage fstab <list|check|add|remove|restore> [arguments]
  list [FILE]                       Structured listing of fstab entries
  check [FILE]                      Validate fstab syntax, identifiers, devices, mountpoints and options
  add ENTRY --yes                   Back up, validate, atomically add, verify and roll back on failure
  remove MOUNTPOINT --yes           Back up, validate, atomically remove, verify and roll back on failure
  restore BACKUP|latest --yes       Restore a backup atomically (current file backed up first)
EOF
      return 0
      ;;
    *)
      echo "astra-ctl storage fstab: unknown subcommand '$sub'" >&2
      return 2
      ;;
  esac
}

# ---------------------------------------------------------------- fsck

storage_cmd_fsck() {
  local dev="" repair=0 yes=0 resolved before fstype tool mounts mounted is_root rootsrc
  local args out rc accepted vargs vout vrc before2
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repair) repair=1 ;;
      --yes) yes=1 ;;
      -*) echo "astra-ctl storage fsck: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -n "$dev" ]; then
          echo "astra-ctl storage fsck: unexpected argument '$1'" >&2
          return 2
        fi
        dev="$1"
        ;;
    esac
    shift
  done
  storage_require_root || return 1
  core_available || { echo "astra-ctl storage fsck: core helper library is missing" >&2; return 1; }
  if [ -z "$dev" ]; then
    echo "astra-ctl storage fsck: device required" >&2
    return 2
  fi
  resolved="$(storage_resolve_block "$dev")" || return 1
  before="$(storage_identity "$resolved")" || {
    echo "FAIL cannot read block device identity for $resolved"
    return 1
  }
  fstype="$(storage_blkid_type "$resolved")"
  if [ -z "$fstype" ]; then
    fstype="$(lsblk -dn -o FSTYPE "$resolved" 2>/dev/null | tr -d '[:space:]')"
  fi
  if [ -z "$fstype" ]; then
    echo "FAIL cannot detect filesystem type on $resolved"
    return 1
  fi
  if [ "$fstype" = "swap" ]; then
    echo "FAIL $resolved is a swap device, not a filesystem"
    return 1
  fi
  if [ "$fstype" = "crypto_LUKS" ]; then
    echo "FAIL $resolved is a LUKS container; open it with 'astra-ctl storage luks open' and check the mapping instead"
    return 1
  fi
  tool="$(core_fsck_tool_for "$fstype")" || {
    echo "FAIL unsupported filesystem type '$fstype' for checking (supported with tools: ext2/3/4, vfat/msdos/fat, xfs, btrfs)"
    return 1
  }
  mounts="$(storage_mountpoints_of "$resolved")"
  mounted=0
  [ -n "$mounts" ] && mounted=1
  is_root=0
  rootsrc="$(findmnt -n -o SOURCE / 2>/dev/null | head -n 1 || true)"
  if [ -n "$rootsrc" ] && [ "$(readlink -f -- "$rootsrc" 2>/dev/null || printf '%s' "$rootsrc")" = "$resolved" ]; then
    is_root=1
  fi
  if [ "$mounted" -eq 1 ] && { [ "$fstype" = "xfs" ] || [ "$fstype" = "btrfs" ]; }; then
    echo "FAIL filesystem $resolved ($fstype) is mounted at $(printf '%s' "$mounts" | tr '\n' ' '); $fstype offline checking is required because its checker refuses a mounted filesystem - unmount it first"
    return 1
  fi
  if [ "$repair" -eq 1 ]; then
    if [ "$mounted" -eq 1 ]; then
      echo "FAIL filesystem $resolved ($fstype) is mounted at $(printf '%s' "$mounts" | tr '\n' ' ')- unmount it before repair"
      if [ "$is_root" -eq 1 ]; then
        echo "The root filesystem cannot be unmounted from the running system, and repairing a mounted filesystem can corrupt metadata."
        echo "Offline recovery path: boot the Astra live medium (or another rescue environment), then run:"
        echo "  sudo astra-ctl storage fsck $resolved --repair --yes"
        echo "The installed GRUB single-user recovery shell mounts the root read-write for file edits; use the live medium when a full offline fsck is required."
      fi
      return 1
    fi
    if ! command -v "$tool" >/dev/null 2>&1; then
      echo "FAIL required filesystem checker '$tool' for $fstype is not installed"
      return 1
    fi
    storage_confirm "$yes" "Repairing $resolved ($fstype) may modify filesystem metadata and lose data on uncorrectable corruption. Continue?" || return 1
    before2="$(storage_identity "$resolved")" || before2=""
    if [ -z "$before2" ] || [ "$before2" != "$before" ]; then
      echo "FAIL device identity changed before repair; aborting"
      return 1
    fi
    args="$(core_fsck_repair_args "$fstype")"
    echo "ASTRA-FSCK: info device=$resolved fstype=$fstype mode=repair tool=$tool args=$args"
    # shellcheck disable=SC2086
    out="$("$tool" $args "$resolved" 2>&1)"
    rc=$?
    [ -n "$out" ] && printf '%s\n' "$out"
    accepted=1
    case "$fstype" in
      ext2|ext3|ext4) case "$rc" in 0|1|2) accepted=0 ;; esac ;;
      vfat|msdos|fat) case "$rc" in 0|1) accepted=0 ;; esac ;;
      xfs|btrfs) case "$rc" in 0) accepted=0 ;; esac ;;
    esac
    if [ "$accepted" -ne 0 ]; then
      echo "ASTRA-FSCK: FAIL device=$resolved fstype=$fstype mode=repair tool=$tool exit=$rc"
      return 1
    fi
    vargs="$(core_fsck_diagnostic_args "$fstype" 0)"
    # shellcheck disable=SC2086
    vout="$("$tool" $vargs "$resolved" 2>&1)"
    vrc=$?
    [ -n "$vout" ] && printf '%s\n' "$vout"
    if [ "$vrc" -ne 0 ]; then
      echo "ASTRA-FSCK: FAIL device=$resolved fstype=$fstype mode=repair tool=$tool verify=not-clean exit=$vrc"
      return 1
    fi
    echo "ASTRA-FSCK: PASS device=$resolved fstype=$fstype mode=repair tool=$tool verify=clean"
    return 0
  fi
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "FAIL required filesystem checker '$tool' for $fstype is not installed"
    return 1
  fi
  if [ "$mounted" -eq 1 ]; then
    echo "ASTRA-FSCK: info filesystem is mounted at $(printf '%s' "$mounts" | tr '\n' ' ')- diagnostic-only check (repair refused while mounted)"
  fi
  args="$(core_fsck_diagnostic_args "$fstype" "$mounted")"
  echo "ASTRA-FSCK: info device=$resolved fstype=$fstype mode=readonly mounted=$mounted tool=$tool args=$args"
  # shellcheck disable=SC2086
  out="$("$tool" $args "$resolved" 2>&1)"
  rc=$?
  [ -n "$out" ] && printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "ASTRA-FSCK: PASS device=$resolved fstype=$fstype mode=readonly mounted=$mounted result=clean"
    return 0
  fi
  echo "ASTRA-FSCK: FAIL device=$resolved fstype=$fstype mode=readonly mounted=$mounted result=errors_or_operational exit=$rc"
  return 1
}

# ---------------------------------------------------------------- mkfs

storage_cmd_mkfs() {
  local dev="" fstype="" label="" yes=0 resolved before type id children actual_type actual_label expected_label tool out
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --fstype)
        [ "$#" -ge 2 ] || { echo "astra-ctl storage mkfs: --fstype requires a value" >&2; return 2; }
        fstype="$2"; shift ;;
      --label)
        [ "$#" -ge 2 ] || { echo "astra-ctl storage mkfs: --label requires a value" >&2; return 2; }
        label="$2"; shift ;;
      --yes) yes=1 ;;
      -*) echo "astra-ctl storage mkfs: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -n "$dev" ]; then
          echo "astra-ctl storage mkfs: unexpected argument '$1'" >&2
          return 2
        fi
        dev="$1"
        ;;
    esac
    shift
  done
  storage_require_root || return 1
  if [ -z "$dev" ] || [ -z "$fstype" ] || [ -z "$label" ]; then
    echo "astra-ctl storage mkfs: DEVICE --fstype ext2|ext3|ext4|vfat|xfs|btrfs|swap --label LABEL required" >&2
    return 2
  fi
  resolved="$(storage_resolve_block "$dev")" || return 1
  case "$fstype" in
    ext2|ext3|ext4) tool="mkfs.$fstype"; [[ "$label" =~ ^[A-Za-z0-9_.-]{1,16}$ ]] || { echo "FAIL invalid $fstype label (1-16 alphanumeric/._- characters)" >&2; return 2; } ;;
    vfat) tool="mkfs.vfat"; label="$(printf '%s' "$label" | tr 'a-z' 'A-Z')"; [[ "$label" =~ ^[A-Z0-9_-]{1,11}$ ]] || { echo "FAIL invalid vfat label (1-11 uppercase alphanumeric/_/- characters)" >&2; return 2; } ;;
    xfs) tool="mkfs.xfs"; [[ "$label" =~ ^[A-Za-z0-9_.-]{1,12}$ ]] || { echo "FAIL invalid xfs label (1-12 alphanumeric/._- characters)" >&2; return 2; } ;;
    btrfs) tool="mkfs.btrfs"; [[ "$label" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || { echo "FAIL invalid btrfs label (1-64 alphanumeric/._- characters)" >&2; return 2; } ;;
    swap) tool="mkswap"; [[ "$label" =~ ^[A-Za-z0-9_.-]{1,15}$ ]] || { echo "FAIL invalid swap label (1-15 alphanumeric/._- characters)" >&2; return 2; } ;;
    *) echo "FAIL unsupported mkfs filesystem type '$fstype' (supported: ext2, ext3, ext4, vfat, xfs, btrfs, swap)" >&2; return 2 ;;
  esac
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "FAIL required filesystem tool '$tool' is not installed"
    return 1
  fi
  if storage_is_system_device "$resolved"; then
    echo "FAIL refusing to format system device $resolved (root or boot filesystem); use the live medium for system disk changes"
    return 1
  fi
  if [ -n "$(storage_mountpoints_of "$resolved")" ]; then
    echo "FAIL $resolved is mounted; unmount it before formatting"
    return 1
  fi
  if swap_path_active "$resolved"; then
    echo "FAIL $resolved is an active swap device; disable swap before formatting"
    return 1
  fi
  type="$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')"
  children="$(lsblk -nrpo NAME "$resolved" 2>/dev/null | tail -n +2 || true)"
  if storage_is_whole_disk_type "$type" && [ -n "$children" ]; then
    echo "FAIL $resolved is a whole disk with partitions; format a partition instead of destroying the partition table"
    return 1
  fi
  before="$(storage_identity "$resolved")" || { echo "FAIL cannot read device identity" >&2; return 1; }
  echo "ASTRA-MKFS: preview device=$resolved type=$type size=$(lsblk -dn -o SIZE "$resolved" 2>/dev/null | tr -d '[:space:]') current_type=$(storage_blkid_type "$resolved") current_label=$(storage_blkid_label "$resolved") new_fstype=$fstype new_label=$label"
  storage_confirm "$yes" "Format $resolved as $fstype with label '$label'? This destroys existing filesystem contents." || return 1
  if [ "$(storage_identity "$resolved" 2>/dev/null || true)" != "$before" ]; then
    echo "FAIL device identity changed before formatting; aborting"
    return 1
  fi
  case "$fstype" in
    ext2|ext3|ext4)
      out="$(mkfs.$fstype -F -q -L "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkfs.$fstype failed"; return 1; }
      ;;
    vfat)
      out="$(mkfs.vfat -F 32 -n "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkfs.vfat failed"; return 1; }
      ;;
    xfs)
      out="$(mkfs.xfs -f -L "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkfs.xfs failed"; return 1; }
      ;;
    btrfs)
      out="$(mkfs.btrfs -f -L "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkfs.btrfs failed"; return 1; }
      ;;
    swap)
      out="$(mkswap -L "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkswap failed"; return 1; }
      ;;
  esac
  command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
  actual_type="$(storage_blkid_type "$resolved")"
  actual_label="$(storage_blkid_label "$resolved")"
  expected_label="$label"
  if [ "$fstype" = "vfat" ]; then
    actual_label="$(printf '%s' "$actual_label" | tr 'a-z' 'A-Z')"
  fi
  if [ "$actual_type" != "$fstype" ] || [ "$actual_label" != "$expected_label" ]; then
    echo "ASTRA-MKFS: FAIL device=$resolved verify_failed type=$actual_type label=$actual_label"
    return 1
  fi
  echo "ASTRA-MKFS: PASS device=$resolved fstype=$fstype label=$expected_label"
  return 0
}

# ---------------------------------------------------------------- swap

storage_swap_resolve_path() {
  local input="${1:-}" resolved
  if [ -z "$input" ]; then
    echo "swap path required" >&2
    return 1
  fi
  case "$input" in
    -*|*' '*|*$'\n'*|*$'\r'*) echo "invalid swap path '$input'" >&2; return 1 ;;
  esac
  if [ -b "$input" ]; then
    storage_resolve_block "$input"
    return $?
  fi
  if [ -L "$input" ]; then
    echo "refusing symlink swap file: $input" >&2
    return 1
  fi
  case "$input" in
    /*) ;;
    *) echo "swap file path must be absolute: $input" >&2; return 1 ;;
  esac
  if [ ! -f "$input" ]; then
    echo "swap file does not exist: $input" >&2
    return 1
  fi
  resolved="$(readlink -f -- "$input" 2>/dev/null || true)"
  [ -n "$resolved" ] && [ -f "$resolved" ] || { echo "cannot resolve swap file: $input" >&2; return 1; }
  printf '%s\n' "$resolved"
}

storage_cmd_swap() {
  local sub="${1:-status}"
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    status)
      echo "Swap status"
      if [ -r /proc/swaps ]; then
        sed 's/^/  /' /proc/swaps
      else
        echo "  /proc/swaps unavailable"
      fi
      if command -v swapon >/dev/null 2>&1; then
        echo "swapon --show:"
        swapon --show 2>&1 | sed 's/^/  /' || true
      fi
      echo "fstab swap entries:"
      if storage_fstab_entries /etc/fstab 2>/dev/null | awk '/(^| )mountpoint=(none|swap)( |$)|(^| )fstype=swap( |$)/ { print "  " $0 }'; then :; fi
      echo "SWAP-STATUS: PASS active=$(awk 'NR > 1 { n++ } END { print n + 0 }' /proc/swaps 2>/dev/null || echo 0)"
      return 0
      ;;
    enable)
      local path="" yes=0 resolved mounts out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage swap enable: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$path" ]; then echo "astra-ctl storage swap enable: unexpected argument '$1'" >&2; return 2; fi; path="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      resolved="$(storage_swap_resolve_path "$path")" || return 1
      if [ -b "$resolved" ]; then
        mounts="$(storage_mountpoints_of "$resolved" || true)"
        if [ -n "$mounts" ]; then
          echo "FAIL block device $resolved is mounted; unmount it before activating as swap"
          return 1
        fi
      fi
      if [ "$(storage_blkid_type "$resolved")" != "swap" ]; then
        echo "FAIL $resolved has no swap signature (use mkswap or 'storage swap create-file')"
        return 1
      fi
      if swap_path_active "$resolved"; then
        echo "ASTRA-SWAP: PASS action=enable path=$resolved already-active"
        return 0
      fi
      echo "ASTRA-SWAP: preview action=enable path=$resolved"
      storage_confirm "$yes" "Activate swap on $resolved?" || return 1
      if ! out="$(swapon "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-SWAP: FAIL action=enable path=$resolved"
        return 1
      fi
      if ! swap_path_active "$resolved"; then
        echo "ASTRA-SWAP: FAIL action=enable path=$resolved verify_failed"
        return 1
      fi
      echo "ASTRA-SWAP: PASS action=enable path=$resolved"
      return 0
      ;;
    disable)
      local path="" yes=0 resolved out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage swap disable: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$path" ]; then echo "astra-ctl storage swap disable: unexpected argument '$1'" >&2; return 2; fi; path="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      resolved="$(storage_swap_resolve_path "$path")" || return 1
      if ! swap_path_active "$resolved"; then
        echo "FAIL $resolved is not an active swap device"
        return 1
      fi
      echo "ASTRA-SWAP: preview action=disable path=$resolved"
      storage_confirm "$yes" "Deactivate swap on $resolved?" || return 1
      if ! out="$(swapoff "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-SWAP: FAIL action=disable path=$resolved"
        return 1
      fi
      if swap_path_active "$resolved"; then
        echo "ASTRA-SWAP: FAIL action=disable path=$resolved verify_failed"
        return 1
      fi
      echo "ASTRA-SWAP: PASS action=disable path=$resolved"
      return 0
      ;;
    create-file)
      local path="" size="" yes=0 parent avail_kib need_kib out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage swap create-file: unknown option '$1'" >&2; return 2 ;;
          *)
            if [ -z "$path" ]; then path="$1"
            elif [ -z "$size" ]; then size="$1"
            else echo "astra-ctl storage swap create-file: unexpected argument '$1'" >&2; return 2
            fi
            ;;
        esac
        shift
      done
      storage_require_root || return 1
      if [ -z "$path" ] || [ -z "$size" ]; then
        echo "astra-ctl storage swap create-file: PATH SIZE_MIB required" >&2
        return 2
      fi
      case "$path" in
        /*) ;;
        *) echo "FAIL swap file path must be absolute" >&2; return 2 ;;
      esac
      case "$path" in
        *' '*|*$'\n'*|*$'\r'*|*..*) echo "FAIL invalid swap file path '$path'" >&2; return 2 ;;
      esac
      case "$size" in
        ''|*[!0-9]*) echo "FAIL size must be a positive integer number of MiB" >&2; return 2 ;;
      esac
      if [ "$size" -lt 1 ] || [ "$size" -gt 65536 ]; then
        echo "FAIL size must be between 1 and 65536 MiB" >&2; return 2
      fi
      if [ -e "$path" ] || [ -L "$path" ]; then
        echo "FAIL swap file already exists: $path"
        return 1
      fi
      parent="$(dirname -- "$path")"
      if [ ! -d "$parent" ]; then
        echo "FAIL parent directory does not exist: $parent"
        return 1
      fi
      need_kib=$(( size * 1024 + 4096 ))
      avail_kib="$(df -Pk "$parent" 2>/dev/null | awk 'NR == 2 { print $4 }')"
      if [ -z "$avail_kib" ] || [ "$avail_kib" -lt "$need_kib" ]; then
        echo "FAIL insufficient disk space for ${size} MiB swap file on $parent (${avail_kib:-unknown} KiB available, need ${need_kib} KiB)"
        return 1
      fi
      echo "ASTRA-SWAP: preview action=create-file path=$path size_mib=$size available_kib=$avail_kib"
      storage_confirm "$yes" "Create and mkswap a ${size} MiB swap file at $path?" || return 1
      umask 077
      if command -v fallocate >/dev/null 2>&1; then
        if ! fallocate -l "${size}M" "$path" 2>/dev/null; then
          if ! dd if=/dev/zero of="$path" bs=1M count="$size" status=none 2>/dev/null; then
            rm -f "$path"
            echo "FAIL could not allocate ${size} MiB swap file at $path"
            return 1
          fi
        fi
      else
        if ! dd if=/dev/zero of="$path" bs=1M count="$size" status=none 2>/dev/null; then
          rm -f "$path"
          echo "FAIL could not allocate ${size} MiB swap file at $path"
          return 1
        fi
      fi
      chmod 0600 "$path" || { rm -f "$path"; echo "FAIL cannot set swap file mode"; return 1; }
      sync
      if ! out="$(mkswap "$path" 2>&1)"; then
        printf '%s\n' "$out"
        rm -f "$path"
        echo "ASTRA-SWAP: FAIL action=create-file path=$path mkswap_failed"
        return 1
      fi
      if [ "$(storage_blkid_type "$path")" != "swap" ]; then
        rm -f "$path"
        echo "ASTRA-SWAP: FAIL action=create-file path=$path verify_failed"
        return 1
      fi
      echo "ASTRA-SWAP: PASS action=create-file path=$path size_mib=$size mode=600"
      return 0
      ;;
    -h|--help|help)
      echo "Usage: astra-ctl storage swap <status|enable|disable|create-file> ..."
      return 0
      ;;
    *)
      echo "astra-ctl storage swap: unknown subcommand '$sub'" >&2
      return 2
      ;;
  esac
}

# ---------------------------------------------------------------- partitions

storage_partition_holders_check() {
  local part="$1" holders
  holders="$(storage_block_holders "$part" | tr '\n' ' ')"
  holders="${holders% }"
  if [ -n "$holders" ]; then
    echo "FAIL partition $part has dependent device-mapper/LVM/RAID holders: $holders; deactivate, close or stop them first"
    return 1
  fi
  return 0
}

storage_partition_container_check() {
  local part="$1" fs
  fs="$(storage_fstype_of "$part")"
  case "$fs" in
    LVM2_member|crypto_LUKS|linux_raid_member)
      echo "FAIL partition $part contains a $fs container; close, deactivate or stop it and resize the container with its native tools before changing partition boundaries"
      return 1
      ;;
  esac
  return 0
}

storage_partition_info_line() {
  local disk="$1" num="$2"
  parted -m -s "$disk" unit MiB print 2>/dev/null | awk -F: -v n="$num" '$1 == n { print; exit }'
}

storage_wait_partition_size() {
  local dev="$1" expected_bytes="$2" i actual
  for i in $(seq 1 24); do
    actual="$(lsblk -bdn -o SIZE "$dev" 2>/dev/null | tr -d '[:space:]')"
    if [ -n "$actual" ] && awk -v a="$actual" -v e="$expected_bytes" 'BEGIN { d = a - e; if (d < 0) d = -d; exit !(d <= 2 * 1048576) }'; then
      return 0
    fi
    command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
    sleep 0.25
  done
  return 1
}

storage_partition_verify_disk() {
  local disk="$1" table out line num start flags failures=0 count=0 aligned=1 node found extra
  local ptable_nums kernel_nums
  table="$(lsblk -dn -o PTTYPE "$disk" 2>/dev/null | tr -d '[:space:]')"
  if [ -z "$table" ]; then
    echo "FAIL $disk has no partition table"
    echo "ASTRA-PARTITION-VERIFY: FAIL disk=$disk reason=no_table"
    return 1
  fi
  storage_refresh_partition_table "$disk" >/dev/null 2>&1 || true
  out="$(parted -m -s "$disk" unit MiB print 2>&1)" || {
    printf '%s\n' "$out" | sed 's/^/  /'
    echo "ASTRA-PARTITION-VERIFY: FAIL disk=$disk reason=parted_failed"
    return 1
  }
  if printf '%s\n' "$out" | grep -qi 'overlap'; then
    echo "FAIL $disk reports overlapping partitions"
    failures=$((failures + 1))
  fi
  if printf '%s\n' "$out" | grep -qi 'not in disk order'; then
    echo "WARN $disk partition table entries are not in disk order"
  fi
  ptable_nums=""
  while IFS= read -r line; do
    num="$(printf '%s\n' "$line" | awk -F: '{print $1}')"
    case "$num" in ''|*[!0-9]*) continue ;; esac
    count=$((count + 1))
    start="$(printf '%s\n' "$line" | awk -F: '{print $2}' | sed 's/[^0-9.]//g')"
    flags="$(printf '%s\n' "$line" | awk -F: '{print $7}' | sed 's/;$//')"
    ptable_nums="$ptable_nums $num"
    if printf '%s\n' "$flags" | grep -qE '(^|,)esp(,|$)'; then
      if [ "$table" != "gpt" ]; then
        echo "FAIL partition $num has the ESP flag on a $table table"
        failures=$((failures + 1))
      fi
    fi
    if ! awk -v s="$start" 'BEGIN { if (s == "") exit 1; n = int(s); exit !(s - n < 0.001) }'; then
      echo "WARN partition $num starts at ${start}MiB (not 1 MiB aligned)"
      aligned=0
    fi
    node="$(core_partition_path "$disk" "$num")"
    found="$(lsblk -nrpo NAME,PARTN "$disk" 2>/dev/null | awk -v n="$num" '$2 == n { print $1; exit }')"
    if [ -z "$found" ] || [ ! -b "$found" ]; then
      if [ ! -b "$node" ] || [ "$(lsblk -no PARTN "$node" 2>/dev/null | tr -d '[:space:]')" != "$num" ]; then
        echo "FAIL partition $num in the on-disk table has no kernel block device (run partprobe $disk)"
        failures=$((failures + 1))
      fi
    fi
  done < <(printf '%s\n' "$out" | awk -F: '$1 ~ /^[0-9]+$/')
  kernel_nums="$(lsblk -nrpo PARTN "$disk" 2>/dev/null | awk 'NF { print $1 }' | sort -n | tr '\n' ' ')"
  for num in $kernel_nums; do
    case " $ptable_nums " in
      *" $num "*) ;;
      *) echo "WARN kernel partition $num is not present in the on-disk partition table (interrupted operation or stale kernel view)"; ;;
    esac
  done
  extra="$(printf '%s\n' "$out" | awk -F: '/^\/dev\// { gsub(/;/, "", $6); print $6; exit }')"
  if [ "$failures" -gt 0 ]; then
    echo "ASTRA-PARTITION-VERIFY: FAIL disk=$disk table=$extra partitions=$count failures=$failures"
    return 1
  fi
  echo "ASTRA-PARTITION-VERIFY: PASS disk=$disk table=$extra partitions=$count aligned=$aligned"
  return 0
}

storage_cmd_partition() {
  local sub="${1:-list}"
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    list)
      local disk="" resolved before i
      if [ "$#" -ne 1 ]; then echo "astra-ctl storage partition list: DISK required" >&2; return 2; fi
      resolved="$(storage_resolve_block "$1")" || return 1
      storage_is_whole_disk_type "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" || { echo "FAIL not a whole disk: $resolved"; return 1; }
      echo "Partition table inspection: $resolved"
      echo "Disk: model=$(lsblk -dn -o MODEL "$resolved" 2>/dev/null | sed 's/^ *//; s/ *$//') size=$(lsblk -bdn -o SIZE "$resolved" 2>/dev/null) transport=$(lsblk -dn -o TRAN "$resolved" 2>/dev/null | tr -d '[:space:]') table=$(lsblk -dn -o PTTYPE "$resolved" 2>/dev/null | tr -d '[:space:]')"
      if storage_disk_is_system_disk "$resolved"; then echo "System disk: yes (hosts running root or boot filesystem)"; fi
      if storage_disk_has_other_os "$resolved"; then echo "WARN other-OS partitions detected (NTFS/exFAT/Windows data partition type)"; fi
      echo "Partitions:"
      lsblk -o NAME,PATH,SIZE,TYPE,PARTN,PARTTYPE,FSTYPE,LABEL,UUID,MOUNTPOINTS,MODEL "$resolved" 2>&1 | sed 's/^/  /'
      if command -v parted >/dev/null 2>&1; then
        echo "Parted layout (MiB):"
        parted -m -s "$resolved" unit MiB print 2>&1 | sed 's/^/  /' || true
      fi
      return 0
      ;;
    create)
      local disk="" size="" role="" table="" yes=0 resolved before ptt planned_table total_mib
      local free_line free_start free_end free_size free_start_int free_end_int end_mib before_nums after_nums newnum newpart out actual_bytes i fs_type
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --size) [ "$#" -ge 2 ] || { echo "astra-ctl storage partition create: --size requires MiB" >&2; return 2; }; size="$2"; shift ;;
          --role) [ "$#" -ge 2 ] || { echo "astra-ctl storage partition create: --role requires linux|swap|efi" >&2; return 2; }; role="$2"; shift ;;
          --table) [ "$#" -ge 2 ] || { echo "astra-ctl storage partition create: --table requires gpt|msdos" >&2; return 2; }; table="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage partition create: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$disk" ]; then echo "astra-ctl storage partition create: unexpected argument '$1'" >&2; return 2; fi; disk="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v parted >/dev/null 2>&1 || { echo "FAIL parted is not installed" >&2; return 1; }
      if [ -z "$disk" ] || [ -z "$size" ] || [ -z "$role" ]; then
        echo "astra-ctl storage partition create: DISK --size MIB --role linux|swap|efi required" >&2
        return 2
      fi
      case "$size" in ''|*[!0-9]*) echo "FAIL size must be a positive integer number of MiB" >&2; return 2 ;; esac
      if [ "$size" -lt 1 ]; then echo "FAIL size must be at least 1 MiB" >&2; return 2; fi
      case "$role" in linux|swap|efi) ;; *) echo "FAIL role must be linux, swap or efi" >&2; return 2 ;; esac
      case "$table" in ''|gpt|msdos) ;; *) echo "FAIL --table must be gpt or msdos" >&2; return 2 ;; esac
      resolved="$(storage_resolve_block "$disk")" || return 1
      storage_is_whole_disk_type "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" || { echo "FAIL not a whole disk: $resolved"; return 1; }
      if storage_disk_is_system_disk "$resolved"; then
        echo "FAIL $resolved hosts the running root/boot filesystem; refusing partition table changes on the running system disk (use the live medium)"
        return 1
      fi
      if storage_disk_in_use "$resolved"; then
        echo "FAIL $resolved has mounted partitions or active swap; unmount all partitions and disable swap on it first"
        return 1
      fi
      before="$(storage_identity "$resolved")" || { echo "FAIL cannot read disk identity" >&2; return 1; }
      ptt="$(lsblk -dn -o PTTYPE "$resolved" 2>/dev/null | tr -d '[:space:]')"
      if [ -z "$ptt" ]; then
        [ -n "$table" ] || { echo "FAIL $resolved has no partition table; specify --table gpt or --table msdos" >&2; return 1; }
        planned_table="$table"
        total_mib="$(lsblk -bdn -o SIZE "$resolved" 2>/dev/null | awk -v s="$size" '{ printf "%d", $1 / 1048576 }')"
        if [ -z "$total_mib" ] || [ $(( total_mib - 3 )) -lt "$size" ]; then
          echo "FAIL requested ${size} MiB does not fit on $resolved (${total_mib:-unknown} MiB)"
          return 1
        fi
        free_line="(new $planned_table table; free space will be computed after label creation)"
      else
        if [ -n "$table" ] && [ "$table" != "$ptt" ]; then
          echo "FAIL $resolved already has a $ptt partition table (requested --table $table); refusing to rewrite it"
          return 1
        fi
        planned_table="$ptt"
        free_line="$(parted -m -s "$resolved" unit MiB print free 2>/dev/null | core_parted_largest_free || true)"
        if [ -z "$free_line" ]; then echo "FAIL no free space found on $resolved"; return 1; fi
        read -r free_start free_end free_size <<< "$free_line"
        if ! awk -v s="$size" -v f="$free_size" 'BEGIN { exit !((s + 0) <= (f + 0)) }'; then
          echo "FAIL requested ${size} MiB exceeds largest free region ${free_size} MiB on $resolved"
          return 1
        fi
        free_start_int="$(awk -v s="$free_start" 'BEGIN { n = int(s); if (s > n) n++; if (n < 1) n = 1; print n }')"
        free_end_int="$(awk -v e="$free_end" 'BEGIN { print int(e) }')"
        if [ $(( free_end_int - free_start_int )) -lt "$size" ]; then
          echo "FAIL requested ${size} MiB does not fit in aligned free space on $resolved (usable=$(( free_end_int - free_start_int )) MiB, 1 MiB alignment)"
          return 1
        fi
      fi
      echo "ASTRA-PARTITION: preview action=create disk=$resolved table=$planned_table size_mib=$size role=$role"
      echo "  existing partitions:"
      lsblk -nrpo NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS "$resolved" 2>/dev/null | sed 's/^/    /'
      if [ -n "$free_line" ] && [ "$free_line" != "(new $planned_table table; free space will be computed after label creation)" ]; then
        echo "  largest free region: start=${free_start}MiB end=${free_end}MiB size=${free_size}MiB"
      else
        echo "  $free_line"
      fi
      if storage_disk_has_other_os "$resolved"; then
        echo "  WARN other-OS filesystem/partition types detected on this disk"
      fi
      storage_confirm "$yes" "Create a ${size} MiB $role partition on $resolved (${planned_table})?" || return 1
      if [ "$(storage_identity "$resolved" 2>/dev/null || true)" != "$before" ]; then
        echo "FAIL disk identity changed before partition creation; aborting"
        return 1
      fi
      if [ -z "$ptt" ]; then
        if ! out="$(parted -s "$resolved" mklabel "$planned_table" 2>&1)"; then
          printf '%s\n' "$out"
          echo "ASTRA-PARTITION: FAIL action=create disk=$resolved label_failed"
          return 1
        fi
        free_line="$(parted -m -s "$resolved" unit MiB print free 2>/dev/null | core_parted_largest_free || true)"
        if [ -z "$free_line" ]; then
          echo "ASTRA-PARTITION: FAIL action=create disk=$resolved no_free_space"
          return 1
        fi
        read -r free_start free_end free_size <<< "$free_line"
        free_start_int="$(awk -v s="$free_start" 'BEGIN { n = int(s); if (s > n) n++; if (n < 1) n = 1; print n }')"
        free_end_int="$(awk -v e="$free_end" 'BEGIN { print int(e) }')"
        if [ $(( free_end_int - free_start_int )) -lt "$size" ]; then
          echo "ASTRA-PARTITION: FAIL action=create disk=$resolved aligned_free_space_insufficient usable=$(( free_end_int - free_start_int )) requested=$size"
          return 1
        fi
      fi
      end_mib=$(( free_start_int + size ))
      if [ "$end_mib" -gt "$free_end_int" ]; then
        echo "ASTRA-PARTITION: FAIL action=create disk=$resolved aligned_end_exceeds_free"
        return 1
      fi
      before_nums="$(storage_partition_numbers "$resolved" | tr '\n' ' ')"
      case "$role" in
        linux) fs_type="ext4" ;;
        swap) fs_type="linux-swap" ;;
        efi) fs_type="fat32" ;;
      esac
      if [ "$planned_table" = "gpt" ]; then
        if ! out="$(parted -s "$resolved" unit MiB mkpart "astra-$role" "$fs_type" "${free_start_int}MiB" "${end_mib}MiB" 2>&1)"; then
          printf '%s\n' "$out"
          echo "ASTRA-PARTITION: FAIL action=create disk=$resolved mkpart_failed"
          return 1
        fi
      else
        if ! out="$(parted -s "$resolved" unit MiB mkpart primary "$fs_type" "${free_start_int}MiB" "${end_mib}MiB" 2>&1)"; then
          printf '%s\n' "$out"
          echo "ASTRA-PARTITION: FAIL action=create disk=$resolved mkpart_failed"
          return 1
        fi
      fi
      storage_refresh_partition_table "$resolved" >/dev/null 2>&1 || true
      after_nums="$(storage_partition_numbers "$resolved" | tr '\n' ' ')"
      newnum=""
      for i in $after_nums; do
        case " $before_nums " in
          *" $i "*) ;;
          *) newnum="$i"; break ;;
        esac
      done
      if [ -z "$newnum" ]; then
        echo "ASTRA-PARTITION: FAIL action=create disk=$resolved new_partition_not_found"
        return 1
      fi
      if [ "$role" = "efi" ] && [ "$planned_table" = "gpt" ]; then
        parted -s "$resolved" set "$newnum" esp on >/dev/null 2>&1 || {
          echo "ASTRA-PARTITION: FAIL action=create disk=$resolved set_esp_failed"
          return 1
        }
      fi
      newpart="$(core_partition_path "$resolved" "$newnum")"
      if ! storage_wait_block "$newpart" present "$resolved"; then
        echo "ASTRA-PARTITION: FAIL action=create disk=$resolved partition=$newpart did_not_appear"
        return 1
      fi
      storage_refresh_partition_table "$resolved" >/dev/null 2>&1 || true
      actual_bytes="$(lsblk -bdn -o SIZE "$newpart" 2>/dev/null | tr -d '[:space:]')"
      if [ -z "$actual_bytes" ] || [ "$actual_bytes" -lt $(( (size - 2) * 1048576 )) ]; then
        echo "ASTRA-PARTITION: FAIL action=create disk=$resolved partition=$newpart size_verify_failed bytes=$actual_bytes"
        return 1
      fi
      echo "ASTRA-PARTITION: PASS action=create disk=$resolved partition=$newpart table=$planned_table role=$role size_mib=$size"
      return 0
      ;;
    delete)
      local part="" yes=0 resolved parent disk num before_parts before_after out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage partition delete: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$part" ]; then echo "astra-ctl storage partition delete: unexpected argument '$1'" >&2; return 2; fi; part="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v parted >/dev/null 2>&1 || { echo "FAIL parted is not installed" >&2; return 1; }
      if [ -z "$part" ]; then echo "astra-ctl storage partition delete: PARTITION required" >&2; return 2; fi
      resolved="$(storage_resolve_block "$part")" || return 1
      [ "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" = "part" ] || { echo "FAIL not a partition: $resolved"; return 1; }
      parent="$(lsblk -no PKNAME "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      [ -n "$parent" ] || { echo "FAIL cannot determine parent disk for $resolved"; return 1; }
      disk="/dev/$parent"
      [ -b "$disk" ] || { echo "FAIL parent disk not found: $disk"; return 1; }
      if storage_disk_is_system_disk "$disk"; then
        echo "FAIL $disk hosts the running root/boot filesystem; refusing partition table changes on the running system disk (use the live medium)"
        return 1
      fi
      if [ -n "$(storage_mountpoints_of "$resolved")" ]; then
        echo "FAIL partition $resolved is mounted; unmount it before deletion"
        return 1
      fi
      if swap_path_active "$resolved"; then
        echo "FAIL partition $resolved is an active swap device; disable swap before deletion"
        return 1
      fi
      if storage_disk_in_use "$disk"; then
        echo "FAIL $disk has mounted partitions or active swap; unmount all partitions first"
        return 1
      fi
      storage_partition_holders_check "$resolved" || return 1
      num="$(lsblk -no PARTN "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      case "$num" in ''|*[!0-9]*) echo "FAIL cannot determine partition number for $resolved"; return 1 ;; esac
      before_parts="$(lsblk -nrpo NAME "$disk" 2>/dev/null | wc -l | tr -d ' ')"
      echo "ASTRA-PARTITION: preview action=delete partition=$resolved disk=$disk number=$num size=$(lsblk -dn -o SIZE "$resolved" 2>/dev/null | tr -d '[:space:]') fstype=$(storage_blkid_type "$resolved") label=$(storage_blkid_label "$resolved")"
      if storage_disk_has_other_os "$disk"; then echo "  WARN other-OS filesystem/partition types detected on $disk"; fi
      storage_confirm "$yes" "Delete partition $resolved ($num on $disk)? Existing data on it will become inaccessible." || return 1
      if ! out="$(parted -s "$disk" rm "$num" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-PARTITION: FAIL action=delete partition=$resolved"
        return 1
      fi
      storage_refresh_partition_table "$disk" >/dev/null 2>&1 || true
      if ! storage_wait_block "$resolved" absent "$disk"; then
        echo "ASTRA-PARTITION: FAIL action=delete partition=$resolved still_present"
        return 1
      fi
      before_after="$(lsblk -nrpo NAME "$disk" 2>/dev/null | wc -l | tr -d ' ')"
      if [ "$before_after" -ne $(( before_parts - 1 )) ]; then
        echo "ASTRA-PARTITION: FAIL action=delete partition=$resolved disk=$disk count_verify_failed before=$before_parts after=$before_after"
        return 1
      fi
      echo "ASTRA-PARTITION: PASS action=delete partition=$resolved disk=$disk"
      return 0
      ;;
    free)
      local disk="" resolved out count=0
      if [ "$#" -ne 1 ]; then echo "astra-ctl storage partition free: DISK required" >&2; return 2; fi
      command -v parted >/dev/null 2>&1 || { echo "FAIL parted is not installed"; return 1; }
      resolved="$(storage_resolve_block "$1")" || return 1
      storage_is_whole_disk_type "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" || { echo "FAIL not a whole disk: $resolved"; return 1; }
      echo "Free-space inspection (MiB, 1 MiB alignment): $resolved"
      out="$(parted -m -s "$resolved" unit MiB print free 2>/dev/null | awk -F: '
        function num(s) { gsub(/[^0-9.]/, "", s); return s + 0 }
        /^BYT;/ { next }
        NF >= 5 {
          flag = $5
          gsub(/;/, "", flag)
          if (flag == "free") {
            s = num($2); e = num($3); sz = num($4)
            if (sz < 1) next
            a_s = int(s); if (s > a_s) a_s++
            if (a_s < 1) a_s = 1
            a_e = int(e)
            a_sz = a_e - a_s
            if (a_sz < 0) a_sz = 0
            printf "FREE start=%.2fMiB end=%.2fMiB size=%.2fMiB aligned_start=%dMiB aligned_end=%dMiB aligned_size=%dMiB aligned=%s\n", s, e, sz, a_s, a_e, a_sz, (a_sz >= 1 ? "yes" : "no")
          }
        }')"
      if [ -n "$out" ]; then
        printf '%s\n' "$out"
        count="$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
      else
        echo "FREE (none)"
      fi
      echo "ASTRA-PARTITION-FREE: PASS disk=$resolved regions=$count"
      return 0
      ;;
    verify)
      local disk="" resolved
      if [ "$#" -ne 1 ]; then echo "astra-ctl storage partition verify: DISK required" >&2; return 2; fi
      command -v parted >/dev/null 2>&1 || { echo "FAIL parted is not installed"; return 1; }
      resolved="$(storage_resolve_block "$1")" || return 1
      storage_is_whole_disk_type "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" || { echo "FAIL not a whole disk: $resolved"; return 1; }
      storage_partition_verify_disk "$resolved"
      return $?
      ;;
    set-flag)
      local part="" flag="" state="" yes=0 resolved parent disk num table line old_flags out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --flag) [ "$#" -ge 2 ] || { echo "astra-ctl storage partition set-flag: --flag requires a value" >&2; return 2; }; flag="$2"; shift ;;
          --state) [ "$#" -ge 2 ] || { echo "astra-ctl storage partition set-flag: --state requires on|off" >&2; return 2; }; state="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage partition set-flag: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$part" ]; then echo "astra-ctl storage partition set-flag: unexpected argument '$1'" >&2; return 2; fi; part="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v parted >/dev/null 2>&1 || { echo "FAIL parted is not installed" >&2; return 1; }
      if [ -z "$part" ] || [ -z "$flag" ] || [ -z "$state" ]; then
        echo "astra-ctl storage partition set-flag: PARTITION --flag NAME --state on|off --yes required" >&2
        return 2
      fi
      case "$state" in on|off) ;; *) echo "FAIL --state must be on or off" >&2; return 2 ;; esac
      resolved="$(storage_resolve_block "$part")" || return 1
      [ "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" = "part" ] || { echo "FAIL not a partition: $resolved"; return 1; }
      parent="$(lsblk -no PKNAME "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      [ -n "$parent" ] || { echo "FAIL cannot determine parent disk for $resolved"; return 1; }
      disk="/dev/$parent"
      table="$(lsblk -dn -o PTTYPE "$disk" 2>/dev/null | tr -d '[:space:]')"
      case "$table:$flag" in
        gpt:esp|gpt:boot|gpt:raid|gpt:lvm|msdos:boot) ;;
        *) echo "FAIL unsupported flag '$flag' for a ${table:-unknown} partition table (gpt: esp, boot, raid, lvm; msdos: boot)" >&2; return 2 ;;
      esac
      if storage_disk_is_system_disk "$disk"; then
        echo "FAIL $disk hosts the running root/boot filesystem; refusing partition table changes on the running system disk (use the live medium)"
        return 1
      fi
      if storage_disk_in_use "$disk"; then
        echo "FAIL $disk has mounted partitions or active swap; unmount all partitions first"
        return 1
      fi
      storage_partition_holders_check "$resolved" || return 1
      num="$(lsblk -no PARTN "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      case "$num" in ''|*[!0-9]*) echo "FAIL cannot determine partition number for $resolved"; return 1 ;; esac
      line="$(storage_partition_info_line "$disk" "$num")"
      [ -n "$line" ] || { echo "FAIL partition $num not found in the on-disk table of $disk"; return 1; }
      old_flags="$(printf '%s\n' "$line" | awk -F: '{print $7}' | sed 's/;//g')"
      echo "ASTRA-PARTITION: preview action=set-flag partition=$resolved disk=$disk number=$num table=$table flag=$flag state=$state current_flags=${old_flags:-none}"
      storage_confirm "$yes" "Set flag '$flag' $state on partition $resolved ($disk $num)?" || return 1
      if ! out="$(parted -s "$disk" set "$num" "$flag" "$state" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-PARTITION: FAIL action=set-flag partition=$resolved flag=$flag state=$state"
        return 1
      fi
      storage_refresh_partition_table "$disk" >/dev/null 2>&1 || true
      line="$(storage_partition_info_line "$disk" "$num")"
      old_flags="$(printf '%s\n' "$line" | awk -F: '{print $7}' | sed 's/;//g')"
      if [ "$state" = "on" ]; then
        if ! printf '%s\n' "$old_flags" | grep -qE "(^|[,[:space:]])${flag}([,[:space:]]|$)"; then
          echo "ASTRA-PARTITION: FAIL action=set-flag partition=$resolved flag=$flag state=$state verify_failed flags=${old_flags:-none}"
          return 1
        fi
      else
        if printf '%s\n' "$old_flags" | grep -qE "(^|[,[:space:]])${flag}([,[:space:]]|$)"; then
          echo "ASTRA-PARTITION: FAIL action=set-flag partition=$resolved flag=$flag state=$state verify_failed flags=${old_flags:-none}"
          return 1
        fi
      fi
      echo "ASTRA-PARTITION: PASS action=set-flag partition=$resolved disk=$disk flag=$flag state=$state"
      return 0
      ;;
    set-type)
      local part="" code="" yes=0 resolved parent disk num table actual expected out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --code) [ "$#" -ge 2 ] || { echo "astra-ctl storage partition set-type: --code requires a value" >&2; return 2; }; code="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage partition set-type: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$part" ]; then echo "astra-ctl storage partition set-type: unexpected argument '$1'" >&2; return 2; fi; part="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      core_available || { echo "astra-ctl storage partition set-type: core helper library is missing" >&2; return 1; }
      command -v sfdisk >/dev/null 2>&1 || { echo "FAIL sfdisk is not installed (util-linux)" >&2; return 1; }
      if [ -z "$part" ] || [ -z "$code" ]; then
        echo "astra-ctl storage partition set-type: PARTITION --code TYPE --yes required" >&2
        return 2
      fi
      resolved="$(storage_resolve_block "$part")" || return 1
      [ "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" = "part" ] || { echo "FAIL not a partition: $resolved"; return 1; }
      parent="$(lsblk -no PKNAME "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      [ -n "$parent" ] || { echo "FAIL cannot determine parent disk for $resolved"; return 1; }
      disk="/dev/$parent"
      table="$(lsblk -dn -o PTTYPE "$disk" 2>/dev/null | tr -d '[:space:]')"
      core_partition_type_valid "$table" "$code" || {
        echo "FAIL invalid partition type identifier '$code' for table '${table:-unknown}' (GPT: GUID; msdos: two hex digits)" >&2
        return 2
      }
      if storage_disk_is_system_disk "$disk"; then
        echo "FAIL $disk hosts the running root/boot filesystem; refusing partition table changes on the running system disk (use the live medium)"
        return 1
      fi
      if storage_disk_in_use "$disk"; then
        echo "FAIL $disk has mounted partitions or active swap; unmount all partitions first"
        return 1
      fi
      storage_partition_holders_check "$resolved" || return 1
      num="$(lsblk -no PARTN "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      case "$num" in ''|*[!0-9]*) echo "FAIL cannot determine partition number for $resolved"; return 1 ;; esac
      echo "ASTRA-PARTITION: preview action=set-type partition=$resolved disk=$disk number=$num table=$table current_type=$(lsblk -no PARTTYPE "$resolved" 2>/dev/null | tr -d '[:space:]') new_type=$code"
      storage_confirm "$yes" "Change the partition type identifier of $resolved ($disk $num) to $code? Filesystem data is not rewritten, but bootloader and OS detection may change." || return 1
      if ! out="$(sfdisk --part-type "$disk" "$num" "$code" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-PARTITION: FAIL action=set-type partition=$resolved type=$code"
        return 1
      fi
      storage_refresh_partition_table "$disk" >/dev/null 2>&1 || true
      actual="$(lsblk -no PARTTYPE "$resolved" 2>/dev/null | tr -d '[:space:]' | tr 'A-F' 'a-f')"
      actual="${actual#0x}"
      expected="$(printf '%s' "$code" | tr 'A-F' 'a-f')"
      expected="${expected#0x}"
      if [ "$actual" != "$expected" ]; then
        echo "ASTRA-PARTITION: FAIL action=set-type partition=$resolved type=$code verify_failed observed=${actual:-none}"
        return 1
      fi
      echo "ASTRA-PARTITION: PASS action=set-type partition=$resolved disk=$disk table=$table type=$code"
      return 0
      ;;
    resize)
      local part="" size="" yes=0 resolved parent disk num table line start end old_size_mib disk_end_mib next_start new_end
      local fstype new_bytes margin_bytes min_bytes bs new_fs_bytes fs_blocks before out actual_bytes
      local fs_resized=0 shrink=0 part_resized=0 end_arg
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --size) [ "$#" -ge 2 ] || { echo "astra-ctl storage partition resize: --size requires MiB" >&2; return 2; }; size="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage partition resize: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$part" ]; then echo "astra-ctl storage partition resize: unexpected argument '$1'" >&2; return 2; fi; part="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v parted >/dev/null 2>&1 || { echo "FAIL parted is not installed" >&2; return 1; }
      if [ -z "$part" ] || [ -z "$size" ]; then
        echo "astra-ctl storage partition resize: PARTITION --size MIB --yes required" >&2
        return 2
      fi
      case "$size" in ''|*[!0-9]*) echo "FAIL size must be a positive integer number of MiB" >&2; return 2 ;; esac
      if [ "$size" -lt 1 ]; then echo "FAIL size must be at least 1 MiB" >&2; return 2; fi
      resolved="$(storage_resolve_block "$part")" || return 1
      [ "$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')" = "part" ] || { echo "FAIL not a partition: $resolved"; return 1; }
      parent="$(lsblk -no PKNAME "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      [ -n "$parent" ] || { echo "FAIL cannot determine parent disk for $resolved"; return 1; }
      disk="/dev/$parent"
      [ -b "$disk" ] || { echo "FAIL parent disk not found: $disk"; return 1; }
      if storage_disk_is_system_disk "$disk"; then
        echo "FAIL $disk hosts the running root/boot filesystem; refusing partition table changes on the running system disk (use the live medium)"
        return 1
      fi
      if [ -n "$(storage_mountpoints_of "$resolved")" ]; then
        echo "FAIL partition $resolved is mounted; unmount it before resizing"
        return 1
      fi
      if swap_path_active "$resolved"; then
        echo "FAIL partition $resolved is an active swap device; disable swap before resizing"
        return 1
      fi
      storage_partition_holders_check "$resolved" || return 1
      storage_partition_container_check "$resolved" || return 1
      fstype="$(storage_fstype_of "$resolved")"
      case "$fstype" in
        ''|ext2|ext3|ext4) ;;
        *) echo "FAIL automatic partition resize supports ext2/3/4 and empty partitions only (found '${fstype:-none}' on $resolved); use the native filesystem tools"; return 1 ;;
      esac
      if [ -n "$fstype" ]; then
        command -v resize2fs >/dev/null 2>&1 || { echo "FAIL resize2fs is not installed (e2fsprogs)" >&2; return 1; }
      fi
      num="$(lsblk -no PARTN "$resolved" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
      case "$num" in ''|*[!0-9]*) echo "FAIL cannot determine partition number for $resolved"; return 1 ;; esac
      table="$(lsblk -dn -o PTTYPE "$disk" 2>/dev/null | tr -d '[:space:]')"
      [ -n "$table" ] || { echo "FAIL cannot determine partition table type of $disk"; return 1; }
      line="$(storage_partition_info_line "$disk" "$num")"
      [ -n "$line" ] || { echo "FAIL partition $num not found in the on-disk table of $disk"; return 1; }
      start="$(printf '%s\n' "$line" | awk -F: '{print $2}' | sed 's/[^0-9.]//g')"
      end="$(printf '%s\n' "$line" | awk -F: '{print $3}' | sed 's/[^0-9.]//g')"
      old_size_mib="$(awk -v s="$start" -v e="$end" 'BEGIN { printf "%.2f", e - s }')"
      if awk -v a="$old_size_mib" -v b="$size" 'BEGIN { exit !((a - b) < 0.01 && (a - b) > -0.01) }'; then
        echo "FAIL partition $resolved is already ${size} MiB"
        return 1
      fi
      if awk -v n="$size" -v o="$old_size_mib" 'BEGIN { exit !((n + 0) < (o + 0)) }'; then shrink=1; fi
      disk_end_mib="$(parted -m -s "$disk" unit MiB print 2>/dev/null | awk -F: '/^\/dev\// { x = $2; gsub(/[^0-9.]/, "", x); print x; exit }')"
      next_start="$(parted -m -s "$disk" unit MiB print 2>/dev/null | awk -F: -v n="$num" -v s="$start" '
        function num(x) { gsub(/[^0-9.]/, "", x); return x + 0 }
        $1 ~ /^[0-9]+$/ && $1 != n {
          x = num($2)
          if (x > s + 0.001 && (nxt == "" || x < nxt)) nxt = x
        }
        END { if (nxt != "") printf "%.2f\n", nxt }')"
      new_end="$(awk -v s="$start" -v n="$size" 'BEGIN { printf "%.2f", s + n }')"
      if [ -n "$next_start" ] && ! awk -v e="$new_end" -v n="$next_start" 'BEGIN { exit !((e + 0) <= (n + 0.001)) }'; then
        echo "FAIL requested ${size} MiB would end at ${new_end}MiB, overlapping the next partition at ${next_start}MiB"
        return 1
      fi
      if [ -n "$disk_end_mib" ] && ! awk -v e="$new_end" -v d="$disk_end_mib" 'BEGIN { exit !((e + 0) <= (d + 0.01)) }'; then
        echo "FAIL requested ${size} MiB would end at ${new_end}MiB, beyond the end of $disk (${disk_end_mib}MiB)"
        return 1
      fi
      new_bytes=$(( size * 1048576 ))
      margin_bytes=$(( 16 * 1048576 ))
      if [ "$fstype" = "ext2" ] || [ "$fstype" = "ext3" ] || [ "$fstype" = "ext4" ]; then
        if ! storage_ext_clean_check "$resolved"; then
          echo "FAIL filesystem on $resolved ($fstype) is not clean; run 'astra-ctl storage fsck $resolved --repair --yes' offline first"
          return 1
        fi
        if [ "$shrink" -eq 1 ]; then
          min_bytes="$(storage_ext_min_bytes "$resolved")" || { echo "FAIL cannot determine minimum filesystem size on $resolved"; return 1; }
          if [ "$new_bytes" -lt $(( min_bytes + margin_bytes )) ]; then
            min_mib="$(awk -v b="$min_bytes" -v m="$margin_bytes" 'BEGIN { printf "%.0f", (b + m) / 1048576 }')"
            echo "FAIL requested ${size} MiB is too small: filesystem minimum plus 16 MiB safety margin is ${min_mib} MiB"
            return 1
          fi
        fi
      fi
      echo "ASTRA-PARTITION: preview action=resize partition=$resolved disk=$disk number=$num table=$table fstype=${fstype:-none} current_size_mib=$old_size_mib new_size_mib=$size current_end_mib=$end new_end_mib=$new_end shrink=$shrink"
      if [ -n "$fstype" ]; then
        if [ "$shrink" -eq 1 ]; then
          echo "  filesystem: $fstype will be checked and shrunk with resize2fs before the partition boundary"
        else
          echo "  filesystem: $fstype will be grown with resize2fs after the partition boundary"
        fi
      else
        echo "  filesystem: none detected; only the partition boundary will change"
      fi
      storage_confirm "$yes" "Resize partition $resolved from ${old_size_mib} MiB to ${size} MiB? $([ "$shrink" -eq 1 ] && echo 'Shrinking changes the partition boundary and shrinks the filesystem first.' || echo 'Growing moves the partition end into free space.')" || return 1
      before="$(storage_identity "$resolved")" || { echo "FAIL cannot read device identity" >&2; return 1; }
      if [ "$(storage_identity "$resolved" 2>/dev/null || true)" != "$before" ]; then echo "FAIL device identity changed before resize; aborting"; return 1; fi
      if [ "$shrink" -eq 1 ] && [ -n "$fstype" ]; then
        bs="$(dumpe2fs -h "$resolved" 2>/dev/null | awk -F: '$1 == "Block size" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
        [ -n "$bs" ] || { echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=fs_validate reason=block_size_unknown"; return 1; }
        new_fs_bytes=$(( (new_bytes / bs) * bs ))
        fs_blocks=$(( new_fs_bytes / bs ))
        if ! out="$(resize2fs "$resolved" "$fs_blocks" 2>&1)"; then
          printf '%s\n' "$out"
          echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=fs_resize filesystem_unchanged=1"
          return 1
        fi
        fs_resized=1
      fi
      if [ -n "$disk_end_mib" ] && awk -v e="$new_end" -v d="$disk_end_mib" 'BEGIN { exit !((d - e) <= 0.01) }'; then
        end_arg="100%"
      else
        end_arg="${new_end}MiB"
      fi
      # parted's scripted mode (-s) does not answer the shrink confirmation,
      # so feed "Yes" through the hidden tty-input emulation instead.
      if ! out="$(printf 'Yes\n' | parted ---pretend-input-tty "$disk" unit MiB resizepart "$num" "$end_arg" 2>&1)"; then
        printf '%s\n' "$out"
        if [ "$fs_resized" -eq 1 ]; then
          echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=partition_resize fs_resized=1 partition_unchanged=1 recovery=filesystem is already ${size} MiB but the partition boundary was not changed; inspect with parted and rerun the partition resize"
        else
          echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=partition_resize fs_resized=0 partition_unchanged=1"
        fi
        return 1
      fi
      part_resized=1
      storage_refresh_partition_table "$disk" >/dev/null 2>&1 || true
      storage_wait_partition_size "$resolved" "$new_bytes" || true
      actual_bytes="$(lsblk -bdn -o SIZE "$resolved" 2>/dev/null | tr -d '[:space:]')"
      if [ -z "$actual_bytes" ] || ! awk -v a="$actual_bytes" -v e="$new_bytes" 'BEGIN { d = a - e; if (d < 0) d = -d; exit !(d <= 2 * 1048576) }'; then
        echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=partition_verify actual_bytes=${actual_bytes:-unknown} expected_bytes=$new_bytes fs_resized=$fs_resized"
        return 1
      fi
      if [ -n "$fstype" ]; then
        if [ "$shrink" -eq 0 ]; then
          if ! out="$(resize2fs "$resolved" 2>&1)"; then
            printf '%s\n' "$out"
            echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=fs_resize partition_resized=1 recovery=partition was enlarged but resize2fs failed; mount/check and run resize2fs $resolved manually"
            return 1
          fi
          fs_resized=1
        fi
        if ! storage_ext_clean_check "$resolved"; then
          echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=fs_verify fs_resized=$fs_resized"
          return 1
        fi
        fs_bytes="$(storage_ext_fs_bytes "$resolved" || echo 0)"
        if [ "$fs_bytes" -lt $(( (size - 1) * 1048576 )) ]; then
          echo "ASTRA-PARTITION: FAIL action=resize partition=$resolved stage=fs_verify fs_bytes=$fs_bytes new_size_mib=$size"
          return 1
        fi
      fi
      echo "ASTRA-PARTITION: PASS action=resize partition=$resolved disk=$disk size_mib=$size previous_size_mib=$old_size_mib fstype=${fstype:-none} fs_resized=$fs_resized partition_resized=$part_resized"
      return 0
      ;;
    -h|--help|help)
      echo "Usage: astra-ctl storage partition <list|free|verify|create|delete|resize|set-flag|set-type> ..."
      return 0
      ;;
    *)
      echo "astra-ctl storage partition: unknown subcommand '$sub'" >&2
      return 2
      ;;
  esac
}

# ---------------------------------------------------------------- LVM

storage_lvm_tools() {
  command -v pvs >/dev/null 2>&1 && command -v vgs >/dev/null 2>&1 \
    && command -v lvs >/dev/null 2>&1 && command -v vgchange >/dev/null 2>&1 \
    && command -v lvchange >/dev/null 2>&1
}

storage_lvm_status() {
  local errors=0 out rc
  if ! command -v pvs >/dev/null 2>&1 || ! command -v vgs >/dev/null 2>&1 || ! command -v lvs >/dev/null 2>&1; then
    echo "LVM tools: unavailable (lvm2 package is not installed)"
    echo "LVM-STATUS: FAIL tools=unavailable"
    return 1
  fi
  echo "LVM tools: available"
  echo "Physical volumes:"
  out="$(pvs --config "$STORAGE_LVM_CONFIG" --noheadings -o pv_name,vg_name,pv_attr,pv_size 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -qiE "couldn't find|missing|not found"; then
    printf '%s\n' "$out" | sed 's/^/  /'
    errors=1
  elif [ -n "$out" ]; then
    printf '%s\n' "$out" | sed 's/^/  /'
  else
    echo "  (none)"
  fi
  echo "Volume groups:"
  out="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,vg_attr,vg_size 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -qiE "couldn't find|missing|not found"; then
    printf '%s\n' "$out" | sed 's/^/  /'
    errors=1
  elif [ -n "$out" ]; then
    printf '%s\n' "$out" | sed 's/^/  /'
  else
    echo "  (none)"
  fi
  echo "Logical volumes:"
  out="$(lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o lv_name,vg_name,lv_attr,lv_size 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -qiE "couldn't find|missing|not found"; then
    printf '%s\n' "$out" | sed 's/^/  /'
    errors=1
  elif [ -n "$out" ]; then
    printf '%s\n' "$out" | sed 's/^/  /'
  else
    echo "  (none)"
  fi
  if [ "$errors" -eq 0 ]; then
    echo "LVM-STATUS: PASS"
    return 0
  fi
  echo "LVM-STATUS: FAIL missing_or_incomplete_devices=detected"
  return 1
}

storage_lvm_target_exists() {
  local target="$1" vg lv
  if [[ "$target" == */* ]]; then
    vg="${target%%/*}"
    lv="${target#*/}"
    lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,lv_name 2>/dev/null | awk -v vg="$vg" -v lv="$lv" '$1 == vg && $2 == lv { found = 1 } END { exit !found }'
  else
    vgs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name 2>/dev/null | awk -v vg="$target" '$1 == vg { found = 1 } END { exit !found }'
  fi
}

storage_lvm_lvs_for_target() {
  local target="$1" vg lv
  if [[ "$target" == */* ]]; then
    vg="${target%%/*}"
    lv="${target#*/}"
    printf '%s %s\n' "$vg" "$lv"
    return 0
  fi
  lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o lv_name "$target" 2>/dev/null | awk -v vg="$target" 'NF { print vg, $1 }'
}

storage_lvm_verify_mappers() {
  local target="$1" want="$2" vg lv mapper_vg mapper_lv failed=0
  while read -r vg lv; do
    [ -n "$vg" ] && [ -n "$lv" ] || continue
    mapper_vg="${vg//-/--}"
    mapper_lv="${lv//-/--}"
    if ! storage_wait_block "/dev/mapper/${mapper_vg}-${mapper_lv}" "$want"; then
      echo "mapper /dev/mapper/${mapper_vg}-${mapper_lv} ($want) not observed" >&2
      failed=1
    fi
  done < <(storage_lvm_lvs_for_target "$target")
  return "$failed"
}

storage_lvm_active_state() {
  local target="$1" attr state count=0 inactive=0 vg
  if [[ "$target" == */* ]]; then
    attr="$(lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o lv_attr "$target" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
    if [ -z "$attr" ]; then
      echo missing
      return 0
    fi
    state="${attr:4:1}"
    if [ "$state" = "a" ]; then echo active; else echo inactive; fi
    return 0
  fi
  while read -r vg attr; do
    [ "$vg" = "$target" ] || continue
    [ "${#attr}" -ge 5 ] || continue
    count=$((count + 1))
    [ "${attr:4:1}" = "a" ] || inactive=$((inactive + 1))
  done < <(lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,lv_attr 2>/dev/null | awk 'NF >= 2 { print $1, $2 }')
  if [ "$count" -eq 0 ]; then
    echo no-lvs
  elif [ "$inactive" -eq 0 ]; then
    echo active
  elif [ "$inactive" -eq "$count" ]; then
    echo inactive
  else
    echo mixed
  fi
}

storage_lvm_tools_full() {
  storage_lvm_tools || return 1
  local tool
  for tool in pvcreate pvremove vgcreate vgremove vgextend lvcreate lvremove lvextend lvreduce vgcfgbackup vgcfgrestore; do
    command -v "$tool" >/dev/null 2>&1 || return 1
  done
  return 0
}

storage_lvm_resolve_lv() {
  local target="$1" vg lv
  [[ "$target" == */* ]] || return 1
  vg="${target%%/*}"
  lv="${target#*/}"
  [ "$lv" != "${lv#*/}" ] && return 1
  core_lvm_name_valid "$vg" || return 1
  core_lvm_name_valid "$lv" || return 1
  storage_lvm_target_exists "$target" || return 1
  printf '%s %s\n' "$vg" "$lv"
}

storage_lvm_pv_belongs_to() {
  local dev="$1" vgout
  vgout="$(pvs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name "$dev" 2>/dev/null | tr -d '[:space:]')"
  printf '%s\n' "$vgout"
}

storage_lvm_pv_is_pv() {
  local dev="$1" canon wanted
  canon="$(readlink -f -- "$dev" 2>/dev/null || printf '%s' "$dev")"
  while IFS= read -r wanted; do
    [ -n "$wanted" ] || continue
    [ "$(readlink -f -- "$wanted" 2>/dev/null || printf '%s' "$wanted")" = "$canon" ] && return 0
  done < <(pvs --config "$STORAGE_LVM_CONFIG" --noheadings -o pv_name 2>/dev/null | awk 'NF { print $1 }')
  return 1
}

storage_lvm_extent_bytes() {
  local vg="$1" val
  val="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings --units b --nosuffix -o vg_extent_size "$vg" 2>/dev/null | tr -d '[:space:]')"
  [ -n "$val" ] || return 1
  awk -v v="$val" 'BEGIN { printf "%.0f\n", v }'
}

storage_lvm_vg_free_bytes() {
  local vg="$1" val
  val="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings --units b --nosuffix -o vg_free "$vg" 2>/dev/null | tr -d '[:space:]')"
  [ -n "$val" ] || return 1
  awk -v v="$val" 'BEGIN { printf "%.0f\n", v }'
}

storage_lvm_vg_missing_count() {
  local vg="$1" val
  val="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_missing_pv_count "$vg" 2>/dev/null | tr -d '[:space:]')"
  [ -n "$val" ] || { echo "1"; return 0; }
  printf '%s\n' "$val"
}

storage_lvm_backup_one() {
  local vg="$1" dir="$STORAGE_LVM_BACKUP_DIR" ts file tmp
  install -d -m 0700 "$dir" 2>/dev/null || { echo "FAIL cannot create LVM metadata backup directory $dir"; return 1; }
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  tmp="$(mktemp "$dir/.backup-${vg}.XXXXXX")" || return 1
  chmod 0600 "$tmp"
  if ! vgcfgbackup --config "$STORAGE_LVM_CONFIG" -y -f "$tmp" "$vg" >/dev/null 2>&1; then
    rm -f "$tmp"
    echo "FAIL vgcfgbackup failed for VG $vg" >&2
    return 1
  fi
  if [ ! -s "$tmp" ]; then
    rm -f "$tmp"
    echo "FAIL vgcfgbackup produced an empty metadata file for VG $vg" >&2
    return 1
  fi
  file="$dir/${vg}-${ts}.vg"
  if [ -e "$file" ]; then
    file="$dir/${vg}-${ts}-$$.vg"
  fi
  chmod 0600 "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  ln -sfn "$file" "$dir/latest-${vg}"
  printf '%s\n' "$file"
}

storage_lvm_diagnose() {
  local out rc=0 missing=0 count=0 lvs_inactive=0
  echo "LVM diagnostics (read-only)"
  if ! storage_lvm_tools; then
    echo "FAIL LVM tools are not installed (lvm2 package required)"
    echo "LVM-DIAGNOSE: FAIL tools=unavailable"
    return 1
  fi
  echo "Physical volume scan:"
  out="$(pvs --config "$STORAGE_LVM_CONFIG" --noheadings -o pv_name,vg_name,pv_attr,pv_size 2>&1)"; rc=$?
  if [ -n "$out" ]; then printf '%s\n' "$out" | sed 's/^/  /'; fi
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -qiE "couldn't find|missing|not found|unknown device|\[unknown\]"; then
    missing=1
  fi
  echo "Volume group completeness:"
  out="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,vg_attr,pv_count,vg_missing_pv_count,vg_size 2>&1)"; rc=$?
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | sed 's/^/  /'
    while read -r name attr pvcount missingcount rest; do
      [ -n "$name" ] || continue
      case "$attr" in *[0-9]*) ;; esac
      if [ -n "$missingcount" ] && [ "$missingcount" != "0" ] && [ "$missingcount" != "-" ]; then
        missing=1
      fi
      count=$((count + 1))
    done <<< "$out"
  fi
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -qiE "couldn't find|missing|not found"; then missing=1; fi
  echo "Logical volume states:"
  out="$(lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,lv_name,lv_attr,lv_size 2>&1)"; rc=$?
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | sed 's/^/  /'
    while read -r vg lv attr rest; do
      [ -n "$vg" ] || continue
      if [ "${#attr}" -ge 5 ] && [ "${attr:4:1}" != "a" ]; then lvs_inactive=$((lvs_inactive + 1)); fi
    done <<< "$out"
  fi
  if [ "$rc" -ne 0 ] || printf '%s' "$out" | grep -qiE "couldn't find|missing|not found"; then missing=1; fi
  if [ -d /etc/lvm/archive ] && [ -n "$(find /etc/lvm/archive -maxdepth 1 -type f 2>/dev/null | head -n 1)" ]; then
    echo "LVM archive metadata is present in /etc/lvm/archive"
  fi
  if [ -d "$STORAGE_LVM_BACKUP_DIR" ] && [ -n "$(find "$STORAGE_LVM_BACKUP_DIR" -maxdepth 1 -type f -name '*.vg' 2>/dev/null | head -n 1)" ]; then
    echo "Astra LVM metadata backups are present in $STORAGE_LVM_BACKUP_DIR"
  fi
  echo "Recovery guidance:"
  echo "  - If a physical volume or disk is missing, reconnect it (or boot the live medium with all disks attached), then rerun 'astra-ctl storage lvm diagnose'."
  echo "  - Inspect VG metadata with pvs/vgs/lvs and the archives in /etc/lvm/archive; do not run pvremove or vgreduce on a missing PV unless the data is known to be lost."
  echo "  - If metadata is damaged, deactivate the VG, then restore a verified backup with 'astra-ctl storage lvm restore-metadata VG --file FILE --yes'."
  echo "  - Emergency partial activation: vgchange -ay --activationmode partial VG (read-only/diagnostic use; do not modify incomplete LVs)."
  if [ "$missing" -ne 0 ]; then
    echo "LVM-DIAGNOSE: FAIL missing_pv=detected vgs=$count inactive_lvs=$lvs_inactive"
    return 1
  fi
  echo "LVM-DIAGNOSE: PASS missing_pv=0 vgs=$count inactive_lvs=$lvs_inactive"
  return 0
}

storage_cmd_lvm() {
  local sub="${1:-status}" target="" resolved_state out rc
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    status)
      storage_lvm_status
      return $?
      ;;
    activate|deactivate)
      storage_require_root || return 1
      if ! storage_lvm_tools; then
        echo "FAIL LVM tools are not installed (install the lvm2 package)"
        return 1
      fi
      if [ "$#" -ne 1 ]; then
        echo "astra-ctl storage lvm $sub: TARGET (VG or VG/LV) required" >&2
        return 2
      fi
      target="$1"
      [[ "$target" =~ ^[A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)?$ ]] || {
        echo "FAIL invalid LVM target name '$target' (expected VG or VG/LV)" >&2
        return 2
      }
      if ! storage_lvm_target_exists "$target"; then
        echo "FAIL LVM target not found: $target"
        return 1
      fi
      storage_ensure_dm dm_mod || true
      if [ "$sub" = "activate" ]; then
        resolved_state="$(storage_lvm_active_state "$target")"
        if [ "$resolved_state" = "active" ] || [ "$resolved_state" = "no-lvs" ]; then
          if ! storage_lvm_verify_mappers "$target" present; then
            echo "ASTRA-LVM: FAIL action=activate target=$target state=$resolved_state mapper_verify_failed"
            return 1
          fi
          echo "ASTRA-LVM: PASS action=activate target=$target already-active"
          return 0
        fi
        if [[ "$target" == */* ]]; then
          out="$(lvchange --config "$STORAGE_LVM_CONFIG" -ay "$target" 2>&1)"; rc=$?
        else
          out="$(vgchange --config "$STORAGE_LVM_CONFIG" -ay "$target" 2>&1)"; rc=$?
        fi
        if [ "$rc" -ne 0 ]; then
          printf '%s\n' "$out"
          echo "ASTRA-LVM: FAIL action=activate target=$target"
          return 1
        fi
        resolved_state="$(storage_lvm_active_state "$target")"
        if [ "$resolved_state" != "active" ] && [ "$resolved_state" != "no-lvs" ]; then
          echo "ASTRA-LVM: FAIL action=activate target=$target state=$resolved_state verify_failed"
          return 1
        fi
        if ! storage_lvm_verify_mappers "$target" present; then
          echo "ASTRA-LVM: FAIL action=activate target=$target state=$resolved_state mapper_verify_failed"
          return 1
        fi
        echo "ASTRA-LVM: PASS action=activate target=$target state=$resolved_state"
        return 0
      fi
      resolved_state="$(storage_lvm_active_state "$target")"
      if [ "$resolved_state" = "inactive" ] || [ "$resolved_state" = "no-lvs" ]; then
        if ! storage_lvm_verify_mappers "$target" absent; then
          echo "ASTRA-LVM: FAIL action=deactivate target=$target state=$resolved_state mapper_verify_failed"
          return 1
        fi
        echo "ASTRA-LVM: PASS action=deactivate target=$target already-inactive"
        return 0
      fi
      if [[ "$target" == */* ]]; then
        out="$(lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" 2>&1)"; rc=$?
      else
        out="$(vgchange --config "$STORAGE_LVM_CONFIG" -an "$target" 2>&1)"; rc=$?
      fi
      if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=deactivate target=$target"
        return 1
      fi
      resolved_state="$(storage_lvm_active_state "$target")"
      if [ "$resolved_state" != "inactive" ] && [ "$resolved_state" != "no-lvs" ]; then
        echo "ASTRA-LVM: FAIL action=deactivate target=$target state=$resolved_state verify_failed"
        return 1
      fi
      if ! storage_lvm_verify_mappers "$target" absent; then
        echo "ASTRA-LVM: FAIL action=deactivate target=$target state=$resolved_state mapper_verify_failed"
        return 1
      fi
      echo "ASTRA-LVM: PASS action=deactivate target=$target state=$resolved_state"
      return 0
      ;;
    inspect)
      local target="${1:-}" out
      if ! storage_lvm_tools; then
        echo "FAIL LVM tools are not installed (lvm2 package required)"
        return 1
      fi
      if [ -n "$target" ]; then
        core_available || { echo "astra-ctl storage lvm inspect: core helper library is missing" >&2; return 1; }
        if [[ "$target" == */* ]]; then
          storage_lvm_resolve_lv "$target" >/dev/null || { echo "FAIL LVM logical volume not found: $target"; return 1; }
        else
          core_lvm_name_valid "$target" || { echo "FAIL invalid LVM name '$target'" >&2; return 2; }
          storage_lvm_target_exists "$target" || { echo "FAIL LVM volume group not found: $target"; return 1; }
        fi
      fi
      echo "LVM inspection${target:+ target=$target}"
      echo "Physical volumes (name vg attr size free):"
      out="$(pvs --config "$STORAGE_LVM_CONFIG" --noheadings -o pv_name,vg_name,pv_attr,pv_size,pv_free 2>&1)" || { printf '%s\n' "$out" | sed 's/^/  /'; echo "ASTRA-LVM-INSPECT: FAIL pvs_failed"; return 1; }
      if [ -n "$out" ]; then printf '%s\n' "$out" | sed 's/^/  /'; else echo "  (none)"; fi
      echo "Volume groups (name attr pvs missing size free extent seqno):"
      out="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,vg_attr,pv_count,vg_missing_pv_count,vg_size,vg_free,vg_extent_size,vg_seqno 2>&1)" || { printf '%s\n' "$out" | sed 's/^/  /'; echo "ASTRA-LVM-INSPECT: FAIL vgs_failed"; return 1; }
      if [ -n "$out" ]; then printf '%s\n' "$out" | sed 's/^/  /'; else echo "  (none)"; fi
      echo "Logical volumes (vg name attr size path):"
      out="$(lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,lv_name,lv_attr,lv_size,lv_path 2>&1)" || { printf '%s\n' "$out" | sed 's/^/  /'; echo "ASTRA-LVM-INSPECT: FAIL lvs_failed"; return 1; }
      if [ -n "$out" ]; then printf '%s\n' "$out" | sed 's/^/  /'; else echo "  (none)"; fi
      echo "ASTRA-LVM-INSPECT: PASS"
      return 0
      ;;
    diagnose)
      storage_lvm_diagnose
      return $?
      ;;
    backup-metadata)
      local vg="" vglist vgname backups=0 file failed=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --vg) [ "$#" -ge 2 ] || { echo "astra-ctl storage lvm backup-metadata: --vg requires a VG" >&2; return 2; }; vg="$2"; shift ;;
          -*) echo "astra-ctl storage lvm backup-metadata: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$vg" ]; then echo "astra-ctl storage lvm backup-metadata: unexpected argument '$1'" >&2; return 2; fi; vg="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      if [ -n "$vg" ]; then
        core_available || { echo "astra-ctl storage lvm backup-metadata: core helper library is missing" >&2; return 1; }
        core_lvm_name_valid "$vg" || { echo "FAIL invalid VG name '$vg'" >&2; return 2; }
        storage_lvm_target_exists "$vg" || { echo "FAIL LVM volume group not found: $vg"; return 1; }
        vglist="$vg"
      else
        vglist="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name 2>/dev/null | awk 'NF { print $1 }')"
      fi
      if [ -z "$vglist" ]; then
        echo "ASTRA-LVM-METADATA: PASS action=backup vgs=0"
        return 0
      fi
      while IFS= read -r vgname; do
        [ -n "$vgname" ] || continue
        if ! file="$(storage_lvm_backup_one "$vgname")"; then
          failed=1
          continue
        fi
        backups=$((backups + 1))
        echo "ASTRA-LVM-METADATA: PASS action=backup vg=$vgname file=$file"
      done <<< "$vglist"
      [ "$failed" -eq 0 ] || { echo "ASTRA-LVM-METADATA: FAIL action=backup backups=$backups"; return 1; }
      echo "ASTRA-LVM-METADATA: PASS action=backup backups=$backups"
      return 0
      ;;
    restore-metadata)
      local vg="" file="" yes=0 state safety="" out rc
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --file) [ "$#" -ge 2 ] || { echo "astra-ctl storage lvm restore-metadata: --file requires a path" >&2; return 2; }; file="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm restore-metadata: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$vg" ]; then echo "astra-ctl storage lvm restore-metadata: unexpected argument '$1'" >&2; return 2; fi; vg="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm restore-metadata: core helper library is missing" >&2; return 1; }
      if [ -z "$vg" ] || [ -z "$file" ]; then
        echo "astra-ctl storage lvm restore-metadata: VG --file BACKUP --yes required" >&2
        return 2
      fi
      core_lvm_name_valid "$vg" || { echo "FAIL invalid VG name '$vg'" >&2; return 2; }
      storage_lvm_target_exists "$vg" || { echo "FAIL LVM volume group not found: $vg"; return 1; }
      if [ ! -f "$file" ] || [ ! -r "$file" ] || [ ! -s "$file" ]; then
        echo "FAIL metadata backup file is missing, unreadable or empty: $file"
        return 1
      fi
      if ! grep -q 'contents = "Text Format Volume Group"' "$file"; then
        echo "FAIL $file is not an LVM text metadata backup"
        return 1
      fi
      if ! awk -v vg="$vg" '$1 == vg && $2 == "{" { found = 1 } END { exit !found }' "$file"; then
        echo "FAIL metadata backup $file does not describe VG $vg"
        return 1
      fi
      state="$(storage_lvm_active_state "$vg")"
      if [ "$state" != "inactive" ] && [ "$state" != "no-lvs" ]; then
        echo "FAIL VG $vg has active logical volumes (state $state); deactivate them with 'astra-ctl storage lvm deactivate $vg' before restoring metadata"
        return 1
      fi
      echo "ASTRA-LVM: preview action=restore-metadata vg=$vg file=$file state=$state"
      storage_confirm "$yes" "Restore LVM metadata for VG $vg from $file? Current metadata is backed up first; the VG must stay inactive until verified." || return 1
      if ! safety="$(storage_lvm_backup_one "$vg")"; then
        echo "ASTRA-LVM-METADATA: FAIL action=restore vg=$vg safety_backup_failed=1"
        return 1
      fi
      out="$(vgcfgrestore --config "$STORAGE_LVM_CONFIG" -y -f "$file" "$vg" 2>&1)"; rc=$?
      if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM-METADATA: FAIL action=restore vg=$vg file=$file safety_backup=$safety recovery=restore current metadata with vgcfgrestore -f $safety $vg"
        return 1
      fi
      if ! storage_lvm_target_exists "$vg"; then
        echo "ASTRA-LVM-METADATA: FAIL action=restore vg=$vg verify_failed safety_backup=$safety"
        return 1
      fi
      echo "ASTRA-LVM-METADATA: PASS action=restore vg=$vg file=$file safety_backup=$safety"
      return 0
      ;;
    create-pv)
      local dev="" yes=0 resolved canon fstype pvs_now out holders children type
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm create-pv: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage lvm create-pv: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      [ -n "$dev" ] || { echo "astra-ctl storage lvm create-pv: DEVICE required" >&2; return 2; }
      resolved="$(storage_resolve_block "$dev")" || return 1
      canon="$(readlink -f -- "$resolved" 2>/dev/null || printf '%s' "$resolved")"
      if storage_is_system_device "$canon"; then
        echo "FAIL refusing to create a PV on system device $resolved (root or boot filesystem)"
        return 1
      fi
      if [ -n "$(storage_mountpoints_of "$resolved")" ]; then echo "FAIL $resolved is mounted; unmount it before pvcreate"; return 1; fi
      if swap_path_active "$resolved"; then echo "FAIL $resolved is an active swap device; disable swap before pvcreate"; return 1; fi
      if [ -n "$(storage_block_holders "$resolved")" ]; then echo "FAIL $resolved has dependent device-mapper holders; deactivate them first"; return 1; fi
      type="$(lsblk -dn -o TYPE "$resolved" 2>/dev/null | tr -d '[:space:]')"
      children="$(lsblk -nrpo NAME "$resolved" 2>/dev/null | tail -n +2 || true)"
      if storage_is_whole_disk_type "$type" && [ -n "$children" ]; then
        echo "FAIL $resolved is a whole disk with partitions; create the PV on a partition instead"
        return 1
      fi
      if storage_lvm_pv_is_pv "$resolved"; then
        echo "FAIL $resolved is already an LVM physical volume"
        return 1
      fi
      fstype="$(storage_fstype_of "$resolved")"
      echo "ASTRA-LVM: preview action=create-pv device=$resolved size=$(lsblk -dn -o SIZE "$resolved" 2>/dev/null | tr -d '[:space:]') current_type=${fstype:-none}"
      if [ -n "$fstype" ]; then
        echo "  WARN existing $fstype signature on $resolved will be wiped"
      fi
      storage_confirm "$yes" "Initialize $resolved as an LVM physical volume? Existing filesystem signatures will be overwritten." || return 1
      if ! out="$(pvcreate --config "$STORAGE_LVM_CONFIG" -ff -y "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=create-pv device=$resolved"
        return 1
      fi
      command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
      if ! storage_lvm_pv_is_pv "$resolved"; then
        echo "ASTRA-LVM: FAIL action=create-pv device=$resolved verify_failed"
        return 1
      fi
      echo "ASTRA-LVM: PASS action=create-pv device=$resolved"
      return 0
      ;;
    remove-pv)
      local dev="" yes=0 resolved canon vg holder out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm remove-pv: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage lvm remove-pv: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      [ -n "$dev" ] || { echo "astra-ctl storage lvm remove-pv: DEVICE required" >&2; return 2; }
      resolved="$(storage_resolve_block "$dev")" || return 1
      host="$(storage_lvm_pv_is_pv "$resolved" && echo yes || true)"
      [ "$host" = "yes" ] || { echo "FAIL $resolved is not an LVM physical volume"; return 1; }
      vg="$(storage_lvm_pv_belongs_to "$resolved")"
      if [ -n "$vg" ]; then
        echo "FAIL $resolved belongs to VG $vg; remove the VG or use vgreduce first"
        return 1
      fi
      canon="$(readlink -f -- "$resolved" 2>/dev/null || printf '%s' "$resolved")"
      if storage_is_system_device "$canon"; then echo "FAIL refusing to remove system device $resolved"; return 1; fi
      if [ -n "$(storage_mountpoints_of "$resolved")" ]; then echo "FAIL $resolved is mounted; unmount it first"; return 1; fi
      if swap_path_active "$resolved"; then echo "FAIL $resolved is active swap; disable swap first"; return 1; fi
      holder="$(storage_block_holders "$resolved" | tr '\n' ' ')"
      [ -z "${holder// /}" ] || { echo "FAIL $resolved has dependent holders: $holder"; return 1; }
      echo "ASTRA-LVM: preview action=remove-pv device=$resolved"
      storage_confirm "$yes" "Remove the LVM physical volume label from $resolved? The PV must not belong to a VG." || return 1
      if ! out="$(pvremove --config "$STORAGE_LVM_CONFIG" -ff -y "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=remove-pv device=$resolved"
        return 1
      fi
      if storage_lvm_pv_is_pv "$resolved"; then
        echo "ASTRA-LVM: FAIL action=remove-pv device=$resolved verify_failed"
        return 1
      fi
      echo "ASTRA-LVM: PASS action=remove-pv device=$resolved"
      return 0
      ;;
    create-vg)
      local vg="" yes=0 pv pvlist=() resolved canon seen=" " out size
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm create-vg: unknown option '$1'" >&2; return 2 ;;
          *) if [ -z "$vg" ]; then vg="$1"; else pvlist+=("$1"); fi ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm create-vg: core helper library is missing" >&2; return 1; }
      if [ -z "$vg" ] || [ "${#pvlist[@]}" -eq 0 ]; then
        echo "astra-ctl storage lvm create-vg: VG PV [PV...] --yes required" >&2
        return 2
      fi
      core_lvm_name_valid "$vg" || { echo "FAIL invalid VG name '$vg'" >&2; return 2; }
      storage_lvm_target_exists "$vg" && { echo "FAIL volume group already exists: $vg"; return 1; }
      local pvresolved=()
      for pv in "${pvlist[@]}"; do
        resolved="$(storage_resolve_block "$pv")" || return 1
        canon="$(readlink -f -- "$resolved" 2>/dev/null || printf '%s' "$resolved")"
        case "$seen" in *" $canon "*) echo "FAIL duplicate physical volume argument: $pv"; return 2 ;; esac
        seen="$seen$canon "
        storage_lvm_pv_is_pv "$resolved" || { echo "FAIL $resolved is not an LVM physical volume (run create-pv first)"; return 1; }
        if [ -n "$(storage_lvm_pv_belongs_to "$resolved")" ]; then
          echo "FAIL $resolved already belongs to VG $(storage_lvm_pv_belongs_to "$resolved")"
          return 1
        fi
        pvresolved+=("$resolved")
      done
      echo "ASTRA-LVM: preview action=create-vg vg=$vg pvs=${pvresolved[*]}"
      storage_confirm "$yes" "Create volume group $vg from ${#pvresolved[@]} physical volume(s)?" || return 1
      if ! out="$(vgcreate --config "$STORAGE_LVM_CONFIG" "$vg" "${pvresolved[@]}" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=create-vg vg=$vg"
        return 1
      fi
      storage_lvm_target_exists "$vg" || { echo "ASTRA-LVM: FAIL action=create-vg vg=$vg verify_failed"; return 1; }
      for pv in "${pvresolved[@]}"; do
        [ "$(storage_lvm_pv_belongs_to "$pv")" = "$vg" ] || { echo "ASTRA-LVM: FAIL action=create-vg vg=$vg pv=$pv verify_failed"; return 1; }
      done
      size="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_size "$vg" 2>/dev/null | tr -d '[:space:]')"
      echo "ASTRA-LVM: PASS action=create-vg vg=$vg pvs=${#pvresolved[@]} size=$size"
      return 0
      ;;
    remove-vg)
      local vg="" yes=0 lvs_out out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm remove-vg: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$vg" ]; then echo "astra-ctl storage lvm remove-vg: unexpected argument '$1'" >&2; return 2; fi; vg="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm remove-vg: core helper library is missing" >&2; return 1; }
      [ -n "$vg" ] || { echo "astra-ctl storage lvm remove-vg: VG --yes required" >&2; return 2; }
      core_lvm_name_valid "$vg" || { echo "FAIL invalid VG name '$vg'" >&2; return 2; }
      storage_lvm_target_exists "$vg" || { echo "FAIL LVM volume group not found: $vg"; return 1; }
      lvs_out="$(lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o lv_name "$vg" 2>/dev/null | awk 'NF { print $1 }')"
      if [ -n "$lvs_out" ]; then
        echo "FAIL VG $vg still contains logical volumes: $(printf '%s' "$lvs_out" | tr '\n' ' '); remove them first"
        return 1
      fi
      if [ "$(storage_lvm_vg_missing_count "$vg")" != "0" ]; then
        echo "FAIL VG $vg has missing physical volumes; reconnect them or run 'astra-ctl storage lvm diagnose' before removing"
        return 1
      fi
      echo "ASTRA-LVM: preview action=remove-vg vg=$vg pvs=$(pvs --config "$STORAGE_LVM_CONFIG" --noheadings -o pv_name "$vg" 2>/dev/null | awk 'NF { printf "%s ", $1 }')"
      storage_confirm "$yes" "Remove volume group $vg? Its physical volumes keep their PV labels unless removed separately." || return 1
      if ! out="$(vgremove --config "$STORAGE_LVM_CONFIG" -f "$vg" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=remove-vg vg=$vg"
        return 1
      fi
      if storage_lvm_target_exists "$vg"; then
        echo "ASTRA-LVM: FAIL action=remove-vg vg=$vg verify_failed"
        return 1
      fi
      echo "ASTRA-LVM: PASS action=remove-vg vg=$vg"
      return 0
      ;;
    extend-vg)
      local vg="" yes=0 pv pvlist=() resolved canon seen=" " out old_bytes new_bytes
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm extend-vg: unknown option '$1'" >&2; return 2 ;;
          *) if [ -z "$vg" ]; then vg="$1"; else pvlist+=("$1"); fi ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm extend-vg: core helper library is missing" >&2; return 1; }
      if [ -z "$vg" ] || [ "${#pvlist[@]}" -eq 0 ]; then
        echo "astra-ctl storage lvm extend-vg: VG PV [PV...] --yes required" >&2
        return 2
      fi
      core_lvm_name_valid "$vg" || { echo "FAIL invalid VG name '$vg'" >&2; return 2; }
      storage_lvm_target_exists "$vg" || { echo "FAIL LVM volume group not found: $vg"; return 1; }
      if [ "$(storage_lvm_vg_missing_count "$vg")" != "0" ]; then
        echo "FAIL VG $vg has missing physical volumes; recover them before extending"
        return 1
      fi
      old_bytes="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings --units b --nosuffix -o vg_size "$vg" 2>/dev/null | tr -d '[:space:]')"
      local addlist=()
      for pv in "${pvlist[@]}"; do
        resolved="$(storage_resolve_block "$pv")" || return 1
        canon="$(readlink -f -- "$resolved" 2>/dev/null || printf '%s' "$resolved")"
        case "$seen" in *" $canon "*) echo "FAIL duplicate physical volume argument: $pv"; return 2 ;; esac
        seen="$seen$canon "
        storage_lvm_pv_is_pv "$resolved" || { echo "FAIL $resolved is not an LVM physical volume (run create-pv first)"; return 1; }
        if [ -n "$(storage_lvm_pv_belongs_to "$resolved")" ]; then
          echo "FAIL $resolved already belongs to VG $(storage_lvm_pv_belongs_to "$resolved")"
          return 1
        fi
        addlist+=("$resolved")
      done
      echo "ASTRA-LVM: preview action=extend-vg vg=$vg add=${addlist[*]} current_size_bytes=$old_bytes"
      storage_confirm "$yes" "Add ${#addlist[@]} physical volume(s) to VG $vg?" || return 1
      if ! out="$(vgextend --config "$STORAGE_LVM_CONFIG" "$vg" "${addlist[@]}" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=extend-vg vg=$vg"
        return 1
      fi
      for pv in "${addlist[@]}"; do
        [ "$(storage_lvm_pv_belongs_to "$pv")" = "$vg" ] || { echo "ASTRA-LVM: FAIL action=extend-vg vg=$vg pv=$pv verify_failed"; return 1; }
      done
      new_bytes="$(vgs --config "$STORAGE_LVM_CONFIG" --noheadings --units b --nosuffix -o vg_size "$vg" 2>/dev/null | tr -d '[:space:]')"
      if ! awk -v n="$new_bytes" -v o="$old_bytes" 'BEGIN { exit !((n + 0) > (o + 0)) }'; then
        echo "ASTRA-LVM: FAIL action=extend-vg vg=$vg size_not_increased"
        return 1
      fi
      echo "ASTRA-LVM: PASS action=extend-vg vg=$vg added_pvs=${#addlist[@]} size_bytes=$new_bytes"
      return 0
      ;;
    create-lv)
      local vg="" name="" size="" extents="" yes=0 extent_bytes free_bytes requested_bytes extents_count
      local out actual_bytes mapper
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --name) [ "$#" -ge 2 ] || { echo "astra-ctl storage lvm create-lv: --name requires a value" >&2; return 2; }; name="$2"; shift ;;
          --size) [ "$#" -ge 2 ] || { echo "astra-ctl storage lvm create-lv: --size requires MiB" >&2; return 2; }; size="$2"; shift ;;
          --extents) [ "$#" -ge 2 ] || { echo "astra-ctl storage lvm create-lv: --extents requires a value" >&2; return 2; }; extents="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm create-lv: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$vg" ]; then echo "astra-ctl storage lvm create-lv: unexpected argument '$1'" >&2; return 2; fi; vg="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm create-lv: core helper library is missing" >&2; return 1; }
      if [ -z "$vg" ] || [ -z "$name" ] || { [ -z "$size" ] && [ -z "$extents" ]; }; then
        echo "astra-ctl storage lvm create-lv: VG --name LV (--size MIB | --extents EXT) --yes required" >&2
        return 2
      fi
      if [ -n "$size" ] && [ -n "$extents" ]; then echo "FAIL use either --size or --extents, not both" >&2; return 2; fi
      core_lvm_name_valid "$vg" || { echo "FAIL invalid VG name '$vg'" >&2; return 2; }
      core_lvm_name_valid "$name" || { echo "FAIL invalid LV name '$name'" >&2; return 2; }
      storage_lvm_target_exists "$vg" || { echo "FAIL LVM volume group not found: $vg"; return 1; }
      storage_lvm_target_exists "$vg/$name" && { echo "FAIL logical volume already exists: $vg/$name"; return 1; }
      if [ "$(storage_lvm_vg_missing_count "$vg")" != "0" ]; then
        echo "FAIL VG $vg has missing physical volumes; recover them before creating a logical volume"
        return 1
      fi
      extent_bytes="$(storage_lvm_extent_bytes "$vg")" || { echo "FAIL cannot read extent size of VG $vg"; return 1; }
      free_bytes="$(storage_lvm_vg_free_bytes "$vg")" || { echo "FAIL cannot read free space of VG $vg"; return 1; }
      if [ -n "$size" ]; then
        case "$size" in ''|*[!0-9]*) echo "FAIL size must be a positive integer number of MiB" >&2; return 2 ;; esac
        [ "$size" -ge 1 ] || { echo "FAIL size must be at least 1 MiB" >&2; return 2; }
        requested_bytes=$(( size * 1048576 ))
        extents_count=$(( (requested_bytes + extent_bytes - 1) / extent_bytes ))
        [ "$extents_count" -ge 1 ] || extents_count=1
        if [ $(( extents_count * extent_bytes )) -gt "$free_bytes" ]; then
          echo "FAIL insufficient free space in VG $vg: requested ${size} MiB (rounded to $(( extents_count * extent_bytes / 1048576 )) MiB), free $(( free_bytes / 1048576 )) MiB"
          return 1
        fi
      else
        [[ "$extents" =~ ^[0-9]+%(FREE|VG)$ ]] || { echo "FAIL --extents must look like 100%FREE or 50%VG" >&2; return 2; }
        [ "$free_bytes" -gt 0 ] || { echo "FAIL VG $vg has no free space"; return 1; }
        extents_count="$extents"
      fi
      echo "ASTRA-LVM: preview action=create-lv lv=$vg/$name size=${size:+${size}MiB}${extents:+${extents}} vg_free_mib=$(( free_bytes / 1048576 )) extent_bytes=$extent_bytes"
      storage_confirm "$yes" "Create logical volume $vg/$name? Formatting/mounting is a separate step." || return 1
      storage_ensure_dm dm_mod || true
      if ! out="$(lvcreate --config "$STORAGE_LVM_CONFIG" -y -n "$name" -l "$extents_count" "$vg" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=create-lv lv=$vg/$name"
        return 1
      fi
      storage_lvm_target_exists "$vg/$name" || { echo "ASTRA-LVM: FAIL action=create-lv lv=$vg/$name verify_failed"; return 1; }
      mapper="$(core_lvm_mapper_path "$vg" "$name")"
      if command -v udevadm >/dev/null 2>&1; then udevadm settle --timeout=10 >/dev/null 2>&1 || true; fi
      if ! storage_wait_block "$mapper" present; then
        echo "ASTRA-LVM: FAIL action=create-lv lv=$vg/$name created=1 mapper=missing recovery=run 'astra-ctl storage lvm activate $vg/$name'"
        return 1
      fi
      actual_bytes="$(storage_lvm_lv_bytes "$vg/$name" || echo 0)"
      echo "ASTRA-LVM: PASS action=create-lv lv=$vg/$name size_bytes=$actual_bytes mapping=$mapper"
      return 0
      ;;
    remove-lv)
      local target="" yes=0 vg lv mapper state mounts holder out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm remove-lv: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$target" ]; then echo "astra-ctl storage lvm remove-lv: unexpected argument '$1'" >&2; return 2; fi; target="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm remove-lv: core helper library is missing" >&2; return 1; }
      [ -n "$target" ] || { echo "astra-ctl storage lvm remove-lv: VG/LV --yes required" >&2; return 2; }
      local lvpair
      lvpair="$(storage_lvm_resolve_lv "$target")" || { echo "FAIL LVM logical volume not found or invalid: $target"; return 1; }
      read -r vg lv <<< "$lvpair"
      mapper="$(core_lvm_mapper_path "$vg" "$lv")"
      state="$(storage_lvm_active_state "$target")"
      if [ "$state" != "inactive" ]; then
        echo "FAIL logical volume $target is active (state $state); deactivate it first with 'astra-ctl storage lvm deactivate $target'"
        return 1
      fi
      mounts="$(storage_mountpoints_of "$mapper" || true)"
      [ -z "$mounts" ] || { echo "FAIL logical volume $target is mounted at $(printf '%s' "$mounts" | tr '\n' ' '); unmount it first"; return 1; }
      if swap_path_active "$mapper"; then echo "FAIL logical volume $target is active swap; disable swap first"; return 1; fi
      if [ -b "$mapper" ]; then
        holder="$(storage_block_holders "$mapper" | tr '\n' ' ')"
        [ -z "${holder// /}" ] || { echo "FAIL logical volume $target has dependent holders: $holder; detach them first"; return 1; }
        if storage_is_system_device "$(readlink -f -- "$mapper")"; then
          echo "FAIL logical volume $target hosts the running root/boot filesystem"
          return 1
        fi
      fi
      echo "ASTRA-LVM: preview action=remove-lv lv=$target state=$state size_bytes=$(storage_lvm_lv_bytes "$target" || echo 0)"
      storage_confirm "$yes" "Remove logical volume $target? All data on it becomes inaccessible." || return 1
      if ! out="$(lvremove --config "$STORAGE_LVM_CONFIG" -f "$target" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=remove-lv lv=$target"
        return 1
      fi
      if storage_lvm_target_exists "$target"; then
        echo "ASTRA-LVM: FAIL action=remove-lv lv=$target verify_failed"
        return 1
      fi
      echo "ASTRA-LVM: PASS action=remove-lv lv=$target"
      return 0
      ;;
    extend-lv)
      local target="" size="" resize_fs=0 yes=0 vg lv mapper state was_inactive=0 extent_bytes
      local current_bytes requested_bytes extents_count final_bytes free_bytes delta out fstype mounts mp fs_tool actual_bytes
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --size) [ "$#" -ge 2 ] || { echo "astra-ctl storage lvm extend-lv: --size requires MiB" >&2; return 2; }; size="$2"; shift ;;
          --resize-fs) resize_fs=1 ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm extend-lv: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$target" ]; then echo "astra-ctl storage lvm extend-lv: unexpected argument '$1'" >&2; return 2; fi; target="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm extend-lv: core helper library is missing" >&2; return 1; }
      if [ -z "$target" ] || [ -z "$size" ]; then
        echo "astra-ctl storage lvm extend-lv: VG/LV --size MIB [--resize-fs] --yes required" >&2
        return 2
      fi
      case "$size" in ''|*[!0-9]*) echo "FAIL size must be a positive integer number of MiB" >&2; return 2 ;; esac
      [ "$size" -ge 1 ] || { echo "FAIL size must be at least 1 MiB" >&2; return 2; }
      local lvpair
      lvpair="$(storage_lvm_resolve_lv "$target")" || { echo "FAIL LVM logical volume not found or invalid: $target"; return 1; }
      read -r vg lv <<< "$lvpair"
      if [ "$(storage_lvm_vg_missing_count "$vg")" != "0" ]; then
        echo "FAIL VG $vg has missing physical volumes; recover them before extending $target"
        return 1
      fi
      mapper="$(core_lvm_mapper_path "$vg" "$lv")"
      extent_bytes="$(storage_lvm_extent_bytes "$vg")" || { echo "FAIL cannot read extent size of VG $vg"; return 1; }
      current_bytes="$(storage_lvm_lv_bytes "$target")" || { echo "FAIL cannot read current size of $target"; return 1; }
      requested_bytes=$(( size * 1048576 ))
      extents_count=$(( (requested_bytes + extent_bytes - 1) / extent_bytes ))
      [ "$extents_count" -ge 1 ] || extents_count=1
      final_bytes=$(( extents_count * extent_bytes ))
      if [ "$final_bytes" -le "$current_bytes" ]; then
        echo "FAIL requested ${size} MiB rounds to $(( final_bytes / 1048576 )) MiB, not larger than current $(( current_bytes / 1048576 )) MiB"
        return 1
      fi
      free_bytes="$(storage_lvm_vg_free_bytes "$vg")" || { echo "FAIL cannot read free space of VG $vg"; return 1; }
      delta=$(( final_bytes - current_bytes ))
      if [ "$delta" -gt "$free_bytes" ]; then
        echo "FAIL insufficient free space in VG $vg: need $(( delta / 1048576 )) MiB, free $(( free_bytes / 1048576 )) MiB"
        return 1
      fi
      state="$(storage_lvm_active_state "$target")"
      if [ "$state" = "inactive" ]; then
        storage_ensure_dm dm_mod || true
        if ! out="$(lvchange --config "$STORAGE_LVM_CONFIG" -ay "$target" 2>&1)"; then
          printf '%s\n' "$out"
          echo "ASTRA-LVM: FAIL action=extend-lv lv=$target stage=activate"
          return 1
        fi
        was_inactive=1
        storage_wait_block "$mapper" present || { echo "ASTRA-LVM: FAIL action=extend-lv lv=$target stage=activate mapper_missing"; return 1; }
      elif [ "$state" != "active" ]; then
        echo "FAIL logical volume $target has unsupported state: $state"
        return 1
      fi
      [ -b "$mapper" ] || { echo "ASTRA-LVM: FAIL action=extend-lv lv=$target mapper_missing=$mapper"; return 1; }
      fstype="$(storage_fstype_of "$mapper")"
      mounts="$(storage_mountpoints_of "$mapper" || true)"
      mp="$(printf '%s\n' "$mounts" | head -n 1)"
      if [ "$resize_fs" -eq 1 ]; then
        case "$fstype" in
          ext2|ext3|ext4)
            fs_tool="resize2fs"
            command -v "$fs_tool" >/dev/null 2>&1 || { echo "FAIL resize2fs is not installed (e2fsprogs)"; return 1; }
            if [ "$fstype" = "ext2" ] && [ -n "$mounts" ]; then
              echo "FAIL ext2 on $target is mounted; ext2 online growth is not supported, unmount it first"
              return 1
            fi
            ;;
          xfs)
            fs_tool="xfs_growfs"
            command -v "$fs_tool" >/dev/null 2>&1 || { echo "FAIL xfsprogs (xfs_growfs) is not installed for xfs"; return 1; }
            [ -n "$mp" ] || { echo "FAIL xfs on $target must be mounted to grow with xfs_growfs"; return 1; }
            ;;
          btrfs)
            fs_tool="btrfs"
            command -v "$fs_tool" >/dev/null 2>&1 || { echo "FAIL btrfs-progs is not installed for btrfs"; return 1; }
            [ -n "$mp" ] || { echo "FAIL btrfs on $target must be mounted to grow"; return 1; }
            ;;
          '')
            echo "FAIL no filesystem detected on $mapper; format it first or omit --resize-fs"
            return 1
            ;;
          *)
            echo "FAIL filesystem-aware growth does not support '$fstype' on $mapper; omit --resize-fs and grow it with the native tools"
            return 1
            ;;
        esac
      fi
      echo "ASTRA-LVM: preview action=extend-lv lv=$target current_bytes=$current_bytes final_bytes=$final_bytes final_mib=$(( final_bytes / 1048576 )) extent_bytes=$extent_bytes fstype=${fstype:-none} resize_fs=$resize_fs"
      storage_confirm "$yes" "Extend logical volume $target to $(( final_bytes / 1048576 )) MiB?$([ "$resize_fs" -eq 1 ] && echo " The $fstype filesystem will be grown to fill it." || echo " The filesystem is not resized unless --resize-fs is given.")" || return 1
      if [ "$(storage_lvm_lv_bytes "$target" 2>/dev/null || echo 0)" != "$current_bytes" ]; then
        echo "FAIL logical volume size changed before extending; aborting"
        return 1
      fi
      if ! out="$(lvextend --config "$STORAGE_LVM_CONFIG" -L "${final_bytes}b" "$target" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=extend-lv lv=$target stage=lvextend"
        if [ "$was_inactive" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
        return 1
      fi
      actual_bytes="$(storage_lvm_lv_bytes "$target" 2>/dev/null || echo 0)"
      if ! awk -v a="$actual_bytes" -v e="$final_bytes" 'BEGIN { d = a - e; if (d < 0) d = -d; exit !(d <= 16 * 1048576) }'; then
        echo "ASTRA-LVM: FAIL action=extend-lv lv=$target stage=verify actual_bytes=$actual_bytes expected_bytes=$final_bytes"
        return 1
      fi
      if [ "$resize_fs" -eq 1 ]; then
        case "$fstype" in
          ext2|ext3|ext4)
            if ! out="$(resize2fs "$mapper" 2>&1)"; then
              printf '%s\n' "$out"
              echo "ASTRA-LVM: FAIL action=extend-lv lv=$target lv_extended=1 stage=fs_resize recovery=LV is larger but resize2fs failed; run resize2fs $mapper manually"
              return 1
            fi
            if [ -z "$mounts" ] && ! storage_ext_clean_check "$mapper"; then
              echo "ASTRA-LVM: FAIL action=extend-lv lv=$target lv_extended=1 fs_resized=1 stage=fs_verify"
              return 1
            fi
            ;;
          xfs)
            if ! out="$(xfs_growfs "$mp" 2>&1)"; then
              printf '%s\n' "$out"
              echo "ASTRA-LVM: FAIL action=extend-lv lv=$target lv_extended=1 stage=fs_resize recovery=LV is larger but xfs_growfs failed; run xfs_growfs $mp manually"
              return 1
            fi
            ;;
          btrfs)
            if ! out="$(btrfs filesystem resize max "$mp" 2>&1)"; then
              printf '%s\n' "$out"
              echo "ASTRA-LVM: FAIL action=extend-lv lv=$target lv_extended=1 stage=fs_resize recovery=LV is larger but btrfs resize failed; run btrfs filesystem resize max $mp manually"
              return 1
            fi
            ;;
        esac
        local fs_bytes=0
        if [ "$fstype" = "xfs" ] || [ "$fstype" = "btrfs" ]; then
          fs_bytes="$(df -B1 --output=size "$mp" 2>/dev/null | awk 'NR == 2 { print $1 }')"
        else
          fs_bytes="$(storage_ext_fs_bytes "$mapper" || echo 0)"
        fi
        if [ -z "$fs_bytes" ] || ! awk -v f="$fs_bytes" -v e="$final_bytes" 'BEGIN { exit !((f + 0) >= (e - 4 * 1048576)) }'; then
          echo "ASTRA-LVM: FAIL action=extend-lv lv=$target lv_extended=1 fs_resized=1 stage=fs_verify fs_bytes=${fs_bytes:-unknown} expected_bytes=$final_bytes"
          return 1
        fi
      fi
      if [ "$was_inactive" -eq 1 ]; then
        lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true
      fi
      echo "ASTRA-LVM: PASS action=extend-lv lv=$target size_bytes=$actual_bytes size_mib=$(( actual_bytes / 1048576 )) fstype=${fstype:-none} fs_resized=$resize_fs"
      return 0
      ;;
    reduce-lv)
      local target="" size="" yes=0 vg lv mapper state orig_state=0 extent_bytes current_bytes requested_bytes
      local extents_count final_bytes out fstype mounts holder bs fs_bytes actual_bytes
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --size) [ "$#" -ge 2 ] || { echo "astra-ctl storage lvm reduce-lv: --size requires MiB" >&2; return 2; }; size="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage lvm reduce-lv: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$target" ]; then echo "astra-ctl storage lvm reduce-lv: unexpected argument '$1'" >&2; return 2; fi; target="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      storage_lvm_tools_full || { echo "FAIL LVM tools are not installed (lvm2 package required)"; return 1; }
      core_available || { echo "astra-ctl storage lvm reduce-lv: core helper library is missing" >&2; return 1; }
      if [ -z "$target" ] || [ -z "$size" ]; then
        echo "astra-ctl storage lvm reduce-lv: VG/LV --size MIB --yes required" >&2
        return 2
      fi
      case "$size" in ''|*[!0-9]*) echo "FAIL size must be a positive integer number of MiB" >&2; return 2 ;; esac
      [ "$size" -ge 1 ] || { echo "FAIL size must be at least 1 MiB" >&2; return 2; }
      local lvpair
      lvpair="$(storage_lvm_resolve_lv "$target")" || { echo "FAIL LVM logical volume not found or invalid: $target"; return 1; }
      read -r vg lv <<< "$lvpair"
      if [ "$(storage_lvm_vg_missing_count "$vg")" != "0" ]; then
        echo "FAIL VG $vg has missing physical volumes; recover them before reducing $target"
        return 1
      fi
      mapper="$(core_lvm_mapper_path "$vg" "$lv")"
      extent_bytes="$(storage_lvm_extent_bytes "$vg")" || { echo "FAIL cannot read extent size of VG $vg"; return 1; }
      current_bytes="$(storage_lvm_lv_bytes "$target")" || { echo "FAIL cannot read current size of $target"; return 1; }
      requested_bytes=$(( size * 1048576 ))
      extents_count=$(( requested_bytes / extent_bytes ))
      [ "$extents_count" -ge 1 ] || { echo "FAIL requested $size MiB is smaller than one VG extent ($(( extent_bytes / 1048576 )) MiB)"; return 1; }
      final_bytes=$(( extents_count * extent_bytes ))
      if [ "$final_bytes" -ge "$current_bytes" ]; then
        echo "FAIL requested $size MiB ($(( final_bytes / 1048576 )) MiB rounded to extents) is not smaller than current $(( current_bytes / 1048576 )) MiB"
        return 1
      fi
      mounts="$(storage_mountpoints_of "$mapper" || true)"
      [ -z "$mounts" ] || { echo "FAIL logical volume $target is mounted at $(printf '%s' "$mounts" | tr '\n' ' '); unmount it before reducing"; return 1; }
      if swap_path_active "$mapper"; then echo "FAIL logical volume $target is active swap; disable swap first"; return 1; fi
      state="$(storage_lvm_active_state "$target")"
      if [ "$state" = "inactive" ]; then
        storage_ensure_dm dm_mod || true
        if ! out="$(lvchange --config "$STORAGE_LVM_CONFIG" -ay "$target" 2>&1)"; then
          printf '%s\n' "$out"
          echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=activate"
          return 1
        fi
        orig_state=1
        storage_wait_block "$mapper" present || { echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=activate mapper_missing"; return 1; }
      elif [ "$state" != "active" ]; then
        echo "FAIL logical volume $target has unsupported state: $state"
        return 1
      fi
      [ -b "$mapper" ] || { echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target mapper_missing=$mapper"; return 1; }
      if [ -n "$(storage_mountpoints_of "$mapper" || true)" ]; then
        echo "FAIL logical volume $target became mounted during preparation; unmount it first"
        return 1
      fi
      holder="$(storage_block_holders "$mapper" | tr '\n' ' ')"
      if [ -n "${holder// /}" ]; then
        echo "FAIL logical volume $target has dependent holders: $holder; detach them first"
        if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
        return 1
      fi
      if storage_is_system_device "$(readlink -f -- "$mapper" 2>/dev/null || printf '%s' "$mapper")"; then
        echo "FAIL logical volume $target hosts the running root/boot filesystem"
        if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
        return 1
      fi
      fstype="$(storage_fstype_of "$mapper")"
      case "$fstype" in
        '')
          echo "  note: no filesystem detected on $mapper; only the LV size will shrink"
          ;;
        ext2|ext3|ext4)
          command -v resize2fs >/dev/null 2>&1 || { if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi; echo "FAIL resize2fs is not installed (e2fsprogs)"; return 1; }
          if ! storage_ext_clean_check "$mapper"; then
            if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
            echo "FAIL filesystem on $mapper ($fstype) is not clean; run 'astra-ctl storage fsck $mapper --repair --yes' offline first"
            return 1
          fi
          local min_bytes margin_bytes min_mib
          margin_bytes=$(( 16 * 1048576 ))
          min_bytes="$(storage_ext_min_bytes "$mapper")" || { if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi; echo "FAIL cannot determine minimum filesystem size on $mapper"; return 1; }
          if [ "$final_bytes" -lt $(( min_bytes + margin_bytes )) ]; then
            min_mib="$(awk -v b="$min_bytes" -v m="$margin_bytes" 'BEGIN { printf "%.0f", (b + m) / 1048576 }')"
            if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
            echo "FAIL requested $size MiB is too small: filesystem minimum plus 16 MiB safety margin is ${min_mib} MiB"
            return 1
          fi
          ;;
        LVM2_member|crypto_LUKS|linux_raid_member|swap)
          if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
          echo "FAIL reducing $target with a $fstype payload requires its native tools first; reduce-lv supports ext2/3/4 and empty LVs only"
          return 1
          ;;
        *)
          if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
          echo "FAIL offline filesystem shrink is not supported for '$fstype' on $mapper; reduce-lv supports ext2/3/4 and empty LVs only"
          return 1
          ;;
      esac
      echo "ASTRA-LVM: preview action=reduce-lv lv=$target current_bytes=$current_bytes final_bytes=$final_bytes final_mib=$(( final_bytes / 1048576 )) extent_bytes=$extent_bytes fstype=${fstype:-none} mounted=0"
      storage_confirm "$yes" "Reduce logical volume $target to $(( final_bytes / 1048576 )) MiB? $([ -n "$fstype" ] && echo "The $fstype filesystem is checked, shrunk offline with resize2fs, then the LV is reduced." || echo 'No filesystem is present.')" || return 1
      if [ -n "$fstype" ]; then
        bs="$(dumpe2fs -h "$mapper" 2>/dev/null | awk -F: '$1 == "Block size" { gsub(/[^0-9]/, "", $2); print $2; exit }')"
        [ -n "$bs" ] || { if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi; echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=fs_validate reason=block_size_unknown"; return 1; }
        local fs_blocks
        fs_blocks=$(( (final_bytes / bs) ))
        if ! out="$(resize2fs "$mapper" "$fs_blocks" 2>&1)"; then
          printf '%s\n' "$out"
          if [ "$orig_state" -eq 1 ]; then lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true; fi
          echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=fs_resize lv_unchanged=1"
          return 1
        fi
      fi
      # LVM requires the LV to be active for a safe shrink (see lvreduce --fs).
      # The filesystem was already shrunk offline above and is not mounted.
      if ! out="$(lvreduce --config "$STORAGE_LVM_CONFIG" -f -L "${final_bytes}b" "$target" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=lvreduce fs_resized=$([ -n "$fstype" ] && echo 1 || echo 0) lv_unchanged=unknown recovery=LV remains active; inspect with lvs and verify filesystem with e2fsck before remounting"
        return 1
      fi
      actual_bytes="$(storage_lvm_lv_bytes "$target" 2>/dev/null || echo 0)"
      if ! awk -v a="$actual_bytes" -v e="$final_bytes" 'BEGIN { d = a - e; if (d < 0) d = -d; exit !(d <= 16 * 1048576) }'; then
        echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=lv_verify actual_bytes=$actual_bytes expected_bytes=$final_bytes"
        return 1
      fi
      if [ -n "$fstype" ]; then
        storage_wait_block "$mapper" present || { echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=verify_activate mapper_missing"; return 1; }
        if ! storage_ext_clean_check "$mapper"; then
          echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=fs_verify fs_resized=1 lv_reduced=1"
          return 1
        fi
        fs_bytes="$(storage_ext_fs_bytes "$mapper" || echo 0)"
        if [ "$fs_bytes" -gt "$actual_bytes" ] || [ "$fs_bytes" -lt $(( final_bytes - 1048576 )) ]; then
          echo "ASTRA-LVM: FAIL action=reduce-lv lv=$target stage=fs_verify fs_bytes=$fs_bytes lv_bytes=$actual_bytes"
          return 1
        fi
      fi
      if [ "$orig_state" -eq 1 ]; then
        lvchange --config "$STORAGE_LVM_CONFIG" -an "$target" >/dev/null 2>&1 || true
      fi
      echo "ASTRA-LVM: PASS action=reduce-lv lv=$target size_bytes=$actual_bytes size_mib=$(( actual_bytes / 1048576 )) fstype=${fstype:-none} fs_resized=$([ -n "$fstype" ] && echo 1 || echo 0)"
      return 0
      ;;
    -h|--help|help)
      echo "Usage: astra-ctl storage lvm <status|inspect [VG|VG/LV]|diagnose|activate TARGET|deactivate TARGET|backup-metadata [--vg VG]|restore-metadata VG --file FILE --yes|create-pv DEVICE --yes|remove-pv DEVICE --yes|create-vg VG PV... --yes|remove-vg VG --yes|extend-vg VG PV... --yes|create-lv VG --name LV (--size MIB|--extents EXT) --yes|remove-lv VG/LV --yes|extend-lv VG/LV --size MIB [--resize-fs] --yes|reduce-lv VG/LV --size MIB --yes>"
      return 0
      ;;
    *)
      echo "astra-ctl storage lvm: unknown subcommand '$sub'" >&2
      return 2
      ;;
  esac
}

# ---------------------------------------------------------------- LUKS

storage_luks_version_of() {
  local dev="$1"
  cryptsetup luksDump "$dev" 2>/dev/null | awk -F: '$1 == "Version" { gsub(/[[:space:]]/, "", $2); print $2; exit }'
}

storage_luks_find_slot_for_key() {
  local dev="$1" keyfile="$2" skip="${3:-}" slot
  while IFS= read -r slot; do
    [ -n "$slot" ] || continue
    [ "$slot" = "$skip" ] && continue
    if cryptsetup open --test-passphrase --key-slot "$slot" --key-file "$keyfile" "$dev" >/dev/null 2>&1; then
      printf '%s\n' "$slot"
      return 0
    fi
  done < <(cryptsetup luksDump "$dev" 2>/dev/null | core_luks_active_slots)
  return 1
}

storage_luks_header_uuid() {
  local file="$1"
  cryptsetup luksUUID "$file" 2>/dev/null | head -n 1 | tr -d '[:space:]'
}

storage_luks_uuid() {
  local dev="$1"
  cryptsetup luksUUID "$dev" 2>/dev/null | head -n 1 | tr -d '[:space:]'
}

storage_luks_header_valid() {
  local file="$1" dummy
  [ -f "$file" ] && [ -r "$file" ] && [ -s "$file" ] || return 1
  cryptsetup luksDump "$file" >/dev/null 2>&1
}

storage_cmd_luks() {
  local sub="${1:-status}"
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    status)
      local available=0 rows
      if command -v cryptsetup >/dev/null 2>&1; then available=1; fi
      if [ "$available" -eq 1 ]; then
        echo "LUKS tools: available"
      else
        echo "LUKS tools: unavailable (cryptsetup-bin package is not installed)"
      fi
      echo "LUKS containers and device-mapper crypt mappings:"
      rows="$(lsblk -nrpo NAME,PATH,SIZE,TYPE,FSTYPE,UUID,MOUNTPOINTS 2>/dev/null | awk '$4 == "crypt" || $5 == "crypto_LUKS"')"
      if [ -n "$rows" ]; then
        printf '%s\n' "$rows" | sed 's/^/  /'
      else
        echo "  (none)"
      fi
      if [ "$available" -eq 1 ]; then
        echo "LUKS-STATUS: PASS tools=available"
        return 0
      fi
      echo "LUKS-STATUS: FAIL tools=unavailable"
      return 1
      ;;
    format)
      local dev="" keyfile="" yes=0 resolved before mode out actual
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --key-file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks format: --key-file requires a path" >&2; return 2; }; keyfile="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage luks format: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks format: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      if [ -z "$dev" ] || [ -z "$keyfile" ]; then echo "astra-ctl storage luks format: DEVICE --key-file FILE --yes required" >&2; return 2; fi
      resolved="$(storage_resolve_block "$dev")" || return 1
      storage_keyfile_check "$keyfile" || return 1
      if storage_is_system_device "$resolved"; then
        echo "FAIL refusing to format system device $resolved as LUKS"
        return 1
      fi
      if [ -n "$(storage_mountpoints_of "$resolved")" ]; then echo "FAIL $resolved is mounted; unmount it before LUKS format"; return 1; fi
      if swap_path_active "$resolved"; then echo "FAIL $resolved is active swap; disable swap before LUKS format"; return 1; fi
      if [ -n "$(storage_block_holders "$resolved")" ]; then echo "FAIL $resolved has dependent device-mapper holders; close them before LUKS format"; return 1; fi
      local existing_type
      existing_type="$(storage_blkid_type "$resolved")"
      before="$(storage_identity "$resolved")" || { echo "FAIL cannot read device identity" >&2; return 1; }
      echo "ASTRA-LUKS: preview action=format device=$resolved size=$(lsblk -dn -o SIZE "$resolved" 2>/dev/null | tr -d '[:space:]') current_type=${existing_type:-none}"
      if [ "$existing_type" = "crypto_LUKS" ]; then
        echo "WARN $resolved already contains a LUKS container (UUID $(storage_luks_uuid "$resolved")); formatting will destroy its keyslots and data"
      fi
      storage_confirm "$yes" "Format $resolved as LUKS2? This destroys the previous contents (including any existing LUKS header); the passphrase is read from $keyfile." || return 1
      if [ "$(storage_identity "$resolved" 2>/dev/null || true)" != "$before" ]; then echo "FAIL device identity changed before LUKS format; aborting"; return 1; fi
      if ! out="$(cryptsetup luksFormat --batch-mode --type luks2 --key-file "$keyfile" "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=format device=$resolved"
        return 1
      fi
      if [ -n "$out" ]; then printf '%s\n' "$out" | sed 's/^/  /'; fi
      command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
      actual="$(storage_blkid_type "$resolved")"
      if [ "$actual" != "crypto_LUKS" ]; then
        echo "ASTRA-LUKS: FAIL action=format device=$resolved verify_failed type=$actual"
        return 1
      fi
      echo "ASTRA-LUKS: PASS action=format device=$resolved type=luks2"
      return 0
      ;;
    open)
      local dev="" name="" keyfile="" resolved before_mode out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --key-file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks open: --key-file requires a path" >&2; return 2; }; keyfile="$2"; shift ;;
          -*) echo "astra-ctl storage luks open: unknown option '$1'" >&2; return 2 ;;
          *)
            if [ -z "$dev" ]; then dev="$1"
            elif [ -z "$name" ]; then name="$1"
            else echo "astra-ctl storage luks open: unexpected argument '$1'" >&2; return 2
            fi
            ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      if [ -z "$dev" ] || [ -z "$name" ] || [ -z "$keyfile" ]; then echo "astra-ctl storage luks open: DEVICE NAME --key-file FILE required" >&2; return 2; fi
      [[ "$name" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || { echo "FAIL invalid LUKS mapping name '$name' (lowercase letters, digits, _ or -, max 64)" >&2; return 2; }
      resolved="$(storage_resolve_block "$dev")" || return 1
      storage_keyfile_check "$keyfile" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      if cryptsetup status "$name" >/dev/null 2>&1; then echo "FAIL LUKS mapping already active: $name"; return 1; fi
      local existing_maps
      existing_maps="$(storage_luks_mappings_for "$resolved" | tr '\n' ' ')"
      existing_maps="${existing_maps% }"
      if [ -n "$existing_maps" ]; then
        echo "FAIL $resolved is already mapped as: $existing_maps; close that mapping first"
        return 1
      fi
      storage_ensure_dm dm_mod || true
      if command -v modprobe >/dev/null 2>&1; then modprobe dm_crypt >/dev/null 2>&1 || true; fi
      echo "ASTRA-LUKS: info action=open device=$resolved mapping=$name"
      if ! out="$(cryptsetup open --type luks --key-file "$keyfile" "$resolved" "$name" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=open device=$resolved mapping=$name"
        return 1
      fi
      if [ -n "$out" ]; then printf '%s\n' "$out" | sed 's/^/  /'; fi
      if ! storage_wait_block "/dev/mapper/$name" present; then
        echo "ASTRA-LUKS: FAIL action=open device=$resolved mapping=$name device_not_present"
        return 1
      fi
      if ! cryptsetup status "$name" 2>/dev/null | grep -q 'is active'; then
        echo "ASTRA-LUKS: FAIL action=open device=$resolved mapping=$name verify_failed"
        return 1
      fi
      echo "ASTRA-LUKS: PASS action=open device=$resolved mapping=/dev/mapper/$name"
      return 0
      ;;
    close)
      local name="" out mounts
      while [ "$#" -gt 0 ]; do
        case "$1" in
          -*) echo "astra-ctl storage luks close: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$name" ]; then echo "astra-ctl storage luks close: unexpected argument '$1'" >&2; return 2; fi; name="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      if [ -z "$name" ]; then echo "astra-ctl storage luks close: NAME required" >&2; return 2; fi
      [[ "$name" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || { echo "FAIL invalid LUKS mapping name '$name'" >&2; return 2; }
      if ! cryptsetup status "$name" >/dev/null 2>&1; then echo "FAIL LUKS mapping is not active: $name"; return 1; fi
      mounts="$(storage_mountpoints_of "/dev/mapper/$name" || true)"
      if [ -n "$mounts" ]; then
        echo "FAIL LUKS mapping $name is in use (mounted at $(printf '%s' "$mounts" | tr '\n' ' ')); unmount it first"
        return 1
      fi
      if swap_path_active "/dev/mapper/$name"; then echo "FAIL LUKS mapping $name is active swap; disable swap first"; return 1; fi
      local mapping_holders
      mapping_holders="$(storage_block_holders "/dev/mapper/$name" | tr '\n' ' ')"
      if [ -n "${mapping_holders// /}" ]; then
        echo "FAIL LUKS mapping $name has dependent holders: $mapping_holders; deactivate them first"
        return 1
      fi
      if ! out="$(cryptsetup close "$name" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=close mapping=$name"
        return 1
      fi
      if ! storage_wait_block "/dev/mapper/$name" absent; then
        echo "ASTRA-LUKS: FAIL action=close mapping=$name device_still_present"
        return 1
      fi
      if cryptsetup status "$name" >/dev/null 2>&1; then
        echo "ASTRA-LUKS: FAIL action=close mapping=$name verify_failed"
        return 1
      fi
      echo "ASTRA-LUKS: PASS action=close mapping=$name"
      return 0
      ;;
    dump)
      local dev="" resolved out version slots maps holder
      while [ "$#" -gt 0 ]; do
        case "$1" in
          -*) echo "astra-ctl storage luks dump: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks dump: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      [ -n "$dev" ] || { echo "astra-ctl storage luks dump: DEVICE required" >&2; return 2; }
      resolved="$(storage_resolve_block "$dev")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      if ! out="$(cryptsetup luksDump "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=dump device=$resolved"
        return 1
      fi
      printf '%s\n' "$out" | sed 's/^/  /'
      version="$(storage_luks_version_of "$resolved")"
      slots="$(printf '%s\n' "$out" | core_luks_keyslot_count)"
      maps="$(storage_luks_mappings_for "$resolved" | tr '\n' ' ')"
      maps="${maps% }"
      holder="$(storage_block_holders "$resolved" | tr '\n' ' ')"
      holder="${holder% }"
      echo "ASTRA-LUKS: info device=$resolved uuid=$(storage_luks_uuid "$resolved") version=${version:-unknown} keyslots=$slots mappings=${maps:-none} holders=${holder:-none}"
      if [ -n "$maps" ]; then
        echo "ASTRA-LUKS: state unlocked device=$resolved mappings=$maps"
      else
        echo "ASTRA-LUKS: state locked device=$resolved mappings=none"
      fi
      echo "ASTRA-LUKS: PASS action=dump device=$resolved type=luks${version:-unknown} slots=$slots"
      return 0
      ;;
    diagnose)
      local dev="" resolved failures=0 warnings=0 containers=() path _fstype cname csource ckey copts uuid version slots maps state
      while [ "$#" -gt 0 ]; do
        case "$1" in
          -*) echo "astra-ctl storage luks diagnose: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks diagnose: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      if [ -n "$dev" ]; then
        resolved="$(storage_resolve_block "$dev")" || return 1
        if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
        containers+=("$resolved")
      else
        while read -r path _fstype; do
          [ -n "$path" ] || continue
          if [ "${_fstype:-}" = "crypto_LUKS" ] || [ "$(storage_blkid_type "$path")" = "crypto_LUKS" ]; then
            containers+=("$path")
          fi
        done < <(lsblk -nrpo PATH,FSTYPE 2>/dev/null | awk 'NF >= 2 && $2 == "crypto_LUKS" { print $1, $2 }')
      fi
      echo "LUKS diagnostics (read-only): containers=${#containers[@]}"
      local locked=0 active=0
      if [ "${#containers[@]}" -gt 0 ]; then
        for resolved in "${containers[@]}"; do
          uuid="$(storage_luks_uuid "$resolved")"
          version="$(storage_luks_version_of "$resolved")"
          slots="$(cryptsetup luksDump "$resolved" 2>/dev/null | core_luks_keyslot_count)"
          maps="$(storage_luks_mappings_for "$resolved" | tr '\n' ' ')"
          maps="${maps% }"
          if [ -n "$maps" ]; then state="unlocked"; active=$((active + 1)); else state="locked"; locked=$((locked + 1)); fi
          echo "CONTAINER device=$resolved uuid=${uuid:-unknown} version=${version:-unknown} slots=$slots state=$state mappings=${maps:-none}"
          if [ "$slots" -eq 0 ]; then
            echo "FAIL LUKS container $resolved has no active keyslots"
            failures=$((failures + 1))
          elif [ "$slots" -eq 1 ]; then
            echo "WARN LUKS container $resolved has only one keyslot; add a recovery key"
            warnings=$((warnings + 1))
          fi
          if [ "$state" = "locked" ]; then
            echo "  guidance: container is locked; open it with 'astra-ctl storage luks open $resolved NAME --key-file FILE'"
          fi
        done
      fi
      if [ -r /etc/crypttab ]; then
        echo "Crypttab entries (/etc/crypttab):"
        while IFS= read -r line || [ -n "$line" ]; do
          case "$line" in ''|'#'*) continue ;; esac
          read -r cname csource ckey copts _rest <<< "$line"
          if [ -z "$cname" ] || [ -z "$csource" ]; then
            echo "FAIL malformed crypttab entry: $line"
            failures=$((failures + 1))
            continue
          fi
          if ! [[ "$cname" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]]; then
            echo "FAIL invalid crypttab mapping name: $cname"
            failures=$((failures + 1))
          fi
          local source_found=0
          case "$csource" in
            UUID=*)
              local want_uuid="${csource#UUID=}"
              for resolved in "${containers[@]}"; do
                if [ "$(storage_luks_uuid "$resolved")" = "$want_uuid" ]; then source_found=1; break; fi
              done
              if [ -e "/dev/disk/by-uuid/$want_uuid" ]; then source_found=1; fi
              ;;
            /dev/*) [ -b "$csource" ] && source_found=1 ;;
            *) source_found=1 ;;
          esac
          if [ "$source_found" -eq 0 ]; then
            echo "FAIL crypttab entry $cname source $csource was not found"
            failures=$((failures + 1))
          fi
          if [ -n "$ckey" ] && [ "$ckey" != "none" ] && [ "$ckey" != "-" ]; then
            case "$ckey" in
              /*)
                if ! storage_keyfile_check "$ckey"; then
                  failures=$((failures + 1))
                fi
                ;;
              *) echo "WARN crypttab entry $cname uses a non-absolute key reference: $ckey"; warnings=$((warnings + 1)) ;;
            esac
          fi
          if cryptsetup status "$cname" >/dev/null 2>&1; then
            echo "CRYPTTAB name=$cname source=$csource state=active options=${copts:-default}"
          else
            echo "CRYPTTAB name=$cname source=$csource state=inactive options=${copts:-default}"
            echo "  guidance: mapping $cname is configured but not active; inspect with 'cryptsetup status $cname' or open it with its key"
          fi
        done < /etc/crypttab
      fi
      echo "Recovery guidance:"
      echo "  - Locked containers: open with 'astra-ctl storage luks open DEVICE NAME --key-file FILE' or provide the passphrase at boot."
      echo "  - Validate key files with mode 0600 and test them using cryptsetup open --test-passphrase --key-file FILE DEVICE."
      echo "  - Back up headers with 'astra-ctl storage luks backup-header DEVICE --file FILE --yes'; restore only while the container is closed."
      echo "  - If a key is invalid, inspect keyslots with 'astra-ctl storage luks dump DEVICE' and add a recovery key with 'luks add-key'."
      if [ "$failures" -gt 0 ]; then
        echo "LUKS-DIAGNOSE: FAIL containers=${#containers[@]} locked=$locked active=$active warnings=$warnings failures=$failures"
        return 1
      fi
      echo "LUKS-DIAGNOSE: PASS containers=${#containers[@]} locked=$locked active=$active warnings=$warnings"
      return 0
      ;;
    add-key)
      local dev="" oldkey="" newkey="" slot="" yes=0 resolved slots_before slots_after max_slots version out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --key-file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks add-key: --key-file requires a path" >&2; return 2; }; oldkey="$2"; shift ;;
          --new-key-file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks add-key: --new-key-file requires a path" >&2; return 2; }; newkey="$2"; shift ;;
          --slot) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks add-key: --slot requires a number" >&2; return 2; }; slot="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage luks add-key: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks add-key: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      core_available || { echo "astra-ctl storage luks add-key: core helper library is missing" >&2; return 1; }
      if [ -z "$dev" ] || [ -z "$oldkey" ] || [ -z "$newkey" ]; then
        echo "astra-ctl storage luks add-key: DEVICE --key-file OLD --new-key-file NEW [--slot N] --yes required" >&2
        return 2
      fi
      resolved="$(storage_resolve_block "$dev")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      storage_keyfile_check "$oldkey" || return 1
      storage_keyfile_check "$newkey" || return 1
      version="$(storage_luks_version_of "$resolved")"
      max_slots=32
      [ "$version" = "1" ] && max_slots=8
      slots_before="$(storage_luks_keyslot_count_of "$resolved")"
      if [ -n "$slot" ]; then
        case "$slot" in ''|*[!0-9]*) echo "FAIL keyslot must be a number" >&2; return 2 ;; esac
        if [ "$slot" -ge "$max_slots" ]; then echo "FAIL keyslot $slot is out of range for LUKS$version (0-$((max_slots - 1)))"; return 1; fi
        if cryptsetup luksDump "$resolved" 2>/dev/null | core_luks_active_slots | grep -qx "$slot"; then
          echo "FAIL keyslot $slot is already active on $resolved"
          return 1
        fi
      else
        slot="$(storage_luks_first_free_slot "$resolved")" || { echo "FAIL no free keyslot available on $resolved"; return 1; }
        if [ "$slot" -ge "$max_slots" ]; then echo "FAIL no free keyslot below LUKS$version limit $max_slots"; return 1; fi
      fi
      echo "ASTRA-LUKS: preview action=add-key device=$resolved slot=$slot keyslots_before=$slots_before mappings=$(storage_luks_mappings_for "$resolved" | tr '\n' ' ')"
      echo "  WARN adding a key modifies the LUKS header; existing mappings remain usable"
      storage_confirm "$yes" "Add the key from $newkey to keyslot $slot on $resolved? Existing passphrases remain valid." || return 1
      if ! out="$(cryptsetup luksAddKey --batch-mode --key-slot "$slot" --key-file "$oldkey" "$resolved" "$newkey" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=add-key device=$resolved slot=$slot"
        return 1
      fi
      slots_after="$(storage_luks_keyslot_count_of "$resolved")"
      if ! cryptsetup luksDump "$resolved" 2>/dev/null | core_luks_active_slots | grep -qx "$slot"; then
        echo "ASTRA-LUKS: FAIL action=add-key device=$resolved slot=$slot verify_failed slot_missing"
        return 1
      fi
      if ! cryptsetup open --test-passphrase --key-slot "$slot" --key-file "$newkey" "$resolved" >/dev/null 2>&1; then
        echo "ASTRA-LUKS: FAIL action=add-key device=$resolved slot=$slot verify_failed new_key_failed"
        return 1
      fi
      if [ "$slots_after" -ne $(( slots_before + 1 )) ]; then
        echo "ASTRA-LUKS: FAIL action=add-key device=$resolved slot=$slot verify_failed keyslots=$slots_before->$slots_after"
        return 1
      fi
      echo "ASTRA-LUKS: PASS action=add-key device=$resolved slot=$slot keyslots=$slots_before->$slots_after"
      return 0
      ;;
    change-key)
      local dev="" oldkey="" newkey="" slot="" yes=0 resolved slots_before slots_after out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --key-file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks change-key: --key-file requires a path" >&2; return 2; }; oldkey="$2"; shift ;;
          --new-key-file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks change-key: --new-key-file requires a path" >&2; return 2; }; newkey="$2"; shift ;;
          --slot) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks change-key: --slot requires a number" >&2; return 2; }; slot="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage luks change-key: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks change-key: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      core_available || { echo "astra-ctl storage luks change-key: core helper library is missing" >&2; return 1; }
      if [ -z "$dev" ] || [ -z "$oldkey" ] || [ -z "$newkey" ]; then
        echo "astra-ctl storage luks change-key: DEVICE --key-file OLD --new-key-file NEW [--slot N] --yes required" >&2
        return 2
      fi
      [ "$oldkey" != "$newkey" ] || { echo "FAIL old and new key files must be different paths"; return 2; }
      resolved="$(storage_resolve_block "$dev")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      storage_keyfile_check "$oldkey" || return 1
      storage_keyfile_check "$newkey" || return 1
      slots_before="$(storage_luks_keyslot_count_of "$resolved")"
      if [ -n "$slot" ]; then
        case "$slot" in ''|*[!0-9]*) echo "FAIL keyslot must be a number" >&2; return 2 ;; esac
        if ! cryptsetup luksDump "$resolved" 2>/dev/null | core_luks_active_slots | grep -qx "$slot"; then
          echo "FAIL keyslot $slot is not active on $resolved"
          return 1
        fi
        if ! cryptsetup open --test-passphrase --key-slot "$slot" --key-file "$oldkey" "$resolved" >/dev/null 2>&1; then
          echo "FAIL old key file does not unlock keyslot $slot on $resolved"
          return 1
        fi
      else
        slot="$(storage_luks_find_slot_for_key "$resolved" "$oldkey")" || { echo "FAIL old key file does not unlock any active keyslot on $resolved"; return 1; }
      fi
      echo "ASTRA-LUKS: preview action=change-key device=$resolved slot=$slot keyslots=$slots_before mappings=$(storage_luks_mappings_for "$resolved" | tr '\n' ' ')"
      echo "  WARN the passphrase in keyslot $slot will be replaced; keep a record of the new key"
      storage_confirm "$yes" "Replace the passphrase in keyslot $slot on $resolved with the key from $newkey?" || return 1
      if ! out="$(cryptsetup luksChangeKey --batch-mode --key-slot "$slot" --key-file "$oldkey" "$resolved" "$newkey" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=change-key device=$resolved slot=$slot"
        return 1
      fi
      slots_after="$(storage_luks_keyslot_count_of "$resolved")"
      if [ "$slots_after" -ne "$slots_before" ]; then
        echo "ASTRA-LUKS: FAIL action=change-key device=$resolved slot=$slot verify_failed keyslots=$slots_before->$slots_after"
        return 1
      fi
      if ! cryptsetup open --test-passphrase --key-slot "$slot" --key-file "$newkey" "$resolved" >/dev/null 2>&1; then
        echo "ASTRA-LUKS: FAIL action=change-key device=$resolved slot=$slot verify_failed new_key_failed"
        return 1
      fi
      if cryptsetup open --test-passphrase --key-slot "$slot" --key-file "$oldkey" "$resolved" >/dev/null 2>&1; then
        echo "ASTRA-LUKS: FAIL action=change-key device=$resolved slot=$slot verify_failed old_key_still_works"
        return 1
      fi
      echo "ASTRA-LUKS: PASS action=change-key device=$resolved slot=$slot keyslots=$slots_after"
      return 0
      ;;
    kill-slot)
      local dev="" slot="" keyfile="" yes=0 resolved slots_before slots_after remaining
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --slot) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks kill-slot: --slot requires a number" >&2; return 2; }; slot="$2"; shift ;;
          --key-file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks kill-slot: --key-file requires a path" >&2; return 2; }; keyfile="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage luks kill-slot: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks kill-slot: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      core_available || { echo "astra-ctl storage luks kill-slot: core helper library is missing" >&2; return 1; }
      if [ -z "$dev" ] || [ -z "$slot" ] || [ -z "$keyfile" ]; then
        echo "astra-ctl storage luks kill-slot: DEVICE --slot N --key-file REMAINING_KEY --yes required" >&2
        return 2
      fi
      case "$slot" in ''|*[!0-9]*) echo "FAIL keyslot must be a number" >&2; return 2 ;; esac
      resolved="$(storage_resolve_block "$dev")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      storage_keyfile_check "$keyfile" || return 1
      if ! cryptsetup luksDump "$resolved" 2>/dev/null | core_luks_active_slots | grep -qx "$slot"; then
        echo "FAIL keyslot $slot is not active on $resolved"
        return 1
      fi
      slots_before="$(storage_luks_keyslot_count_of "$resolved")"
      if [ "$slots_before" -le 1 ]; then
        echo "FAIL refusing to remove the last remaining keyslot on $resolved (the data would become inaccessible)"
        return 1
      fi
      remaining="$(storage_luks_find_slot_for_key "$resolved" "$keyfile" "$slot")" || {
        echo "FAIL key file does not unlock another keyslot on $resolved; provide a remaining key"
        return 1
      }
      echo "ASTRA-LUKS: preview action=kill-slot device=$resolved slot=$slot remaining_slot=$remaining keyslots=$slots_before"
      storage_confirm "$yes" "Destroy keyslot $slot on $resolved? Any passphrase in that slot will no longer unlock the container." || return 1
      if ! out="$(cryptsetup luksKillSlot --batch-mode --key-file "$keyfile" "$resolved" "$slot" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=kill-slot device=$resolved slot=$slot"
        return 1
      fi
      slots_after="$(storage_luks_keyslot_count_of "$resolved")"
      if cryptsetup luksDump "$resolved" 2>/dev/null | core_luks_active_slots | grep -qx "$slot"; then
        echo "ASTRA-LUKS: FAIL action=kill-slot device=$resolved slot=$slot verify_failed slot_still_active"
        return 1
      fi
      if [ "$slots_after" -ne $(( slots_before - 1 )) ]; then
        echo "ASTRA-LUKS: FAIL action=kill-slot device=$resolved slot=$slot verify_failed keyslots=$slots_before->$slots_after"
        return 1
      fi
      if ! cryptsetup open --test-passphrase --key-slot "$remaining" --key-file "$keyfile" "$resolved" >/dev/null 2>&1; then
        echo "ASTRA-LUKS: FAIL action=kill-slot device=$resolved slot=$slot verify_failed remaining_key_failed"
        return 1
      fi
      echo "ASTRA-LUKS: PASS action=kill-slot device=$resolved slot=$slot keyslots=$slots_before->$slots_after"
      return 0
      ;;
    backup-header)
      local dev="" file="" yes=0 force=0 resolved uuid slots tmp parent sha size out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks backup-header: --file requires a path" >&2; return 2; }; file="$2"; shift ;;
          --force) force=1 ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage luks backup-header: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks backup-header: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      [ -n "$dev" ] || { echo "astra-ctl storage luks backup-header: DEVICE [--file PATH] --yes required" >&2; return 2; }
      resolved="$(storage_resolve_block "$dev")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      uuid="$(storage_luks_uuid "$resolved")"
      [ -n "$uuid" ] || { echo "FAIL cannot read LUKS UUID of $resolved"; return 1; }
      slots="$(storage_luks_keyslot_count_of "$resolved")"
      if [ -z "$file" ]; then
        install -d -m 0700 "$STORAGE_LUKS_BACKUP_DIR" 2>/dev/null || { echo "FAIL cannot create LUKS backup directory $STORAGE_LUKS_BACKUP_DIR"; return 1; }
        file="$STORAGE_LUKS_BACKUP_DIR/$(basename "$resolved")-${uuid:0:8}-$(date -u +%Y%m%dT%H%M%SZ).header"
      else
        parent="$(dirname -- "$file")"
        [ -d "$parent" ] && [ -w "$parent" ] || { echo "FAIL backup directory does not exist or is not writable: $parent"; return 1; }
      fi
      if [ -e "$file" ] && [ "$force" -eq 0 ]; then
        echo "FAIL header backup file already exists: $file (use --force to replace it)"
        return 1
      fi
      echo "ASTRA-LUKS: preview action=backup-header device=$resolved file=$file uuid=$uuid keyslots=$slots"
      echo "  WARN the header backup contains encrypted keyslot material; keep it root-only (mode 0600)"
      storage_confirm "$yes" "Back up the LUKS header of $resolved to $file?" || return 1
      tmp="${file}.tmp.$$"
      rm -f "$tmp"
      if ! out="$(umask 077; cryptsetup luksHeaderBackup --batch-mode --header-backup-file "$tmp" "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        rm -f "$tmp"
        echo "ASTRA-LUKS: FAIL action=backup-header device=$resolved file=$file"
        return 1
      fi
      if ! storage_luks_header_valid "$tmp" || [ "$(storage_luks_header_uuid "$tmp")" != "$uuid" ]; then
        rm -f "$tmp"
        echo "ASTRA-LUKS: FAIL action=backup-header device=$resolved file=$file verify_failed"
        return 1
      fi
      chmod 0600 "$tmp" || { rm -f "$tmp"; return 1; }
      if [ -e "$file" ] && [ "$force" -eq 1 ]; then rm -f "$file"; fi
      mv -f "$tmp" "$file" || { rm -f "$tmp"; echo "ASTRA-LUKS: FAIL action=backup-header device=$resolved file=$file move_failed"; return 1; }
      sha="$(sha256sum "$file" | awk '{ print $1 }')"
      size="$(stat -c '%s' "$file" 2>/dev/null || echo unknown)"
      echo "ASTRA-LUKS: PASS action=backup-header device=$resolved file=$file uuid=$uuid keyslots=$slots size=$size mode=600 sha256=$sha"
      return 0
      ;;
    verify-header)
      local dev="" file="" resolved uuid_dev uuid_hdr slots_dev slots_hdr
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks verify-header: --file requires a path" >&2; return 2; }; file="$2"; shift ;;
          -*) echo "astra-ctl storage luks verify-header: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks verify-header: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      core_available || { echo "astra-ctl storage luks verify-header: core helper library is missing" >&2; return 1; }
      if [ -z "$dev" ] || [ -z "$file" ]; then
        echo "astra-ctl storage luks verify-header: DEVICE --file HEADER required" >&2
        return 2
      fi
      resolved="$(storage_resolve_block "$dev")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      if ! storage_luks_header_valid "$file"; then
        echo "FAIL $file is missing or is not a valid LUKS header backup"
        return 1
      fi
      uuid_dev="$(storage_luks_uuid "$resolved")"
      uuid_hdr="$(storage_luks_header_uuid "$file")"
      slots_dev="$(storage_luks_keyslot_count_of "$resolved")"
      slots_hdr="$(cryptsetup luksDump "$file" 2>/dev/null | core_luks_keyslot_count)"
      if [ "$uuid_hdr" != "$uuid_dev" ]; then
        echo "FAIL header backup UUID ${uuid_hdr:-unknown} does not match device $resolved UUID ${uuid_dev:-unknown}"
        return 1
      fi
      if [ "$slots_hdr" != "$slots_dev" ]; then
        echo "WARN header backup keyslots ($slots_hdr) differ from current device keyslots ($slots_dev); the backup is from a different keyslot state"
      fi
      echo "ASTRA-LUKS: PASS action=verify-header device=$resolved file=$file uuid=$uuid_dev keyslots=$slots_hdr"
      return 0
      ;;
    restore-header)
      local dev="" file="" yes=0 force=0 resolved uuid_dev uuid_hdr slots_dev slots_hdr maps mounts holders out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --file) [ "$#" -ge 2 ] || { echo "astra-ctl storage luks restore-header: --file requires a path" >&2; return 2; }; file="$2"; shift ;;
          --yes) yes=1 ;;
          --force) force=1 ;;
          -*) echo "astra-ctl storage luks restore-header: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$dev" ]; then echo "astra-ctl storage luks restore-header: unexpected argument '$1'" >&2; return 2; fi; dev="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v cryptsetup >/dev/null 2>&1 || { echo "FAIL cryptsetup is not installed (cryptsetup-bin package required)" >&2; return 1; }
      core_available || { echo "astra-ctl storage luks restore-header: core helper library is missing" >&2; return 1; }
      if [ -z "$dev" ] || [ -z "$file" ]; then
        echo "astra-ctl storage luks restore-header: DEVICE --file HEADER --yes required" >&2
        return 2
      fi
      resolved="$(storage_resolve_block "$dev")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      if ! storage_luks_header_valid "$file"; then
        echo "FAIL $file is missing or is not a valid LUKS header backup"
        return 1
      fi
      uuid_dev="$(storage_luks_uuid "$resolved")"
      uuid_hdr="$(storage_luks_header_uuid "$file")"
      if [ "$uuid_hdr" != "$uuid_dev" ] && [ "$force" -eq 0 ]; then
        echo "FAIL header backup UUID ${uuid_hdr:-unknown} does not match device $resolved UUID ${uuid_dev:-unknown} (use --force only if restoring to matching data)"
        return 1
      fi
      maps="$(storage_luks_mappings_for "$resolved" | tr '\n' ' ')"
      maps="${maps% }"
      if [ -n "$maps" ]; then echo "FAIL $resolved is in use (active mapping: $maps); close the mapping before restoring a header"; return 1; fi
      if [ -n "$(storage_mountpoints_of "$resolved")" ]; then echo "FAIL $resolved is mounted; unmount it before restoring a header"; return 1; fi
      if swap_path_active "$resolved"; then echo "FAIL $resolved is active swap; disable swap before restoring a header"; return 1; fi
      holders="$(storage_block_holders "$resolved" | tr '\n' ' ')"
      if [ -n "${holders// /}" ]; then echo "FAIL $resolved has dependent holders: $holders; detach them first"; return 1; fi
      slots_dev="$(storage_luks_keyslot_count_of "$resolved")"
      slots_hdr="$(cryptsetup luksDump "$file" 2>/dev/null | core_luks_keyslot_count)"
      echo "ASTRA-LUKS: preview action=restore-header device=$resolved file=$file uuid=$uuid_hdr keyslots_current=$slots_dev keyslots_backup=$slots_hdr"
      echo "  WARN restoring overwrites the current LUKS header and keyslots; the encrypted data area is untouched, and a mismatched header makes data inaccessible"
      storage_confirm "$yes" "Restore the LUKS header of $resolved from $file? Current keyslots ($slots_dev) will be replaced by the backup keyslots ($slots_hdr)." || return 1
      if ! out="$(cryptsetup luksHeaderRestore --batch-mode --header-backup-file "$file" "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=restore-header device=$resolved file=$file"
        return 1
      fi
      command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
      if [ "$(storage_luks_uuid "$resolved")" != "$uuid_hdr" ]; then
        echo "ASTRA-LUKS: FAIL action=restore-header device=$resolved file=$file verify_failed uuid_mismatch"
        return 1
      fi
      if [ "$(storage_luks_keyslot_count_of "$resolved")" != "$slots_hdr" ]; then
        echo "ASTRA-LUKS: FAIL action=restore-header device=$resolved file=$file verify_failed keyslot_count_mismatch"
        return 1
      fi
      echo "ASTRA-LUKS: PASS action=restore-header device=$resolved file=$file uuid=$uuid_hdr keyslots=$slots_hdr"
      return 0
      ;;
    -h|--help|help)
      echo "Usage: astra-ctl storage luks <status|diagnose [DEVICE]|dump DEVICE|format DEVICE --key-file FILE --yes|open DEVICE NAME --key-file FILE|close NAME|add-key DEVICE --key-file OLD --new-key-file NEW [--slot N] --yes|change-key DEVICE --key-file OLD --new-key-file NEW [--slot N] --yes|kill-slot DEVICE --slot N --key-file REMAINING_KEY --yes|backup-header DEVICE [--file PATH] [--force] --yes|verify-header DEVICE --file HEADER|restore-header DEVICE --file HEADER [--force] --yes>"
      return 0
      ;;
    *)
      echo "astra-ctl storage luks: unknown subcommand '$sub'" >&2
      return 2
      ;;
  esac
}

# ---------------------------------------------------------------- RAID

storage_raid_status() {
  local arrays=0 mdadm_note="unavailable (mdadm is not installed; RAID diagnostics are read-only)" summary line health
  echo "RAID status (read-only diagnostics)"
  if [ -r /proc/mdstat ]; then
    arrays="$(awk '/^md[0-9]+[[:space:]]*:/ { n++ } END { print n + 0 }' /proc/mdstat)"
    echo "Kernel software RAID state (/proc/mdstat):"
    sed 's/^/  /' /proc/mdstat
    summary="$(core_mdstat_summary < /proc/mdstat)"
    if [ -n "$summary" ]; then
      echo "Array health summary:"
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        health="${line##*health=}"
        printf '  %s\n' "$line"
        if [ "$health" = "degraded" ] || [ "$health" = "inactive" ]; then
          echo "  WARN array ${line%% *} health=$health (run 'astra-ctl storage raid diagnose' for guidance)"
        fi
      done <<< "$summary"
    fi
  else
    echo "  /proc/mdstat unavailable"
  fi
  if command -v mdadm >/dev/null 2>&1; then
    mdadm_note="available (mdadm)"
    echo "mdadm --detail --scan:"
    mdadm --detail --scan 2>&1 | sed 's/^/  /' || true
  fi
  echo "RAID block devices from lsblk:"
  lsblk -nrpo NAME,PATH,SIZE,TYPE,FSTYPE,LABEL,UUID,MOUNTPOINTS 2>/dev/null \
    | awk '$4 ~ /^raid/ { print "  " $0 }' || true
  echo "RAID management tools: $mdadm_note"
  echo "RAID-STATUS: PASS mode=diagnostic arrays=$arrays"
  return 0
}

storage_raid_resolve_array() {
  local input="${1:-}" name
  case "$input" in
    /dev/md[0-9]*) name="${input#/dev/}" ;;
    md[0-9]*) name="$input" ;;
    *) return 1 ;;
  esac
  [[ "$name" =~ ^md[0-9]+$ ]] || return 1
  printf '/dev/%s\n' "$name"
}

storage_raid_is_active() {
  local array="$1" name
  name="${array#/dev/}"
  [ -r /proc/mdstat ] && awk -v n="$name" '$1 == n && $2 == ":" { found = 1 } END { exit !found }' /proc/mdstat
}

storage_raid_member_field() {
  local dev="$1" key="$2"
  mdadm --examine "$dev" 2>/dev/null | awk -v k="$key" -F: '
    $0 ~ ("^[[:space:]]*" k "[[:space:]]*:") {
      sub(/^[^:]*:[[:space:]]*/, "", $0)
      sub(/[[:space:]]+$/, "", $0)
      print
      exit
    }'
}

storage_raid_member_uuid() {
  storage_raid_member_field "$1" "Array UUID" | tr -d '[:space:]'
}

storage_raid_diagnose() {
  local summary line name state level members status health arrays=0 degraded=0 inactive=0 members_avail=0 path fstype
  echo "RAID diagnostics (read-only)"
  if [ -r /proc/mdstat ]; then
    summary="$(core_mdstat_summary < /proc/mdstat)"
  else
    echo "FAIL /proc/mdstat is unavailable"
    echo "RAID-DIAGNOSE: FAIL reason=no_mdstat"
    return 1
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    name="$(printf '%s\n' "$line" | awk '{print $1}')"
    state="$(printf '%s\n' "$line" | sed -n 's/.* state=\([^ ]*\).*/\1/p')"
    level="$(printf '%s\n' "$line" | sed -n 's/.* level=\([^ ]*\).*/\1/p')"
    members="$(printf '%s\n' "$line" | sed -n 's/.* members=\([^ ]*\).*/\1/p')"
    status="$(printf '%s\n' "$line" | sed -n 's/.* status=\([^ ]*\).*/\1/p')"
    health="${line##*health=}"
    arrays=$((arrays + 1))
    echo "ARRAY name=$name state=$state level=$level members=$members status=$status health=$health"
    case "$status" in
      *_*)
        echo "INFO failed_member_slots=$name status=$status: member slot marked '_' is missing or failed; identify it with 'mdadm --detail /dev/$name' and reattach/replace only the failed member"
        ;;
    esac
    case "$health" in
      degraded) degraded=$((degraded + 1)) ;;
      inactive) inactive=$((inactive + 1)) ;;
    esac
  done <<< "$summary"
  echo "RAID members visible to the kernel (lsblk linux_raid_member):"
  while read -r path fstype; do
    [ -n "$path" ] || continue
    [ "$fstype" = "linux_raid_member" ] || continue
    members_avail=$((members_avail + 1))
    echo "  MEMBER device=$path fstype=$fstype"
  done < <(lsblk -nrpo PATH,FSTYPE 2>/dev/null | awk 'NF >= 2 && $2 == "linux_raid_member" { print $1, $2 }')
  if [ -r /etc/mdadm/mdadm.conf ] && grep -q '^# BEGIN ASTRA MANAGED ARRAYS$' /etc/mdadm/mdadm.conf; then
    while IFS= read -r path; do
      [ -n "$path" ] || continue
      if ! storage_raid_is_active "$path"; then
        echo "WARN configured array $path is listed in the Astra managed RAID block but is not active; check /run/astra-raid-assemble.log for missing members before assembling"
      fi
    done < <(awk '/^# BEGIN ASTRA MANAGED ARRAYS$/{inb=1;next} /^# END ASTRA MANAGED ARRAYS$/{inb=0} inb && $1 == "ARRAY" {print $2}' /etc/mdadm/mdadm.conf 2>/dev/null)
  fi
  if [ -r /proc/mdstat ] && grep -qE 'resync=|recovery=|reshape=' /proc/mdstat; then
    echo "INFO rebuild/resync is in progress; progress is shown above in /proc/mdstat"
    sed -n '/resync=\|recovery=\|reshape=/p' /proc/mdstat | sed 's/^/  /'
  fi
  echo "Recovery guidance:"
  echo "  - Identify members and metadata with 'astra-ctl storage raid members DEVICE' (mdadm --examine, read-only)."
  echo "  - A degraded array is running without all members; reattach the missing disk and inspect with mdadm --detail /dev/mdN before replacing a member."
  echo "  - Explicit assembly: 'astra-ctl storage raid assemble /dev/mdN --uuid UUID --members DEV1,DEV2 --yes' (add --degraded only when a member is unavailable)."
  echo "  - Never stop a mounted array or one hosting LVM/LUKS; check 'astra-ctl storage raid status' and stop only idle arrays with 'raid stop /dev/mdN --yes'."
  echo "  - During rebuild, avoid stopping the array; /proc/mdstat shows the progress and failed members are marked (F)."
  if [ "$degraded" -gt 0 ] || [ "$inactive" -gt 0 ]; then
    echo "INFO degraded_or_inactive_arrays=$((degraded + inactive))"
  fi
  echo "RAID-DIAGNOSE: PASS arrays=$arrays degraded=$degraded inactive=$inactive visible_members=$members_avail"
  return 0
}

# ---------------------------------------------------------------- account recovery

accountdb_shadow_gid() {
  local gid
  gid="$(awk -F: '$1 == "shadow" { print $3; exit }' /etc/group 2>/dev/null || true)"
  printf '%s\n' "${gid:-0}"
}

accountdb_validate_current_metadata() {
  local shadow_gid st uid gid mode kind file spec
  shadow_gid="$(accountdb_shadow_gid)"
  for spec in passwd:/etc/passwd group:/etc/group shadow:/etc/shadow gshadow:/etc/gshadow; do
    kind="${spec%%:*}"
    file="${spec#*:}"
    if [ "$kind" = "gshadow" ] && [ ! -e "$file" ]; then
      continue
    fi
    if [ ! -f "$file" ] || [ -L "$file" ]; then
      echo "FAIL $file is missing or not a regular file"
      continue
    fi
    st="$(stat -c '%u %g %a' "$file" 2>/dev/null || true)"
    read -r uid gid mode <<< "$st" || true
    core_account_metadata_audit "$kind" "$uid" "$gid" "$mode" "$shadow_gid"
  done
}

accountdb_validate_backup_dir() {
  local dir="$1" shadow_gid st uid gid mode f manifest="$1/checksums.sha256" entries
  [ -d "$dir" ] && [ ! -L "$dir" ] || { echo "FAIL backup is not a directory: $dir"; return 0; }
  st="$(stat -c '%u %a' "$dir" 2>/dev/null || true)"
  read -r uid mode <<< "$st" || true
  [ "$uid" = "0" ] || echo "FAIL backup directory is not owned by root (uid ${uid:-unknown})"
  if ! core_mode_private "${mode:-}"; then
    echo "FAIL backup directory is accessible by group/other (mode ${mode:-unknown})"
  fi
  for f in passwd group shadow; do
    if [ ! -f "$dir/$f" ] || [ -L "$dir/$f" ]; then
      echo "FAIL backup file is missing or not a regular file: $f"
      continue
    fi
    st="$(stat -c '%u %a' "$dir/$f" 2>/dev/null || true)"
    read -r uid mode <<< "$st" || true
    [ "$uid" = "0" ] || echo "FAIL backup file $f is not owned by root"
    if ! core_mode_private "${mode:-}"; then
      echo "FAIL backup file $f is accessible by group/other (mode ${mode:-unknown})"
    fi
  done
  if [ -e "$dir/gshadow" ]; then
    if [ ! -f "$dir/gshadow" ] || [ -L "$dir/gshadow" ]; then
      echo "FAIL backup file is missing or not a regular file: gshadow"
    else
      st="$(stat -c '%u %a' "$dir/gshadow" 2>/dev/null || true)"
      read -r uid mode <<< "$st" || true
      [ "$uid" = "0" ] || echo "FAIL backup file gshadow is not owned by root"
      if ! core_mode_private "${mode:-}"; then
        echo "FAIL backup file gshadow is accessible by group/other (mode ${mode:-unknown})"
      fi
    fi
  fi
  if [ ! -f "$manifest" ] || [ -L "$manifest" ]; then
    echo "FAIL backup checksum manifest is missing: checksums.sha256"
    return 0
  fi
  st="$(stat -c '%u %a' "$manifest" 2>/dev/null || true)"
  read -r uid mode <<< "$st" || true
  [ "$uid" = "0" ] || echo "FAIL backup checksum manifest is not owned by root"
  if ! core_mode_private "${mode:-}"; then
    echo "FAIL backup checksum manifest is accessible by group/other"
  fi
  for f in passwd group shadow; do
    grep -Eq "^[0-9a-f]{64}  $f$" "$manifest" || echo "FAIL backup checksum manifest lacks an entry for $f"
  done
  if ! awk 'NF == 2 && $2 !~ /^(passwd|group|shadow|gshadow)$/ { exit 1 }' "$manifest"; then
    echo "FAIL backup checksum manifest lists unexpected files"
  fi
  if ! ( cd "$dir" && sha256sum -c checksums.sha256 >/dev/null 2>&1 ); then
    echo "FAIL backup checksum verification failed (backup may be corrupted or modified)"
  fi
  entries="$(core_userdb_audit "$dir/passwd" "$dir/group" "$dir/shadow" 2>/dev/null || true)"
  if [ -n "$entries" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] && case "$f" in WARN\ *) : ;; *) echo "$f" ;; esac
    done <<< "$entries"
  fi
}

accountdb_create_backup_raw() {
  local label="${1:-}" validate_meta="${2:-0}" dir backup ts f st uid mode shadow_gid issues
  local files="passwd group shadow"
  if [ "$validate_meta" = "1" ]; then
    issues="$(accountdb_validate_current_metadata)"
    if [ "$(storage_fail_count "$issues")" -gt 0 ]; then
      printf '%s\n' "$issues" >&2
      return 1
    fi
  fi
  install -d -m 0700 "$ACCOUNT_BACKUP_DIR" 2>/dev/null || return 1
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  dir="$(mktemp -d "$ACCOUNT_BACKUP_DIR/backup.${ts}.XXXXXX" 2>/dev/null)" || return 1
  chmod 0700 "$dir" 2>/dev/null || true
  for f in $files; do
    if [ ! -f "/etc/$f" ] || [ -L "/etc/$f" ]; then
      echo "FAIL account database file missing or not regular: /etc/$f" >&2
      rm -rf "$dir"
      return 1
    fi
    cat "/etc/$f" > "$dir/$f" 2>/dev/null || { rm -rf "$dir"; return 1; }
    chmod 0600 "$dir/$f" 2>/dev/null || true
  done
  if [ -f /etc/gshadow ] && [ ! -L /etc/gshadow ]; then
    cat /etc/gshadow > "$dir/gshadow" 2>/dev/null || { rm -rf "$dir"; return 1; }
    chmod 0600 "$dir/gshadow" 2>/dev/null || true
    files="$files gshadow"
  fi
  if ! ( cd "$dir" && sha256sum $files > checksums.sha256 ); then
    rm -rf "$dir"
    return 1
  fi
  chmod 0600 "$dir/checksums.sha256" 2>/dev/null || true
  printf '%s\n' "$label" > "$dir/label"
  chmod 0600 "$dir/label" 2>/dev/null || true
  if ln -s "$(basename "$dir")" "$ACCOUNT_BACKUP_DIR/.latest.$$" 2>/dev/null; then
    mv -Tf "$ACCOUNT_BACKUP_DIR/.latest.$$" "$ACCOUNT_BACKUP_DIR/latest" 2>/dev/null || true
  fi
  printf '%s\n' "$dir"
  return 0
}

accountdb_install_file() {
  local src="$1" target="$2" kind="$3" shadow_gid="${4:-0}" dir tmp
  dir="$(dirname -- "$target")"
  tmp="$(mktemp "$dir/.astra-account.XXXXXX" 2>/dev/null)" || return 1
  if ! cat "$src" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  case "$kind" in
    passwd|group) chown 0:0 "$tmp" 2>/dev/null || true; chmod 0644 "$tmp" 2>/dev/null || true ;;
    shadow|gshadow) chown "0:$shadow_gid" "$tmp" 2>/dev/null || chown 0:0 "$tmp" 2>/dev/null || true; chmod 0640 "$tmp" 2>/dev/null || true ;;
  esac
  mv -f "$tmp" "$target" 2>/dev/null || { rm -f "$tmp"; return 1; }
  return 0
}

accountdb_restore_from_dir() {
  local src="$1" shadow_gid="$2" f rc=0
  for f in passwd group shadow gshadow; do
    if [ -f "$src/$f" ]; then
      accountdb_install_file "$src/$f" "/etc/$f" "$f" "$shadow_gid" || rc=1
    fi
  done
  return "$rc"
}

user_account_backup() {
  local label="" backup content_issues failures
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --label) [ "$#" -ge 2 ] || { echo "astra-ctl user backup: --label requires a value" >&2; return 2; }; label="$2"; shift ;;
      -*) echo "astra-ctl user backup: unknown option '$1'" >&2; return 2 ;;
      *) echo "astra-ctl user backup: unexpected argument '$1'" >&2; return 2 ;;
    esac
    shift
  done
  user_require_root || return 1
  core_available || { echo "astra-ctl user backup: core helper library is missing" >&2; return 1; }
  case "$label" in *$'\n'*|*$'\r'*) echo "astra-ctl user backup: label must be single-line" >&2; return 2 ;; esac
  backup="$(accountdb_create_backup_raw "$label" 1)" || {
    echo "ASTRA-USER-BACKUP: FAIL backup_failed"
    return 1
  }
  content_issues="$(core_userdb_audit /etc/passwd /etc/group /etc/shadow 2>/dev/null || true)"
  failures="$(storage_fail_count "$content_issues")"
  if [ "$failures" -gt 0 ]; then
    echo "WARN current account database has consistency failures; backup stored as-is:"
    printf '%s\n' "$content_issues" | sed 's/^/  /'
  fi
  echo "USER-BACKUP: PASS backup=$backup"
  return 0
}

user_account_backups() {
  user_require_root || return 1
  echo "Account database backups ($ACCOUNT_BACKUP_DIR):"
  if [ ! -d "$ACCOUNT_BACKUP_DIR" ]; then
    echo "  (none)"
    return 0
  fi
  local dir label found=0
  while IFS= read -r dir; do
    [ -d "$dir" ] || continue
    found=1
    label="$(cat "$dir/label" 2>/dev/null || true)"
    echo "  BACKUP path=$dir label=${label:-none}"
  done < <(find "$ACCOUNT_BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'backup.*' 2>/dev/null | sort)
  [ "$found" -eq 1 ] || echo "  (none)"
  return 0
}

user_account_restore() {
  local backup_arg="" yes=0 force=0 backup issues failures content_issues current_valid=1 differs=0
  local f safety tmp_passwd="" tmp_group="" tmp_shadow="" tmp_gshadow="" shadow_gid rc=0 tmp="" pair=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --backup) [ "$#" -ge 2 ] || { echo "astra-ctl user restore: --backup requires a path" >&2; return 2; }; backup_arg="$2"; shift ;;
      --yes) yes=1 ;;
      --force) force=1 ;;
      -*) echo "astra-ctl user restore: unknown option '$1'" >&2; return 2 ;;
      *) echo "astra-ctl user restore: unexpected argument '$1'" >&2; return 2 ;;
    esac
    shift
  done
  user_require_root || return 1
  core_available || { echo "astra-ctl user restore: core helper library is missing" >&2; return 1; }
  if [ -z "$backup_arg" ]; then
    echo "astra-ctl user restore: --backup PATH|latest required" >&2
    return 2
  fi
  if [ "$backup_arg" = "latest" ]; then
    backup="$(readlink -f -- "$ACCOUNT_BACKUP_DIR/latest" 2>/dev/null || true)"
  else
    backup="$(readlink -f -- "$backup_arg" 2>/dev/null || true)"
  fi
  if [ -z "$backup" ] || [ ! -d "$backup" ]; then
    echo "FAIL account database backup not found: $backup_arg"
    echo "No valid backup was found and /etc/passwd, /etc/group and /etc/shadow were not modified."
    echo "Safe manual recovery path: repair only the malformed entry by hand (for example on the live"
    echo "medium or in the GRUB single-user shell), keep existing UID/GID values and file ownership"
    echo "(passwd/group root:root 0644; shadow/gshadow root:shadow 0640), then run 'astra-ctl user check'"
    echo "and create a new backup with 'astra-ctl user backup --label recovered'."
    return 1
  fi
  issues="$(accountdb_validate_backup_dir "$backup")"
  failures="$(storage_fail_count "$issues")"
  if [ "$failures" -gt 0 ]; then
    printf '%s\n' "$issues"
    echo "The current account database was not modified."
    echo "Safe manual recovery path: edit only the broken entry in /etc/passwd, /etc/group or /etc/shadow"
    echo "(preserving UID/GID values and ownership/permissions), validate with 'astra-ctl user check',"
    echo "then create a fresh backup with 'astra-ctl user backup --label recovered'."
    echo "ASTRA-USER-RESTORE: FAIL backup=$backup validation_failed"
    return 1
  fi
  content_issues="$(core_userdb_audit "$backup/passwd" "$backup/group" "$backup/shadow" 2>/dev/null || true)"
  failures="$(storage_fail_count "$content_issues")"
  if [ "$failures" -gt 0 ]; then
    printf '%s\n' "$content_issues"
    echo "ASTRA-USER-RESTORE: FAIL backup=$backup content_validation_failed"
    return 1
  fi
  content_issues="$(core_userdb_audit /etc/passwd /etc/group /etc/shadow 2>/dev/null || true)"
  if [ "$(storage_fail_count "$content_issues")" -gt 0 ]; then
    current_valid=0
  fi
  if [ "$(storage_fail_count "$(accountdb_validate_current_metadata)")" -gt 0 ]; then
    current_valid=0
  fi
  for f in passwd group shadow gshadow; do
    [ -f "$backup/$f" ] || continue
    if [ ! -f "/etc/$f" ] || ! cmp -s "$backup/$f" "/etc/$f"; then
      differs=1
    fi
  done
  if [ "$current_valid" -eq 1 ] && [ "$differs" -eq 0 ]; then
    echo "ASTRA-USER-RESTORE: PASS backup=$backup already-matches"
    return 0
  fi
  if [ "$current_valid" -eq 1 ] && [ "$differs" -eq 1 ] && [ "$force" -eq 0 ]; then
    echo "FAIL current account database is valid and differs from backup; use --force to replace it deliberately"
    echo "ASTRA-USER-RESTORE: FAIL backup=$backup current_valid_and_differs"
    return 1
  fi
  echo "ASTRA-USER-RESTORE: preview backup=$backup current_valid=$current_valid differs=$differs force=$force"
  storage_confirm "$yes" "Restore account database files (passwd/group/shadow) from $backup?" || return 1
  safety="$(accountdb_create_backup_raw "pre-restore" 0)" || {
    echo "FAIL cannot create pre-restore safety backup"
    return 1
  }
  if [ ! -e /etc/.pwd.lock ]; then
    ( umask 077; : > /etc/.pwd.lock ) 2>/dev/null || true
  fi
  exec 9>>/etc/.pwd.lock
  if ! flock -x 9 2>/dev/null; then
    exec 9>&-
    echo "FAIL cannot acquire /etc/.pwd.lock"
    return 1
  fi
  shadow_gid="$(accountdb_shadow_gid)"
  cleanup_temps() {
    rm -f "$tmp_passwd" "$tmp_group" "$tmp_shadow" "$tmp_gshadow" 2>/dev/null || true
  }
  tmp_passwd="$(mktemp /etc/.astra-passwd.XXXXXX 2>/dev/null)" || { exec 9>&-; echo "FAIL cannot create temporary passwd"; return 1; }
  tmp_group="$(mktemp /etc/.astra-group.XXXXXX 2>/dev/null)" || { cleanup_temps; exec 9>&-; echo "FAIL cannot create temporary group"; return 1; }
  tmp_shadow="$(mktemp /etc/.astra-shadow.XXXXXX 2>/dev/null)" || { cleanup_temps; exec 9>&-; echo "FAIL cannot create temporary shadow"; return 1; }
  cat "$backup/passwd" > "$tmp_passwd" && cat "$backup/group" > "$tmp_group" && cat "$backup/shadow" > "$tmp_shadow" || {
    cleanup_temps; exec 9>&-; echo "FAIL cannot stage backup files"; return 1
  }
  chown 0:0 "$tmp_passwd" "$tmp_group" 2>/dev/null || true
  chmod 0644 "$tmp_passwd" "$tmp_group" 2>/dev/null || true
  chown "0:$shadow_gid" "$tmp_shadow" 2>/dev/null || chown 0:0 "$tmp_shadow" 2>/dev/null || true
  chmod 0640 "$tmp_shadow" 2>/dev/null || true
  if [ -f "$backup/gshadow" ]; then
    tmp_gshadow="$(mktemp /etc/.astra-gshadow.XXXXXX 2>/dev/null)" || { cleanup_temps; exec 9>&-; echo "FAIL cannot create temporary gshadow"; return 1; }
    cat "$backup/gshadow" > "$tmp_gshadow" || { cleanup_temps; exec 9>&-; echo "FAIL cannot stage gshadow"; return 1; }
    chown "0:$shadow_gid" "$tmp_gshadow" 2>/dev/null || chown 0:0 "$tmp_gshadow" 2>/dev/null || true
    chmod 0640 "$tmp_gshadow" 2>/dev/null || true
  fi
  content_issues="$(core_userdb_audit "$tmp_passwd" "$tmp_group" "$tmp_shadow" 2>/dev/null || true)"
  if [ "$(storage_fail_count "$content_issues")" -gt 0 ]; then
    printf '%s\n' "$content_issues"
    cleanup_temps
    exec 9>&-
    echo "ASTRA-USER-RESTORE: FAIL backup=$backup staged_validation_failed"
    return 1
  fi
  for pair in "passwd:$tmp_passwd" "group:$tmp_group" "shadow:$tmp_shadow" "gshadow:$tmp_gshadow"; do
    f="${pair%%:*}"
    tmp="${pair#*:}"
    [ -n "$tmp" ] || continue
    mv -f "$tmp" "/etc/$f" 2>/dev/null || rc=1
  done
  cleanup_temps
  if [ "$rc" -ne 0 ]; then
    accountdb_restore_from_dir "$safety" "$shadow_gid" || true
    exec 9>&-
    echo "ASTRA-USER-RESTORE: FAIL backup=$backup replace_failed rolled_back_to=$safety"
    return 1
  fi
  issues="$(accountdb_validate_current_metadata)"
  content_issues="$(core_userdb_audit /etc/passwd /etc/group /etc/shadow 2>/dev/null || true)"
  if [ "$(storage_fail_count "$issues")" -gt 0 ] || [ "$(storage_fail_count "$content_issues")" -gt 0 ]; then
    printf '%s\n' "$issues" "$content_issues"
    accountdb_restore_from_dir "$safety" "$shadow_gid" || true
    exec 9>&-
    echo "ASTRA-USER-RESTORE: FAIL backup=$backup post_restore_validation_failed rolled_back_to=$safety"
    return 1
  fi
  for f in passwd group shadow; do
    cmp -s "$backup/$f" "/etc/$f" || {
      accountdb_restore_from_dir "$safety" "$shadow_gid" || true
      exec 9>&-
      echo "ASTRA-USER-RESTORE: FAIL backup=$backup content_verify_failed rolled_back_to=$safety"
      return 1
    }
  done
  exec 9>&-
  echo "ASTRA-USER-RESTORE: PASS backup=$backup safety_backup=$safety"
  return 0
}

astra_user_account_recovery() {
  local sub="${1:-}" 
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    backup) user_account_backup "$@" ;;
    backups) user_account_backups "$@" ;;
    restore) user_account_restore "$@" ;;
    *)
      echo "astra-ctl user: unknown recovery subcommand '$sub'" >&2
      return 2
      ;;
  esac
}

storage_cli() {
  local sub="${1:-status}"
  [ "$#" -gt 0 ] && shift || true
  if ! core_available; then
    echo "astra-ctl storage: core helper library is missing ($CORE_LIB)" >&2
    return 1
  fi
  case "$sub" in
    status|check) storage_cmd_status "$@" ;;
    fstab) storage_cmd_fstab "$@" ;;
    fsck) storage_cmd_fsck "$@" ;;
    mkfs) storage_cmd_mkfs "$@" ;;
    swap) storage_cmd_swap "$@" ;;
    partition|partitions) storage_cmd_partition "$@" ;;
    lvm) storage_cmd_lvm "$@" ;;
    luks) storage_cmd_luks "$@" ;;
    raid) storage_cmd_raid "$@" ;;
    recover) storage_cmd_recover "$@" ;;
    -h|--help|help) storage_usage ;;
    *) echo "astra-ctl storage: unknown subcommand '$sub'" >&2; storage_usage >&2; return 2 ;;
  esac
}

storage_raid_config_validate() {
  local conf="${1:-/etc/mdadm/mdadm.conf}" line array uuid token inblock=0 begin=0 end=0 count=0
  if [ ! -f "$conf" ] || [ ! -r "$conf" ]; then
    echo "ASTRA-RAID-CONFIG: FAIL mdadm configuration is missing or unreadable: $conf"
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '# BEGIN ASTRA MANAGED ARRAYS')
        if [ "$inblock" -eq 1 ]; then echo "ASTRA-RAID-CONFIG: FAIL nested ASTRA managed RAID block in $conf"; return 1; fi
        inblock=1
        begin=$((begin + 1))
        continue
        ;;
      '# END ASTRA MANAGED ARRAYS')
        if [ "$inblock" -ne 1 ]; then echo "ASTRA-RAID-CONFIG: FAIL unmatched ASTRA managed RAID block end in $conf"; return 1; fi
        inblock=0
        end=$((end + 1))
        continue
        ;;
    esac
    if [ "$inblock" -eq 1 ]; then
      case "$line" in ''|'#'*) continue ;; esac
      # shellcheck disable=SC2086
      set -- $line
      [ "${1:-}" = "ARRAY" ] || { echo "ASTRA-RAID-CONFIG: FAIL invalid entry inside Astra RAID block: $line"; return 1; }
      array="${2:-}"
      if ! [[ "$array" =~ ^/dev/md[0-9]+$ ]]; then
        echo "ASTRA-RAID-CONFIG: FAIL invalid RAID array path in Astra block: ${array:-missing}"
        return 1
      fi
      shift 2 || true
      uuid=""
      for token in "$@"; do
        case "$token" in
          UUID=*) uuid="${token#UUID=}" ;;
        esac
      done
      if ! [[ "$uuid" =~ ^[0-9A-Fa-f]{8}(:[0-9A-Fa-f]{8}){3}$ ]]; then
        echo "ASTRA-RAID-CONFIG: FAIL invalid or missing RAID UUID for $array: ${uuid:-none}"
        return 1
      fi
      count=$((count + 1))
    fi
  done < "$conf"
  if [ "$inblock" -ne 0 ]; then
    echo "ASTRA-RAID-CONFIG: FAIL unterminated ASTRA managed RAID block in $conf"
    return 1
  fi
  if [ "$begin" -ne "$end" ]; then
    echo "ASTRA-RAID-CONFIG: FAIL mismatched ASTRA managed RAID block markers in $conf"
    return 1
  fi
  echo "ASTRA-RAID-CONFIG: PASS action=validate file=$conf arrays=$count"
  return 0
}

storage_raid_save_config() {
  local yes=0 conf="/etc/mdadm/mdadm.conf" backup tmp entries="" arrays=0 name array uuid
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      -*) echo "astra-ctl storage raid save-config: unknown option '$1'" >&2; return 2 ;;
      *) echo "astra-ctl storage raid save-config: unexpected argument '$1'" >&2; return 2 ;;
    esac
    shift
  done
  storage_require_root || return 1
  command -v mdadm >/dev/null 2>&1 || { echo "ASTRA-RAID-CONFIG: FAIL mdadm is not installed" >&2; return 1; }
  [ -r /proc/mdstat ] || { echo "ASTRA-RAID-CONFIG: FAIL /proc/mdstat is unavailable"; return 1; }
  while read -r name; do
    [ -n "$name" ] || continue
    array="/dev/$name"
    uuid="$(mdadm --detail "$array" 2>/dev/null | awk '/^[[:space:]]*UUID[[:space:]]*:/ { sub(/^[^:]*:[[:space:]]*/, ""); gsub(/[[:space:]]/, ""); print; exit }')"
    if ! [[ "$uuid" =~ ^[0-9A-Fa-f]{8}(:[0-9A-Fa-f]{8}){3}$ ]]; then
      echo "ASTRA-RAID-CONFIG: FAIL cannot read a valid RAID UUID for active array $array (got '${uuid:-none}')"
      return 1
    fi
    entries="${entries}ARRAY $array metadata=1.2 UUID=$uuid"$'\n'
    arrays=$((arrays + 1))
  done < <(awk '/^md[0-9]+[[:space:]]*:/ { print $1 }' /proc/mdstat)
  if [ "$arrays" -eq 0 ]; then
    echo "ASTRA-RAID-CONFIG: FAIL no active RAID arrays are present to save"
    return 1
  fi
  echo "ASTRA-RAID-CONFIG: preview action=save file=$conf arrays=$arrays"
  printf '%s' "$entries" | sed 's/^/  /'
  storage_confirm "$yes" "Write active RAID array definitions into the Astra managed block of $conf and enable boot assembly?" || return 1
  install -d -m 0755 "$(dirname "$conf")" || return 1
  [ -e "$conf" ] || : > "$conf"
  backup="$conf.astra-backup.$(date -u +%Y%m%dT%H%M%SZ)"
  cp -a "$conf" "$backup" 2>/dev/null || { echo "ASTRA-RAID-CONFIG: FAIL cannot create backup $backup"; return 1; }
  tmp="$(mktemp "$(dirname "$conf")/.mdadm.conf.XXXXXX")" || return 1
  awk '
    /^# BEGIN ASTRA MANAGED ARRAYS$/ { skip = 1; next }
    /^# END ASTRA MANAGED ARRAYS$/ { skip = 0; next }
    !skip { print }
  ' "$conf" > "$tmp" || { rm -f "$tmp"; return 1; }
  if [ -s "$tmp" ] && [ -n "$(tail -c 1 "$tmp" 2>/dev/null || true)" ]; then
    printf '\n' >> "$tmp"
  fi
  {
    echo "# BEGIN ASTRA MANAGED ARRAYS"
    printf '%s' "$entries"
    echo "# END ASTRA MANAGED ARRAYS"
  } >> "$tmp"
  chmod 0644 "$tmp" || { rm -f "$tmp"; return 1; }
  if ! mv -f "$tmp" "$conf"; then
    rm -f "$tmp"
    echo "ASTRA-RAID-CONFIG: FAIL cannot replace $conf"
    return 1
  fi
  if ! storage_raid_config_validate "$conf" >/dev/null; then
    cp -a "$backup" "$conf" 2>/dev/null || true
    echo "ASTRA-RAID-CONFIG: FAIL generated mdadm configuration did not validate; original restored from $backup"
    return 1
  fi
  echo "ASTRA-RAID-CONFIG: PASS action=save file=$conf arrays=$arrays backup=$backup"
  return 0
}

storage_cmd_raid() {
  local sub="${1:-status}"
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    status) storage_raid_status ;;
    diagnose) storage_raid_diagnose ;;
    detail)
      local array="" resolved
      if [ "$#" -ne 1 ]; then echo "astra-ctl storage raid detail: ARRAY (mdN or /dev/mdN) required" >&2; return 2; fi
      command -v mdadm >/dev/null 2>&1 || { echo "FAIL mdadm is not installed"; return 1; }
      resolved="$(storage_raid_resolve_array "$1")" || { echo "FAIL invalid RAID array name '$1' (expected mdN or /dev/mdN)" >&2; return 2; }
      storage_raid_is_active "$resolved" || { echo "FAIL RAID array is not active: $resolved"; return 1; }
      echo "RAID array detail: $resolved"
      mdadm --detail "$resolved" 2>&1 | sed 's/^/  /'
      echo "ASTRA-RAID: PASS action=detail array=$resolved"
      return 0
      ;;
    members)
      local dev="" resolved uuid name level ndev role state
      if [ "$#" -ne 1 ]; then echo "astra-ctl storage raid members: DEVICE required" >&2; return 2; fi
      command -v mdadm >/dev/null 2>&1 || { echo "FAIL mdadm is not installed"; return 1; }
      resolved="$(storage_resolve_block "$1")" || return 1
      if [ "$(storage_blkid_type "$resolved")" != "linux_raid_member" ] && ! mdadm --examine "$resolved" >/dev/null 2>&1; then
        echo "FAIL $resolved is not a Linux software RAID member"
        return 1
      fi
      if ! mdadm --examine "$resolved" >/dev/null 2>&1; then
        echo "FAIL mdadm cannot read RAID member metadata on $resolved"
        return 1
      fi
      uuid="$(storage_raid_member_uuid "$resolved")"
      name="$(storage_raid_member_field "$resolved" "Name")"
      level="$(storage_raid_member_field "$resolved" "Raid Level")"
      ndev="$(storage_raid_member_field "$resolved" "Raid Devices")"
      role="$(storage_raid_member_field "$resolved" "Device Role")"
      state="$(storage_raid_member_field "$resolved" "Array State")"
      echo "RAID member: $resolved"
      echo "  array_uuid=${uuid:-unknown} name=${name:-unknown} level=${level:-unknown} raid_devices=${ndev:-unknown} role=${role:-unknown} array_state=${state:-unknown}"
      echo "  holder=$(storage_block_holders "$resolved" | tr '\n' ' ')"
      [ -n "$uuid" ] || { echo "ASTRA-RAID: FAIL action=members device=$resolved reason=no_uuid"; return 1; }
      echo "ASTRA-RAID: PASS action=members device=$resolved array_uuid=$uuid level=${level:-unknown} role=${role:-unknown}"
      return 0
      ;;
    assemble)
      local array_arg="" uuid="" members_arg="" degraded=0 yes=0 resolved array_parts
      local member resolved_member role holders level ndev count=0 out muuid
      local -a members=() resolved_members=()
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --uuid) [ "$#" -ge 2 ] || { echo "astra-ctl storage raid assemble: --uuid requires a value" >&2; return 2; }; uuid="$2"; shift ;;
          --members) [ "$#" -ge 2 ] || { echo "astra-ctl storage raid assemble: --members requires a device list" >&2; return 2; }; members_arg="$2"; shift ;;
          --degraded) degraded=1 ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage raid assemble: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$array_arg" ]; then echo "astra-ctl storage raid assemble: unexpected argument '$1'" >&2; return 2; fi; array_arg="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v mdadm >/dev/null 2>&1 || { echo "FAIL mdadm is not installed" >&2; return 1; }
      if [ -z "$array_arg" ] || [ -z "$uuid" ] || [ -z "$members_arg" ]; then
        echo "astra-ctl storage raid assemble: /dev/mdN --uuid UUID --members DEV1,DEV2 [--degraded] --yes required" >&2
        return 2
      fi
      [[ "$uuid" =~ ^[0-9A-Fa-f]{8}(:[0-9A-Fa-f]{8}){3}$ ]] || { echo "FAIL invalid RAID array UUID '$uuid' (expected xxxxxxxx:xxxxxxxx:xxxxxxxx:xxxxxxxx)" >&2; return 2; }
      resolved="$(storage_raid_resolve_array "$array_arg")" || { echo "FAIL invalid RAID array device '$array_arg' (expected /dev/mdN)" >&2; return 2; }
      if storage_raid_is_active "$resolved"; then echo "FAIL RAID array is already active: $resolved"; return 1; fi
      if mdadm --detail --scan 2>/dev/null | grep -qiF "$uuid"; then
        echo "FAIL an active RAID array already uses UUID $uuid; stop it or inspect with 'astra-ctl storage raid status'"
        return 1
      fi
      IFS=',' read -r -a array_parts <<< "$members_arg"
      for member in "${array_parts[@]}"; do
        [ -n "$member" ] || continue
        resolved_member="$(storage_resolve_block "$member")" || return 1
        if [ "$(storage_blkid_type "$resolved_member")" != "linux_raid_member" ] && ! mdadm --examine "$resolved_member" >/dev/null 2>&1; then
          echo "FAIL $resolved_member is not a Linux software RAID member"
          return 1
        fi
        if ! mdadm --examine "$resolved_member" >/dev/null 2>&1; then
          echo "FAIL mdadm cannot read RAID metadata on $resolved_member"
          return 1
        fi
        muuid="$(storage_raid_member_uuid "$resolved_member")"
        if [ "$muuid" != "$uuid" ]; then
          echo "FAIL member $resolved_member belongs to array UUID ${muuid:-unknown}, not $uuid; refusing to assemble an unknown array"
          return 1
        fi
        holders="$(storage_block_holders "$resolved_member" | tr '\n' ' ')"
        if [ -n "${holders// /}" ]; then
          echo "FAIL member $resolved_member is already held by an active array: $holders; stop it first"
          return 1
        fi
        resolved_members+=("$resolved_member")
        count=$((count + 1))
      done
      [ "$count" -gt 0 ] || { echo "FAIL no RAID members supplied"; return 1; }
      level="$(storage_raid_member_field "${resolved_members[0]}" "Raid Level")"
      ndev="$(storage_raid_member_field "${resolved_members[0]}" "Raid Devices")"
      case "$ndev" in ''|*[!0-9]*) ndev="" ;; esac
      if [ -n "$ndev" ] && [ "$count" -ne "$ndev" ]; then
        if [ "$count" -lt "$ndev" ] && [ "$degraded" -eq 1 ]; then
          echo "WARN assembling degraded: $count of $ndev members supplied"
        else
          echo "FAIL array metadata expects $ndev devices but $count member(s) supplied (use --degraded only when a member is unavailable)"
          return 1
        fi
      fi
      echo "ASTRA-RAID: preview action=assemble array=$resolved uuid=$uuid level=${level:-unknown} members=$count degraded=$degraded"
      for resolved_member in "${resolved_members[@]}"; do
        role="$(storage_raid_member_field "$resolved_member" "Device Role")"
        echo "  member=$resolved_member role=${role:-unknown}"
      done
      storage_confirm "$yes" "Assemble RAID array $resolved (UUID $uuid) from the listed members? Only these members will be used." || return 1
      if [ "$degraded" -eq 1 ]; then
        out="$(mdadm --assemble --run "$resolved" --uuid "$uuid" "${resolved_members[@]}" 2>&1)"
      else
        out="$(mdadm --assemble "$resolved" --uuid "$uuid" "${resolved_members[@]}" 2>&1)"
      fi
      if [ $? -ne 0 ]; then
        printf '%s\n' "$out"
        echo "ASTRA-RAID: FAIL action=assemble array=$resolved uuid=$uuid"
        return 1
      fi
      command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
      if ! storage_raid_is_active "$resolved"; then
        echo "ASTRA-RAID: FAIL action=assemble array=$resolved uuid=$uuid verify_failed"
        return 1
      fi
      mdadm --detail "$resolved" >/dev/null 2>&1 || { echo "ASTRA-RAID: FAIL action=assemble array=$resolved uuid=$uuid verify_failed detail_failed"; return 1; }
      echo "ASTRA-RAID: PASS action=assemble array=$resolved uuid=$uuid members=$count degraded=$degraded"
      return 0
      ;;
    create)
      local array_arg="" level="" ndev="" members_arg="" yes=0 resolved n=0
      local member resolved_member canon parent cur_type holders out detail
      local -a members=() resolved_members=()
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --level) [ "$#" -ge 2 ] || { echo "astra-ctl storage raid create: --level requires a value" >&2; return 2; }; level="$2"; shift ;;
          --raid-devices) [ "$#" -ge 2 ] || { echo "astra-ctl storage raid create: --raid-devices requires a number" >&2; return 2; }; ndev="$2"; shift ;;
          --members) [ "$#" -ge 2 ] || { echo "astra-ctl storage raid create: --members requires a device list" >&2; return 2; }; members_arg="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage raid create: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$array_arg" ]; then echo "astra-ctl storage raid create: unexpected argument '$1'" >&2; return 2; fi; array_arg="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v mdadm >/dev/null 2>&1 || { echo "FAIL mdadm is not installed" >&2; return 1; }
      core_available || { echo "astra-ctl storage raid create: core helper library is missing" >&2; return 1; }
      if [ -z "$array_arg" ] || [ -z "$level" ] || [ -z "$ndev" ] || [ -z "$members_arg" ]; then
        echo "astra-ctl storage raid create: /dev/mdN --level raid1 --raid-devices N --members DEV1,DEV2 --yes required" >&2
        return 2
      fi
      case "$level" in
        raid0|raid1|raid4|raid5|raid6|raid10) ;;
        *) echo "FAIL unsupported RAID level '$level' (supported: raid0, raid1, raid4, raid5, raid6, raid10)" >&2; return 2 ;;
      esac
      case "$ndev" in ''|*[!0-9]*) echo "FAIL --raid-devices must be a number" >&2; return 2 ;; esac
      case "$level" in
        raid0|raid1) [ "$ndev" -ge 2 ] || { echo "FAIL $level requires at least 2 devices" >&2; return 2; } ;;
        raid4|raid5) [ "$ndev" -ge 3 ] || { echo "FAIL $level requires at least 3 devices" >&2; return 2; } ;;
        raid6) [ "$ndev" -ge 4 ] || { echo "FAIL raid6 requires at least 4 devices" >&2; return 2; } ;;
        raid10) [ "$ndev" -ge 2 ] && [ $(( ndev % 2 )) -eq 0 ] || { echo "FAIL raid10 requires an even number of at least 2 devices" >&2; return 2; } ;;
      esac
      resolved="$(storage_raid_resolve_array "$array_arg")" || { echo "FAIL invalid RAID array device '$array_arg' (expected /dev/mdN)" >&2; return 2; }
      if storage_raid_is_active "$resolved"; then echo "FAIL RAID array is already active: $resolved"; return 1; fi
      IFS=',' read -r -a members <<< "$members_arg"
      for member in "${members[@]}"; do
        [ -n "$member" ] || continue
        resolved_member="$(storage_resolve_block "$member")" || return 1
        canon="$(readlink -f -- "$resolved_member" 2>/dev/null || printf '%s' "$resolved_member")"
        if storage_is_system_device "$canon"; then
          echo "FAIL refusing RAID creation using system device $resolved_member"
          return 1
        fi
        parent="$(lsblk -no PKNAME "$resolved_member" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
        if [ -n "$parent" ] && storage_disk_is_system_disk "/dev/$parent"; then
          echo "FAIL refusing RAID creation using $resolved_member on the running system disk /dev/$parent"
          return 1
        fi
        if [ -n "$(storage_mountpoints_of "$resolved_member")" ]; then echo "FAIL member $resolved_member is mounted; unmount it first"; return 1; fi
        if swap_path_active "$resolved_member"; then echo "FAIL member $resolved_member is active swap; disable swap first"; return 1; fi
        holders="$(storage_block_holders "$resolved_member" | tr '\n' ' ')"
        if [ -n "${holders// /}" ]; then echo "FAIL member $resolved_member is in use by holders: $holders"; return 1; fi
        cur_type="$(storage_fstype_of "$resolved_member")"
        if [ "$cur_type" = "linux_raid_member" ]; then
          echo "FAIL member $resolved_member is already a Linux RAID member; use 'raid assemble' for existing arrays"
          return 1
        fi
        resolved_members+=("$resolved_member")
        n=$((n + 1))
      done
      if [ "$n" -ne "$ndev" ]; then
        echo "FAIL --raid-devices $ndev requires exactly $ndev member(s); $n supplied"
        return 1
      fi
      echo "ASTRA-RAID: preview action=create array=$resolved level=$level raid_devices=$ndev metadata=1.2 homehost=astra"
      for resolved_member in "${resolved_members[@]}"; do
        cur_type="$(storage_fstype_of "$resolved_member")"
        echo "  member=$resolved_member current_type=${cur_type:-none} size=$(lsblk -dn -o SIZE "$resolved_member" 2>/dev/null | tr -d '[:space:]')"
      done
      echo "  WARN creating an array overwrites RAID metadata and any existing filesystem signatures on the members"
      storage_confirm "$yes" "Create $level array $resolved from $n member(s)? Existing contents on the members will be erased." || return 1
      out="$(printf 'y\n' | mdadm --create "$resolved" --level="$level" --raid-devices="$ndev" --metadata=1.2 --homehost=astra --name=astra --run "${resolved_members[@]}" 2>&1)"
      if [ $? -ne 0 ]; then
        printf '%s\n' "$out"
        if storage_raid_is_active "$resolved"; then
          echo "ASTRA-RAID: FAIL action=create array=$resolved created=1 verify_failed"
        else
          echo "ASTRA-RAID: FAIL action=create array=$resolved"
        fi
        return 1
      fi
      command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=10 >/dev/null 2>&1 || true
      if ! storage_raid_is_active "$resolved"; then
        printf '%s\n' "$out"
        echo "ASTRA-RAID: FAIL action=create array=$resolved verify_failed array_not_active"
        return 1
      fi
      storage_wait_block "$resolved" present || true
      detail="$(mdadm --detail "$resolved" 2>&1)" || { printf '%s\n' "$detail"; echo "ASTRA-RAID: FAIL action=create array=$resolved verify_failed"; return 1; }
      printf '%s\n' "$detail" | grep -qi "Raid Level : $level" || { printf '%s\n' "$detail"; echo "ASTRA-RAID: FAIL action=create array=$resolved verify_failed level_mismatch"; return 1; }
      echo "ASTRA-RAID: PASS action=create array=$resolved level=$level devices=$ndev members=$n"
      return 0
      ;;
    stop)
      local array_arg="" yes=0 resolved mounts holders swaps out
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl storage raid stop: unknown option '$1'" >&2; return 2 ;;
          *) if [ -n "$array_arg" ]; then echo "astra-ctl storage raid stop: unexpected argument '$1'" >&2; return 2; fi; array_arg="$1" ;;
        esac
        shift
      done
      storage_require_root || return 1
      command -v mdadm >/dev/null 2>&1 || { echo "FAIL mdadm is not installed" >&2; return 1; }
      [ -n "$array_arg" ] || { echo "astra-ctl storage raid stop: /dev/mdN --yes required" >&2; return 2; }
      resolved="$(storage_raid_resolve_array "$array_arg")" || { echo "FAIL invalid RAID array device '$array_arg'" >&2; return 2; }
      storage_raid_is_active "$resolved" || { echo "FAIL RAID array is not active: $resolved"; return 1; }
      if storage_is_system_device "$(readlink -f -- "$resolved" 2>/dev/null || printf '%s' "$resolved")"; then
        echo "FAIL refusing to stop RAID array $resolved: it hosts the running root/boot filesystem"
        return 1
      fi
      mounts="$(storage_mountpoints_of "$resolved" || true)"
      if [ -n "$mounts" ]; then echo "FAIL RAID array $resolved is mounted at $(printf '%s' "$mounts" | tr '\n' ' '); unmount it first"; return 1; fi
      if [ -n "$(lsblk -nrpo NAME,MOUNTPOINTS "$resolved" 2>/dev/null | awk 'NR > 1 && NF >= 2 { print; exit }')" ]; then
        echo "FAIL RAID array $resolved has mounted child devices; unmount them first"
        return 1
      fi
      if swap_path_active "$resolved"; then echo "FAIL RAID array $resolved is active swap; disable swap first"; return 1; fi
      holders="$(storage_block_holders "$resolved" | tr '\n' ' ')"
      if [ -n "${holders// /}" ]; then echo "FAIL RAID array $resolved has dependent holders: $holders; deactivate LVM/LUKS on it first"; return 1; fi
      if [ -r /proc/mdstat ] && awk -v n="${resolved#/dev/}" '$1 == n && $2 == ":" { found = 1 } END { exit !found }' /proc/mdstat && grep -qE 'resync=|recovery=|reshape=' /proc/mdstat; then
        echo "WARN stopping $resolved while a rebuild/resync is in progress; progress will be lost"
      fi
      echo "ASTRA-RAID: preview action=stop array=$resolved state=active holders=none mounted=0"
      storage_confirm "$yes" "Stop RAID array $resolved? All members will be released; data stays on the members and the array can be assembled again explicitly." || return 1
      out="$(mdadm --stop "$resolved" 2>&1)"
      if [ $? -ne 0 ]; then
        printf '%s\n' "$out"
        echo "ASTRA-RAID: FAIL action=stop array=$resolved"
        return 1
      fi
      storage_wait_block "$resolved" absent >/dev/null 2>&1 || true
      if storage_raid_is_active "$resolved"; then
        echo "ASTRA-RAID: FAIL action=stop array=$resolved verify_failed still_active"
        return 1
      fi
      echo "ASTRA-RAID: PASS action=stop array=$resolved"
      return 0
      ;;
    save-config)
      storage_raid_save_config "$@"
      ;;
    validate-config|validate)
      local conf="/etc/mdadm/mdadm.conf"
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --file) [ "$#" -ge 2 ] || { echo "astra-ctl storage raid validate-config: --file requires a path" >&2; return 2; }; conf="$2"; shift ;;
          -*) echo "astra-ctl storage raid validate-config: unknown option '$1'" >&2; return 2 ;;
          *) echo "astra-ctl storage raid validate-config: unexpected argument '$1'" >&2; return 2 ;;
        esac
        shift
      done
      storage_raid_config_validate "$conf"
      ;;
    -h|--help|help)
      echo "Usage: astra-ctl storage raid <status|diagnose|detail ARRAY|members DEVICE|assemble /dev/mdN --uuid UUID --members DEV1,DEV2 [--degraded] --yes|create /dev/mdN --level LEVEL --raid-devices N --members DEV1,DEV2 --yes|stop /dev/mdN --yes|save-config --yes|validate-config [--file FILE]>"
      return 0
      ;;
    *) echo "astra-ctl storage raid: unknown subcommand '$sub'" >&2; return 2 ;;
  esac
}

storage_cmd_recover() {
  local fstab="/etc/fstab" failures=0 warnings=0 out rc rootsrc rootfstype fs_state fs_bytes dev_bytes
  local tmpfiles line luks_rc lvm_rc lvm_out raid_out boot_missing=0
  local root_layout="standard" boot_spec boot_dev efi_spec efi_dev backup_note=""
  local root_missing=0 boot_missing_device=0 efi_missing_device=0 account_backup_ok=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --fstab) [ "$#" -ge 2 ] || { echo "astra-ctl storage recover: --fstab requires a file" >&2; return 2; }; fstab="$2"; shift ;;
      -*) echo "astra-ctl storage recover: unknown option '$1'" >&2; return 2 ;;
      *) if [ "$fstab" != "/etc/fstab" ]; then echo "astra-ctl storage recover: unexpected argument '$1'" >&2; return 2; fi; fstab="$1" ;;
    esac
    shift
  done
  echo "Storage recovery diagnostics (read-only)"
  if [ ! -r "$fstab" ]; then
    echo "FAIL fstab is missing or unreadable: $fstab"
    failures=$((failures + 1))
  else
    if out="$(storage_cmd_fstab check "$fstab" 2>&1)"; then
      echo "OK   fstab check passed ($fstab)"
    else
      printf '%s\n' "$out" | sed 's/^/  /'
      failures=$((failures + 1))
      echo "Recovery guidance: a device or swap file referenced by $fstab is missing; reconnect the disk or inspect lsblk and /dev/disk/by-uuid before editing fstab."
    fi
  fi
  rootsrc="$(findmnt -n -o SOURCE / 2>/dev/null | head -n 1 || true)"
  rootfstype="$(findmnt -n -o FSTYPE / 2>/dev/null | head -n 1 || true)"
  if [ -n "$rootsrc" ]; then
    local root_uses_lvm=0 root_uses_luks=0 root_uses_raid=0
    if command -v lvs >/dev/null 2>&1 && lvs --config "$STORAGE_LVM_CONFIG" --noheadings -o vg_name,lv_name "$rootsrc" 2>/dev/null | awk 'NF { found = 1 } END { exit !found }'; then
      root_uses_lvm=1
    fi
    if lsblk -s -nrpo FSTYPE "$rootsrc" 2>/dev/null | grep -qx 'crypto_LUKS'; then
      root_uses_luks=1
    fi
    if command -v cryptsetup >/dev/null 2>&1 && cryptsetup status "${rootsrc##*/}" >/dev/null 2>&1; then
      root_uses_luks=1
    fi
    if lsblk -s -nrpo TYPE "$rootsrc" 2>/dev/null | grep -qE '^raid[0-9]+$'; then
      root_uses_raid=1
    fi
    if [ "$root_uses_luks" -eq 1 ] && [ "$root_uses_lvm" -eq 1 ]; then root_layout="luks-lvm"
    elif [ "$root_uses_luks" -eq 1 ]; then root_layout="luks"
    elif [ "$root_uses_lvm" -eq 1 ]; then root_layout="lvm"
    elif [ "$root_uses_raid" -eq 1 ]; then root_layout="raid"
    fi
  fi
  echo "Root mount: source=${rootsrc:-unknown} fstype=${rootfstype:-unknown}"
  echo "Root layout: layout=$root_layout source=${rootsrc:-unknown} fstype=${rootfstype:-unknown}"
  if [ -z "$rootsrc" ] || [ ! -e "$rootsrc" ]; then
    echo "FAIL running root filesystem source is missing: ${rootsrc:-unknown}"
    failures=$((failures + 1))
    root_missing=1
  fi
  if [ "$rootfstype" = "ext2" ] || [ "$rootfstype" = "ext3" ] || [ "$rootfstype" = "ext4" ]; then
    if [ -n "$rootsrc" ] && [ -b "$rootsrc" ]; then
      fs_state="$(dumpe2fs -h "$rootsrc" 2>/dev/null | awk -F: '$1 == "Filesystem state" { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit }')"
      fs_bytes="$(storage_ext_fs_bytes "$rootsrc" || echo 0)"
      dev_bytes="$(lsblk -bdn -o SIZE "$rootsrc" 2>/dev/null | tr -d '[:space:]')"
      echo "Root filesystem state: state=${fs_state:-unknown} fs_bytes=$fs_bytes device_bytes=${dev_bytes:-unknown}"
      case "$fs_state" in
        clean) ;;
        '') echo "WARN cannot read root filesystem superblock state" ;;
        *)
          echo "WARN root filesystem state is '$fs_state' (an interrupted resize or unclean shutdown can cause this)"
          warnings=$((warnings + 1))
          echo "Recovery guidance: boot the live medium and run 'astra-ctl storage fsck $rootsrc --repair --yes' offline; do not resize until the check is clean."
          ;;
      esac
      if [ -n "$dev_bytes" ] && [ "$fs_bytes" -gt 0 ] && awk -v f="$fs_bytes" -v d="$dev_bytes" 'BEGIN { exit !((d - f) > 64 * 1048576) }'; then
        echo "WARN root filesystem is smaller than its block device (possible interrupted resize); verify with e2fsck and resize2fs $rootsrc"
        warnings=$((warnings + 1))
      fi
    else
      echo "Root filesystem state: state=not-checked fstype=${rootfstype}"
    fi
  fi
  if [ -r "$fstab" ]; then
    boot_spec="$(awk '$1 !~ /^#/ && $2 == "/boot" { print $1; exit }' "$fstab" 2>/dev/null || true)"
    if [ -n "$boot_spec" ]; then
      boot_dev=""
      case "$boot_spec" in
        UUID=*) boot_dev="$(blkid -U "${boot_spec#UUID=}" 2>/dev/null | head -n 1 || true)" ;;
        /dev/*) boot_dev="$boot_spec" ;;
      esac
      if [ -z "$boot_dev" ] || [ ! -b "$boot_dev" ]; then
        echo "FAIL separate /boot entry ($boot_spec) from $fstab is missing or not a block device"
        failures=$((failures + 1))
        boot_missing_device=1
      elif ! mountpoint -q /boot 2>/dev/null; then
        echo "FAIL separate /boot device $boot_dev exists but /boot is not mounted"
        failures=$((failures + 1))
      else
        echo "OK   separate /boot filesystem mounted from $boot_dev"
      fi
    fi
    efi_spec="$(awk '$1 !~ /^#/ && $2 == "/boot/efi" { print $1; exit }' "$fstab" 2>/dev/null || true)"
    if [ -n "$efi_spec" ]; then
      efi_dev=""
      case "$efi_spec" in
        UUID=*) efi_dev="$(blkid -U "${efi_spec#UUID=}" 2>/dev/null | head -n 1 || true)" ;;
        /dev/*) efi_dev="$efi_spec" ;;
      esac
      if [ -z "$efi_dev" ] || [ ! -b "$efi_dev" ]; then
        echo "FAIL EFI System Partition entry ($efi_spec) from $fstab is missing or not a block device"
        failures=$((failures + 1))
        efi_missing_device=1
      elif [ -d /sys/firmware/efi ] && ! mountpoint -q /boot/efi 2>/dev/null; then
        echo "WARN /boot/efi device $efi_dev exists but is not mounted"
        warnings=$((warnings + 1))
      fi
    fi
  fi
  boot_missing=0
  compgen -G "/boot/vmlinuz-*" >/dev/null 2>&1 || boot_missing=1
  compgen -G "/boot/initrd.img-*" >/dev/null 2>&1 || boot_missing=1
  [ -s /boot/grub/grub.cfg ] || boot_missing=1
  if [ "$boot_missing" -eq 1 ]; then
    echo "FAIL boot storage is incomplete: kernel, initramfs or /boot/grub/grub.cfg is missing"
    failures=$((failures + 1))
    echo "Recovery guidance: check that the /boot filesystem (separate boot partition or root) is mounted and intact; from the live medium inspect fstab/blkid and run astra-boot-repair or storage fsck."
  else
    echo "OK   boot storage (/boot kernel, initramfs and GRUB config) is present"
  fi
  if [ -d /sys/firmware/efi ] && [ -r /proc/mounts ]; then
    if ! mountpoint -q /boot/efi 2>/dev/null; then
      echo "WARN /boot/efi is not mounted on this UEFI system"
      warnings=$((warnings + 1))
    fi
  fi
  if command -v pvs >/dev/null 2>&1; then
    lvm_rc=0
    lvm_out="$(storage_lvm_diagnose 2>&1)" || lvm_rc=$?
    printf '%s\n' "$lvm_out"
    if [ "$lvm_rc" -ne 0 ]; then failures=$((failures + 1)); fi
  else
    echo "LVM diagnostics skipped (lvm2 tools are not installed)"
  fi
  if command -v cryptsetup >/dev/null 2>&1; then
    luks_rc=0
    out="$(storage_cmd_luks diagnose 2>&1)" || luks_rc=$?
    printf '%s\n' "$out"
    if [ "$luks_rc" -ne 0 ]; then failures=$((failures + 1)); fi
  else
    echo "LUKS diagnostics skipped (cryptsetup is not installed)"
  fi
  if command -v mdadm >/dev/null 2>&1 || [ -r /proc/mdstat ]; then
    raid_out="$(storage_raid_diagnose 2>&1)" || true
    printf '%s\n' "$raid_out"
    if printf '%s\n' "$raid_out" | grep -q 'health=degraded'; then
      echo "WARN one or more RAID arrays are degraded (see guidance above)"
      warnings=$((warnings + 1))
    fi
    if printf '%s\n' "$raid_out" | grep -qE 'health=inactive|is listed in the Astra managed RAID block but is not active'; then
      echo "WARN one or more RAID arrays are inactive; inspect configured members and /run/astra-raid-assemble.log before assembling explicitly"
      warnings=$((warnings + 1))
    fi
  fi
  tmpfiles="$(find /etc -maxdepth 1 -type f \( -name '.fstab.*' -o -name '.fstab-rollback.*' -o -name '.fstab-restore.*' \) 2>/dev/null | tr '\n' ' ')"
  if [ -n "${tmpfiles// /}" ]; then
    echo "WARN interrupted storage-operation temp files found: $tmpfiles"
    echo "Recovery guidance: /etc/fstab is replaced atomically; validate it with 'astra-ctl storage fstab check' and remove stale temp files once confirmed."
    warnings=$((warnings + 1))
  fi
  local affected="root=${rootsrc:-missing} layout=$root_layout boot=$([ "$boot_missing" -eq 0 ] && echo present || echo incomplete)"
  if [ -n "${boot_spec:-}" ]; then affected="$affected boot_device=${boot_dev:-missing}"; fi
  if [ -n "${efi_spec:-}" ]; then affected="$affected efi_device=${efi_dev:-missing}"; fi
  if [ -r /etc/crypttab ]; then affected="$affected crypttab=present"; else affected="$affected crypttab=absent"; fi
  if command -v pvs >/dev/null 2>&1; then
    if [ -n "${lvm_out:-}" ] && printf '%s\n' "$lvm_out" | grep -q 'LVM-DIAGNOSE: FAIL'; then
      affected="$affected lvm=attention_required"
    fi
  fi
  echo "Recovery report:"
  if [ "$failures" -gt 0 ]; then
    echo "  1. what_failed: $failures failure(s) and $warnings warning(s) detected by the checks above"
  elif [ "$warnings" -gt 0 ]; then
    echo "  1. what_failed: no failures, $warnings warning(s) detected by the checks above"
  else
    echo "  1. what_failed: no storage failures or warnings detected"
  fi
  echo "  2. affected: $affected"
  echo "  3. safe_operations: read-only inspection with lsblk, blkid, findmnt, 'astra-ctl storage status', 'astra-ctl storage fsck DEVICE' (without --repair) and 'astra-ctl storage raid status/diagnose'; reconnect missing disks before retrying; validate fstab/crypttab syntax without editing devices"
  echo "  4. manual_intervention_required: offline filesystem repair, LVM metadata restore, LUKS header restore, RAID assemble/stop and partition changes require explicit confirmed commands; never force-assemble unknown arrays or restore a LUKS header while a mapping is active"
  echo "  5. backup_before_repair: copy /etc/fstab, /etc/crypttab, LVM metadata backups (/var/backups/astra/lvm or vgcfgbackup), LUKS header backups and current UUIDs (blkid) to separate media before changing metadata"
  if [ "$root_missing" -eq 1 ] || [ "$boot_missing_device" -eq 1 ] || [ "$efi_missing_device" -eq 1 ]; then
    echo "Recovery guidance: one or more required storage devices are missing or not mounted; reconnect the device or boot the live medium with all disks attached before repairing."
  fi
  echo "Summary: $failures failure(s), $warnings warning(s)"
  if [ "$failures" -gt 0 ]; then
    echo "ASTRA-RECOVERY: FAIL failures=$failures warnings=$warnings"
    return 1
  fi
  echo "ASTRA-RECOVERY: PASS failures=0 warnings=$warnings"
  return 0
}
