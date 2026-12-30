//! Live system data collection for the Astra Control Center. All values come
//! from real files, /proc, /sys or installed system tools.

use crate::model::*;
use std::fs;
use std::process::Command;

pub fn read_trim(path: &str) -> Option<String> {
    fs::read_to_string(path).ok().map(|s| s.trim().to_string())
}

pub fn run_capture(program: &str, args: &[&str]) -> Result<String, String> {
    match Command::new(program).args(args).output() {
        Ok(out) if out.status.success() => Ok(String::from_utf8_lossy(&out.stdout).into_owned()),
        Ok(out) => {
            let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
            if stderr.is_empty() {
                Err(format!("{program} exited with {}", out.status))
            } else {
                Err(format!("{program}: {}", stderr.lines().next().unwrap_or("failed")))
            }
        }
        Err(e) => Err(format!("cannot run {program}: {e}")),
    }
}

#[derive(Clone, Debug, Default)]
pub struct SystemInfo {
    pub os_pretty: String,
    pub os_version: String,
    pub kernel: String,
    pub arch: String,
    pub hostname: String,
    pub mode: String,
    pub live: bool,
    pub persistent: bool,
    pub uptime_secs: u64,
    pub load: String,
    pub cpu_model: String,
    pub cpu_cores: usize,
    pub mem_total_kb: u64,
    pub mem_avail_kb: u64,
    pub cpu_usage: Option<f32>,
    pub cpu_sample: Option<CpuSample>,
    pub root: Option<RootUsage>,
    pub addresses: Vec<String>,
    pub failed_units: usize,
    pub installed_packages: Option<usize>,
    pub dmi_vendor: String,
    pub dmi_product: String,
    pub dmi_bios: String,
    pub cmdline: String,
    pub pci_devices: Vec<String>,
    pub usb_devices: Vec<String>,
}

fn cpu_model_from_cpuinfo(text: &str) -> String {
    for line in text.lines() {
        if let Some((key, value)) = line.split_once(':') {
            let k = key.trim();
            if k == "model name" || k == "Model" || k == "Hardware" || k == "Processor" {
                let v = value.trim();
                if !v.is_empty() && v != "0" {
                    return v.to_string();
                }
            }
        }
    }
    if let Some(model) = read_trim("/sys/firmware/devicetree/base/model") {
        if !model.is_empty() {
            return model;
        }
    }
    "Unknown CPU".to_string()
}

fn dmi(name: &str) -> String {
    read_trim(&format!("/sys/class/dmi/id/{name}")).unwrap_or_default()
}

fn arch_name() -> String {
    match std::env::consts::ARCH {
        "x86_64" => "amd64 (x86_64)".to_string(),
        "aarch64" => "arm64 (aarch64)".to_string(),
        other => other.to_string(),
    }
}

fn read_cmdline() -> String {
    fs::read_to_string("/proc/cmdline").unwrap_or_default().trim().to_string()
}

fn read_cpu_sample() -> Option<CpuSample> {
    fs::read_to_string("/proc/stat").ok().and_then(|t| parse_cpu_stat(&t))
}

fn count_failed_units() -> usize {
    run_capture("systemctl", &["--failed", "--no-legend", "--plain"])
        .map(|s| s.lines().filter(|l| !l.trim().is_empty()).count())
        .unwrap_or(0)
}

fn count_packages() -> Option<usize> {
    run_capture("dpkg-query", &["-W", "-f=${Package}\\n"])
        .ok()
        .map(|s| s.lines().filter(|l| !l.trim().is_empty()).count())
}

