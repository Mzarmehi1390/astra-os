#!/bin/bash
# system-lib.sh — operational process, service, network, package and
# configuration-recovery commands for astra-ctl.
# Mature Linux tools (ps, /proc, kill, renice, prlimit, systemctl, journalctl,
# nmcli, ip, apt-get, dpkg, apt-mark, tar) perform the real work; this library
# validates inputs, enforces privilege boundaries, confirms disruptive actions
# and never prints credentials.

SYSTEM_CONFIG_BACKUP_DIR="/var/backups/astra/config"
SYSTEM_NETWORK_BACKUP_DIR="/var/backups/astra/network"
SYSTEM_PACKAGE_MIN_FREE_KIB="${SYSTEM_PACKAGE_MIN_FREE_KIB:-51200}"
SYSTEM_SIGNAL_ALLOWLIST="TERM KILL HUP INT USR1 USR2 CONT STOP"
SYSTEM_BACKUP_MANIFEST="astra-backup-manifest.txt"
SYSTEM_BACKUP_CIPHER="aes-256-cbc"
SYSTEM_BACKUP_PBKDF2_ITER="${SYSTEM_BACKUP_PBKDF2_ITER:-200000}"
SYSTEM_BACKUP_MIN_FREE_KIB="${SYSTEM_BACKUP_MIN_FREE_KIB:-10240}"
SYSTEM_BACKUP_PASSPHRASE=""

system_require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "astra-ctl ${1:-system}: must run as root" >&2
    return 1
  fi
}

system_confirm() {
  local yes="${1:-0}" message="${2:-Proceed?}"
  [ "$yes" -eq 1 ] && return 0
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

system_valid_pid() {
  local pid="${1:-}"
  [[ "$pid" =~ ^[0-9]{1,7}$ ]] || return 1
  [ "$pid" -gt 0 ] 2>/dev/null || return 1
  [ "$pid" -le 4194304 ] 2>/dev/null || return 1
  return 0
}

system_valid_signal() {
  local sig="${1:-}" s
  sig="$(printf '%s' "$sig" | tr '[:lower:]' '[:upper:]')"
  sig="${sig#SIG}"
  for s in $SYSTEM_SIGNAL_ALLOWLIST; do
    if [ "$sig" = "$s" ]; then
      printf '%s\n' "$sig"
      return 0
    fi
  done
  return 1
}

system_valid_nice() {
  local value="${1:-}"
  [[ "$value" =~ ^-?[0-9]{1,2}$ ]] || return 1
  [ "$value" -ge -20 ] 2>/dev/null && [ "$value" -le 19 ] 2>/dev/null
}

system_valid_unit_name() {
  local unit="${1:-}"
  [ -n "$unit" ] && [ "${#unit}" -le 256 ] || return 1
  case "$unit" in
    -*|*/*|*..*|*' '*|*$'\t'*|*$'\n'*|*$'\r'*) return 1 ;;
  esac
  [[ "$unit" =~ ^[A-Za-z0-9][A-Za-z0-9_.@:-]*$ ]]
}

system_valid_pkg() {
  local pkg="${1:-}"
  [ -n "$pkg" ] && [ "${#pkg}" -le 80 ] || return 1
  [[ "$pkg" =~ ^[a-z0-9][a-z0-9+.-]*$ ]]
}

system_valid_ipv4() {
  local ip="${1:-}" o a b c d
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r a b c d <<<"$ip"
  for o in "$a" "$b" "$c" "$d"; do
    case "$o" in
      0|[1-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-5]) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

system_valid_ipv6() {
  local ip="${1:-}"
  [ -n "$ip" ] && [ "${#ip}" -le 45 ] || return 1
  case "$ip" in
    *:*:*) ;;
    *) return 1 ;;
  esac
  case "$ip" in
    0x*|*%*|*' '*|*$'\t'*|*$'\n'*|*[G-Zg-z_]*) return 1 ;;
  esac
  [[ "$ip" =~ ^[0-9A-Fa-f:.]+$ ]]
}

system_valid_ipv4_cidr() {
  local value="${1:-}" addr prefix
  case "$value" in */*) ;; *) return 1 ;; esac
  case "${value#*/}" in */*) return 1 ;; esac
  addr="${value%%/*}"
  prefix="${value#*/}"
  system_valid_ipv4 "$addr" || return 1
  [[ "$prefix" =~ ^[0-9]{1,2}$ ]] && [ "$prefix" -le 32 ] 2>/dev/null
}

system_valid_ipv6_cidr() {
  local value="${1:-}" addr prefix
  case "$value" in */*) ;; *) return 1 ;; esac
  addr="${value%%/*}"
  prefix="${value#*/}"
  system_valid_ipv6 "$addr" || return 1
  [[ "$prefix" =~ ^[0-9]{1,3}$ ]] && [ "$prefix" -le 128 ] 2>/dev/null
}

system_valid_host() {
  local host="${1:-}"
  if system_valid_ipv4 "$host" || system_valid_ipv6 "$host"; then
    return 0
  fi
  [ -n "$host" ] && [ "${#host}" -le 253 ] || return 1
  case "$host" in
    -*|*-|*..*|*.*.|.*|*[!A-Za-z0-9.-]*) return 1 ;;
  esac
  return 0
}

system_normalize_dns_list() {
  local raw="${1:-}" entry out=""
  [ -n "$raw" ] || return 1
  for entry in $(printf '%s' "$raw" | tr ',' ' '); do
    if ! system_valid_ipv4 "$entry" && ! system_valid_ipv6 "$entry"; then
      return 1
    fi
    out="${out:+$out }$entry"
  done
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

system_valid_connection_name() {
  local name="${1:-}"
  [ -n "$name" ] && [ "${#name}" -le 128 ] || return 1
  case "$name" in
    -*) return 1 ;;
    *[[:cntrl:]]*) return 1 ;;
  esac
  return 0
}

system_valid_ssid() {
  local ssid="${1:-}"
  [ -n "$ssid" ] && [ "${#ssid}" -le 128 ] || return 1
  case "$ssid" in
    *[[:cntrl:]]*) return 1 ;;
  esac
  return 0
}

system_backup_destination_valid() {
  local dest="${1:-}" canon
  [ -n "$dest" ] || return 1
  case "$dest" in
    /*) ;;
    *) return 1 ;;
  esac
  [ -d "$dest" ] || return 1
  [ -b "$dest" ] && return 1
  canon="$(readlink -f -- "$dest" 2>/dev/null || true)"
  [ -n "$canon" ] && [ -d "$canon" ] || return 1
  case "$canon" in
    /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/boot|/boot/efi|/etc|/etc/*|/usr|/usr/*)
      return 1
      ;;
    /mnt|/mnt/*|/media|/media/*|/run/media|/run/media/*) return 0 ;;
  esac
  if command -v findmnt >/dev/null 2>&1; then
    if findmnt -rn -o TARGET 2>/dev/null | awk -v d="$canon" '$0 == d { found = 1 } END { exit !found }'; then
      return 0
    fi
  fi
  return 1
}

# Optional backup encryption passphrase rules (never passed in argv).
system_valid_backup_passphrase() {
  local pass="${1:-}"
  [ "${#pass}" -ge 8 ] && [ "${#pass}" -le 128 ] || return 1
  case "$pass" in
    *[[:cntrl:]]*) return 1 ;;
  esac
  return 0
}

# Read one passphrase line from stdin when --passphrase-stdin is used.
system_backup_read_passphrase() {
  local pass=""
  IFS= read -r pass || true
  pass="${pass%$'\r'}"
  if ! system_valid_backup_passphrase "$pass"; then
    echo "backup passphrase on stdin must be 8-128 printable characters" >&2
    return 1
  fi
  SYSTEM_BACKUP_PASSPHRASE="$pass"
  return 0
}

system_backup_is_encrypted_file() {
  local file="$1"
  [ -f "$file" ] && [ -r "$file" ] || return 1
  [ "$(LC_ALL=C head -c 8 "$file" 2>/dev/null || true)" = "Salted__" ]
}

system_backup_require_openssl() {
  command -v openssl >/dev/null 2>&1 || { echo "openssl is required for encrypted backups" >&2; return 1; }
}

# Encrypt IN to OUT (mode 0600) with a passphrase supplied over stdin only,
# then decrypt and compare once so a corrupt encrypted archive is never
# published as a successful backup.
system_backup_encrypt_file() {
  local in="$1" out="$2" verify="" rc=0
  system_backup_require_openssl || return 1
  [ -n "$SYSTEM_BACKUP_PASSPHRASE" ] || { echo "no backup passphrase loaded" >&2; return 1; }
  rm -f "$out"
  if ! printf '%s\n' "$SYSTEM_BACKUP_PASSPHRASE" | openssl enc -"$SYSTEM_BACKUP_CIPHER" \
      -pbkdf2 -iter "$SYSTEM_BACKUP_PBKDF2_ITER" -salt -in "$in" -out "$out" -pass stdin; then
    rm -f "$out"
    return 1
  fi
  chmod 0600 "$out" 2>/dev/null || true
  [ -s "$out" ] || { rm -f "$out"; return 1; }
  verify="$(mktemp /run/astra-backup-verify.XXXXXX)" || { rm -f "$out"; return 1; }
  chmod 0600 "$verify"
  if ! printf '%s\n' "$SYSTEM_BACKUP_PASSPHRASE" | openssl enc -d -"$SYSTEM_BACKUP_CIPHER" \
      -pbkdf2 -iter "$SYSTEM_BACKUP_PBKDF2_ITER" -in "$out" -out "$verify" -pass stdin; then
    rc=1
  elif ! cmp -s "$in" "$verify"; then
    rc=1
  fi
  rm -f "$verify"
  if [ "$rc" -ne 0 ]; then
    rm -f "$out"
    echo "encrypted backup verification failed" >&2
    return 1
  fi
  return 0
}

system_backup_decrypt_file() {
  local in="$1" out="$2"
  system_backup_require_openssl || return 1
  [ -n "$SYSTEM_BACKUP_PASSPHRASE" ] || { echo "no backup passphrase loaded" >&2; return 1; }
  rm -f "$out"
  if ! printf '%s\n' "$SYSTEM_BACKUP_PASSPHRASE" | openssl enc -d -"$SYSTEM_BACKUP_CIPHER" \
      -pbkdf2 -iter "$SYSTEM_BACKUP_PBKDF2_ITER" -in "$in" -out "$out" -pass stdin; then
    rm -f "$out"
    return 1
  fi
  chmod 0600 "$out" 2>/dev/null || true
  [ -s "$out" ]
}

# Structured metadata inside archives ties a restore to the system that made
# it (hostname + machine-id) and to the archive kind/schema.
system_backup_write_manifest() {
  local dir="$1" kind="$2" machine_id="" host="unknown"
  [ -r /etc/machine-id ] && machine_id="$(tr -d '[:space:]' < /etc/machine-id 2>/dev/null || true)"
  [ -r /etc/hostname ] && host="$(tr -d '\r\n' < /etc/hostname 2>/dev/null || true)"
  [ -n "$host" ] || host="unknown"
  {
    printf 'format=astra-%s-backup-v1\n' "$kind"
    printf 'kind=%s\n' "$kind"
    printf 'schema=1\n'
    printf 'hostname=%s\n' "$host"
    printf 'machine_id=%s\n' "$machine_id"
    printf 'created_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'root_uuid=%s\n' "$(findmnt -n -o UUID / 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
  } > "$dir/$SYSTEM_BACKUP_MANIFEST"
  chmod 0600 "$dir/$SYSTEM_BACKUP_MANIFEST"
}

system_backup_manifest_value() {
  local file="$1" key="$2"
  [ -n "$key" ] || return 1
  tar -xOf "$file" "$SYSTEM_BACKUP_MANIFEST" 2>/dev/null | awk -F= -v k="$key" '$1 == k { sub(/^[^=]*=/, ""); print; exit }'
}

# Verify archive identity before restore. Legacy archives without a manifest
# are accepted with a warning; new archives must match kind/schema and, unless
# --allow-foreign is given, the current machine-id.
system_backup_check_identity() {
  local file="$1" kind="$2" allow_foreign="${3:-0}" manifest fmt mkind schema mid current host
  manifest="$(tar -tf "$file" 2>/dev/null | grep -xF "$SYSTEM_BACKUP_MANIFEST" || true)"
  if [ -z "$manifest" ]; then
    echo "WARN backup archive has no manifest (legacy format); system identity was not verified"
    return 0
  fi
  fmt="$(system_backup_manifest_value "$file" format)"
  mkind="$(system_backup_manifest_value "$file" kind)"
  schema="$(system_backup_manifest_value "$file" schema)"
  mid="$(system_backup_manifest_value "$file" machine_id)"
  host="$(system_backup_manifest_value "$file" hostname)"
  if [ "$fmt" != "astra-${kind}-backup-v1" ] || [ "$mkind" != "$kind" ] || [ "$schema" != "1" ]; then
    echo "astra-ctl ${kind} restore: archive manifest format/kind mismatch (format=${fmt:-missing} kind=${mkind:-missing} schema=${schema:-missing})" >&2
    return 1
  fi
  current="$(tr -d '[:space:]' < /etc/machine-id 2>/dev/null || true)"
  if [ -n "$mid" ] && [ -n "$current" ] && [ "$mid" != "$current" ] && [ "$allow_foreign" != "1" ]; then
    echo "astra-ctl ${kind} restore: backup was created on a different system (backup hostname=${host:-unknown} machine_id=$mid current_machine_id=$current); pass --allow-foreign for disaster recovery onto a new system" >&2
    return 2
  fi
  if [ -n "$mid" ] && [ -n "$current" ] && [ "$mid" != "$current" ]; then
    echo "WARN restoring a backup from another system (hostname=${host:-unknown}) with --allow-foreign"
  fi
  return 0
}

# Validate destination media availability, permissions, filesystem type,
# read-write mount and free space for estimated archive size.
system_backup_destination_check() {
  local dest="$1" needed_kib="${2:-0}" mode="" fstype="" opts="" avail="" required probe total
  [ -d "$dest" ] || { echo "backup destination does not exist: $dest" >&2; return 1; }
  mode="$(stat -c '%a' "$dest" 2>/dev/null || true)"
  if [[ "$mode" =~ ^[0-7]{3,4}$ ]]; then
    total=$(( 8#$mode ))
    if (( (total & 8#022) != 0 )); then
      echo "backup destination is group/world writable: $dest (mode $mode; use a private directory such as 0700/0755 root-owned)" >&2
      return 1
    fi
  fi
  if command -v findmnt >/dev/null 2>&1; then
    fstype="$(findmnt -rn -o FSTYPE -T "$dest" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
    opts="$(findmnt -rn -o OPTIONS -T "$dest" 2>/dev/null | head -n 1)"
  fi
  case "$fstype" in
    ext2|ext3|ext4|xfs|btrfs|vfat|exfat|ntfs|ntfs3|fuseblk|tmpfs) ;;
    *) echo "backup destination filesystem is missing or unsupported: $dest (fstype=${fstype:-unknown})" >&2; return 1 ;;
  esac
  case ",$opts," in
    *,ro,*) echo "backup destination is on a read-only mount: $dest" >&2; return 1 ;;
  esac
  avail="$(df -Pk "$dest" 2>/dev/null | awk 'NR == 2 { print $4 }')"
  [[ "$avail" =~ ^[0-9]+$ ]] || avail=0
  required=$(( needed_kib + SYSTEM_BACKUP_MIN_FREE_KIB ))
  if [ "$avail" -lt "$required" ]; then
    echo "insufficient free space on backup destination $dest (available ${avail} KiB, required ${required} KiB including ${SYSTEM_BACKUP_MIN_FREE_KIB} KiB reserve)" >&2
    return 1
  fi
  probe="$(mktemp "$dest/.astra-backup-probe.XXXXXX" 2>/dev/null)" || { echo "backup destination is not writable: $dest" >&2; return 1; }
  rm -f "$probe"
  return 0
}

system_backup_paths_size_kib() {
  local total=0 path target size
  for path in "$@"; do
    case "$path" in
      /*) target="$path" ;;
      *) target="/$path" ;;
    esac
    [ -e "$target" ] || continue
    size="$(du -sk "$target" 2>/dev/null | awk 'NR == 1 { print $1 }')"
    [[ "$size" =~ ^[0-9]+$ ]] || size=0
    total=$(( total + size ))
  done
  printf '%s\n' "$total"
}

system_backup_media_summary() {
  local dest="$1" fstype="" src_root="" src_dest="" same="unknown"
  if command -v findmnt >/dev/null 2>&1; then
    fstype="$(findmnt -rn -o FSTYPE -T "$dest" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
    src_root="$(findmnt -rn -o SOURCE -T / 2>/dev/null | head -n 1 | tr -d '[:space:]')"
    src_dest="$(findmnt -rn -o SOURCE -T "$dest" 2>/dev/null | head -n 1 | tr -d '[:space:]')"
    if [ -n "$src_root" ] && [ -n "$src_dest" ]; then
      if [ "$src_root" = "$src_dest" ]; then same="yes"; else same="no"; fi
    fi
  fi
  printf 'Backup media: filesystem=%s same_filesystem_as_root=%s\n' "${fstype:-unknown}" "$same"
}

# ---------------------------------------------------------------- processes

system_process_usage() {
  cat <<'EOF'
Usage: astra-ctl process <command> [arguments]
  list [--filter TEXT]           List processes (PID, PPID, user, state, CPU, MEM, nice, command)
  search TEXT                    Search process names/arguments (case-insensitive)
  tree                           Show the process tree
  show PID                       Process details from /proc (status, cgroup, cmdline, limits)
  limits PID                     Show resource limits for a process
  zombies                        List zombie processes (state Z)
  orphans                        List terminal orphans reparented to PID 1
  diagnostics                    Resource-consumption diagnostics (load, memory, top processes)
  terminate PID [--force] --yes  Gracefully terminate (SIGTERM); --force sends SIGKILL
  signal PID SIGNAL --yes        Send SIGTERM|SIGKILL|SIGHUP|SIGINT|SIGUSR1|SIGUSR2|SIGCONT|SIGSTOP
  nice PID VALUE --yes           Set process niceness (-20..19)
  limit PID --nofile N|--nproc N --yes  Apply RLIMIT_NOFILE or RLIMIT_NPROC with prlimit
  cgroup-set UNIT [--memory-mib N] [--cpu-quota-percent N] --yes
                                 Apply systemd cgroup resource limits to a service/scope unit
EOF
}

system_process_mutations_guard() {
  local pid="$1" verb="$2"
  if [ "$pid" -eq 1 ]; then
    echo "astra-ctl process ${verb}: refusing to act on PID 1 (systemd)" >&2
    return 1
  fi
  if [ "$pid" -eq "$$" ]; then
    echo "astra-ctl process ${verb}: refusing to act on the astra-ctl process itself" >&2
    return 1
  fi
  return 0
}

system_process_list() {
  local filter="" sort="cpu" command
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --filter) [ "$#" -ge 2 ] || { echo "astra-ctl process list: --filter requires a value" >&2; return 2; }; filter="$2"; shift ;;
      --sort) [ "$#" -ge 2 ] || { echo "astra-ctl process list: --sort requires a value" >&2; return 2; }; sort="$2"; shift ;;
      -h|--help) system_process_usage; return 0 ;;
      *) echo "astra-ctl process list: unknown argument '$1'" >&2; return 2 ;;
    esac
    shift
  done
  case "$sort" in
    cpu) sort="-pcpu" ;;
    mem) sort="-pmem" ;;
    pid) sort="pid" ;;
    *) echo "astra-ctl process list: --sort must be cpu, mem or pid" >&2; return 2 ;;
  esac
  if [ -n "$filter" ]; then
    case "$filter" in
      *[[:cntrl:]]*) echo "astra-ctl process list: filter must not contain control characters" >&2; return 2 ;;
    esac
  fi
  command="ps -eo pid=,ppid=,user=,stat=,pcpu=,pmem=,rss=,nice=,comm=,args= --sort=$sort"
  echo "  PID  PPID USER       STAT   CPU%  MEM%    RSS NICE COMMAND"
  if [ -n "$filter" ]; then
    local rows count
    rows="$($command 2>/dev/null | awk -v t="$filter" 'BEGIN { t = tolower(t) } index(tolower($0), t)')" || return 1
    count="$(printf '%s\n' "$rows" | awk 'NF { n++ } END { print n + 0 }')"
    [ -n "$rows" ] && printf '%s\n' "$rows"
    echo "ASTRA-PROCESS: PASS action=list count=$count filter=set"
  else
    local rows count
    rows="$($command 2>/dev/null)" || return 1
    count="$(printf '%s\n' "$rows" | awk 'NF { n++ } END { print n + 0 }')"
    printf '%s\n' "$rows" >/dev/null || true
    $command 2>/dev/null || return 1
    echo "ASTRA-PROCESS: PASS action=list count=$count"
  fi
  return 0
}

system_process_tree() {
  local out
  if out="$(LC_ALL=C ps -eo pid=,ppid=,user=,stat=,comm= --forest 2>/dev/null)"; then
    echo "  PID  PPID USER       STAT COMMAND"
    printf '%s\n' "$out"
    echo "ASTRA-PROCESS: PASS action=tree"
    return 0
  fi
  echo "ASTRA-PROCESS: FAIL action=tree reason=ps-forest-unavailable"
  return 1
}

system_process_show() {
  local pid="${1:-}" status_file="/proc/${1:-}/status" pid_value
  if ! system_valid_pid "$pid"; then
    echo "astra-ctl process show: valid PID required" >&2
    return 2
  fi
  if [ ! -d "/proc/$pid" ]; then
    echo "astra-ctl process show: no such process: $pid" >&2
    return 1
  fi
  echo "PID: $pid"
  echo "PPID: $(awk '/^PPid:/ { print $2; exit }' "$status_file" 2>/dev/null)"
  echo "Name: $(awk '/^Name:/ { print $2; exit }' "$status_file" 2>/dev/null)"
  echo "State: $(awk '/^State:/ { sub(/^State:[ \t]*/, ""); print; exit }' "$status_file" 2>/dev/null)"
  echo "User/UID: $(awk '/^Uid:/ { print $2 " (real) " $3 " (effective)"; exit }' "$status_file" 2>/dev/null)"
  echo "Group/GID: $(awk '/^Gid:/ { print $2 " (real) " $3 " (effective)"; exit }' "$status_file" 2>/dev/null)"
  echo "Threads: $(awk '/^Threads:/ { print $2; exit }' "$status_file" 2>/dev/null)"
  echo "VmSize: $(awk '/^VmSize:/ { print $2 " " $3; exit }' "$status_file" 2>/dev/null)"
  echo "VmRSS: $(awk '/^VmRSS:/ { print $2 " " $3; exit }' "$status_file" 2>/dev/null)"
  echo "TTY: $(awk '/^Tty:/ { print $2; exit }' "$status_file" 2>/dev/null || true)"
  pid_value="$(readlink -f "/proc/$pid/exe" 2>/dev/null || true)"
  echo "Executable: ${pid_value:-unavailable}"
  echo "Command line: $(tr '\000' ' ' < "/proc/$pid/cmdline" 2>/dev/null | sed 's/[[:space:]]*$//')"
  echo "Cgroup:"
  sed 's/^/  /' "/proc/$pid/cgroup" 2>/dev/null || echo "  unavailable"
  echo "Children:"
  if command -v ps >/dev/null 2>&1; then
    local children
    children="$(ps -o pid=,comm= --ppid "$pid" 2>/dev/null || true)"
    if [ -n "$children" ]; then
      printf '%s\n' "$children" | sed 's/^/  /'
    else
      echo "  (none)"
    fi
  fi
  echo "Limits (from /proc/$pid/limits):"
  sed 's/^/  /' "/proc/$pid/limits" 2>/dev/null || echo "  unavailable"
  echo "ASTRA-PROCESS: PASS action=show pid=$pid"
  return 0
}

