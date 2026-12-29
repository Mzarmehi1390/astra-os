#!/usr/bin/env python3
"""Drive an installed Astra OS boot over a QEMU serial console.

Logs in with the credentials created by the unattended installer, runs
selftest, first-boot validation (unattended and interactive), end-to-end
management tool checks, astra-bench, and the Control Center's embedded PTY
terminal and full-screen Bash hand-off. Portable USB stages can stage and
verify persistent packages/users/files with PORTABLE_SETUP/PORTABLE_VERIFY.

Usage: installed-login.py <transcript-file> -- <qemu command...>
"""
import base64
import os
import re
import sys
import time

import pexpect

user = os.environ.get("LOGIN_USER", "astra")
password = os.environ.get("LOGIN_PASSWORD", "astra-test")
hostname = os.environ.get("LOGIN_HOSTNAME", "astra-test")
boot_timeout = float(os.environ.get("BOOT_TIMEOUT", "900"))
step_timeout = float(os.environ.get("STEP_TIMEOUT", "90"))
portable_setup = os.environ.get("PORTABLE_SETUP") == "1"
portable_verify = os.environ.get("PORTABLE_VERIFY") == "1"
expect_network = os.environ.get("EXPECT_NETWORK") == "1"
expect_other_os_grub = os.environ.get("EXPECT_OTHER_OS_GRUB") == "1"
expect_secure_boot = os.environ.get("EXPECT_SECURE_BOOT") == "1"
boot_check_only = os.environ.get("BOOT_CHECK_ONLY") == "1"
kernel_reinstall = os.environ.get("KERNEL_REINSTALL") == "1"
storage_only = os.environ.get("STORAGE_ONLY") == "1"
storage_test_timeout = float(os.environ.get("STORAGE_TEST_TIMEOUT", "1800"))
tui_storage_safety = os.environ.get("TUI_STORAGE_SAFETY") == "1"
tui_spare = os.environ.get("TUI_SPARE", "/dev/vdc")
boot_repair_backup_check = os.environ.get("BOOT_REPAIR_BACKUP_CHECK") == "1"
boot_repair_expect_grub_cfg_backup = os.environ.get("BOOT_REPAIR_EXPECT_GRUB_CFG_BACKUP") == "1"
boot_repair_expect_crypttab_backup = os.environ.get("BOOT_REPAIR_EXPECT_CRYPTTAB_BACKUP") == "1"
raid_persist_phase = os.environ.get("RAID_PERSIST_PHASE", "")
lvm_tests = os.environ.get("LVM_TESTS") == "1"
grub_recovery_setup = os.environ.get("GRUB_RECOVERY_SETUP") == "1"
grub_recovery_verify = os.environ.get("GRUB_RECOVERY_VERIFY") == "1"
luks_key_file = os.environ.get("LUKS_KEY_FILE", "")
encrypted_root_checks = os.environ.get("ENCRYPTED_ROOT_CHECKS") == "1"
encrypted_root_expect = os.environ.get("ENCRYPTED_ROOT_EXPECT", "/dev/mapper/cryptroot")
encrypted_root_lvm = os.environ.get("ENCRYPTED_ROOT_LVM") == "1"
encrypted_root_luks = os.environ.get("ENCRYPTED_ROOT_LUKS", "1") == "1"
portable_token = os.environ.get("PORTABLE_TOKEN", "portable-token-42")
log_path = sys.argv[1]
assert sys.argv[2] == "--"
qemu_cmd = sys.argv[3:]
if not qemu_cmd:
    sys.exit("no QEMU command supplied")

PROMPT = r"[$#] "


def fail(message):
    print(f"installed-login: FAIL: {message}", flush=True)
    sys.exit(1)


def expect_prompt(child, timeout=step_timeout):
    child.expect(PROMPT, timeout=timeout)


def send_line(child, text):
    # Send CR (the actual Enter key) so both cooked shells and the TUI's raw
    # input mode receive Enter consistently.
    child.send(text + "\r")


def sh(child, command, timeout=step_timeout, expect_output=None):
    """Run a shell command, require rc=0 and return to a shell prompt."""
    send_line(child, command + "; echo ASTRA-RC=$?")
    if expect_output:
        child.expect(expect_output, timeout=timeout)
    child.expect(r"ASTRA-RC=(\d+)", timeout=timeout)
    rc = int(child.match.group(1))
    if rc != 0:
        tail = child.before[-1200:] if child.before else ""
        fail(f"command failed (rc={rc}): {command}\n{tail}")
    expect_prompt(child, timeout=timeout)


def sh_rc(child, command, timeout=step_timeout):
    """Run a shell command and return its exit code."""
    send_line(child, command + "; echo ASTRA-RC=$?")
    child.expect(r"ASTRA-RC=(\d+)", timeout=timeout)
    rc = int(child.match.group(1))
    expect_prompt(child, timeout=timeout)
    return rc


def cache_sudo(child):
    send_line(child, f"echo {password} | sudo -S -v")
    expect_prompt(child, timeout=step_timeout)


def check_secure_boot(child):
    efivar = "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
    sh(child, f"test -r {efivar}")
    sh(child, f"test \"$(od -An -t u1 -j 4 -N 1 {efivar} | tr -d '[:space:]')\" = 1")
    print("installed-login: Secure Boot enforcement verified (efivar SecureBoot=1)", flush=True)


def portable_stage_setup(child):
    sh(child, "mkdir -p /tmp/astra-portable-pkg/DEBIAN /tmp/astra-portable-pkg/opt/astra-portable")
    sh(child, f"printf 'PORTABLE-TOKEN={portable_token}\\n' > /home/astra/portable-token")
    sh(
        child,
        "printf 'Package: astra-portable-test\\nVersion: 1.0\\nArchitecture: all\\n"
        "Maintainer: Test <test@example.invalid>\\nDescription: Portable persistence probe\\n' "
        "> /tmp/astra-portable-pkg/DEBIAN/control",
    )
    sh(child, "printf 'portable-data\\n' > /tmp/astra-portable-pkg/opt/astra-portable/marker")
    sh(child, "dpkg-deb --build /tmp/astra-portable-pkg /tmp/astra-portable-test.deb")
    sh(child, "sudo -n dpkg -i /tmp/astra-portable-test.deb", timeout=max(step_timeout, 120))
    sh(child, "id portableuser >/dev/null 2>&1 || sudo -n useradd -m -s /bin/bash portableuser")
    sh(child, "getent group portablegroup >/dev/null 2>&1 || sudo -n groupadd portablegroup")
    sh(child, "sudo -n usermod -aG portablegroup portableuser")
    sh(
        child,
        "sudo -n sh -c 'printf \"portable=yes\\n\" > /etc/astra/portable-test.conf'",
    )
    sh(child, "dpkg-query -W -f='${Status}' astra-portable-test | grep -q 'install ok installed'")
    sh(child, "grep -q 'portable-data' /opt/astra-portable/marker")
    sh(child, "id -nG portableuser | grep -qw portablegroup")
    print("portable-login: staged local package, user, group and config", flush=True)


def portable_stage_verify(child):
    sh(child, "dpkg-query -W -f='${Status}' astra-portable-test | grep -q 'install ok installed'")
    sh(child, "grep -q 'portable-data' /opt/astra-portable/marker")
    sh(child, f"grep -q 'PORTABLE-TOKEN={portable_token}' /home/astra/portable-token")
    sh(child, "grep -q 'portable=yes' /etc/astra/portable-test.conf")
    sh(child, "id portableuser >/dev/null")
    sh(child, "id -nG portableuser | grep -qw portablegroup")
    sh(child, "test -d /home/portableuser")
    print("portable-login: persistent package, user, group, files and config verified after reboot", flush=True)


def run_installed_network_checks(child):
    sh(
        child,
        "for i in $(seq 1 90); do ip -4 -o addr show scope global | grep -q '10\\.0\\.2\\.15/' && break; sleep 1; done; "
        "ip -4 -o addr show scope global | grep -q '10\\.0\\.2\\.15/'",
        timeout=max(step_timeout, 120),
    )
    sh(child, "ip route show default | grep -q 'default via 10\\.0\\.2\\.2'")
    sh(child, "grep -qE '^[[:space:]]*nameserver[[:space:]]+10\\.0\\.2\\.3' /etc/resolv.conf")
    sh(child, "nmcli -t -f DEVICE,STATE device status | grep -E ':connected$' | grep -v '^lo:'")
    if sh_rc(child, "systemctl is-active --quiet systemd-networkd.service") == 0:
        fail("systemd-networkd is active alongside NetworkManager on the installed system")
    if sh_rc(child, "pgrep -f '/systemd-networkd' >/dev/null 2>&1") == 0:
        fail("a systemd-networkd process is running on the installed system")
    print("installed-login: installed NetworkManager DHCP/DNS/route and networkd-disabled checks passed", flush=True)


