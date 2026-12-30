//! Data types and parsers for system command output. Everything here is pure
//! so the parsers can be unit-tested without touching the host system.

use std::collections::HashMap;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PackageRow {
    pub name: String,
    pub version: String,
    pub size_kb: u64,
    pub summary: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NetDevice {
    pub device: String,
    pub kind: String,
    pub state: String,
    pub connection: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct WifiNetwork {
    pub ssid: String,
    pub signal: u8,
    pub security: String,
    pub in_use: bool,
}

impl WifiNetwork {
    pub fn is_open(&self) -> bool {
        self.security.eq_ignore_ascii_case("open") || self.security.is_empty() || self.security == "--"
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SavedConnection {
    pub name: String,
    pub uuid: String,
    pub kind: String,
    pub device: String,
    pub autoconnect: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ServiceRow {
    pub unit: String,
    pub active: String,
    pub sub: String,
    pub enabled: String,
    pub description: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct StorageRow {
    pub name: String,
    pub path: String,
    pub size: u64,
    pub kind: String,
    pub fstype: String,
    pub label: String,
    pub mountpoints: String,
    pub model: String,
}

impl StorageRow {
    pub fn mountpoint_list(&self) -> Vec<String> {
        self.mountpoints
            .split(',')
            .map(|s| s.trim())
            .filter(|s| !s.is_empty() && *s != "—")
            .map(|s| s.to_string())
            .collect()
    }

    pub fn can_mount(&self) -> bool {
        matches!(self.kind.as_str(), "part" | "lvm" | "crypt" | "disk")
            && !self.fstype.is_empty()
            && !matches!(
                self.fstype.as_str(),
                "swap" | "crypto_LUKS" | "LVM2_member" | "linux_raid_member"
            )
            && self.mountpoint_list().is_empty()
            && self.path.starts_with("/dev/")
    }

    pub fn is_swap(&self) -> bool {
        self.fstype == "swap" && self.path.starts_with("/dev/")
    }

    /// True when astra-ctl has a read-only filesystem checker for this device.
    pub fn can_check_filesystem(&self) -> bool {
        matches!(self.kind.as_str(), "part" | "lvm" | "crypt")
            && matches!(
                self.fstype.as_str(),
                "ext2" | "ext3" | "ext4" | "vfat" | "msdos" | "fat" | "xfs" | "btrfs"
            )
            && self.path.starts_with("/dev/")
    }

    pub fn is_mounted(&self) -> bool {
        !self.mountpoint_list().is_empty()
    }

    /// A single safe-to-unmount mountpoint, excluding the root filesystem,
    /// system boot partitions and live-medium mounts.
    pub fn safe_unmount_target(&self) -> Option<String> {
        let mounts = self.mountpoint_list();
        if mounts.len() != 1 {
            return None;
        }
        let mp = &mounts[0];
        if !mp.starts_with('/') {
            return None;
        }
        if mp == "/" || mp == "/boot" || mp == "/boot/efi" {
            return None;
        }
        if mp.starts_with("/run/live") || mp.starts_with("/lib/live") {
            return None;
        }
        Some(mp.clone())
    }
}

pub fn mount_dir_for(name: &str) -> String {
    let safe: String = name
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.') { c } else { '_' })
        .collect();
    if safe.is_empty() {
        "/mnt/astra/volume".to_string()
    } else {
        format!("/mnt/astra/{safe}")
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PasswdRecord {
    pub name: String,
    pub uid: u32,
    pub gid: u32,
    pub gecos: String,
    pub home: String,
    pub shell: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GroupRecord {
    pub name: String,
    pub gid: u32,
    pub members: Vec<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct UserRow {
    pub name: String,
    pub uid: u32,
    pub gid: u32,
    pub gecos: String,
    pub home: String,
    pub shell: String,
    pub groups: Vec<String>,
    pub admin: bool,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct ProcessRow {
    pub pid: u32,
    pub ppid: u32,
    pub user: String,
    pub cpu: f32,
    pub mem: f32,
    pub rss_kb: u64,
    pub state: String,
    pub command: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ProcessTreeRow {
    pub depth: usize,
    pub row: ProcessRow,
}

/// Case-insensitive process filter over PID, user, state and command.
pub fn filter_processes(rows: &[ProcessRow], filter: &str) -> Vec<ProcessRow> {
    let needle = filter.trim().to_lowercase();
    if needle.is_empty() {
        return rows.to_vec();
    }
    rows.iter()
        .filter(|p| {
            p.command.to_lowercase().contains(&needle)
                || p.user.to_lowercase().contains(&needle)
                || p.pid.to_string() == needle
                || p.state.to_lowercase().contains(&needle)
        })
        .cloned()
        .collect()
}

/// Build a deterministic process tree (roots first, children sorted by PID).
pub fn build_process_tree(rows: &[ProcessRow]) -> Vec<ProcessTreeRow> {
    use std::collections::{BTreeMap, BTreeSet};
    let mut by_pid: BTreeMap<u32, &ProcessRow> = BTreeMap::new();
    for row in rows {
        by_pid.insert(row.pid, row);
    }
    let mut children: BTreeMap<u32, Vec<u32>> = BTreeMap::new();
    let mut roots: BTreeSet<u32> = BTreeSet::new();
    for row in rows {
        if row.ppid == 0 || !by_pid.contains_key(&row.ppid) || row.ppid == row.pid {
            roots.insert(row.pid);
        } else {
            children.entry(row.ppid).or_default().push(row.pid);
        }
    }
    for list in children.values_mut() {
        list.sort_unstable();
    }
    let mut out = Vec::new();
    let mut visited = BTreeSet::new();
    fn visit(
        pid: u32,
        depth: usize,
        by_pid: &BTreeMap<u32, &ProcessRow>,
        children: &BTreeMap<u32, Vec<u32>>,
        visited: &mut BTreeSet<u32>,
        out: &mut Vec<ProcessTreeRow>,
    ) {
        if depth > 32 || !visited.insert(pid) {
            return;
        }
        if let Some(row) = by_pid.get(&pid) {
            out.push(ProcessTreeRow { depth, row: (*row).clone() });
        }
        if let Some(kids) = children.get(&pid) {
            for kid in kids {
                visit(*kid, depth + 1, by_pid, children, visited, out);
            }
        }
    }
    for root in &roots {
        visit(*root, 0, &by_pid, &children, &mut visited, &mut out);
    }
    // Processes in cyclic parent relationships are still listed deterministically.
    for pid in by_pid.keys() {
        if !visited.contains(pid) {
            visit(*pid, 0, &by_pid, &children, &mut visited, &mut out);
        }
    }
    out
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CpuSample {
    pub total: u64,
    pub idle: u64,
}

/// Parse KEY=value lines (os-release style), removing one layer of quotes.
pub fn parse_os_release(text: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some((key, value)) = line.split_once('=') {
            let mut v = value.trim().to_string();
            if v.len() >= 2
                && ((v.starts_with('"') && v.ends_with('"'))
                    || (v.starts_with('\'') && v.ends_with('\'')))
            {
                v = v[1..v.len() - 1].to_string();
            }
            map.insert(key.trim().to_string(), v);
        }
    }
    map
}

/// Parse the first "cpu" aggregate line of /proc/stat into (total, idle).
pub fn parse_cpu_stat(text: &str) -> Option<CpuSample> {
    let line = text.lines().find(|l| l.starts_with("cpu "))?;
    let values: Vec<u64> = line
        .split_whitespace()
        .skip(1)
        .filter_map(|v| v.parse::<u64>().ok())
        .collect();
    if values.len() < 4 {
        return None;
    }
    let total: u64 = values.iter().sum();
    let idle = values[3] + values.get(4).copied().unwrap_or(0);
    Some(CpuSample { total, idle })
}

/// CPU utilisation percentage between two /proc/stat samples.
pub fn cpu_percent(prev: &CpuSample, curr: &CpuSample) -> Option<f32> {
    let dt = curr.total.saturating_sub(prev.total);
    let di = curr.idle.saturating_sub(prev.idle);
    if dt == 0 {
        return None;
    }
    let busy = dt.saturating_sub(di) as f32;
    Some(((busy / dt as f32) * 100.0).clamp(0.0, 100.0))
}

/// Parse MemTotal / MemAvailable (KiB) from /proc/meminfo.
pub fn parse_meminfo(text: &str) -> (u64, u64) {
    let mut total = 0u64;
    let mut avail = 0u64;
    for line in text.lines() {
        let mut parts = line.split_whitespace();
        let key = parts.next().unwrap_or("");
        let value = parts.next().and_then(|v| v.parse::<u64>().ok()).unwrap_or(0);
        match key {
            "MemTotal:" => total = value,
            "MemAvailable:" => avail = value,
            _ => {}
        }
    }
    (total, avail)
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RootUsage {
    pub filesystem: String,
    pub total_kb: u64,
    pub used_kb: u64,
    pub avail_kb: u64,
    pub percent: String,
}

/// Parse `df -P -k /` output.
pub fn parse_df_root(text: &str) -> Option<RootUsage> {
    let line = text.lines().rev().find(|l| !l.trim().is_empty())?;
    let cols: Vec<&str> = line.split_whitespace().collect();
    if cols.len() < 6 {
        return None;
    }
    Some(RootUsage {
        filesystem: cols[0].to_string(),
        total_kb: cols[1].parse().unwrap_or(0),
        used_kb: cols[2].parse().unwrap_or(0),
        avail_kb: cols[3].parse().unwrap_or(0),
        percent: cols[4].to_string(),
    })
}

/// Human-readable binary size from a byte count.
pub fn format_bytes(bytes: u64) -> String {
    const UNITS: [&str; 6] = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"];
    if bytes < 1024 {
        return format!("{bytes} B");
    }
    let mut value = bytes as f64;
    let mut unit = 0usize;
    while value >= 1024.0 && unit + 1 < UNITS.len() {
        value /= 1024.0;
        unit += 1;
    }
    if value >= 100.0 {
        format!("{:.0} {}", value, UNITS[unit])
    } else {
        format!("{:.1} {}", value, UNITS[unit])
    }
}

/// Human-readable duration from seconds.
pub fn format_duration(secs: u64) -> String {
    let days = secs / 86_400;
    let hours = (secs % 86_400) / 3600;
    let mins = (secs % 3600) / 60;
    let s = secs % 60;
    if days > 0 {
        format!("{days}d {hours}h {mins}m")
    } else if hours > 0 {
        format!("{hours}h {mins}m")
    } else if mins > 0 {
        format!("{mins}m {s}s")
    } else {
        format!("{s}s")
    }
}

/// Split a line using nmcli's terse escaping rules (`\:` escapes a colon).
pub fn split_nmcli_terse(line: &str) -> Vec<String> {
    let mut fields = Vec::new();
    let mut current = String::new();
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' => {
                if let Some(next) = chars.next() {
                    current.push(next);
                }
            }
            ':' => {
                fields.push(std::mem::take(&mut current));
            }
            other => current.push(other),
        }
    }
    fields.push(current);
    fields
}

/// Parse `nmcli -t -f NAME,UUID,TYPE,DEVICE,AUTOCONNECT connection show`.
pub fn parse_nmcli_connections(text: &str) -> Vec<SavedConnection> {
    let mut out = Vec::new();
    for line in text.lines().filter(|l| !l.trim().is_empty()) {
        let f = split_nmcli_terse(line);
        if f.len() < 5 {
            continue;
        }
        let name = f[0].trim().to_string();
        if name.is_empty() {
            continue;
        }
        out.push(SavedConnection {
            name,
            uuid: f[1].trim().to_string(),
            kind: f[2].trim().to_string(),
            device: f[3].trim().to_string(),
            autoconnect: f[4].trim().to_string(),
        });
    }
    out.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
    out
}

/// Parse `nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status`.
pub fn parse_nmcli_devices(text: &str) -> Vec<NetDevice> {
    let mut out = Vec::new();
    for line in text.lines().filter(|l| !l.trim().is_empty()) {
        let f = split_nmcli_terse(line);
        if f.len() >= 4 {
            out.push(NetDevice {
                device: f[0].clone(),
                kind: f[1].clone(),
                state: f[2].clone(),
                connection: f[3].clone(),
            });
        }
    }
    out
}

/// Parse `nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY device wifi list`, remove
/// empty/hidden entries and duplicates, and sort by in-use then signal.
pub fn parse_wifi_list(text: &str) -> Vec<WifiNetwork> {
    let mut items: Vec<WifiNetwork> = Vec::new();
    for line in text.lines() {
        let f = split_nmcli_terse(line);
        if f.len() < 4 {
            continue;
        }
        let ssid = f[1].trim().to_string();
        if ssid.is_empty() {
            continue;
        }
        let signal = f[2].trim().parse::<u8>().unwrap_or(0).min(100);
        let raw_security = f[3].trim();
        let security = if raw_security.is_empty() || raw_security == "--" {
            "Open".to_string()
        } else {
            raw_security.to_string()
        };
        items.push(WifiNetwork {
            ssid,
            signal,
            security,
            in_use: f[0].trim() == "*",
        });
    }
    items.sort_by(|a, b| {
        b.in_use
            .cmp(&a.in_use)
            .then(b.signal.cmp(&a.signal))
            .then(a.ssid.cmp(&b.ssid))
    });
    let mut seen = HashMap::new();
    let mut deduped = Vec::new();
    for item in items {
        if seen.insert(item.ssid.clone(), true).is_none() {
            deduped.push(item);
        }
    }
    deduped
}

/// Parse package rows produced by dpkg-query with tab-separated fields:
/// name, version, installed-size-kib, summary. Lines without the required
/// tab-separated structure are ignored.
pub fn parse_dpkg_rows(text: &str) -> Vec<PackageRow> {
    let mut out = Vec::new();
    for line in text.lines() {
        if line.trim().is_empty() {
            continue;
        }
        let mut fields = line.splitn(4, '\t');
        let name = fields.next().unwrap_or("").trim().to_string();
        let version = match fields.next() {
            Some(v) => v.trim().to_string(),
            None => continue,
        };
        if name.is_empty() {
            continue;
        }
        let size_kb = fields
            .next()
            .unwrap_or("")
            .trim()
            .parse::<u64>()
            .unwrap_or(0);
        let summary = fields.next().unwrap_or("").trim().to_string();
        out.push(PackageRow {
            name,
            version,
            size_kb,
            summary,
        });
    }
    out
}

/// Parse `systemctl list-unit-files --type=service --no-legend --plain`.
pub fn parse_unit_files(text: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for line in text.lines() {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() >= 2 {
            map.insert(cols[0].to_string(), cols[1].to_string());
        }
    }
    map
}

/// Merge `systemctl list-units --type=service --all --no-legend --plain` with
/// the unit-file state map into sorted service rows.
pub fn parse_services(units_text: &str, files_text: &str) -> Vec<ServiceRow> {
    let files = parse_unit_files(files_text);
    let mut rows = Vec::new();
    for line in units_text.lines() {
        let trimmed = line.trim().trim_start_matches('●').trim();
        if trimmed.is_empty() {
            continue;
        }
        let cols: Vec<&str> = trimmed.split_whitespace().collect();
        if cols.len() < 4 || !cols[0].contains('.') {
            continue;
        }
        let unit = cols[0].to_string();
        let description = cols[4.min(cols.len())..].join(" ");
        let enabled = files.get(&unit).cloned().unwrap_or_else(|| "unknown".to_string());
        rows.push(ServiceRow {
            unit,
            active: cols[2].to_string(),
            sub: cols[3].to_string(),
            enabled,
            description,
        });
    }
    rows.sort_by(|a, b| a.unit.cmp(&b.unit));
    rows
}

/// Parse `lsblk -P` escaped key="value" pairs into maps.
pub fn parse_lsblk_pairs(text: &str) -> Vec<HashMap<String, String>> {
    let mut rows = Vec::new();
    for line in text.lines() {
        let mut map = HashMap::new();
        let chars: Vec<char> = line.chars().collect();
        let mut i = 0usize;
        while i < chars.len() {
            while i < chars.len() && chars[i].is_whitespace() {
                i += 1;
            }
            if i >= chars.len() {
                break;
            }
            let key_start = i;
            while i < chars.len() && chars[i] != '=' && !chars[i].is_whitespace() {
                i += 1;
            }
            let key: String = chars[key_start..i].iter().collect();
            if i >= chars.len() || chars[i] != '=' {
                while i < chars.len() && !chars[i].is_whitespace() {
                    i += 1;
                }
                continue;
            }
            i += 1; // '='
            let mut value = String::new();
            if i < chars.len() && chars[i] == '"' {
                i += 1;
                while i < chars.len() {
                    match chars[i] {
                        '\\' if i + 1 < chars.len() => {
                            let next = chars[i + 1];
                            if next == 'x' && i + 3 < chars.len() {
                                let hex: String = chars[i + 2..i + 4].iter().collect();
                                if let Ok(byte) = u8::from_str_radix(&hex, 16) {
                                    value.push(byte as char);
                                    i += 4;
                                    continue;
                                }
                            }
                            value.push(next);
                            i += 2;
                        }
                        '"' => {
                            i += 1;
                            break;
                        }
                        other => {
                            value.push(other);
                            i += 1;
                        }
                    }
                }
            } else {
                let val_start = i;
                while i < chars.len() && !chars[i].is_whitespace() {
                    i += 1;
                }
                value = chars[val_start..i].iter().collect();
            }
            if !key.is_empty() {
                map.insert(key, value);
            }
        }
        if !map.is_empty() {
            rows.push(map);
        }
    }
    rows
}

/// Active swap entries parsed from /proc/swaps.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SwapRow {
    pub path: String,
    pub kind: String,
    pub size_kb: u64,
    pub used_kb: u64,
    pub priority: i32,
}

/// Parse /proc/swaps. The header line and malformed rows are ignored.
pub fn parse_proc_swaps(text: &str) -> Vec<SwapRow> {
    let mut rows = Vec::new();
    for line in text.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        if fields.len() < 5 || fields[0] == "Filename" {
            continue;
        }
        let size_kb = match fields[2].parse::<u64>() {
            Ok(v) => v,
            Err(_) => continue,
        };
        let used_kb = match fields[3].parse::<u64>() {
            Ok(v) => v,
            Err(_) => continue,
        };
        let priority = fields[4].parse::<i32>().unwrap_or(0);
        rows.push(SwapRow {
            path: fields[0].to_string(),
            kind: fields[1].to_string(),
            size_kb,
            used_kb,
            priority,
        });
    }
    rows
}

pub fn parse_storage(text: &str) -> Vec<StorageRow> {
    parse_lsblk_pairs(text)
        .into_iter()
        .map(|m| {
            let name = m.get("NAME").cloned().unwrap_or_default();
            let path = m
                .get("PATH")
                .cloned()
                .filter(|p| !p.is_empty())
                .unwrap_or_else(|| format!("/dev/{name}"));
            StorageRow {
                name,
                path,
                size: m.get("SIZE").and_then(|v| v.parse::<u64>().ok()).unwrap_or(0),
                kind: m.get("TYPE").cloned().unwrap_or_default(),
                fstype: m.get("FSTYPE").cloned().unwrap_or_default(),
                label: m.get("LABEL").cloned().unwrap_or_default(),
                mountpoints: m.get("MOUNTPOINTS").cloned().unwrap_or_default().replace('\n', ", "),
                model: m.get("MODEL").cloned().unwrap_or_default(),
            }
        })
        .collect()
}

/// Parse `localectl status` into (keymap, x11layout).
pub fn parse_localectl(text: &str) -> (String, String) {
    let mut keymap = String::new();
    let mut x11 = String::new();
    for line in text.lines() {
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim();
            let val = v.trim().to_string();
            if key == "VC Keymap" {
                keymap = if val == "(unset)" || val == "n/a" || val == "unset" {
                    String::new()
                } else {
                    val
                };
            } else if key == "X11 Layout" {
                x11 = val;
            }
        }
    }
    (keymap, x11)
}

/// Parse `timedatectl show` key=value lines.
pub fn parse_key_values(text: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for line in text.lines() {
        if let Some((k, v)) = line.split_once('=') {
            map.insert(k.trim().to_string(), v.trim().to_string());
        }
    }
    map
}

/// Parse /etc/passwd-style records, ignoring malformed lines.
pub fn parse_passwd(text: &str) -> Vec<PasswdRecord> {
    let mut out = Vec::new();
    for line in text.lines() {
        let fields: Vec<&str> = line.split(':').collect();
        if fields.len() < 7 || fields[0].is_empty() {
            continue;
        }
        let uid = match fields[2].parse::<u32>() {
            Ok(v) => v,
            Err(_) => continue,
        };
        let gid = match fields[3].parse::<u32>() {
            Ok(v) => v,
            Err(_) => continue,
        };
        out.push(PasswdRecord {
            name: fields[0].to_string(),
            uid,
            gid,
            gecos: fields[4].split(',').next().unwrap_or("").to_string(),
            home: fields[5].to_string(),
            shell: fields[6].to_string(),
        });
    }
    out
}

/// Parse /etc/group-style records, ignoring malformed lines.
pub fn parse_groups(text: &str) -> Vec<GroupRecord> {
    let mut out = Vec::new();
    for line in text.lines() {
        let fields: Vec<&str> = line.split(':').collect();
        if fields.len() < 4 || fields[0].is_empty() {
            continue;
        }
        let gid = match fields[2].parse::<u32>() {
            Ok(v) => v,
            Err(_) => continue,
        };
        let members = fields[3]
            .split(',')
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
            .collect();
        out.push(GroupRecord {
            name: fields[0].to_string(),
            gid,
            members,
        });
    }
    out
}

/// Combine passwd and group records into human-account rows (root and
/// regular users, excluding system service accounts and nobody).
pub fn build_user_rows(passwd: &[PasswdRecord], groups: &[GroupRecord]) -> Vec<UserRow> {
    let mut rows = Vec::new();
    for p in passwd {
        if !(p.uid == 0 || (1000..=60000).contains(&p.uid)) {
            continue;
        }
        let mut ugroups: Vec<String> = Vec::new();
        for g in groups {
            if g.gid == p.gid || g.members.iter().any(|m| m == &p.name) {
                if !ugroups.contains(&g.name) {
                    ugroups.push(g.name.clone());
                }
            }
        }
        ugroups.sort();
        let admin = ugroups.iter().any(|g| g == "sudo" || g == "astra-tui");
        rows.push(UserRow {
            name: p.name.clone(),
            uid: p.uid,
            gid: p.gid,
            gecos: p.gecos.clone(),
            home: p.home.clone(),
            shell: p.shell.clone(),
            groups: ugroups,
            admin,
        });
    }
    rows.sort_by(|a, b| a.uid.cmp(&b.uid).then(a.name.cmp(&b.name)));
    rows
}

/// Parse `ps -eo pid=,ppid=,user=,pcpu=,pmem=,rss=,stat=,comm=` output.
pub fn parse_ps_processes(text: &str) -> Vec<ProcessRow> {
    let mut out = Vec::new();
    for line in text.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        if fields.len() < 8 {
            continue;
        }
        let pid = match fields[0].parse::<u32>() {
            Ok(v) => v,
            Err(_) => continue,
        };
        let ppid = fields[1].parse::<u32>().unwrap_or(0);
        let cpu = fields[3].replace(',', ".").parse::<f32>().unwrap_or(0.0);
        let mem = fields[4].replace(',', ".").parse::<f32>().unwrap_or(0.0);
        let rss_kb = fields[5].parse::<u64>().unwrap_or(0);
        out.push(ProcessRow {
            pid,
            ppid,
            user: fields[2].to_string(),
            cpu,
            mem,
            rss_kb,
            state: fields[6].to_string(),
            command: fields[7..].join(" "),
        });
    }
    out
}

/// Parse `apt-cache search` output ("name - description").
pub fn parse_apt_search(text: &str) -> Vec<PackageRow> {
    let mut out = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let (name, summary) = match line.split_once(" - ") {
            Some((n, s)) => (n.trim(), s.trim()),
            None => (line, ""),
        };
        if validate_package_name(name).is_ok() {
            out.push(PackageRow {
                name: name.to_string(),
                version: String::new(),
                size_kb: 0,
                summary: summary.to_string(),
            });
        }
    }
    out
}

/// Extract LANG=... from `localectl status` output.
pub fn parse_system_locale(text: &str) -> String {
    for line in text.lines() {
        if let Some((key, value)) = line.split_once(':') {
            if key.trim() == "System Locale" {
                for token in value.split_whitespace() {
                    if let Some(lang) = token.strip_prefix("LANG=") {
                        return lang.to_string();
                    }
                }
            }
        }
    }
    String::new()
}

/// Extract the default gateway IPv4 address from `ip route show default`.
pub fn parse_default_gateway(text: &str) -> Option<String> {
    for line in text.lines() {
        let tokens: Vec<&str> = line.split_whitespace().collect();
        if tokens.first().copied() != Some("default") {
            continue;
        }
        if let Some(pos) = tokens.iter().position(|t| *t == "via") {
            if let Some(gw) = tokens.get(pos + 1) {
                if validate_ipv4(gw).is_ok() {
                    return Some((*gw).to_string());
                }
            }
        }
    }
    None
}

/// Extract nameserver addresses from /etc/resolv.conf-style text.
pub fn parse_dns_servers(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        let mut parts = line.split_whitespace();
        if parts.next() != Some("nameserver") {
            continue;
        }
        if let Some(addr) = parts.next() {
            let valid = addr.contains(':') || validate_ipv4(addr).is_ok();
            if valid && !out.iter().any(|a| a == addr) {
                out.push(addr.to_string());
            }
        }
    }
    out
}

pub fn validate_ipv4(addr: &str) -> Result<(), String> {
    let addr = addr.trim();
    let parts: Vec<&str> = addr.split('.').collect();
    if parts.len() != 4 {
        return Err("Enter an IPv4 address such as 192.168.1.50.".into());
    }
    for part in parts {
        if part.is_empty() || !part.chars().all(|c| c.is_ascii_digit()) {
            return Err("IPv4 addresses contain four decimal octets.".into());
        }
        if part.len() > 1 && part.starts_with('0') {
            return Err("IPv4 octets must not have leading zeros.".into());
        }
        let value = part.parse::<u16>().map_err(|_| "IPv4 octet out of range.".to_string())?;
        if value > 255 {
            return Err("IPv4 octet out of range.".into());
        }
    }
    Ok(())
}

pub fn validate_ipv4_cidr(value: &str) -> Result<(), String> {
    let value = value.trim();
    let (addr, prefix) = value
        .split_once('/')
        .ok_or_else(|| "Enter an IPv4 address with prefix length, for example 192.168.1.50/24.".to_string())?;
    validate_ipv4(addr)?;
    if prefix.is_empty() || !prefix.chars().all(|c| c.is_ascii_digit()) {
        return Err("Prefix length must be a number from 0 to 32.".into());
    }
    let prefix = prefix.parse::<u8>().map_err(|_| "Prefix length must be a number from 0 to 32.".to_string())?;
    if prefix > 32 {
        return Err("Prefix length must be a number from 0 to 32.".into());
    }
    Ok(())
}

pub fn validate_optional_ipv4(value: &str) -> Result<(), String> {
    if value.trim().is_empty() {
        Ok(())
    } else {
        validate_ipv4(value)
    }
}

pub fn validate_ipv6(addr: &str) -> Result<(), String> {
    let addr = addr.trim();
    if addr.is_empty() || addr.len() > 45 {
        return Err("Enter an IPv6 address such as 2001:db8::10.".into());
    }
    if !addr.contains(':') {
        return Err("IPv6 addresses contain colons (for example 2001:db8::10).".into());
    }
    if addr.contains(":::") || addr.matches("::").count() > 1 {
        return Err("Invalid IPv6 address compression.".into());
    }
    if addr.starts_with(':') && !addr.starts_with("::") {
        return Err("Invalid IPv6 address.".into());
    }
    if addr.ends_with(':') && !addr.ends_with("::") {
        return Err("Invalid IPv6 address.".into());
    }
    if !addr
        .chars()
        .all(|c| c.is_ascii_hexdigit() || c == ':' || c == '.')
    {
        return Err("IPv6 addresses use hexadecimal digits, colons and optional dotted IPv4.".into());
    }
    Ok(())
}

pub fn validate_ipv6_cidr(value: &str) -> Result<(), String> {
    let value = value.trim();
    let (addr, prefix) = value
        .split_once('/')
        .ok_or_else(|| "Enter an IPv6 address with prefix length, for example 2001:db8::10/64.".to_string())?;
    validate_ipv6(addr)?;
    if prefix.is_empty() || !prefix.chars().all(|c| c.is_ascii_digit()) {
        return Err("IPv6 prefix length must be 0-128.".into());
    }
    let prefix = prefix.parse::<u16>().map_err(|_| "IPv6 prefix length must be 0-128.".to_string())?;
    if prefix > 128 {
        return Err("IPv6 prefix length must be 0-128.".into());
    }
    Ok(())
}

pub fn validate_dns_list(value: &str) -> Result<String, String> {
    let mut out: Vec<String> = Vec::new();
    for entry in value.split(|c: char| c == ',' || c.is_whitespace()) {
        let entry = entry.trim();
        if entry.is_empty() {
            continue;
        }
        if validate_ipv4(entry).is_err() && validate_ipv6(entry).is_err() {
            return Err(format!("'{entry}' is not a valid DNS server address."));
        }
        if !out.iter().any(|e| e == entry) {
            out.push(entry.to_string());
        }
    }
    if out.is_empty() {
        return Err("Enter one or more DNS server addresses separated by spaces or commas.".into());
    }
    Ok(out.join(" "))
}

pub fn validate_connection_name(name: &str) -> Result<(), String> {
    if name.is_empty() || name.len() > 128 {
        return Err("Connection names must be 1-128 characters.".into());
    }
    if name.starts_with('-') || name.chars().any(|c| c.is_control()) {
        return Err("Connection names must not start with '-' or contain control characters.".into());
    }
    Ok(())
}

pub fn validate_unit_name(unit: &str) -> Result<(), String> {
    if unit.is_empty() || unit.len() > 256 {
        return Err("Unit names must be 1-256 characters.".into());
    }
    let mut chars = unit.chars();
    let first = chars.next().unwrap_or(' ');
    if !first.is_ascii_alphanumeric() {
        return Err("Unit names start with a letter or digit.".into());
    }
    if !chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '@' | ':' | '-')) {
        return Err("Unit names use letters, digits, '_', '.', '@', ':' and '-'.".into());
    }
    if unit.contains("..") {
        return Err("Unit names must not contain '..'.".into());
    }
    Ok(())
}

pub fn validate_ping_host(host: &str) -> Result<(), String> {
    let host = host.trim();
    if host.is_empty() || host.len() > 253 {
        return Err("Enter a hostname or IP address.".into());
    }
    if validate_ipv4(host).is_ok() || validate_ipv6(host).is_ok() {
        return Ok(());
    }
    if host.starts_with('-') || host.starts_with('.') || host.ends_with('.') || host.contains("..") {
        return Err("Invalid hostname.".into());
    }
    if !host
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '.')
    {
        return Err("Hostnames use letters, digits, '-' and '.'.".into());
    }
    Ok(())
}

pub fn validate_signal_name(value: &str) -> Result<String, String> {
    let signal = value.trim().to_ascii_uppercase();
    let signal = signal.strip_prefix("SIG").unwrap_or(&signal).to_string();
    if matches!(
        signal.as_str(),
        "TERM" | "KILL" | "HUP" | "INT" | "USR1" | "USR2" | "CONT" | "STOP"
    ) {
        Ok(signal)
    } else {
        Err("Signal must be TERM, KILL, HUP, INT, USR1, USR2, CONT or STOP.".into())
    }
}

pub fn validate_nice_value(value: &str) -> Result<(), String> {
    let value = value.trim();
    match value.parse::<i16>() {
        Ok(v) if (-20..=19).contains(&v) => Ok(()),
        _ => Err("Niceness must be an integer from -20 to 19.".into()),
    }
}

pub fn validate_profile_spec(value: &str) -> Result<(String, String, String), String> {
    let parts: Vec<&str> = value.split_whitespace().collect();
    if parts.len() != 3 {
        return Err("Enter 'NAME TYPE DEVICE' (for example office ethernet eth0).".into());
    }
    let (name, kind, device) = (parts[0], parts[1], parts[2]);
    validate_connection_name(name)?;
    if !matches!(kind, "ethernet" | "wifi") {
        return Err("Connection type must be ethernet or wifi.".into());
    }
    if device.is_empty()
        || device.len() > 16
        || !device.chars().next().map(|c| c.is_ascii_alphanumeric()).unwrap_or(false)
        || !device
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '-'))
    {
        return Err("Device must be an interface name such as eth0.".into());
    }
    Ok((name.to_string(), kind.to_string(), device.to_string()))
}

