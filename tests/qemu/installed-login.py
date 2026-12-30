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
backup_media_tests = os.environ.get("BACKUP_MEDIA_TESTS") == "1"
system_management_tests = os.environ.get("SYSTEM_MANAGEMENT_TESTS") == "1"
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
    sh(child, "sudo -n sh -c 'test -s /boot/efi/EFI/astra/shimx64.efi || test -s /boot/efi/EFI/astra/shimaa64.efi'")
    sh(child, "sudo -n sh -c 'test -s /boot/efi/EFI/astra/grubx64.efi || test -s /boot/efi/EFI/astra/grubaa64.efi'")
    # Missing recovery configuration: without the generator update-grub must
    # still produce a valid normal boot menu with no recovery entry; restoring
    # the generator must bring back exactly one recovery entry.
    sh(child, "sudo -n mv /etc/grub.d/41_astra_recovery /tmp/astra-41_astra_recovery.bak")
    sh(child, "sudo -n update-grub")
    sh(child, "sudo -n test -s /boot/grub/grub.cfg")
    sh(child, "if sudo -n grep -q 'Astra OS (recovery shell' /boot/grub/grub.cfg; then false; fi")
    sh(child, "sudo -n mv /tmp/astra-41_astra_recovery.bak /etc/grub.d/41_astra_recovery")
    sh(child, "sudo -n chmod 0755 /etc/grub.d/41_astra_recovery")
    sh(child, "sudo -n update-grub")
    sh(child, "test \"$(sudo -n grep -c 'menuentry .Astra OS (recovery shell - single user, no password)' /boot/grub/grub.cfg)\" = 1")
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


def guest_write_file(child, path, content, root=False):
    encoded = base64.b64encode(content.encode("utf-8")).decode("ascii")
    tmp = f"/tmp/.astra-write-{abs(hash(path))}"
    sh(child, f": > {tmp}")
    for offset in range(0, len(encoded), 800):
        part = encoded[offset : offset + 800]
        sh(child, f"printf '%s' '{part}' | base64 -d >> {tmp}")
    if root:
        sh(child, f"sudo -n install -D -m 0644 {tmp} {path}")
        sh(child, f"rm -f {tmp}")
    else:
        sh(child, f"mv {tmp} {path}")


def guest_build_test_deb(child, name):
    root = f"/tmp/{name}"
    sh(child, f"rm -rf {root} && mkdir -p {root}/DEBIAN {root}/opt/{name}")
    guest_write_file(
        child,
        f"{root}/DEBIAN/control",
        f"Package: {name}\nVersion: 1.0\nArchitecture: all\n"
        "Maintainer: Astra Test <test@example.invalid>\n"
        "Description: Cycle 10 disposable test package\n",
    )
    guest_write_file(child, f"{root}/opt/{name}/marker", "cycle10\n")
    sh(child, f"dpkg-deb --root-owner-group --build {root} /tmp/{name}.deb")


def expect_cli_failure(child, command, logfile, marker=None):
    rc = sh_rc(child, f"{command} > {logfile} 2>&1")
    if rc == 0:
        fail(f"command unexpectedly succeeded: {command}")
    if marker:
        sh(child, f"grep -q '{marker}' {logfile}")


def capture_marker_path(child, line_file, path_file, key):
    sh(child, f"tr ' ' '\\n' < {line_file} | sed -n 's/^{key}=//p' | head -n 1 > {path_file}")
    sh(child, f"test -s {path_file}")


