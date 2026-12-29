#!/bin/bash
# In-guest RAID persistence and recovery test phases for raid-persistence.sh.
# Runs as root on an installed Astra OS with disposable /dev/vdb and /dev/vdc
# disks attached (the host omits /dev/vdc in the missing-member phase).
# Usage: raid-persistence-guest.sh setup|verify|missing|recovered
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
PHASE="${1:?usage: raid-persistence-guest.sh setup|verify|missing|recovered}"
STATE_FILE="/var/lib/astra-raid-persist-test"
say() { printf 'ASTRA-RAID-PERSIST-TEST: %s\n' "$*"; }
fail() { printf 'ASTRA-RAID-PERSIST-TEST: FAIL %s\n' "$*" >&2; exit 1; }

wait_array() {
  local i
  for i in $(seq 1 240); do
    if grep -q '^md9[[:space:]]*:' /proc/mdstat 2>/dev/null \
        && ! grep -qE 'resync=|recovery=|reshape=' /proc/mdstat \
        && grep -A1 '^md9[[:space:]]*:' /proc/mdstat | grep -q '\[UU\]'; then
      return 0
    fi
    sleep 0.5
  done
  return 1
}

case "$PHASE" in
  setup)
    [ -b /dev/vdb ] && [ -b /dev/vdc ] || fail "two disposable disks are required"
    parted -s /dev/vdb mklabel gpt
    parted -s /dev/vdb mkpart member 1MiB 100%
    parted -s /dev/vdc mklabel gpt
    parted -s /dev/vdc mkpart member 1MiB 100%
    udevadm settle >/dev/null 2>&1 || true
    for _ in $(seq 1 40); do [ -b /dev/vdb1 ] && [ -b /dev/vdc1 ] && break; sleep 0.25; done
    [ -b /dev/vdb1 ] && [ -b /dev/vdc1 ] || fail "member partitions did not appear"
    astra-ctl storage raid create /dev/md9 --level raid1 --raid-devices 2 \
      --members /dev/vdb1,/dev/vdc1 --yes | tee /tmp/astra-raid-create.txt
    grep -q 'ASTRA-RAID: PASS action=create array=/dev/md9' /tmp/astra-raid-create.txt \
      || fail "RAID create failed"
    wait_array || fail "md9 did not become clean [UU] after creation"
    mkfs.ext4 -F -q -L ASTRA_RAID /dev/md9
    install -d -m 0755 /mnt/astra-raid
    mount /dev/md9 /mnt/astra-raid
    marker_content="astra-raid-persist-marker-$(date -u +%s)"
    printf '%s\n' "$marker_content" > /mnt/astra-raid/marker
    sync
    umount /mnt/astra-raid
    rmdir /mnt/astra-raid
    astra-ctl storage raid save-config --yes | tee /tmp/astra-raid-config.txt
    grep -q 'ASTRA-RAID-CONFIG: PASS action=save' /tmp/astra-raid-config.txt || fail "save-config failed"
    grep -q '^# BEGIN ASTRA MANAGED ARRAYS$' /etc/mdadm/mdadm.conf || fail "managed block missing from mdadm.conf"
    grep -q '^ARRAY /dev/md9 metadata=1.2 UUID=' /etc/mdadm/mdadm.conf || fail "ARRAY line missing from mdadm.conf"
    astra-ctl storage raid validate-config | tee /tmp/astra-raid-validate.txt
    grep -q 'ASTRA-RAID-CONFIG: PASS action=validate' /tmp/astra-raid-validate.txt || fail "validate-config failed"
    systemctl is-enabled astra-raid-assemble.service >/dev/null 2>&1 || fail "astra-raid-assemble.service is not enabled"
    cat > /tmp/astra-raid-bad.conf <<'EOF'
