#!/bin/bash
# core-lib.sh — pure helpers shared by astra-ctl and its unit tests.
#
# The audit functions print issue lines with a "FAIL " or "WARN " prefix and
# always return 0; callers decide how to report/count them. No function reads
# password hashes into its output or logs them.

# Validate a POSIX-style local account name (matches installer/Rust rules).
core_validate_username() {
  local name="${1:-}"
  [ -n "$name" ] && [ "${#name}" -le 32 ] || return 1
  case "$name" in
    root|daemon|bin|sys|sync|games|man|lp|mail|news|uucp|proxy|www-data|backup|list|irc|_apt|nobody|systemd-network|systemd-timesync)
      return 1
      ;;
  esac
  [[ "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

# Validate a local group name.
core_validate_group_name() {
  local name="${1:-}"
  [ -n "$name" ] && [ "${#name}" -le 32 ] || return 1
  [[ "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

# Validate a human display name (GECOS/chpasswd safe).
core_validate_fullname() {
  local name="${1:-}"
  [ -n "$name" ] && [ "${#name}" -le 64 ] || return 1
  [[ "$name" == *[[:cntrl:]:]* ]] && return 1
  return 0
}

# Validate a password entered via stdin/file: 6-128 characters, no control
# characters and no ':' (which would confuse chpasswd's user:password format).
core_validate_password() {
  local pw="${1:-}"
  [ "${#pw}" -ge 6 ] && [ "${#pw}" -le 128 ] || return 1
  [[ "$pw" == *[[:cntrl:]:]* ]] && return 1
  return 0
}

# True when an octal stat mode has group- or world-write bits set.
core_mode_group_or_world_writable() {
  local mode="${1:-}"
  case "$mode" in
    ''|*[!0-7]*) return 1 ;;
  esac
  (( (8#$mode & 8#022) != 0 ))
}

# True when an octal stat mode is readable by users outside the owner.
core_mode_world_readable() {
  local mode="${1:-}"
  case "$mode" in
    ''|*[!0-7]*) return 1 ;;
  esac
  (( (8#$mode & 8#004) != 0 ))
}

# True when an octal mode grants no group/other permission (private file).
core_mode_private() {
  local mode="${1:-}"
  case "$mode" in
    ''|*[!0-7]*) return 1 ;;
  esac
  (( (8#$mode & 8#077) == 0 ))
}

# Validate account database file ownership/permissions metadata.
# Parameters: kind (passwd|group|shadow|gshadow) uid gid mode shadow_gid
core_account_metadata_audit() {
  local kind="${1:-}" uid="${2:-}" gid="${3:-}" mode="${4:-}" shadow_gid="${5:-0}"
  case "$mode" in ''|*[!0-7]*) echo "FAIL $kind has an invalid mode '$mode'"; return 0 ;; esac
  [ "$uid" = "0" ] || echo "FAIL $kind is not owned by root (uid $uid)"
  case "$kind" in
    passwd|group)
      [ "$gid" = "0" ] || echo "FAIL $kind group is not root (gid $gid)"
      if core_mode_group_or_world_writable "$mode"; then
        echo "FAIL $kind is group- or world-writable (mode $mode)"
      fi
      ;;
    shadow|gshadow)
      if [ "$gid" != "0" ] && [ "$gid" != "$shadow_gid" ]; then
        echo "FAIL $kind group is neither root nor shadow (gid $gid)"
      fi
      if core_mode_group_or_world_writable "$mode"; then
        echo "FAIL $kind is group- or world-writable (mode $mode)"
      fi
      if core_mode_world_readable "$mode"; then
        echo "FAIL $kind is world-readable (mode $mode)"
      fi
      ;;
    *) echo "FAIL unknown account file kind '$kind'" ;;
  esac
}

# Report shadow password state without exposing the hash:
# missing | locked | locked-no-hash | no-password | unlocked
core_shadow_state() {
  local file="${1:-}" user="${2:-}" field rest
  [ -r "$file" ] || { echo missing; return 0; }
  if ! field="$(awk -F: -v u="$user" '$1 == u { print $2; found = 1; exit } END { if (!found) exit 1 }' "$file" 2>/dev/null)"; then
    echo missing
    return 0
  fi
  case "$field" in
    '')
      echo no-password
      ;;
    '!'*)
      rest="${field#!}"
      case "$rest" in
        ''|'*'|'*'*) echo locked-no-hash ;;
        *) echo locked ;;
      esac
      ;;
    '*')
      echo no-password
      ;;
    *)
      echo unlocked
      ;;
  esac
}

# True (0) when another process holds an exclusive flock on a lock file.
core_lock_file_busy() {
  local lock="${1:-}"
  [ -n "$lock" ] && [ -e "$lock" ] || return 1
  command -v flock >/dev/null 2>&1 || return 1
  if ( flock -n 9 ) 9>>"$lock" 2>/dev/null; then
    return 1
  fi
  return 0
}

# Audit passwd/group/shadow consistency. Prints FAIL/WARN lines.
core_userdb_audit() {
  local passwd="${1:-/etc/passwd}"
  local group="${2:-/etc/group}"
  local shadow="${3:-}"
  awk -F: -v passwd_file="$passwd" -v group_file="$group" -v shadow_file="$shadow" '
    function out(kind, msg) { print kind " " msg }
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    BEGIN {
      if (group_file == "" || (getline _dummy < group_file) < 0) {
        out("FAIL", "group database is missing or unreadable")
      } else {
        close(group_file)
        while ((getline line < group_file) > 0) {
          if (line ~ /^[ \t]*$/ || line ~ /^[ \t]*#/) continue
          n = split(line, f, ":")
          if (n < 4 || f[1] == "") {
            out("FAIL", "malformed group entry")
            continue
          }
          if (f[3] !~ /^[0-9]+$/) {
            out("FAIL", "group " f[1] " has an invalid GID")
            continue
          }
          if (f[1] in gname) out("FAIL", "duplicate group name " f[1])
          if (f[3] in gid_seen) out("WARN", "duplicate group GID " f[3] " (" gid_seen[f[3]] ", " f[1] ")")
          else gid_seen[f[3]] = f[1]
          gname[f[1]] = f[3]
          gid_exists[f[3] + 0] = 1
          nm = split(f[4], members, ",")
          for (i = 1; i <= nm; i++) {
            m = trim(members[i])
            if (m == "") continue
            group_member[m] = group_member[m] " " f[1]
          }
        }
        close(group_file)
        if (!("root" in gname)) out("FAIL", "root group is missing")
        else if (gname["root"] + 0 != 0) out("FAIL", "root group does not have GID 0")
      }

      if (shadow_file != "" && (getline _shadow_probe < shadow_file) >= 0) {
        close(shadow_file)
        while ((getline line < shadow_file) > 0) {
          if (line ~ /^[ \t]*$/ || line ~ /^[ \t]*#/) continue
          n = split(line, f, ":")
          if (n < 2 || f[1] == "") continue
          if (f[1] in sfield) out("FAIL", "duplicate shadow entry for " f[1])
          sfield[f[1]] = f[2]
        }
        close(shadow_file)
      } else if (shadow_file != "") {
        out("WARN", "shadow database is missing or unreadable")
      }

      if ((getline _passwd_probe < passwd_file) < 0) {
        out("FAIL", "passwd database is missing or unreadable")
      } else {
        close(passwd_file)
        while ((getline line < passwd_file) > 0) {
          if (line ~ /^[ \t]*$/ || line ~ /^[ \t]*#/) continue
          n = split(line, f, ":")
          if (n < 7 || f[1] == "") {
            out("FAIL", "malformed passwd entry")
            continue
          }
          if (f[1] in pwd) out("FAIL", "duplicate username " f[1])
          pwd[f[1]] = 1
          if (f[3] !~ /^[0-9]+$/ || f[4] !~ /^[0-9]+$/) {
            out("FAIL", "account " f[1] " has an invalid UID or GID")
            continue
          }
          uid = f[3] + 0
          gid = f[4] + 0
          pwd_uid[f[1]] = uid
          if (uid == 0) {
            uid0_count++
            uid0_names = uid0_names " " f[1]
          }
          if (uid >= 1000 && uid <= 60000) human[f[1]] = 1
          if (!(gid in gid_exists)) out("FAIL", "account " f[1] " has missing primary group GID " gid)
          if (uid in uid_seen) {
            out("WARN", "duplicate UID " uid " (" uid_seen[uid] ", " f[1] ")")
          } else {
            uid_seen[uid] = f[1]
          }
          if (shadow_file != "") {
            if (!(f[1] in sfield)) {
              out("WARN", "account " f[1] " has no shadow entry")
            } else if (sfield[f[1]] == "") {
              out("WARN", "account " f[1] " has an empty password field")
            }
          }
        }
        close(passwd_file)
      }

      if (!("root" in pwd)) out("FAIL", "root account is missing from passwd")
      else if (pwd_uid["root"] + 0 != 0) out("FAIL", "root account does not have UID 0")
      if (uid0_count > 1) out("FAIL", "multiple UID 0 accounts:" uid0_names)
      else if (uid0_count == 0) out("FAIL", "no UID 0 account found")

      for (u in sfield) {
        if (!(u in pwd)) out("WARN", "shadow entry for unknown user " u)
      }
      for (u in group_member) {
        if (!(u in pwd)) out("WARN", "group membership references unknown user " u " (" trim(group_member[u]) ")")
      }
    }
  ' </dev/null
}

# Print fstab syntax, option, type and source issues as FAIL/WARN lines.
core_fstab_audit() {
  local fstab="${1:-/etc/fstab}"
  [ -r "$fstab" ] || return 0
  awk '
    function out(kind, msg) { print kind " " msg }
    function audit_options(opts, lineno,   n, a, i, tok, ro, rw, seen) {
      if (opts == "") { out("FAIL", "fstab line " lineno " has empty options"); return }
      if (opts ~ /^,/ || opts ~ /,$/ || opts ~ /,,/) {
        out("FAIL", "fstab line " lineno " has an empty mount option token")
      }
      n = split(opts, a, ",")
      for (i = 1; i <= n; i++) {
        tok = a[i]
        if (tok == "") continue
        if (tok !~ /^[A-Za-z0-9_][A-Za-z0-9._=:\/+-]*$/) {
          out("FAIL", "fstab line " lineno " has invalid mount option token: " tok)
        }
        if (tok == "ro") ro = 1
        if (tok == "rw") rw = 1
        if (tok in seen) out("WARN", "fstab line " lineno " repeats mount option " tok)
        seen[tok] = 1
      }
      if (ro && rw) out("FAIL", "fstab line " lineno " has conflicting ro and rw options")
    }
    BEGIN {
      split("ext2 ext3 ext4 xfs btrfs vfat msdos fat exfat ntfs ntfs3 f2fs swap auto none tmpfs proc sysfs devpts overlay squashfs iso9660 udf nfs nfs4 cifs 9p fuse", fslist, " ")
      for (i in fslist) known[fslist[i]] = 1
    }
    {
      if ($0 ~ /^[ \t]*$/ || $0 ~ /^[ \t]*#/) next
      line = $0
      sub(/#.*/, "", line)
      n = split(line, f)
      if (n < 4) {
        out("FAIL", "fstab line " NR " has fewer than 4 fields")
        next
      }
      if (n < 6) out("FAIL", "fstab line " NR " has fewer than 6 fields")
      spec = f[1]; mp = f[2]; type = f[3]; opts = f[4]
      if (spec == "") out("FAIL", "fstab line " NR " has an empty source")
      else if (spec ~ /^(UUID|PARTUUID|LABEL)=$/) {
        out("FAIL", "fstab line " NR " has an empty filesystem identifier")
      } else if (spec ~ /^\/dev\/(sd|hd|vd|xvd)[a-z]/ && spec !~ /^\/dev\/disk\//) {
        out("WARN", "fstab line " NR " uses an unstable kernel device path " spec " (prefer UUID=, PARTUUID= or LABEL=)")
      } else if (spec !~ /^(UUID|PARTUUID|LABEL)=/ && spec !~ /^\/dev\// && spec !~ /^\// && spec !~ /^[A-Za-z][A-Za-z0-9._-]*$/) {
        out("FAIL", "fstab line " NR " has an invalid source identifier: " spec)
      }
      if (mp != "none" && mp != "swap" && substr(mp, 1, 1) != "/") {
        out("FAIL", "fstab line " NR " mountpoint is not absolute: " mp)
      }
      if (mp ~ /(^|\/)\.\.(\/|$)/) out("FAIL", "fstab line " NR " mountpoint contains a .. component")
      if (mp != "none" && mp != "swap") {
        if (mp in seen_mp) out("FAIL", "duplicate fstab mountpoint " mp)
        seen_mp[mp] = 1
      }
      if (spec in seen_spec && mp != "none" && mp != "swap") {
        out("WARN", "fstab line " NR " repeats source " spec)
      }
      seen_spec[spec] = 1
      if (type == "") out("FAIL", "fstab line " NR " has an empty filesystem type")
      else if (!(type in known)) out("FAIL", "fstab line " NR " has unsupported filesystem type: " type)
      audit_options(opts, NR)
      if (n >= 5 && f[5] !~ /^[0-9]+$/) out("FAIL", "fstab line " NR " dump field is not numeric")
      if (n >= 6) {
        if (f[6] !~ /^[0-9]+$/) out("FAIL", "fstab line " NR " pass field is not numeric")
        else if (f[6] + 0 > 2) out("FAIL", "fstab line " NR " pass field must be 0, 1 or 2")
      }
    }
  ' "$fstab"
}

# Audit one fstab entry (single line).
core_fstab_entry_audit() {
  local line="${1:-}"
  case "$line" in
    ''|'#'*)
      echo "FAIL entry is empty or a comment"
      return 0
      ;;
  esac
  if [[ "$line" == *[[:cntrl:]]* ]]; then
    echo "FAIL entry contains control characters"
    return 0
  fi
  core_fstab_audit <(printf '%s\n' "$line")
}

# Emit the original fstab text followed by a validated entry.
core_fstab_render_add() {
  local file="${1:-}" entry="${2:-}"
  awk '1' "$file"
  printf '%s\n' "$entry"
}

# Emit fstab text with the entry for mountpoint removed; exit 1 if absent.
core_fstab_render_remove() {
  local file="${1:-}" target="${2:-}"
  awk -v target="$target" '
    {
      line = $0
      if (line ~ /^[ \t]*$/ || line ~ /^[ \t]*#/) { print line; next }
      n = split(line, f)
      if (n >= 2 && f[2] == target) { found = 1; next }
      print line
    }
    END { if (!found) exit 1 }
  ' "$file"
}

# Filesystem checker selection for diagnostic and repair modes.
core_fsck_tool_for() {
  case "${1:-}" in
    ext2|ext3|ext4) echo "e2fsck" ;;
    vfat|msdos|fat) echo "fsck.vfat" ;;
    xfs) echo "xfs_repair" ;;
    btrfs) echo "btrfs" ;;
    *) return 1 ;;
  esac
}

core_fsck_repair_args() {
  case "${1:-}" in
    ext2|ext3|ext4) echo "-f -y" ;;
    vfat|msdos|fat) echo "-a" ;;
    xfs) echo "" ;;
    btrfs) echo "check --repair" ;;
    *) return 1 ;;
  esac
}