def run_system_management_tests(child):
    cache_sudo(child)
    sh(child, "stty rows 24 cols 80")

    # ---- Process management ----
    guest_write_file(
        child,
        "/tmp/astra-cycle10-proc",
        "#!/bin/sh\ntrap 'exit 0' TERM\nwhile :; do sleep 1; done\n",
    )
    sh(child, "chmod 0755 /tmp/astra-cycle10-proc")
    sh(child, "( /tmp/astra-cycle10-proc >/dev/null 2>&1 & echo $! > /tmp/astra-cycle10.pid )")
    sh(child, "for i in $(seq 1 30); do [ -d /proc/$(cat /tmp/astra-cycle10.pid) ] && break; sleep 0.2; done; test -d /proc/$(cat /tmp/astra-cycle10.pid)")
    sh(child, "astra-ctl process list --filter astra-cycle10", expect_output=r"ASTRA-PROCESS: PASS action=list")
    sh(child, "astra-ctl process search astra-cycle10-proc", expect_output=r"ASTRA-PROCESS: PASS action=list")
    sh(child, "astra-ctl process tree > /tmp/astra10-proc-tree.out")
    sh(child, "grep -q 'ASTRA-PROCESS: PASS action=tree' /tmp/astra10-proc-tree.out")
    sh(child, "astra-ctl process show $(cat /tmp/astra-cycle10.pid) > /tmp/astra10-proc-show.out")
    sh(child, "grep -q '^PID:' /tmp/astra10-proc-show.out && grep -q '^Cgroup:' /tmp/astra10-proc-show.out")
    sh(child, "grep -q 'ASTRA-PROCESS: PASS action=show' /tmp/astra10-proc-show.out")
    sh(child, "astra-ctl process limits $(cat /tmp/astra-cycle10.pid)", expect_output=r"ASTRA-PROCESS: PASS action=limits")
    sh(child, "astra-ctl process diagnostics", expect_output=r"ASTRA-PROCESS: PASS action=diagnostics")
    sh(child, "astra-ctl process zombies", expect_output=r"ASTRA-PROCESS: PASS action=zombies")
    sh(child, "astra-ctl process orphans", expect_output=r"ASTRA-PROCESS: PASS action=orphans")
    if sh_rc(child, "astra-ctl process nice $(cat /tmp/astra-cycle10.pid) 6 --yes >/dev/null 2>&1") == 0:
        fail("non-root process nice unexpectedly succeeded")
    sh(child, "sudo -n astra-ctl process limit $(cat /tmp/astra-cycle10.pid) --nofile 512 --nproc 256 --yes", expect_output=r"ASTRA-PROCESS: PASS action=limit")
    sh(child, "grep -qE 'Max open files[[:space:]]+512' /proc/$(cat /tmp/astra-cycle10.pid)/limits")
    sh(child, "grep -qE 'Max processes[[:space:]]+256' /proc/$(cat /tmp/astra-cycle10.pid)/limits")
    if sh_rc(child, "sudo -n astra-ctl process limit $(cat /tmp/astra-cycle10.pid) --nofile -1 --yes >/dev/null 2>&1") == 0:
        fail("negative rlimit value was not refused")
    sh(child, "sudo -n astra-ctl process nice $(cat /tmp/astra-cycle10.pid) 5 --yes", expect_output=r"ASTRA-PROCESS: PASS action=nice")
    sh(child, "test \"$(ps -o nice= -p $(cat /tmp/astra-cycle10.pid) | tr -d ' ')\" = 5")
    if sh_rc(child, "sudo -n astra-ctl process nice 1 5 --yes >/dev/null 2>&1") == 0:
        fail("process nice on PID 1 was not refused")
    sh(child, "sudo -n astra-ctl process signal $(cat /tmp/astra-cycle10.pid) CONT --yes", expect_output=r"ASTRA-PROCESS: PASS action=signal")
    sh(child, "sudo -n astra-ctl process terminate $(cat /tmp/astra-cycle10.pid) --yes", expect_output=r"ASTRA-PROCESS: PASS action=terminate")
    sh(child, "for i in $(seq 1 50); do [ -d /proc/$(cat /tmp/astra-cycle10.pid) ] || break; sleep 0.2; done; ! [ -d /proc/$(cat /tmp/astra-cycle10.pid) ]")
    guest_write_file(
        child,
        "/tmp/astra-cycle10-kill",
        "#!/bin/sh\ntrap 'exit 0' TERM\nwhile :; do sleep 1; done\n",
    )
    sh(child, "chmod 0755 /tmp/astra-cycle10-kill")
    sh(child, "( /tmp/astra-cycle10-kill >/dev/null 2>&1 & echo $! > /tmp/astra-cycle10-kill.pid )")
    sh(child, "for i in $(seq 1 30); do [ -d /proc/$(cat /tmp/astra-cycle10-kill.pid) ] && break; sleep 0.2; done")
    sh(child, "sudo -n astra-ctl process terminate $(cat /tmp/astra-cycle10-kill.pid) --force --yes", expect_output=r"ASTRA-PROCESS: PASS action=terminate")
    sh(child, "for i in $(seq 1 50); do [ -d /proc/$(cat /tmp/astra-cycle10-kill.pid) ] || break; sleep 0.2; done; ! [ -d /proc/$(cat /tmp/astra-cycle10-kill.pid) ]")
    sh(child, "rm -f /tmp/astra-cycle10-proc /tmp/astra-cycle10-kill /tmp/astra-cycle10.pid /tmp/astra-cycle10-kill.pid /tmp/astra10-proc-tree.out /tmp/astra10-proc-show.out")
    print("installed-login: process listing, tree, details, limits, nice, signals, termination and diagnostics passed", flush=True)

    # ---- Service management ----
    test_unit = (
        "[Unit]\nDescription=Astra Cycle 10 disposable service\nAfter=network.target\n\n"
        "[Service]\nType=simple\nExecStart=/usr/bin/env sh -c 'while :; do sleep 1; done'\n"
        "ExecReload=/bin/sh -c 'sleep 0.2'\n\n[Install]\nWantedBy=multi-user.target\n"
    )
    fail_unit = (
        "[Unit]\nDescription=Astra Cycle 10 failing service\n\n"
        "[Service]\nType=oneshot\nExecStart=/bin/false\n"
    )
    guest_write_file(child, "/run/systemd/system/astra-cycle10-test.service", test_unit, root=True)
    guest_write_file(child, "/run/systemd/system/astra-cycle10-fail.service", fail_unit, root=True)
    sh(child, "sudo -n systemctl daemon-reload")
    sh(child, "sudo -n astra-ctl service start astra-cycle10-test.service", expect_output=r"ASTRA-SERVICE: PASS action=start")
    sh(child, "systemctl is-active --quiet astra-cycle10-test.service")
    sh(child, "sudo -n astra-ctl service list --filter astra-cycle10-test", expect_output=r"ASTRA-SERVICE: PASS action=list count=1")
    sh(child, "sudo -n astra-ctl service show astra-cycle10-test.service", expect_output=r"ASTRA-SERVICE: PASS action=show")
    sh(child, "sudo -n astra-ctl service boot-info astra-cycle10-test.service", expect_output=r"ASTRA-SERVICE: PASS action=boot-info")
    sh(child, "sudo -n astra-ctl service deps astra-cycle10-test.service", expect_output=r"ASTRA-SERVICE: PASS action=deps")
    sh(child, "sudo -n astra-ctl service journal astra-cycle10-test.service 20", expect_output=r"ASTRA-SERVICE: PASS action=journal")
    sh(child, "sudo -n astra-ctl service reload astra-cycle10-test.service --yes", expect_output=r"ASTRA-SERVICE: PASS action=reload")
    sh(child, "sudo -n astra-ctl process cgroup-set astra-cycle10-test.service --memory-mib 128 --cpu-quota-percent 50 --yes", expect_output=r"ASTRA-PROCESS: PASS action=cgroup-set")
    sh(child, "test \"$(systemctl show -p MemoryMax --value astra-cycle10-test.service)\" = 134217728")
    sh(child, "systemctl show -p CPUQuotaPerSecUSec --value astra-cycle10-test.service | tr -d '[:space:]' | grep -qE '^(500ms|0\\.5s|500000)$'")
    if sh_rc(child, "sudo -n astra-ctl process cgroup-set astra-cycle10-test.service --cpu-quota-percent 0 --yes >/dev/null 2>&1") == 0:
        fail("invalid cgroup CPU quota was not refused")
    sh(child, "sudo -n astra-ctl service stop astra-cycle10-test.service --yes", expect_output=r"ASTRA-SERVICE: PASS action=stop")
    sh(child, "for i in $(seq 1 50); do s=$(systemctl is-active astra-cycle10-test.service || true); [ \"$s\" != active ] && break; sleep 0.2; done; s=$(systemctl is-active astra-cycle10-test.service || true); [ \"$s\" != active ]")
    sh(child, "sudo -n astra-ctl service mask astra-cycle10-test.service --yes", expect_output=r"ASTRA-SERVICE: PASS action=mask")
    sh(child, "test \"$(systemctl show -p UnitFileState --value astra-cycle10-test.service)\" = masked")
    sh(child, "sudo -n astra-ctl service unmask astra-cycle10-test.service", expect_output=r"ASTRA-SERVICE: PASS action=unmask")
    sh(child, "test \"$(systemctl show -p UnitFileState --value astra-cycle10-test.service)\" != masked")
    sh(child, "sudo -n astra-ctl service enable astra-cycle10-test.service", expect_output=r"ASTRA-SERVICE: PASS action=enable")
    sh(child, "test \"$(systemctl show -p UnitFileState --value astra-cycle10-test.service)\" = enabled")
    sh(child, "sudo -n astra-ctl service disable astra-cycle10-test.service --yes", expect_output=r"ASTRA-SERVICE: PASS action=disable")
    sh(child, "test \"$(systemctl show -p UnitFileState --value astra-cycle10-test.service)\" = disabled")
    sh(child, "sudo -n astra-ctl service start astra-cycle10-test.service", expect_output=r"ASTRA-SERVICE: PASS action=start")
    sh(child, "sudo -n astra-ctl service restart astra-cycle10-test.service --yes", expect_output=r"ASTRA-SERVICE: PASS action=restart")
    sh(child, "sudo -n astra-ctl service stop astra-cycle10-test.service --yes", expect_output=r"ASTRA-SERVICE: PASS action=stop")
    sh(child, "sudo -n astra-ctl service start astra-cycle10-fail.service > /tmp/astra10-svc-fail.out 2>&1 || true")
    sh(child, "grep -q 'ASTRA-SERVICE: FAIL action=start unit=astra-cycle10-fail.service' /tmp/astra10-svc-fail.out")
    sh(child, "sudo -n astra-ctl service failed > /tmp/astra10-svc-failed.out")
    sh(child, "grep -q 'ASTRA-SERVICE: PASS action=failed count=1' /tmp/astra10-svc-failed.out")
    sh(child, "grep -q astra-cycle10-fail.service /tmp/astra10-svc-failed.out")
    sh(child, "sudo -n systemctl reset-failed astra-cycle10-fail.service")
    sh(child, "sudo -n systemctl reset-failed astra-cycle10-test.service 2>/dev/null || true")
    sh(child, "sudo -n rm -f /run/systemd/system/astra-cycle10-test.service /run/systemd/system/astra-cycle10-fail.service")
    sh(child, "sudo -n rm -rf /run/systemd/system.control/astra-cycle10-test.service.d")
    sh(child, "sudo -n systemctl daemon-reload")
    sh(child, "rm -f /tmp/astra10-svc-fail.out /tmp/astra10-svc-failed.out")
    print("installed-login: service list/show/journal/deps/boot-info/start/stop/restart/reload/enable/disable/mask/unmask, cgroup limits and failed-service diagnostics passed", flush=True)

    # ---- Package management ----
    guest_build_test_deb(child, "astra-cycle10-pkg")
    sh(child, "sudo -n astra-ctl package install --local /tmp/astra-cycle10-pkg.deb --yes", expect_output=r"ASTRA-PACKAGE: PASS action=install package=astra-cycle10-pkg", timeout=max(step_timeout, 180))
    sh(child, "dpkg-query -W -f='${Status}' astra-cycle10-pkg | grep -q 'install ok installed'")
    sh(child, "astra-ctl package show astra-cycle10-pkg", expect_output=r"ASTRA-PACKAGE: PASS action=show")
    sh(child, "astra-ctl package deps astra-cycle10-pkg", expect_output=r"ASTRA-PACKAGE: PASS action=deps")
    sh(child, "sudo -n astra-ctl package preview purge astra-cycle10-pkg", expect_output=r"ASTRA-PACKAGE: PASS action=preview preview=purge", timeout=max(step_timeout, 120))
    sh(child, "sudo -n astra-ctl package hold astra-cycle10-pkg --yes", expect_output=r"ASTRA-PACKAGE: PASS action=hold")
    sh(child, "apt-mark showhold | grep -qx astra-cycle10-pkg")
    sh(child, "astra-ctl package holds", expect_output=r"ASTRA-PACKAGE: PASS action=holds")
    sh(child, "sudo -n astra-ctl package unhold astra-cycle10-pkg --yes", expect_output=r"ASTRA-PACKAGE: PASS action=unhold")
    if sh_rc(child, "apt-mark showhold | grep -qx astra-cycle10-pkg") == 0:
        fail("package unhold did not clear hold state")
    sh(child, "sudo -n astra-ctl package purge astra-cycle10-pkg --yes", expect_output=r"ASTRA-PACKAGE: PASS action=purge package=astra-cycle10-pkg")
    sh(child, "if dpkg-query -W -f='${Status}' astra-cycle10-pkg 2>/dev/null | grep -q 'install ok installed'; then false; fi")
    sh(child, "astra-ctl package list --filter bash", expect_output=r"ASTRA-PACKAGE: PASS action=list")
    sh(child, "astra-ctl package search bash", expect_output=r"ASTRA-PACKAGE: PASS action=search")
    sh(child, "astra-ctl package repos", expect_output=r"ASTRA-PACKAGE: PASS action=repos files=[1-9]")
    sh(child, "astra-ctl package validate-repos", expect_output=r"ASTRA-PACKAGE: PASS action=validate-repos")
    sh(child, "astra-ctl package signature", expect_output=r"ASTRA-PACKAGE: PASS action=signature")
    sh(child, "astra-ctl package cache info", expect_output=r"ASTRA-PACKAGE: PASS action=cache-info")
    sh(child, "astra-ctl package history 5", expect_output=r"ASTRA-PACKAGE: PASS action=history")
    sh(child, "sudo -n astra-ctl package check", expect_output=r"ASTRA-PACKAGE: PASS action=check", timeout=max(step_timeout, 180))
    sh(child, "sudo -n astra-ctl package repair", expect_output=r"ASTRA-REPAIR: PASS", timeout=max(step_timeout, 180))
    sh(child, "sudo -n astra-ctl package cache clean", expect_output=r"ASTRA-PACKAGE: PASS action=cache-clean")
    sh(
        child,
        "sudo -n flock /var/lib/dpkg/lock-frontend -c 'sleep 3' & lockpid=$!; sleep 0.4; "
        "if sudo -n astra-ctl package preview upgrade > /tmp/astra10-pkg-lock.out 2>&1; then lock_rc=0; else lock_rc=1; fi; "
        "wait $lockpid || true; [ \"$lock_rc\" = 1 ] && grep -q 'another package manager is running' /tmp/astra10-pkg-lock.out",
        timeout=max(step_timeout, 60),
    )
    sh(child, "rm -f /tmp/astra-cycle10-pkg.deb /tmp/astra10-pkg-lock.out && rm -rf /tmp/astra-cycle10-pkg")
    print("installed-login: package install/show/preview/hold/unhold/purge/list/search/repos/validate/signature/cache/history/check/repair and lock guard passed", flush=True)

    # ---- Network management ----
    sh(child, "sudo -n astra-ctl network diag", expect_output=r"ASTRA-NETWORK-DIAG: PASS")
    sh(child, "sudo -n astra-ctl network devices", expect_output=r"ASTRA-NETWORK: PASS action=devices")
    sh(child, "astra-ctl network connection list", expect_output=r"ASTRA-NETWORK: PASS action=connection-list")
    sh(child, "sudo -n astra-ctl network backup > /tmp/astra10-net-backup.out")
    sh(child, "grep -q 'ASTRA-NETWORK-BACKUP: PASS file=' /tmp/astra10-net-backup.out")
    capture_marker_path(child, "/tmp/astra10-net-backup.out", "/tmp/astra10-net-backup.path", "file")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra10-net-backup.path)\" && test \"$(sudo -n stat -c %a \"$(cat /tmp/astra10-net-backup.path)\")\" = 600")
    sh(child, "dev=$(nmcli -t -f DEVICE,TYPE device status 2>/dev/null | grep ':ethernet:' | head -n 1 | cut -d: -f1); [ -n \"$dev\" ] || dev=eth0; echo \"$dev\" > /tmp/astra10-netdev")
    sh(child, "sudo -n astra-ctl network profile add astra10prof --type ethernet --device \"$(cat /tmp/astra10-netdev)\" --yes", expect_output=r"ASTRA-NETWORK: PASS action=profile-add")
    sh(child, "sudo -n astra-ctl network profile add astra10wifi --type wifi --device wlan0 --ssid Astra10Test --yes", expect_output=r"ASTRA-NETWORK: PASS action=profile-add")
    sh(child, "sudo -n astra-ctl network connection show astra10prof > /tmp/astra10-conn.out")
    sh(child, "grep -q 'ASTRA-NETWORK: PASS action=connection-show name=astra10prof' /tmp/astra10-conn.out")
    sh(child, "sudo -n astra-ctl network connection show astra10wifi > /tmp/astra10-connwifi.out")
    sh(child, "grep -q 'ASTRA-NETWORK: PASS action=connection-show name=astra10wifi' /tmp/astra10-connwifi.out && ! grep -q '802-11-wireless-security.psk' /tmp/astra10-connwifi.out")
    sh(child, "sudo -n astra-ctl network connection modify astra10prof --ipv4 192.0.2.50/24 --gateway 192.0.2.1 --dns '192.0.2.53 2001:db8::53' --yes", expect_output=r"ASTRA-NETWORK: PASS action=connection-modify")
    sh(child, "test \"$(nmcli -g ipv4.method connection show astra10prof)\" = manual")
    sh(child, "test \"$(nmcli -g ipv4.addresses connection show astra10prof)\" = 192.0.2.50/24")
    sh(child, "nmcli -g ipv4.dns connection show astra10prof | grep -q 192.0.2.53")
    sh(child, "nmcli -e no -g ipv6.dns connection show astra10prof | grep -q 2001:db8::53")
    sh(child, "sudo -n astra-ctl network connection modify astra10prof --ipv6 2001:db8::50/64 --ipv6-gateway 2001:db8::1 --yes", expect_output=r"ASTRA-NETWORK: PASS action=connection-modify")
    sh(child, "test \"$(nmcli -g ipv6.method connection show astra10prof)\" = manual")
    sh(child, "nmcli -e no -g ipv6.addresses connection show astra10prof | grep -q 2001:db8::50/64")
    sh(child, "sudo -n astra-ctl network connection modify astra10prof --route '192.0.2.0/24 192.0.2.1' --yes", expect_output=r"ASTRA-NETWORK: PASS action=connection-modify")
    sh(child, "nmcli -g ipv4.routes connection show astra10prof | grep -q 192.0.2.0/24")
    sh(child, "sudo -n astra-ctl network connection modify astra10prof --dhcp --yes", expect_output=r"ASTRA-NETWORK: PASS action=connection-modify")
    sh(child, "test \"$(nmcli -g ipv4.method connection show astra10prof)\" = auto")
    sh(child, "sudo -n astra-ctl network connection autoconnect astra10prof no", expect_output=r"ASTRA-NETWORK: PASS action=connection-autoconnect")
    sh(child, "test \"$(nmcli -g connection.autoconnect connection show astra10prof)\" = no")
    sh(child, "sudo -n astra-ctl network connection rename astra10prof astra10renamed --yes", expect_output=r"ASTRA-NETWORK: PASS action=connection-rename")
    sh(child, "nmcli -t -f NAME connection show | grep -qx astra10renamed")
    sh(child, "sudo -n astra-ctl network connection delete astra10renamed --yes", expect_output=r"ASTRA-NETWORK: PASS action=connection-delete")
    sh(child, "! nmcli -t -f NAME connection show | grep -qx astra10renamed")
    sh(child, "sudo -n astra-ctl network connectivity 127.0.0.1", expect_output=r"ASTRA-NETWORK: PASS action=connectivity host=127.0.0.1", timeout=max(step_timeout, 60))
    sh(child, "if nmcli -t -f DEVICE,TYPE device status | grep -q ':wifi:'; then sudo -n astra-ctl network wifi list | grep -q 'ASTRA-NETWORK: PASS action=wifi-list'; else echo 'no Wi-Fi adapter in QEMU; Wi-Fi list scan not exercised'; fi")
    active_cmd = (
        "active=$(nmcli -t -f NAME connection show --active | head -n 1 | cut -d: -f1); "
        "if [ -n \"$active\" ]; then sudo -n astra-ctl network connection modify \"$active\" --dhcp --yes > /tmp/astra10-dhcp.out 2>&1; echo run > /tmp/astra10-dhcp.state; "
        "else echo skip > /tmp/astra10-dhcp.state; fi"
    )
    sh(child, active_cmd)
    sh(child, "if [ \"$(cat /tmp/astra10-dhcp.state)\" = run ]; then grep -q 'ASTRA-NETWORK: PASS action=connection-modify' /tmp/astra10-dhcp.out && sudo -n systemctl is-active --quiet NetworkManager.service; fi")
    sh(child, "sudo -n astra-ctl network profile add astra10temp --type ethernet --device \"$(cat /tmp/astra10-netdev)\" --yes", expect_output=r"ASTRA-NETWORK: PASS action=profile-add")
    sh(child, "sudo -n astra-ctl network restore \"$(cat /tmp/astra10-net-backup.path)\" --yes", expect_output=r"ASTRA-NETWORK-RESTORE: PASS file=", timeout=max(step_timeout, 180))
    sh(child, "! nmcli -t -f NAME connection show | grep -qx astra10temp")
    sh(child, "! nmcli -t -f NAME connection show | grep -qx astra10wifi")
    sh(child, "sudo -n systemctl is-active --quiet NetworkManager.service")
    sh(child, "printf 'not-a-tar' > /tmp/astra10-net-bad.tar")
    expect_cli_failure(child, "sudo -n astra-ctl network restore /tmp/astra10-net-bad.tar --yes", "/tmp/astra10-net-bad.out", "ASTRA-NETWORK-RESTORE: FAIL reason=validation")
    sh(child, "sudo -n tar -C / -cf /tmp/astra10-net-disallowed.tar etc/hostname")
    expect_cli_failure(child, "sudo -n astra-ctl network restore /tmp/astra10-net-disallowed.tar --yes", "/tmp/astra10-net-disallowed.out", "ASTRA-NETWORK-RESTORE: FAIL reason=validation")
    sh(child, "sudo -n systemctl is-active --quiet NetworkManager.service")
    sh(child, "sudo -n rm -f \"$(cat /tmp/astra10-net-backup.path)\" /tmp/astra10-net-bad.tar /tmp/astra10-net-disallowed.tar /tmp/astra10-net-backup.out /tmp/astra10-net-backup.path /tmp/astra10-netdev /tmp/astra10-conn.out /tmp/astra10-connwifi.out /tmp/astra10-dhcp.out /tmp/astra10-dhcp.state /tmp/astra10-net-bad.out /tmp/astra10-net-disallowed.out")
    print("installed-login: NetworkManager profiles, static/DHCP/IPv6/DNS/routes, rename/delete, diagnostics, Wi-Fi profile and backup/restore rollback passed", flush=True)

    # ---- Configuration recovery ----
    sh(child, "sudo -n astra-ctl config verify", expect_output=r"ASTRA-CONFIG-VERIFY: PASS")
    sh(child, "sudo -n mkdir -p /etc/astra && sudo -n touch /etc/astra/first-boot")
    expect_cli_failure(child, "sudo -n astra-ctl config verify", "/tmp/astra10-config-incomplete.out", "first-boot setup is incomplete")
    sh(child, "sudo -n rm -f /etc/astra/first-boot")
    sh(child, "sudo -n astra-ctl config verify", expect_output=r"ASTRA-CONFIG-VERIFY: PASS")
    sh(child, "sudo -n astra-ctl config backup --yes > /tmp/astra10-config-backup.out")
    sh(child, "grep -q 'ASTRA-CONFIG-BACKUP: PASS file=' /tmp/astra10-config-backup.out")
    capture_marker_path(child, "/tmp/astra10-config-backup.out", "/tmp/astra10-config-backup.path", "file")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra10-config-backup.path)\" && test \"$(sudo -n stat -c %a \"$(cat /tmp/astra10-config-backup.path)\")\" = 600")
    expect_cli_failure(child, "sudo -n astra-ctl config backup --dest /opt --yes", "/tmp/astra10-config-baddest.out", "unsafe backup destination")
    sh(child, "sudo -n mkdir -p /mnt/astra-backup-test && sudo -n mount -t tmpfs tmpfs /mnt/astra-backup-test && sudo -n chmod 0755 /mnt/astra-backup-test")
    sh(child, "grep -q ' /mnt/astra-backup-test ' /proc/mounts")
    sh(child, "sudo -n astra-ctl config backup --dest /mnt/astra-backup-test --yes > /tmp/astra10-config-offdisk.out")
    sh(child, "grep -q 'ASTRA-CONFIG-BACKUP: PASS file=/mnt/astra-backup-test/' /tmp/astra10-config-offdisk.out")
    capture_marker_path(child, "/tmp/astra10-config-offdisk.out", "/tmp/astra10-config-offdisk.path", "file")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra10-config-offdisk.path)\" && test \"$(sudo -n stat -c %a \"$(cat /tmp/astra10-config-offdisk.path)\")\" = 600")
    sh(child, "printf '127.0.0.99 astra-cycle10-marker\\n' | sudo -n tee -a /etc/hosts >/dev/null")
    sh(child, "grep -q astra-cycle10-marker /etc/hosts")
    sh(child, "sudo -n astra-ctl config restore \"$(cat /tmp/astra10-config-offdisk.path)\" --yes > /tmp/astra10-config-restore.out 2>&1")
    sh(child, "grep -q 'ASTRA-CONFIG-RESTORE: PASS file=' /tmp/astra10-config-restore.out")
    sh(child, "tr ' ' '\\n' < /tmp/astra10-config-restore.out | sed -n 's/^safety_backup=//p' | head -n 1 > /tmp/astra10-config-safety.path")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra10-config-safety.path)\"")
    sh(child, "! grep -q astra-cycle10-marker /etc/hosts")
    sh(child, "printf 'not-a-config-archive' > /tmp/astra10-config-bad.tar")
    expect_cli_failure(child, "sudo -n astra-ctl config restore /tmp/astra10-config-bad.tar --yes", "/tmp/astra10-config-bad.out", "ASTRA-CONFIG-RESTORE: FAIL reason=validation")
    sh(child, "sudo -n tar -C / -cf /tmp/astra10-config-disallowed.tar etc/shadow")
    expect_cli_failure(child, "sudo -n astra-ctl config restore /tmp/astra10-config-disallowed.tar --yes", "/tmp/astra10-config-disallowed.out", "ASTRA-CONFIG-RESTORE: FAIL reason=validation")
    sh(child, "sudo -n rm -f /tmp/astra10-config-bad.tar /tmp/astra10-config-disallowed.tar")
    sh(child, "sudo -n astra-ctl config verify", expect_output=r"ASTRA-CONFIG-VERIFY: PASS")
    sh(child, "sudo -n umount /mnt/astra-backup-test && sudo -n rmdir /mnt/astra-backup-test")
    sh(child, "sudo -n rm -f \"$(cat /tmp/astra10-config-backup.path)\" /tmp/astra10-config-backup.out /tmp/astra10-config-backup.path /tmp/astra10-config-baddest.out /tmp/astra10-config-offdisk.out /tmp/astra10-config-offdisk.path /tmp/astra10-config-restore.out /tmp/astra10-config-safety.path /tmp/astra10-config-bad.out /tmp/astra10-config-disallowed.out /tmp/astra10-config-incomplete.out")
    sh(child, "echo ASTRA-SYSTEM-MANAGEMENT: PASS")
    print("installed-login: configuration verify, backup/restore, off-disk destination and incomplete-config detection passed", flush=True)


