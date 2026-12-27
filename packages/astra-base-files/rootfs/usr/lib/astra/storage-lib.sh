#!/bin/bash
# storage-lib.sh — operational storage, fstab, filesystem, LVM/LUKS/RAID,
# swap, partition and account-database recovery commands for astra-ctl.
# Mature Linux utilities perform all low-level operations; this library only
# validates inputs, previews changes, guards the running system and verifies
# resulting state.

STORAGE_BACKUP_DIR="/var/backups/astra/fstab"
ACCOUNT_BACKUP_DIR="/var/backups/astra/accountdb"
# Classic full-device LVM scanning: Astra must see existing PVs on attached or
# imported disks and in QEMU fixtures without a pre-built devices file.
STORAGE_LVM_CONFIG='devices { use_devicesfile = 0 }'

storage_usage() {
  cat <<'EOF'
Usage: astra-ctl storage <command> [arguments]

Commands:
  status | check                 Block devices, swap, LVM/LUKS/RAID status, fstab check
  fstab list [FILE]              Structured fstab entry listing
  fstab check [FILE]             Validate fstab, devices, mountpoints and options
  fstab add ENTRY --yes          Atomically add a validated fstab entry (backup + rollback)
  fstab remove MOUNTPOINT --yes  Atomically remove an fstab entry (backup + rollback)
  fstab restore BACKUP|latest --yes  Restore/roll back fstab from a backup
  fsck DEVICE [--repair --yes]   Read-only filesystem check, or explicit offline repair
  mkfs DEVICE --fstype ext4|vfat|swap --label LABEL --yes
  partition list DISK            Inspect a disk partition table and partitions
  partition create DISK --size MIB --role linux|swap|efi [--table gpt|msdos] --yes
  partition delete PARTITION --yes
  swap status                    Active swap devices/files and fstab swap entries
  swap enable PATH --yes         Activate a swap partition/device or swap file
  swap disable PATH --yes        Deactivate an active swap device/file
  swap create-file PATH SIZE_MIB --yes  Create, mkswap and protect a swap file
  lvm status | activate TARGET | deactivate TARGET
  luks status | format DEVICE --key-file FILE --yes
  luks open DEVICE NAME --key-file FILE | close NAME
  raid status                    Read-only /proc/mdstat and lsblk RAID diagnostics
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
    if [ "$want" = "present" ] && [ -b "$dev" ]; then
      return 0
    fi
    if [ "$want" = "absent" ] && [ ! -b "$dev" ]; then
      return 0
    fi
    if [ -n "$parent" ] && [ -b "$parent" ] && command -v partprobe >/dev/null 2>&1; then
      partprobe "$parent" >/dev/null 2>&1 || true
    fi
    if command -v udevadm >/dev/null 2>&1; then
      udevadm settle >/dev/null 2>&1 || true
    fi
    sleep 0.25
  done
  [ "$want" = "present" ] && [ -b "$dev" ] && return 0
  [ "$want" = "absent" ] && [ ! -b "$dev" ] && return 0
  return 1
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
  command -v udevadm >/dev/null 2>&1 && udevadm settle >/dev/null 2>&1 || true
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
    echo "astra-ctl storage mkfs: DEVICE --fstype ext4|vfat|swap --label LABEL required" >&2
    return 2
  fi
  resolved="$(storage_resolve_block "$dev")" || return 1
  case "$fstype" in
    ext4) tool="mkfs.ext4"; [[ "$label" =~ ^[A-Za-z0-9_.-]{1,16}$ ]] || { echo "FAIL invalid ext4 label (1-16 alphanumeric/._- characters)" >&2; return 2; } ;;
    vfat) tool="mkfs.vfat"; label="$(printf '%s' "$label" | tr 'a-z' 'A-Z')"; [[ "$label" =~ ^[A-Z0-9_-]{1,11}$ ]] || { echo "FAIL invalid vfat label (1-11 uppercase alphanumeric/_/- characters)" >&2; return 2; } ;;
    swap) tool="mkswap"; [[ "$label" =~ ^[A-Za-z0-9_.-]{1,15}$ ]] || { echo "FAIL invalid swap label (1-15 alphanumeric/._- characters)" >&2; return 2; } ;;
    *) echo "FAIL unsupported mkfs filesystem type '$fstype' (supported: ext4, vfat, swap)" >&2; return 2 ;;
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
    ext4)
      out="$(mkfs.ext4 -F -q -L "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkfs.ext4 failed"; return 1; }
      ;;
    vfat)
      out="$(mkfs.vfat -F 32 -n "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkfs.vfat failed"; return 1; }
      ;;
    swap)
      out="$(mkswap -L "$label" "$resolved" 2>&1)" || { printf '%s\n' "$out"; echo "ASTRA-MKFS: FAIL device=$resolved mkswap failed"; return 1; }
      ;;
  esac
  command -v udevadm >/dev/null 2>&1 && udevadm settle >/dev/null 2>&1 || true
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
      command -v partprobe >/dev/null 2>&1 && partprobe "$resolved" >/dev/null 2>&1 || true
      command -v udevadm >/dev/null 2>&1 && udevadm settle >/dev/null 2>&1 || true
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
      command -v partprobe >/dev/null 2>&1 && partprobe "$disk" >/dev/null 2>&1 || true
      command -v udevadm >/dev/null 2>&1 && udevadm settle >/dev/null 2>&1 || true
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
    -h|--help|help)
      echo "Usage: astra-ctl storage partition <list|create|delete> ..."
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
    -h|--help|help)
      echo "Usage: astra-ctl storage lvm <status|activate TARGET|deactivate TARGET>"
      return 0
      ;;
    *)
      echo "astra-ctl storage lvm: unknown subcommand '$sub'" >&2
      return 2
      ;;
  esac
}

