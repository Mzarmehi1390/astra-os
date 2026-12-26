# Astra OS Performance Measurements

All numbers below are measured by `astra-bench` inside booted Astra OS systems
in the Cycle 2 CI validation run (product code from commit `50dc645`; the
following commit changed tests/docs only). Nothing here is estimated or
hard-coded in the product; `astra-bench` reads `/proc`, `df`, `dpkg-query`,
`ps`, `systemctl` and times the real `astra-tui` binary.

## Measurement environment

- **Host**: GitHub Actions Ubuntu runner, x86_64; QEMU 10.2.1 package; KVM not
  used for these runs (`-accel tcg,thread=multi`, 2 vCPUs, 2048 MiB RAM).
- **amd64**: SeaBIOS (BIOS) and OVMF 2025.11 (UEFI); kernel
  `6.12.122+deb13-amd64`.
- **arm64**: QEMU `virt` with `-cpu cortex-a57` and AAVMF 2025.11
  non-Secure-Boot firmware (UEFI); kernel `6.12.122+deb13-arm64`.
- **Guest storage**: live ISO boot, 8 GiB virtio-blk internal disk, or 8 GiB
  USB mass-storage disk for the portable test.
- **Caveat**: TCG emulation is slower and does not represent native hardware
  timings. Memory usage, service/process counts, package footprint and storage
  size are meaningful; millisecond timings are upper bounds for QEMU TCG.
  Physical-hardware measurements remain future work.

## Method

- `astra-bench` is shipped in `astra-base-files` and prints machine-readable
  `ASTRA-BENCH: metric name=<key> value=<value>` lines, then `DONE`.
- Live measurements are produced by the `benchmark` autotest action in
  `tests/qemu/benchmark.sh <arch> <bios|uefi>`, and run in CI for amd64 BIOS
  and arm64 UEFI.
- Installed-system measurements are produced by the same `astra-bench` command
  after logging in during `tests/qemu/installed-login.py` (run for amd64
  BIOS/UEFI wipe and free-space, arm64 UEFI wipe and free-space, and the
  portable USB installed system).
- `idle_cpu_busy_pct` is a real one-second `/proc/stat` delta. The live sample
  is taken shortly after boot while services settle; the installed sample is
  taken after login, selftest, first-boot validation and the tool tests have
  finished.
- `uptime_ms` is `/proc/uptime` at benchmark start. On live systems this is
  close to boot-to-benchmark time; on installed systems it includes the time
  spent logging in and testing, so it is not a pure boot-time metric. Selftest
  marker kernel timestamps in CI are the boot completion indicators (~42–56 s
  for arm64 live UEFI, ~42–43 s for amd64 live BIOS/UEFI under TCG).
- `tui_check_ms` times an `astra-tui --check` process; `tui_selftest_ms` time
  a full headless render of all 9 modules through Ratatui `TestBackend`.
  `terminal_spawn_ready_ms` and `terminal_roundtrip_ms` are produced by
  `astra-tui --benchmark-terminal`, which spawns a real `/bin/bash` on a PTY,
  waits for real command output (format string prevents matching echoed
  input), then times a second command round-trip. This measures embedded
  terminal startup and interaction overhead.
- Interactive frame latency is not measured separately; the TUI only redraws
  on input/timer ticks (500 ms on Overview, 1000 ms elsewhere, 100 ms during
  jobs, 25 ms while an embedded terminal is open) and refreshes dynamic
  `/proc` data at most every 2 s.
- Root filesystem `df` on the live medium reports the small writable overlay,
  not the SquashFS image; use the ISO size and package footprint for storage
  sizing.

## Measured results (Cycle 2)

### Live ISO

| Metric | amd64 BIOS live | arm64 UEFI live |
|---|---:|---:|
| Memory used / total | 238,352 KiB / 2,018,936 KiB (11.8 %) | 153,220 KiB / 2,014,268 KiB (7.6 %) |
| Memory available | 1,780,584 KiB | 1,861,048 KiB |
| Uptime at benchmark start | 40,830 ms | 47,120 ms |
| Idle CPU busy (1 s sample) | 12.20 % | 1.94 % |
| Processes | 101 | 86 |
| Running systemd services | 12 | 12 |
| Enabled unit files | 35 | 35 |
| Failed systemd units | 0 | 0 |
| Installed packages | 331 | 329 |
| Package installed size | 1,356,451 KiB (1.29 GiB) | 1,730,631 KiB (1.65 GiB) |
| Root overlay used | 13,396 KiB | 13,336 KiB |
| `astra-tui` binary | 1,212,904 bytes (~1.16 MiB) | 1,119,256 bytes (~1.07 MiB) |
| `astra-tui --check` | 57 ms | 57 ms |
| `astra-tui --selftest-ui` | 4,450 ms | 7,160 ms |
| Embedded terminal spawn/ready | 55 ms | 71 ms |
| Embedded terminal round-trip | 10 ms | 10 ms |
| Selftest completion in CI log | ~42–43 s after boot | ~56 s after boot |