impl SystemInfo {
    /// Collect a full snapshot. `prev` is the previous CPU sample so a usage
    /// percentage can be computed when one is available.
    pub fn collect(prev: Option<&CpuSample>) -> Self {
        let mut info = SystemInfo::default();
        let os = fs::read_to_string("/etc/os-release").unwrap_or_default();
        let os_map = parse_os_release(&os);
        info.os_pretty = os_map
            .get("PRETTY_NAME")
            .cloned()
            .unwrap_or_else(|| "Astra OS".to_string());
        info.os_version = os_map.get("VERSION_ID").cloned().unwrap_or_default();
        info.kernel = read_trim("/proc/sys/kernel/osrelease").unwrap_or_else(|| "unknown".to_string());
        info.arch = arch_name();
        info.hostname = read_trim("/proc/sys/kernel/hostname").unwrap_or_else(|| "unknown".to_string());
        info.cmdline = read_cmdline();
        info.live = info.cmdline.split_whitespace().any(|p| p == "boot=live");
        let mounts = fs::read_to_string("/proc/mounts").unwrap_or_default();
        info.persistent = info.live && (mounts.contains("/run/live/persistence") || mounts.contains("/lib/live/mount/persistence"));
        info.mode = if info.live {
            if info.persistent { "Live · persistent".to_string() } else { "Live".to_string() }
        } else {
            "Installed".to_string()
        };
        info.load = read_trim("/proc/loadavg")
            .map(|s| s.split_whitespace().take(3).collect::<Vec<_>>().join(" "))
            .unwrap_or_else(|| "unknown".to_string());
        info.uptime_secs = fs::read_to_string("/proc/uptime")
            .ok()
            .and_then(|s| s.split_whitespace().next().and_then(|v| v.parse::<f64>().ok()))
            .map(|v| v as u64)
            .unwrap_or(0);
        info.cpu_model = fs::read_to_string("/proc/cpuinfo")
            .map(|t| cpu_model_from_cpuinfo(&t))
            .unwrap_or_else(|_| "Unknown CPU".to_string());
        info.cpu_cores = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(1);
        if let Ok(mem) = fs::read_to_string("/proc/meminfo") {
            let (t, a) = parse_meminfo(&mem);
            info.mem_total_kb = t;
            info.mem_avail_kb = a;
        }
        info.cpu_sample = read_cpu_sample();
        if let (Some(p), Some(c)) = (prev, info.cpu_sample.as_ref()) {
            info.cpu_usage = cpu_percent(p, c);
        }
        info.root = run_capture("df", &["-P", "-k", "/"])
            .ok()
            .and_then(|t| parse_df_root(&t));
        info.addresses = run_capture("ip", &["-brief", "addr", "show", "scope", "global"])
            .map(|s| s.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect())
            .unwrap_or_default();
        info.failed_units = count_failed_units();
        info.installed_packages = count_packages();
        info.dmi_vendor = dmi("sys_vendor");
        info.dmi_product = dmi("product_name");
        info.dmi_bios = dmi("bios_version");
        info.pci_devices = run_capture("lspci", &["-nn"])
            .map(|s| s.lines().take(24).map(|l| l.to_string()).collect())
            .unwrap_or_default();
        info.usb_devices = run_capture("lsusb", &[])
            .map(|s| s.lines().take(16).map(|l| l.to_string()).collect())
            .unwrap_or_default();
        info
    }

    /// Cheap refresh that only reads /proc (no subprocesses), used while the
    /// Overview module is visible so CPU and memory figures stay current
    /// without polling expensive system commands.
    pub fn refresh_dynamic(&mut self) {
        if let Ok(mem) = fs::read_to_string("/proc/meminfo") {
            let (t, a) = parse_meminfo(&mem);
            self.mem_total_kb = t;
            self.mem_avail_kb = a;
        }
        self.uptime_secs = fs::read_to_string("/proc/uptime")
            .ok()
            .and_then(|s| s.split_whitespace().next().and_then(|v| v.parse::<f64>().ok()))
            .map(|v| v as u64)
            .unwrap_or(self.uptime_secs);
        self.load = read_trim("/proc/loadavg")
            .map(|s| s.split_whitespace().take(3).collect::<Vec<_>>().join(" "))
            .unwrap_or_else(|| self.load.clone());
        if let Some(curr) = read_cpu_sample() {
            if let Some(prev) = self.cpu_sample.as_ref() {
                if let Some(pct) = cpu_percent(prev, &curr) {
                    self.cpu_usage = Some(pct);
                }
            }
            self.cpu_sample = Some(curr);
        }
    }

    pub fn mem_used_kb(&self) -> u64 {
        self.mem_total_kb.saturating_sub(self.mem_avail_kb)
    }