const RESERVED_USERNAMES: [&str; 19] = [
    "root", "daemon", "bin", "sys", "sync", "games", "man", "lp", "mail", "news", "uucp", "proxy",
    "www-data", "backup", "list", "irc", "_apt", "nobody", "systemd-network",
];

pub fn validate_account_name(name: &str) -> Result<(), String> {
    let name = name.trim();
    if name.is_empty() || name.len() > 32 {
        return Err("Usernames must be 1-32 characters.".into());
    }
    let mut chars = name.chars();
    let first = chars.next().unwrap_or(' ');
    if !(first.is_ascii_lowercase() || first == '_') {
        return Err("Usernames start with a lowercase letter or '_'.".into());
    }
    if !chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '-') {
        return Err("Use lowercase letters, digits, '_' or '-' in usernames.".into());
    }
    if RESERVED_USERNAMES.contains(&name) || name == "systemd-timesync" {
        return Err(format!("'{name}' is reserved for a system account."));
    }
    Ok(())
}

pub fn validate_group_name(name: &str) -> Result<(), String> {
    let name = name.trim();
    if name.is_empty() || name.len() > 32 {
        return Err("Group names must be 1-32 characters.".into());
    }
    let mut chars = name.chars();
    let first = chars.next().unwrap_or(' ');
    if !(first.is_ascii_lowercase() || first == '_') {
        return Err("Group names start with a lowercase letter or '_'.".into());
    }
    if !chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '-') {
        return Err("Use lowercase letters, digits, '_' or '-' in group names.".into());
    }
    Ok(())
}