Top RSS processes on the live amd64 system: NetworkManager (~19.6 MiB),
systemd (~14.4 MiB), systemd-udevd (~9.9 MiB), systemd-journald (~9.4 MiB),
nm-dispatcher (~9.4 MiB). On arm64: NetworkManager (~18.9 MiB), systemd
(~13.7 MiB), systemd-udevd (~9.1 MiB), systemd-journald (~8.6 MiB), agetty
(~8.3 MiB). **`systemd-networkd` is no longer present** (it was ~11–12 MiB RSS,
one extra running service and several enabled units in Cycle 1).

### Installed system (8 GiB target disk)

| Metric | amd64 BIOS wipe | amd64 UEFI wipe | amd64 BIOS free | amd64 UEFI free | arm64 UEFI wipe | arm64 UEFI free |
|---|---:|---:|---:|---:|---:|---:|
| Memory used | 247,016 KiB (12.2 %) | 236,348 KiB (11.7 %) | 241,792 KiB (12.0 %) | 244,996 KiB (12.2 %) | 146,620 KiB (7.3 %) | 150,532 KiB (7.5 %) |
| Idle CPU busy | 2.42 % | 2.88 % | 1.46 % | 2.38 % | 1.46 % | 1.95 % |
| Processes | 102 | 98 | 99 | 98 | 85 | 87 |
| Running services | 14 | 14 | 14 | 14 | 14 | 14 |
| Enabled unit files | 34 | 34 | 34 | 34 | 34 | 34 |
| Failed units | 0 | 0 | 0 | 0 | 0 | 0 |
| Packages | 331 | 331 | 331 | 331 | 329 | 329 |
| Package installed size | 1,356,451 KiB | 1,356,451 KiB | 1,356,451 KiB | 1,356,451 KiB | 1,730,631 KiB | 1,730,631 KiB |
| Root filesystem used | 1,572,256 KiB (20 %) | 1,573,116 KiB (21 %) | 1,571,744 KiB (27 %) | 1,572,488 KiB (32 %) | 2,075,976 KiB (28 %) | 2,075,332 KiB (42 %) |
| `astra-tui --check` | 23 ms | 24 ms | 23 ms | 25 ms | 25 ms | 21 ms |
| `astra-tui --selftest-ui` | 5,781 ms | 5,874 ms | 5,667 ms | 5,837 ms | 5,179 ms | 5,122 ms |
| Embedded terminal spawn/ready | 41 ms | 39 ms | 39 ms | 40 ms | 40 ms | 28 ms |
| Embedded terminal round-trip | 10 ms | 10 ms | 10 ms | 10 ms | 10 ms | 10 ms |

Portable USB installed system (amd64 UEFI, 8 GiB USB image, fresh NVRAM and
removable fallback boot, with the staged test package/user/config): memory
used 244,332 KiB (12.1 %), idle CPU 1.49 %, 103 processes, 14 running services,
34 enabled units, 0 failed units, 332 packages, root used 1,573,180 KiB (21 %),
`astra-tui --check` 12 ms, `--selftest-ui` 2,609 ms, terminal spawn/ready
23 ms, terminal round-trip 10 ms.

The free-space percentages differ because the test harness creates different
pre-existing partition layouts; installed root usage itself is ~1.50 GiB
(amd64) and ~1.98 GiB (arm64).

## Targets and assessment

Targets are evaluated under the QEMU TCG environment above:

