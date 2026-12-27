#!/usr/bin/env python3
"""Boot the installed Astra OS through its one-shot GRUB recovery entry.

GRUB selects the recovery menuentry (init=/bin/bash) via grub-reboot's
next_entry. This script verifies the resulting single-user recovery
environment over the serial console, writes a persistent marker on the root
filesystem for the following normal boot to verify, and powers off.
"""
import os
import sys

import pexpect

boot_timeout = float(os.environ.get("BOOT_TIMEOUT", "600"))
step_timeout = float(os.environ.get("STEP_TIMEOUT", "60"))
log_path = sys.argv[1]
assert sys.argv[2] == "--"
qemu_cmd = sys.argv[3:]
if not qemu_cmd:
    sys.exit("no QEMU command supplied")

PROMPT = r"(?:^|\n)[^\n]{0,120}[#$] "


def fail(message):
    print(f"grub-recovery-boot: FAIL: {message}", flush=True)
    sys.exit(1)


def send_and_expect(child, command, marker, timeout=step_timeout):
    child.send(command + "\r")
    child.expect(marker, timeout=timeout)
    child.expect(PROMPT, timeout=timeout)


def main():
    print(f"grub-recovery-boot: starting {qemu_cmd[0]} for GRUB recovery entry", flush=True)
    child = pexpect.spawn(
        qemu_cmd[0],
        qemu_cmd[1:],
        timeout=boot_timeout,
        encoding="utf-8",
        codec_errors="replace",
        echo=False,
    )
    with open(log_path, "w", encoding="utf-8") as log:
        child.logfile_read = log
        try:
            child.expect(PROMPT, timeout=boot_timeout)
            child.send("export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; stty -echo\r")
            child.expect(PROMPT, timeout=step_timeout)
            send_and_expect(
                child,
                "/bin/mountpoint -q /proc || /bin/mount -t proc proc /proc; test -r /proc/cmdline && echo RECOVERY-PROC-OK",
                "RECOVERY-PROC-OK",
            )
            send_and_expect(
                child,
                "test \"$(cat /proc/1/comm)\" = bash && echo RECOVERY-PID1-BASH",
                "RECOVERY-PID1-BASH",
            )
            send_and_expect(
                child,
                "grep -qE '(^| )init=/bin/bash( |$)' /proc/cmdline && grep -qE '(^| )root=UUID=' /proc/cmdline && ! grep -qE '(^| )quiet( |$)' /proc/cmdline && echo RECOVERY-CMDLINE-OK",
                "RECOVERY-CMDLINE-OK",
            )
            send_and_expect(
                child,
                "test \"$(findmnt -n -o FSTYPE /)\" = ext4 && findmnt -n -o OPTIONS / | grep -qE '^(rw|.*,rw)(,|$)' && echo RECOVERY-ROOT-RW",
                "RECOVERY-ROOT-RW",
            )
            send_and_expect(
                child,
                "ls /boot/vmlinuz-* >/dev/null 2>&1 && ls /boot/initrd.img-* >/dev/null 2>&1 && echo RECOVERY-BOOT-FILES-OK",
                "RECOVERY-BOOT-FILES-OK",
            )
            marker_command = (
                "printf 'ASTRA-RECOVERY-MARKER: booted=recovery\\n' > /root/astra-recovery-marker; "
                "printf 'kernel=%s\\n' \"$(uname -r)\" >> /root/astra-recovery-marker; "
                "printf 'cmdline=%s\\n' \"$(cat /proc/cmdline)\" >> /root/astra-recovery-marker; "
                "printf 'root_fstype=%s\\n' \"$(findmnt -n -o FSTYPE /)\" >> /root/astra-recovery-marker; "
                "printf 'root_options=%s\\n' \"$(findmnt -n -o OPTIONS /)\" >> /root/astra-recovery-marker; "
                "printf 'proc1=%s\\n' \"$(cat /proc/1/comm)\" >> /root/astra-recovery-marker; "
                "cat /root/astra-recovery-marker; echo RECOVERY-MARKER-WRITTEN"
            )
            send_and_expect(child, marker_command, "RECOVERY-MARKER-WRITTEN")
            # QEMU runs with -no-reboot, so a kernel reset exits the VM after
            # the marker has been written and synced to disk.
            child.send("sync; echo b > /proc/sysrq-trigger\r")
            try:
                child.expect(pexpect.EOF, timeout=max(step_timeout, 180))
            except pexpect.TIMEOUT:
                child.close(force=True)
                fail("recovery shell did not exit QEMU after sysrq reset trigger")
        except pexpect.TIMEOUT as exc:
            child.close(force=True)
            fail(f"timeout while waiting in recovery environment: {exc}")
        except pexpect.EOF as exc:
            child.close(force=True)
            fail(f"QEMU exited early in recovery environment: {exc}")
    print("grub-recovery-boot: PASS", flush=True)


if __name__ == "__main__":
    main()
