# Astra OS Performance Measurements

All numbers below are measured by `astra-bench` inside booted Astra OS systems
in the Cycle 3 CI validation run (product code at commit `5db2956`,
test/doc-only fixes followed; no performance-affecting code changed after it).
Nothing is estimated or hard-coded in the product; `astra-bench` reads `/proc`,
`df`, `dpkg-query`, `ps`, `systemctl` and times the real `astra-tui` binary.

## Measurement environment (standardized)

- **Host**: GitHub Actions Ubuntu runner, x86_64; QEMU 10.2.1 package;
  `-accel tcg,thread=multi`, `-cpu max` (amd64) / `virt -cpu cortex-a57`
  (arm64), 2 vCPUs, 2048 MiB RAM.
- **Firmware**: amd64 SeaBIOS (BIOS) and OVMF 2025.11 (UEFI; Secure Boot off
  for standard runs; OVMF secboot + Microsoft-keyed NVRAM for Secure Boot runs);
  arm64 AAVMF 2025.11 non-Secure-Boot (UEFI).
- **Kernel**: `6.12.122+deb13-amd64` / `6.12.122+deb13-arm64`.
- **Guest storage**: live ISO boot, 8 GiB virtio-blk installed disk, or 8 GiB
  USB mass-storage disk for portable tests.
- **Caveat**: QEMU TCG is slower and does not represent physical hardware
  timings. Memory, process/service counts, package footprint and storage are
  meaningful; millisecond timings are upper bounds for QEMU TCG. **No physical
  hardware measurements exist yet** (see `HARDWARE-TESTING.md`).

## Methodology

- `astra-bench` prints machine-readable `ASTRA-BENCH: metric name=... value=...`
  lines and `DONE`; `tests/qemu/benchmark.sh` fails if any required metric
  line or new standardized metric is missing.