pub fn validate_password_value(password: &str) -> Result<(), String> {
    let count = password.chars().count();
    if count < 6 {
        return Err("Passwords must contain at least 6 characters.".into());
    }
    if count > 128 {
        return Err("Passwords must be at most 128 characters.".into());
    }
    if password.chars().any(|c| c.is_control() || c == ':') {
        return Err("Passwords must not contain control characters or ':'.".into());
    }
    Ok(())
}

pub fn validate_fullname(name: &str) -> Result<(), String> {
    let name = name.trim();
    if name.is_empty() || name.chars().count() > 64 {
        return Err("Enter a full name of 1-64 characters.".into());
    }
    if name.chars().any(|c| c.is_control() || c == ':') {
        return Err("Full names must not contain control characters or ':'.".into());
    }
    Ok(())
}

pub fn account_exists_in_passwd(text: &str, name: &str) -> bool {
    text.lines().any(|line| line.split(':').next() == Some(name))
}

pub fn group_exists_in_group_file(text: &str, name: &str) -> bool {
    text.lines().any(|line| line.split(':').next() == Some(name))
}

/// True when a local account belongs to a local group either as its primary
/// GID or as a listed supplementary member.
pub fn user_in_group_in_files(passwd_text: &str, group_text: &str, user: &str, group: &str) -> bool {
    let passwd = parse_passwd(passwd_text);
    let Some(account) = passwd.iter().find(|p| p.name == user) else {
        return false;
    };
    let groups = parse_groups(group_text);
    let Some(record) = groups.iter().find(|g| g.name == group) else {
        return false;
    };
    record.gid == account.gid || record.members.iter().any(|m| m == user)
}

