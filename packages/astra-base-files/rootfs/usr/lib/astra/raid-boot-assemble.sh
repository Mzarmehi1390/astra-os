#!/bin/bash
# Assemble only MD RAID arrays explicitly listed in the Astra managed block of
# /etc/mdadm/mdadm.conf. Never starts an array unless all configured members
# are visible, so a missing member leaves the array inactive for manual
# diagnosis instead of silently starting a degraded array.
set -u
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

CONF="/etc/mdadm/mdadm.conf"
STATUS="/run/astra-raid-assemble.log"
: > "$STATUS" 2>/dev/null || true

log() {
  printf 'astra-raid-assemble: %s\n' "$*"
  printf 'astra-raid-assemble: %s\n' "$*" >> "$STATUS" 2>/dev/null || true
}

[ -r "$CONF" ] || exit 0
grep -q '^# BEGIN ASTRA MANAGED ARRAYS$' "$CONF" || exit 0
command -v mdadm >/dev/null 2>&1 || { log "mdadm is not installed; skipping"; exit 0; }
command -v udevadm >/dev/null 2>&1 && udevadm settle --timeout=15 >/dev/null 2>&1 || true

normalize_uuid() {
  printf '%s' "$1" | tr 'A-F' 'a-f'
}

mdstat_has_array() {
  local name="$1"
  [ -r /proc/mdstat ] && awk -v n="$name" '$1 == n && $2 == ":" { found = 1 } END { exit !found }' /proc/mdstat
}

find_active_by_uuid() {
  local want="$1" active active_uuid
  while IFS= read -r active; do
    [ -n "$active" ] || continue
    active_uuid="$(mdadm --detail "/dev/$active" 2>/dev/null | awk '/^[[:space:]]*UUID[[:space:]]*:/ { sub(/^[^:]*:[[:space:]]*/, ""); gsub(/[[:space:]]/, ""); print; exit }' | tr 'A-F' 'a-f')"
    [ "$active_uuid" = "$want" ] || continue
    printf '/dev/%s\n' "$active"
    return 0
  done < <(awk '$1 ~ /^md[0-9]+$/ && $2 == ":" { print $1 }' /proc/mdstat 2>/dev/null)
  return 1
}

array_in_use() {
  local dev="$1" name="${1#/dev/}"
  if findmnt -nr -o TARGET -S "$dev" 2>/dev/null | grep -q .; then
    return 0
  fi
  if lsblk -nrpo NAME,MOUNTPOINTS "$dev" 2>/dev/null | awk 'NF >= 2 { found = 1 } END { exit !found }'; then
    return 0
  fi
  if [ -d "/sys/class/block/$name/holders" ] && [ -n "$(ls -A "/sys/class/block/$name/holders" 2>/dev/null)" ]; then
    return 0
  fi
  if [ -r /proc/swaps ] && grep -q "^${dev}[[:space:]]" /proc/swaps; then
    return 0
  fi
  return 1
}

assemble_array() {
  local array="$1" uuid="$2" dev uuid_dev ndev count=0 match=""
  local -a devs=()
  if mdstat_has_array "${array#/dev/}"; then
    log "array $array already active"
    return 0
  fi
  if match="$(find_active_by_uuid "$uuid")"; then
    if array_in_use "$match"; then
      log "array $array already active as $match (UUID matches, in use); keeping $match"
      return 0
    fi
    log "array $array active as $match (UUID matches, unused); stopping it to assemble under the configured name"
    if ! mdadm --stop "$match" >>"$STATUS" 2>&1; then
      log "array $array could not stop $match; manual recovery required"
      return 0
    fi
    command -v udevadm >/dev/null 2>&1 && udevadm settle >/dev/null 2>&1 || true
  fi
  ndev=""
  while IFS= read -r dev; do
    [ -n "$dev" ] || continue
    [ -b "$dev" ] || continue
    uuid_dev="$(mdadm --examine "$dev" 2>/dev/null | awk '/^[[:space:]]*Array UUID[[:space:]]*:/ { sub(/^[^:]*:[[:space:]]*/, ""); gsub(/[[:space:]]/, ""); print; exit }' | tr 'A-F' 'a-f')"
    [ "$uuid_dev" = "$uuid" ] || continue
    devs+=("$dev")
    count=$((count + 1))
    if [ -z "$ndev" ]; then
      ndev="$(mdadm --examine "$dev" 2>/dev/null | awk '/^[[:space:]]*Raid Devices[[:space:]]*:/ { sub(/^[^:]*:[[:space:]]*/, ""); gsub(/[^0-9]/, ""); print; exit }')"
    fi
  done < <(lsblk -nrpo PATH,FSTYPE 2>/dev/null | awk '$2 == "linux_raid_member" { print $1 }')
  case "$ndev" in ''|*[!0-9]*) ndev=0 ;; esac
  if [ "$count" -lt 1 ] || [ "$ndev" -lt 1 ] || [ "$count" -lt "$ndev" ]; then
    log "array $array incomplete (visible_members=$count configured=${ndev:-unknown}); not starting degraded; manual recovery required"
    return 0
  fi
  if mdadm --assemble "$array" --uuid "$uuid" "${devs[@]}" >>"$STATUS" 2>&1; then
    command -v udevadm >/dev/null 2>&1 && udevadm settle >/dev/null 2>&1 || true
    if mdstat_has_array "${array#/dev/}"; then
      log "array $array active members=$count/$ndev"
    else
      log "array $array assemble command returned success but array is not active"
    fi
  else
    log "array $array assembly failed; inspect /proc/mdstat and 'astra-ctl storage raid diagnose'"
  fi
}

inblock=0
arrays=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    '# BEGIN ASTRA MANAGED ARRAYS') inblock=1; continue ;;
    '# END ASTRA MANAGED ARRAYS') inblock=0; continue ;;
  esac
  [ "$inblock" -eq 1 ] || continue
  case "$line" in ''|'#'*) continue ;; esac
  # shellcheck disable=SC2086
  set -- $line
  if [ "${1:-}" != "ARRAY" ]; then
    log "invalid managed line ignored: $line"
    continue
  fi
  array="${2:-}"
  uuid=""
  for token in "$@"; do
    case "$token" in
      UUID=*) uuid="${token#UUID=}" ;;
    esac
  done
  if ! [[ "$array" =~ ^/dev/md[0-9]+$ ]] || ! [[ "$uuid" =~ ^[0-9A-Fa-f]{8}(:[0-9A-Fa-f]{8}){3}$ ]]; then
    log "invalid managed ARRAY entry ignored: $line"
    continue
  fi
  uuid="$(normalize_uuid "$uuid")"
  arrays=$((arrays + 1))
  assemble_array "$array" "$uuid"
done < "$CONF"
log "managed arrays processed=$arrays"
exit 0