def write_remote_file(child, path, content):
    encoded = base64.b64encode(content.encode("utf-8")).decode("ascii")
    sh(child, f": > {path}")
    chunk_size = 1000
    for offset in range(0, len(encoded), chunk_size):
        part = encoded[offset : offset + chunk_size]
        sh(child, f"printf '%s' '{part}' | base64 -d >> {path}")


def run_tool_tests(child):
    cache_sudo(child)
    sh(child, "astra-ctl health", timeout=max(step_timeout, 180), expect_output=r"Summary: 0 failure")
    sh(child, "sudo -n test -x /etc/grub.d/41_astra_recovery")
    sh(child, "sudo -n grep -q 'Astra OS (recovery shell - single user, no password)' /boot/grub/grub.cfg")

    # Core network/storage/boot diagnostics and their failure paths.
    sh(child, "astra-ctl network status > /tmp/astra-network-status.txt")
    sh(child, "grep -q 'ASTRA-NETWORK-STATUS: PASS' /tmp/astra-network-status.txt")
    if sh_rc(child, "astra-ctl network bogus >/dev/null 2>&1") != 2:
        fail("astra-ctl network invalid subcommand did not return exit code 2")
    if sh_rc(child, "astra-ctl network repair > /tmp/network-denied.txt 2>&1") != 1:
        fail("astra-ctl network repair as non-root did not fail with permission error")
    sh(child, "grep -q 'must run as root' /tmp/network-denied.txt")

    sh(child, "astra-ctl storage > /tmp/astra-storage.txt")
    sh(child, "grep -q 'Filesystem table and mount checks' /tmp/astra-storage.txt")
    sh(child, "grep -q 'Summary: 0 failure' /tmp/astra-storage.txt")
    if sh_rc(child, "astra-ctl storage bogus >/dev/null 2>&1") != 2:
        fail("astra-ctl storage invalid subcommand did not return exit code 2")
    sh(child, "sudo -n cat /etc/fstab > /tmp/astra-fstab.bak")
    sh(
        child,
        "printf 'broken fstab line\\n"
        "UUID=00000000-0000-0000-0000-000000000000 /mnt/astra-missing ext4 defaults 0 2\\n' "
        "| sudo -n tee -a /etc/fstab >/dev/null",
    )
    if sh_rc(child, "astra-ctl storage > /tmp/astra-storage-bad.txt 2>&1") != 1:
        fail("astra-ctl storage did not fail on invalid/unavailable fstab entries")
    sh(child, "grep -q 'FAIL fstab line' /tmp/astra-storage-bad.txt")
    sh(child, "grep -q 'FAIL fstab entry for /mnt/astra-missing' /tmp/astra-storage-bad.txt")
    sh(child, "sudo -n cp /tmp/astra-fstab.bak /etc/fstab")
    sh(child, "astra-ctl storage > /tmp/astra-storage-ok.txt")
    sh(child, "grep -q 'Summary: 0 failure' /tmp/astra-storage-ok.txt")

    sh(child, "astra-ctl boot-status > /tmp/astra-boot-status.txt")
    sh(child, "grep -q 'Astra OS boot status' /tmp/astra-boot-status.txt")
    sh(child, "grep -q 'systemd state is running' /tmp/astra-boot-status.txt")
    sh(child, "grep -q 'Summary: 0 failure' /tmp/astra-boot-status.txt")
    if sh_rc(child, "astra-ctl boot-status extra-arg >/dev/null 2>&1") != 2:
        fail("astra-ctl boot-status accepted an unexpected argument")
    sh(child, "sudo -n systemctl reset-failed astra-cycle5-fail.service 2>/dev/null || true")
    sh_rc(
        child,
        "sudo -n systemd-run --quiet --unit=astra-cycle5-fail /bin/false",
        timeout=max(step_timeout, 120),
    )
    sh(
        child,
        "_ok=0; for i in $(seq 1 40); do "
        "if systemctl is-failed --quiet astra-cycle5-fail.service; then _ok=1; break; fi; "
        "sleep 0.25; done; [ \"$_ok\" = 1 ]",
    )
    if sh_rc(child, "astra-ctl boot-status > /tmp/astra-boot-failed.txt 2>&1") != 1:
        fail("astra-ctl boot-status did not fail while a systemd unit was failed")
    sh(child, "grep -q 'astra-cycle5-fail.service' /tmp/astra-boot-failed.txt")
    sh(child, "grep -q 'degraded' /tmp/astra-boot-failed.txt")
    sh(child, "sudo -n systemctl reset-failed astra-cycle5-fail.service")
    sh(child, "astra-ctl boot-status > /tmp/astra-boot-recovered.txt")
    sh(child, "grep -q 'Summary: 0 failure' /tmp/astra-boot-recovered.txt")

    # Local user/group lifecycle through astra-ctl user (create, password,
    # lock/unlock, groups, guards, delete, consistency audit).
    sh(child, "sudo -n astra-ctl user check > /tmp/astra-user-check.txt")
    sh(child, "grep -q 'USER-CHECK: PASS' /tmp/astra-user-check.txt")
    sh(child, "sudo -n astra-ctl user list | grep -q 'user=astra uid='")
    if sh_rc(child, "astra-ctl user bogus >/dev/null 2>&1") != 2:
        fail("astra-ctl user invalid subcommand did not return exit code 2")
    if sh_rc(child, "printf 'secret1\\n' | astra-ctl user add cycle5nobody --fullname X --password-stdin > /tmp/user-denied.txt 2>&1") != 1:
        fail("astra-ctl user add as non-root did not fail with permission error")
    sh(child, "grep -q 'must run as root' /tmp/user-denied.txt")
    sh(child, "sudo -n astra-ctl user create-group astra-cycle5-grp")
    sh(child, "getent group astra-cycle5-grp >/dev/null")
    if sh_rc(child, "sudo -n astra-ctl user create-group astra-cycle5-grp > /tmp/group-dup.txt 2>&1") != 1:
        fail("creating a duplicate group unexpectedly succeeded")
    if sh_rc(child, "sudo -n astra-ctl user delete-group sudo > /tmp/group-prot.txt 2>&1") != 1:
        fail("deleting the sudo system group unexpectedly succeeded")
    sh(child, "grep -q 'system group' /tmp/group-prot.txt")
    sh(child, "printf 'short\\n' > /tmp/cycle5-bad.pw")
    if sh_rc(child, "sudo -n astra-ctl user add cycle5bad --fullname 'Bad User' --password-file /tmp/cycle5-bad.pw > /tmp/user-bad.txt 2>&1") == 0:
        fail("astra-ctl user add accepted a too-short password")
    if sh_rc(child, "id cycle5bad >/dev/null 2>&1") == 0:
        fail("failed user creation left an account behind")
    sh(child, "printf 'cycle5-test-pass\\n' > /tmp/cycle5-user.pw && chmod 600 /tmp/cycle5-user.pw")
    sh(
        child,
        "sudo -n astra-ctl user add cycle5user --fullname 'Cycle Five' --password-file /tmp/cycle5-user.pw",
        timeout=max(step_timeout, 120),
    )
    sh(child, "id cycle5user >/dev/null && test -d /home/cycle5user")
    sh(child, "sudo -n passwd -S cycle5user | awk '{print $2}' | grep -q '^P$'")
    sh(child, "sudo -n astra-ctl user lock cycle5user")
    sh(child, "sudo -n passwd -S cycle5user | awk '{print $2}' | grep -q '^L'")
    sh(child, "sudo -n astra-ctl user unlock cycle5user")
    sh(child, "sudo -n passwd -S cycle5user | awk '{print $2}' | grep -q '^P$'")
    sh(child, "sudo -n astra-ctl user add-group cycle5user astra-cycle5-grp")
    sh(child, "id -nG cycle5user | grep -qw astra-cycle5-grp")
    if sh_rc(child, "sudo -n astra-ctl user remove-group cycle5user cycle5user > /tmp/rmgroup-primary.txt 2>&1") != 1:
        fail("removing a user's primary group unexpectedly succeeded")
    sh(child, "grep -q 'primary group' /tmp/rmgroup-primary.txt")
    if sh_rc(child, "sudo -n astra-ctl user delete-group astra-cycle5-grp > /tmp/delgroup-members.txt 2>&1") != 1:
        fail("deleting a group with members unexpectedly succeeded")
    sh(child, "grep -q 'still has members' /tmp/delgroup-members.txt")
    sh(child, "sudo -n astra-ctl user remove-group cycle5user astra-cycle5-grp")
    if sh_rc(child, "id -nG cycle5user | grep -qw astra-cycle5-grp") == 0:
        fail("user still belongs to removed group")
    if sh_rc(child, "sudo -n astra-ctl user delete root > /tmp/user-delroot.txt 2>&1") != 1:
        fail("deleting root unexpectedly succeeded")
    sh(child, "grep -q 'refusing to delete root' /tmp/user-delroot.txt")
    sh(child, "sudo -n astra-ctl user delete cycle5user")
    if sh_rc(child, "id cycle5user >/dev/null 2>&1") == 0:
        fail("deleted user still exists")
    sh(child, "test ! -e /home/cycle5user")
    sh(child, "sudo -n astra-ctl user delete-group astra-cycle5-grp")
    sh(child, "sudo -n astra-ctl user check > /tmp/astra-user-check-after.txt")
    sh(child, "grep -q 'USER-CHECK: PASS' /tmp/astra-user-check-after.txt")
    if sh_rc(child, "grep -q 'cycle5user' /tmp/astra-user-check-after.txt") == 0:
        fail("user consistency audit references deleted user")

    sh(child, "astra-ctl report /tmp/astra-report.txt", timeout=max(step_timeout, 180))
    sh(child, "test \"$(stat -c '%a' /tmp/astra-report.txt)\" = 600")
    sh(child, "grep -q 'Astra OS diagnostic report' /tmp/astra-report.txt")
    sh(child, "grep -q 'End of Astra OS diagnostic report' /tmp/astra-report.txt")
    sh(child, "grep -q 'Health checks' /tmp/astra-report.txt")
    sh(child, "astra-ctl report | grep -q 'End of Astra OS diagnostic report'", timeout=max(step_timeout, 180))
    if sh_rc(child, "astra-ctl report /nonexistent/dir/report.txt >/dev/null 2>&1") == 0:
        fail("astra-ctl report accepted an unwritable path")

    # Hold the dpkg lock briefly: repair must fail clearly instead of racing
    # another package manager, then clean up normally once the lock is free.
    sh(child, "sudo -n touch /var/lib/dpkg/lock-frontend")
    sh(child, "sudo -n setsid -f flock /var/lib/dpkg/lock-frontend sleep 3 >/dev/null 2>&1 </dev/null")
    time.sleep(0.6)
    if sh_rc(child, "sudo -n astra-ctl repair > /tmp/repair-lock.txt 2>&1") != 1:
        fail("astra-ctl repair did not fail while the dpkg lock was held")
    sh(child, "grep -q 'another package manager is running' /tmp/repair-lock.txt")
    sh(
        child,
        "_free=0; for i in $(seq 1 40); do "
        "if sudo -n flock -n /var/lib/dpkg/lock-frontend true 2>/dev/null; then _free=1; break; fi; "
        "sleep 0.25; done; [ \"$_free\" = 1 ]",
        timeout=max(step_timeout, 120),
    )
    if sh_rc(child, "sudo -n astra-ctl logs 50 > /tmp/astra-logs.txt 2>&1") != 0:
        fail("astra-ctl logs failed as root")
    sh(child, "test -s /tmp/astra-logs.txt")
    if sh_rc(child, "PATH=/nonexistent /usr/bin/astra-ctl logs 10 >/dev/null 2>&1") == 0:
        fail("astra-ctl logs succeeded without journalctl in PATH")
    if sh_rc(child, "astra-ctl bogus-command >/dev/null 2>&1") != 2:
        fail("astra-ctl invalid command did not return exit code 2")
    if sh_rc(child, "astra-ctl repair > /tmp/repair-denied.txt 2>&1") != 1:
        fail("astra-ctl repair as a non-root user did not fail with permission error")
    sh(child, "grep -q 'must run as root' /tmp/repair-denied.txt")
    if sh_rc(child, "astra-persistence bogus-command >/dev/null 2>&1") != 2:
        fail("astra-persistence invalid command did not return exit code 2")
    if sh_rc(child, "astra-persistence create /nonexistent --yes > /tmp/persist-denied.txt 2>&1") != 1:
        fail("astra-persistence create as a non-root user did not fail")
    sh(child, "grep -q 'must run as root' /tmp/persist-denied.txt")
    sh(child, "astra-persistence status | grep -q 'Mode: installed'")
    if sh_rc(child, "astra-persistence verify > /tmp/persist-verify.txt 2>&1") != 1:
        fail("astra-persistence verify should fail cleanly on an installed system")
    sh(child, "grep -q 'VERIFY FAIL' /tmp/persist-verify.txt")
    sh(child, "astra-bench --help | grep -q 'astra-bench'")
    sh(child, "astra-ctl hwinfo /tmp/astra-hwinfo.txt", timeout=max(step_timeout, 120))
    sh(child, "test \"$(stat -c '%a' /tmp/astra-hwinfo.txt)\" = 600")
    sh(child, "grep -q 'Astra OS hardware validation report' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q '=== PCI ===' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q '=== Network ===' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q '=== CPU and virtualization ===' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q '=== Input and console ===' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q '=== Listening sockets ===' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q 'SecureBoot:' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q 'Input responsiveness: manual test required' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q 'MAC addresses, Wi-Fi SSIDs and connection names are redacted' /tmp/astra-hwinfo.txt")
    sh(child, "grep -q 'firmware-mediatek' /tmp/astra-hwinfo.txt")
    sh(child, "dpkg-query -W -f='${Status}' firmware-mediatek | grep -q 'install ok installed'")
    sh(child, "grep -q 'End of hardware validation report' /tmp/astra-hwinfo.txt")
    sh(child, "astra-ctl hwinfo --machine /tmp/astra-hwinfo-machine.txt", timeout=max(step_timeout, 120))
    sh(child, "test \"$(stat -c '%a' /tmp/astra-hwinfo-machine.txt)\" = 600")
    sh(child, "grep -q '^ASTRA-HWINFO: begin$' /tmp/astra-hwinfo-machine.txt")
    sh(child, "grep -q '^ASTRA-HWINFO: format=1$' /tmp/astra-hwinfo-machine.txt")
    sh(child, "grep -q '^ASTRA-HWINFO: end$' /tmp/astra-hwinfo-machine.txt")
    sh(child, "grep -q '^ASTRA-HWINFO: firmware_package\\.' /tmp/astra-hwinfo-machine.txt")
    sh(child, "grep -q 'firmware-mediatek' /tmp/astra-hwinfo-machine.txt")
    for key in (
        "firmware",
        "secureboot",
        "efi_vars",
        "bootloader",
        "cpu_model",
        "cpu_architecture",
        "cpu_flags",
        "virtualization_hardware",
        "mem_total_kib",
        "disk_count",
        "net_interface_count",
        "input_responsiveness",
        "terminal_type",
        "unicode_capable",
        "color_support",
        "listening_tcp_count",
    ):
        sh(child, f"grep -q '^ASTRA-HWINFO: {key}=' /tmp/astra-hwinfo-machine.txt")
    sh(child, "astra-ctl hwinfo --machine | grep -q '^ASTRA-HWINFO: end$'")
    for report in ("/tmp/astra-hwinfo.txt", "/tmp/astra-hwinfo-machine.txt"):
        sh(
            child,
            "test -z \"$(for f in /sys/class/net/*/address; do m=$(cat \"$f\" 2>/dev/null || true); "
            "if [ -n \"$m\" ] && [ \"$m\" != \"00:00:00:00:00:00\" ] && grep -qi \"$m\" " + report + "; "
            "then echo \"$m\"; fi; done)\"",
        )
    if sh_rc(child, "astra-ctl hwinfo --bogus >/dev/null 2>&1") != 2:
        fail("astra-ctl hwinfo invalid option did not return exit code 2")
    if sh_rc(child, "ss -lnt 2>/dev/null | awk 'NR>1 {print $4}' | grep -qE ':22$'") == 0:
        fail("SSH port 22 is listening although no SSH server is installed")
    if sh_rc(child, "astra-firstboot --bogus >/dev/null 2>&1") != 2:
        fail("astra-firstboot invalid option did not return exit code 2")

    # Simulate a package whose configuration was interrupted: the first
    # postinst fails, leaving dpkg in a half-configured state. astra-ctl repair
    # must fix it via dpkg --configure -a / apt-get -f install / apt-get check.
    sh(child, "mkdir -p /tmp/astra-repair-pkg/DEBIAN")
    write_remote_file(
        child,
        "/tmp/astra-repair-pkg/DEBIAN/control",
        "Package: astra-repair-test\n"
        "Version: 1.0\n"
        "Architecture: all\n"
        "Maintainer: Astra Test <test@example.invalid>\n"
        "Description: Repair workflow probe\n",
    )
    write_remote_file(
        child,
        "/tmp/astra-repair-pkg/DEBIAN/postinst",
        "#!/bin/sh\n"
        "set -e\n"
        "if [ ! -f /tmp/astra-repair-retry-marker ]; then\n"
        "  touch /tmp/astra-repair-retry-marker\n"
        "  echo 'simulated interrupted package configuration' >&2\n"
        "  exit 1\n"
        "fi\n"
        "exit 0\n",
    )
    sh(child, "chmod 0755 /tmp/astra-repair-pkg/DEBIAN/postinst")
    sh(child, "dpkg-deb --root-owner-group --build /tmp/astra-repair-pkg /tmp/astra-repair-test.deb")
    if sh_rc(child, "sudo -n dpkg -i /tmp/astra-repair-test.deb > /tmp/repair-install.txt 2>&1") == 0:
        fail("deliberately failing package postinst unexpectedly succeeded")
    sh(child, "dpkg-query -W -f='${Status}' astra-repair-test | grep -q 'half-configured'")
    sh(child, "sudo -n dpkg --audit | grep -q 'astra-repair-test'")
    print("installed-login: simulated interrupted package configuration (half-configured)", flush=True)

    send_line(child, "sudo -n astra-ctl repair")
    child.expect(r"ASTRA-REPAIR: PASS", timeout=max(step_timeout, 300))
    expect_prompt(child, timeout=step_timeout)
    sh(child, "dpkg-query -W -f='${Status}' astra-repair-test | grep -q 'install ok installed'")
    sh(child, "test -f /tmp/astra-repair-retry-marker")
    sh(child, "sudo -n dpkg -r astra-repair-test")
    sh(child, "sudo -n sh -c 'test -d /var/lib/dpkg'")
    sh(child, "astra-ctl health", timeout=max(step_timeout, 180), expect_output=r"Summary: 0 failure")
    sh(child, "sudo -n rm -rf /tmp/astra-repair-pkg /tmp/astra-repair-test.deb /tmp/astra-repair-install.txt /tmp/astra-repair-retry-marker")
    sh(child, "rm -f /tmp/astra-report.txt /tmp/astra-logs.txt /tmp/persist-verify.txt /tmp/repair-denied.txt /tmp/persist-denied.txt /tmp/repair-install.txt /tmp/astra-hwinfo.txt /tmp/astra-hwinfo-machine.txt")
    sh(child, "rm -f /tmp/astra-network-status.txt /tmp/network-denied.txt /tmp/astra-storage.txt /tmp/astra-storage-bad.txt /tmp/astra-storage-ok.txt /tmp/astra-fstab.bak /tmp/astra-boot-status.txt /tmp/astra-boot-failed.txt /tmp/astra-boot-recovered.txt /tmp/astra-fail-unit.txt /tmp/astra-user-check.txt /tmp/astra-user-check-after.txt /tmp/user-denied.txt /tmp/group-dup.txt /tmp/group-prot.txt /tmp/user-bad.txt /tmp/rmgroup-primary.txt /tmp/delgroup-members.txt /tmp/user-delroot.txt /tmp/cycle5-bad.pw /tmp/cycle5-user.pw /tmp/repair-lock.txt")
    if lvm_tests:
        run_lvm_tests(child)
    print("installed-login: astra-ctl health/logs/report/repair/hwinfo, boot/user/network/storage checks, interrupted-package and lock recovery, permissions, persistence and invalid-input checks passed", flush=True)