/// Validate a package name for apt-get.
pub fn validate_package_name(name: &str) -> Result<(), String> {
    let name = name.trim();
    if name.is_empty() {
        return Err("Enter a package name.".into());
    }
    if name.len() > 80 {
        return Err("Package name is too long.".into());
    }
    let mut chars = name.chars();
    let first = chars.next().unwrap();
    if !(first.is_ascii_alphanumeric()) {
        return Err("Package names start with a letter or digit.".into());
    }
    if name
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'))
    {
        Ok(())
    } else {
        Err("Use only letters, digits, '+', '-' and '.' in a package name.".into())
    }
}

/// Validate a DNS-style hostname label.
pub fn validate_hostname(name: &str) -> Result<(), String> {
    let name = name.trim();
    if name.is_empty() || name.len() > 63 {
        return Err("Hostname must be 1-63 characters.".into());
    }
    if name.eq_ignore_ascii_case("localhost") {
        return Err("'localhost' is reserved.".into());
    }
    let valid = name
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '-')
        && !name.starts_with('-')
        && !name.ends_with('-');
    if valid {
        Ok(())
    } else {
        Err("Use letters, digits and hyphens; start and end with a letter or digit.".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn os_release_parses_quotes_and_ignores_comments() {
        let text = "# comment\nID=astra\nPRETTY_NAME=\"Astra OS 0.1.0\"\nVERSION_CODENAME=trixie\n";
        let map = parse_os_release(text);
        assert_eq!(map.get("ID").map(String::as_str), Some("astra"));
        assert_eq!(map.get("PRETTY_NAME").map(String::as_str), Some("Astra OS 0.1.0"));
        assert_eq!(map.get("VERSION_CODENAME").map(String::as_str), Some("trixie"));
    }

    #[test]
    fn cpu_stats_and_percent() {
        let a = parse_cpu_stat("cpu  100 0 50 850 0 0 0 0 0 0\ncpu0 1 2 3 4\n").unwrap();
        assert_eq!(a, CpuSample { total: 1000, idle: 850 });
        let b = parse_cpu_stat("cpu  150 0 60 890 0 0 0 0 0 0\n").unwrap();
        // delta total = 100, delta idle = 40 → busy 60 → 60.0%
        let p = cpu_percent(&a, &b).unwrap();
        assert!((p - 60.0).abs() < 0.1);
        assert!(cpu_percent(&a, &a).is_none());
    }

    #[test]
    fn meminfo_and_df_parsing() {
        let (t, a) = parse_meminfo("MemTotal:       2048000 kB\nMemFree: 10 kB\nMemAvailable:    512000 kB\n");
        assert_eq!((t, a), (2_048_000, 512_000));
        let df = parse_df_root("Filesystem 1024-blocks Used Available Capacity Mounted on\noverlay 1000 400 600 40% /\n");
        let r = df.unwrap();
        assert_eq!(r.filesystem, "overlay");
        assert_eq!(r.total_kb, 1000);
        assert_eq!(r.percent, "40%");
    }

    #[test]
    fn formatting_helpers() {
        assert_eq!(format_bytes(512), "512 B");
        assert_eq!(format_bytes(2048), "2.0 KiB");
        assert_eq!(format_bytes(5 * 1024 * 1024 * 1024), "5.0 GiB");
        assert_eq!(format_duration(3725), "1h 2m");
        assert_eq!(format_duration(42), "42s");
    }

    #[test]
    fn nmcli_terse_escaping() {
        assert_eq!(split_nmcli_terse(r"wlan0:wifi:connected:Home\:Net"), vec!["wlan0", "wifi", "connected", "Home:Net"]);
        let devs = parse_nmcli_devices("eth0:ethernet:connected:Wired connection 1\nwlan0:wifi:disconnected:\n");
        assert_eq!(devs.len(), 2);
        assert_eq!(devs[1].connection, "");
    }

    #[test]
    fn wifi_list_dedupes_sorts_and_normalises() {
        let text = " :Cafe\\:Guest:40:WPA2\n*:HomeNet:72:WPA2\n :Cafe\\:Guest:90:WPA2\n :OpenNet:55:\n : :10:WPA2\n";
        let wifi = parse_wifi_list(text);
        assert_eq!(wifi.len(), 3);
        assert_eq!(wifi[0].ssid, "HomeNet");
        assert!(wifi[0].in_use);
        assert_eq!(wifi[1].ssid, "Cafe:Guest");
        assert_eq!(wifi[1].signal, 90);
        assert_eq!(wifi[1].security, "WPA2");
        assert!(wifi[2].is_open());
    }

    #[test]
    fn dpkg_rows_and_package_validation() {
        let rows = parse_dpkg_rows("bash\t5.2-1\t1500\tGNU Bourne Again SHell\nbroken\n");
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].name, "bash");
        assert_eq!(rows[0].size_kb, 1500);
        assert!(validate_package_name("htop").is_ok());
        assert!(validate_package_name("g++").is_ok());
        assert!(validate_package_name("-oops").is_err());
        assert!(validate_package_name("foo;rm").is_err());
        assert!(validate_package_name("").is_err());
    }

    #[test]
    fn hostname_validation() {
        assert!(validate_hostname("astra-box").is_ok());
        assert!(validate_hostname("astra").is_ok());
        assert!(validate_hostname("localhost").is_err());
        assert!(validate_hostname("-bad").is_err());
        assert!(validate_hostname("bad_").is_err());
        assert!(validate_hostname("").is_err());
    }

    #[test]
    fn services_merge_unit_states() {
        let units = "NetworkManager.service loaded active running Network Manager\nssh.service loaded inactive dead OpenBSD Secure Shell server\n";
        let files = "NetworkManager.service enabled enabled\nssh.service disabled enabled\n";
        let rows = parse_services(units, files);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].unit, "NetworkManager.service");
        assert_eq!(rows[0].enabled, "enabled");
        assert_eq!(rows[1].active, "inactive");
        assert_eq!(rows[1].description, "OpenBSD Secure Shell server");
    }

    #[test]
    fn lsblk_pairs_parse_escaped_values() {
        let text = "NAME=\"vda\" SIZE=\"8589934592\" TYPE=\"disk\" MODEL=\"Virtio Block Device\"\nNAME=\"vda2\" SIZE=\"7516192768\" TYPE=\"part\" FSTYPE=\"ext4\" LABEL=\"ASTRA_ROOT\" MOUNTPOINTS=\"/\"\n";
        let rows = parse_storage(text);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].model, "Virtio Block Device");
        assert_eq!(rows[1].label, "ASTRA_ROOT");
        assert_eq!(rows[1].mountpoints, "/");
    }

    #[test]
    fn localectl_and_key_values() {
        let (km, x11) = parse_localectl("System Locale: LANG=en_US.UTF-8\n    VC Keymap: us\n   X11 Layout: us\n");
        assert_eq!(km, "us");
        assert_eq!(x11, "us");
        let (unset_km, _) = parse_localectl("   System Locale: LANG=C.UTF-8\n    VC Keymap: (unset)\n");
        assert_eq!(unset_km, "");
        assert_eq!(parse_system_locale("   System Locale: LANG=en_US.UTF-8\n    VC Keymap: us\n"), "en_US.UTF-8");
        let kv = parse_key_values("Timezone=UTC\nNTP=yes\n");
        assert_eq!(kv.get("NTP").map(String::as_str), Some("yes"));
    }

    #[test]
    fn users_and_groups_parsing() {
        let passwd = "root:x:0:0:root:/root:/bin/bash\n\
                      daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin\n\
                      astra:x:1000:1000:Astra User,,,:/home/astra:/bin/bash\n\
                      broken:x:notnum:0::/home/broken:/bin/sh\n";
        let groups = "root:x:0:\nastra:x:1000:\nsudo:x:27:astra\nadm:x:4:astra\nbroken:x:bad:astra\n";
        let p = parse_passwd(passwd);
        assert_eq!(p.len(), 3);
        assert_eq!(p[2].gecos, "Astra User");
        let g = parse_groups(groups);
        assert_eq!(g.len(), 4);
        let users = build_user_rows(&p, &g);
        assert_eq!(users.len(), 2);
        assert_eq!(users[0].name, "root");
        assert_eq!(users[1].name, "astra");
        assert!(users[1].admin);
        assert!(users[1].groups.contains(&"adm".to_string()));
        assert!(!users[0].admin);
        assert!(account_exists_in_passwd(passwd, "astra"));
        assert!(!account_exists_in_passwd(passwd, "nobody"));
        assert!(group_exists_in_group_file(groups, "sudo"));
        assert!(!group_exists_in_group_file(groups, "docker"));
        assert!(user_in_group_in_files(passwd, groups, "astra", "sudo"));
        assert!(user_in_group_in_files(passwd, groups, "astra", "astra"));
        assert!(!user_in_group_in_files(passwd, groups, "root", "sudo"));
        assert!(!user_in_group_in_files(passwd, groups, "missing", "sudo"));
        assert!(!user_in_group_in_files(passwd, groups, "astra", "docker"));
    }

    #[test]
    fn process_parsing() {
        let text = "    1     0 root      0.1  0.2   1024 S systemd\n 1234     1 astra     12.5  3.4  65536 R bash\nbad line here\n";
        let rows = parse_ps_processes(text);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].pid, 1);
        assert_eq!(rows[0].command, "systemd");
        assert_eq!(rows[1].ppid, 1);
        assert_eq!(rows[1].user, "astra");
        assert!((rows[1].cpu - 12.5).abs() < 0.01);
        assert_eq!(rows[1].rss_kb, 65536);
    }

    #[test]
    fn account_password_and_search_validation() {
        assert!(validate_account_name("astra").is_ok());
        assert!(validate_account_name("_svc").is_ok());
        assert!(validate_account_name("root").is_err());
        assert!(validate_account_name("Upper").is_err());
        assert!(validate_account_name("bad name").is_err());
        assert!(validate_group_name("astra-tui").is_ok());
        assert!(validate_group_name("sudo").is_ok());
        assert!(validate_group_name("Bad Group").is_err());
        assert!(validate_password_value("secret1").is_ok());
        assert!(validate_password_value("short").is_err());
        assert!(validate_password_value("bad:password").is_err());
        assert!(validate_fullname("Astra User").is_ok());
        assert!(validate_fullname("Bad: Name").is_err());
        let results = parse_apt_search("htop - interactive process viewer\nvim-tiny - Vi IMproved\nnot a package\n");
        assert_eq!(results.len(), 2);
        assert_eq!(results[0].name, "htop");
        assert_eq!(results[0].summary, "interactive process viewer");
    }

    #[test]
    fn network_diagnostics_parsing_and_validation() {
        let route = "default via 192.168.1.1 dev eth0 proto dhcp metric 100\n10.0.0.0/8 dev eth0\n";
        assert_eq!(parse_default_gateway(route).as_deref(), Some("192.168.1.1"));
        assert_eq!(parse_default_gateway("10.0.0.0/8 dev eth0\n"), None);
        let resolv = "# comment\nnameserver 192.168.1.1\nnameserver 9.9.9.9\nnameserver 192.168.1.1\nsearch lan\n";
        assert_eq!(
            parse_dns_servers(resolv),
            vec!["192.168.1.1".to_string(), "9.9.9.9".to_string()]
        );
        assert!(validate_ipv4("192.168.1.50").is_ok());
        assert!(validate_ipv4("256.1.1.1").is_err());
        assert!(validate_ipv4("192.168.01.1").is_err());
        assert!(validate_ipv4("not-an-ip").is_err());
        assert!(validate_ipv4_cidr("192.168.1.50/24").is_ok());
        assert!(validate_ipv4_cidr("192.168.1.50/33").is_err());
        assert!(validate_ipv4_cidr("192.168.1.50").is_err());
        assert!(validate_optional_ipv4("").is_ok());
        assert!(validate_optional_ipv4("192.168.1.1").is_ok());
        assert!(validate_optional_ipv4("bad").is_err());
    }

    #[test]
    fn storage_mount_helpers() {
        let text = "NAME=\"vdb1\" PATH=\"/dev/vdb1\" SIZE=\"1073741824\" TYPE=\"part\" FSTYPE=\"ext4\" LABEL=\"DATA\" MOUNTPOINTS=\"\"\n\
                    NAME=\"vda2\" PATH=\"/dev/vda2\" SIZE=\"1073741824\" TYPE=\"part\" FSTYPE=\"ext4\" MOUNTPOINTS=\"/\"\n\
                    NAME=\"vdb2\" PATH=\"/dev/vdb2\" SIZE=\"1073741824\" TYPE=\"part\" FSTYPE=\"vfat\" MOUNTPOINTS=\"/mnt/usb\"\n";
        let rows = parse_storage(text);
        assert_eq!(rows[0].path, "/dev/vdb1");
        assert!(rows[0].can_mount());
        assert_eq!(rows[1].safe_unmount_target(), None);
        assert!(!rows[1].can_mount());
        assert_eq!(rows[2].safe_unmount_target().as_deref(), Some("/mnt/usb"));
        assert_eq!(mount_dir_for("vdb1"), "/mnt/astra/vdb1");
        assert_eq!(mount_dir_for("bad/name"), "/mnt/astra/bad_name");
        assert_eq!(mount_dir_for(""), "/mnt/astra/volume");
    }

    #[test]
    fn swap_and_luks_storage_helpers() {
        let swaps = parse_proc_swaps(
            "Filename\t\t\t\tType\t\tSize\t\tUsed\t\tPriority\n\
             /dev/vdb2                               partition\t262140\t\t0\t\t-2\n\
             /swapfile                               file\t\t524284\t\t1024\t\t-3\n\
             malformed line\n",
        );
        assert_eq!(swaps.len(), 2);
        assert_eq!(swaps[0].path, "/dev/vdb2");
        assert_eq!(swaps[0].kind, "partition");
        assert_eq!(swaps[0].size_kb, 262140);
        assert_eq!(swaps[1].kind, "file");
        assert_eq!(swaps[1].used_kb, 1024);
        assert_eq!(swaps[1].priority, -3);

        let text = "NAME=\"vdb2\" PATH=\"/dev/vdb2\" SIZE=\"268435456\" TYPE=\"part\" FSTYPE=\"swap\" MOUNTPOINTS=\"[SWAP]\"\n\
                    NAME=\"vdb3\" PATH=\"/dev/vdb3\" SIZE=\"268435456\" TYPE=\"part\" FSTYPE=\"crypto_LUKS\" MOUNTPOINTS=\"\"\n\
                    NAME=\"vdb4\" PATH=\"/dev/vdb4\" SIZE=\"268435456\" TYPE=\"part\" FSTYPE=\"ext4\" MOUNTPOINTS=\"\"\n\
                    NAME=\"vdb5\" PATH=\"/dev/vdb5\" SIZE=\"268435456\" TYPE=\"part\" FSTYPE=\"ext4\" MOUNTPOINTS=\"/mnt/data\"\n";
        let rows = parse_storage(text);
        assert!(rows[0].is_swap());
        assert!(!rows[0].can_mount());
        assert!(!rows[0].can_check_filesystem());
        assert!(!rows[1].can_mount());
        assert!(!rows[1].can_check_filesystem());
        assert!(rows[2].can_check_filesystem());
        assert!(!rows[2].is_mounted());
        assert!(rows[3].is_mounted());
        assert_eq!(rows[3].safe_unmount_target().as_deref(), Some("/mnt/data"));
    }

    #[test]
    fn nmcli_connections_parse_escaped_names() {
        let rows = parse_nmcli_connections(
            "Wired connection 1:1111-aaaa:802-3-ethernet:eth0:yes\n\
             Office\\:Guest:2222-bbbb:802-11-wireless::no\n\
             malformed\n",
        );
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].name, "Office:Guest");
        assert_eq!(rows[0].kind, "802-11-wireless");
        assert_eq!(rows[0].autoconnect, "no");
        assert_eq!(rows[1].name, "Wired connection 1");
        assert_eq!(rows[1].device, "eth0");
    }

    #[test]
    fn process_filter_tree_and_zombie_detection() {
        let rows = vec![
            ProcessRow { pid: 2, ppid: 1, user: "root".into(), cpu: 0.0, mem: 0.0, rss_kb: 1, state: "S".into(), command: "kthreadd".into() },
            ProcessRow { pid: 10, ppid: 1, user: "astra".into(), cpu: 1.0, mem: 2.0, rss_kb: 100, state: "S".into(), command: "bash".into() },
            ProcessRow { pid: 11, ppid: 10, user: "astra".into(), cpu: 0.1, mem: 0.1, rss_kb: 10, state: "Z".into(), command: "sleep".into() },
            ProcessRow { pid: 12, ppid: 10, user: "astra".into(), cpu: 0.1, mem: 0.1, rss_kb: 10, state: "R".into(), command: "ps".into() },
        ];
        let filtered = filter_processes(&rows, "ASTRA");
        assert_eq!(filtered.len(), 3);
        assert_eq!(filter_processes(&rows, "11").len(), 1);
        assert_eq!(filter_processes(&rows, "").len(), 4);
        let tree = build_process_tree(&rows);
        assert_eq!(tree.len(), 4);
        let bash = tree.iter().find(|t| t.row.pid == 10).unwrap();
        assert_eq!(bash.depth, 0);
        let sleep = tree.iter().find(|t| t.row.pid == 11).unwrap();
        assert_eq!(sleep.depth, 1);
        let ps_row = tree.iter().find(|t| t.row.pid == 12).unwrap();
        assert_eq!(ps_row.depth, 1);
    }

    #[test]
    fn cycle10_network_process_and_unit_validators() {
        assert!(validate_ipv6("2001:db8::10").is_ok());
        assert!(validate_ipv6("::1").is_ok());
        assert!(validate_ipv6("not-an-ip").is_err());
        assert!(validate_ipv6("2001:::1").is_err());
        assert!(validate_ipv6_cidr("2001:db8::10/64").is_ok());
        assert!(validate_ipv6_cidr("2001:db8::10/129").is_err());
        assert_eq!(validate_dns_list("1.1.1.1, 8.8.8.8 2001:4860:4860::8888").unwrap(), "1.1.1.1 8.8.8.8 2001:4860:4860::8888");
        assert!(validate_dns_list("1.1.1.1 bad").is_err());
        assert!(validate_dns_list("").is_err());
        assert!(validate_connection_name("Wired connection 1").is_ok());
        assert!(validate_connection_name("-bad").is_err());
        assert!(validate_connection_name("bad\nname").is_err());
        assert!(validate_unit_name("astra-test.service").is_ok());
        assert!(validate_unit_name("bad/unit").is_err());
        assert!(validate_unit_name("..bad").is_err());
        assert!(validate_ping_host("example.com").is_ok());
        assert!(validate_ping_host("10.0.2.2").is_ok());
        assert!(validate_ping_host("bad host;rm").is_err());
        assert_eq!(validate_signal_name("sigterm").unwrap(), "TERM");
        assert!(validate_signal_name("BOGUS").is_err());
        assert!(validate_nice_value("5").is_ok());
        assert!(validate_nice_value("-20").is_ok());
        assert!(validate_nice_value("20").is_err());
        let spec = validate_profile_spec("office ethernet eth0").unwrap();
        assert_eq!(spec.0, "office");
        assert_eq!(spec.1, "ethernet");
        assert_eq!(spec.2, "eth0");
        assert!(validate_profile_spec("office wifi").is_err());
        assert!(validate_profile_spec("office bogus eth0").is_err());
    }
}