- **Idle CPU** (standardized after Cycle 2's unstable single 12.2 % sample):
  1 second warm-up, then **5 independent 1-second `/proc/stat` samples**. The
  legacy `idle_cpu_busy_pct` is the **median**, with `idle_cpu_busy_min_pct`,
  `idle_cpu_busy_max_pct`, `idle_cpu_samples=5`,
  `idle_cpu_sample_interval_ms=1000` and `idle_cpu_warmup_ms=1000`. This shows
  why one sample was misleading: live early-boot spikes appear in the max
  while settled installed systems are stable around 1.46 %.
- **Idle RAM**: `MemTotal - MemAvailable` at benchmark start.
  **Active RAM** (`active_mem_used_kib`): peak memory used while a real
  `astra-tui --selftest-ui` process renders all 9 modules, sampled via
  `MemAvailable` while the UI process runs.
- **Boot time**: `boot_time_ms` from `systemd-analyze time` when bootup has
  completed (installed systems: ~22–34 s under QEMU TCG). Live benchmark runs
  inside `astra-autotest.service` before `multi-user.target` finishes, so live
  `boot_time_ms` is 0 by design; live boot-to-selftest marker timestamps in CI
  are used instead (~52–54 s amd64, ~56 s arm64 under TCG).
- **TUI/terminal**: `tui_check_ms` times `astra-tui --check`;
  `tui_selftest_ms` times the headless render of all 9 modules;
  `terminal_spawn_ready_ms` and `terminal_roundtrip_ms` come from
  `astra-tui --benchmark-terminal` (real PTY Bash, format-string marker so
  echoed input is not matched, then a second command round-trip).
- Root `df` on the live medium is the small writable overlay, not SquashFS;
  use package footprint/ISO size for storage sizing.
- Results are collected for live amd64/arm64, installed amd64 BIOS/UEFI
  wipe/free, installed arm64 UEFI wipe/free, and the portable USB installed
  system. QEMU results are kept separate from physical-hardware results.

## Measured results (Cycle 3)

### Live ISO

| Metric | amd64 BIOS live | arm64 UEFI live |
|---|---:|---:|
| Memory used / total | 231,116 KiB / 2,018,936 KiB (11.4 %) | 147,312 KiB / 2,014,268 KiB (7.3 %) |
| Idle CPU median (5 samples) | 2.94 % | 2.43 % |
| Idle CPU min–max | 1.47–10.45 % | 1.46–10.78 % |
| Boot time (`boot_time_ms`, see note) | 0 (autotest before boot complete) | 0 (same) |
| Processes | 93 | 84 |
| Running systemd services | 12 | 12 |
| Enabled unit files | 35 | 35 |
| Failed units | 0 | 0 |
| Installed packages | 337 | 329 |
| Package installed size | 1,370,109 KiB (1.31 GiB) | 1,730,631 KiB (1.65 GiB) |
| Root overlay used | 13,464 KiB | 13,336 KiB |
| `astra-tui` binary | 1,212,904 bytes (~1.16 MiB) | 1,119,256 bytes (~1.07 MiB) |
| `astra-tui --check` | 62 ms | 52 ms |
| `astra-tui --selftest-ui` | 6,146 ms | 8,253 ms |
| Active memory during TUI render | 234,704 KiB | 151,732 KiB |
| Embedded terminal spawn/ready | 58 ms | 62 ms |
| Embedded terminal round-trip | 10 ms | 10 ms |
| Live selftest marker timestamp in CI | ~53–54 s | ~56 s |

Top RSS (live amd64): NetworkManager ~19.8 MiB, systemd ~14.4 MiB,
systemd-udevd ~9.9 MiB, systemd-journald ~9.2 MiB, systemd-logind ~8.5 MiB.
arm64: NetworkManager ~18.9 MiB, systemd ~13.6 MiB, systemd-udevd ~9.6 MiB,
systemd-journald ~8.6 MiB, systemd-logind ~7.8 MiB. `systemd-networkd` is
absent (removed in Cycle 2; ~11–12 MiB saved).

### Installed systems (8 GiB target disk)

| Metric | amd64 BIOS wipe | amd64 UEFI wipe | amd64 BIOS free | amd64 UEFI free | arm64 UEFI wipe | arm64 UEFI free |
|---|---:|---:|---:|---:|---:|---:|
| Memory used | 241,196 KiB (11.9 %) | 248,784 KiB (12.4 %) | 245,216 KiB (12.1 %) | 235,068 KiB (11.7 %) | 144,232 KiB (7.2 %) | 149,252 KiB (7.4 %) |
| Boot time (`boot_time_ms`) | 30,168 ms | 33,838 ms | 24,488 ms | 30,453 ms | 23,438 ms | 23,468 ms |
| Idle CPU median | 1.46 % | 1.46 % | 1.46 % | 1.46 % | 1.94 % | 1.46 % |
| Idle CPU min–max | 1.46–1.94 % | 0.98–1.47 % | 0.98–1.94 % | 1.46–1.94 % | 0.98–2.42 % | 1.46–1.94 % |
| Processes | 101 | 98 | 100 | 98 | 86 | 87 |
| Running services | 14 | 14 | 14 | 14 | 14 | 14 |
| Enabled unit files | 34 | 34 | 34 | 34 | 34 | 34 |
| Failed units | 0 | 0 | 0 | 0 | 0 | 0 |
| Packages | 337 | 337 | 337 | 337 | 329 | 329 |
| Package installed size | 1,370,109 KiB | 1,370,109 KiB | 1,370,109 KiB | 1,370,109 KiB | 1,730,631 KiB | 1,730,631 KiB |
| Root filesystem used | 1,586,132 KiB (20 %) | 1,587,012 KiB (22 %) | 1,585,632 KiB (27 %) | 1,586,384 KiB (32 %) | 2,076,020 KiB (28 %) | 2,075,360 KiB (42 %) |
| `astra-tui --check` | 24 ms | 23 ms | 23 ms | 25 ms | 23 ms | 26 ms |
| `astra-tui --selftest-ui` | 5,686 ms | 5,671 ms | 6,027 ms | 5,957 ms | 6,204 ms | 6,307 ms |
| Active memory during TUI render | 241,456 KiB | 248,784 KiB | 245,412 KiB | 237,464 KiB | 144,668 KiB | 149,252 KiB |
| Embedded terminal spawn/ready | 30 ms | 39 ms | 44 ms | 40 ms | 39 ms | 40 ms |
| Embedded terminal round-trip | 10 ms | 10 ms | 10 ms | 10 ms | 10 ms | 10 ms |

Secure Boot installed amd64 sample (OVMF secboot, fresh MS vars, fallback
signed chain): memory 245,616 KiB (12.7 %), boot time 22,100 ms, idle median
0.99 % (0.50–1.94 %), 113 processes, 337 packages, `astra-tui --check` 19 ms,
`--selftest-ui` 3,173 ms, active memory 246,412 KiB, terminal spawn/ready
23 ms, round-trip 10 ms.

### Changes vs Cycle 2 and interpretation

- **Live idle CPU**: The earlier 12.20 % amd64 value was a single early-boot
  sample with a startup spike. With warm-up + 5 samples, live medians are
  2.94 % (amd64) and 2.43 % (arm64), with maxima ~10.5–10.8 % from early-boot
  activity; this is consistent across architectures and is not an amd64/arm64
  architectural gap. Settled installed medians are 1.46–1.94 % everywhere.
- **Boot time**: installed systems now report real userspace boot time
  (22–34 s under QEMU TCG; includes firmware/loader/kernel/userspace as
  reported by systemd-analyze). No physical boot times exist yet.
- **Footprint**: adding Debian signed Secure Boot packages (`shim-signed`,
  `grub-efi-amd64-signed` and dependencies) increased amd64 installed package
  count 331→337 and package size ~1,356,451→1,370,109 KiB (+~13.4 MiB);
  installed root used grew ~14 MiB. arm64 footprint unchanged (unsigned chain,
  329 packages, 1.65 GiB).
- **Services/units** unchanged from Cycle 2: 34 installed enabled units, 12
  live running services, 0 failed units, no networkd.
- **TUI/terminal**: binary ~1.21 MB amd64 / 1.12 MB arm64; startup/round-trip
  remain 23–62 ms / 10 ms; active memory while rendering the TUI is measured
  and close to idle memory (+0–13 MiB).

## Targets and assessment (QEMU TCG)

| Target | Result | Status |
|---|---|---|
| Live memory used < 350 MiB in 2 GiB VM | 226 MiB (amd64), 144 MiB (arm64) | Met |
| Installed memory used < 350 MiB | 230–243 MiB (amd64), 141–146 MiB (arm64) | Met |
| Settled installed idle CPU median < 5 % | 1.46–1.94 % | Met |
| No failed systemd units | 0 everywhere | Met |
| Processes <= 120 | 84–113 | Met |
| Package footprint <= 2 GiB | 1.31 GiB (amd64), 1.65 GiB (arm64) | Met |
| Installed root usage <= 2.5 GiB | 1.51–1.52 GiB (amd64), 1.98 GiB (arm64) | Met |
| `astra-tui --check` < 150 ms (QEMU TCG) | 19–62 ms | Met |
| Headless render of 9 modules < 10 s (QEMU TCG) | 3.2–8.3 s | Met |
| Embedded terminal spawn < 500 ms, round-trip < 200 ms | 23–62 ms, 10 ms | Met |
| Installed boot time reported (QEMU TCG) | 22–34 s | Measured (no target) |

## Remaining limitations / next steps

- Physical-hardware benchmarks (boot time, idle CPU, memory, Wi-Fi/network)
  remain required; use `docs/HARDWARE-TESTING.md` and `astra-ctl hwinfo`.
- QEMU TCG timings are not native; KVM results would be lower.
- Live `boot_time_ms` remains 0 because live autotest runs before
  multi-user.target completion; a separate boot-completion probe could be
  added later without blocking the autotest service.
- `systemd-analyze` live reports "Bootup is not yet finished" for the same
  reason; installed systems report real values.

## Reproducing

```sh
astra-bench                      # inside any booted Astra OS (live or installed)
astra-bench --help
astra-tui --benchmark-terminal   # embedded PTY startup/round-trip only
# CI host with built ISO:
bash tests/qemu/benchmark.sh amd64 bios
bash tests/qemu/benchmark.sh arm64 uefi
```

Installed-system benchmarks also run inside `tests/qemu/installed-login.py`
(including portable and Secure Boot runs); CI job logs contain all
`ASTRA-BENCH:` lines.