def run_interactive_firstboot(child):
    cache_sudo(child)
    # Serial consoles may report 0x0; give whiptail a deterministic 80x24.
    sh(child, "stty rows 24 cols 80")
    sh(child, "sudo -n touch /etc/astra/first-boot")
    send_line(child, "sudo -n /usr/bin/astra-firstboot")
    child.expect("first-boot", timeout=step_timeout)
    child.send("\r")
    child.expect("Enter", timeout=step_timeout)
    send_line(child, "bad_name")
    child.expect("Invalid", timeout=step_timeout)
    child.send("\r")
    child.expect("Enter", timeout=step_timeout)
    # Clear the default hostname and enter a valid new one.
    child.send("\x7f" * len(hostname))
    send_line(child, "astra-box")
    child.expect("timezone", timeout=step_timeout)
    child.send("\r")
    child.expect("locale", timeout=step_timeout)
    child.send("\r")
    child.expect("keyboard", timeout=step_timeout)
    child.send("\r")
    child.expect("Network", timeout=step_timeout)
    child.send("\r")
    child.expect("health", timeout=step_timeout)
    child.send("\r")
    child.expect("Finish", timeout=step_timeout)
    child.send("\r")
    child.expect("completed.", timeout=step_timeout)
    expect_prompt(child, timeout=step_timeout)
    sh(child, "test ! -f /etc/astra/first-boot")
    sh(child, "test \"$(hostname)\" = astra-box")
    print("installed-login: interactive first-boot wizard validation, configuration and completion passed", flush=True)