# Arguments for read-only diagnostics; $2 is 1 when the filesystem is mounted.
core_fsck_diagnostic_args() {
  local mounted="${2:-0}"
  case "${1:-}" in
    ext2|ext3|ext4)
      if [ "$mounted" = "1" ]; then printf '%s\n' "-n"; else printf '%s\n' "-f -n"; fi
      ;;
    vfat|msdos|fat) printf '%s\n' "-n" ;;
    xfs) printf '%s\n' "-n" ;;
    btrfs) printf '%s\n' "check --readonly" ;;
    *) return 1 ;;
  esac
}

# Largest free region from parted machine output (unit MiB), as start end size.
core_parted_largest_free() {
  awk -F: '
    function num(s) { gsub(/[^0-9.]/, "", s); return s + 0 }
    /^BYT;/ { next }
    NF >= 5 {
      flag = $5
      gsub(/;/, "", flag)
      if (flag == "free") {
        start = num($2); end = num($3); size = num($4)
        if (size > best) { best = size; bs = start; be = end; found = 1 }
      }
    }
    END { if (found) printf "%.2f %.2f %.2f\n", bs, be, best }
  '
}

# Partition path for disk and partition number.
core_partition_path() {
  local disk="$1" num="$2"
  case "$disk" in
    *[0-9]) printf '%sp%s\n' "$disk" "$num" ;;
    *) printf '%s%s\n' "$disk" "$num" ;;
  esac
}

