# Astra OS Performance Measurements

All numbers below are measured by `astra-bench` inside booted Astra OS systems
in the CI validation run for commit `870239d` (CI run 46). Nothing here is
estimated or hard-coded in the product; `astra-bench` reads `/proc`, `df`,
`dpkg-query`, `ps`, `systemctl` and times the real `astra-tui` binary.

## Measurement environment

- **Host**: GitHub Actions Ubuntu runner, x86_64; QEMU 10.2.1 package; KVM not
  used for these runs (`-accel tcg,thread=multi`, 2 vCPUs, 2048 MiB RAM).
- **amd64**: SeaBIOS (BIOS) and OVMF 2025.11 (UEFI); kernel
  `6.12.122+deb13-amd64`.
- **arm64**: QEMU `virt` with `-cpu cortex-a57` and AAVMF 2025.11
  non-Secure-Boot firmware (UEFI); kernel `6.12.122+deb13-arm64`.
- **Guest storage**: live ISO boot or 8 GiB virtio-blk installed disk.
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
  BIOS/UEFI wipe and free-space, and arm64 UEFI wipe and free-space).
- `idle_cpu_busy_pct` is a real one-second `/proc/stat` delta. The live sample
  is taken shortly after boot while services settle; the installed sample is
  taken after login, selftest and first-boot validation have finished.
- `uptime_ms` is `/proc/uptime` at benchmark start. On live systems this is
  close to boot-to-benchmark time; on installed systems it includes the time
  spent logging in, running `astra-selftest` and `astra-firstboot`, so it is
  not a pure boot-time metric. The kernel timestamps of the selftest marker in
  CI logs are the useful boot completion indicators (about 62–63 s for amd64
  live BIOS/UEFI and 42.6 s for arm64 live UEFI under TCG).
- `tui_check_ms` times an `astra-tui --check` process; `tui_selftest_ms` time
  a full headless render of all 9 modules through Ratatui `TestBackend`.
  Interactive frame latency is not measured separately; the TUI only redraws
  on input/timer ticks (500 ms on Overview, 1000 ms elsewhere, 100 ms during
  jobs) and refreshes dynamic `/proc` data at most every 2 s.
- Root filesystem `df` on the live medium reports the small writable overlay,
  not the SquashFS image; use the ISO size and package footprint for storage
  sizing.

## Measured results (commit `870239d`)

### Live ISO

| Metric | amd64 BIOS live | arm64 UEFI live |
|---|---:|---:|
| Memory used / total | 231,120 KiB / 2,018,940 KiB (11.4 %) | 147,892 KiB / 2,014,268 KiB (7.3 %) |
| Memory available | 1,787,820 KiB | 1,866,376 KiB |
| Uptime at benchmark start | 54,710 ms | 39,670 ms |
| Idle CPU busy (1 s sample) | 17.07 % | 1.94 % |
| Processes | 104 | 89 |
| Running systemd services | 13 | 13 |
| Enabled unit files | 39 | 39 |
| Failed systemd units | 0 | 0 |
| Installed packages | 330 | 328 |
| Package installed size | 1,354,200 KiB (1.29 GiB) | 1,728,380 KiB (1.65 GiB) |
| Root overlay used | 12,508 KiB | 12,496 KiB |
| `astra-tui` binary | 1,027,952 bytes (~0.98 MiB) | 988,184 bytes (~0.94 MiB) |
| `astra-tui --check` | 88 ms | 47 ms |
| `astra-tui --selftest-ui` | 7,375 ms | 5,370 ms |
| Selftest completion in CI log | ~62–63 s after boot | ~42.6 s after boot |

Top RSS processes on the live system: NetworkManager (~19 MiB),
systemd (~14 MiB), systemd-networkd (~11 MiB), systemd-udevd (~9.7 MiB),
systemd-journald (~9.4 MiB). On arm64 the ranking and sizes are equivalent
(NetworkManager ~18.9 MiB, systemd ~13.7 MiB, systemd-networkd ~11.2 MiB).

### Installed system (8 GiB target disk)