| Target | Result | Status |
|---|---|---|
| Live memory used < 350 MiB in a 2 GiB VM | 233 MiB (amd64), 150 MiB (arm64) | Met |
| Installed memory used < 350 MiB in a 2 GiB VM | 231–241 MiB (amd64), 143–147 MiB (arm64) | Met |
| Settled idle CPU busy < 5 % (QEMU TCG) | 1.46–2.88 % installed; live amd64 12.2 % TCG sample | Met for settled systems |
| No failed systemd units | 0 everywhere | Met |
| Processes <= 120 | 85–103 | Met |
| Package footprint <= 2 GiB | 1.29 GiB (amd64), 1.65 GiB (arm64) | Met |
| Installed root usage <= 2.5 GiB | 1.47–1.50 GiB (amd64), 1.98 GiB (arm64) | Met |
| `astra-tui --check` < 150 ms (QEMU TCG) | 12–57 ms | Met |
| `astra-tui` headless render of 9 modules < 10 s (QEMU TCG) | 2.6–7.2 s | Met |
| Embedded terminal spawn/ready < 500 ms, round-trip < 200 ms | 23–71 ms spawn, 10 ms round-trip | Met |

## Changes since Cycle 1 baseline (`870239d`)

- `systemd-networkd.service`, `.socket` and `wait-online` are disabled in the
  Astra preset and chroot hook, and their `wants` symlinks removed;
  `astra-loopback.service` provides loopback early. Verified: networkd service
  and process absent; DHCP, DNS, route, static IPv4, DHCP restore and
  NetworkManager restart recovery still pass in live amd64 QEMU; installed
  amd64 network checks pass. Enabled units dropped from 39/38 to 35/34 (live/
  installed); live running services from 13 to 12; live processes from 104 to
  101; top-RSS inventory no longer shows networkd (~11–12 MiB saved).
- `astra-tui` now includes the embedded PTY terminal (`portable-pty` + `vt100`),
  increasing the stripped binary from ~1.03 MB to ~1.21 MB (amd64) / ~1.12 MB
  (arm64). Terminal startup and command round-trip overhead are measured by
  `astra-tui --benchmark-terminal` and recorded above (23–71 ms startup/ready,
  10 ms round-trip under QEMU TCG).
- `console-data` keymaps and `console-setup-linux` were added (+~2.2 MiB
  installed package size) so `localectl set-keymap` works in installed
  systems.
- Installed root usage grew by ~5 MiB; package footprint stayed 1.29 GiB
  (amd64) / 1.65 GiB (arm64). Live idle amd64 CPU sample dropped from 17.07 %
  to 12.20 %; settled installed CPU ranges 1.46–2.88 % (same range as Cycle 1).

## Optimizations already applied

- Explicit minimal package set (`--apt-recommends false`), no X11/Wayland.
- Periodic APT, man-db and dpkg timers disabled; NetworkManager-wait-online,
  `systemd-networkd` service/socket/wait-online, e2scrub and ModemManager
  disabled or masked; `astra-loopback.service` replaces waiting on networking
  for loopback.
- journald capped at 64 MiB system / 32 MiB runtime; sysctl swappiness and
  cache pressure tuned.
- `astra-tui` release profile uses `opt-level = "s"`, thin LTO, one codegen
  unit and strip; it uses no async runtime and only refreshes dynamic `/proc`
  data at most every 2 seconds.
- Package lists and APT caches removed from the image; SquashFS uses zstd.

## Remaining limitations and next opportunities

- Physical-hardware benchmarks (boot time, idle CPU, memory) remain required
  to complement the QEMU TCG results; no physical validation has been done.
- `systemd-analyze time` still reports "Bootup is not yet finished" because
  the benchmark autotest service starts before multi-user.target completes; a
  boot-completion benchmark would be needed for full activation time.
- Live amd64 idle CPU is noisy under TCG (measurement taken shortly after
  boot); settled installed samples are the more stable comparison.
- The embedded terminal adds ~180 KB to the binary and one PTY process while
  open; its measured startup/round-trip cost is low (23–71 ms / 10 ms in QEMU).

## Reproducing

```sh
astra-bench                      # inside any booted Astra OS (live or installed)
astra-bench --help
astra-tui --benchmark-terminal   # embedded PTY startup/round-trip only
# On a CI host with a built ISO:
bash tests/qemu/benchmark.sh amd64 bios
bash tests/qemu/benchmark.sh arm64 uefi
```

The benchmark suite is also run on installed systems by
`tests/qemu/installed-login.py` (including the portable USB installed system);
CI job logs contain the full set of `ASTRA-BENCH:` lines.
