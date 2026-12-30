#!/bin/bash
# Unit tests for the pure validation helpers in system-lib.sh used by
# astra-ctl process/service/network/package/config commands.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/packages/astra-base-files/rootfs/usr/lib/astra/system-lib.sh"
# shellcheck source=/dev/null
. "$LIB"

fail=0
check_ok() { if ! "$@"; then echo "FAIL: expected success: $*" >&2; fail=1; fi; }
check_bad() { if "$@"; then echo "FAIL: expected failure: $*" >&2; fail=1; fi; }

check_ok system_valid_pid 1
check_ok system_valid_pid 4194304
check_bad system_valid_pid 0
check_bad system_valid_pid 12a
check_bad system_valid_pid 99999999
check_bad system_valid_pid -5

[ "$(system_valid_signal term)" = "TERM" ] || { echo "FAIL: lowercase signal normalisation" >&2; fail=1; }
[ "$(system_valid_signal SIGUSR1)" = "USR1" ] || { echo "FAIL: SIG prefix normalisation" >&2; fail=1; }
check_bad system_valid_signal BOGUS
[ "$(system_normalize_duration_usec 500ms)" = "500000" ] || { echo "FAIL: 500ms duration normalisation" >&2; fail=1; }
[ "$(system_normalize_duration_usec 1.5s)" = "1500000" ] || { echo "FAIL: fractional seconds duration normalisation" >&2; fail=1; }
[ "$(system_normalize_duration_usec 750000)" = "750000" ] || { echo "FAIL: raw usec duration passthrough" >&2; fail=1; }
check_bad system_normalize_duration_usec infinity
check_ok system_valid_backup_passphrase 'correct horse battery staple'
check_bad system_valid_backup_passphrase 'short'
check_bad system_valid_backup_passphrase $'bad\tpassphrase'
check_bad system_valid_backup_passphrase "$(printf 'a%.0s' $(seq 1 129))"
check_ok system_valid_nice -20
check_ok system_valid_nice 19
check_bad system_valid_nice 20
check_bad system_valid_nice -21
check_bad system_valid_nice 5x

check_ok system_valid_unit_name astra-test.service
check_ok system_valid_unit_name astra@1.service
check_bad system_valid_unit_name --bad.service
check_bad system_valid_unit_name 'bad/unit.service'
check_bad system_valid_unit_name 'bad..unit.service'
check_bad system_valid_unit_name ''

check_ok system_valid_pkg bash
check_ok system_valid_pkg g++
check_bad system_valid_pkg ';rm'
check_bad system_valid_pkg -oops

check_ok system_valid_ipv4 10.0.2.15
check_bad system_valid_ipv4 10.0.2.256
check_bad system_valid_ipv4 010.0.0.1
check_ok system_valid_ipv4_cidr 192.168.1.50/24
check_bad system_valid_ipv4_cidr 192.168.1.50
check_bad system_valid_ipv4_cidr 192.168.1.50/33
check_bad system_valid_ipv4_cidr 192.168.1.50/24/1
check_ok system_valid_ipv6 2001:db8::10
check_ok system_valid_ipv6 ::1
check_bad system_valid_ipv6 not-an-ip
check_bad system_valid_ipv6 '2001:db8::10%eth0'
check_ok system_valid_ipv6_cidr 2001:db8::10/64
check_bad system_valid_ipv6_cidr 2001:db8::10/129
check_bad system_valid_ipv6_cidr 2001:db8::10

if [ "$(system_normalize_dns_list '1.1.1.1, 8.8.8.8 2001:4860:4860::8888')" != "1.1.1.1 8.8.8.8 2001:4860:4860::8888" ]; then
  echo "FAIL: DNS list normalisation" >&2; fail=1
fi
check_bad system_normalize_dns_list '1.1.1.1 bogus'
check_bad system_normalize_dns_list ''

check_ok system_valid_host 10.0.2.2
check_ok system_valid_host example.com
check_ok system_valid_host 2001:db8::1
check_bad system_valid_host 'bad host;rm'
check_bad system_valid_host -bad
check_ok system_valid_connection_name 'Wired connection 1'
check_bad system_valid_connection_name '-option'
check_bad system_valid_connection_name $'bad\nname'
check_ok system_valid_ssid 'Cafe:Guest'
check_bad system_valid_ssid $'bad\tssid'

check_bad system_backup_destination_valid relative/dir
check_bad system_backup_destination_valid /proc
check_bad system_backup_destination_valid /definitely/missing/astra-backup
check_bad system_backup_destination_valid /

check_ok system_process_mutations_guard 4242 test
if system_process_mutations_guard 1 test >/dev/null 2>&1; then
  echo "FAIL: PID 1 mutation guard did not trigger" >&2; fail=1
fi
if system_process_mutations_guard "$$" test >/dev/null 2>&1; then
  echo "FAIL: self mutation guard did not trigger" >&2; fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "test-system: PASS"
else
  exit 1
fi
