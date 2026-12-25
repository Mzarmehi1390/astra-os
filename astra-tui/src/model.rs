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
    pub size: u64,
    pub kind: String,
    pub fstype: String,
    pub label: String,
    pub mountpoints: String,
    pub model: String,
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

pub fn parse_storage(text: &str) -> Vec<StorageRow> {
    parse_lsblk_pairs(text)
        .into_iter()
        .map(|m| StorageRow {
            name: m.get("NAME").cloned().unwrap_or_default(),
            size: m.get("SIZE").and_then(|v| v.parse::<u64>().ok()).unwrap_or(0),
            kind: m.get("TYPE").cloned().unwrap_or_default(),
            fstype: m.get("FSTYPE").cloned().unwrap_or_default(),
            label: m.get("LABEL").cloned().unwrap_or_default(),
            mountpoints: m.get("MOUNTPOINTS").cloned().unwrap_or_default().replace('\n', ", "),
            model: m.get("MODEL").cloned().unwrap_or_default(),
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
                keymap = val;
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
        let kv = parse_key_values("Timezone=UTC\nNTP=yes\n");
        assert_eq!(kv.get("NTP").map(String::as_str), Some("yes"));
    }
}