def guest_disk_row_index(child, path="/dev/vda"):
    send_line(
        child,
        f"lsblk -b -P -o PATH | awk -F'\"' -v p={path} '$2 == p {{ print \"ASTRA-ROW-OUT=\" NR - 1; found = 1; exit }}'; echo ASTRA-RC=$?",
    )
    child.expect(r"ASTRA-ROW-OUT=(\d+)[\r\n]", timeout=step_timeout)
    row = int(child.match.group(1))
    child.expect(r"ASTRA-RC=0", timeout=step_timeout)
    expect_prompt(child, timeout=step_timeout)
    return row


def guest_storage_names(child):
    send_line(
        child,
        "names=$(lsblk -b -P -o NAME | sed -n 's/^NAME=\"\\(.*\\)\"$/\\1/p' | tr '\\n' ','); "
        "printf 'ASTRA-%s=%s\\n' NAMES \"$names\"; echo ASTRA-RC=$?",
    )
    # Require the line break so a chunked serial line is never parsed partially.
    child.expect(r"ASTRA-NAMES=([^\r\n]*)[\r\n]", timeout=step_timeout)
    names = [n for n in child.match.group(1).split(",") if n]
    child.expect(r"ASTRA-RC=0", timeout=step_timeout)
    expect_prompt(child, timeout=step_timeout)
    return names


def tui_drain_output(child, quiet=0.1):
    """Read and discard TUI redraw output so the pty never blocks the UI."""
    while True:
        try:
            data = child.read_nonblocking(65536, timeout=quiet)
        except (pexpect.TIMEOUT, pexpect.EOF):
            return
        if not data:
            return


def tui_move_down_to(child, row, names):
    for idx in range(1, row + 1):
        if idx >= len(names):
            fail(f"TUI storage row {row} exceeds lsblk row count {len(names)}")
        child.send("\x1b[B")
        child.expect(re.escape("› " + names[idx]) + r"(?=\s)", timeout=max(step_timeout, 30))
        tui_drain_output(child, 0.1)


def tui_open_storage(child, path):
    row = guest_disk_row_index(child, path)
    names = guest_storage_names(child)
    send_line(child, "sudo -n astra-tui")
    child.expect("CONTROL", timeout=step_timeout)
    child.send("6")
    child.expect("Block devices", timeout=step_timeout)
    tui_drain_output(child, 0.1)
    tui_move_down_to(child, row, names)


def tui_quit(child):
    child.send("q")
    expect_prompt(child, timeout=step_timeout)


def tui_wait_job_completed(child):
    child.expect("completed", timeout=max(step_timeout, 180))
    child.send("\r")
    child.expect("Select", timeout=step_timeout)


