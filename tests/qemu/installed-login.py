#!/usr/bin/env python3
"""Drive an installed Astra OS boot over a QEMU serial console.

Logs in with the credentials created by the unattended installer, runs
astra-selftest, opens the Control Center, checks that its Shell module hands
the real console to Bash (and gets it back on exit), then shuts down.

Usage: installed-login.py <transcript-file> -- <qemu command...>
"""
import os
import sys
import time

import pexpect

user = os.environ.get("LOGIN_USER", "astra")
password = os.environ.get("LOGIN_PASSWORD", "astra-test")
hostname = os.environ.get("LOGIN_HOSTNAME", "astra-test")
boot_timeout = float(os.environ.get("BOOT_TIMEOUT", "900"))
step_timeout = float(os.environ.get("STEP_TIMEOUT", "90"))
log_path = sys.argv[1]
assert sys.argv[2] == "--"
qemu_cmd = sys.argv[3:]
if not qemu_cmd:
    sys.exit("no QEMU command supplied")


def fail(message):
    print(f"installed-login: FAIL: {message}", flush=True)
    sys.exit(1)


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
    with open(log_path, "w", encoding="utf-8") as log:
        child.logfile_read = log
        try:
            child.expect(rf"{hostname} login:", timeout=boot_timeout)
            child.sendline(user)
            child.expect(r"Password:", timeout=step_timeout)
            child.sendline(password)
            child.expect(r"[$#] ", timeout=step_timeout)

            child.sendline("astra-ctl version")
            child.expect(r"Astra OS \d+\.\d+\.\d+", timeout=step_timeout)

            child.sendline("astra-selftest")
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
            child.expect(r"[$#] ", timeout=step_timeout)

            # First-boot marker is created by the installer; the unattended
            # validation path uses the same validators/health checks as the
            # interactive wizard and clears the marker on success.
            child.sendline("test -f /etc/astra/first-boot && echo ASTRA-FIRSTBOOT-MARKER")
            child.expect("ASTRA-FIRSTBOOT-MARKER", timeout=step_timeout)
            child.expect(r"[$#] ", timeout=step_timeout)
            child.sendline("sudo -n /usr/bin/astra-firstboot --check")
            child.expect(r"astra-firstboot .* ok", timeout=step_timeout)
            child.expect(r"[$#] ", timeout=step_timeout)
            child.sendline("sudo -n /usr/bin/astra-firstboot --unattended")
            child.expect(r"ASTRA-FIRSTBOOT: (PASS|FAIL)", timeout=max(step_timeout, 240))
            if child.match.group(1) == "FAIL":
                tail = child.before[-2000:] if child.before else ""
                log.write("\n--- firstboot failure context ---\n" + tail + "\n")
                log.flush()
                print(tail[-1500:], flush=True)
                child.close(force=True)
                fail("in-guest astra-firstboot --unattended reported FAIL")
            print("installed-login: first-boot validation passed and marker cleared", flush=True)
            child.expect(r"[$#] ", timeout=step_timeout)
            child.sendline("test ! -f /etc/astra/first-boot && echo ASTRA-FIRSTBOOT-CLEARED")
            child.expect("ASTRA-FIRSTBOOT-CLEARED", timeout=step_timeout)
            child.expect(r"[$#] ", timeout=step_timeout)

            # Real installed-system measurements through astra-bench.
            child.sendline("astra-bench")
            child.expect("ASTRA-BENCH: DONE", timeout=max(step_timeout, 180))
            for line in (child.before or "").splitlines():
                marker = "ASTRA-BENCH: metric "
                if marker in line:
                    print("installed-bench: " + line[line.index(marker) + len("ASTRA-BENCH: "):].strip(), flush=True)
            child.expect(r"[$#] ", timeout=step_timeout)

            # Interactive Control Center over the serial tty.
            child.sendline("astra-tui")
            child.expect("CONTROL CENTER", timeout=step_timeout)
            child.send("9")  # Shell module
            # The incremental terminal diff may split the title across cursor
            # movements, so wait for a substring that is always contiguous.
            child.expect("Bash shell", timeout=step_timeout)
            child.send("\r")
            child.expect("interactive Bash", timeout=step_timeout)
            child.expect(r"[$#] ", timeout=step_timeout)

            # Verify the shell is a real interactive Bash with job control:
            # start a background job with its own job-table entry, list it,
            # terminate it via its job spec, then run a command.
            child.sendline("sleep 20 &")
            child.expect(r"\[\d+\] \d+", timeout=step_timeout)
            child.expect(r"[$#] ", timeout=step_timeout)
            child.sendline("jobs")
            child.expect("sleep 20", timeout=step_timeout)
            child.sendline("kill %1")
            child.expect(r"[$#] ", timeout=step_timeout)

            child.sendline("echo $((6*7))")
            child.expect(r"\b42\b", timeout=step_timeout)
            child.sendline("exit")
            child.expect("CONTROL CENTER", timeout=step_timeout)
            child.send("q")
            child.expect(r"[$#] ", timeout=step_timeout)
            print("installed-login: TUI navigation, Bash shell hand-off and job control passed", flush=True)

            child.sendline(f"echo {password} | sudo -S poweroff")
            # The sudo prompt is printed to the same serial console.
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
