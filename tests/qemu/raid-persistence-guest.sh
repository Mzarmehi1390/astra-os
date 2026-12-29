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
  for i in $(seq 1 900); do
    if grep -q '^md9[[:space:]]*:' /proc/mdstat 2>/dev/null \
        && ! grep -qE 'resync=|recovery=|reshape=' /proc/mdstat \
        && grep -A1 '^md9[[:space:]]*:' /proc/mdstat | grep -q '\[UU\]' \
        && mdadm --detail /dev/md9 2>/dev/null | grep -qE '^[[:space:]]*State[[:space:]]*:[[:space:]]*clean[[:space:]]*$'; then
      sleep 0.5
      if grep -q '^md9[[:space:]]*:' /proc/mdstat 2>/dev/null \
          && ! grep -qE 'resync=|recovery=|reshape=' /proc/mdstat \
          && grep -A1 '^md9[[:space:]]*:' /proc/mdstat | grep -q '\[UU\]' \
          && mdadm --detail /dev/md9 2>/dev/null | grep -qE '^[[:space:]]*State[[:space:]]*:[[:space:]]*clean[[:space:]]*$'; then
        return 0
      fi
    fi
    sleep 0.5
  done
  return 1
}

wait_degraded() {
  local i
  for i in $(seq 1 120); do
    if grep -q '^md9[[:space:]]*:' /proc/mdstat 2>/dev/null \
        && grep -A1 '^md9[[:space:]]*:' /proc/mdstat | grep -qE '\[U_\]|\[_U\]'; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

verify_mounted_marker() {
  install -d -m 0755 /mnt/astra-raid
  mount /dev/md9 /mnt/astra-raid || fail "cannot mount md9"
  local expected_marker
  expected_marker="$(sed -n 's/^marker=//p' "$STATE_FILE" | head -n 1)"
  if [ "$(cat /mnt/astra-raid/marker 2>/dev/null || true)" != "$expected_marker" ]; then
    umount /mnt/astra-raid || true
    fail "data marker mismatch on md9"
  fi
  umount /mnt/astra-raid
  rmdir /mnt/astra-raid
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
    astra-ctl storage raid save-config --yes | tee /tmp/astra-raid-config2.txt
    grep -q 'ASTRA-RAID-CONFIG: PASS action=save' /tmp/astra-raid-config2.txt || fail "second save-config failed"
    config_backup="$(sed -n 's/^ASTRA-RAID-CONFIG: PASS action=save .* backup=\(.*\)$/\1/p' /tmp/astra-raid-config2.txt | head -n 1)"
    [ -f "$config_backup" ] || fail "save-config did not retain a backup file"
    cp -a /etc/mdadm/mdadm.conf /tmp/astra-mdadm-good.conf
    sed -i 's/^ARRAY \/dev\/md9 .*/ARRAY \/dev\/md9 metadata=1.2 UUID=not-a-uuid/' /etc/mdadm/mdadm.conf
    set +e
    astra-ctl storage raid validate-config >/tmp/astra-raid-corrupt.txt 2>&1
    corrupt_rc=$?
    set -e
    [ "$corrupt_rc" -eq 1 ] || fail "corrupted mdadm.conf was not rejected"
    grep -q 'ASTRA-RAID-CONFIG: FAIL' /tmp/astra-raid-corrupt.txt || fail "corrupted config failure marker missing"
    cp -a "$config_backup" /etc/mdadm/mdadm.conf
    astra-ctl storage raid validate-config --file /etc/mdadm/mdadm.conf \
      | grep -q 'ASTRA-RAID-CONFIG: PASS action=validate' || fail "backup restore did not produce a valid mdadm.conf"
    astra-ctl storage raid stop /dev/md9 --yes | tee /tmp/astra-raid-stop-setup.txt
    grep -q 'ASTRA-RAID: PASS action=stop' /tmp/astra-raid-stop-setup.txt || fail "could not stop md9 for assemble guard tests"
    set +e
    astra-ctl storage raid assemble /dev/md9 --uuid "$uuid" --members /dev/vdb1 --yes >/tmp/astra-raid-incomplete.txt 2>&1
    incomplete_rc=$?
    set -e
    [ "$incomplete_rc" -eq 1 ] || fail "assemble accepted an incomplete member list without --degraded"
    grep -q 'use --degraded only when a member is unavailable' /tmp/astra-raid-incomplete.txt \
      || fail "incomplete member list failure lacked guidance"
    astra-ctl storage raid assemble /dev/md9 --uuid "$uuid" --members /dev/vdb1,/dev/vdc1 --yes | tee /tmp/astra-raid-reassemble.txt
    grep -q "ASTRA-RAID: PASS action=assemble array=/dev/md9 uuid=$uuid members=2 degraded=0" /tmp/astra-raid-reassemble.txt \
      || fail "reassembly after config recovery failed"
    wait_array || { cat /proc/mdstat >&2; mdadm --detail /dev/md9 >&2 || true; fail "md9 did not return to clean [UU] after reassembly"; }
    install -d -m 0755 /var/lib
    printf 'uuid=%s\nmarker=%s\n' "$uuid" "$marker_content" > "$STATE_FILE"
    rm -f /tmp/astra-raid-create.txt /tmp/astra-raid-config.txt /tmp/astra-raid-config2.txt /tmp/astra-raid-validate.txt \
      /tmp/astra-raid-bad.conf /tmp/astra-raid-bad.txt /tmp/astra-raid-corrupt.txt /tmp/astra-mdadm-good.conf \
      /tmp/astra-raid-stop-setup.txt /tmp/astra-raid-incomplete.txt /tmp/astra-raid-reassemble.txt
    say "PASS phase=setup uuid=$uuid config=present invalid_config_rejected=1 config_corruption_recovered=1 incomplete_members_rejected=1"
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
    verify_mounted_marker
    if [ "$PHASE" = "verify" ]; then
      mdadm --manage /dev/md9 --fail /dev/vdc1 >/tmp/astra-raid-fail.txt 2>&1 || fail "could not mark /dev/vdc1 failed for rebuild validation"
      mdadm --manage /dev/md9 --remove /dev/vdc1 >>/tmp/astra-raid-fail.txt 2>&1 || fail "could not remove failed /dev/vdc1"
      wait_degraded || fail "md9 did not enter degraded [U_] state after member removal"
      astra-ctl storage raid diagnose | tee /tmp/astra-raid-diag-rebuild.txt
      grep -q 'health=degraded' /tmp/astra-raid-diag-rebuild.txt || fail "degraded member removal was not reported"
      grep -q 'failed_member_slots=md9' /tmp/astra-raid-diag-rebuild.txt || fail "failed member slot not reported after removal"
      verify_mounted_marker
      mdadm --manage /dev/md9 --add /dev/vdc1 >/tmp/astra-raid-add.txt 2>&1 || fail "could not re-add /dev/vdc1 for rebuild"
      saw_progress=0
      clean=0
      for i in $(seq 1 480); do
        if grep -qE 'recovery =|resync =' /proc/mdstat; then saw_progress=1; fi
        if grep -q '^md9[[:space:]]*:' /proc/mdstat \
            && ! grep -qE 'resync=|recovery=|reshape=' /proc/mdstat \
            && grep -A1 '^md9[[:space:]]*:' /proc/mdstat | grep -q '\[UU\]' \
            && mdadm --detail /dev/md9 2>/dev/null | grep -qE '^[[:space:]]*State[[:space:]]*:[[:space:]]*clean[[:space:]]*$'; then
          clean=1
          break
        fi
        sleep 0.25
      done
      [ "$clean" -eq 1 ] || { cat /proc/mdstat >&2; fail "md9 did not finish rebuilding to clean [UU]"; }
      verify_mounted_marker
      say "REBUILD degraded=reported recovered=1 progress=${saw_progress} degraded_data=verified data=verified"
      astra-ctl storage raid stop /dev/md9 --yes | tee /tmp/astra-raid-stop.txt
      grep -q 'ASTRA-RAID: PASS action=stop array=/dev/md9' /tmp/astra-raid-stop.txt || fail "raid stop failed"
      ! grep -q '^md9[[:space:]]*:' /proc/mdstat || fail "md9 still active after stop"
      rm -f /tmp/astra-raid-fail.txt /tmp/astra-raid-diag-rebuild.txt /tmp/astra-raid-add.txt
    fi
    rm -f /tmp/astra-raid-status.txt /tmp/astra-raid-detail.txt /tmp/astra-raid-stop.txt /tmp/astra-raid-recover.txt
    log_note=""
    if [ -r /run/astra-raid-assemble.log ]; then log_note=" assemble_log=$(tr '\n' '|' < /run/astra-raid-assemble.log | cut -c1-200)"; fi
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
      verify_mounted_marker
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