def run_tui_storage_safety_tests(child, spare):
    cache_sudo(child)
    key_path = "/home/astra/.tui-luks.key"
    secret = "tui-luks-secret-0123456789"
    encoded = base64.b64encode(secret.encode("utf-8")).decode("ascii")
    sh(child, "stty rows 28 cols 96")
    sh(child, f"sudo -n parted -s {spare} mklabel gpt")
    sh(child, f"test -b {spare}")
    sh(child, f"( umask 077; printf '%s\\n' '{encoded}' | base64 -d > {key_path} ); chmod 600 {key_path}")

    # Partition create: cancel leaves the disposable disk unchanged.
    tui_open_storage(child, spare)
    child.send("p")
    child.expect("Create partition", timeout=step_timeout)
    send_line(child, "256 linux")
    child.expect("Preview", timeout=step_timeout)
    child.send("n")
    child.expect("Cancelled", timeout=step_timeout)
    tui_quit(child)
    sh(child, f"test \"$(lsblk -nrpo TYPE {spare} | grep -c '^part$' || true)\" = 0")

    # Partition create: confirmed creation is executed and verified on disk.
    tui_open_storage(child, spare)
    child.send("p")
    child.expect("Create partition", timeout=step_timeout)
    send_line(child, "256 linux")
    child.expect("Preview", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, f"test -b {spare}1")

    # Partition resize: invalid input is rejected, Esc cancels, confirmation resizes.
    tui_open_storage(child, f"{spare}1")
    child.send("z")
    child.expect("Resize partition", timeout=step_timeout)
    send_line(child, "abc")
    child.expect("SIZE_MIB", timeout=step_timeout)
    child.send("\x1b")
    child.expect("Input cancelled", timeout=step_timeout)
    tui_quit(child)
    tui_open_storage(child, f"{spare}1")
    child.send("z")
    child.expect("Resize partition", timeout=step_timeout)
    send_line(child, "128")
    child.expect("Preview", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, f"sz=$(lsblk -bdn -o SIZE {spare}1 | tr -d ' '); awk -v s=\"$sz\" 'BEGIN {{ exit !(s + 0 >= 126 * 1048576 && s + 0 <= 130 * 1048576) }}'")

    # Partition delete: cancel keeps the partition, confirmation removes it.
    tui_open_storage(child, f"{spare}1")
    child.send("x")
    child.expect("Delete partition", timeout=step_timeout)
    child.send("n")
    child.expect("Cancelled", timeout=step_timeout)
    tui_quit(child)
    sh(child, f"test -b {spare}1")
    tui_open_storage(child, f"{spare}1")
    child.send("x")
    child.expect("Delete partition", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, f"test ! -b {spare}1")

    # LUKS format, open and close through TUI previews and confirmations.
    sh(child, f"sudo -n wipefs -a {spare} >/dev/null 2>&1 || true")
    sh(child, f"sudo -n parted -s {spare} mklabel gpt")
    sh(child, f"sudo -n astra-ctl storage partition create {spare} --size 128 --role linux --yes")
    sh(child, f"test -b {spare}1")
    tui_open_storage(child, f"{spare}1")
    child.send("K")
    child.expect("LUKS2", timeout=step_timeout)
    send_line(child, key_path)
    child.expect("DESTRUCTIVE", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, f"sudo -n cryptsetup isLuks {spare}1")
    tui_open_storage(child, f"{spare}1")
    child.send("O")
    child.expect("Open LUKS", timeout=step_timeout)
    send_line(child, "tuitest")
    time.sleep(0.5)
    send_line(child, key_path)
    child.expect("Preview", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, "test -b /dev/mapper/tuitest")
    tui_open_storage(child, "/dev/mapper/tuitest")
    child.send("C")
    child.expect("Close LUKS", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, "test ! -e /dev/mapper/tuitest")

    # RAID create and stop confirmations on two disposable partitions.
    sh(child, f"sudo -n wipefs -a {spare}1 >/dev/null 2>&1 || true; sudo -n wipefs -a {spare} >/dev/null 2>&1 || true")
    sh(child, f"sudo -n parted -s {spare} mklabel gpt")
    sh(child, f"sudo -n astra-ctl storage partition create {spare} --size 128 --role linux --yes")
    sh(child, f"sudo -n astra-ctl storage partition create {spare} --size 128 --role linux --yes")
    sh(child, f"test -b {spare}1 && test -b {spare}2")
    tui_open_storage(child, spare)
    child.send("N")
    child.expect("Create MD", timeout=step_timeout)
    send_line(child, f"/dev/md9 raid1 2 {spare}1,{spare}2")
    child.expect("Preview", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, "for i in $(seq 1 480); do grep -q '^md9[[:space:]]*:' /proc/mdstat && grep -A1 '^md9' /proc/mdstat | grep -q '\\[UU\\]' && ! grep -qE 'resync=|recovery=' /proc/mdstat && break; sleep 0.5; done; grep -A1 '^md9' /proc/mdstat | grep -q '\\[UU\\]'")
    tui_open_storage(child, "/dev/md9")
    child.send("S")
    child.expect("Stop RAID", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, "! grep -q '^md9[[:space:]]*:' /proc/mdstat")

    # LVM PV creation and LV deactivation confirmations on the disposable disk.
    # Stop any md device udev may have re-created for stale member signatures.
    sh(child, "if [ -b /dev/md127 ]; then sudo -n mdadm --stop /dev/md127 >/dev/null 2>&1 || true; fi")
    sh(child, f"sudo -n wipefs -a {spare}1 >/dev/null 2>&1 || true; sudo -n wipefs -a {spare}2 >/dev/null 2>&1 || true")
    sh(child, f"sudo -n wipefs -a {spare} >/dev/null 2>&1 || true")
    sh(child, f"sudo -n parted -s {spare} mklabel gpt")
    sh(child, f"sudo -n astra-ctl storage partition create {spare} --size 256 --role linux --yes")
    tui_open_storage(child, f"{spare}1")
    child.send("P")
    child.expect("Create LVM", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, f"test \"$(lsblk -dn -o FSTYPE {spare}1)\" = LVM2_member")
    sh(child, f"sudo -n astra-ctl storage lvm create-vg tuitestvg {spare}1 --yes")
    sh(child, "sudo -n astra-ctl storage lvm create-lv tuitestvg --name data --size 64 --yes")
    sh(child, "test -b /dev/mapper/tuitestvg-data")
    tui_open_storage(child, spare)
    child.send("V")
    child.expect("Deactivate LVM", timeout=step_timeout)
    send_line(child, "tuitestvg/data")
    child.expect("Preview", timeout=step_timeout)
    child.send("y")
    tui_wait_job_completed(child)
    tui_quit(child)
    sh(child, "test ! -e /dev/mapper/tuitestvg-data")
    sh(child, f"rm -f {key_path}")
    sh(child, "stty rows 24 cols 80")

    log_handle = child.logfile_read
    if log_handle is not None:
        log_handle.flush()
    with open(log_path, "r", encoding="utf-8", errors="replace") as transcript_file:
        transcript = transcript_file.read()
    if secret in transcript:
        fail("TUI LUKS key material leaked into the serial transcript")
    sh(child, "echo ASTRA-TUI-STORAGE-SAFETY: PASS")
    print(
        "installed-login: TUI destructive storage confirmations, cancellations, invalid input, LUKS/RAID jobs and secret hygiene passed",
        flush=True,
    )


