# Astra OS Performance Measurements

The Cycle 4 tables below are measured by `astra-bench` inside booted Astra OS
systems in the Cycle 4 CI validation run for product-code commit `1aaac4f`
(follow-up documentation commits changed no benchmark-affecting code); Cycle 7
measurements were recorded in the CI validation run for product-code commit
`4e844b6` (a follow-up documentation commit changed no benchmark-affecting
code). Cycle 8 measurements were recorded in the green Cycle 8 CI validation
run for product-code commit `c4d220c`; Cycle 9 re-measured the same unchanged
package set and binaries in the Cycle 9 validation run for commit `6815dcb`;
Cycle 10 re-measured the same package set, enabled units and changed `astra-tui`
binary in the Cycle 10 validation run for commit `2a12872`; Cycle 11 adds an
explicit `openssl` package-list entry (already present as a dependency, so the
package count stayed at 363 amd64 / 361 arm64) and changes `astra-tui` job
cancellation code, measured in the green Cycle 11 validation run for commit
`972433a` (see "Cycle 11 measured results" below and "Cycle 10 measured
results" for the previous baseline). Nothing is estimated or hard-coded in
the product; `astra-bench` reads `/proc`,
`df`, `dpkg-query`, `ps`, `systemctl` and times the real `astra-tui` binary.

## Cycle 11 changes

Cycle 11 adds **no daemon, no timer, no enabled service unit and no background
poller**. The changes are:

- Package list: `openssl` is added explicitly to the common package list so
  encrypted backup archives can use mature AES-256-CBC/PBKDF2 encryption
  without new Rust/Go tooling. The Cycle 11 benchmark measured the same
  package counts as Cycle 10 (363 amd64 / 361 arm64) because `openssl` was
  already present as a dependency; installed `dpkg` size was 1,452,713 KiB
  amd64 / 1,831,053 KiB arm64 (+22 KiB / +27 KiB vs the Cycle 10 measured
  baseline, small package-size/version variance). Enabled units remained 36
  installed / 37 live, running services remained 13 installed / 12 live and
  failed units remained 0; there is no new service unit, timer or daemon.
- `astra-tui/src/jobs.rs` keeps the existing background-job architecture and
  changes cancellation to a single watcher that probes the process group with
  `kill(-pid, 0)` after SIGTERM and sends SIGKILL only when a group member
  remains (grandchildren that outlive the direct child). The binary size and
  startup/render/terminal timings were re-measured by the same benchmark jobs.
- `system-lib.sh` adds shell helpers for backup encryption/manifest/destination
  validation and duration normalization; they run only on demand from
  `astra-ctl` and add no boot-path work. `storage-lib.sh` and the installer add
  bounded partition-table convergence (`partprobe`/targeted `partx`/`udevadm
  settle --timeout`) and retry logic, which affects only storage/install
  operations, not idle boot or runtime services.
- `astra-boot-repair` adds explicit failure/cleanup markers and deactivates a
  VG auto-activated on top of a LUKS mapping it opened before closing that
  mapping; `astra-autotest` adds test-only actions; neither adds
  shipped-system runtime processes. The new QEMU jobs (arm64 installer failure
  matrix, arm64 GRUB recovery entry, separate-media encrypted backup, negative
  boot-repair) run only in CI on disposable disks.

### Cycle 11 measured results

Measured by `astra-bench` inside the installed Cycle 11 CI QEMU systems
(amd64 BIOS/UEFI and arm64 UEFI, 2 vCPUs, 2048 MiB, TCG) in the green Cycle 11
validation run for commit `972433a` (run
https://github.com/Mzarmehi1390/astra-os/actions/runs/52857981687); the live
benchmark jobs passed separately. Package counts, enabled-unit counts and
running-service counts are unchanged from Cycle 10; `astra-tui` cancellation
code changed the amd64 binary by -176 B and arm64 binary size was unchanged:

| Metric | Cycle 10 baseline | Cycle 11 measured |
|---|---:|---:|
| amd64 installed packages / `dpkg` size | 363 / 1,452,691 KiB | 363 / 1,452,713 KiB |
| arm64 installed packages / `dpkg` size | 361 / 1,831,026 KiB | 361 / 1,831,053 KiB |
| amd64 installed root used | 1,676,168–1,677,540 KiB | 1,676,260–1,677,596 KiB |
| arm64 installed root used | 2,186,380–2,187,016 KiB | 2,186,480–2,187,132 KiB |
| amd64 installed memory used | 243,988–254,020 KiB (12.1–12.6 %) | 230,896–250,008 KiB (11.5–12.4 %) |
| arm64 installed memory used | 160,492–162,184 KiB (8.0–8.1 %) | 154,092–165,596 KiB (7.7–8.2 %) |
| amd64 installed idle CPU median | 0.99–1.47 % (0.98–2.43 %, 5 samples) | 0.99–1.47 % (0.98–1.94 %, 5 samples) |
| arm64 installed idle CPU median | 1.94 % (0.98–5.37 %, 5 samples) | 1.47–1.94 % (1.46–3.94 %, 5 samples) |
| Running services (installed / live) | 13 / 12 | 13 / 12 both |
| Enabled units (installed / live) / failed units | 36 / 37 / 0 | 36 / 37 / 0 both |
| Installed processes (amd64 / arm64) | not tabulated | 101–106 / 90 |
| `astra-tui` binary (amd64 / arm64) | 1,338,816 B / 1,250,328 B | 1,338,640 B / 1,250,328 B |
| `astra-tui --check` (installed amd64 / arm64) | 17–19 ms / 23 ms | 16 ms / 22–24 ms (live 76 / 56 ms) |
| Headless render selftest (installed amd64 / arm64) | 4.1–4.3 s / 5.9–6.0 s | 4,282–4,369 ms / 6,922–7,196 ms (live 8,576 / 8,735 ms) |
| Terminal spawn / round-trip (amd64 / arm64) | 24–34 / 10 ms, 30–39 / 10 ms | 23–24 / 10 ms, 38–44 / 10 ms (live 70 / 10 ms, 64 / 10 ms) |
| Installed boot time (QEMU TCG, amd64 / arm64) | 23.4–25.5 s / 26.5–26.7 s | 24.7–26.5 s / 24.7–29.2 s (host TCG variance) |

Package counts, running-service counts, enabled-unit counts and failed-unit
state are unchanged: the explicit `openssl` entry was already satisfied by the
dependency set, and Cycle 11 adds no package count, daemon, timer or enabled
unit. The small `dpkg` installed-size deltas (+22 KiB amd64, +27 KiB arm64) and
root-used deltas are within package/image measurement variance; the `astra-tui`
amd64 binary decreased by 176 B while arm64 size was unchanged. Installed
memory, idle CPU, boot time and TUI/terminal timings remain within the Cycle 10
TCG band and all performance targets; no performance constraint was weakened.
Live benchmarks also passed on both architectures this run: amd64 live memory
235,508 KiB (11.7 %), idle median 2.44 % (1.94–13.79 %), 103 processes,
12 running services, 37 enabled units, 0 failed, 363 packages, `astra-tui
--check` 76 ms, headless render 8,576 ms, terminal spawn 70 ms / round-trip
10 ms; arm64 live memory 153,563 KiB (7.6 %), idle median 1.47 % (1.46–11.22
%), 85 processes, 12 running services, 37 enabled units, 0 failed, 361
packages, `astra-tui --check` 56 ms, headless render 8,735 ms, terminal spawn
64 ms / round-trip 10 ms (live boot time remains `incomplete`/`unavailable`
as expected).

### Cycle 10 changes

Cycle 10 adds **no package, no daemon, no timer, no enabled service unit and no
new runtime dependency**. It adds shell command code in
`/usr/lib/astra/system-lib.sh` (loaded only when `astra-ctl` runs) and new
Control Center TUI views/workflows in the existing Rust binary:

- Package counts remain 363 (amd64) / 361 (arm64); enabled units remain 36
  installed / 37 live, including the existing oneshot
  `astra-raid-assemble.service`. Running services and failed-unit state are
  unchanged.
- No background poller was added. Process, service, package and network data
  are collected only on module entry or explicit `r` refresh; Overview keeps
  its cheap 2-second `/proc`-only refresh. Process listing uses one `ps`
  invocation per refresh; network profile actions run one `nmcli` invocation
  per operation; diagnostics run on demand. TUI background jobs stream output
  into a bounded 2000-line buffer and cancellation threads live at most 2
  seconds.
- The `astra-tui` binary grows because of the new process/service/network/
  package/recovery workflows and job-cancellation support; startup, render and
  terminal timings are re-measured by the Cycle 10 validation run (see
  "Cycle 10 measured results" below). Memory, idle CPU, boot duration and
  service/unit counts are re-measured in the same run with the existing
  benchmark jobs.
- `astra-ctl` process/service/network/package/config commands are on-demand
  administrative tools: no resident process, no timer and no boot-path work is
  added. Configuration/network backup archives are written only when requested.

### Cycle 10 measured results

Measured by `astra-bench` inside the installed Cycle 10 CI QEMU systems
(amd64 BIOS/UEFI and arm64 UEFI, 2 vCPUs, 2048 MiB, TCG) in the validation run
for commit `2a12872` (run
https://github.com/Mzarmehi1390/astra-os/actions/runs/52788243410); the live
benchmark jobs passed separately. Package, unit and service-envelope values are
unchanged from Cycle 9; the `astra-tui` binary grew because of the new process,
service, network, package and recovery workflows:

| Metric | Cycle 9 baseline | Cycle 10 measured |
|---|---:|---:|
| amd64 installed packages / `dpkg` size | 363 / 1,452,691 KiB | 363 / 1,452,691 KiB |
| arm64 installed packages / `dpkg` size | 361 / 1,831,026 KiB | 361 / 1,831,026 KiB |
| amd64 installed root used | 1,676,504 KiB | 1,676,168–1,677,540 KiB |
| arm64 installed root used | 2,186,852 KiB | 2,186,380–2,187,016 KiB |
| amd64 installed memory used | 238,196 KiB (11.8 %) | 243,988–254,020 KiB (12.1–12.6 %) |
| arm64 installed memory used | 169,212 KiB (8.4 %) | 160,492–162,184 KiB (8.0–8.1 %) |
| amd64 installed idle CPU median | 1.47 % (0.98–6.73 %) | 0.99–1.47 % (0.98–2.43 %, 5 samples) |
| arm64 installed idle CPU median | 1.46 % (0.98–1.47 %) | 1.94 % (0.98–5.37 %, 5 samples) |
| Running services (installed) | 13 amd64 / 14 arm64 | 13 both |
| Enabled units (installed) / failed units | 36 / 0 | 36 / 0 both |
| `astra-tui` binary (amd64 / arm64) | 1,262,688 B / 1,184,792 B | 1,338,816 B / 1,250,328 B |
| `astra-tui --check` (amd64 / arm64) | 26 ms / 13 ms | 17–19 ms / 23 ms |
| Headless render selftest (amd64 / arm64) | 6.6 s / 3.2 s | 4.1–4.3 s / 5.9–6.0 s |
| Terminal spawn / round-trip (amd64 / arm64) | 42 / 10 ms, 22 / 10 ms | 24–34 / 10 ms, 30–39 / 10 ms |
| Installed boot time (QEMU TCG, amd64 / arm64) | 32.7 s / 17.1 s | 23.4–25.5 s / 26.5–26.7 s (host TCG variance) |

Package counts, `dpkg` footprint, enabled units, running services and failed
state are unchanged: Cycle 10 adds no package, daemon, timer or enabled unit.
The `astra-tui` binary increase (+76,128 B amd64, +65,536 B arm64) is code-only
Rust data for the new views and job cancellation; startup, render and terminal
timings remain within their targets and host TCG variance, idle CPU stays in
the settled band and no performance constraint was weakened. The arm64 live
benchmark also passed (`boot_time_status=incomplete`/`unavailable` as expected
for the live medium; 361 packages, 37 live enabled units, 12 running services,
0 failed).

## Cycle 9 changes

Cycle 9 adds **no package, no daemon, no timer, no enabled service unit and no
Rust/product-binary change**. The changes are shell hardening in
`astra-boot-repair`/`astra-autotest` and QEMU test/validation expansion:

- Common/architecture package lists are unchanged from Cycle 8: 363 packages
  amd64 / 361 packages arm64; installed `dpkg` size, root usage, idle CPU,
  running services and enabled-unit counts (36 installed / 37 live, including
  the existing oneshot `astra-raid-assemble.service`) measured in the Cycle 9
  validation run match Cycle 8 because no payload package, unit or binary
  changed (see "Cycle 9 measured results" below).
- No new daemon or timer: `astra-raid-assemble.service` remains the only
  enabled storage boot unit and still exits immediately unless the managed
  `/etc/mdadm/mdadm.conf` block exists. `astra-boot-repair` runs only from the
  live medium/repair session; its added backup copies and trap logging execute
  only during an explicit repair. `astra-autotest` changes are test-ISO-only
  actions and do not run on production media (`astra.autotest=auto` absent).
- `astra-tui` is unchanged in Cycle 9; TUI startup/headless-render timings and
  binary size are unchanged from the Cycle 8 measurement. No new Rust crates,
  Python packages, or system tools were added. Encryption boot overhead is
  unchanged (same initramfs/cryptsetup paths and one passphrase prompt); RAID
  boot overhead is unchanged (same oneshot shell assembler, no new scans
  beyond the existing managed-block check).
- Test additions (arm64 storage/RAID/boot-repair/Secure-Boot-encrypted jobs,
  expanded installer matrix, TUI workflow and boot-repair stress actions) run
  only in CI on disposable disks; they do not affect the shipped image or
  installed-system runtime. The storage/RAID tests continue to assert that
  LVM/RAID/XFS monitoring units are inactive and disabled at boot.
- The measured Cycle 8 table below remains the full baseline; Cycle 9 changes
  no installed package, enabled unit or `astra-tui` binary and the Cycle 9 CI
  benchmark jobs (`qemu-boot-amd64`, `qemu-install-amd64`, `qemu-arm64`, see
  [TESTING.md](TESTING.md)) validated the same standardized metrics, invariant
  package/service counts and the additional installed-system samples recorded
  in "Cycle 9 measured results" below. Cycle 9 therefore preserves the package,
  disk-footprint, memory, idle-CPU, boot-service, encryption-boot and
  TUI-startup envelope; no performance claim is made for physical hardware or
  TPM2 unlock (not implemented).

### Cycle 9 measured results

Measured by `astra-bench` inside the installed Cycle 9 CI QEMU systems
(amd64/arm64, 2 vCPUs, 2048 MiB, TCG) in the validation run for commit
`6815dcb` (run
https://github.com/Mzarmehi1390/astra-os/actions/runs/52637865229); installed
samples are whole-disk amd64 BIOS and arm64 UEFI boots, with the live-system
benchmark job passing separately. Package, unit and `astra-tui` payloads are
identical to Cycle 8, so only the Cycle 9 samples are listed next to the
Cycle 8 baseline:

| Metric | Cycle 8 baseline | Cycle 9 measured |
|---|---:|---:|
| amd64 installed packages / `dpkg` size | 363 / 1,452,691 KiB | 363 / 1,452,691 KiB |
| arm64 installed packages / `dpkg` size | 361 / 1,831,026 KiB | 361 / 1,831,026 KiB |
| amd64 installed root used | 1,676,016–1,677,380 KiB | 1,676,504 KiB |
| arm64 installed root used | 2,186,240–2,186,872 KiB | 2,186,852 KiB |
| amd64 installed memory used | 241,520–258,604 KiB (12.0–12.8 %) | 238,196 KiB (11.8 %) |
| arm64 installed memory used | 154,252–154,772 KiB (7.7 %) | 169,212 KiB (8.4 %) (TCG/page-cache run variance) |
| amd64 installed idle CPU median | 0.98–1.47 % | 1.47 % (0.98–6.73 %, 5 samples) |
| arm64 installed idle CPU median | 1.46–1.93 % | 1.46 % (0.98–1.47 %, 5 samples) |
| Running services (installed) | 13–14 | 13 amd64 / 14 arm64 |
| Enabled units (installed) / failed units | 36 / 0 | 36 / 0 both |
| `astra-tui` binary (amd64 / arm64) | 1,262,688 B / 1,184,792 B | 1,262,688 B / 1,184,792 B |
| `astra-tui --check` (amd64 / arm64) | 12–22 ms / 21–25 ms | 26 ms / 13 ms |
| Headless render selftest (amd64 / arm64) | 3.2–3.5 s / 6.6–6.7 s | 6.6 s / 3.2 s |
| Terminal spawn / round-trip (amd64 / arm64) | 20–24 / 10 ms, 28 / 10 ms | 42 / 10 ms, 22 / 10 ms |
| Installed boot time (QEMU TCG, amd64 / arm64) | 21.0–22.9 s / 28.3–28.5 s | 32.7 s / 17.1 s (host TCG variance) |

Package counts, `dpkg` footprint, root usage, `astra-tui` binary sizes, enabled
units and failed-unit state are identical to Cycle 8 (installed 36 enabled
units; no new package, daemon, timer or binary). Idle CPU stays in the same
settled band, TUI and terminal metrics stay far inside their targets, and the
boot-time and memory differences are within host TCG run variance; no
performance constraint was weakened.

## Cycle 8 changes

Cycle 8 adds **no package and no daemon or timer**. The only new enabled unit
is `astra-raid-assemble.service`, a `Type=oneshot` `RemainAfterExit=yes`
service wanted by `sysinit.target` that runs
`/usr/lib/astra/raid-boot-assemble.sh` before local filesystems; the script
exits immediately unless the Astra managed block exists in
`/etc/mdadm/mdadm.conf` and otherwise only inspects visible members and calls
`mdadm --assemble` for configured complete arrays. It runs once per boot and
uses minimal shell/awk/lsblk resources; there is no resident process. The
changes are:

- Package lists are unchanged from Cycle 7: 363 packages amd64 / 361 packages
  arm64, same installed footprint measurement methodology.
- One new enabled oneshot unit (`astra-raid-assemble.service`) is enabled by
  presets, the chroot hook and the `sysinit.target.wants` symlink carried into
  installed systems. The previously disabled LVM/RAID/XFS maintenance units
  remain disabled/inactive, as asserted by the storage QEMU test.
- `storage-lib.sh` adds `raid save-config`/`validate-config`, failed-slot
  reporting and the structured `storage recover` report; `astra-boot-repair`
  adds layout detection, validation, crypttab/initramfs checks and `--yes`
  confirmation; `astra-installer` adds failure-stage hooks and post-cleanup
  state reporting; `astra-tui` adds preview/confirm storage workflows and
  validation inside the existing binary. No new Rust crates, Python packages or
  system packages were added.
- TUI storage operations run as existing background jobs (no UI thread
  blocking); TUI LUKS handling uses key-file paths only and stores no
  passphrase in UI state. The executable size increase is code-only Rust data
  from the new workflow specs/validation.
- QEMU test additions run only in CI on disposable disks (no effect on the
  shipped image).

### Cycle 8 measured results

Measured by `astra-bench` inside booted Cycle 8 CI QEMU systems (amd64/arm64,
2 vCPUs, 2048 MiB, TCG) in the green Cycle 8 validation run for product-code
commit `c4d220c` (the earlier `3373817` run measured the same performance-
affecting code; no package or Rust change occurred after it). Comparison is
against Cycle 7 commit `4e844b6`/`48a1cb5` measured with the same harness.

| Metric | Cycle 7 baseline | Cycle 8 | Change |
|---|---:|---:|---:|
| amd64 installed packages | 363 | 363 | 0 |
| amd64 installed `dpkg` size | 1,452,691 KiB | 1,452,691 KiB | 0 |
| amd64 installed root used | 1,676,548 KiB | 1,676,016–1,677,380 KiB | within <1 MiB / variance |
| arm64 installed packages | 361 | 361 | 0 |
| arm64 installed `dpkg` size | 1,831,026 KiB | 1,831,026 KiB | 0 |
| arm64 installed root used | 2,186,808 KiB | 2,186,240–2,186,872 KiB | within <1 MiB / variance |
| amd64 live memory used | 241,352 KiB (12.0 %) | 234,128–237,052 KiB (11.6–11.7 %) | ~4–7 MiB lower, TCG variance |
| arm64 live memory used | 159,292 KiB (7.9 %) | 148,076 KiB (7.4 %) | ~11 MiB lower, TCG variance |
| amd64 installed memory used | 238,648–261,356 KiB (11.9–13.0 %) | 241,520–258,604 KiB (12.0–12.8 %) | unchanged range |
| arm64 installed memory used | 160,432–163,072 KiB (8.0–8.1 %) | 154,252–154,772 KiB (7.7 %) | ~6–8 MiB lower, TCG variance |
| amd64 live idle CPU median | 2.48 % (0.99–6.93 %) | 2.46 % (0.99–9.45 %) | unchanged |
| arm64 live idle CPU median | 1.98 % (0.99–6.40 %) | 1.47 % (1.46–9.36 %) | within variance |
| amd64 installed idle CPU median | 1.46–1.47 % (0.98–5.29 %) | 0.98–1.47 % (0.49–1.95 %) | unchanged range |
| arm64 installed idle CPU median | 0.99–1.47 % (0.98–1.96 %) | 1.46–1.93 % (1.46–3.92 %) | within TCG variance |
| Running services (installed/live) | 13–14 / 12 | 13–14 / 12 | unchanged |
| Enabled units (installed/live) | 35 / 36 | 36 / 37 | +1 oneshot unit each |
| Processes (installed amd64 / arm64) | 99–105 / — | 104–108 / 90–91 | run variance |
| Failed systemd units | 0 | 0 everywhere | unchanged |
| `astra-tui` binary (amd64 / arm64) | 1,238,728 B / 1,184,792 B | 1,262,688 B / 1,184,792 B | +23,960 B (~23.4 KiB) / unchanged measured |
| `astra-tui --check` (installed / live) | 18–27 / 43 ms (amd64), 15–19 / 34 ms (arm64) | 12–22 / 61 ms (amd64), 21–25 / 50 ms (arm64) | within <150 ms target |
| Headless render selftest (installed / live) | 4.2–6.9 s / 4.2 s (amd64), 3.2–3.3 s / 4.1 s (arm64) | 3.2–3.5 s / 6.2 s (amd64), 6.6–6.7 s / 8.7 s (arm64) | QEMU TCG variance, within <10 s target |
| Terminal spawn / round-trip | 25–51 / 10 ms | 20–24 / 10 ms (installed amd64), 59 / 10 ms (live amd64), 28 / 10 ms (installed arm64), 69 / 10 ms (live arm64) | within <500/<200 ms targets |
| Installed boot time (QEMU TCG) | 26.5–37.9 s amd64 / 16.0–16.2 s arm64 | 21.0–22.9 s amd64 / 28.3–28.5 s arm64 | host TCG variance; +1 oneshot unit only |

Package footprint, running services and failed-unit state are unchanged. The
only footprint/config change is one enabled oneshot service
(`astra-raid-assemble.service`, installed 36 / live 37 vs 35 / 36), which exits
immediately when no Astra RAID managed block exists. Memory differences are
below run-to-run TCG variance (some are lower because fewer page-cache pages
were resident at sample time); idle CPU stays near the 0.98–1.47 % settled
band; TUI/terminal timings remain far inside targets. The amd64 binary grew by
23,960 bytes of Rust code; arm64 measured the same size in this run. Physical
hardware measurements remain pending.

## Cycle 7 changes

Cycle 7 adds **no enabled background daemon, timer or polling service**. The
package-installed LVM, RAID and XFS maintenance units (`dm-event.*`,
`lvm2-lvmpolld.*`, `lvm2-monitor.service`, `mdmonitor.service`,
`mdmonitor-oneshot.service`, `mdmonitor-oneshot.timer`, `mdcheck_start.timer`,
`mdcheck_continue.timer`, `xfs_scrub_all.timer`, `system-xfs_scrub.slice`) are
disabled by preset and chroot hook and asserted inactive/disabled in the
storage QEMU test. The changes are:

- Package list: `cryptsetup-initramfs` (which also installs the `cryptsetup`
  crypttab helper package), `mdadm`, and `xfsprogs`/`btrfs-progs` (filesystem
  coverage) are added to the common image, together with their runtime library
  dependencies. Tools run only on demand; no package adds a running service.
- `storage-lib.sh`/`core-lib.sh` add pure shell helpers and operational
  commands (partitions, LVM, LUKS, RAID, recovery) sourced only by `astra-ctl`;
  there is no resident process or boot-time work. `astra-ctl` adds standard
  sbin directories to `PATH` only for non-root invocations so read-only
  LVM/LUKS/RAID status works under Debian's default user PATH.
- `astra-tui` gains read-only LVM/LUKS/RAID status and storage-recovery job
  specs inside the existing binary; no new Rust crates or services were added.
- Installer layouts only affect installation time (LUKS2 formatting, LVM
  creation, initramfs regeneration); installed encrypted-root systems add an
  initramfs unlock prompt at boot (user interaction before root mounts), not a
  daemon. The installed runtime service set is unchanged.
- QEMU validation remains disposable-disk only: `storage-guest.sh` adds loop
  devices for LVM/LUKS/RAID/filesystem tests, and `encrypted-root.sh` installs
  and boots `lvm`, `luks` and `luks-lvm` layouts on a 9 GiB disposable disk
  each; these run in CI only and do not change the shipped image.

### Cycle 7 measured results

Measured by `astra-bench` inside booted Cycle 7 CI QEMU systems (amd64/arm64,
2 vCPUs, 2048 MiB, TCG) for product-code commit `4e844b6`; comparison is
against the Cycle 6 baseline commit `f15c0d2` measured with the same harness.

| Metric | Cycle 6 baseline | Cycle 7 | Change |
|---|---:|---:|---:|
| amd64 installed packages | 345 | 363 | +18 |
| amd64 installed `dpkg` size | 1,380,809 KiB | 1,452,691 KiB | +71,882 KiB (~70.2 MiB, +5.2 %) |
| amd64 installed root used (LVM-job sample) | 1,599,564 KiB | 1,676,548 KiB | +76,984 KiB (~75.2 MiB, +4.8 %) |
| arm64 installed packages | 343 | 361 | +18 |
| arm64 installed `dpkg` size | 1,756,305 KiB | 1,831,026 KiB | +74,721 KiB (~73.0 MiB, +4.3 %) |
| arm64 installed root used | 2,105,948 KiB | 2,186,808 KiB | +80,860 KiB (~79.0 MiB, +3.8 %) |
| amd64 live memory used | Cycle 4: 241,632 KiB | 241,352 KiB (12.0 %) | unchanged |
| arm64 live memory used | 145,236 KiB (7.2 %) | 159,292 KiB (7.9 %) | +14,056 KiB (~13.7 MiB) |
| amd64 installed memory used | 242,880 KiB (12.1 %) | 238,648–261,356 KiB (11.9–13.0 %) | within variance |
| arm64 installed memory used | 148,640 KiB (7.4 %) | 160,432–163,072 KiB (8.0–8.1 %) | +~12–14 MiB |
| amd64 live idle CPU median | Cycle 4: 2.48 % | 2.48 % (0.99–6.93 %) | unchanged |
| arm64 live idle CPU median | 2.44 % (1.46–11.00 %) | 1.98 % (0.99–6.40 %) | unchanged |
| amd64 installed idle CPU median | 0.99 % (0.98–0.99 %) | 1.46–1.47 % (min 0.98, max 5.29 %) | within variance |
| arm64 installed idle CPU median | 1.47 % (0.98–4.39 %) | 0.99–1.47 % (min 0.98, max 1.96 %) | within variance |
| Running services (installed/live) | 13–14 / 12 | 13–14 / 12 | unchanged (run-to-run variance) |
| Enabled units (installed/live) | 35 / 36 | 35 / 36 | unchanged (four package-enabled units disabled and QEMU-asserted) |
| Processes (installed, amd64) | 98 | 99–105 | run/test-setup variance |
| Failed systemd units | 0 | 0 everywhere | unchanged |
| `astra-tui` binary (amd64 / arm64) | 1,237,672 B / 1,184,792 B | 1,238,728 B / 1,184,792 B | +1,056 B (~1.0 KiB) / 0 |
| `astra-tui --check` (installed / live) | 14 ms | 18–27 ms / 43 ms (amd64), 15–19 ms / 34 ms (arm64) | within <150 ms target |
| Headless render selftest (installed / live) | 2,840 ms | 4,187–6,918 ms / 4,200 ms (amd64), 3,178–3,254 ms / 4,131 ms (arm64) | QEMU TCG variance, within <10 s target |
| Terminal spawn / round-trip | 21 ms / 10 ms | 25–51 ms / 10–11 ms (amd64 installed), 42 ms / 10 ms (live), 21–22 ms / 10 ms (arm64 installed) | within <500/<200 ms targets |
| Installed boot time (QEMU TCG) | 17.5 s amd64 / 26.2 s arm64 | 26.5–37.9 s amd64 / 16.0–16.2 s arm64 | host TCG variance; no new services |

The footprint delta is fully attributable to the four storage packages and
their library dependencies (tools and documentation only; no resident memory
except filesystem cache). Disabling the package-installed mdcheck/XFS scrub
timers and slice restores the installed/live enabled-unit counts to the Cycle 6
baseline (measured 35/36 in the final run); the storage QEMU test fails if any
of them is active or enabled. Physical-hardware measurements remain pending.

## Cycle 6 changes

Cycle 6 adds **no background daemon, timer or storage monitoring service**.
The changes are:

- `lvm2` and `cryptsetup-bin` added to the common package list so LVM/LUKS
  operations work offline without installing packages later. LVM's monitoring
  and polling units (`dm-event.service`, `dm-event.socket`,
  `lvm2-lvmpolld.service`, `lvm2-lvmpolld.socket`, `lvm2-monitor.service`)
  are disabled by preset and chroot hook; LVM and cryptsetup tools run only
  on demand when `astra-ctl storage ...` is invoked.
- `storage-lib.sh` (operational storage/account-recovery shell library) is
  sourced only by `astra-ctl`; there is no resident process and no boot-time
  work added beyond the disabled unit state/package database entries.
- `astra-tui` gains storage status/fsck/fstab/swap jobs and an account-backup
  maintenance action inside the existing binary; no new Rust crates or
  services were added.
- QEMU storage tests use a disposable 2 GiB `/dev/vdb` and a small loop image
  only during CI; they do not alter the shipped image or run in production.

The Cycle 6 storage QEMU job records the installed sizes of `lvm2` and
`cryptsetup-bin` (`ASTRA-STORAGE-PKG:` lines in the installed transcript) and
asserts the LVM service units are not active or enabled at boot. Package
count/installed size, running service count, enabled unit count, idle CPU/RAM
and TUI/terminal measurements for the Cycle 6 implementation commit are
recorded from that CI run using the same `astra-bench` methodology as below;
because the added packages are on-demand tools with disabled units, the
running service count is expected to remain unchanged while package
count/size and disk usage reflect the two new packages (see the Cycle 6 CI
job log and the recorded numbers in the final Cycle 6 validation report).
Physical-hardware measurements remain pending.

## Cycle 5 changes

Cycle 5 adds no background daemon, timer, service unit or package dependency.
The additions are shell helpers (`core-lib.sh`, new `astra-ctl` subcommands),
one GRUB configuration generator script (runs only during `update-grub`), and
Rust code inside the existing `astra-tui` binary (non-blocking package search,
extra user/network actions). Therefore live/installed RAM, idle CPU, running
service count, boot-service count and package footprint are expected to stay
within the Cycle 4 envelope; the binary size and TUI/terminal timings are
measured in the Cycle 5 CI run for the implementation commit with the same
`astra-bench` methodology. Physical-hardware measurements remain pending.

## Measurement environment (standardized)

- **Host**: GitHub Actions Ubuntu runner, x86_64; QEMU 10.2.1 package;
  `-accel tcg,thread=multi`, `-cpu max` (amd64) / `virt -cpu cortex-a57`
  (arm64), 2 vCPUs, 2048 MiB RAM.
- **Firmware**: amd64 SeaBIOS (BIOS) and OVMF 2025.11 (UEFI; Secure Boot off
  for standard runs; OVMF secboot + Microsoft-keyed NVRAM for Secure Boot runs);
  arm64 AAVMF 2025.11 non-Secure-Boot (UEFI; AAVMF Microsoft-keyed Secure Boot
  for Secure Boot runs).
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
  line is missing or boot-time semantics are invalid.
- **Idle CPU**: 1 second warm-up, then **5 independent 1-second `/proc/stat`
  samples**. The legacy `idle_cpu_busy_pct` is the **median**, with
  `idle_cpu_busy_min_pct`, `idle_cpu_busy_max_pct`, `idle_cpu_samples=5`,
  `idle_cpu_sample_interval_ms=1000` and `idle_cpu_warmup_ms=1000`. Early-boot
  spikes appear in the max; settled installed systems are stable around
  0.99–1.95 % median.
- **Boot time (Cycle 4 fix)**: `boot_time_status` is emitted together with
  `boot_time_ms`. Installed systems (boot completed) report
  `boot_time_status=complete` and a positive numeric `boot_time_ms` from
  `systemd-analyze time`; the harness and installed validation fail if an
  installed system reports anything else or a non-positive value. Live
  benchmark autotest runs before `multi-user.target` finishes, so it reports
  `boot_time_status=incomplete` and `boot_time_ms=unavailable` — never a
  misleading `0`. Live boot-to-selftest kernel timestamps in CI are used for
  live context (amd64 ~46–48 s, arm64 ~62 s this run under TCG).
- **Idle RAM**: `MemTotal - MemAvailable` at benchmark start.
  **Active RAM** (`active_mem_used_kib`): peak memory used while a real
  `astra-tui --selftest-ui` process renders all 9 modules, sampled via
  `MemAvailable` while the UI process runs.
- **TUI/terminal**: `tui_check_ms` times `astra-tui --check`;
  `tui_selftest_ms` times the headless render of all 9 modules;
  `terminal_spawn_ready_ms` and `terminal_roundtrip_ms` come from
  `astra-tui --benchmark-terminal` (real PTY Bash, format-string marker so
  echoed input is not matched, then a second command round-trip).
- Root `df` on the live medium is the small writable overlay, not SquashFS;
  use package footprint/ISO size for storage sizing.
- Results are collected for live amd64/arm64, installed amd64 BIOS/UEFI
  wipe/free, installed arm64 UEFI wipe/free, portable USB and Secure Boot
  systems. QEMU results are kept separate from physical-hardware results.
  Package counts on portable/Secure Boot portable rounds include the staged
  `astra-portable-test` package used by the persistence test.

## Measured results (Cycle 4)

### Live ISO

| Metric | amd64 BIOS live | arm64 UEFI live |
|---|---:|---:|
| Memory used / total | 241,632 KiB / 2,018,936 KiB (12.0 %) | 144,508 KiB / 2,014,204 KiB (7.2 %) |
| Idle CPU median (5 samples) | 2.48 % | 2.44 % |
| Idle CPU min–max | 0.99–9.36 % | 1.46–9.85 % |
| Boot time status / value | `incomplete` / `unavailable` | `incomplete` / `unavailable` |
| Processes | 97 | 84 |
| Running systemd services | 12 | 12 |
| Enabled unit files | 35 | 35 |
| Failed units | 0 | 0 |
| Installed packages | 337 | 335 |
| Package installed size | 1,370,109 KiB (1.31 GiB) | 1,744,987 KiB (1.66 GiB) |
| Root overlay used | 13,464 KiB | 13,412 KiB |
| `astra-tui` binary | 1,212,712 bytes (~1.16 MiB) | 1,119,256 bytes (~1.07 MiB) |
| `astra-tui --check` | 48 ms | 53 ms |
| `astra-tui --selftest-ui` | 4,414 ms | 7,772 ms |
| Active memory during TUI render | 246,328 KiB | 148,524 KiB |
| Embedded terminal spawn/ready | 44 ms | 61 ms |
| Embedded terminal round-trip | 10 ms | 10 ms |

Top RSS (live amd64): NetworkManager ~19.2 MiB, systemd ~14.0 MiB,
systemd-udevd ~9.9 MiB, systemd-journald ~9.1 MiB, agetty ~8.6 MiB.
arm64: NetworkManager ~18.5 MiB, systemd ~13.9 MiB, systemd-udevd ~9.2 MiB,
systemd-journald ~8.4 MiB, systemd-logind ~7.7 MiB. `systemd-networkd` is
absent (removed in Cycle 2).

### Installed systems (8 GiB target disk, amd64)

| Metric | amd64 UEFI wipe | amd64 BIOS free | amd64 UEFI free |
|---|---:|---:|---:|
| Memory used | 228,784 KiB (11.4 %) | 237,156 KiB (11.7 %) | 245,228 KiB (12.2 %) |
| Boot time status / ms | `complete` / 19,621 | `complete` / 15,712 | `complete` / 18,012 |
| Idle CPU median | 0.99 % | 0.99 % | 0.99 % |
| Idle CPU min–max | 0.99–1.47 % | 0.50–1.46 % | 0.50–1.47 % |
| Processes | 97 | 104 | 100 |
| Running services | 14 | 14 | 14 |
| Enabled unit files | 34 | 34 | 34 |
| Failed units | 0 | 0 | 0 |
| Packages | 337 | 337 | 337 |
| Package installed size | 1,370,109 KiB | 1,370,109 KiB | 1,370,109 KiB |
| Root filesystem used | 1,587,052 KiB (22 %) | 1,585,668 KiB (27 %) | 1,586,404 KiB (32 %) |
| `astra-tui --check` | 13 ms | 12 ms | 12 ms |
| `astra-tui --selftest-ui` | 2,658 ms | 2,627 ms | 2,772 ms |
| Active memory during TUI render | 230,900 KiB | 237,492 KiB | 245,228 KiB |
| Embedded terminal spawn/ready | 20 ms | 21 ms | 21 ms |
| Embedded terminal round-trip | 10 ms | 10 ms | 10 ms |

The fourth amd64 installation (BIOS wipe) also passed the full installed
validation; its metrics are in the same CI job log (the extracted log window
started at the UEFI wipe step). Free-space percentages differ because the test
harness creates different pre-existing partition layouts; installed root usage
itself is ~1.51 GiB (amd64).

### Installed systems (arm64 UEFI, 8 GiB target disk)

| Metric | arm64 UEFI wipe | arm64 UEFI free |
|---|---:|---:|
| Memory used | 147,840 KiB (7.3 %) | 146,200 KiB (7.3 %) |
| Boot time status / ms | `complete` / 21,715 | `complete` / 25,260 |
| Idle CPU median | 1.47 % | 1.47 % |
| Idle CPU min–max | 0.98–1.95 % | 1.47–2.46 % |
| Processes | 88 | 86 |
| Running services | 14 | 13 |
| Enabled unit files | 34 | 34 |
| Failed units | 0 | 0 |
| Packages | 335 | 335 |
| Package installed size | 1,744,987 KiB | 1,744,987 KiB |
| Root filesystem used | 2,090,600 KiB (28 %) | 2,089,944 KiB (42 %) |
| `astra-tui --check` | 20 ms | 25 ms |
| `astra-tui --selftest-ui` | 6,102 ms | 5,867 ms |
| Active memory during TUI render | 148,996 KiB | 146,200 KiB |
| Embedded terminal spawn/ready | 28 ms | 28 ms |
| Embedded terminal round-trip | 10 ms | 10 ms |

### Portable USB and Secure Boot samples

- Portable USB installed system (amd64 UEFI, fresh NVRAM, staged test
  package): memory used 236,376 KiB (11.7 %), boot `complete` / 18,074 ms,
  idle median 0.99 % (0.98–1.47 %), 101 processes, 14 running services,
  34 enabled units, 0 failed units, 338 packages (includes the staged test
  package), root used 1,587,120 KiB (22 %), `astra-tui --check` 16 ms,
  `--selftest-ui` 2,832 ms, active memory 236,376 KiB, terminal spawn/ready
  23 ms, round-trip 10 ms.
- Portable USB installed system (arm64 UEFI, fresh NVRAM, staged test
  package): memory used 156,628 KiB (7.8 %), boot `complete` / 17,341 ms,
  idle median 0.98 % (0.50–1.47 %), 92 processes, 14 running services,
  34 enabled units, 0 failed units, 336 packages (includes staged test
  package), root used 2,090,644 KiB (28 %), `astra-tui --check` 17 ms,
  `--selftest-ui` 3,713 ms, active memory 156,628 KiB, terminal spawn/ready
  24 ms, round-trip 10 ms.
- Secure Boot installed system (amd64 OVMF secboot, fresh Microsoft-keyed
  NVRAM, signed fallback chain): memory used 234,152 KiB (12.1 %), boot
  `complete` / 34,593 ms, idle median 1.94 % (0.98–2.91 %), 113 processes,
  13 running services, 34 enabled units, 0 failed units, 337 packages, root
  used 1,587,052 KiB (22 %), `astra-tui --check` 27 ms, `--selftest-ui`
  5,894 ms, active memory 234,152 KiB, terminal spawn/ready 40 ms,
  round-trip 10 ms.
- Secure Boot installed system (arm64 AAVMF secboot, fresh Microsoft-keyed
  NVRAM, signed fallback chain): memory used 151,280 KiB (7.5 %), boot
  `complete` / 24,994 ms, idle median 1.47 % (0.99–3.41 %), 88 processes,
  13 running services, 34 enabled units, 0 failed units, 335 packages, root
  used 2,090,588 KiB (28 %), `astra-tui --check` 20 ms, `--selftest-ui`
  5,817 ms, active memory 151,280 KiB, terminal spawn/ready 44 ms,
  round-trip 10 ms.
- Secure Boot portable USB installed system (amd64 OVMF secboot, fresh
  NVRAM, staged test package): memory used 216,544 KiB (11.2 %), boot
  `complete` / 31,912 ms, idle median 1.46 % (1.46–4.41 %), 116 processes,
  13 running services, 34 enabled units, 0 failed units, 338 packages, root
  used 1,587,120 KiB (22 %), `astra-tui --check` 27 ms, `--selftest-ui`
  6,179 ms, active memory 227,088 KiB, terminal spawn/ready 37 ms,
  round-trip 10 ms.
- Secure Boot portable USB installed system (arm64 AAVMF secboot, fresh
  NVRAM, staged test package): memory used 149,236 KiB (7.4 %), boot
  `complete` / 24,734 ms, idle median 1.95 % (1.46–2.42 %), 91 processes,
  14 running services, 34 enabled units, 0 failed units, 336 packages, root
  used 2,090,652 KiB (28 %), `astra-tui --check` 24 ms, `--selftest-ui`
  5,912 ms, active memory 149,236 KiB, terminal spawn/ready 28 ms,
  round-trip 10 ms.
- Secure Boot firmware enforcement/verification adds boot overhead; memory
  totals on amd64 Secure Boot runs are reported lower because OVMF reserves
  guest RAM.

### Changes vs Cycle 3 and interpretation

- **Boot-time metric semantics fixed**: Cycle 3 reported `boot_time_ms=0`
  for live runs before boot completion. Cycle 4 adds `boot_time_status`;
  live runs report `incomplete` with `boot_time_ms=unavailable` (harness
  validated) and installed systems must report `complete` with a positive
  numeric value. Installed amd64 boot times were 15.7–19.6 s this run
  (34.6 s under Secure Boot/OVMF); arm64 21.7–25.3 s (25.0 s under Secure
  Boot/AAVMF). TCG host variance means ranges and CI logs, not single runs,
  are the comparison basis.
- **Footprint**: amd64 measured package count/size stayed at 337 packages /
  1,370,109 KiB. `firmware-mediatek` is now explicitly pinned in the package
  list (MediaTek Wi-Fi/Ethernet/SoC firmware; Debian metadata 19,139.4 kB
  package / 46,319.0 kB installed), but live-build's automatic firmware-set
  inclusion already supplied firmware packages, so the measured image
  footprint did not change. arm64 Secure Boot signing (`shim-signed`,
  `grub-efi-arm64-signed` and dependencies) increased arm64 from Cycle 3's
  329 packages / 1,730,631 KiB to **335 packages / 1,744,987 KiB (~1.66 GiB,
  +~14.0 MiB)**; installed root usage grew by ~14 MiB. Portable and Secure
  Boot portable rounds show one extra package because the test installs its
  staged `astra-portable-test` package.
- **Live idle CPU**: 2.48 % median amd64 (0.99–9.36 %) and 2.44 % arm64
  (1.46–9.85 %) this run; early-boot spikes remain visible in max, while
  installed medians are 0.99–1.95 %.
- **TUI/terminal**: binary ~1.21 MiB amd64 / ~1.12 MiB arm64; `--check`
  12–53 ms, headless render 2.6–7.8 s (QEMU TCG), embedded terminal spawn
  20–61 ms and round-trip 10 ms.
- **Services/units** unchanged: 34 installed enabled units, 12 live running
  services, 0 failed units, no networkd.

## Targets and assessment (QEMU TCG)

| Target | Result | Status |
|---|---|---|
| Live memory used < 350 MiB in 2 GiB VM | 236 MiB (amd64), 141 MiB (arm64) | Met |
| Installed memory used < 350 MiB | 223–239 MiB (amd64), 140–148 MiB (arm64) | Met |
| Settled installed idle CPU median < 5 % | 0.99–1.95 % | Met |
| No failed systemd units | 0 everywhere | Met |
| Processes <= 120 | 84–116 | Met |
| Package footprint <= 2 GiB | 1.31 GiB (amd64), 1.66 GiB (arm64) | Met |
| Installed root usage <= 2.5 GiB | ~1.51 GiB (amd64), ~1.99 GiB (arm64) | Met |
| `astra-tui --check` < 150 ms (QEMU TCG) | 12–53 ms | Met |
| Headless render of 9 modules < 10 s (QEMU TCG) | 2.6–7.8 s | Met |
| Embedded terminal spawn < 500 ms, round-trip < 200 ms | 20–61 ms, 10 ms | Met |
| Installed boot time reported with `status=complete` (QEMU TCG) | 15.7–34.6 s | Measured (no target) |

## Remaining limitations / next steps

- Physical-hardware benchmarks (boot time, idle CPU, memory, Wi-Fi/network)
  remain required; use `docs/HARDWARE-TESTING.md` and `astra-ctl hwinfo`.
- QEMU TCG timings are not native; KVM results would be lower. Firmware
  (OVMF/AAVMF, Secure Boot) and host load add variance; single-run deltas
  should not be treated as regressions.
- Live `boot_time_status` remains `incomplete` because the benchmark autotest
  runs before `multi-user.target` finishes; `boot_time_ms=unavailable` is the
  honest value until a separate post-boot probe is added.
- `systemd-analyze time` on the live system reports "Bootup is not yet
  finished" for the same reason; installed systems report numeric boot time.
- Physical storage/NIC/Wi-Fi performance is not measured in QEMU.
- Storage operation latency (partition/fstab/fsck/LUKS/LVM) is not a native
  performance claim: CI verifies correctness on QEMU TCG disposable disks;
  physical NVMe/SATA/USB timing and controller behavior remain unmeasured.
- Backup encryption (AES-256-CBC with PBKDF2 200000 iterations via `openssl`)
  is an on-demand CPU/disk cost during explicit backups/restores; no native
  hardware-crypto performance claim is made, and backups remain unencrypted by
  default.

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