system_process_zombies() {
  local rows count
  rows="$(LC_ALL=C ps -eo pid=,ppid=,user=,stat=,comm= 2>/dev/null | awk '$4 ~ /^Z/')" || return 1
  count="$(printf '%s\n' "$rows" | awk 'NF { n++ } END { print n + 0 }')"
  if [ "$count" -gt 0 ]; then
    echo "  PID  PPID USER       STAT COMMAND"
    printf '%s\n' "$rows"
  else
    echo "No zombie processes found."
  fi
  echo "ASTRA-PROCESS: PASS action=zombies count=$count"
  return 0
}

system_process_orphans() {
  local rows count
  rows="$(LC_ALL=C ps -eo pid=,ppid=,user=,stat=,tty=,comm= 2>/dev/null | awk '$2 == 1 && $4 !~ /^Z/ && $5 != "?" && $5 != "0" && $5 != ""')" || return 1
  count="$(printf '%s\n' "$rows" | awk 'NF { n++ } END { print n + 0 }')"
  echo "Orphan candidates are terminal-attached processes reparented to PID 1 (their original parent exited)."
  if [ "$count" -gt 0 ]; then
    echo "  PID  PPID USER       STAT TTY COMMAND"
    printf '%s\n' "$rows"
  else
    echo "No orphaned terminal processes found."
  fi
  echo "ASTRA-PROCESS: PASS action=orphans count=$count"
  return 0
}

system_process_diagnostics() {
  local total zombies orphans threads load mem_total mem_avail pressure="unavailable" cgroup_status="unavailable"
  total="$(LC_ALL=C ps -eo stat= 2>/dev/null | awk 'NF { n++ } END { print n + 0 }')"
  zombies="$(LC_ALL=C ps -eo stat= 2>/dev/null | awk '$1 ~ /^Z/ { n++ } END { print n + 0 }')"
  orphans="$(LC_ALL=C ps -eo ppid=,stat=,tty= 2>/dev/null | awk '$1 == 1 && $2 !~ /^Z/ && $3 != "?" && $3 != "0" && $3 != "" { n++ } END { print n + 0 }')"
  threads="$(LC_ALL=C ps -eLf 2>/dev/null | awk 'NR > 1 { n++ } END { print n + 0 }')"
  load="$(awk '{ print $1 " " $2 " " $3 }' /proc/loadavg 2>/dev/null || echo unknown)"
  mem_total="$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo 2>/dev/null)"
  mem_avail="$(awk '/^MemAvailable:/ { print $2; exit }' /proc/meminfo 2>/dev/null)"
  if [ -r /proc/pressure/cpu ] || [ -r /proc/pressure/memory ]; then
    pressure="available"
  fi
  if [ -d /sys/fs/cgroup ]; then
    cgroup_status="mounted"
  fi
  echo "Processes: $total (threads: $threads)"
  echo "Zombies: $zombies"
  echo "Orphan candidates: $orphans"
  echo "Load average: $load"
  echo "Memory: $(( ${mem_total:-0} / 1024 )) MiB total, $(( ${mem_avail:-0} / 1024 )) MiB available"
  echo "Pressure stall info: $pressure"
  echo "cgroup filesystem: $cgroup_status"
  echo "Top CPU consumers:"
  LC_ALL=C ps -eo pid=,user=,pcpu=,pmem=,comm= --sort=-pcpu 2>/dev/null | head -n 5 | sed 's/^/  /'
  echo "Top memory consumers (RSS KiB):"
  LC_ALL=C ps -eo pid=,user=,rss=,comm= --sort=-rss 2>/dev/null | head -n 5 | sed 's/^/  /'
  echo "ASTRA-PROCESS: PASS action=diagnostics processes=$total zombies=$zombies orphans=$orphans"
  return 0
}

system_process_limits() {
  local pid="${1:-}"
  if ! system_valid_pid "$pid"; then
    echo "astra-ctl process limits: valid PID required" >&2
    return 2
  fi
  [ -r "/proc/$pid/limits" ] || { echo "astra-ctl process limits: cannot read limits for PID $pid" >&2; return 1; }
  echo "Resource limits for PID $pid:"
  sed 's/^/  /' "/proc/$pid/limits"
  echo "ASTRA-PROCESS: PASS action=limits pid=$pid"
}

system_process_terminate() {
  local pid="" force=0 yes=0 timeout=5 signal="TERM" i state
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --force) force=1 ;;
      --yes) yes=1 ;;
      --timeout) [ "$#" -ge 2 ] || { echo "astra-ctl process terminate: --timeout requires seconds" >&2; return 2; }; timeout="$2"; shift ;;
      -h|--help) system_process_usage; return 0 ;;
      -*) echo "astra-ctl process terminate: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -z "$pid" ]; then pid="$1"; else echo "astra-ctl process terminate: unexpected argument '$1'" >&2; return 2; fi
        ;;
    esac
    shift
  done
  if ! system_valid_pid "$pid"; then
    echo "astra-ctl process terminate: valid PID required" >&2
    return 2
  fi
  [[ "$timeout" =~ ^[0-9]{1,2}$ ]] && [ "$timeout" -ge 1 ] && [ "$timeout" -le 60 ] || {
    echo "astra-ctl process terminate: timeout must be 1-60 seconds" >&2; return 2;
  }
  system_require_root process || return 1
  system_process_mutations_guard "$pid" terminate || return 1
  [ -d "/proc/$pid" ] || { echo "astra-ctl process terminate: no such process: $pid" >&2; return 1; }
  if [ "$force" -eq 1 ]; then signal="KILL"; fi
  system_confirm "$yes" "Send SIG${signal} to PID $pid?" || return 1
  if ! kill "-${signal}" "$pid" 2>/dev/null; then
    echo "ASTRA-PROCESS: FAIL action=terminate pid=$pid signal=$signal reason=kill-failed"
    echo "astra-ctl process terminate: failed to signal PID $pid (permission denied or process gone)" >&2
    return 1
  fi
  i=0
  while [ "$i" -lt $((timeout * 10)) ]; do
    if [ ! -d "/proc/$pid" ]; then
      echo "ASTRA-PROCESS: PASS action=terminate pid=$pid signal=$signal state=exited"
      return 0
    fi
    state="$(awk '/^State:/ { print $2; exit }' "/proc/$pid/status" 2>/dev/null || true)"
    if [ "$state" = "Z" ]; then
      echo "ASTRA-PROCESS: PASS action=terminate pid=$pid signal=$signal state=zombie"
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  echo "ASTRA-PROCESS: FAIL action=terminate pid=$pid signal=$signal reason=still-running"
  echo "astra-ctl process terminate: PID $pid is still running; use --force for SIGKILL" >&2
  return 1
}

system_process_signal() {
  local pid="" sig="" yes=0 normalized
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      -h|--help) system_process_usage; return 0 ;;
      -*) echo "astra-ctl process signal: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -z "$pid" ]; then pid="$1"
        elif [ -z "$sig" ]; then sig="$1"
        else echo "astra-ctl process signal: unexpected argument '$1'" >&2; return 2
        fi
        ;;
    esac
    shift
  done
  if ! system_valid_pid "$pid" || [ -z "$sig" ]; then
    echo "astra-ctl process signal: usage: signal PID SIGNAL --yes" >&2
    return 2
  fi
  normalized="$(system_valid_signal "$sig")" || { echo "astra-ctl process signal: unsupported signal '$sig'" >&2; return 2; }
  system_require_root process || return 1
  system_process_mutations_guard "$pid" signal || return 1
  [ -d "/proc/$pid" ] || { echo "astra-ctl process signal: no such process: $pid" >&2; return 1; }
  system_confirm "$yes" "Send SIG${normalized} to PID $pid?" || return 1
  if ! kill "-${normalized}" "$pid" 2>/dev/null; then
    echo "ASTRA-PROCESS: FAIL action=signal pid=$pid signal=$normalized reason=kill-failed"
    return 1
  fi
  echo "ASTRA-PROCESS: PASS action=signal pid=$pid signal=$normalized"
  return 0
}

system_process_nice() {
  local pid="" value="" yes=0 current
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      -h|--help) system_process_usage; return 0 ;;
      -*) echo "astra-ctl process nice: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -z "$pid" ]; then pid="$1"
        elif [ -z "$value" ]; then value="$1"
        else echo "astra-ctl process nice: unexpected argument '$1'" >&2; return 2
        fi
        ;;
    esac
    shift
  done
  if ! system_valid_pid "$pid" || [ -z "$value" ] || ! system_valid_nice "$value"; then
    echo "astra-ctl process nice: usage: nice PID VALUE (-20..19) --yes" >&2
    return 2
  fi
  system_require_root process || return 1
  system_process_mutations_guard "$pid" nice || return 1
  [ -d "/proc/$pid" ] || { echo "astra-ctl process nice: no such process: $pid" >&2; return 1; }
  system_confirm "$yes" "Set niceness of PID $pid to $value?" || return 1
  if ! renice -n "$value" -p "$pid" >/dev/null 2>&1; then
    echo "ASTRA-PROCESS: FAIL action=nice pid=$pid value=$value reason=renice-failed"
    return 1
  fi
  current="$(ps -o nice= -p "$pid" 2>/dev/null | tr -d '[:space:]')"
  if [ "$current" != "$value" ]; then
    echo "ASTRA-PROCESS: FAIL action=nice pid=$pid value=$value actual=${current:-unknown}"
    return 1
  fi
  echo "ASTRA-PROCESS: PASS action=nice pid=$pid value=$value"
  return 0
}