class TuiScreen:
    """Minimal terminal model reconstructed from the TUI's ANSI output.

    Differential rendering skips cells unchanged from the previous frame, so
    visible text can arrive split by cursor moves. Rebuilding the screen makes
    waits on UI text independent of how ratatui chose to emit the frame.
    """

    def __init__(self, rows=40, cols=140):
        self.rows = rows
        self.cols = cols
        self.grid = [[" "] * cols for _ in range(rows)]
        self.r = 0
        self.c = 0
        self.pending = ""

    def clear_all(self):
        self.grid = [[" "] * self.cols for _ in range(self.rows)]

    def erase_line(self):
        if 0 <= self.r < self.rows:
            for i in range(max(0, self.c), self.cols):
                self.grid[self.r][i] = " "

    def put(self, ch):
        if 0 <= self.r < self.rows and 0 <= self.c < self.cols:
            self.grid[self.r][self.c] = ch
        self.c += 1

    def csi(self, params, final):
        if final in ("H", "f"):
            parts = params.split(";") if params else []
            try:
                row = int(parts[0]) if len(parts) > 0 and parts[0] else 1
                col = int(parts[1]) if len(parts) > 1 and parts[1] else 1
            except ValueError:
                row, col = 1, 1
            self.r = max(0, min(self.rows - 1, row - 1))
            self.c = max(0, min(self.cols - 1, col - 1))
        elif final == "J":
            if params in ("", "0"):
                self.erase_line()
                for row in range(self.r + 1, self.rows):
                    self.grid[row] = [" "] * self.cols
            elif params == "2":
                self.clear_all()
        elif final == "K" and params in ("", "0"):
            self.erase_line()
        elif final in ("A", "B", "C", "D", "G"):
            try:
                n = int(params) if params else 1
            except ValueError:
                n = 1
            if final == "A":
                self.r = max(0, self.r - n)
            elif final == "B":
                self.r = min(self.rows - 1, self.r + n)
            elif final == "C":
                self.c = min(self.cols - 1, self.c + n)
            elif final == "D":
                self.c = max(0, self.c - n)
            elif final == "G":
                self.c = max(0, min(self.cols - 1, n - 1))

    def feed(self, data):
        text = self.pending + data
        self.pending = ""
        i = 0
        n = len(text)
        while i < n:
            ch = text[i]
            if ch == "\x1b":
                if i + 1 >= n:
                    self.pending = text[i:]
                    break
                nxt = text[i + 1]
                if nxt == "[":
                    j = i + 2
                    while j < n and not ("@" <= text[j] <= "~"):
                        j += 1
                    if j >= n:
                        self.pending = text[i:]
                        break
                    self.csi(text[i + 2 : j], text[j])
                    i = j + 1
                    continue
                if nxt == "]":
                    j = i + 2
                    while j < n and text[j] != "\x07" and not (text[j] == "\x1b" and j + 1 < n and text[j + 1] == "\\"):
                        j += 1
                    if j >= n:
                        self.pending = text[i:]
                        break
                    i = j + 1 if text[j] == "\x07" else j + 2
                    continue
                if nxt in "()":
                    if i + 2 >= n:
                        self.pending = text[i:]
                        break
                    i += 3
                    continue
                i += 2
                continue
            if ch == "\r":
                self.c = 0
            elif ch == "\n":
                self.r = min(self.rows - 1, self.r + 1)
            elif ch == "\b":
                self.c = max(0, self.c - 1)
            elif ch == "\t":
                self.c = min(self.cols - 1, (self.c // 8 + 1) * 8)
            elif ch >= " ":
                self.put(ch)
            i += 1

    def text(self):
        return "\n".join("".join(row).rstrip() for row in self.grid)


TUI_SCREEN = None


def tui_screen_reset():
    global TUI_SCREEN
    TUI_SCREEN = TuiScreen()


def tui_pump(child, timeout=0.2):
    try:
        data = child.read_nonblocking(65536, timeout=timeout)
    except (pexpect.TIMEOUT, pexpect.EOF):
        return False
    if not data:
        return False
    if TUI_SCREEN is not None:
        TUI_SCREEN.feed(data)
    return True


def tui_settle(child, quiet=0.3, limit=5.0):
    end = time.time() + limit
    while time.time() < end:
        if not tui_pump(child, quiet):
            return


def tui_wait_screen(child, text, timeout=step_timeout, gone=False):
    if TUI_SCREEN is None:
        tui_screen_reset()
    deadline = time.time() + timeout
    while True:
        present = text in TUI_SCREEN.text()
        if present != gone:
            return
        if time.time() >= deadline:
            snapshot = TUI_SCREEN.text()
            fail(f"TUI screen did not {'lose' if gone else 'show'} {text!r}\n--- screen ---\n{snapshot[-3000:]}")
        if not tui_pump(child, 0.2):
            time.sleep(0.05)


def run_backup_media_tests(child):
    """Encrypted/unencrypted backup and restore on separate virtual backup media."""
    cache_sudo(child)
    sh(child, "stty rows 24 cols 80")
    sh(child, "sudo -n mkfs.ext4 -F -q -L ASTRA_BACKUP /dev/vdb")
    sh(child, "sudo -n mkdir -p /mnt/astra-backup")
    sh(child, "sudo -n mount /dev/vdb /mnt/astra-backup")
    sh(child, "sudo -n chown root:root /mnt/astra-backup && sudo -n chmod 0755 /mnt/astra-backup")
    sh(child, "sudo -n sh -c 'dd if=/dev/urandom of=/dev/vdc bs=4096 count=1 status=none'")
    sh(child, "sudo -n dd if=/dev/vdc bs=4096 count=1 status=none | sha256sum > /tmp/astra11-vdc.before")
    sh(child, "sudo -n sh -c 'head -c 24 /dev/urandom | base64 > /root/astra11-backup.pass; chmod 600 /root/astra11-backup.pass'")
    sh(child, "sudo -n test -s /root/astra11-backup.pass")

    # Unencrypted backup/restore on the separate backup medium.
    sh(child, "sudo -n astra-ctl config backup --dest /mnt/astra-backup --yes > /tmp/astra11-config-plain.out")
    sh(child, "grep -q 'ASTRA-CONFIG-BACKUP: PASS file=/mnt/astra-backup/astra-config-.*\\.tar entries=.* encrypted=no' /tmp/astra11-config-plain.out")
    sh(child, "grep -q 'filesystem=ext4 same_filesystem_as_root=no' /tmp/astra11-config-plain.out")
    capture_marker_path(child, "/tmp/astra11-config-plain.out", "/tmp/astra11-config-plain.path", "file")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra11-config-plain.path)\" && test \"$(sudo -n stat -c %a \"$(cat /tmp/astra11-config-plain.path)\")\" = 600")
    sh(child, "if sudo -n head -c 8 \"$(cat /tmp/astra11-config-plain.path)\" | grep -q '^Salted__$'; then false; fi")
    sh(child, "sudo -n astra-ctl config restore \"$(cat /tmp/astra11-config-plain.path)\" --yes > /tmp/astra11-config-plain-restore.out 2>&1")
    sh(child, "grep -q 'ASTRA-CONFIG-RESTORE: PASS file=.* encrypted=no' /tmp/astra11-config-plain-restore.out")

    # Encrypted config backup: marker in /etc/hosts must be restored and must
    # not appear in plaintext in the encrypted archive or output.
    sh(child, "printf '127.0.0.99 astra-cycle11-backup-marker\\n' | sudo -n tee -a /etc/hosts >/dev/null")
    sh(child, "sudo -n cat /root/astra11-backup.pass | sudo -n astra-ctl config backup --dest /mnt/astra-backup --encrypt --passphrase-stdin --yes > /tmp/astra11-config-enc.out")
    sh(child, "grep -q 'ASTRA-CONFIG-BACKUP: PASS file=/mnt/astra-backup/astra-config-.*\\.tar\\.enc entries=.* encrypted=yes' /tmp/astra11-config-enc.out")
    capture_marker_path(child, "/tmp/astra11-config-enc.out", "/tmp/astra11-config-enc.path", "file")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra11-config-enc.path)\" && test \"$(sudo -n stat -c %a \"$(cat /tmp/astra11-config-enc.path)\")\" = 600")
    sh(child, "test \"$(sudo -n head -c 8 \"$(cat /tmp/astra11-config-enc.path)\")\" = Salted__")
    sh(child, "! sudo -n grep -aq 'astra-cycle11-backup-marker' \"$(cat /tmp/astra11-config-enc.path)\"")
    sh(child, "! sudo -n grep -qF -f /root/astra11-backup.pass /tmp/astra11-config-enc.out")
    sh(child, "sudo -n sed -i '/astra-cycle11-backup-marker/d' /etc/hosts")
    sh(child, "sudo -n cat /root/astra11-backup.pass | sudo -n astra-ctl config restore \"$(cat /tmp/astra11-config-enc.path)\" --passphrase-stdin --yes > /tmp/astra11-config-restore.out 2>&1")
    sh(child, "grep -q 'ASTRA-CONFIG-RESTORE: PASS file=.* encrypted=yes' /tmp/astra11-config-restore.out")
    sh(child, "grep -q astra-cycle11-backup-marker /etc/hosts")
    sh(child, "tr ' ' '\\n' < /tmp/astra11-config-restore.out | sed -n 's/^safety_backup=//p' | head -n 1 > /tmp/astra11-safety.path")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra11-safety.path)\" && test \"$(sudo -n stat -c %a \"$(cat /tmp/astra11-safety.path)\")\" = 600")
    sh(child, "sudo -n sed -i '/astra-cycle11-backup-marker/d' /etc/hosts")

    # Encrypted restore must fail cleanly without passphrase or with a wrong one.
    expect_cli_failure(child, "sudo -n astra-ctl config restore \"$(cat /tmp/astra11-config-enc.path)\" --yes", "/tmp/astra11-nopass.out", "ASTRA-CONFIG-RESTORE: FAIL reason=encrypted")
    expect_cli_failure(child, "printf 'wrong-passphrase-123\\n' | sudo -n astra-ctl config restore \"$(cat /tmp/astra11-config-enc.path)\" --passphrase-stdin --yes", "/tmp/astra11-wrongpass.out", "ASTRA-CONFIG-RESTORE: FAIL reason=decrypt")
    sh(child, "! grep -q astra-cycle11-backup-marker /etc/hosts")

    # Foreign-system and wrong-kind manifest checks.
    sh(child, "rm -rf /tmp/astra11-foreign && mkdir -p /tmp/astra11-foreign/etc && cp /etc/hostname /tmp/astra11-foreign/etc/hostname")
    guest_write_file(
        child,
        "/tmp/astra11-foreign/astra-backup-manifest.txt",
        "format=astra-config-backup-v1\nkind=config\nschema=1\nhostname=other-system\n"
        "machine_id=11111111111111111111111111111111\ncreated_utc=2026-01-01T00:00:00Z\n",
    )
    sh(child, "tar -C /tmp/astra11-foreign -cf /tmp/astra11-foreign.tar etc/hostname astra-backup-manifest.txt")
    sh(child, "sudo -n cp /tmp/astra11-foreign.tar /mnt/astra-backup/foreign.tar")
    if sh_rc(child, "sudo -n astra-ctl config restore /mnt/astra-backup/foreign.tar --yes > /tmp/astra11-foreign.out 2>&1") == 0:
        fail("foreign-system backup restore unexpectedly succeeded without --allow-foreign")
    sh(child, "grep -q 'ASTRA-CONFIG-RESTORE: FAIL reason=foreign-system' /tmp/astra11-foreign.out")
    sh(child, "grep -q 'different system' /tmp/astra11-foreign.out")
    sh(child, "sudo -n astra-ctl config restore /mnt/astra-backup/foreign.tar --allow-foreign --yes > /tmp/astra11-foreign-allow.out 2>&1")
    sh(child, "grep -q 'ASTRA-CONFIG-RESTORE: PASS file=/mnt/astra-backup/foreign.tar' /tmp/astra11-foreign-allow.out")
    sh(child, "grep -q 'WARN restoring a backup from another system' /tmp/astra11-foreign-allow.out")
    guest_write_file(
        child,
        "/tmp/astra11-foreign/astra-backup-manifest.txt",
        "format=astra-config-backup-v1\nkind=network\nschema=1\nhostname=astra-test\n"
        "machine_id=00000000000000000000000000000000\ncreated_utc=2026-01-01T00:00:00Z\n",
    )
    sh(child, "tar -C /tmp/astra11-foreign -cf /tmp/astra11-foreign-kind.tar etc/hostname astra-backup-manifest.txt")
    sh(child, "sudo -n cp /tmp/astra11-foreign-kind.tar /mnt/astra-backup/wrongkind.tar")
    expect_cli_failure(child, "sudo -n astra-ctl config restore /mnt/astra-backup/wrongkind.tar --yes", "/tmp/astra11-wrongkind.out", "ASTRA-CONFIG-RESTORE: FAIL reason=manifest")

    # Destination validation: world-writable directory, tiny filesystem and ro mount.
    sh(child, "sudo -n mkdir -p /mnt/astra-backup/world && sudo -n chmod 0777 /mnt/astra-backup/world")
    expect_cli_failure(child, "sudo -n astra-ctl config backup --dest /mnt/astra-backup/world --yes", "/tmp/astra11-world.out", "group/world writable")
    sh(child, "sudo -n mkdir -p /mnt/astra11-tiny && sudo -n mount -t tmpfs -o size=1024k tmpfs /mnt/astra11-tiny && sudo -n chmod 0755 /mnt/astra11-tiny")
    expect_cli_failure(child, "sudo -n astra-ctl config backup --dest /mnt/astra11-tiny --yes", "/tmp/astra11-tiny.out", "insufficient free space")
    sh(child, "sudo -n umount /mnt/astra11-tiny && sudo -n rmdir /mnt/astra11-tiny")
    sh(child, "sudo -n mkdir -p /mnt/astra11-ro && sudo -n mount -t tmpfs -o size=16m tmpfs /mnt/astra11-ro && sudo -n chmod 0755 /mnt/astra11-ro && sudo -n mount -o remount,ro /mnt/astra11-ro")
    expect_cli_failure(child, "sudo -n astra-ctl config backup --dest /mnt/astra11-ro --yes", "/tmp/astra11-ro.out", "read-only mount")
    sh(child, "sudo -n umount /mnt/astra11-ro && sudo -n rmdir /mnt/astra11-ro")

    # Encrypted network profile backup/restore with the same secret hygiene.
    sh(child, "sudo -n cat /root/astra11-backup.pass | sudo -n astra-ctl network backup --dest /mnt/astra-backup --encrypt --passphrase-stdin > /tmp/astra11-net-enc.out")
    sh(child, "grep -q 'ASTRA-NETWORK-BACKUP: PASS file=/mnt/astra-backup/network-.*\\.tar\\.enc entries=.* encrypted=yes' /tmp/astra11-net-enc.out")
    capture_marker_path(child, "/tmp/astra11-net-enc.out", "/tmp/astra11-net-enc.path", "file")
    sh(child, "sudo -n test -s \"$(cat /tmp/astra11-net-enc.path)\" && test \"$(sudo -n stat -c %a \"$(cat /tmp/astra11-net-enc.path)\")\" = 600")
    sh(child, "test \"$(sudo -n head -c 8 \"$(cat /tmp/astra11-net-enc.path)\")\" = Salted__")
    sh(child, "! sudo -n grep -qF -f /root/astra11-backup.pass /tmp/astra11-net-enc.out")
    expect_cli_failure(child, "printf 'wrong-passphrase-123\\n' | sudo -n astra-ctl network restore \"$(cat /tmp/astra11-net-enc.path)\" --passphrase-stdin --yes", "/tmp/astra11-net-wrong.out", "ASTRA-NETWORK-RESTORE: FAIL reason=decrypt")
    sh(child, "sudo -n cat /root/astra11-backup.pass | sudo -n astra-ctl network restore \"$(cat /tmp/astra11-net-enc.path)\" --passphrase-stdin --yes > /tmp/astra11-net-restore.out 2>&1", timeout=max(step_timeout, 180))
    sh(child, "grep -q 'ASTRA-NETWORK-RESTORE: PASS file=.* encrypted=yes' /tmp/astra11-net-restore.out")
    sh(child, "sudo -n systemctl is-active --quiet NetworkManager.service")
    sh(child, "mkdir -p /tmp/astra11-net-foreign")
    guest_write_file(
        child,
        "/tmp/astra11-net-foreign/astra-backup-manifest.txt",
        "format=astra-network-backup-v1\nkind=network\nschema=1\nhostname=other-system\n"
        "machine_id=22222222222222222222222222222222\ncreated_utc=2026-01-01T00:00:00Z\n",
    )
    sh(child, "mkdir -p /tmp/astra11-net-foreign/etc/NetworkManager/system-connections")
    sh(child, "tar -C /tmp/astra11-net-foreign -cf /tmp/astra11-net-foreign.tar etc/NetworkManager/system-connections astra-backup-manifest.txt")
    sh(child, "sudo -n cp /tmp/astra11-net-foreign.tar /mnt/astra-backup/net-foreign.tar")
    expect_cli_failure(child, "sudo -n astra-ctl network restore /mnt/astra-backup/net-foreign.tar --yes", "/tmp/astra11-net-foreign.out", "ASTRA-NETWORK-RESTORE: FAIL reason=foreign-system")

    # No backup secret may appear in any captured output or plaintext archive.
    sh(child, "! sudo -n grep -qF -f /root/astra11-backup.pass /tmp/astra11-*.out")
    sh(child, "sudo -n dd if=/dev/vdc bs=4096 count=1 status=none | sha256sum > /tmp/astra11-vdc.after")
    sh(child, "cmp -s /tmp/astra11-vdc.before /tmp/astra11-vdc.after")
    sh(child, "sudo -n umount /mnt/astra-backup && sudo -n rmdir /mnt/astra-backup")
    sh(child, "sudo -n rm -f /root/astra11-backup.pass")
    sh(child, "rm -rf /tmp/astra11-foreign /tmp/astra11-net-foreign /tmp/astra11-*.out /tmp/astra11-*.path /tmp/astra11-*.tar /tmp/astra11-vdc.before /tmp/astra11-vdc.after")
    sh(child, "sudo -n sh -c 'if grep -q astra-cycle11-backup-marker /etc/hosts; then sed -i \"/astra-cycle11-backup-marker/d\" /etc/hosts; fi'")
    sh(child, "echo ASTRA-BACKUP-MEDIA: PASS")
    print("installed-login: encrypted/unencrypted config and network backups, manifest identity, destination validation and separate-media restore passed", flush=True)