# Audit GRUB configuration references. Prints FAIL lines; uuid may be empty.
core_grub_audit() {
  local cfg="${1:-}" uuid="${2:-}"
  [ -s "$cfg" ] || { echo "FAIL grub.cfg is missing or empty"; return 0; }
  if [ ! -r "$cfg" ]; then
    echo "WARN grub.cfg is not readable by this user; GRUB reference checks skipped (run as root)"
    return 0
  fi
  grep -q '^[[:space:]]*menuentry ' "$cfg" || echo "FAIL grub.cfg has no menuentry"
  grep -q 'vmlinuz-' "$cfg" || echo "FAIL grub.cfg does not reference a Linux kernel"
  grep -q 'initrd' "$cfg" || echo "FAIL grub.cfg does not reference an initramfs"
  if [ -n "$uuid" ]; then
    grep -qiF "$uuid" "$cfg" || echo "FAIL grub.cfg does not reference root UUID $uuid"
  fi
}

# LVM VG/LV name validation shared by storage commands and the installer.
core_lvm_name_valid() {
  local name="${1:-}"
  [ -n "$name" ] && [ "${#name}" -le 127 ] || return 1
  case "$name" in
    -*) return 1 ;;
  esac
  [[ "$name" =~ ^[A-Za-z0-9._+-]+$ ]]
}