system_normalize_duration_usec() {
  local value="${1:-}"
  [ -n "$value" ] || return 1
  awk -v s="$value" 'BEGIN {
    n = split(s, parts, /[[:space:]]+/)
    total = 0
    found = 0
    for (i = 1; i <= n; i++) {
      p = parts[i]
      if (p == "") continue
      if (p ~ /^[0-9]+(\.[0-9]+)?$/) { total += p; found = 1; continue }
      if (p ~ /^[0-9]+(\.[0-9]+)?us$/) { sub(/us$/, "", p); total += p; found = 1; continue }
      if (p ~ /^[0-9]+(\.[0-9]+)?ms$/) { sub(/ms$/, "", p); total += p * 1000; found = 1; continue }
      if (p ~ /^[0-9]+(\.[0-9]+)?s$/) { sub(/s$/, "", p); total += p * 1000000; found = 1; continue }
      if (p ~ /^[0-9]+(\.[0-9]+)?min$/) { sub(/min$/, "", p); total += p * 60000000; found = 1; continue }
      if (p ~ /^[0-9]+(\.[0-9]+)?h$/) { sub(/h$/, "", p); total += p * 3600000000; found = 1; continue }
      exit 1
    }
    if (!found) exit 1
    printf "%.0f\n", total
  }'
}

system_process_limit() {
  local pid="" nofile="" nproc="" yes=0 soft
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      --nofile) [ "$#" -ge 2 ] || { echo "astra-ctl process limit: --nofile requires a value" >&2; return 2; }; nofile="$2"; shift ;;
      --nproc) [ "$#" -ge 2 ] || { echo "astra-ctl process limit: --nproc requires a value" >&2; return 2; }; nproc="$2"; shift ;;
      -h|--help) system_process_usage; return 0 ;;
      -*) echo "astra-ctl process limit: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -z "$pid" ]; then pid="$1"; else echo "astra-ctl process limit: unexpected argument '$1'" >&2; return 2; fi
        ;;
    esac
    shift
  done
  if ! system_valid_pid "$pid" || { [ -z "$nofile" ] && [ -z "$nproc" ]; }; then
    echo "astra-ctl process limit: usage: limit PID --nofile N|--nproc N --yes" >&2
    return 2
  fi
  if [ -n "$nofile" ] && ! [[ "$nofile" =~ ^[0-9]{1,9}$ ]]; then echo "astra-ctl process limit: --nofile must be a non-negative integer" >&2; return 2; fi
  if [ -n "$nproc" ] && ! [[ "$nproc" =~ ^[0-9]{1,9}$ ]]; then echo "astra-ctl process limit: --nproc must be a non-negative integer" >&2; return 2; fi
  system_require_root process || return 1
  system_process_mutations_guard "$pid" limit || return 1
  [ -d "/proc/$pid" ] || { echo "astra-ctl process limit: no such process: $pid" >&2; return 1; }
  command -v prlimit >/dev/null 2>&1 || { echo "astra-ctl process limit: prlimit (util-linux) is required" >&2; return 1; }
  system_confirm "$yes" "Apply resource limits to PID $pid?" || return 1
  if [ -n "$nofile" ]; then
    if ! prlimit --pid "$pid" --nofile="${nofile}:${nofile}" >/dev/null 2>&1; then
      echo "ASTRA-PROCESS: FAIL action=limit pid=$pid resource=nofile value=$nofile reason=prlimit-failed"
      return 1
    fi
    soft="$(awk '$1 == "Max" && $2 == "open" && $3 == "files" { print $4; exit }' "/proc/$pid/limits" 2>/dev/null || true)"
    if [ "$soft" != "$nofile" ]; then
      echo "ASTRA-PROCESS: FAIL action=limit pid=$pid resource=nofile value=$nofile actual=${soft:-unknown}"
      return 1
    fi
  fi
  if [ -n "$nproc" ]; then
    if ! prlimit --pid "$pid" --nproc="${nproc}:${nproc}" >/dev/null 2>&1; then
      echo "ASTRA-PROCESS: FAIL action=limit pid=$pid resource=nproc value=$nproc reason=prlimit-failed"
      return 1
    fi
    soft="$(awk '$1 == "Max" && $2 == "processes" { print $4; exit }' "/proc/$pid/limits" 2>/dev/null || true)"
    if [ "$soft" != "$nproc" ]; then
      echo "ASTRA-PROCESS: FAIL action=limit pid=$pid resource=nproc value=$nproc actual=${soft:-unknown}"
      return 1
    fi
  fi
  echo "ASTRA-PROCESS: PASS action=limit pid=$pid nofile=${nofile:-unchanged} nproc=${nproc:-unchanged}"
  return 0
}

system_process_cgroup_set() {
  local unit="" memory="" cpu="" yes=0 args=() actual_mem="" actual_cpu="" actual_cpu_us="" expected
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      --memory-mib) [ "$#" -ge 2 ] || { echo "astra-ctl process cgroup-set: --memory-mib requires a value" >&2; return 2; }; memory="$2"; shift ;;
      --cpu-quota-percent) [ "$#" -ge 2 ] || { echo "astra-ctl process cgroup-set: --cpu-quota-percent requires a value" >&2; return 2; }; cpu="$2"; shift ;;
      -h|--help) system_process_usage; return 0 ;;
      -*) echo "astra-ctl process cgroup-set: unknown option '$1'" >&2; return 2 ;;
      *)
        if [ -z "$unit" ]; then unit="$1"; else echo "astra-ctl process cgroup-set: unexpected argument '$1'" >&2; return 2; fi
        ;;
    esac
    shift
  done
  if ! system_valid_unit_name "$unit" || { [ -z "$memory" ] && [ -z "$cpu" ]; }; then
    echo "astra-ctl process cgroup-set: usage: cgroup-set UNIT [--memory-mib N] [--cpu-quota-percent N] --yes" >&2
    return 2
  fi
  case "$unit" in
    *.service|*.scope|*.slice) ;;
    *) echo "astra-ctl process cgroup-set: unit must end in .service, .scope or .slice" >&2; return 2 ;;
  esac
  if [ -n "$memory" ] && ! [[ "$memory" =~ ^[1-9][0-9]{0,5}$ ]]; then echo "astra-ctl process cgroup-set: --memory-mib must be 1-999999" >&2; return 2; fi
  if [ -n "$cpu" ] && ! [[ "$cpu" =~ ^[1-9][0-9]{0,3}$ ]]; then echo "astra-ctl process cgroup-set: --cpu-quota-percent must be 1-9999" >&2; return 2; fi
  system_require_root process || return 1
  command -v systemctl >/dev/null 2>&1 || { echo "astra-ctl process cgroup-set: systemctl is required" >&2; return 1; }
  systemctl show -p LoadState --value "$unit" 2>/dev/null | grep -q '^loaded$' || {
    echo "astra-ctl process cgroup-set: unit '$unit' is not loaded" >&2; return 1;
  }
  if [ -n "$memory" ]; then args+=("MemoryMax=${memory}M"); fi
  if [ -n "$cpu" ]; then args+=("CPUQuota=${cpu}%"); fi
  system_confirm "$yes" "Apply cgroup limits to ${unit} (${args[*]})?" || return 1
  if ! systemctl set-property "$unit" "${args[@]}" >/dev/null 2>&1; then
    echo "ASTRA-PROCESS: FAIL action=cgroup-set unit=$unit reason=set-property-failed"
    return 1
  fi
  if [ -n "$memory" ]; then
    expected=$(( memory * 1048576 ))
    actual_mem="$(systemctl show -p MemoryMax --value "$unit" 2>/dev/null | tr -d '[:space:]')"
    if [ "$actual_mem" != "$expected" ]; then
      echo "ASTRA-PROCESS: FAIL action=cgroup-set unit=$unit reason=memory-verify actual=${actual_mem:-unknown} expected=$expected"
      return 1
    fi
  fi
  if [ -n "$cpu" ]; then
    expected=$(( cpu * 10000 ))
    actual_cpu="$(systemctl show -p CPUQuotaPerSecUSec --value "$unit" 2>/dev/null | tr -d '[:space:]')"
    actual_cpu_us="$(system_normalize_duration_usec "$actual_cpu" || true)"
    if [ "$actual_cpu_us" != "$expected" ]; then
      echo "ASTRA-PROCESS: FAIL action=cgroup-set unit=$unit reason=cpu-verify actual=${actual_cpu:-unknown} expected_usec=$expected"
      return 1
    fi
  fi
  echo "Cgroup properties:"
  systemctl show -p MemoryMax,CPUQuotaPerSecUSec "$unit" 2>/dev/null | sed 's/^/  /'
  echo "ASTRA-PROCESS: PASS action=cgroup-set unit=$unit memory_mib=${memory:-unchanged} cpu_percent=${cpu:-unchanged}"
  return 0
}

system_process_cli() {
  local sub="${1:-list}"
  shift || true
  case "$sub" in
    list) system_process_list "$@" ;;
    tree) system_process_tree "$@" ;;
    show) system_process_show "$@" ;;
    search)
      local term="${1:-}"
      [ -n "$term" ] || { echo "astra-ctl process search: usage: search TEXT" >&2; return 2; }
      system_process_list --filter "$term" --sort cpu
      ;;
    zombies) system_process_zombies "$@" ;;
    orphans) system_process_orphans "$@" ;;
    diagnostics|diag) system_process_diagnostics "$@" ;;
    limits) system_process_limits "$@" ;;
    terminate) system_process_terminate "$@" ;;
    signal) system_process_signal "$@" ;;
    nice|renice) system_process_nice "$@" ;;
    limit) system_process_limit "$@" ;;
    cgroup-set) system_process_cgroup_set "$@" ;;
    -h|--help|help) system_process_usage ;;
    *) echo "astra-ctl process: unknown subcommand '$sub'" >&2; system_process_usage >&2; return 2 ;;
  esac
}

# ----------------------------------------------------------------- services

system_service_usage() {
  cat <<'EOF'
Usage: astra-ctl service <command> [arguments]
  list [--filter TEXT]           List systemd services with state and unit-file state
  show UNIT                      Service status and key properties
  deps UNIT                      Forward and reverse dependencies
  boot-info UNIT                 Unit-file state, fragment path, activation and restart data
  journal UNIT [LINES]           Recent journal entries for a service (1-2000 lines)
  failed                         Failed services with exit status and recent journal lines
  start UNIT                     Start a service
  stop UNIT --yes                Stop a service (confirmation required)
  restart UNIT --yes             Restart a service (confirmation required)
  reload UNIT --yes              Reload a service (confirmation required)
  enable UNIT                    Enable a service at boot
  disable UNIT --yes             Disable a service at boot (confirmation required)
  mask UNIT --yes                Mask a service (confirmation required)
  unmask UNIT                    Unmask a service
EOF
}

system_service_cli() {
  local sub="${1:-list}" unit="" yes=0 filter="" lines=100 rc=0
  shift || true
  case "$sub" in
    list)
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --filter) [ "$#" -ge 2 ] || { echo "astra-ctl service list: --filter requires a value" >&2; return 2; }; filter="$2"; shift ;;
          -h|--help) system_service_usage; return 0 ;;
          *) echo "astra-ctl service list: unknown argument '$1'" >&2; return 2 ;;
        esac
        shift
      done
      command -v systemctl >/dev/null 2>&1 || { echo "astra-ctl service: systemctl is required" >&2; return 1; }
      local units files combined count
      units="$(systemctl list-units --type=service --all --no-legend --no-pager --plain 2>/dev/null)" || return 1
      files="$(systemctl list-unit-files --type=service --no-legend --no-pager --plain 2>/dev/null || true)"
      combined="$(printf '%s\n' "$units" | awk 'NF { unit=$1; active=$3; subst=$4; desc=""; for (i=5; i<=NF; i++) desc=desc (i>5?" ":"") $i; print unit "\t" active "\t" subst "\t" desc }')"
      if [ -n "$filter" ]; then
        combined="$(printf '%s\n' "$combined" | awk -v t="$filter" 'BEGIN { t = tolower(t) } index(tolower($0), t)')"
      fi
      count="$(printf '%s\n' "$combined" | awk 'NF { n++ } END { print n + 0 }')"
      echo "UNIT                               ACTIVE   SUB      STATE    DESCRIPTION"
      while IFS=$'\t' read -r unit active substate desc; do
        [ -n "$unit" ] || continue
        local state
        state="$(printf '%s\n' "$files" | awk -v u="$unit" '$1 == u { print $2; exit }')"
        printf '%-34s %-8s %-8s %-8s %s\n' "$unit" "${active:-unknown}" "${substate:-unknown}" "${state:-unknown}" "$desc"
      done <<<"$combined"
      echo "ASTRA-SERVICE: PASS action=list count=$count"
      return 0
      ;;
    show|status)
      unit="${1:-}"
      system_valid_unit_name "$unit" || { echo "astra-ctl service show: valid UNIT required" >&2; return 2; }
      command -v systemctl >/dev/null 2>&1 || return 1
      systemctl status --no-pager --full "$unit" 2>&1 || rc=$?
      echo "Key properties:"
      systemctl show --no-pager -p Id,LoadState,ActiveState,SubState,UnitFileState,FragmentPath,MainPID,ExecMainPID,ExecMainStatus,Result,NRestarts,ActiveEnterTimestamp,ExecMainStartTimestamp "$unit" 2>/dev/null | sed 's/^/  /'
      echo "ASTRA-SERVICE: PASS action=show unit=$unit state=$(systemctl is-active "$unit" 2>/dev/null || true) status_rc=$rc"
      return 0
      ;;
    deps)
      unit="${1:-}"
      system_valid_unit_name "$unit" || { echo "astra-ctl service deps: valid UNIT required" >&2; return 2; }
      echo "Dependencies of $unit:"
      systemctl list-dependencies --no-pager "$unit" 2>&1 | sed 's/^/  /' || return 1
      echo "Reverse dependencies of $unit:"
      systemctl list-dependencies --reverse --no-pager "$unit" 2>&1 | sed 's/^/  /' || true
      echo "ASTRA-SERVICE: PASS action=deps unit=$unit"
      return 0
      ;;
    boot-info)
      unit="${1:-}"
      system_valid_unit_name "$unit" || { echo "astra-ctl service boot-info: valid UNIT required" >&2; return 2; }
      echo "Boot-time information for $unit:"
      systemctl show --no-pager -p UnitFileState,FragmentPath,SourcePath,LoadState,ActiveState,SubState,DefaultDependencies,WantedBy,RequiredBy,ActiveEnterTimestamp,ExecMainStartTimestamp,ExecMainExitTimestamp,NRestarts,Restart "$unit" 2>/dev/null | sed 's/^/  /'
      echo "Enabled state: $(systemctl is-enabled "$unit" 2>/dev/null || true)"
      echo "ASTRA-SERVICE: PASS action=boot-info unit=$unit"
      return 0
      ;;
    journal)
      unit="${1:-}"
      lines="${2:-100}"
      system_valid_unit_name "$unit" || { echo "astra-ctl service journal: valid UNIT required" >&2; return 2; }
      [[ "$lines" =~ ^[0-9]{1,4}$ ]] && [ "$lines" -ge 1 ] && [ "$lines" -le 2000 ] || {
        echo "astra-ctl service journal: lines must be 1-2000" >&2; return 2;
      }
      command -v journalctl >/dev/null 2>&1 || { echo "astra-ctl service journal: journalctl is required" >&2; return 1; }
      journalctl -u "$unit" -n "$lines" --no-pager 2>&1 || return 1
      echo "ASTRA-SERVICE: PASS action=journal unit=$unit lines=$lines"
      return 0
      ;;
    failed)
      command -v systemctl >/dev/null 2>&1 || return 1
      local failed count u
      failed="$(systemctl --failed --type=service --no-legend --no-pager --plain 2>/dev/null || true)"
      count="$(printf '%s\n' "$failed" | awk 'NF { n++ } END { print n + 0 }')"
      if [ "$count" -eq 0 ]; then
        echo "No failed services."
      else
        echo "Failed services:"
        printf '%s\n' "$failed" | sed 's/^/  /'
        echo "Diagnostics:"
        printf '%s\n' "$failed" | awk 'NF { print $1 }' | while IFS= read -r u; do
          [ -n "$u" ] || continue
          echo "  $u: $(systemctl show -p Result --value "$u" 2>/dev/null || true) exit=$(systemctl show -p ExecMainStatus --value "$u" 2>/dev/null || true)"
          if command -v journalctl >/dev/null 2>&1; then
            journalctl -u "$u" -n 20 --no-pager 2>/dev/null | sed 's/^/    /'
          fi
        done
      fi
      echo "ASTRA-SERVICE: PASS action=failed count=$count"
      return 0
      ;;
    start|stop|restart|reload|enable|disable|mask|unmask)
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -h|--help) system_service_usage; return 0 ;;
          -*) echo "astra-ctl service $sub: unknown option '$1'" >&2; return 2 ;;
          *)
            if [ -z "$unit" ]; then unit="$1"; else echo "astra-ctl service $sub: unexpected argument '$1'" >&2; return 2; fi
            ;;
        esac
        shift
      done
      system_valid_unit_name "$unit" || { echo "astra-ctl service $sub: valid UNIT required" >&2; return 2; }
      system_require_root service || return 1
      command -v systemctl >/dev/null 2>&1 || { echo "astra-ctl service: systemctl is required" >&2; return 1; }
      case "$sub" in
        stop|restart|reload|disable|mask)
          system_confirm "$yes" "Run 'systemctl $sub $unit'?" || return 1
          ;;
      esac
      if ! systemctl "$sub" "$unit"; then
        echo "ASTRA-SERVICE: FAIL action=$sub unit=$unit"
        return 1
      fi
      echo "ASTRA-SERVICE: PASS action=$sub unit=$unit"
      return 0
      ;;
    -h|--help|help) system_service_usage ;;
    *) echo "astra-ctl service: unknown subcommand '$sub'" >&2; system_service_usage >&2; return 2 ;;
  esac
}