def run_tui_storage_tests(child):
    cache_sudo(child)
    sh(child, "lsblk -nrpo NAME /dev/vda | wc -l > /tmp/astra-part-before")
    disk_row = guest_disk_row_index(child, "/dev/vda")
    names = guest_storage_names(child)
    send_line(child, "sudo -n astra-tui")
    child.expect("CONTROL", timeout=step_timeout)
    child.send("6")
    child.expect("Block devices", timeout=step_timeout)
    tui_drain_output(child, 0.1)
    tui_move_down_to(child, disk_row, names)
    # Open the interactive partition-create prompt on /dev/vda, verify invalid
    # input is rejected without running a command, then cancel with Esc.
    child.send("p")
    child.expect("Create partition", timeout=step_timeout)
    send_line(child, "bad")
    child.expect("SIZE_MIB", timeout=step_timeout)
    child.send("\x1b")
    child.expect("Input cancelled", timeout=step_timeout)
    # Run the privileged read-only recovery diagnostic job from the UI and
    # wait for the completion modal and its report output.
    child.send("g")
    child.expect("layout=standard", timeout=max(step_timeout, 120))
    child.expect("completed", timeout=step_timeout)
    child.send("\r")
    child.expect("Select", timeout=step_timeout)
    child.send("q")
    expect_prompt(child, timeout=step_timeout)
    sh(child, "lsblk -nrpo NAME /dev/vda | wc -l > /tmp/astra-part-after")
    sh(child, "cmp -s /tmp/astra-part-before /tmp/astra-part-after")
    sh(child, "rm -f /tmp/astra-part-before /tmp/astra-part-after")
    # Error display and return to the TUI after a failing background job:
    # temporarily break fstab validation, run the fstab job, close the failed
    # message modal and restore fstab.
    sh(child, "sudo -n cp /etc/fstab /tmp/astra-fstab-tui.bak")
    sh(child, "printf 'broken tui fstab line\\n' | sudo -n tee -a /etc/fstab >/dev/null")
    send_line(child, "sudo -n astra-tui")
    child.expect("CONTROL", timeout=step_timeout)
    child.send("6")
    child.expect("Block devices", timeout=step_timeout)
    child.send("f")
    child.expect("exit status", timeout=max(step_timeout, 120))
    child.send("\r")
    child.expect("Select", timeout=step_timeout)
    child.send("q")
    expect_prompt(child, timeout=step_timeout)
    sh(child, "sudo -n cp /tmp/astra-fstab-tui.bak /etc/fstab && sudo -n rm -f /tmp/astra-fstab-tui.bak")
    sh(child, "astra-ctl storage > /tmp/astra-fstab-tui-valid.txt")
    sh(child, "grep -q 'Summary: 0 failure' /tmp/astra-fstab-tui-valid.txt")
    sh(child, "rm -f /tmp/astra-fstab-tui-valid.txt")
    print("installed-login: TUI interactive storage input validation, failed-job return, streaming job and recovery workflow passed", flush=True)


def run_tui_terminal_tests(child):
    send_line(child, "astra-tui")
    child.expect("CONTROL", timeout=step_timeout)
    child.send("9")  # Shell module
    child.expect("Embedded", timeout=step_timeout)
    child.send("\r")
    child.expect("Integrated", timeout=step_timeout)

    # Interactive command input/output in the embedded PTY shell.
    send_line(child, "printf 'TERM-READY-42\\n'")
    child.expect("TERM-READY-42", timeout=max(step_timeout, 120))

    # Job control and real PTY size. Use space-free markers because Ratatui's
    # diff renderer may skip unchanged space cells on the serial stream.
    send_line(child, "sleep 20 &")
    child.expect(r"\[1\]", timeout=step_timeout)
    send_line(child, "jobs")
    child.expect("sleep", timeout=step_timeout)
    send_line(child, "kill %1")
    send_line(child, "stty size | sed 's/ /-/g; s/^/TSIZE-/; s/$/-END/'")
    child.expect(r"TSIZE-(\d+)-(\d+)-END", timeout=step_timeout)
    term_rows = int(child.match.group(1))
    term_cols = int(child.match.group(2))
    if term_rows < 10 or term_cols < 20:
        fail(f"unexpected embedded terminal size {term_rows}x{term_cols}")
    send_line(child, "echo ASTRA-$((6*7))")
    child.expect("ASTRA-42", timeout=step_timeout)

    # Exit returns cleanly to the Control Center Shell screen.
    send_line(child, "exit")
    child.expect("Embedded", timeout=step_timeout)

    # F10 closes an active embedded session and restores the TUI.
    child.send("\r")
    child.expect("Integrated", timeout=step_timeout)
    send_line(child, "sleep 30 &")
    child.expect(r"\[1\]", timeout=step_timeout)
    child.send("\x1b[21~")  # xterm F10
    child.expect("Embedded", timeout=step_timeout)

    # Full-screen hand-off remains available on h.
    child.send("h")
    child.expect("interactive", timeout=step_timeout)
    child.expect(PROMPT, timeout=step_timeout)
    send_line(child, "echo HANDOFF-$((6*7))")
    child.expect("HANDOFF-42", timeout=step_timeout)
    send_line(child, "exit")
    child.expect("Embedded", timeout=step_timeout)
    child.send("q")
    expect_prompt(child, timeout=step_timeout)
    print(
        "installed-login: TUI embedded PTY terminal, resize, F10 cleanup, Bash hand-off and job control passed",
        flush=True,
    )


def run_raid_persistence_phase(child):
    script_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "raid-persistence-guest.sh")
    with open(script_path, "r", encoding="utf-8") as script_file:
        script_content = script_file.read()
    write_remote_file(child, "/home/astra/astra-raid-persist-tests.sh", script_content)
    sh(child, "chmod 0755 /home/astra/astra-raid-persist-tests.sh")
    sh(
        child,
        f"sudo -n bash /home/astra/astra-raid-persist-tests.sh {raid_persist_phase}",
        timeout=max(step_timeout, 1200),
    )
    print(f"installed-login: RAID persistence phase {raid_persist_phase} passed", flush=True)


def run_storage_tests(child):
    script_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "storage-guest.sh")
    with open(script_path, "r", encoding="utf-8") as script_file:
        script_content = script_file.read()
    write_remote_file(child, "/home/astra/astra-storage-tests.sh", script_content)
    sh(child, "chmod 0755 /home/astra/astra-storage-tests.sh")
    sh(
        child,
        "sudo -n bash /home/astra/astra-storage-tests.sh",
        timeout=max(step_timeout, storage_test_timeout),
    )
    sh(child, "echo ASTRA-STORAGE-ONLY-VERIFY: PASS")
    print("installed-login: storage safety, fstab, fsck, swap, LUKS and account recovery tests passed", flush=True)


def run_lvm_tests(child):
    cache_sudo(child)
    sh(
        child,
        "sudo -n sh -c \"vgs --config 'devices { use_devicesfile = 0 }' --noheadings -o vg_name 2>/dev/null | awk 'NF {print \\$1; exit}' > /tmp/astra-lvm-vg\"",
    )
    sh(child, "grep -Eq '^[A-Za-z0-9._+-]+$' /tmp/astra-lvm-vg")
    sh(child, "sudo -n astra-ctl storage lvm status", expect_output=r"LVM-STATUS: PASS")
    sh(child, "sudo -n astra-ctl storage lvm status | grep -q '/dev/vda2'")
    if sh_rc(child, "sudo -n astra-ctl storage lvm activate no-such-vg-xyz >/dev/null 2>&1") != 1:
        fail("LVM activate of a missing VG did not fail with rc=1")
    if sh_rc(child, "sudo -n astra-ctl storage lvm activate bad/name/x >/dev/null 2>&1") != 2:
        fail("LVM invalid target syntax did not fail with rc=2")
    if sh_rc(child, "astra-ctl storage lvm bogus >/dev/null 2>&1") != 2:
        fail("LVM invalid subcommand did not fail with rc=2")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); sudo -n astra-ctl storage lvm deactivate \"$vg\"", expect_output=r"ASTRA-LVM: PASS action=deactivate")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); test ! -b \"/dev/mapper/${vg}-data\"")
    sh(child, "sudo -n lvs --config 'devices { use_devicesfile = 0 }' --noheadings -o lv_attr | awk '{print substr($1,5,1)}' | grep -q '^-$'")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); sudo -n astra-ctl storage lvm activate \"$vg\"", expect_output=r"ASTRA-LVM: PASS action=activate")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); test -b \"/dev/mapper/${vg}-data\"")
    sh(child, "sudo -n lvs --config 'devices { use_devicesfile = 0 }' --noheadings -o lv_attr | awk '{print substr($1,5,1)}' | grep -q '^a$'")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); sudo -n astra-ctl storage lvm activate \"$vg\"", expect_output=r"already-active")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); sudo -n astra-ctl storage lvm deactivate \"$vg/data\"", expect_output=r"ASTRA-LVM: PASS action=deactivate")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); test ! -b \"/dev/mapper/${vg}-data\"")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); sudo -n astra-ctl storage lvm activate \"$vg/data\"", expect_output=r"ASTRA-LVM: PASS action=activate")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); test -b \"/dev/mapper/${vg}-data\"")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); sudo -n astra-ctl storage lvm deactivate \"$vg\"", expect_output=r"ASTRA-LVM: PASS action=deactivate")
    sh(child, "vg=$(sudo -n cat /tmp/astra-lvm-vg); test ! -b \"/dev/mapper/${vg}-data\"")
    sh(child, "sudo -n lvs --config 'devices { use_devicesfile = 0 }' --noheadings -o lv_attr | awk '{print substr($1,5,1)}' | grep -q '^-$'")
    print("installed-login: LVM activation/deactivation, mapper verification and missing-target failure paths passed", flush=True)


