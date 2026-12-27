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

# Print fstab syntax issues as FAIL/WARN lines.
core_fstab_audit() {
  local fstab="${1:-/etc/fstab}"
  [ -r "$fstab" ] || return 0
  awk '
    function out(kind, msg) { print kind " " msg }
    {
      if ($0 ~ /^[ \t]*$/ || $0 ~ /^[ \t]*#/) next
      line = $0
      sub(/#.*/, "", line)
      n = split(line, f)
      if (n < 4) {
        out("FAIL", "fstab line " NR " has fewer than 4 fields")
        next
      }
      if (n != 6) out("WARN", "fstab line " NR " does not have 6 fields")
      spec = f[1]; mp = f[2]; type = f[3]; opts = f[4]
      if (spec == "") out("FAIL", "fstab line " NR " has an empty source")
      if (mp != "none" && mp != "swap" && substr(mp, 1, 1) != "/") {
        out("FAIL", "fstab line " NR " mountpoint is not absolute: " mp)
      }
      if (mp != "none" && mp != "swap") {
        if (mp in seen_mp) out("FAIL", "duplicate fstab mountpoint " mp)
        seen_mp[mp] = 1
      }
      if (type == "") out("FAIL", "fstab line " NR " has an empty filesystem type")
      if (opts == "") out("FAIL", "fstab line " NR " has empty options")
      if (n >= 5 && f[5] !~ /^[0-9]+$/) out("FAIL", "fstab line " NR " dump field is not numeric")
      if (n >= 6 && f[6] !~ /^[0-9]+$/) out("FAIL", "fstab line " NR " pass field is not numeric")
    }
  ' "$fstab"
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