# ------------------------------------------------------------------ network

system_network_usage() {
  cat <<'EOF'
Usage: astra-ctl network <command> [arguments]
  status                                NetworkManager/device/address/route/DNS summary
  repair                                Restart NetworkManager safely (root)
  diag                                  Full NetworkManager diagnostics (never prints secrets)
  devices                               Device list with type/state/connection
  connection list                       Saved connection profiles (no secrets)
  connection show NAME                  Profile settings (no secrets)
  connection up NAME | down NAME        Activate or deactivate a saved profile
  connection delete NAME --yes          Delete a profile (confirmation required)
  connection rename OLD NEW --yes       Rename a profile (confirmation required)
  connection autoconnect NAME yes|no    Enable/disable automatic activation
  connection modify NAME [--dhcp] [--ipv4 CIDR] [--gateway IPv4]
                  [--ipv6 CIDR] [--ipv6-gateway IPv6] [--dns LIST]
                  [--route CIDR GATEWAY] --yes  Modify IPv4/IPv6/DNS/route settings
  profile add NAME --type ethernet|wifi --device DEV [--ssid SSID] --yes
  wifi list [--rescan yes|no]           List visible Wi-Fi networks
  wifi connect SSID [--ifname DEV] [--password-stdin]  Connect (password via stdin only)
  wifi disconnect [DEV]                 Disconnect the active Wi-Fi device
  wifi forget NAME --yes                Remove a saved Wi-Fi profile (confirmation required)
  connectivity [HOST]                   Ping the default gateway or HOST
  backup [FILE] [--dest DIR] [--encrypt --passphrase-stdin]
                                        Back up NetworkManager profiles (mode 0600 archive)
  restore FILE [--passphrase-stdin] [--allow-foreign] --yes
                                        Validate and restore a profile backup with rollback
EOF
}

system_network_require_nmcli() {
  command -v nmcli >/dev/null 2>&1 || { echo "astra-ctl network: nmcli is required" >&2; return 1; }
}

system_network_connection_exists() {
  local name="$1"
  nmcli -t -f NAME connection show 2>/dev/null | awk -v n="$name" 'BEGIN { found = 0 } $0 == n { found = 1 } END { exit !found }'
}