def run_grub_recovery_setup(child):
    cache_sudo(child)
    sh(child, "test \"$(cat /proc/1/comm)\" = systemd")
    sh(child, "! grep -qE '(^| )init=' /proc/cmdline")
    sh(child, "findmnt -n -o OPTIONS / | grep -qE '^(rw|.*,rw)(,|$)'")
    sh(child, "ls /boot/vmlinuz-* >/dev/null 2>&1")
    sh(child, "ls /boot/initrd.img-* >/dev/null 2>&1")
    sh(child, "sudo -n grep -q \"Astra OS (recovery shell - single user, no password)\" /boot/grub/grub.cfg")
    sh(child, "sudo -n grep -q 'init=/bin/bash' /boot/grub/grub.cfg")
    sh(child, "sudo -n grep -q 'root=UUID=' /boot/grub/grub.cfg")
    sh(child, "sudo -n test -s /boot/efi/EFI/astra/shimx64.efi")
    sh(child, "sudo -n test -s /boot/efi/EFI/astra/grubx64.efi")
    # Recovery entry prerequisites: absent initramfs or fstab must skip cleanly.
    sh(child, "rm -rf /tmp/astra-grub-fake && mkdir -p /tmp/astra-grub-fake/etc/default /tmp/astra-grub-fake/boot")
    sh(child, "printf 'UUID=11111111-2222-3333-4444-555555555555 / ext4 defaults 0 1\\n' > /tmp/astra-grub-fake/etc/fstab")
    sh(child, "printf 'GRUB_CMDLINE_LINUX_DEFAULT=\"quiet console=tty0 console=ttyS0,115200n8\"\\n' > /tmp/astra-grub-fake/etc/default/grub")
    sh(child, "printf 'kernel\\n' > /tmp/astra-grub-fake/boot/vmlinuz-6.12.1")
    sh(child, "test -z \"$(ASTRA_GRUB_ROOT=/tmp/astra-grub-fake sh /etc/grub.d/41_astra_recovery)\"")
    sh(child, "printf 'initramfs\\n' > /tmp/astra-grub-fake/boot/initrd.img-6.12.1")
    sh(child, "ASTRA_GRUB_ROOT=/tmp/astra-grub-fake sh /etc/grub.d/41_astra_recovery | grep -q 'init=/bin/bash'")
    sh(child, "rm -f /tmp/astra-grub-fake/etc/fstab")
    sh(child, "test -z \"$(ASTRA_GRUB_ROOT=/tmp/astra-grub-fake sh /etc/grub.d/41_astra_recovery)\"")
    sh(child, "sudo -n test -f /boot/grub/grubenv || sudo -n grub-editenv /boot/grub/grubenv create")
    sh(child, "sudo -n grub-reboot 'Astra OS (recovery shell - single user, no password)'")
    sh(child, "sudo -n grub-editenv /boot/grub/grubenv list | grep -Fq -- 'next_entry=Astra OS (recovery shell - single user, no password)'")
    sh(child, "echo ASTRA-GRUB-RECOVERY-REBOOT-ARMED: PASS")
    print("installed-login: GRUB recovery entry verified and armed for one-shot next boot", flush=True)


def run_grub_recovery_verify(child):
    cache_sudo(child)
    sh(child, "sudo -n test -s /root/astra-recovery-marker")
    sh(child, "sudo -n grep -q 'ASTRA-RECOVERY-MARKER: booted=recovery' /root/astra-recovery-marker")
    sh(child, "sudo -n grep -q 'init=/bin/bash' /root/astra-recovery-marker")
    sh(child, "sudo -n grep -q 'root=UUID=' /root/astra-recovery-marker")
    sh(child, "sudo -n grep -q 'root_fstype=ext4' /root/astra-recovery-marker")
    sh(child, "sudo -n grep -qE 'root_options=(rw|.*,rw)' /root/astra-recovery-marker")
    sh(child, "sudo -n grep -q 'proc1=bash' /root/astra-recovery-marker")
    sh(child, "test \"$(cat /proc/1/comm)\" = systemd")
    sh(child, "! grep -qE '(^| )init=' /proc/cmdline")
    sh(child, "findmnt -n -o OPTIONS / | grep -qE '^(rw|.*,rw)(,|$)'")
    sh(child, "test -z \"$(sudo -n grub-editenv /boot/grub/grubenv list | grep '^next_entry=' | grep -v '^next_entry=$' || true)\"")
    sh(child, "ls /boot/vmlinuz-* >/dev/null 2>&1")
    sh(child, "ls /boot/initrd.img-* >/dev/null 2>&1")
    sh(child, "echo ASTRA-GRUB-RECOVERY-VERIFY: PASS")
    print("installed-login: normal boot after recovery entry verified and persisted marker confirmed", flush=True)


def run_encrypted_root_checks(child):
    cache_sudo(child)
    sh(child, f'test "$(readlink -f "$(findmnt -n -o SOURCE /)")" = "$(readlink -f {encrypted_root_expect})"')
    sh(child, 'test "$(findmnt -n -o FSTYPE /)" = ext4')
    sh(child, 'findmnt -n -o SOURCE /boot | grep -q "^/dev/"')
    if encrypted_root_luks:
        sh(child, "sudo -n test -s /etc/crypttab")
        sh(child, "sudo -n grep -q '^cryptroot UUID=' /etc/crypttab")
        sh(child, "! sudo -n grep -qE '/key|keyfile|luks\\.key' /etc/crypttab")
        sh(child, "sudo -n cryptsetup status cryptroot | grep -q 'is active'")
    sh(child, "test ! -e /root/astra-encryption-key")
    sh(child, "test ! -e /etc/astra/encryption-key")
    sh(child, "ls /boot/vmlinuz-* >/dev/null 2>&1")
    sh(child, "ls /boot/initrd.img-* >/dev/null 2>&1")
    sh(child, "sudo -n grep -q 'vmlinuz' /boot/grub/grub.cfg")
    if encrypted_root_lvm:
        sh(child, "sudo -n lvs --config 'devices { use_devicesfile = 0 }' --noheadings -o lv_name astra/root | grep -qw root")
        sh(child, "sudo -n astra-ctl storage lvm status | grep -q 'LVM-STATUS: PASS'")
    if encrypted_root_luks:
        sh(child, "astra-ctl storage luks status | grep -q 'LUKS-STATUS: PASS'")
        sh(child, "sudo -n astra-ctl storage luks diagnose | grep -q 'LUKS-DIAGNOSE: PASS'")
    sh(child, "sudo -n astra-ctl storage fstab check", expect_output=r"ASTRA-FSTAB: PASS")
    sh(child, "sudo -n astra-ctl health", timeout=max(step_timeout, 180), expect_output=r"Summary: 0 failure")
    sh(child, "sudo -n astra-ctl boot-status", timeout=max(step_timeout, 180), expect_output=r"Summary: 0 failure")
    root_kind = "LUKS" if encrypted_root_luks else "LVM"
    print(f"installed-login: {root_kind} root mount, separate /boot, diagnostics and health checks passed", flush=True)


