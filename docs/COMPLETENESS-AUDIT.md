# Astra OS Completeness Audit (Cycle 11)

This audit reviews Astra OS against essential operating-system capabilities and
separates **implemented and automatically verified**, **implemented but not
fully verified**, **not implemented**, and **requires physical-hardware
validation**. It is a working engineering assessment, not a claim that Astra OS
is feature-complete for every workload.

| Area | Status | Automated evidence | Remaining limits / next priority |
|---|---|---|---|
| Boot and boot recovery | Implemented, QEMU-verified | Live/installed boot on amd64 BIOS/UEFI and arm64 UEFI; GRUB single-user recovery entry selection on amd64 and arm64 UEFI; missing/invalid recovery generator checks; boot-repair positive and dedicated negative scenario suites; encrypted-root initramfs unlock | Physical firmware/NVRAM behavior; arm64 dedicated recovery with encrypted root not separately automated; live incomplete-VG/missing-device boot-repair branches exercised by dedicated negative fixtures |
| Users, groups and permissions | Implemented, QEMU-verified | Account lifecycle, password stdin, lock/unlock, group membership, last-admin/root/system-group guards, account database backup/restore, permission audits | Password policy strength/expiry UI, centralized identity (LDAP/SSSD) not implemented |
| Process management | Implemented, QEMU + Rust verified | List/search/tree/show/limits/zombies/orphans/diagnostics, signals, nice, rlimits (nofile/nproc verified against `/proc`), cgroup memory/CPU limits with readback verification, PID-1/self guards, TUI filtering/details/actions | Process priority policies/cgroup hierarchy editing beyond systemd unit properties; no debugger/profiler |
| Services and systemd integration | Implemented, QEMU-verified | list/show/deps/boot-info/journal/failed, start/stop/restart/reload/enable/disable/mask/unmask, failed diagnostics, cgroup limits verified, TUI service actions | Safe unit-file editing is not implemented (deferred: needs validated edit/backup/rollback/daemon-reload workflow); service operations during shutdown are delegated to systemd and not separately fault-injected |
| Package management and repository integrity | Implemented, QEMU-verified | Offline/local install, remove/purge, holds, previews, APT state check/repair, repository validation, signature diagnostics, cache control, history, lock and free-space guards | Repository downloads, mirror selection and automatic upgrade scheduling are not exercised offline; no rollback to previous package snapshot |
| Network configuration | Implemented, QEMU-verified (virtual NIC) | NetworkManager profiles, static IPv4/IPv6/DNS/routes, DHCP reapply, Wi-Fi profile create and stdin-only connect path, diagnostics, backup/restore, TUI saved connections | Physical Wi-Fi association/drivers and live networking on arm64 (`-nic none`) are not exercised; no VPN/firewall UI |
| Storage, encryption and filesystems | Implemented, QEMU-verified | Partition list/free/verify/create/delete/resize with bounded partition-table convergence; mkfs/fsck/swap; LVM/LUKS/RAID lifecycle and recovery; fstab/fstab rollback; encrypted/LVM root boot; delayed discovery regression | TPM2 unlock is not implemented (see below); physical disks/filesystems and RAID controller behavior require hardware validation |
| Backup and restoration | Implemented, QEMU-verified (separate virtual media) | Mode-0600 config and network archives, optional AES-256-CBC/PBKDF2 encryption with stdin-only passphrases, manifest machine-id/kind checks, `--allow-foreign` disaster-recovery override, destination permission/filesystem/free-space/writability checks, pre-restore safety backups and rollback, separate-media QEMU suite | Archives are not encrypted by default; remote/cloud backup destinations are not implemented; physical external media behavior requires hardware validation |
| Logging and diagnostics | Implemented, QEMU-verified | `astra-ctl logs/health/report/boot-status/hwinfo`, journal access, redaction, service journal/failed diagnostics, diagnostic report | No persistent central log collector/alerting (intentional text-only minimal design); journal size vacuum is manual |
| Installer and recovery environment | Implemented, QEMU-verified | amd64 BIOS/UEFI and arm64 UEFI wipe/free installs; failure injection matrix on amd64 and arm64 (standard/LVM/LUKS/LUKS+LVM, per-stage cleanup, preflight failures, unrelated partition preservation); negative boot-repair scenarios | Physical installation media, real hardware/firmware and arm64 Secure Boot installer matrix variants remain hardware/manual validation |
| Updates and system maintenance | Implemented, QEMU-verified (offline) | APT update/upgrade/full-upgrade/autoremove/preview/check/repair/cache, maintenance TUI, configuration verify/backup | No automatic/unattended update timer by design (no extra daemons); repository online updates require network |
| TUI reliability and accessibility | Implemented, QEMU-serial + Rust verified | All modules/dialogs render tests; serial-driven process/service/network/package/maintenance/storage workflows; Esc job cancellation with process-group SIGTERM→SIGKILL escalation; screen-state reconstruction in tests; terminal fallback | Screen-reader/accessibility tooling not applicable to text console; physical serial/keyboard matrix not tested |
| Security boundaries | Implemented, audited + QEMU-tested | Root/confirmation guards, PID/self protection, no secret fields/argv for Wi-Fi, stdin-only backup passphrases, private mode-0600 archives/temp files, archive validation, destination safety, redaction, hardening sysctls, signed Secure Boot chain, locked root | TPM2 not implemented; network egress/firewall management not implemented; backup encryption optional rather than mandatory |
| amd64 and arm64 parity | Verified for automated layers | Shared unit/config/security checks; amd64 BIOS/UEFI and arm64 UEFI QEMU installs, storage, encrypted root, RAID, Secure Boot, installer failure matrices, GRUB recovery entry, backup media and negative boot-repair suites | Physical arm64 board/firmware validation outstanding; some architecture-specific hardware paths (e.g. real NIC/Wi-Fi, TPM) need physical validation |

## TPM2 evaluation (Cycle 11)

TPM2 disk unlocking was evaluated and left **explicitly unimplemented** in
Cycle 11. Blockers found:

- The text-only image does not currently ship `tpm2-tools` or a validated
  `systemd-cryptenroll` TPM2 path; adding packages solely for an unverified
  unlock workflow would change the lightweight package/service baseline.
- The QEMU harness has no `swtpm` TPM emulator integration (no TPM device or
  event-log/PCR policy validation across amd64 and arm64), so a TPM enrollment
  or PCR-policy mismatch cannot yet be claimed as verified.
- Astra boots via GRUB plus initramfs; PCR 7/9/11 measurements depend on
  firmware, shim/GRUB, kernel and initramfs updates. A reliable policy needs
  explicit re-enrollment/update handling and a recovery-key UX so a firmware or
  kernel update cannot lock the system out. This is not yet validated.
- The existing manual LUKS passphrase workflow is unchanged and remains the
  supported unlock path. No TPM2 success is simulated or claimed.

## Deliberately deferred / not implemented

- Safe service unit-file editing (validation, backup, rollback,
  `daemon-reload`) — requires careful semantic validation and is deferred.
- Remote/cloud backup destinations and mandatory encryption-at-rest.
- Physical-hardware validation (firmware, Wi-Fi, TPM2, external backup media).
- Automatic update daemon/timer (kept on-demand to preserve the minimal runtime
  footprint).