# BEGIN ASTRA MANAGED ARRAYS
ARRAY /dev/md9 metadata=1.2 UUID=not-a-uuid
# END ASTRA MANAGED ARRAYS
EOF
    set +e
    astra-ctl storage raid validate-config --file /tmp/astra-raid-bad.conf >/tmp/astra-raid-bad.txt 2>&1
    bad_rc=$?
    set -e
    [ "$bad_rc" -eq 1 ] || fail "invalid mdadm configuration was not rejected (rc=$bad_rc)"
    grep -q 'ASTRA-RAID-CONFIG: FAIL' /tmp/astra-raid-bad.txt || fail "invalid config failure marker missing"
    uuid="$(sed -n 's/^ARRAY \/dev\/md9 .* UUID=\(.*\)$/\1/p' /etc/mdadm/mdadm.conf | head -n 1)"
    [ -n "$uuid" ] || fail "could not read saved array UUID"
    install -d -m 0755 /var/lib
    printf 'uuid=%s\nmarker=%s\n' "$uuid" "$marker_content" > "$STATE_FILE"
    rm -f /tmp/astra-raid-create.txt /tmp/astra-raid-config.txt /tmp/astra-raid-validate.txt /tmp/astra-raid-bad.conf /tmp/astra-raid-bad.txt
    say "PASS phase=setup uuid=$uuid config=present invalid_config_rejected=1"
    ;;
  verify|recovered)
    [ -b /dev/vdb ] && [ -b /dev/vdc ] || fail "two disposable disks are required"
    [ -f "$STATE_FILE" ] || fail "missing state file"
    wait_array || { cat /proc/mdstat >&2; [ -f /run/astra-raid-assemble.log ] && cat /run/astra-raid-assemble.log >&2; fail "md9 was not assembled cleanly at boot"; }
    astra-ctl storage raid status | tee /tmp/astra-raid-status.txt
    grep -q 'RAID-STATUS: PASS' /tmp/astra-raid-status.txt || fail "raid status failed"
    astra-ctl storage raid detail /dev/md9 | tee /tmp/astra-raid-detail.txt
    grep -q 'ASTRA-RAID: PASS action=detail array=/dev/md9' /tmp/astra-raid-detail.txt || fail "raid detail failed"
    astra-ctl storage raid validate-config | grep -q 'ASTRA-RAID-CONFIG: PASS' || fail "persisted mdadm.conf became invalid"
    astra-ctl storage recover | tee /tmp/astra-raid-recover.txt
    grep -q 'ASTRA-RECOVERY: PASS' /tmp/astra-raid-recover.txt || fail "recovery diagnostics failed on healthy installed system"
    grep -q 'RAID-DIAGNOSE: PASS' /tmp/astra-raid-recover.txt || fail "recovery diagnostics lack RAID report"
    grep -q 'ARRAY name=md9' /tmp/astra-raid-recover.txt || fail "recovery diagnostics do not report active md9"
    grep -q 'Recovery report:' /tmp/astra-raid-recover.txt || fail "recovery diagnostics lack structured report"
    install -d -m 0755 /mnt/astra-raid
    mount /dev/md9 /mnt/astra-raid || fail "cannot mount persisted md9"
    expected_marker="$(sed -n 's/^marker=//p' "$STATE_FILE" | head -n 1)"
    if [ "$(cat /mnt/astra-raid/marker 2>/dev/null || true)" != "$expected_marker" ]; then
      umount /mnt/astra-raid || true
      fail "data marker mismatch after boot assembly"
    fi
    umount /mnt/astra-raid
    rmdir /mnt/astra-raid
    log_note=""
    if [ -r /run/astra-raid-assemble.log ]; then log_note=" assemble_log=$(tr '\n' '|' < /run/astra-raid-assemble.log | cut -c1-200)"; fi
    if [ "$PHASE" = "verify" ]; then
      astra-ctl storage raid stop /dev/md9 --yes | tee /tmp/astra-raid-stop.txt
      grep -q 'ASTRA-RAID: PASS action=stop array=/dev/md9' /tmp/astra-raid-stop.txt || fail "raid stop failed"
      ! grep -q '^md9[[:space:]]*:' /proc/mdstat || fail "md9 still active after stop"
    fi
    rm -f /tmp/astra-raid-status.txt /tmp/astra-raid-detail.txt /tmp/astra-raid-stop.txt /tmp/astra-raid-recover.txt
    say "PASS phase=$PHASE array=active data=verified${log_note}"
    ;;
  missing)
    [ -b /dev/vdb ] || fail "/dev/vdb missing"
    [ ! -b /dev/vdc ] || fail "/dev/vdc should be absent in missing-member phase"
    [ -f "$STATE_FILE" ] || fail "missing state file"
    astra-ctl storage raid members /dev/vdb1 | tee /tmp/astra-raid-members.txt
    grep -q 'ASTRA-RAID: PASS action=members' /tmp/astra-raid-members.txt || fail "member metadata is unreadable"
    if grep -q '^md9[[:space:]]*:' /proc/mdstat; then
      grep -A1 '^md9[[:space:]]*:' /proc/mdstat | grep -q '\[U_\]' || fail "missing-member boot array is not degraded [U_]"
      astra-ctl storage raid diagnose | tee /tmp/astra-raid-diag.txt
      grep -q 'health=degraded' /tmp/astra-raid-diag.txt || fail "degraded array not reported by diagnose"
      grep -q 'failed_member_slots=md9' /tmp/astra-raid-diag.txt || fail "failed member slot not identified"
      astra-ctl storage raid stop /dev/md9 --yes | tee /tmp/astra-raid-stop.txt
      grep -q 'ASTRA-RAID: PASS action=stop' /tmp/astra-raid-stop.txt || fail "could not stop degraded array"
      behavior="degraded-reported"
    else
      grep -q 'array /dev/md9 incomplete' /run/astra-raid-assemble.log \
        || { cat /run/astra-raid-assemble.log >&2 2>/dev/null || true; fail "missing member was not reported by the boot assembler"; }
      behavior="inactive-manual-recovery"
    fi
    astra-ctl storage recover | tee /tmp/astra-raid-recover.txt
    grep -q 'ASTRA-RECOVERY: PASS' /tmp/astra-raid-recover.txt || fail "recovery diagnostics failed with a missing RAID member"
    grep -q 'RAID-DIAGNOSE: PASS' /tmp/astra-raid-recover.txt || fail "recovery diagnostics lack RAID report in missing-member phase"
    grep -q 'Recovery report:' /tmp/astra-raid-recover.txt || fail "recovery diagnostics lack structured report in missing-member phase"
    if [ "$behavior" = "inactive-manual-recovery" ]; then
      grep -q 'configured array /dev/md9 is listed in the Astra managed RAID block but is not active' /tmp/astra-raid-recover.txt \
        || fail "recovery diagnostics did not report the configured inactive array"
    fi
    rm -f /tmp/astra-raid-members.txt /tmp/astra-raid-diag.txt /tmp/astra-raid-stop.txt /tmp/astra-raid-recover.txt
    say "PASS phase=missing behavior=$behavior member_metadata=preserved"
    ;;
  *)
    fail "unknown phase '$PHASE'"
    ;;
esac