def main():
    print(f"installed-login: starting {qemu_cmd[0]} (login host {hostname})", flush=True)
    child = pexpect.spawn(
        qemu_cmd[0],
        qemu_cmd[1:],
        timeout=boot_timeout,
        encoding="utf-8",
        codec_errors="replace",
        echo=False,
    )
    luks_passphrase = ""
    if luks_key_file:
        with open(luks_key_file, encoding="utf-8") as key_handle:
            luks_passphrase = key_handle.readline().rstrip("\r\n")
        if not luks_passphrase:
            fail("LUKS key file is empty")
    with open(log_path, "w", encoding="utf-8") as log:
        child.logfile_read = log
        try:
            unlock_attempts = 0
            while True:
                child.expect(
                    [r"[Pp]lease unlock disk [^:]+:", r"[Pp]lease enter passphrase[^:]*:", r"[Ee]nter passphrase for [^:]+:", r"[A-Za-z0-9][A-Za-z0-9._-]* login: "],
                    timeout=boot_timeout,
                )
                if "login:" in child.match.group(0):
                    break
                if not luks_passphrase:
                    fail("encrypted root asked for a passphrase but LUKS_KEY_FILE was not supplied")
                unlock_attempts += 1
                if unlock_attempts > 4:
                    fail("encrypted root did not unlock after 4 passphrase attempts")
                send_line(child, luks_passphrase)
            send_line(child, user)
            child.expect(r"Password:", timeout=step_timeout)
            send_line(child, password)
            expect_prompt(child, timeout=step_timeout)
            cache_sudo(child)

            if encrypted_root_checks:
                if expect_secure_boot:
                    check_secure_boot(child)
                    sh(child, "sudo -n sh -c 'test -s /boot/efi/EFI/astra/shimx64.efi || test -s /boot/efi/EFI/astra/shimaa64.efi'")
                    print("installed-login: encrypted root signed Secure Boot chain present under Secure Boot enforcement", flush=True)
                run_encrypted_root_checks(child)
                if boot_repair_backup_check:
                    sh(child, "sudo -n test -s /boot/efi/EFI/debian/grub.cfg.astra-boot-repair.bak")
                    sh(child, "sudo -n test -s /boot/efi/EFI/astra/grub.cfg.astra-boot-repair.bak")
                    if boot_repair_expect_grub_cfg_backup:
                        sh(child, "sudo -n test -s /boot/grub/grub.cfg.astra-boot-repair.bak")
                    if boot_repair_expect_crypttab_backup:
                        sh(child, "sudo -n test -s /etc/crypttab.astra-boot-repair.bak")
                    print("installed-login: boot repair configuration backups verified on the repaired system", flush=True)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("guest did not power off after encrypted-root checks")
                print("installed-login: encrypted-root-only PASS", flush=True)
                return

            if raid_persist_phase:
                run_raid_persistence_phase(child)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("guest did not power off after RAID persistence phase")
                print(f"installed-login: RAID persistence phase {raid_persist_phase} complete", flush=True)
                return

            if expect_secure_boot:
                check_secure_boot(child)

            if boot_check_only:
                send_line(child, "uname -r")
                expect_prompt(child, timeout=step_timeout)
                print("installed-login: boot check PASS", flush=True)
                cache_sudo(child)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("guest did not power off after boot check")
                return

            if storage_only:
                run_storage_tests(child)
                if tui_storage_safety:
                    run_tui_storage_safety_tests(child, tui_spare)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("guest did not power off after storage tests")
                print("installed-login: storage-only PASS", flush=True)
                return

            if grub_recovery_setup:
                run_grub_recovery_setup(child)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("guest did not power off after arming GRUB recovery entry")
                print("installed-login: GRUB recovery setup PASS", flush=True)
                return

            if grub_recovery_verify:
                run_grub_recovery_verify(child)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("guest did not power off after GRUB recovery verification")
                print("installed-login: GRUB recovery verify PASS", flush=True)
                return

            if portable_setup:
                cache_sudo(child)
                portable_stage_setup(child)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("portable setup guest did not power off")
                print("portable-login: setup PASS", flush=True)
                return

            if portable_verify:
                portable_stage_verify(child)

            send_line(child, "astra-ctl version")
            child.expect(r"Astra OS \d+\.\d+\.\d+", timeout=step_timeout)
            expect_prompt(child)

            send_line(child, "astra-selftest")
            child.expect(r"ASTRA-SELFTEST: (PASS|FAIL)", timeout=max(step_timeout, 300))
            if child.match.group(1) == "FAIL":
                tail = child.before[-3000:] if child.before else ""
                log.write("\n--- selftest failure context ---\n" + tail + "\n")
                log.flush()
                print("installed-login: in-guest astra-selftest FAILED", flush=True)
                print(tail[-2500:], flush=True)
                child.close(force=True)
                fail("in-guest astra-selftest reported FAIL")
            print("installed-login: in-guest astra-selftest passed", flush=True)
            expect_prompt(child)

            if expect_network:
                run_installed_network_checks(child)

            if expect_other_os_grub:
                sh(child, "sudo -n grep -qE 'Debian GNU/Linux' /boot/grub/grub.cfg")
                print("installed-login: GRUB menu contains the existing Debian OS entry via os-prober", flush=True)

            # First-boot marker is created by the installer; validate the
            # unattended path first, then the interactive whiptail path.
            sh(child, "test -f /etc/astra/first-boot")
            sh(child, "sudo -n /usr/bin/astra-firstboot --check", expect_output=r"astra-firstboot .* ok")
            send_line(child, "sudo -n /usr/bin/astra-firstboot --unattended")
            child.expect(r"ASTRA-FIRSTBOOT: (PASS|FAIL)", timeout=max(step_timeout, 240))
            if child.match.group(1) == "FAIL":
                tail = child.before[-2000:] if child.before else ""
                log.write("\n--- firstboot failure context ---\n" + tail + "\n")
                log.flush()
                print(tail[-1500:], flush=True)
                child.close(force=True)
                fail("in-guest astra-firstboot --unattended reported FAIL")
            expect_prompt(child)
            sh(child, "test ! -f /etc/astra/first-boot")
            print("installed-login: unattended first-boot validation passed and marker cleared", flush=True)

            run_tool_tests(child)
            run_interactive_firstboot(child)

            # Real installed-system measurements through astra-bench.
            bench_metrics = {}
            send_line(child, "astra-bench")
            child.expect("ASTRA-BENCH: DONE", timeout=max(step_timeout, 180))
            for line in (child.before or "").splitlines():
                marker = "ASTRA-BENCH: metric "
                if marker in line:
                    payload = line[line.index(marker) + len(marker):].strip()
                    print("installed-bench: ASTRA-BENCH: metric " + payload, flush=True)
                    name = None
                    value = None
                    for token in payload.split():
                        if token.startswith("name="):
                            name = token.split("=", 1)[1]
                        elif token.startswith("value="):
                            value = token.split("=", 1)[1]
                    if name is not None and value is not None:
                        bench_metrics[name] = value
            required_bench = (
                "mem_total_kib",
                "mem_used_kib",
                "idle_cpu_busy_pct",
                "idle_cpu_busy_min_pct",
                "idle_cpu_busy_max_pct",
                "idle_cpu_samples",
                "active_mem_used_kib",
                "boot_time_status",
                "boot_time_ms",
                "process_count",
                "running_services",
                "package_count",
                "tui_check_ms",
                "tui_selftest_ms",
                "terminal_spawn_ready_ms",
                "terminal_roundtrip_ms",
                "uptime_ms",
                "root_used_kib",
            )
            for key in required_bench:
                if key not in bench_metrics:
                    fail(f"installed benchmark missing required metric: {key}")
            if bench_metrics.get("idle_cpu_samples") != "5":
                fail(f"installed benchmark idle_cpu_samples is not 5: {bench_metrics.get('idle_cpu_samples')}")
            if bench_metrics.get("boot_time_status") != "complete":
                fail(f"installed benchmark boot_time_status is not complete: {bench_metrics.get('boot_time_status')}")
            try:
                boot_ms = int(bench_metrics.get("boot_time_ms", ""))
            except ValueError:
                fail(f"installed benchmark boot_time_ms is not numeric: {bench_metrics.get('boot_time_ms')}")
            if boot_ms <= 0:
                fail(f"installed benchmark boot_time_ms is not positive: {boot_ms}")
            expect_prompt(child, timeout=step_timeout)

            run_tui_storage_tests(child)
            run_tui_terminal_tests(child)

            if kernel_reinstall:
                print("installed-login: reinstalling the Debian signed kernel package and updating GRUB", flush=True)
                sh(child, "sudo -n apt-get update", timeout=max(step_timeout, 300))
                sh(
                    child,
                    "sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y --reinstall linux-image-$(dpkg --print-architecture) linux-image-$(uname -r)",
                    timeout=max(step_timeout, 600),
                )
                sh(child, "test -s /boot/grub/grub.cfg")
                sh(child, "sudo -n grep -q vmlinuz /boot/grub/grub.cfg")
                print("installed-login: kernel package reinstall and GRUB update completed; reboot check follows", flush=True)

            cache_sudo(child)
            send_line(child, "sudo -n poweroff")
            try:
                child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
            except pexpect.TIMEOUT:
                child.close(force=True)
                fail("guest did not power off after sudo poweroff")
        except pexpect.TIMEOUT as exc:
            log.write(f"\n[pexpect timeout: {exc}]\n")
            child.close(force=True)
            fail(f"timeout while waiting at step: {exc}")
        except pexpect.EOF as exc:
            log.write(f"\n[unexpected EOF: {exc}]\n")
            child.close(force=True)
            fail(f"QEMU exited early: {exc}")
    print("installed-login: PASS", flush=True)


if __name__ == "__main__":
    main()