# Kernel device-mapper path for an LVM logical volume (hyphens are doubled).
core_lvm_mapper_path() {
  local vg="${1:-}" lv="${2:-}"
  [ -n "$vg" ] && [ -n "$lv" ] || return 1
  printf '/dev/mapper/%s-%s\n' "${vg//-/--}" "${lv//-/--}"
}

# Active LUKS keyslot numbers from `cryptsetup luksDump` text on stdin.
core_luks_active_slots() {
  awk '
    /^[[:space:]]+[0-9]+:[[:space:]]*(luks|LUKS)[0-9]*[[:space:]]*$/ {
      s = $1
      sub(/:$/, "", s)
      print s
      next
    }
    /^Key Slot [0-9]+:[[:space:]]*ENABLED/ {
      s = $3
      sub(/:$/, "", s)
      print s
    }
  ' | sort -n
}

# Count active LUKS keyslots in luksDump text on stdin.
core_luks_keyslot_count() {
  core_luks_active_slots | awk 'NF { n++ } END { print n + 0 }'
}

# Partition type identifier validation: GPT GUIDs and MBR two-digit codes.
core_partition_type_valid() {
  case "${1:-}" in
    gpt)
      [[ "${2:-}" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]
      ;;
    msdos)
      [[ "${2:-}" =~ ^[0-9A-Fa-f]{2}$ ]]
      ;;
    *)
      return 1
      ;;
  esac
}