system_network_cli() {
  local sub="${1:-help}"
  shift || true
  case "$sub" in
    diag)
      system_network_require_nmcli || return 1
      local nm_state rc=0
      nm_state="$(systemctl is-active NetworkManager.service 2>/dev/null || true)"
      echo "NetworkManager: ${nm_state:-unknown}"
      [ "$nm_state" = "active" ] || rc=1
      echo "NetworkManager properties:"
      systemctl show --no-pager -p ActiveState,SubState,MainPID,ExecMainStatus,UnitFileState NetworkManager.service 2>/dev/null | sed 's/^/  /'
      echo "General status:"
      nmcli general status 2>&1 | sed 's/^/  /' || true
      echo "Devices:"
      nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status 2>&1 | sed 's/^/  /' || true
      echo "Saved connection profiles (no secrets):"
      nmcli -t -f NAME,UUID,TYPE,DEVICE,AUTOCONNECT connection show 2>&1 | sed 's/^/  /' || true
      echo "Active connections:"
      nmcli -t -f NAME,TYPE,DEVICE connection show --active 2>&1 | sed 's/^/  /' || true
      echo "Interfaces:"
      ip -brief addr show 2>&1 | sed 's/^/  /' || true
      echo "Routes:"
      ip route show 2>&1 | sed 's/^/  /' || true
      echo "DNS (/etc/resolv.conf):"
      sed 's/^/  /' /etc/resolv.conf 2>/dev/null || echo "  unavailable"
      if command -v resolvectl >/dev/null 2>&1; then
        echo "resolved status:"
        resolvectl status 2>&1 | sed 's/^/  /' || true
      fi
      if [ "$rc" -eq 0 ]; then
        echo "ASTRA-NETWORK-DIAG: PASS NetworkManager=active"
      else
        echo "ASTRA-NETWORK-DIAG: FAIL NetworkManager=${nm_state:-unknown}"
      fi
      return "$rc"
      ;;
    devices)
      system_network_require_nmcli || return 1
      nmcli -t -f DEVICE,TYPE,STATE,CONNECTION,IP4-CONNECTIVITY device status 2>&1 || nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status || return 1
      echo "ASTRA-NETWORK: PASS action=devices"
      return 0
      ;;
    connection)
      local action="${1:-list}"
      shift || true
      case "$action" in
        list)
          system_network_require_nmcli || return 1
          local out count
          out="$(nmcli -t -f NAME,UUID,TYPE,DEVICE,AUTOCONNECT connection show 2>/dev/null)" || { echo "ASTRA-NETWORK: FAIL action=connection-list" >&2; return 1; }
          printf '%s\n' "$out"
          count="$(printf '%s\n' "$out" | awk 'NF { n++ } END { print n + 0 }')"
          echo "ASTRA-NETWORK: PASS action=connection-list count=$count"
          return 0
          ;;
        show)
          local name="${1:-}"
          system_valid_connection_name "$name" || { echo "astra-ctl network connection show: valid NAME required" >&2; return 2; }
          system_network_require_nmcli || return 1
          system_network_connection_exists "$name" || { echo "astra-ctl network connection show: no such connection '$name'" >&2; return 1; }
          nmcli -t connection show "$name" 2>&1 | grep -Ev '^(802-11-wireless-security\.(psk|wep-key|leap-password)|802-1x\.password|wireguard-private-key)' || true
          echo "ASTRA-NETWORK: PASS action=connection-show name=$name"
          return 0
          ;;
        up|down)
          local name="${1:-}"
          system_valid_connection_name "$name" || { echo "astra-ctl network connection $action: valid NAME required" >&2; return 2; }
          system_network_require_nmcli || return 1
          if ! nmcli connection "$action" "$name"; then
            echo "ASTRA-NETWORK: FAIL action=connection-$action name=$name"
            return 1
          fi
          echo "ASTRA-NETWORK: PASS action=connection-$action name=$name"
          return 0
          ;;
        delete)
          local name="" yes=0
          while [ "$#" -gt 0 ]; do
            case "$1" in
              --yes) yes=1 ;;
              -*) echo "astra-ctl network connection delete: unknown option '$1'" >&2; return 2 ;;
              *) if [ -z "$name" ]; then name="$1"; else echo "astra-ctl network connection delete: unexpected argument '$1'" >&2; return 2; fi ;;
            esac
            shift
          done
          system_valid_connection_name "$name" || { echo "astra-ctl network connection delete: valid NAME required" >&2; return 2; }
          system_network_require_nmcli || return 1
          system_network_connection_exists "$name" || { echo "astra-ctl network connection delete: no such connection '$name'" >&2; return 1; }
          system_confirm "$yes" "Delete saved connection profile '$name'?" || return 1
          if ! nmcli connection delete "$name"; then
            echo "ASTRA-NETWORK: FAIL action=connection-delete name=$name"
            return 1
          fi
          echo "ASTRA-NETWORK: PASS action=connection-delete name=$name"
          return 0
          ;;
        rename)
          local old="" new="" yes=0
          while [ "$#" -gt 0 ]; do
            case "$1" in
              --yes) yes=1 ;;
              -*) echo "astra-ctl network connection rename: unknown option '$1'" >&2; return 2 ;;
              *)
                if [ -z "$old" ]; then old="$1"
                elif [ -z "$new" ]; then new="$1"
                else echo "astra-ctl network connection rename: unexpected argument '$1'" >&2; return 2
                fi
                ;;
            esac
            shift
          done
          system_valid_connection_name "$old" && system_valid_connection_name "$new" || { echo "astra-ctl network connection rename: valid OLD and NEW names required" >&2; return 2; }
          system_network_require_nmcli || return 1
          system_network_connection_exists "$old" || { echo "astra-ctl network connection rename: no such connection '$old'" >&2; return 1; }
          if system_network_connection_exists "$new"; then echo "astra-ctl network connection rename: connection '$new' already exists" >&2; return 1; fi
          system_confirm "$yes" "Rename connection '$old' to '$new'?" || return 1
          if ! nmcli connection modify "$old" connection.id "$new"; then
            echo "ASTRA-NETWORK: FAIL action=connection-rename old=$old new=$new"
            return 1
          fi
          echo "ASTRA-NETWORK: PASS action=connection-rename old=$old new=$new"
          return 0
          ;;
        autoconnect)
          local name="${1:-}" value="${2:-}"
          system_valid_connection_name "$name" || { echo "astra-ctl network connection autoconnect: valid NAME required" >&2; return 2; }
          case "$value" in yes|no) ;; *) echo "astra-ctl network connection autoconnect: value must be yes or no" >&2; return 2 ;; esac
          system_require_root network || return 1
          system_network_require_nmcli || return 1
          system_network_connection_exists "$name" || { echo "astra-ctl network connection autoconnect: no such connection '$name'" >&2; return 1; }
          if ! nmcli connection modify "$name" connection.autoconnect "$value"; then
            echo "ASTRA-NETWORK: FAIL action=connection-autoconnect name=$name value=$value"
            return 1
          fi
          echo "ASTRA-NETWORK: PASS action=connection-autoconnect name=$name value=$value"
          return 0
          ;;
        modify)
          local name="" yes=0 dhcp=0 ipv4="" ipv4_gw="" ipv6="" ipv6_gw="" dns="" route="" route_gw=""
          if [ "$#" -gt 0 ]; then name="$1"; shift; fi
          while [ "$#" -gt 0 ]; do
            case "$1" in
              --yes) yes=1 ;;
              --dhcp) dhcp=1 ;;
              --ipv4) [ "$#" -ge 2 ] || { echo "astra-ctl network connection modify: --ipv4 requires CIDR" >&2; return 2; }; ipv4="$2"; shift ;;
              --gateway) [ "$#" -ge 2 ] || { echo "astra-ctl network connection modify: --gateway requires an IPv4 address" >&2; return 2; }; ipv4_gw="$2"; shift ;;
              --ipv6) [ "$#" -ge 2 ] || { echo "astra-ctl network connection modify: --ipv6 requires CIDR" >&2; return 2; }; ipv6="$2"; shift ;;
              --ipv6-gateway) [ "$#" -ge 2 ] || { echo "astra-ctl network connection modify: --ipv6-gateway requires an IPv6 address" >&2; return 2; }; ipv6_gw="$2"; shift ;;
              --dns) [ "$#" -ge 2 ] || { echo "astra-ctl network connection modify: --dns requires a list" >&2; return 2; }; dns="$2"; shift ;;
              --route) [ "$#" -ge 2 ] || { echo "astra-ctl network connection modify: --route requires 'CIDR GATEWAY' (or CIDR)" >&2; }; route="$2"; shift ;;
              -*) echo "astra-ctl network connection modify: unknown option '$1'" >&2; return 2 ;;
              *) echo "astra-ctl network connection modify: unexpected argument '$1'" >&2; return 2 ;;
            esac
            shift
          done
          system_valid_connection_name "$name" || { echo "astra-ctl network connection modify: valid NAME required" >&2; return 2; }
          [ "$dhcp" -eq 1 ] || [ -n "$ipv4" ] || [ -n "$ipv6" ] || [ -n "$dns" ] || [ -n "$route" ] || { echo "astra-ctl network connection modify: no changes requested" >&2; return 2; }
          if [ "$dhcp" -eq 1 ] && { [ -n "$ipv4" ] || [ "$ipv4_gw" != "" ]; }; then echo "astra-ctl network connection modify: --dhcp cannot be combined with static IPv4" >&2; return 2; fi
          if [ -n "$ipv4" ]; then system_valid_ipv4_cidr "$ipv4" || { echo "astra-ctl network connection modify: invalid IPv4 CIDR '$ipv4'" >&2; return 2; }; fi
          if [ -n "$ipv4_gw" ]; then system_valid_ipv4 "$ipv4_gw" || { echo "astra-ctl network connection modify: invalid IPv4 gateway '$ipv4_gw'" >&2; return 2; }; fi
          if [ -n "$ipv6" ]; then system_valid_ipv6_cidr "$ipv6" || { echo "astra-ctl network connection modify: invalid IPv6 CIDR '$ipv6'" >&2; return 2; }; fi
          if [ -n "$ipv6_gw" ]; then system_valid_ipv6 "$ipv6_gw" || { echo "astra-ctl network connection modify: invalid IPv6 gateway '$ipv6_gw'" >&2; return 2; }; fi
          if [ -n "$dns" ]; then dns="$(system_normalize_dns_list "$dns")" || { echo "astra-ctl network connection modify: invalid DNS server list" >&2; return 2; }; fi
          local dns4="" dns6="" addr
          for addr in $dns; do
            if system_valid_ipv4 "$addr"; then
              dns4="${dns4:+$dns4 }$addr"
            else
              dns6="${dns6:+$dns6 }$addr"
            fi
          done
          local route_args=()
          if [ -n "$route" ]; then
            route_gw="${route#* }"
            if [ "$route_gw" = "$route" ]; then
              route_gw=""
            fi
            local route_cidr="${route%% *}"
            if system_valid_ipv4_cidr "$route_cidr"; then
              [ -z "$route_gw" ] || system_valid_ipv4 "$route_gw" || { echo "astra-ctl network connection modify: invalid route gateway" >&2; return 2; }
              route_args=("ipv4.routes" "$route")
            elif system_valid_ipv6_cidr "$route_cidr"; then
              [ -z "$route_gw" ] || system_valid_ipv6 "$route_gw" || { echo "astra-ctl network connection modify: invalid route gateway" >&2; return 2; }
              route_args=("ipv6.routes" "$route")
            else
              echo "astra-ctl network connection modify: invalid route CIDR '$route_cidr'" >&2
              return 2
            fi
          fi
          system_require_root network || return 1
          system_network_require_nmcli || return 1
          system_network_connection_exists "$name" || { echo "astra-ctl network connection modify: no such connection '$name'" >&2; return 1; }
          system_confirm "$yes" "Modify connection profile '$name'?" || return 1
          local nm_args=("connection" "modify" "$name")
          if [ "$dhcp" -eq 1 ]; then
            nm_args+=("ipv4.method" "auto" "ipv4.addresses" "" "ipv4.gateway" "" "ipv4.dns" "" "ipv6.dns" "")
          fi
          if [ -n "$ipv4" ]; then
            nm_args+=("ipv4.method" "manual" "ipv4.addresses" "$ipv4")
            if [ -n "$ipv4_gw" ]; then nm_args+=("ipv4.gateway" "$ipv4_gw"); else nm_args+=("ipv4.gateway" ""); fi
          fi
          if [ -n "$ipv6" ]; then
            nm_args+=("ipv6.method" "manual" "ipv6.addresses" "$ipv6")
            if [ -n "$ipv6_gw" ]; then nm_args+=("ipv6.gateway" "$ipv6_gw"); else nm_args+=("ipv6.gateway" ""); fi
          fi
          if [ -n "$dns4" ]; then nm_args+=("ipv4.dns" "$dns4"); fi
          if [ -n "$dns6" ]; then nm_args+=("ipv6.dns" "$dns6"); fi
          if [ "${#route_args[@]}" -gt 0 ]; then nm_args+=("${route_args[@]}"); fi
          if ! nmcli "${nm_args[@]}" >/dev/null; then
            echo "ASTRA-NETWORK: FAIL action=connection-modify name=$name"
            return 1
          fi
          if nmcli -t -f NAME connection show --active 2>/dev/null | grep -qxF -- "$name"; then
            if ! nmcli connection up "$name" >/dev/null; then
              echo "ASTRA-NETWORK: FAIL action=connection-modify name=$name reason=reactivate-failed"
              return 1
            fi
          fi
          echo "ASTRA-NETWORK: PASS action=connection-modify name=$name"
          return 0
          ;;
        -h|--help|help) system_network_usage; return 0 ;;
        *) echo "astra-ctl network connection: unknown action '$action'" >&2; return 2 ;;
      esac
      ;;
    profile)
      local action="${1:-add}"
      shift || true
      if [ "$action" != "add" ]; then echo "astra-ctl network profile: only 'add' is supported" >&2; return 2; fi
      local name="" kind="" device="" ssid="" yes=0
      if [ "$#" -gt 0 ]; then name="$1"; shift; fi
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --type) [ "$#" -ge 2 ] || { echo "astra-ctl network profile add: --type requires a value" >&2; return 2; }; kind="$2"; shift ;;
          --device) [ "$#" -ge 2 ] || { echo "astra-ctl network profile add: --device requires a value" >&2; return 2; }; device="$2"; shift ;;
          --ssid) [ "$#" -ge 2 ] || { echo "astra-ctl network profile add: --ssid requires a value" >&2; return 2; }; ssid="$2"; shift ;;
          --yes) yes=1 ;;
          -*) echo "astra-ctl network profile add: unknown option '$1'" >&2; return 2 ;;
          *) echo "astra-ctl network profile add: unexpected argument '$1'" >&2; return 2 ;;
        esac
        shift
      done
      system_valid_connection_name "$name" || { echo "astra-ctl network profile add: valid NAME required" >&2; return 2; }
      case "$kind" in ethernet|wifi) ;; *) echo "astra-ctl network profile add: --type must be ethernet or wifi" >&2; return 2 ;; esac
      [ -n "$kind" ] && [ -n "$device" ] || { echo "astra-ctl network profile add: --type and --device required" >&2; return 2; }
      [[ "$device" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,15}$ ]] || { echo "astra-ctl network profile add: invalid device name" >&2; return 2; }
      if [ "$kind" = "wifi" ]; then
        system_valid_ssid "$ssid" || { echo "astra-ctl network profile add: --ssid required for wifi" >&2; return 2; }
      fi
      system_require_root network || return 1
      system_network_require_nmcli || return 1
      if system_network_connection_exists "$name"; then echo "astra-ctl network profile add: connection '$name' already exists" >&2; return 1; fi
      system_confirm "$yes" "Create $kind connection profile '$name' for interface $device?" || return 1
      local rc=0
      if [ "$kind" = "ethernet" ]; then
        nmcli connection add type ethernet con-name "$name" ifname "$device" >/dev/null 2>&1 || rc=$?
      else
        nmcli connection add type wifi con-name "$name" ifname "$device" ssid "$ssid" >/dev/null 2>&1 || rc=$?
      fi
      if [ "$rc" -ne 0 ]; then
        echo "ASTRA-NETWORK: FAIL action=profile-add name=$name type=$kind"
        return 1
      fi
      echo "ASTRA-NETWORK: PASS action=profile-add name=$name type=$kind device=$device"
      return 0
      ;;
    wifi)
      local action="${1:-list}"
      shift || true
      case "$action" in
        list)
          local rescan="no"
          while [ "$#" -gt 0 ]; do
            case "$1" in
              --rescan) [ "$#" -ge 2 ] || { echo "astra-ctl network wifi list: --rescan requires yes|no" >&2; return 2; }; rescan="$2"; shift ;;
              *) echo "astra-ctl network wifi list: unknown argument '$1'" >&2; return 2 ;;
            esac
            shift
          done
          case "$rescan" in yes|no) ;; *) echo "astra-ctl network wifi list: --rescan must be yes or no" >&2; return 2 ;; esac
          system_network_require_nmcli || return 1
          local out count
          out="$(nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY device wifi list --rescan "$rescan" 2>/dev/null)" || { echo "ASTRA-NETWORK: FAIL action=wifi-list" >&2; return 1; }
          printf '%s\n' "$out"
          count="$(printf '%s\n' "$out" | awk -F: 'NF { n++ } END { print n + 0 }')"
          echo "ASTRA-NETWORK: PASS action=wifi-list count=$count"
          return 0
          ;;
        connect)
          local ssid="" ifname="" use_stdin=0
          if [ "$#" -gt 0 ]; then ssid="$1"; shift; fi
          while [ "$#" -gt 0 ]; do
            case "$1" in
              --ifname) [ "$#" -ge 2 ] || { echo "astra-ctl network wifi connect: --ifname requires a device" >&2; return 2; }; ifname="$2"; shift ;;
              --password-stdin) use_stdin=1 ;;
              -*) echo "astra-ctl network wifi connect: unknown option '$1'" >&2; return 2 ;;
              *) echo "astra-ctl network wifi connect: unexpected argument '$1'" >&2; return 2 ;;
            esac
            shift
          done
          system_valid_ssid "$ssid" || { echo "astra-ctl network wifi connect: valid SSID required" >&2; return 2; }
          if [ -n "$ifname" ] && ! [[ "$ifname" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,15}$ ]]; then echo "astra-ctl network wifi connect: invalid --ifname" >&2; return 2; fi
          system_require_root network || return 1
          system_network_require_nmcli || return 1
          local password="" rc=0
          if [ "$use_stdin" -eq 1 ]; then
            IFS= read -r password || true
            password="${password%$'\r'}"
            [ -n "$password" ] || { echo "astra-ctl network wifi connect: empty password on stdin" >&2; return 2; }
            case "$password" in
              *[[:cntrl:]]*) echo "astra-ctl network wifi connect: password contains control characters" >&2; return 2 ;;
            esac
            if [ "${#password}" -gt 64 ]; then echo "astra-ctl network wifi connect: password is too long" >&2; return 2; fi
            local nm_args=("--ask" "-w" "30" "device" "wifi" "connect" "$ssid")
            [ -n "$ifname" ] && nm_args+=("ifname" "$ifname")
            printf '%s\n' "$password" | nmcli "${nm_args[@]}" >/dev/null 2>&1 || rc=$?
          else
            local nm_args2=("-w" "30" "device" "wifi" "connect" "$ssid")
            if [ -n "$ifname" ]; then
              nmcli -w 30 device wifi connect "$ssid" ifname "$ifname" >/dev/null 2>&1 || rc=$?
            else
              nmcli "${nm_args2[@]}" >/dev/null 2>&1 || rc=$?
            fi
          fi
          unset password
          if [ "$rc" -ne 0 ]; then
            echo "ASTRA-NETWORK: FAIL action=wifi-connect ssid=$ssid"
            return 1
          fi
          echo "ASTRA-NETWORK: PASS action=wifi-connect ssid=$ssid"
          return 0
          ;;
        disconnect)
          local dev="${1:-}" active
          system_require_root network || return 1
          system_network_require_nmcli || return 1
          if [ -z "$dev" ]; then
            dev="$(nmcli -t -f DEVICE,TYPE,STATE device status 2>/dev/null | awk -F: '$2 == "wifi" && $3 == "connected" { print $1; exit }')"
          fi
          [ -n "$dev" ] || { echo "astra-ctl network wifi disconnect: no connected Wi-Fi device found" >&2; return 1; }
          [[ "$dev" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,15}$ ]] || { echo "astra-ctl network wifi disconnect: invalid device name" >&2; return 2; }
          if ! nmcli device disconnect "$dev" >/dev/null 2>&1; then
            echo "ASTRA-NETWORK: FAIL action=wifi-disconnect device=$dev"
            return 1
          fi
          echo "ASTRA-NETWORK: PASS action=wifi-disconnect device=$dev"
          return 0
          ;;
        forget)
          local name="" yes=0
          while [ "$#" -gt 0 ]; do
            case "$1" in
              --yes) yes=1 ;;
              -*) echo "astra-ctl network wifi forget: unknown option '$1'" >&2; return 2 ;;
              *) if [ -z "$name" ]; then name="$1"; else echo "astra-ctl network wifi forget: unexpected argument '$1'" >&2; return 2; fi ;;
            esac
            shift
          done
          system_valid_connection_name "$name" || { echo "astra-ctl network wifi forget: valid profile name required" >&2; return 2; }
          system_require_root network || return 1
          system_network_require_nmcli || return 1
          system_network_connection_exists "$name" || { echo "astra-ctl network wifi forget: no such connection '$name'" >&2; return 1; }
          system_confirm "$yes" "Forget saved Wi-Fi profile '$name'?" || return 1
          if ! nmcli connection delete "$name" >/dev/null 2>&1; then
            echo "ASTRA-NETWORK: FAIL action=wifi-forget name=$name"
            return 1
          fi
          echo "ASTRA-NETWORK: PASS action=wifi-forget name=$name"
          return 0
          ;;
        -h|--help|help) system_network_usage; return 0 ;;
        *) echo "astra-ctl network wifi: unknown action '$action'" >&2; return 2 ;;
      esac
      ;;
    connectivity|ping)
      local host="${1:-}"
      if [ -z "$host" ]; then
        host="$(ip route show default 2>/dev/null | awk '$1 == "default" { print $3; exit }')"
      fi
      [ -n "$host" ] || { echo "astra-ctl network connectivity: no gateway or host available" >&2; echo "ASTRA-NETWORK: FAIL action=connectivity reason=no-target"; return 1; }
      system_valid_host "$host" || { echo "astra-ctl network connectivity: invalid host '$host'" >&2; return 2; }
      command -v ping >/dev/null 2>&1 || { echo "astra-ctl network connectivity: ping is required" >&2; return 1; }
      if ping -c 3 -W 2 "$host" 2>&1 | sed 's/^/  /'; then
        echo "ASTRA-NETWORK: PASS action=connectivity host=$host"
        return 0
      fi
      echo "ASTRA-NETWORK: FAIL action=connectivity host=$host"
      return 1
      ;;
    backup)
      system_require_root network || return 1
      local file="" dest="$SYSTEM_NETWORK_BACKUP_DIR" encrypt=0 pass_stdin=0 explicit_dest=0 paths=() path needed=0 rc=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --dest) [ "$#" -ge 2 ] || { echo "astra-ctl network backup: --dest requires a directory" >&2; return 2; }; dest="$2"; explicit_dest=1; shift ;;
          --encrypt) encrypt=1 ;;
          --passphrase-stdin) pass_stdin=1 ;;
          -h|--help) system_network_usage; return 0 ;;
          -*) echo "astra-ctl network backup: unknown option '$1'" >&2; return 2 ;;
          *) if [ -z "$file" ]; then file="$1"; else echo "astra-ctl network backup: unexpected argument '$1'" >&2; return 2; fi ;;
        esac
        shift
      done
      if [ "$encrypt" -eq 1 ] && [ "$pass_stdin" -ne 1 ]; then
        echo "astra-ctl network backup: --encrypt requires --passphrase-stdin (passphrase is never passed in argv)" >&2
        return 2
      fi
      if [ "$pass_stdin" -eq 1 ] && [ "$encrypt" -ne 1 ]; then
        echo "astra-ctl network backup: --passphrase-stdin requires --encrypt" >&2
        return 2
      fi
      if [ -n "$file" ]; then
        case "$file" in /*) ;; *) echo "astra-ctl network backup: destination file must be an absolute path" >&2; return 2 ;; esac
        [ -b "$file" ] && { echo "astra-ctl network backup: refusing block device destination" >&2; return 1; }
        [ -e "$file" ] && { echo "astra-ctl network backup: destination already exists: $file" >&2; return 1; }
        dest="$(dirname -- "$file")"
        system_backup_destination_valid "$dest" || { echo "astra-ctl network backup: unsafe or missing destination directory: $dest" >&2; return 1; }
      elif [ "$explicit_dest" -eq 1 ]; then
        system_backup_destination_valid "$dest" || { echo "astra-ctl network backup: unsafe or missing destination directory: $dest" >&2; return 1; }
      else
        install -d -m 0700 "$dest" || return 1
      fi
      for path in etc/NetworkManager/system-connections etc/NetworkManager/conf.d etc/resolv.conf; do
        [ -e "/$path" ] && paths+=("$path")
      done
      if [ "${#paths[@]}" -eq 0 ]; then
        echo "astra-ctl network backup: no NetworkManager configuration found" >&2
        return 1
      fi
      needed="$(system_backup_paths_size_kib "${paths[@]}")"
      needed=$(( needed + needed / 5 + 1024 ))
      system_backup_destination_check "$dest" "$needed" || { echo "astra-ctl network backup: backup destination validation failed for $dest" >&2; return 1; }
      if [ "$encrypt" -eq 1 ]; then
        system_backup_read_passphrase || return 2
      fi
      if [ -z "$file" ]; then
        local stamp
        stamp="$(date -u +%Y%m%dT%H%M%SZ)"
        if [ "$encrypt" -eq 1 ]; then
          file="$dest/network-$stamp.tar.enc"
          [ -e "$file" ] && file="$dest/network-$stamp-$$.tar.enc"
        else
          file="$dest/network-$stamp.tar"
          [ -e "$file" ] && file="$dest/network-$stamp-$$.tar"
        fi
      fi
      local tmp_archive tmp_enc tar_tmp manifest_dir count=0 encrypted="no"
      manifest_dir="$(mktemp -d /run/astra-backup-manifest.XXXXXX)" || { SYSTEM_BACKUP_PASSPHRASE=""; return 1; }
      chmod 0700 "$manifest_dir"
      system_backup_write_manifest "$manifest_dir" network || { rm -rf "$manifest_dir"; SYSTEM_BACKUP_PASSPHRASE=""; return 1; }
      tmp_archive="$(mktemp "$dest/.network-backup.XXXXXX")" || { rm -rf "$manifest_dir"; SYSTEM_BACKUP_PASSPHRASE=""; return 1; }
      chmod 0600 "$tmp_archive"
      if ! tar -C / -cpf "$tmp_archive" "${paths[@]}" -C "$manifest_dir" "$SYSTEM_BACKUP_MANIFEST"; then
        rm -rf "$manifest_dir"; rm -f "$tmp_archive"; SYSTEM_BACKUP_PASSPHRASE=""
        echo "ASTRA-NETWORK-BACKUP: FAIL reason=tar"
        return 1
      fi
      rm -rf "$manifest_dir"
      if ! tar -tf "$tmp_archive" >/dev/null 2>&1; then
        rm -f "$tmp_archive"; SYSTEM_BACKUP_PASSPHRASE=""
        echo "ASTRA-NETWORK-BACKUP: FAIL reason=archive-verify"
        return 1
      fi
      count="$(tar -tf "$tmp_archive" | awk 'NF { n++ } END { print n + 0 }')"
      if [ "$encrypt" -eq 1 ]; then
        tmp_enc="$(mktemp "$dest/.network-backup.enc.XXXXXX")" || { rm -f "$tmp_archive"; SYSTEM_BACKUP_PASSPHRASE=""; return 1; }
        chmod 0600 "$tmp_enc"
        if ! system_backup_encrypt_file "$tmp_archive" "$tmp_enc"; then
          rm -f "$tmp_archive" "$tmp_enc"; SYSTEM_BACKUP_PASSPHRASE=""
          echo "ASTRA-NETWORK-BACKUP: FAIL reason=encrypt"
          return 1
        fi
        rm -f "$tmp_archive"
        tar_tmp="$tmp_enc"
        encrypted="yes"
      else
        tar_tmp="$tmp_archive"
      fi
      chmod 0600 "$tar_tmp"
      SYSTEM_BACKUP_PASSPHRASE=""
      if ! mv -n "$tar_tmp" "$file"; then
        rm -f "$tar_tmp"
        echo "astra-ctl network backup: cannot create $file" >&2
        return 1
      fi
      [ -e "$file" ] || { echo "astra-ctl network backup: destination appeared concurrently: $file" >&2; return 1; }
      system_backup_media_summary "$dest"
      echo "Backup archive: $file (mode 0600, encrypted=$encrypted, entries: $count; contains credentials)"
      echo "ASTRA-NETWORK-BACKUP: PASS file=$file entries=$count encrypted=$encrypted"
      return 0
      ;;
    restore)
      local file="" yes=0 pass_stdin=0 allow_foreign=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          --passphrase-stdin) pass_stdin=1 ;;
          --allow-foreign) allow_foreign=1 ;;
          -h|--help) system_network_usage; return 0 ;;
          -*) echo "astra-ctl network restore: unknown option '$1'" >&2; return 2 ;;
          *) if [ -z "$file" ]; then file="$1"; else echo "astra-ctl network restore: unexpected argument '$1'" >&2; return 2; fi ;;
        esac
        shift
      done
      system_require_root network || return 1
      command -v nmcli >/dev/null 2>&1 || { echo "astra-ctl network restore: nmcli is required" >&2; return 1; }
      system_network_restore_file "$file" "$yes" "$pass_stdin" "$allow_foreign"
      return $?
      ;;
    -h|--help|help) system_network_usage ;;
    *) echo "astra-ctl network: unknown subcommand '$sub'" >&2; system_network_usage >&2; return 2 ;;
  esac
}

system_network_archive_valid() {
  local file="$1" entries entry
  [ -n "$file" ] && [ -f "$file" ] && [ -r "$file" ] && [ -s "$file" ] || return 1
  entries="$(tar -tf "$file" 2>/dev/null)" || return 1
  [ -n "$entries" ] || return 1
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    case "$entry" in
      /*|*..*|*$'\n'*) return 1 ;;
      "$SYSTEM_BACKUP_MANIFEST"|etc/NetworkManager/system-connections|etc/NetworkManager/system-connections/*|etc/NetworkManager/conf.d|etc/NetworkManager/conf.d/*|etc/resolv.conf) ;;
      *) return 1 ;;
    esac
  done <<<"$entries"
  if tar -tvf "$file" 2>/dev/null | awk '$1 ~ /^[lhbcp]/ { bad = 1 } END { exit !bad }'; then
    return 1
  fi
  return 0
}

system_network_restore_apply() {
  local file="$1" tmp=""
  tmp="$(mktemp -d /run/astra-network-restore.XXXXXX)" || return 1
  chmod 0700 "$tmp"
  if ! tar -xpf "$file" -C "$tmp" --no-same-owner >/dev/null 2>&1; then
    rm -rf "$tmp"
    return 1
  fi
  # A network backup represents the complete saved-profile set: replace the
  # managed directories (absence in the archive means no saved profiles/overrides).
  install -d -m 0700 /etc/NetworkManager/system-connections || { rm -rf "$tmp"; return 1; }
  find /etc/NetworkManager/system-connections -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
  if [ -d "$tmp/etc/NetworkManager/system-connections" ]; then
    if ! cp -a "$tmp/etc/NetworkManager/system-connections/." /etc/NetworkManager/system-connections/; then
      rm -rf "$tmp"; return 1
    fi
  fi
  find /etc/NetworkManager/system-connections -type f -exec chown root:root {} + 2>/dev/null || true
  find /etc/NetworkManager/system-connections -type f -exec chmod 0600 {} + 2>/dev/null || true
  chown root:root /etc/NetworkManager/system-connections 2>/dev/null || true
  chmod 0700 /etc/NetworkManager/system-connections 2>/dev/null || true
  install -d -m 0755 /etc/NetworkManager/conf.d || { rm -rf "$tmp"; return 1; }
  find /etc/NetworkManager/conf.d -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
  if [ -d "$tmp/etc/NetworkManager/conf.d" ]; then
    cp -a "$tmp/etc/NetworkManager/conf.d/." /etc/NetworkManager/conf.d/ || { rm -rf "$tmp"; return 1; }
  fi
  find /etc/NetworkManager/conf.d -type f -exec chown root:root {} + 2>/dev/null || true
  find /etc/NetworkManager/conf.d -type f -exec chmod 0644 {} + 2>/dev/null || true
  if [ -f "$tmp/etc/resolv.conf" ]; then
    cp -a "$tmp/etc/resolv.conf" /tmp/.astra-resolv-restore.$$ && mv -f /tmp/.astra-resolv-restore.$$ /etc/resolv.conf || { rm -rf "$tmp"; return 1; }
  fi
  rm -rf "$tmp"
  return 0
}

system_network_restore_file() {
  local file="$1" yes="${2:-0}" pass_stdin="${3:-0}" allow_foreign="${4:-0}" safety="" old_ok=0
  local tmpdir="" archive="" encrypted="no" identity_rc=0
  tmpdir="$(mktemp -d /run/astra-network-restore-archive.XXXXXX)" || return 1
  chmod 0700 "$tmpdir"
  archive="$file"
  if system_backup_is_encrypted_file "$file"; then
    encrypted="yes"
    if [ "$pass_stdin" -ne 1 ]; then
      echo "astra-ctl network restore: encrypted backup archive requires --passphrase-stdin" >&2
      echo "ASTRA-NETWORK-RESTORE: FAIL reason=encrypted"
      rm -rf "$tmpdir"
      return 1
    fi
    if ! system_backup_read_passphrase; then
      echo "ASTRA-NETWORK-RESTORE: FAIL reason=passphrase"
      rm -rf "$tmpdir"
      return 1
    fi
    archive="$tmpdir/archive.tar"
    if ! system_backup_decrypt_file "$file" "$archive"; then
      echo "astra-ctl network restore: cannot decrypt $file (wrong passphrase or corrupt archive)" >&2
      echo "ASTRA-NETWORK-RESTORE: FAIL reason=decrypt"
      SYSTEM_BACKUP_PASSPHRASE=""
      rm -rf "$tmpdir"
      return 1
    fi
  elif [ "$pass_stdin" -eq 1 ]; then
    echo "astra-ctl network restore: archive is not encrypted; --passphrase-stdin ignored" >&2
  fi
  if ! system_network_archive_valid "$archive"; then
    echo "astra-ctl network restore: invalid or unsafe backup archive: $file" >&2
    echo "ASTRA-NETWORK-RESTORE: FAIL reason=validation"
    SYSTEM_BACKUP_PASSPHRASE=""
    rm -rf "$tmpdir"
    return 1
  fi
  system_backup_check_identity "$archive" network "$allow_foreign" || identity_rc=$?
  if [ "$identity_rc" -ne 0 ]; then
    if [ "$identity_rc" -eq 2 ]; then
      echo "ASTRA-NETWORK-RESTORE: FAIL reason=foreign-system"
    else
      echo "ASTRA-NETWORK-RESTORE: FAIL reason=manifest"
    fi
    SYSTEM_BACKUP_PASSPHRASE=""
    rm -rf "$tmpdir"
    return 1
  fi
  system_confirm "$yes" "Restore NetworkManager configuration from $file? Current profiles are backed up first." || { SYSTEM_BACKUP_PASSPHRASE=""; rm -rf "$tmpdir"; return 1; }
  install -d -m 0700 "$SYSTEM_NETWORK_BACKUP_DIR" || { SYSTEM_BACKUP_PASSPHRASE=""; rm -rf "$tmpdir"; return 1; }
  safety="$SYSTEM_NETWORK_BACKUP_DIR/pre-restore-$(date -u +%Y%m%dT%H%M%SZ)-$$.tar"
  local tmp_safety
  tmp_safety="$(mktemp "$SYSTEM_NETWORK_BACKUP_DIR/.pre-restore.XXXXXX")" || { SYSTEM_BACKUP_PASSPHRASE=""; rm -rf "$tmpdir"; return 1; }
  chmod 0600 "$tmp_safety"
  local paths=() path
  for path in etc/NetworkManager/system-connections etc/NetworkManager/conf.d etc/resolv.conf; do
    [ -e "/$path" ] && paths+=("$path")
  done
  if [ "${#paths[@]}" -gt 0 ]; then
    if ! tar -C / -cpf "$tmp_safety" "${paths[@]}"; then
      rm -f "$tmp_safety"
      SYSTEM_BACKUP_PASSPHRASE=""
      rm -rf "$tmpdir"
      echo "ASTRA-NETWORK-RESTORE: FAIL reason=safety-backup"
      return 1
    fi
    mv -n "$tmp_safety" "$safety" || { rm -f "$tmp_safety"; echo "astra-ctl network restore: cannot store safety backup" >&2; SYSTEM_BACKUP_PASSPHRASE=""; rm -rf "$tmpdir"; return 1; }
  else
    rm -f "$tmp_safety"
    safety=""
  fi
  if ! system_network_restore_apply "$archive"; then
    if [ -n "$safety" ]; then
      system_network_restore_apply "$safety" >/dev/null 2>&1 || true
    fi
    echo "ASTRA-NETWORK-RESTORE: FAIL reason=apply rolled_back=$([ -n "$safety" ] && echo yes || echo no) safety_backup=${safety:-none} encrypted=$encrypted"
    SYSTEM_BACKUP_PASSPHRASE=""
    rm -rf "$tmpdir"
    return 1
  fi
  systemctl restart NetworkManager.service >/dev/null 2>&1 || true
  local i state=""
  for i in $(seq 1 30); do
    state="$(systemctl is-active NetworkManager.service 2>/dev/null || true)"
    [ "$state" = "active" ] && break
    sleep 1
  done
  if [ "$state" != "active" ]; then
    if [ -n "$safety" ]; then
      if system_network_restore_apply "$safety"; then
        systemctl restart NetworkManager.service >/dev/null 2>&1 || true
      fi
    fi
    echo "ASTRA-NETWORK-RESTORE: FAIL reason=NetworkManager-inactive rolled_back=$([ -n "$safety" ] && echo yes || echo no) encrypted=$encrypted" >&2
    SYSTEM_BACKUP_PASSPHRASE=""
    rm -rf "$tmpdir"
    return 1
  fi
  SYSTEM_BACKUP_PASSPHRASE=""
  rm -rf "$tmpdir"
  echo "NetworkManager is active; saved profiles: $(nmcli -t -f NAME connection show 2>/dev/null | wc -l | tr -d ' ')"
  echo "ASTRA-NETWORK-RESTORE: PASS file=$file safety_backup=${safety:-none} encrypted=$encrypted"
  return 0
}

# ------------------------------------------------------------------ packages

system_package_usage() {
  cat <<'EOF'
Usage: astra-ctl package <command> [arguments]
  list [--filter TEXT]           List installed packages
  search TEXT                    Search available packages (requires package lists)
  show PKG                       Package details, policy, dependencies and hold state
  deps PKG                       Dependency and reverse-dependency diagnostics
  holds                          Show held packages
  hold PKG --yes | unhold PKG --yes
  preview install|remove|purge PKG | preview upgrade|full-upgrade
  install PKG --yes              Install a package with lock and free-space safeguards
  install --local FILE.deb --yes Install a local .deb package with the same safeguards
  remove PKG --yes | purge PKG --yes
  update                         Update APT package lists
  upgrade --yes | full-upgrade --yes
  autoremove --yes
  check                          Check dpkg/APT consistency and report broken packages
  repair                         Repair interrupted/broken package state (dpkg --configure -a)
  repos                          List APT repository configuration (credentials redacted)
  validate-repos                 Validate repository source configuration
  signature                      APT signature verification diagnostics
  cache info|clean|autoclean     Inspect or clean the APT package cache
  history [COUNT]                Show recent APT history entries
EOF
}

system_package_locks_free() {
  local lockfile
  for lockfile in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock /var/cache/apt/archives/lock; do
    if command -v core_lock_file_busy >/dev/null 2>&1; then
      if core_lock_file_busy "$lockfile"; then
        echo "astra-ctl package: another package manager is running ($lockfile is locked)" >&2
        return 1
      fi
    elif command -v flock >/dev/null 2>&1 && [ -e "$lockfile" ]; then
      if ! ( flock -n 9 ) 9>>"$lockfile" 2>/dev/null; then
        echo "astra-ctl package: another package manager is running ($lockfile is locked)" >&2
        return 1
      fi
    fi
  done
  return 0
}

system_package_free_ok() {
  local avail
  avail="$(df -Pk / 2>/dev/null | awk 'NR == 2 { print $4 }')"
  [[ "$avail" =~ ^[0-9]+$ ]] || avail=0
  if [ "$avail" -lt "$SYSTEM_PACKAGE_MIN_FREE_KIB" ]; then
    echo "astra-ctl package: insufficient free space on / (${avail} KiB available; at least ${SYSTEM_PACKAGE_MIN_FREE_KIB} KiB required)" >&2
    return 1
  fi
  return 0
}

system_package_redact_sources() {
  sed -E \
    -e 's#(https?://[^/:@[:space:]]+):[^@/:[:space:]]+@#\1:***@#g' \
    -e 's#([?&](password|token|key)=)[^&[:space:]]+#\1***#Ig'
}

system_package_cli() {
  local sub="${1:-help}"
  shift || true
  case "$sub" in
    list)
      local filter=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --filter) [ "$#" -ge 2 ] || { echo "astra-ctl package list: --filter requires a value" >&2; return 2; }; filter="$2"; shift ;;
          -h|--help) system_package_usage; return 0 ;;
          *) echo "astra-ctl package list: unknown argument '$1'" >&2; return 2 ;;
        esac
        shift
      done
      local rows count
      rows="$(dpkg-query -W -f='${Package}\t${Version}\t${Installed-Size}\t${binary:Summary}\n' 2>/dev/null)" || return 1
      if [ -n "$filter" ]; then
        rows="$(printf '%s\n' "$rows" | awk -v t="$filter" 'BEGIN { t = tolower(t) } index(tolower($0), t)')"
      fi
      count="$(printf '%s\n' "$rows" | awk 'NF { n++ } END { print n + 0 }')"
      printf 'PACKAGE\tVERSION\tSIZE_KIB\tSUMMARY\n'
      printf '%s\n' "$rows" | awk 'NF'
      echo "ASTRA-PACKAGE: PASS action=list count=$count"
      return 0
      ;;
    search)
      local term="${1:-}"
      [ -n "$term" ] || { echo "astra-ctl package search: usage: search TEXT" >&2; return 2; }
      case "$term" in -*) echo "astra-ctl package search: search term must not start with '-'" >&2; return 2 ;; esac
      case "$term" in
        *[[:cntrl:]]*) echo "astra-ctl package search: search term contains control characters" >&2; return 2 ;;
      esac
      if ! printf '%s' "$term" | LC_ALL=C grep -qE '^[A-Za-z0-9+._ -]{1,80}$'; then echo "astra-ctl package search: use letters, digits, spaces and + . - _ only" >&2; return 2; fi
      command -v apt-cache >/dev/null 2>&1 || { echo "astra-ctl package: apt-cache is required" >&2; return 1; }
      local out count
      out="$(apt-cache search --names-only "$term" 2>/dev/null)" || { echo "ASTRA-PACKAGE: FAIL action=search" >&2; return 1; }
      printf '%s\n' "$out"
      count="$(printf '%s\n' "$out" | awk 'NF { n++ } END { print n + 0 }')"
      echo "ASTRA-PACKAGE: PASS action=search term=$term count=$count"
      return 0
      ;;
    show|deps)
      local pkg="${1:-}"
      system_valid_pkg "$pkg" || { echo "astra-ctl package $sub: valid package name required" >&2; return 2; }
      if [ "$sub" = "show" ]; then
        echo "Installed status: $(dpkg-query -W -f='${Status} ${Version}' "$pkg" 2>/dev/null || echo 'not installed')"
        echo "Hold state: $(apt-mark showhold 2>/dev/null | grep -qxF -- "$pkg" && echo held || echo not-held)"
        echo "Summary: $(dpkg-query -W -f='${binary:Summary}' "$pkg" 2>/dev/null || true)"
        echo "APT policy:"
        apt-cache policy "$pkg" 2>/dev/null | sed 's/^/  /' || true
        echo "Package metadata:"
        apt-cache show "$pkg" 2>/dev/null | awk 'NR <= 40' | sed 's/^/  /' || true
      fi
      echo "Dependencies:"
      apt-cache depends "$pkg" 2>/dev/null | sed 's/^/  /' || true
      echo "Reverse dependencies:"
      apt-cache rdepends "$pkg" 2>/dev/null | sed 's/^/  /' || true
      echo "ASTRA-PACKAGE: PASS action=$sub package=$pkg"
      return 0
      ;;
    holds)
      local out count
      out="$(apt-mark showhold 2>/dev/null)" || return 1
      printf '%s\n' "$out" | awk 'NF'
      count="$(printf '%s\n' "$out" | awk 'NF { n++ } END { print n + 0 }')"
      echo "ASTRA-PACKAGE: PASS action=holds count=$count"
      return 0
      ;;
    hold|unhold)
      local pkg="" yes=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          -*) echo "astra-ctl package $sub: unknown option '$1'" >&2; return 2 ;;
          *) if [ -z "$pkg" ]; then pkg="$1"; else echo "astra-ctl package $sub: unexpected argument '$1'" >&2; return 2; fi ;;
        esac
        shift
      done
      system_valid_pkg "$pkg" || { echo "astra-ctl package $sub: valid package name required" >&2; return 2; }
      system_require_root package || return 1
      dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'ok installed$' || {
        echo "astra-ctl package $sub: package '$pkg' is not installed" >&2; return 1;
      }
      system_confirm "$yes" "Run 'apt-mark $sub $pkg'?" || return 1
      if ! apt-mark "$sub" "$pkg" >/dev/null 2>&1; then
        echo "ASTRA-PACKAGE: FAIL action=$sub package=$pkg"
        return 1
      fi
      if [ "$sub" = "hold" ]; then
        apt-mark showhold 2>/dev/null | grep -qxF -- "$pkg" || { echo "ASTRA-PACKAGE: FAIL action=hold package=$pkg verify"; return 1; }
      else
        if apt-mark showhold 2>/dev/null | grep -qxF -- "$pkg"; then echo "ASTRA-PACKAGE: FAIL action=unhold package=$pkg verify"; return 1; fi
      fi
      echo "ASTRA-PACKAGE: PASS action=$sub package=$pkg"
      return 0
      ;;
    preview)
      local action="${1:-}" pkg="${2:-}" rc=0
      command -v apt-get >/dev/null 2>&1 || { echo "astra-ctl package: apt-get is required" >&2; return 1; }
      system_package_locks_free || return 1
      local args=()
      case "$action" in
        install|remove|purge)
          system_valid_pkg "$pkg" || { echo "astra-ctl package preview $action: valid package name required" >&2; return 2; }
          args=(-s "$action" "$pkg")
          ;;
        upgrade) args=(-s upgrade) ;;
        full-upgrade|dist-upgrade) args=(-s dist-upgrade) ;;
        *) echo "astra-ctl package preview: action must be install, remove, purge, upgrade or full-upgrade" >&2; return 2 ;;
      esac
      echo "Preview only; no changes are made (apt-get ${args[*]})."
      if ! DEBIAN_FRONTEND=noninteractive apt-get "${args[@]}" -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold 2>&1; then
        rc=1
      fi
      if [ "$rc" -eq 0 ]; then
        echo "ASTRA-PACKAGE: PASS action=preview preview=$action"
      else
        echo "ASTRA-PACKAGE: FAIL action=preview preview=$action"
      fi
      return "$rc"
      ;;
    install|remove|purge)
      local pkg="" yes=0 local_deb=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          --local)
            [ "$#" -ge 2 ] || { echo "astra-ctl package $sub: --local requires a .deb path" >&2; return 2; }
            [ "$sub" = "install" ] || { echo "astra-ctl package $sub: --local is only valid for install" >&2; return 2; }
            local_deb="$2"
            shift
            ;;
          -*) echo "astra-ctl package $sub: unknown option '$1'" >&2; return 2 ;;
          *) if [ -z "$pkg" ]; then pkg="$1"; else echo "astra-ctl package $sub: unexpected argument '$1'" >&2; return 2; fi ;;
        esac
        shift
      done
      if [ -n "$local_deb" ]; then
        case "$local_deb" in /*) ;; *) echo "astra-ctl package install: --local path must be absolute" >&2; return 2 ;; esac
        if [ ! -f "$local_deb" ] || [ ! -r "$local_deb" ]; then
          echo "astra-ctl package install: local package file not found: $local_deb" >&2
          return 1
        fi
        command -v dpkg-deb >/dev/null 2>&1 || { echo "astra-ctl package install: dpkg-deb is required" >&2; return 1; }
        pkg="$(dpkg-deb -f "$local_deb" Package 2>/dev/null || true)"
      fi
      system_valid_pkg "$pkg" || { echo "astra-ctl package $sub: valid package name required" >&2; return 2; }
      system_require_root package || return 1
      command -v apt-get >/dev/null 2>&1 || { echo "astra-ctl package: apt-get is required" >&2; return 1; }
      system_package_locks_free || return 1
      system_package_free_ok || return 1
      if [ -n "$local_deb" ]; then
        system_confirm "$yes" "Install local package $pkg from $local_deb?" || return 1
      else
        system_confirm "$yes" "Run 'apt-get $sub -y $pkg'?" || return 1
      fi
      if [ -n "$local_deb" ]; then
        if ! DEBIAN_FRONTEND=noninteractive apt-get install -y \
          -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$local_deb"; then
          echo "WARN apt-get could not resolve the local install; trying dpkg -i (dependencies must already be installed)" >&2
          if ! dpkg -i "$local_deb"; then
            echo "ASTRA-PACKAGE: FAIL action=$sub package=$pkg reason=local-install"
            return 1
          fi
        fi
      elif ! DEBIAN_FRONTEND=noninteractive apt-get "$sub" -y \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$pkg"; then
        echo "ASTRA-PACKAGE: FAIL action=$sub package=$pkg"
        return 1
      fi
      if [ "$sub" = "install" ]; then
        dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed' || { echo "ASTRA-PACKAGE: FAIL action=install package=$pkg verify"; return 1; }
      else
        if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then echo "ASTRA-PACKAGE: FAIL action=$sub package=$pkg verify"; return 1; fi
      fi
      echo "ASTRA-PACKAGE: PASS action=$sub package=$pkg"
      return 0
      ;;
    update)
      system_require_root package || return 1
      command -v apt-get >/dev/null 2>&1 || return 1
      system_package_locks_free || return 1
      if ! DEBIAN_FRONTEND=noninteractive apt-get update; then
        echo "ASTRA-PACKAGE: FAIL action=update"
        return 1
      fi
      echo "ASTRA-PACKAGE: PASS action=update"
      return 0
      ;;
    upgrade|full-upgrade|dist-upgrade)
      local yes=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          *) echo "astra-ctl package $sub: unknown argument '$1'" >&2; return 2 ;;
        esac
        shift
      done
      system_require_root package || return 1
      command -v apt-get >/dev/null 2>&1 || return 1
      system_package_locks_free || return 1
      system_package_free_ok || return 1
      system_confirm "$yes" "Run apt-get $sub?" || return 1
      local apt_action="$sub"
      [ "$sub" = "full-upgrade" ] && apt_action="dist-upgrade"
      if ! DEBIAN_FRONTEND=noninteractive apt-get -y \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$apt_action"; then
        echo "ASTRA-PACKAGE: FAIL action=$sub"
        return 1
      fi
      echo "ASTRA-PACKAGE: PASS action=$sub"
      return 0
      ;;
    autoremove)
      local yes=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          *) echo "astra-ctl package autoremove: unknown argument '$1'" >&2; return 2 ;;
        esac
        shift
      done
      system_require_root package || return 1
      system_package_locks_free || return 1
      system_package_free_ok || return 1
      system_confirm "$yes" "Remove automatically installed packages that are no longer required?" || return 1
      if ! DEBIAN_FRONTEND=noninteractive apt-get autoremove -y \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold; then
        echo "ASTRA-PACKAGE: FAIL action=autoremove"
        return 1
      fi
      echo "ASTRA-PACKAGE: PASS action=autoremove"
      return 0
      ;;
    check)
      local rc=0 audit_output
      command -v dpkg >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1 || { echo "astra-ctl package check: dpkg and apt-get are required" >&2; return 1; }
      audit_output="$(dpkg --audit 2>&1 || true)"
      if [ -n "$audit_output" ]; then
        echo "dpkg --audit:"
        printf '%s\n' "$audit_output" | sed 's/^/  /'
        rc=1
      else
        echo "dpkg --audit: clean"
      fi
      system_package_locks_free || rc=1
      if apt-get check >/dev/null 2>&1; then
        echo "apt-get check: clean"
      else
        echo "apt-get check: broken dependencies detected"
        rc=1
      fi
      if [ "$rc" -eq 0 ]; then
        echo "ASTRA-PACKAGE: PASS action=check"
      else
        echo "ASTRA-PACKAGE: FAIL action=check"
      fi
      return "$rc"
      ;;
    repair)
      if declare -F cmd_repair >/dev/null 2>&1; then
        cmd_repair
        return $?
      fi
      echo "ASTRA-PACKAGE: FAIL action=repair reason=helper-missing"
      return 1
      ;;
    repos)
      local files=() f count=0
      [ -f /etc/apt/sources.list ] && files+=(/etc/apt/sources.list)
      if [ -d /etc/apt/sources.list.d ]; then
        while IFS= read -r f; do files+=("$f"); done < <(find /etc/apt/sources.list.d -maxdepth 1 -type f \( -name '*.list' -o -name '*.sources' \) 2>/dev/null | sort)
      fi
      for f in "${files[@]}"; do
        echo "== $f =="
        sed -E '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$f" 2>/dev/null | system_package_redact_sources
        count=$((count + 1))
      done
      echo "ASTRA-PACKAGE: PASS action=repos files=$count"
      return 0
      ;;
    validate-repos)
      local issues=0 f line count=0
      local files=()
      [ -f /etc/apt/sources.list ] && files+=(/etc/apt/sources.list)
      if [ -d /etc/apt/sources.list.d ]; then
        while IFS= read -r f; do files+=("$f"); done < <(find /etc/apt/sources.list.d -maxdepth 1 -type f \( -name '*.list' -o -name '*.sources' \) 2>/dev/null | sort)
      fi
      if [ "${#files[@]}" -eq 0 ]; then
        echo "FAIL no APT repository configuration found"
        issues=$((issues + 1))
      fi
      for f in "${files[@]}"; do
        count=$((count + 1))
        if [ ! -r "$f" ]; then echo "FAIL $f is not readable"; issues=$((issues + 1)); continue; fi
        case "$f" in
          *.list)
            while IFS= read -r line; do
              line="${line#"${line%%[![:space:]]*}"}"
              [ -z "$line" ] && continue
              case "$line" in \#*) continue ;; esac
              if ! printf '%s\n' "$line" | grep -qE '^(deb|deb-src)[[:space:]]+(\[[^]]*\][[:space:]]+)?(https?|file|copy):[^[:space:]]+[[:space:]]+[^[:space:]]+'; then
                echo "FAIL $f: malformed line: $line"
                issues=$((issues + 1))
              fi
            done < "$f"
            ;;
          *.sources)
            for field in Types URIs Suites Components; do
              if ! grep -qE "^${field}:" "$f"; then
                if [ "$field" = "Components" ] && grep -qE '^(Types|URIs|Suites):' "$f" && ! grep -qE '^Components:' "$f"; then
                  echo "FAIL $f: missing field ${field}"
                  issues=$((issues + 1))
                elif [ "$field" != "Components" ]; then
                  echo "FAIL $f: missing field ${field}"
                  issues=$((issues + 1))
                fi
              fi
            done
            ;;
        esac
      done
      if [ "$issues" -eq 0 ]; then
        echo "ASTRA-PACKAGE: PASS action=validate-repos files=$count issues=0"
        return 0
      fi
      echo "ASTRA-PACKAGE: FAIL action=validate-repos files=$count issues=$issues"
      return 1
      ;;
    signature)
      local insecure verified keyrings=0 signed_by=0 issues=0 f
      insecure="$(apt-config dump 2>/dev/null | awk -F'"' '/^Acquire::AllowInsecureRepositories / { print $2; exit }')"
      verified="$(apt-config dump 2>/dev/null | awk -F'"' '/^Acquire::https::Verify-Peer / { print $2; exit }')"
      echo "Acquire::AllowInsecureRepositories: ${insecure:-unset}"
      echo "Acquire::https::Verify-Peer: ${verified:-unset}"
      [ "$insecure" = "false" ] || { echo "WARN insecure repositories are not explicitly disabled"; }
      for f in /etc/apt/trusted.gpg.d/*.gpg /usr/share/keyrings/*.gpg; do
        [ -f "$f" ] || continue
        if [ -r "$f" ]; then keyrings=$((keyrings + 1)); else echo "FAIL keyring not readable: $f"; issues=$((issues + 1)); fi
      done
      if [ -d /etc/apt/sources.list.d ]; then
        while IFS= read -r f; do
          [ -n "$f" ] || continue
          signed_by=$((signed_by + 1))
          local ref
          ref="$(grep -hEo '^Signed-By:[[:space:]]*[^[:space:]]+' "$f" 2>/dev/null | head -n 1 | awk '{ print $2 }')"
          if [ -n "$ref" ] && [ ! -e "$ref" ]; then echo "FAIL Signed-By keyring missing: $ref"; issues=$((issues + 1)); fi
        done < <(find /etc/apt/sources.list.d -maxdepth 1 -type f -name '*.sources' 2>/dev/null)
      fi
      echo "Readable APT keyrings: $keyrings (Signed-By references: $signed_by)"
      local lists=0 verified_lists=0
      if [ -d /var/lib/apt/lists ]; then
        lists="$(find /var/lib/apt/lists -maxdepth 1 -type f \( -name '*InRelease' -o -name '*Release.gpg' \) 2>/dev/null | wc -l | tr -d ' ')"
        if [ "$lists" -gt 0 ]; then
          verified_lists="$lists"
          echo "Downloaded repository signature files present: $lists"
        else
          echo "Downloaded repository signature files: none present yet (package lists not updated)"
        fi
      fi
      if [ "$keyrings" -eq 0 ] && [ "$lists" -gt 0 ]; then echo "FAIL no APT keyrings found"; issues=$((issues + 1)); fi
      if [ "$issues" -eq 0 ]; then
        echo "ASTRA-PACKAGE: PASS action=signature keyrings=$keyrings signed_files=$verified_lists insecure_repos=${insecure:-unset}"
        return 0
      fi
      echo "ASTRA-PACKAGE: FAIL action=signature issues=$issues"
      return 1
      ;;
    cache)
      local action="${1:-info}"
      case "$action" in
        info)
          local dir="/var/cache/apt/archives" size count
          size="$(du -sk "$dir" 2>/dev/null | awk '{ print $1 }')"
          count="$(find "$dir" -maxdepth 1 -type f -name '*.deb' 2>/dev/null | wc -l | tr -d ' ')"
          echo "APT cache: ${size:-0} KiB in ${count} .deb file(s)"
          echo "ASTRA-PACKAGE: PASS action=cache-info size_kib=${size:-0} debs=$count"
          return 0
          ;;
        clean|autoclean)
          system_require_root package || return 1
          system_package_locks_free || return 1
          local apt_arg="clean"
          [ "$action" = "autoclean" ] && apt_arg="autoclean"
          if ! apt-get "$apt_arg" >/dev/null 2>&1; then
            echo "ASTRA-PACKAGE: FAIL action=cache-$action"
            return 1
          fi
          echo "ASTRA-PACKAGE: PASS action=cache-$action"
          return 0
          ;;
        *) echo "astra-ctl package cache: usage: cache info|clean|autoclean" >&2; return 2 ;;
      esac
      ;;
    history)
      local count="${1:-20}"
      [[ "$count" =~ ^[0-9]{1,3}$ ]] && [ "$count" -ge 1 ] && [ "$count" -le 200 ] || { echo "astra-ctl package history: COUNT must be 1-200" >&2; return 2; }
      if [ -r /var/log/apt/history.log ]; then
        awk -v max="$count" '
          function flush() {
            if (entry != "") {
              entries++
              ring[((entries - 1) % max) + 1] = entry
              entry = ""
            }
          }
          /^Timestamp:/ { flush() }
          { entry = entry $0 "\n" }
          END {
            flush()
            total = (entries < max ? entries : max)
            start = entries - total + 1
            for (i = start; i <= entries; i++) {
              print "---"
              printf "%s", ring[((i - 1) % max) + 1]
            }
          }
        ' /var/log/apt/history.log | system_package_redact_sources
      else
        echo "No APT history log found (/var/log/apt/history.log)."
      fi
      echo "ASTRA-PACKAGE: PASS action=history"
      return 0
      ;;
    -h|--help|help) system_package_usage ;;
    *) echo "astra-ctl package: unknown subcommand '$sub'" >&2; system_package_usage >&2; return 2 ;;
  esac
}

# ---------------------------------------------------- configuration recovery

system_config_usage() {
  cat <<'EOF'
Usage: astra-ctl config <command> [arguments]
  verify                         Detect incomplete system configuration
  backup [--dest DIR] [--encrypt --passphrase-stdin] --yes
                                 Back up critical configuration to a mode-0600 archive
                                 (optional AES-256/PBKDF2 encryption; passphrase via stdin only)
  restore FILE [--passphrase-stdin] [--allow-foreign] --yes
                                 Validate and restore a configuration archive with rollback
                                 (manifest machine-id check unless --allow-foreign)
EOF
}

system_config_collect_paths() {
  local path
  for path in etc/fstab etc/crypttab etc/default/grub etc/hostname etc/hosts \
              etc/apt/sources.list etc/apt/sources.list.d etc/NetworkManager/system-connections \
              etc/NetworkManager/conf.d etc/mdadm/mdadm.conf etc/sysctl.d/90-astra.conf; do
    [ -e "/$path" ] && printf '%s\n' "$path"
  done
  return 0
}

system_config_archive_valid() {
  local file="$1" entries entry
  [ -n "$file" ] && [ -f "$file" ] && [ -r "$file" ] && [ -s "$file" ] || return 1
  entries="$(tar -tf "$file" 2>/dev/null)" || return 1
  [ -n "$entries" ] || return 1
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    case "$entry" in
      /*|*..*|*$'\n'*) return 1 ;;
      "$SYSTEM_BACKUP_MANIFEST"|etc/fstab|etc/crypttab|etc/default/grub|etc/hostname|etc/hosts|etc/apt/sources.list|\
      etc/apt/sources.list.d|etc/apt/sources.list.d/*|\
      etc/NetworkManager/system-connections|etc/NetworkManager/system-connections/*|\
      etc/NetworkManager/conf.d|etc/NetworkManager/conf.d/*|\
      etc/mdadm/mdadm.conf|etc/sysctl.d/90-astra.conf) ;;
      *) return 1 ;;
    esac
  done <<<"$entries"
  if tar -tvf "$file" 2>/dev/null | awk '$1 ~ /^[lhbcp]/ { bad = 1 } END { exit !bad }'; then
    return 1
  fi
  return 0
}

system_config_backup_to() {
  local dest="$1" label="${2:-config}" encrypt="${3:-0}" stamp file tar_tmp manifest_dir count=0 tmp_archive tmp_enc encrypted="no"
  local paths=() path
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  if [ "$encrypt" -eq 1 ]; then
    file="$dest/astra-$label-$stamp.tar.enc"
    [ -e "$file" ] && file="$dest/astra-$label-$stamp-$$.tar.enc"
  else
    file="$dest/astra-$label-$stamp.tar"
    [ -e "$file" ] && file="$dest/astra-$label-$stamp-$$.tar"
  fi
  while IFS= read -r path; do [ -n "$path" ] && paths+=("$path"); done < <(system_config_collect_paths)
  if [ "${#paths[@]}" -eq 0 ]; then
    echo "astra-ctl config backup: no configuration files found" >&2
    return 1
  fi
  manifest_dir="$(mktemp -d /run/astra-backup-manifest.XXXXXX)" || return 1
  chmod 0700 "$manifest_dir"
  if ! system_backup_write_manifest "$manifest_dir" config; then
    rm -rf "$manifest_dir"
    return 1
  fi
  tmp_archive="$(mktemp "$dest/.astra-config-backup.XXXXXX")" || { rm -rf "$manifest_dir"; return 1; }
  chmod 0600 "$tmp_archive"
  if ! tar -C / -cpf "$tmp_archive" "${paths[@]}" -C "$manifest_dir" "$SYSTEM_BACKUP_MANIFEST"; then
    rm -rf "$manifest_dir"
    rm -f "$tmp_archive"
    echo "ASTRA-CONFIG-BACKUP: FAIL reason=tar"
    return 1
  fi
  rm -rf "$manifest_dir"
  if ! tar -tf "$tmp_archive" >/dev/null 2>&1; then
    rm -f "$tmp_archive"
    echo "ASTRA-CONFIG-BACKUP: FAIL reason=archive-verify"
    return 1
  fi
  count="$(tar -tf "$tmp_archive" | awk 'NF { n++ } END { print n + 0 }')"
  if [ "$encrypt" -eq 1 ]; then
    tmp_enc="$(mktemp "$dest/.astra-config-backup.enc.XXXXXX")" || { rm -f "$tmp_archive"; return 1; }
    chmod 0600 "$tmp_enc"
    if ! system_backup_encrypt_file "$tmp_archive" "$tmp_enc"; then
      rm -f "$tmp_archive" "$tmp_enc"
      echo "ASTRA-CONFIG-BACKUP: FAIL reason=encrypt"
      return 1
    fi
    rm -f "$tmp_archive"
    tar_tmp="$tmp_enc"
    encrypted="yes"
  else
    tar_tmp="$tmp_archive"
  fi
  chmod 0600 "$tar_tmp"
  if ! mv -n "$tar_tmp" "$file"; then
    rm -f "$tar_tmp"
    echo "astra-ctl config backup: cannot create $file" >&2
    return 1
  fi
  [ -e "$file" ] || { echo "astra-ctl config backup: backup file missing after move: $file" >&2; return 1; }
  system_backup_media_summary "$dest"
  echo "Configuration backup: $file (mode 0600, encrypted=$encrypted, entries: $count; may contain credentials)"
  echo "ASTRA-CONFIG-BACKUP: PASS file=$file entries=$count encrypted=$encrypted"
  return 0
}

system_config_restore_apply() {
  local file="$1" tmp rc=0
  tmp="$(mktemp -d /run/astra-config-restore.XXXXXX)" || return 1
  chmod 0700 "$tmp"
  if ! tar -xpf "$file" -C "$tmp" --no-same-owner >/dev/null 2>&1; then
    rm -rf "$tmp"
    return 1
  fi
  local rel src dst dir mode
  local files=()
  while IFS= read -r rel; do [ -n "$rel" ] && files+=("$rel"); done < <(cd "$tmp" && find etc -type f 2>/dev/null | sort)
  for rel in "${files[@]}"; do
    src="$tmp/$rel"
    dst="/$rel"
    dir="$(dirname -- "$dst")"
    install -d -m 0755 "$dir" || { rc=1; break; }
    mode="0644"
    case "$rel" in
      etc/NetworkManager/system-connections/*) mode="0600" ;;
      etc/fstab|etc/hostname|etc/hosts|etc/crypttab|etc/default/grub) mode="0644" ;;
    esac
    local staged="$dir/.astra-restore.$$"
    if ! install -m "$mode" -o root -g root "$src" "$staged"; then rc=1; break; fi
    if ! mv -f "$staged" "$dst"; then rm -f "$staged"; rc=1; break; fi
  done
  if [ "$rc" -eq 0 ] && [ -d "$tmp/etc/NetworkManager/system-connections" ]; then
    chown root:root /etc/NetworkManager/system-connections 2>/dev/null || true
    chmod 0700 /etc/NetworkManager/system-connections 2>/dev/null || true
  fi
  rm -rf "$tmp"
  return "$rc"
}

system_config_cli() {
  local sub="${1:-help}"
  shift || true
  case "$sub" in
    verify)
      local live=0 issues=0 warnings=0 path
      grep -qE '(^| )boot=live( |$)' /proc/cmdline 2>/dev/null && live=1
      for path in /etc/fstab /etc/passwd /etc/group /etc/hostname /etc/os-release; do
        if [ ! -r "$path" ] || [ ! -s "$path" ]; then
          echo "FAIL missing or empty required configuration: $path"
          issues=$((issues + 1))
        fi
      done
      if grep -qsE '^[[:space:]]*(deb|deb-src)[[:space:]]|^(Types|URIs|Suites):' /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null; then
        echo "OK APT repository configuration present"
      else
        echo "FAIL no APT repository configuration found"
        issues=$((issues + 1))
      fi
      if [ -f /etc/astra/first-boot ]; then
        echo "FAIL first-boot setup is incomplete (/etc/astra/first-boot marker present)"
        issues=$((issues + 1))
      else
        echo "OK first-boot setup completed"
      fi
      if command -v dpkg >/dev/null 2>&1; then
        local audit
        audit="$(dpkg --audit 2>&1 || true)"
        if [ -n "$audit" ]; then
          echo "FAIL dpkg reports incomplete package configuration"
          issues=$((issues + 1))
        else
          echo "OK dpkg package database consistent"
        fi
      fi
      if command -v systemctl >/dev/null 2>&1; then
        local failed
        failed="$(systemctl --failed --no-legend --plain --no-pager 2>/dev/null | awk 'NF { n++ } END { print n + 0 }')"
        if [ "${failed:-0}" -gt 0 ]; then
          echo "WARN $failed failed systemd unit(s)"
          warnings=$((warnings + 1))
        else
          echo "OK no failed systemd units"
        fi
      fi
      if [ "$live" -eq 0 ]; then
        if ls /boot/vmlinuz-* >/dev/null 2>&1 && ls /boot/initrd.img-* >/dev/null 2>&1 && [ -s /boot/grub/grub.cfg ]; then
          echo "OK installed kernel, initramfs and GRUB configuration present"
        else
          echo "FAIL installed boot files are incomplete (kernel, initramfs or grub.cfg missing)"
          issues=$((issues + 1))
        fi
        if [ -r /etc/crypttab ] && grep -q '^cryptroot ' /etc/crypttab 2>/dev/null; then
          if grep -q '^cryptroot UUID=' /etc/crypttab; then
            echo "OK encrypted root crypttab entry present"
          else
            echo "FAIL cryptroot entry is malformed in /etc/crypttab"
            issues=$((issues + 1))
          fi
        fi
      fi
      if command -v astra-ctl >/dev/null 2>&1; then
        local fstab_out fstab_rc
        fstab_out="$(astra-ctl storage fstab check 2>&1)" || fstab_rc=$?
        fstab_rc="${fstab_rc:-0}"
        if [ "$fstab_rc" -ne 0 ]; then
          echo "FAIL fstab validation reports problems"
          printf '%s\n' "$fstab_out" | grep '^FAIL' | head -n 5 | sed 's/^/  /'
          issues=$((issues + 1))
        else
          echo "OK fstab validation passed"
        fi
      fi
      if [ "$issues" -eq 0 ]; then
        echo "ASTRA-CONFIG-VERIFY: PASS issues=0 warnings=$warnings"
        return 0
      fi
      echo "ASTRA-CONFIG-VERIFY: FAIL issues=$issues warnings=$warnings"
      return 1
      ;;
    backup)
      local dest="$SYSTEM_CONFIG_BACKUP_DIR" yes=0 explicit=0 encrypt=0 pass_stdin=0 paths=() path needed=0 rc=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --dest) [ "$#" -ge 2 ] || { echo "astra-ctl config backup: --dest requires a directory" >&2; return 2; }; dest="$2"; explicit=1; shift ;;
          --encrypt) encrypt=1 ;;
          --passphrase-stdin) pass_stdin=1 ;;
          --yes) yes=1 ;;
          -h|--help) system_config_usage; return 0 ;;
          *) echo "astra-ctl config backup: unknown argument '$1'" >&2; return 2 ;;
        esac
        shift
      done
      if [ "$encrypt" -eq 1 ] && [ "$pass_stdin" -ne 1 ]; then
        echo "astra-ctl config backup: --encrypt requires --passphrase-stdin (passphrase is never passed in argv)" >&2
        return 2
      fi
      if [ "$pass_stdin" -eq 1 ] && [ "$encrypt" -ne 1 ]; then
        echo "astra-ctl config backup: --passphrase-stdin requires --encrypt" >&2
        return 2
      fi
      system_require_root config || return 1
      if [ "$explicit" -eq 1 ]; then
        system_backup_destination_valid "$dest" || { echo "astra-ctl config backup: unsafe backup destination (use a directory under /mnt, /media or /run/media, or another mounted filesystem)" >&2; return 1; }
      else
        install -d -m 0700 "$dest" || return 1
      fi
      while IFS= read -r path; do [ -n "$path" ] && paths+=("$path"); done < <(system_config_collect_paths)
      [ "${#paths[@]}" -gt 0 ] || { echo "astra-ctl config backup: no configuration files found" >&2; return 1; }
      needed="$(system_backup_paths_size_kib "${paths[@]}")"
      needed=$(( needed + needed / 5 + 1024 ))
      system_backup_destination_check "$dest" "$needed" || { echo "astra-ctl config backup: backup destination validation failed for $dest" >&2; return 1; }
      system_confirm "$yes" "Back up critical system configuration to $dest?" || return 1
      if [ "$encrypt" -eq 1 ]; then
        system_backup_read_passphrase || return 2
      fi
      system_config_backup_to "$dest" config "$encrypt" || rc=$?
      SYSTEM_BACKUP_PASSPHRASE=""
      return "$rc"
      ;;
    restore)
      local file="" yes=0 safety="" pass_stdin=0 allow_foreign=0 tmpdir="" archive="" encrypted="no" identity_rc=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --yes) yes=1 ;;
          --passphrase-stdin) pass_stdin=1 ;;
          --allow-foreign) allow_foreign=1 ;;
          -h|--help) system_config_usage; return 0 ;;
          -*) echo "astra-ctl config restore: unknown option '$1'" >&2; return 2 ;;
          *) if [ -z "$file" ]; then file="$1"; else echo "astra-ctl config restore: unexpected argument '$1'" >&2; return 2; fi ;;
        esac
        shift
      done
      system_require_root config || return 1
      [ -n "$file" ] || { echo "astra-ctl config restore: FILE required" >&2; return 2; }
      tmpdir="$(mktemp -d /run/astra-config-restore-archive.XXXXXX)" || return 1
      chmod 0700 "$tmpdir"
      archive="$file"
      if system_backup_is_encrypted_file "$file"; then
        encrypted="yes"
        if [ "$pass_stdin" -ne 1 ]; then
          echo "astra-ctl config restore: encrypted backup archive requires --passphrase-stdin" >&2
          echo "ASTRA-CONFIG-RESTORE: FAIL reason=encrypted"
          rm -rf "$tmpdir"
          return 1
        fi
        if ! system_backup_read_passphrase; then
          echo "ASTRA-CONFIG-RESTORE: FAIL reason=passphrase"
          rm -rf "$tmpdir"
          return 1
        fi
        archive="$tmpdir/archive.tar"
        if ! system_backup_decrypt_file "$file" "$archive"; then
          echo "astra-ctl config restore: cannot decrypt $file (wrong passphrase or corrupt archive)" >&2
          echo "ASTRA-CONFIG-RESTORE: FAIL reason=decrypt"
          SYSTEM_BACKUP_PASSPHRASE=""
          rm -rf "$tmpdir"
          return 1
        fi
      elif [ "$pass_stdin" -eq 1 ]; then
        echo "astra-ctl config restore: archive is not encrypted; --passphrase-stdin ignored" >&2
      fi
      if ! system_config_archive_valid "$archive"; then
        echo "astra-ctl config restore: invalid or unsafe configuration archive: $file" >&2
        echo "ASTRA-CONFIG-RESTORE: FAIL reason=validation"
        SYSTEM_BACKUP_PASSPHRASE=""
        rm -rf "$tmpdir"
        return 1
      fi
      system_backup_check_identity "$archive" config "$allow_foreign" || identity_rc=$?
      if [ "$identity_rc" -ne 0 ]; then
        if [ "$identity_rc" -eq 2 ]; then
          echo "ASTRA-CONFIG-RESTORE: FAIL reason=foreign-system"
        else
          echo "ASTRA-CONFIG-RESTORE: FAIL reason=manifest"
        fi
        SYSTEM_BACKUP_PASSPHRASE=""
        rm -rf "$tmpdir"
        return 1
      fi
      system_confirm "$yes" "Restore configuration from $file? Current configuration is backed up first." || { SYSTEM_BACKUP_PASSPHRASE=""; rm -rf "$tmpdir"; return 1; }
      install -d -m 0700 "$SYSTEM_CONFIG_BACKUP_DIR" || { SYSTEM_BACKUP_PASSPHRASE=""; rm -rf "$tmpdir"; return 1; }
      local before_file
      before_file="$(system_config_backup_to "$SYSTEM_CONFIG_BACKUP_DIR" pre-restore | awk '/^ASTRA-CONFIG-BACKUP: PASS file=/ { sub(/^.*file=/, ""); sub(/ entries=.*/, ""); print; exit }')"
      if [ -z "$before_file" ] || [ ! -s "$before_file" ]; then
        echo "ASTRA-CONFIG-RESTORE: FAIL reason=safety-backup"
        SYSTEM_BACKUP_PASSPHRASE=""
        rm -rf "$tmpdir"
        return 1
      fi
      safety="$before_file"
      if ! system_config_restore_apply "$archive"; then
        if system_config_restore_apply "$safety" >/dev/null 2>&1; then
          echo "ASTRA-CONFIG-RESTORE: FAIL reason=apply rolled_back=yes safety_backup=$safety encrypted=$encrypted"
        else
          echo "ASTRA-CONFIG-RESTORE: FAIL reason=apply rolled_back=no safety_backup=$safety encrypted=$encrypted"
        fi
        SYSTEM_BACKUP_PASSPHRASE=""
        rm -rf "$tmpdir"
        return 1
      fi
      SYSTEM_BACKUP_PASSPHRASE=""
      rm -rf "$tmpdir"
      echo "Restored configuration from $file (safety backup: $safety, encrypted=$encrypted)."
      echo "ASTRA-CONFIG-RESTORE: PASS file=$file safety_backup=$safety encrypted=$encrypted"
      return 0
      ;;
    -h|--help|help) system_config_usage ;;
    *) echo "astra-ctl config: unknown subcommand '$sub'" >&2; system_config_usage >&2; return 2 ;;
  esac
}