def tui_open_child(child):
    tui_screen_reset()
    send_line(child, "sudo -n astra-tui")
    tui_wait_screen(child, "CONTROL", timeout=step_timeout)
    tui_settle(child, 0.2)


def tui_filter_list(child, open_key, prompt, term):
    child.send(open_key)
    tui_wait_screen(child, prompt, timeout=step_timeout)
    send_line(child, term)
    tui_wait_screen(child, prompt, timeout=step_timeout, gone=True)
    tui_settle(child, 0.3)


def tui_run_job_done(child):
    tui_wait_screen(child, "— completed", timeout=max(step_timeout, 180))
    child.send("\r")
    tui_wait_screen(child, "Select", timeout=step_timeout)


def run_tui_system_tests(child):
    cache_sudo(child)
    sh(child, "stty rows 28 cols 96")
    test_unit = (
        "[Unit]\nDescription=Astra Cycle 10 TUI disposable service\nAfter=network.target\n\n"
        "[Service]\nType=simple\nExecStart=/usr/bin/env sh -c 'while :; do sleep 1; done'\n"
        "ExecReload=/bin/sh -c 'sleep 0.2'\n\n[Install]\nWantedBy=multi-user.target\n"
    )
    cancel_unit = (
        "[Unit]\nDescription=Astra Cycle 10 TUI cancellation service\nAfter=network.target\n\n"
        "[Service]\nType=simple\nExecStart=/usr/bin/env sh -c 'while :; do sleep 1; done'\n"
        "ExecReload=/bin/sh -c 'sleep 8'\n\n[Install]\nWantedBy=multi-user.target\n"
    )
    guest_write_file(child, "/run/systemd/system/astra-cycle10-test.service", test_unit, root=True)
    guest_write_file(child, "/run/systemd/system/astra-cycle10-cancel.service", cancel_unit, root=True)
    sh(child, "sudo -n systemctl daemon-reload")
    # Enabled units are referenced by multi-user.target and therefore stay in
    # systemd's loaded unit table (list-units --all) while inactive.
    sh(child, "sudo -n systemctl enable astra-cycle10-test.service >/dev/null 2>&1")
    sh(child, "sudo -n systemctl daemon-reload")
    guest_build_test_deb(child, "astra-cycle10-tuipkg")
    sh(child, "sudo -n dpkg -i /tmp/astra-cycle10-tuipkg.deb")
    sh(child, "dpkg-query -W -f='${Status}' astra-cycle10-tuipkg | grep -q 'install ok installed'")
    guest_write_file(
        child,
        "/tmp/astra-cycle10-tuiproc",
        "#!/bin/sh\ntrap 'exit 0' TERM\nwhile :; do sleep 1; done\n",
    )
    sh(child, "chmod 0755 /tmp/astra-cycle10-tuiproc")
    sh(child, "( /tmp/astra-cycle10-tuiproc >/dev/null 2>&1 & echo $! > /tmp/astra-cycle10-tuiproc.pid )")
    sh(child, "for i in $(seq 1 30); do [ -d /proc/$(cat /tmp/astra-cycle10-tuiproc.pid) ] && break; sleep 0.2; done; test -d /proc/$(cat /tmp/astra-cycle10-tuiproc.pid)")
    sh(child, "dev=$(nmcli -t -f DEVICE,TYPE device status 2>/dev/null | grep ':ethernet:' | head -n 1 | cut -d: -f1); [ -n \"$dev\" ] || dev=eth0; echo \"$dev\" > /tmp/astra10-tui-netdev")
    sh(child, "sudo -n astra-ctl network profile add astra10tuiprofile --type ethernet --device \"$(cat /tmp/astra10-tui-netdev)\" --yes", expect_output=r"ASTRA-NETWORK: PASS action=profile-add")

    # Processes view: filter, details, priorities, signals, tree, diagnostics, terminate.
    tui_open_child(child)
    child.send("5")
    child.send("p")
    tui_filter_list(child, "/", "Filter processes", "astra-cycle10")
    child.send("v")
    tui_wait_screen(child, "Process details:", timeout=step_timeout)
    tui_settle(child, 0.1)
    child.send("\x1b")
    tui_wait_screen(child, "Select", timeout=step_timeout)
    child.send("t")
    tui_wait_screen(child, "Process tree display on", timeout=step_timeout)
    child.send("t")
    tui_wait_screen(child, "Process tree display off", timeout=step_timeout)
    child.send("n")
    tui_wait_screen(child, "Set process niceness", timeout=step_timeout)
    send_line(child, "5")
    tui_wait_screen(child, "Set process priority", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    tui_quit(child)
    sh(child, "test \"$(ps -o nice= -p $(cat /tmp/astra-cycle10-tuiproc.pid) | tr -d ' ')\" = 5")

    tui_open_child(child)
    child.send("5")
    child.send("p")
    tui_filter_list(child, "/", "Filter processes", "astra-cycle10")
    child.send("s")
    tui_wait_screen(child, "Send signal", timeout=step_timeout)
    send_line(child, "CONT")
    tui_wait_screen(child, "Send SIGCONT", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    child.send("z")
    tui_run_job_done(child)
    child.send("k")
    tui_wait_screen(child, "Terminate process", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    tui_quit(child)
    sh(child, "for i in $(seq 1 50); do [ -d /proc/$(cat /tmp/astra-cycle10-tuiproc.pid) ] || break; sleep 0.2; done; ! [ -d /proc/$(cat /tmp/astra-cycle10-tuiproc.pid) ]")

    # Services view: start, reload, stop, mask, unmask, details, journal, failed diagnostics.
    # Load the unit into systemd's unit table (list-units --all only reports
    # loaded units); leave it stopped so the TUI can exercise starting it.
    sh(child, "sudo -n systemctl start astra-cycle10-test.service")
    sh(child, "sudo -n systemctl stop astra-cycle10-test.service")
    tui_open_child(child)
    child.send("5")
    tui_filter_list(child, "/", "Filter services", "astra-cycle10-test")
    child.send("s")
    tui_run_job_done(child)
    child.send("L")
    tui_wait_screen(child, "Reload service", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    child.send("x")
    tui_wait_screen(child, "Stop service", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    child.send("m")
    tui_wait_screen(child, "Mask service", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    child.send("M")
    tui_wait_screen(child, "Unmask service", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    child.send("v")
    tui_run_job_done(child)
    child.send("j")
    tui_run_job_done(child)
    child.send("f")
    tui_run_job_done(child)
    tui_quit(child)
    sh(child, "systemctl show -p UnitFileState --value astra-cycle10-test.service | grep -qv masked")
    sh(child, "for i in $(seq 1 50); do s=$(systemctl is-active astra-cycle10-test.service || true); [ \"$s\" != active ] && break; sleep 0.2; done; s=$(systemctl is-active astra-cycle10-test.service || true); [ \"$s\" != active ]")

    # Background job cancellation from the UI (Esc) and child cleanup.
    sh(child, "sudo -n systemctl start astra-cycle10-cancel.service")
    sh(child, "systemctl is-active --quiet astra-cycle10-cancel.service")
    tui_open_child(child)
    child.send("5")
    tui_filter_list(child, "/", "Filter services", "astra-cycle10-cancel")
    child.send("L")
    tui_wait_screen(child, "Reload service", timeout=step_timeout)
    child.send("y")
    tui_wait_screen(child, "Running:", timeout=step_timeout)
    time.sleep(0.5)
    child.send("\x1b")
    tui_wait_screen(child, "— cancelled", timeout=max(step_timeout, 60))
    child.send("\r")
    tui_wait_screen(child, "Select", timeout=step_timeout)
    tui_quit(child)
    sh(child, "! ps -eo args= | grep -q '[a]stra-ctl service reload astra-cycle10-cancel.service'")
    sh(child, "sudo -n systemctl stop astra-cycle10-cancel.service >/dev/null 2>&1 || true")
    sh(child, "sudo -n systemctl reset-failed astra-cycle10-cancel.service 2>/dev/null || true")

    # Network connections view: filter and delete a disposable saved profile.
    tui_open_child(child)
    child.send("4")
    child.send("l")
    tui_filter_list(child, "/", "Filter saved connections", "astra10tuiprofile")
    child.send("x")
    tui_wait_screen(child, "Delete connection profile", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    tui_quit(child)
    sh(child, "! nmcli -t -f NAME connection show | grep -qx astra10tuiprofile")

    # Package view: filter, hold, unhold, purge the disposable package.
    tui_open_child(child)
    child.send("3")
    tui_filter_list(child, "/", "Filter installed packages", "astra-cycle10-tuipkg")
    child.send("h")
    tui_wait_screen(child, "Hold package", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    tui_quit(child)
    sh(child, "apt-mark showhold | grep -qx astra-cycle10-tuipkg")

    tui_open_child(child)
    child.send("3")
    tui_filter_list(child, "/", "Filter installed packages", "astra-cycle10-tuipkg")
    child.send("H")
    tui_wait_screen(child, "Unhold package", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    tui_quit(child)
    if sh_rc(child, "apt-mark showhold | grep -qx astra-cycle10-tuipkg") == 0:
        fail("TUI unhold did not clear package hold")

    tui_open_child(child)
    child.send("3")
    tui_filter_list(child, "/", "Filter installed packages", "astra-cycle10-tuipkg")
    child.send("p")
    tui_wait_screen(child, "Purge package", timeout=step_timeout)
    child.send("y")
    tui_run_job_done(child)
    tui_quit(child)
    sh(child, "if dpkg-query -W -f='${Status}' astra-cycle10-tuipkg 2>/dev/null | grep -q 'install ok installed'; then false; fi")

    # Maintenance: configuration backup and completeness check.
    tui_open_child(child)
    child.send("8")
    for _ in range(5):
        child.send("\x1b[B")
        time.sleep(0.25)
        tui_pump(child, 0.05)
    child.send("\r")
    tui_run_job_done(child)
    tui_quit(child)
    sh(child, "sudo -n find /var/backups/astra/config -maxdepth 1 -type f -name 'astra-config-*.tar' | grep -q .")

    tui_open_child(child)
    child.send("8")
    for _ in range(6):
        child.send("\x1b[B")
        time.sleep(0.25)
        tui_pump(child, 0.05)
    child.send("\r")
    tui_run_job_done(child)
    tui_quit(child)

    # Cleanup disposable TUI fixtures.
    sh(child, "sudo -n systemctl stop astra-cycle10-cancel.service astra-cycle10-test.service >/dev/null 2>&1 || true")
    sh(child, "sudo -n systemctl reset-failed astra-cycle10-cancel.service astra-cycle10-test.service 2>/dev/null || true")
    sh(child, "sudo -n systemctl disable astra-cycle10-test.service >/dev/null 2>&1 || true")
    sh(child, "sudo -n rm -f /run/systemd/system/astra-cycle10-test.service /run/systemd/system/astra-cycle10-cancel.service")
    sh(child, "sudo -n rm -rf /run/systemd/system.control/astra-cycle10-test.service.d /run/systemd/system.control/astra-cycle10-cancel.service.d")
    sh(child, "sudo -n systemctl daemon-reload")
    sh(child, "sudo -n dpkg --purge astra-cycle10-tuipkg >/dev/null 2>&1 || true")
    sh(child, "rm -f /tmp/astra-cycle10-tuiproc /tmp/astra-cycle10-tuiproc.pid /tmp/astra10-tui-netdev /tmp/astra-cycle10-tuipkg.deb && rm -rf /tmp/astra-cycle10-tuipkg")
    sh(child, "stty rows 24 cols 80")
    sh(child, "echo ASTRA-TUI-SYSTEM-SAFETY: PASS")
    print(
        "installed-login: TUI process, service, network, package, background-job cancellation and recovery workflows passed",
        flush=True,
    )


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

            if backup_media_tests:
                run_backup_media_tests(child)
                send_line(child, "sudo -n poweroff")
                try:
                    child.expect(pexpect.EOF, timeout=max(step_timeout, 300))
                except pexpect.TIMEOUT:
                    child.close(force=True)
                    fail("guest did not power off after backup media tests")
                print("installed-login: backup-media-only PASS", flush=True)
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
            if system_management_tests:
                run_system_management_tests(child)
                run_tui_system_tests(child)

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