    pub fn mem_percent(&self) -> f64 {
        if self.mem_total_kb == 0 {
            0.0
        } else {
            (self.mem_used_kb() as f64 / self.mem_total_kb as f64 * 100.0).clamp(0.0, 100.0)
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct NetworkData {
    pub devices: Vec<NetDevice>,
    pub connections: Vec<SavedConnection>,
    pub wifi: Vec<WifiNetwork>,
    pub gateway: Option<String>,
    pub dns: Vec<String>,
    pub radio_on: bool,
    pub wifi_available: bool,
    pub error: Option<String>,
}

impl NetworkData {
    pub fn collect() -> Self {
        let mut data = NetworkData::default();
        match run_capture("nmcli", &["-t", "-f", "DEVICE,TYPE,STATE,CONNECTION", "device", "status"]) {
            Ok(text) => {
                data.devices = parse_nmcli_devices(&text);
                data.wifi_available = data.devices.iter().any(|d| d.kind == "wifi");
            }
            Err(e) => data.error = Some(e),
        }
        data.radio_on = run_capture("nmcli", &["radio", "wifi"])
            .map(|s| s.trim() == "enabled")
            .unwrap_or(false);
        match run_capture("nmcli", &["-t", "-f", "NAME,UUID,TYPE,DEVICE,AUTOCONNECT", "connection", "show"]) {
            Ok(text) => data.connections = parse_nmcli_connections(&text),
            Err(e) => {
                if data.error.is_none() {
                    data.error = Some(e);
                }
            }
        }
        data.gateway = run_capture("ip", &["route", "show", "default"])
            .ok()
            .and_then(|t| parse_default_gateway(&t));
        data.dns = fs::read_to_string("/etc/resolv.conf")
            .map(|t| parse_dns_servers(&t))
            .unwrap_or_default();
        if data.wifi_available {
            match run_capture(
                "nmcli",
                &["-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list", "--rescan", "no"],
            ) {
                Ok(text) => data.wifi = parse_wifi_list(&text),
                Err(e) => {
                    if data.error.is_none() {
                        data.error = Some(e);
                    }
                }
            }
        }
        data
    }

    pub fn active_wifi_device(&self) -> Option<String> {
        self.devices
            .iter()
            .find(|d| d.kind == "wifi" && d.state == "connected")
            .map(|d| d.device.clone())
    }

    pub fn active_wifi_ssid(&self) -> Option<&str> {
        self.wifi
            .iter()
            .find(|w| w.in_use)
            .map(|w| w.ssid.as_str())
    }

    /// An active connection that can be disconnected or reconfigured.
    pub fn active_connection(&self) -> Option<(String, String)> {
        self.devices
            .iter()
            .find(|d| d.state == "connected" && !d.connection.is_empty() && d.kind != "loopback")
            .map(|d| (d.device.clone(), d.connection.clone()))
    }

    pub fn connection_by_name(&self, name: &str) -> Option<SavedConnection> {
        self.connections.iter().find(|c| c.name == name).cloned()
    }
}

#[derive(Clone, Debug, Default)]
pub struct StorageData {
    pub rows: Vec<StorageRow>,
    pub swaps: Vec<SwapRow>,
    pub error: Option<String>,
}

impl StorageData {
    pub fn collect() -> Self {
        let swaps = fs::read_to_string("/proc/swaps")
            .map(|text| parse_proc_swaps(&text))
            .unwrap_or_default();
        match run_capture(
            "lsblk",
            &["-b", "-P", "-o", "NAME,PATH,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS,MODEL"],
        ) {
            Ok(text) => StorageData { rows: parse_storage(&text), swaps, error: None },
            Err(e) => StorageData { rows: Vec::new(), swaps, error: Some(e) },
        }
    }

    pub fn is_swap_active(&self, path: &str) -> bool {
        self.swaps.iter().any(|s| s.path == path)
    }
}

pub fn collect_users() -> Result<Vec<UserRow>, String> {
    let passwd = fs::read_to_string("/etc/passwd").map_err(|e| format!("cannot read /etc/passwd: {e}"))?;
    let group_text = fs::read_to_string("/etc/group").unwrap_or_default();
    Ok(build_user_rows(&parse_passwd(&passwd), &parse_groups(&group_text)))
}

pub fn collect_processes() -> Result<Vec<ProcessRow>, String> {
    let text = run_capture(
        "ps",
        &["-eo", "pid=,ppid=,user=,pcpu=,pmem=,rss=,stat=,comm=", "--sort=-pcpu"],
    )?;
    Ok(parse_ps_processes(&text))
}

pub fn existing_group(name: &str) -> bool {
    fs::read_to_string("/etc/group")
        .map(|t| group_exists_in_group_file(&t, name))
        .unwrap_or(false)
}

pub fn existing_account(name: &str) -> bool {
    fs::read_to_string("/etc/passwd")
        .map(|t| account_exists_in_passwd(&t, name))
        .unwrap_or(false)
}

pub fn user_in_group(user: &str, group: &str) -> bool {
    let passwd = match fs::read_to_string("/etc/passwd") {
        Ok(text) => text,
        Err(_) => return false,
    };
    let groups = match fs::read_to_string("/etc/group") {
        Ok(text) => text,
        Err(_) => return false,
    };
    user_in_group_in_files(&passwd, &groups, user, group)
}

pub fn collect_services() -> Result<Vec<ServiceRow>, String> {
    let units = run_capture(
        "systemctl",
        &["list-units", "--type=service", "--all", "--no-legend", "--no-pager", "--plain"],
    )?;
    let files = run_capture(
        "systemctl",
        &["list-unit-files", "--type=service", "--no-legend", "--no-pager", "--plain"],
    )
    .unwrap_or_default();
    Ok(parse_services(&units, &files))
}

#[derive(Clone, Debug, Default)]
pub struct SettingsData {
    pub hostname: String,
    pub timezone: String,
    pub ntp: bool,
    pub keymap: String,
    pub locale: String,
    pub timezones: Vec<String>,
    pub keymaps: Vec<String>,
    pub locales: Vec<String>,
    pub error: Option<String>,
}

impl SettingsData {
    pub fn collect() -> Self {
        let mut data = SettingsData::default();
        data.hostname = run_capture("hostnamectl", &["--static"])
            .map(|s| s.trim().to_string())
            .unwrap_or_else(|_| read_trim("/proc/sys/kernel/hostname").unwrap_or_default());

        match run_capture("timedatectl", &["show"]) {
            Ok(text) => {
                let map = parse_key_values(&text);
                data.timezone = map.get("Timezone").cloned().unwrap_or_default();
                data.ntp = matches!(map.get("NTP").map(String::as_str), Some("yes") | Some("true") | Some("1"));
            }
            Err(e) => {
                data.error = Some(e);
                data.timezone = read_trim("/etc/timezone").unwrap_or_else(|| "UTC".to_string());
            }
        }
        if data.timezone.is_empty() {
            data.timezone = "UTC".to_string();
        }

        if let Ok(text) = run_capture("localectl", &["status"]) {
            let (km, _x11) = parse_localectl(&text);
            data.keymap = km;
            data.locale = parse_system_locale(&text);
        }
        if data.locale.is_empty() {
            if let Ok(text) = fs::read_to_string("/etc/default/locale") {
                for line in text.lines() {
                    if let Some(v) = line.strip_prefix("LANG=") {
                        data.locale = v.trim().trim_matches('"').to_string();
                    }
                }
            }
        }
        if data.locale.is_empty() {
            data.locale = "C.UTF-8".to_string();
        }
        if data.keymap.is_empty() {
            if let Ok(text) = fs::read_to_string("/etc/default/keyboard") {
                for line in text.lines() {
                    if let Some(v) = line.strip_prefix("XKBLAYOUT=") {
                        data.keymap = v.trim_matches('"').to_string();
                    }
                }
            }
        }

        data.timezones = run_capture("timedatectl", &["list-timezones"])
            .map(|s| s.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect())
            .unwrap_or_default();
        data.keymaps = run_capture("localectl", &["list-keymaps"])
            .map(|s| s.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect())
            .unwrap_or_default();
        data.locales = run_capture("localectl", &["list-locales"])
            .map(|s| s.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect())
            .unwrap_or_default();
        if data.locales.is_empty() {
            data.locales = run_capture("locale", &["-a"])
                .map(|s| {
                    s.lines()
                        .map(|l| l.trim().replace(".utf8", ".UTF-8"))
                        .filter(|l| !l.is_empty())
                        .collect()
                })
                .unwrap_or_default();
        }
        data
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn read_trim_handles_missing_file() {
        assert!(read_trim("/definitely/not/a/real/path/astra").is_none());
    }

    #[test]
    fn run_capture_reports_errors() {
        let err = run_capture("/definitely/not/a/real/binary", &[]).unwrap_err();
        assert!(err.contains("cannot run"));
    }

    #[test]
    fn cpu_model_extracts_common_fields() {
        let text = "processor\t: 0\nmodel name\t: Example CPU 9000\n";
        assert_eq!(cpu_model_from_cpuinfo(text), "Example CPU 9000");
        assert_eq!(cpu_model_from_cpuinfo("processor : 0\n"), "Unknown CPU");
    }
}