# ---------------------------------------------------------------- LUKS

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
      if [ ! -f "$keyfile" ] || [ ! -r "$keyfile" ] || [ ! -s "$keyfile" ]; then
        echo "FAIL key file is missing, unreadable or empty: $keyfile"
        return 1
      fi
      mode="$(stat -c '%a' "$keyfile" 2>/dev/null || true)"
      if [ -n "$mode" ] && ! core_mode_private "$mode"; then
        echo "WARN key file $keyfile is accessible by group/other (mode $mode; expected 600)"
      fi
      if storage_is_system_device "$resolved"; then
        echo "FAIL refusing to format system device $resolved as LUKS"
        return 1
      fi
      if [ -n "$(storage_mountpoints_of "$resolved")" ]; then echo "FAIL $resolved is mounted; unmount it before LUKS format"; return 1; fi
      if swap_path_active "$resolved"; then echo "FAIL $resolved is active swap; disable swap before LUKS format"; return 1; fi
      before="$(storage_identity "$resolved")" || { echo "FAIL cannot read device identity" >&2; return 1; }
      echo "ASTRA-LUKS: preview action=format device=$resolved size=$(lsblk -dn -o SIZE "$resolved" 2>/dev/null | tr -d '[:space:]') current_type=$(storage_blkid_type "$resolved")"
      storage_confirm "$yes" "Format $resolved as LUKS2? This destroys the previous contents; the passphrase is read from $keyfile." || return 1
      if [ "$(storage_identity "$resolved" 2>/dev/null || true)" != "$before" ]; then echo "FAIL device identity changed before LUKS format; aborting"; return 1; fi
      if ! out="$(cryptsetup luksFormat --batch-mode --type luks2 --key-file "$keyfile" "$resolved" 2>&1)"; then
        printf '%s\n' "$out"
        echo "ASTRA-LUKS: FAIL action=format device=$resolved"
        return 1
      fi
      if [ -n "$out" ]; then printf '%s\n' "$out" | sed 's/^/  /'; fi
      command -v udevadm >/dev/null 2>&1 && udevadm settle >/dev/null 2>&1 || true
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
      if [ ! -f "$keyfile" ] || [ ! -r "$keyfile" ] || [ ! -s "$keyfile" ]; then echo "FAIL key file is missing, unreadable or empty: $keyfile"; return 1; fi
      before_mode="$(stat -c '%a' "$keyfile" 2>/dev/null || true)"
      if [ -n "$before_mode" ] && ! core_mode_private "$before_mode"; then echo "WARN key file $keyfile is accessible by group/other (mode $before_mode; expected 600)"; fi
      if [ "$(storage_blkid_type "$resolved")" != "crypto_LUKS" ]; then echo "FAIL $resolved is not a LUKS container"; return 1; fi
      if cryptsetup status "$name" >/dev/null 2>&1; then echo "FAIL LUKS mapping already active: $name"; return 1; fi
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
    -h|--help|help)
      echo "Usage: astra-ctl storage luks <status|format DEVICE --key-file FILE --yes|open DEVICE NAME --key-file FILE|close NAME>"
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
  local arrays=0 mdadm_note="unavailable (mdadm is not installed; Astra provides RAID identification/status only)"
  echo "RAID status (read-only diagnostics)"
  if [ -r /proc/mdstat ]; then
    arrays="$(awk '/^md[0-9]+[[:space:]]*:/ { n++ } END { print n + 0 }' /proc/mdstat)"
    echo "Kernel software RAID state (/proc/mdstat):"
    sed 's/^/  /' /proc/mdstat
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
    -h|--help|help) storage_usage ;;
    *) echo "astra-ctl storage: unknown subcommand '$sub'" >&2; storage_usage >&2; return 2 ;;
  esac
}

storage_cmd_raid() {
  local sub="${1:-status}"
  [ "$#" -gt 0 ] && shift || true
  case "$sub" in
    status) storage_raid_status ;;
    -h|--help|help) echo "Usage: astra-ctl storage raid status"; return 0 ;;
    *) echo "astra-ctl storage raid: unknown subcommand '$sub'" >&2; return 2 ;;
  esac
}