# Summarize Linux software RAID arrays from /proc/mdstat text on stdin.
# Output: "<mdN> state=<state> level=<level> members=<configured>/<active> status=<chars> health=<ok|degraded|inactive>"
core_mdstat_summary() {
  awk '
    function reset() {
      name = ""; state = ""; level = ""; total = ""; active = ""; status = ""; failed = 0
    }
    function emit() {
      if (name == "") return
      health = "ok"
      if (state != "active") health = "inactive"
      else if (failed || (total != "" && active != "" && active + 0 < total + 0)) health = "degraded"
      else if (status ~ /_/) health = "degraded"
      m = "unknown"
      if (total != "" && active != "") m = total "/" active
      s = status
      if (s == "") s = "unknown"
      printf "%s state=%s level=%s members=%s status=%s health=%s\n", name, (state == "" ? "unknown" : state), (level == "" ? "unknown" : level), m, s, health
      reset()
    }
    /^md[0-9]+[[:space:]]*:/ {
      emit()
      name = $1
      state = $3
      level = $4
      if ($0 ~ /\(F\)/) failed = 1
      in_array = 1
      next
    }
    in_array && /^[[:space:]]/ {
      if ($0 ~ /\(F\)/) failed = 1
      for (i = 1; i <= NF; i++) {
        tok = $i
        if (tok ~ /^\[[0-9]+\/[0-9]+\]$/) {
          gsub(/[\[\]]/, "", tok)
          split(tok, parts, "/")
          total = parts[1]; active = parts[2]
        } else if (tok ~ /^\[[U_]+\]$/) {
          status = tok
          gsub(/[\[\]]/, "", status)
        }
      }
      if (total != "") { emit(); in_array = 0 }
      next
    }
    /^[^[:space:]]/ && !/^md[0-9]+[[:space:]]*:/ { if (in_array) emit(); in_array = 0 }
    END { if (in_array || name != "") emit() }
  '
}