| Metric | amd64 BIOS wipe | amd64 UEFI wipe | amd64 BIOS free | amd64 UEFI free | arm64 UEFI wipe | arm64 UEFI free |
|---|---:|---:|---:|---:|---:|---:|
| Memory used | 216,916 KiB (10.7 %) | 235,924 KiB (11.7 %) | 228,552 KiB (11.3 %) | 233,804 KiB (11.6 %) | 144,748 KiB (7.2 %) | 149,800 KiB (7.4 %) |
| Idle CPU busy | 1.46 % | 1.93 % | 1.94 % | 1.93 % | 0.99 % | 2.42 % |
| Processes | 101 | 99 | 105 | 98 | 86 | 87 |
| Running services | 14 | 14 | 14 | 14 | 14 | 14 |
| Enabled unit files | 38 | 38 | 38 | 38 | 38 | 38 |
| Failed units | 0 | 0 | 0 | 0 | 0 | 0 |
| Packages | 330 | 330 | 330 | 330 | 328 | 328 |
| Package installed size | 1,354,200 KiB | 1,354,200 KiB | 1,354,200 KiB | 1,354,200 KiB | 1,728,380 KiB | 1,728,380 KiB |
| Root filesystem used | 1,567,472 KiB (20 %) | 1,568,340 KiB (21 %) | 1,566,964 KiB (27 %) | 1,567,708 KiB (32 %) | 2,071,284 KiB (28 %) | 2,070,656 KiB (42 %) |
| `astra-tui --check` | 26 ms | 24 ms | 23 ms | 25 ms | 18 ms | 22 ms |
| `astra-tui --selftest-ui` | 5,583 ms | 5,746 ms | 5,618 ms | 5,587 ms | 3,635 ms | 3,860 ms |

The free-space percentages differ because the test harness creates different
pre-existing partition layouts (smaller remaining free region in the arm64
free-space image); installed root usage itself is ~1.5 GiB (amd64) and
~2.0 GiB (arm64).

## Targets and assessment

Targets were set after the first measurements and are evaluated under the QEMU
TCG environment above:

| Target | Result | Status |
|---|---|---|
| Live memory used < 350 MiB in a 2 GiB VM | 226 MiB (amd64), 144 MiB (arm64) | Met |
| Installed memory used < 350 MiB in a 2 GiB VM | 212–230 MiB (amd64), 141–146 MiB (arm64) | Met |
| Settled idle CPU busy < 5 % (QEMU TCG) | 0.99–2.42 % | Met |
| No failed systemd units | 0 everywhere | Met |
| Processes <= 120 | 86–105 | Met |
| Package footprint <= 2 GiB | 1.29 GiB (amd64), 1.65 GiB (arm64; includes arm64 firmware/kernel) | Met |
| Installed root usage <= 2.5 GiB | 1.49–1.98 GiB | Met |
| `astra-tui --check` < 150 ms (QEMU TCG) | 18–88 ms | Met |
| `astra-tui` headless render of 9 modules < 10 s (QEMU TCG) | 3.6–7.4 s | Met |

## Optimizations already applied

- Explicit minimal package set (`--apt-recommends false`), no X11/Wayland.
- Periodic APT, man-db and dpkg timers disabled; NetworkManager-wait-online,
  e2scrub and ModemManager disabled/masked; `astra-loopback.service` replaces
  waiting on networking for loopback.
- journald capped at 64 MiB system / 32 MiB runtime; sysctl swappiness and
  cache pressure tuned.
- `astra-tui` release profile uses `opt-level = "s"`, thin LTO, one codegen
  unit and strip, producing a ~1 MiB binary; it uses no async runtime and only
  refreshes dynamic `/proc` data at most every 2 seconds.
- Package lists and APT caches removed from the image; SquashFS uses zstd.

## Identified optimization opportunities (next cycle)

- `systemd-networkd` is still running alongside NetworkManager (~11–12 MiB
  RSS, one extra running service, one process). Disabling `systemd-networkd`
  units in the Astra preset/hook and re-measuring is the next low-risk
  optimization.
- `systemd-analyze time` was not yet finished when the live benchmark ran
  (the autotest service starts before multi-user.target completes); a later
  boot benchmark can record full userspace activation time.
- Physical-hardware benchmarks (boot time, idle CPU, memory) remain required
  to complement the QEMU TCG results.

## Reproducing

```sh
astra-bench                      # inside any booted Astra OS (live or installed)
astra-bench --help
# On a CI host with a built ISO:
bash tests/qemu/benchmark.sh amd64 bios
bash tests/qemu/benchmark.sh arm64 uefi
```

The benchmark suite is also run on installed systems by
`tests/qemu/installed-login.py`; CI job logs contain the full set of
`ASTRA-BENCH:` lines.
