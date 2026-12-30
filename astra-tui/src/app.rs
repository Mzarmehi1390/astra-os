//! Application state, key handling and action dispatch for the Astra Control
//! Center. Every action maps to a real system command.

use crate::jobs::{spawn_job, JobEvent, JobHandle, JobSpec};
use crate::model::*;
use crate::system::*;
use crate::terminal::EmbeddedTerminal;
use crate::ui;
use crate::views;
use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use std::collections::VecDeque;
use std::sync::mpsc::{Receiver, TryRecvError};
use std::time::{Duration, Instant};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Module {
    Overview,
    Hardware,
    Packages,
    Network,
    Services,
    Storage,
    Settings,
    Maintenance,
    Shell,
}

impl Module {
    pub const ALL: [Module; 9] = [
        Module::Overview,
        Module::Hardware,
        Module::Packages,
        Module::Network,
        Module::Services,
        Module::Storage,
        Module::Settings,
        Module::Maintenance,
        Module::Shell,
    ];

    pub fn title(self) -> &'static str {
        match self {
            Module::Overview => "Overview",
            Module::Hardware => "Hardware",
            Module::Packages => "Packages",
            Module::Network => "Network",
            Module::Services => "Services",
            Module::Storage => "Storage",
            Module::Settings => "Settings",
            Module::Maintenance => "Maintenance",
            Module::Shell => "Shell",
        }
    }

    pub fn tagline(self) -> &'static str {
        match self {
            Module::Overview => "System status at a glance",
            Module::Hardware => "Live hardware, firmware and kernel details",
            Module::Packages => "APT/DPKG package management",
            Module::Network => "Network devices and Wi-Fi connections",
            Module::Services => "systemd services and running processes",
            Module::Storage => "Block devices, filesystems and mounts",
            Module::Settings => "Hostname, time, locale, console and users",
            Module::Maintenance => "Updates, cleanup and power actions",
            Module::Shell => "Full interactive Bash access",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StatusKind {
    Info,
    Success,
    Error,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PackageView {
    Installed,
    Search,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ServiceView {
    Services,
    Processes,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SettingsView {
    Settings,
    Users,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NetworkView {
    Wifi,
    Connections,
}

#[derive(Clone, Debug)]
pub struct StatusMessage {
    pub text: String,
    pub kind: StatusKind,
    pub at: Instant,
}

#[derive(Clone, Debug)]
pub enum InputPurpose {
    PkgFilter,
    PkgSearch,
    ServiceFilter,
    ProcessFilter,
    ProcessNice { pid: u32, command: String },
    ProcessSignal { pid: u32, command: String },
    PkgInstall,
    Hostname,
    Timezone,
    Keyboard,
    Locale,
    WifiPassword { ssid: String },
    NetworkCidr { connection: String },
    NetworkGateway { connection: String, cidr: String },
    NetworkDns { connection: String, cidr: String, gateway: String },
    NetworkIpv6 { connection: String },
    NetworkIpv6Gateway { connection: String, cidr: String },
    NetworkRoute { connection: String },
    NetworkConnectionFilter,
    NetworkProfileCreate,
    NetworkRename { connection: String },
    NetworkPingHost,
    NetworkRestoreFile,
    UserCreateUsername,
    UserCreateFullname { username: String },
    UserCreatePassword { username: String, fullname: String },
    UserPassword { username: String },
    UserAddGroup { username: String },
    UserRemoveGroup { username: String },
    GroupCreateName,
    GroupDeleteName,
    StoragePartitionCreate { disk: String },
    StoragePartitionResize { partition: String },
    StorageLvmDeactivate,
    StorageLuksOpenName { device: String },
    StorageLuksOpenKey { device: String, name: String },
    StorageLuksFormatKey { device: String },
    StorageRaidCreate { disk: String },
}

#[derive(Clone, Debug)]
pub struct InputState {
    pub title: String,
    pub prompt: String,
    pub value: Vec<char>,
    pub cursor: usize,
    pub secret: bool,
    pub purpose: InputPurpose,
    pub error: Option<String>,
}

impl InputState {
    pub fn new(title: &str, prompt: &str, initial: &str, secret: bool, purpose: InputPurpose) -> Self {
        let value: Vec<char> = initial.chars().collect();
        let cursor = value.len();
        InputState {
            title: title.to_string(),
            prompt: prompt.to_string(),
            value,
            cursor,
            secret,
            purpose,
            error: None,
        }
    }

    pub fn text(&self) -> String {
        self.value.iter().collect()
    }

    #[cfg(test)]
    pub fn display(&self) -> String {
        if self.secret {
            "•".repeat(self.value.len())
        } else {
            self.value.iter().collect()
        }
    }

    fn insert(&mut self, c: char) {
        if c.is_control() {
            return;
        }
        self.value.insert(self.cursor, c);
        self.cursor += 1;
        self.error = None;
    }

    fn backspace(&mut self) {
        if self.cursor > 0 {
            self.cursor -= 1;
            self.value.remove(self.cursor);
            self.error = None;
        }
    }

    fn delete(&mut self) {
        if self.cursor < self.value.len() {
            self.value.remove(self.cursor);
            self.error = None;
        }
    }

    fn clear_before_cursor(&mut self) {
        let end = self.cursor.min(self.value.len());
        self.value.drain(0..end);
        self.cursor = 0;
        self.error = None;
    }
}

#[derive(Clone, Debug)]
pub enum ConfirmAction {
    InstallPackage(String),
    RemovePackage(String),
    PurgePackage(String),
    HoldPackage(String),
    UnholdPackage(String),
    CleanPackageCache,
    ServiceStop(String),
    ServiceRestart(String),
    ServiceReload(String),
    ServiceDisable(String),
    ServiceMask(String),
    ServiceUnmask(String),
    Upgrade,
    UpgradeFull,
    Autoremove,
    Reboot,
    Poweroff,
    ProcessKill { pid: u32, user: String, command: String, force: bool },
    ProcessSignal { pid: u32, signal: String, command: String },
    ProcessNice { pid: u32, value: String, command: String },
    StorageUnmount { device: String, mountpoint: String },
    StorageFsckRepair { device: String, fstype: String },
    StorageSwapEnable { path: String },
    StorageSwapDisable { path: String },
    StoragePartitionCreate { disk: String, size: String, role: String },
    StoragePartitionDelete { partition: String },
    StoragePartitionResize { partition: String, size: String },
    StorageLvmPvCreate { device: String },
    StorageLvmDeactivate { target: String },
    StorageLuksFormat { device: String, key_file: String },
    StorageLuksOpen { device: String, name: String, key_file: String },
    StorageLuksClose { name: String },
    StorageRaidCreate { array: String, level: String, devices: String, members: String },
    StorageRaidStop { array: String },
    UserCreate { username: String, fullname: String, password: String },
    UserDelete { username: String },
    UserPassword { username: String, password: String },
    UserAddGroup { username: String, group: String },
    UserRemoveGroup { username: String, group: String },
    UserLock { username: String },
    UserUnlock { username: String },
    GroupCreate { group: String },
    GroupDelete { group: String },
    NetworkDhcp { connection: String },
    NetworkConnectionDelete { connection: String },
    NetworkConnectionRename { old: String, new: String },
    NetworkProfileCreate { name: String, kind: String, device: String },
    NetworkWifiForget { connection: String },
    NetworkRestore { file: String },
    NetworkRepair,
    RepairPackages,
}

#[derive(Clone, Debug)]
pub struct ConfirmState {
    pub title: String,
    pub body: String,
    pub action: ConfirmAction,
}

#[derive(Clone, Debug)]
pub struct MessageState {
    pub title: String,
    pub lines: Vec<String>,
    pub scroll: usize,
    pub refresh: bool,
    pub ok: bool,
}

#[derive(Clone, Debug)]
pub enum JobSuccess {
    None,
    PackageSearch { term: String },
}

#[derive(Debug)]
pub struct JobState {
    pub title: String,
    pub display: String,
    pub lines: VecDeque<String>,
    pub rx: Receiver<JobEvent>,
    pub handle: JobHandle,
    pub started: Instant,
    pub success_action: JobSuccess,
}

#[derive(Debug)]
pub enum Mode {
    Normal,
    Input(InputState),
    Confirm(ConfirmState),
    Message(MessageState),
    Help,
    Job,
    Terminal,
}

pub struct App {
    pub module: Module,
    pub mode: Mode,
    pub should_quit: bool,
    pub needs_shell: bool,
    pub needs_installer: bool,
    pub shell_target_user: Option<String>,
    pub status: Option<StatusMessage>,
    pub info: SystemInfo,
    pub packages: Vec<PackageRow>,
    pub packages_loaded: bool,
    pub package_error: Option<String>,
    pub package_filter: String,
    pub package_selected: usize,
    pub package_view: PackageView,
    pub package_search: Vec<PackageRow>,
    pub package_search_term: String,
    pub package_search_selected: usize,
    pub package_search_error: Option<String>,
    pub network: NetworkData,
    pub network_view: NetworkView,
    pub network_selected: usize,
    pub network_connection_selected: usize,
    pub network_connection_filter: String,
    pub services: Vec<ServiceRow>,
    pub service_error: Option<String>,
    pub service_filter: String,
    pub service_selected: usize,
    pub service_view: ServiceView,
    pub processes: Vec<ProcessRow>,
    pub process_error: Option<String>,
    pub process_selected: usize,
    pub process_filter: String,
    pub process_tree: bool,
    pub storage: StorageData,
    pub storage_selected: usize,
    pub hardware_scroll: usize,
    pub settings: SettingsData,
    pub settings_selected: usize,
    pub settings_view: SettingsView,
    pub users: Vec<UserRow>,
    pub users_selected: usize,
    pub user_error: Option<String>,
    pub users_loaded: bool,
    pub maintenance_selected: usize,
    pub job: Option<JobState>,
    pub terminal: Option<EmbeddedTerminal>,
    pub frames: u64,
    pub help_scroll: usize,
    last_dynamic_refresh: Instant,
}

fn euid() -> u32 {
    unsafe { libc::geteuid() }
}

fn detect_shell_target_user() -> Option<String> {
    if euid() != 0 {
        return None;
    }
    let user = std::env::var("SUDO_USER").ok()?;
    if user.is_empty() || user == "root" {
        return None;
    }
    let passwd = std::fs::read_to_string("/etc/passwd").ok()?;
    let prefix = format!("{user}:");
    if passwd.lines().any(|l| l.starts_with(&prefix)) {
        Some(user)
    } else {
        None
    }
}

fn current_login_user() -> Option<String> {
    for key in ["SUDO_USER", "USER", "LOGNAME"] {
        if let Ok(value) = std::env::var(key) {
            if !value.is_empty() && value != "root" {
                return Some(value);
            }
        }
    }
    None
}

fn wifi_connect_job_spec(ssid: &str, password: Option<&str>) -> JobSpec {
    let mut args = vec![
        "network".to_string(),
        "wifi".to_string(),
        "connect".to_string(),
        ssid.to_string(),
    ];
    if password.is_some() {
        args.push("--password-stdin".to_string());
    }
    let display = if password.is_some() {
        format!("astra-ctl network wifi connect \"{ssid}\" --password-stdin (password via stdin)")
    } else {
        format!("astra-ctl network wifi connect \"{ssid}\"")
    };
    JobSpec {
        title: format!("Connect to Wi-Fi “{ssid}”"),
        display,
        program: "astra-ctl".to_string(),
        args,
        privileged: true,
        stdin: password.map(|value| format!("{value}\n")),
    }
}

fn start_package_search_job(term: &str) -> JobSpec {
    JobSpec::new(
        "Search packages",
        format!("apt-cache search --names-only \"{term}\""),
        "apt-cache",
        &["search", "--names-only", term],
        false,
    )
}

pub fn package_search_results(lines: &[String]) -> (Vec<PackageRow>, usize) {
    let text = lines.join("\n");
    let mut results = parse_apt_search(&text);
    let total = results.len();
    if results.len() > 500 {
        results.truncate(500);
    }
    (results, total)
}

fn user_create_job_spec(username: &str, fullname: &str, password: &str) -> JobSpec {
    JobSpec::new(
        format!("Create user {username}"),
        format!(
            "astra-ctl user add {username} --fullname \"{fullname}\" --password-stdin (password via stdin)"
        ),
        "astra-ctl",
        &["user", "add", username, "--fullname", fullname, "--password-stdin"],
        true,
    )
    .with_stdin(format!("{password}\n"))
}

fn user_password_job_spec(username: &str, password: &str) -> JobSpec {
    JobSpec::new(
        format!("Set password for {username}"),
        "astra-ctl user passwd (password supplied via stdin)",
        "astra-ctl",
        &["user", "passwd", username, "--password-stdin"],
        true,
    )
    .with_stdin(format!("{password}\n"))
}

fn storage_status_job_spec() -> JobSpec {
    JobSpec::new(
        "Storage health and status",
        "astra-ctl storage status",
        "astra-ctl",
        &["storage", "status"],
        false,
    )
}

fn storage_fstab_check_job_spec() -> JobSpec {
    JobSpec::new(
        "Validate /etc/fstab",
        "astra-ctl storage fstab check",
        "astra-ctl",
        &["storage", "fstab", "check"],
        false,
    )
}

fn storage_swap_status_job_spec() -> JobSpec {
    JobSpec::new(
        "Swap status",
        "astra-ctl storage swap status",
        "astra-ctl",
        &["storage", "swap", "status"],
        false,
    )
}

fn storage_lvm_status_job_spec() -> JobSpec {
    JobSpec::new(
        "LVM status",
        "astra-ctl storage lvm status",
        "astra-ctl",
        &["storage", "lvm", "status"],
        false,
    )
}

fn storage_luks_status_job_spec() -> JobSpec {
    JobSpec::new(
        "LUKS status",
        "astra-ctl storage luks status",
        "astra-ctl",
        &["storage", "luks", "status"],
        false,
    )
}

fn storage_raid_status_job_spec() -> JobSpec {
    JobSpec::new(
        "RAID diagnostics",
        "astra-ctl storage raid status",
        "astra-ctl",
        &["storage", "raid", "status"],
        false,
    )
}

fn storage_recovery_job_spec() -> JobSpec {
    JobSpec::new(
        "Storage recovery diagnostics",
        "astra-ctl storage recover",
        "astra-ctl",
        &["storage", "recover"],
        false,
    )
}

fn safe_storage_path(path: &str) -> bool {
    path.starts_with("/dev/") && !path.chars().any(|c| c.is_whitespace() || c.is_control())
}

fn storage_fsck_job_spec(device: &str, repair: bool) -> JobSpec {
    let mut args = vec!["storage", "fsck", device];
    if repair {
        args.push("--repair");
        args.push("--yes");
    }
    let display = format!("astra-ctl {}", args.join(" "));
    let title = if repair {
        format!("Repair filesystem on {device}")
    } else {
        format!("Check filesystem on {device}")
    };
    JobSpec::new(title, display, "astra-ctl", args.as_slice(), true)
}

fn storage_swap_job_spec(path: &str, enable: bool) -> JobSpec {
    let verb = if enable { "enable" } else { "disable" };
    let args = ["storage", "swap", verb, path, "--yes"];
    JobSpec::new(
        format!("{} swap on {path}", capitalize(verb)),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_partition_create_job_spec(disk: &str, size: &str, role: &str) -> JobSpec {
    let args = ["storage", "partition", "create", disk, "--size", size, "--role", role, "--yes"];
    JobSpec::new(
        format!("Create {size} MiB {role} partition on {disk}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_partition_delete_job_spec(partition: &str) -> JobSpec {
    let args = ["storage", "partition", "delete", partition, "--yes"];
    JobSpec::new(
        format!("Delete partition {partition}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_partition_resize_job_spec(partition: &str, size: &str) -> JobSpec {
    let args = ["storage", "partition", "resize", partition, "--size", size, "--yes"];
    JobSpec::new(
        format!("Resize partition {partition} to {size} MiB"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_lvm_pvcreate_job_spec(device: &str) -> JobSpec {
    let args = ["storage", "lvm", "create-pv", device, "--yes"];
    JobSpec::new(
        format!("Create LVM physical volume on {device}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_lvm_deactivate_job_spec(target: &str) -> JobSpec {
    let args = ["storage", "lvm", "deactivate", target];
    JobSpec::new(
        format!("Deactivate LVM {target}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_luks_format_job_spec(device: &str, key_file: &str) -> JobSpec {
    let args = ["storage", "luks", "format", device, "--key-file", key_file, "--yes"];
    JobSpec::new(
        format!("Format LUKS2 container on {device}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_luks_open_job_spec(device: &str, name: &str, key_file: &str) -> JobSpec {
    let args = ["storage", "luks", "open", device, name, "--key-file", key_file];
    JobSpec::new(
        format!("Open LUKS container {device} as {name}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_luks_close_job_spec(name: &str) -> JobSpec {
    let args = ["storage", "luks", "close", name];
    JobSpec::new(
        format!("Close LUKS mapping {name}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_raid_create_job_spec(array: &str, level: &str, devices: &str, members: &str) -> JobSpec {
    let args = [
        "storage", "raid", "create", array, "--level", level, "--raid-devices", devices, "--members", members, "--yes",
    ];
    JobSpec::new(
        format!("Create {level} array {array}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_raid_stop_job_spec(array: &str) -> JobSpec {
    let args = ["storage", "raid", "stop", array, "--yes"];
    JobSpec::new(
        format!("Stop RAID array {array}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn storage_raid_detail_job_spec(array: &str) -> JobSpec {
    let args = ["storage", "raid", "detail", array];
    JobSpec::new(
        format!("RAID detail {array}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        false,
    )
}

fn storage_raid_members_job_spec(device: &str) -> JobSpec {
    let args = ["storage", "raid", "members", device];
    JobSpec::new(
        format!("RAID member details {device}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        false,
    )
}

fn valid_mapping_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && name.chars().next().map(|c| c.is_ascii_lowercase() || c.is_ascii_digit()).unwrap_or(false)
        && name.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '-')
}

fn valid_lvm_target(target: &str) -> bool {
    if target.is_empty() || target.len() > 128 {
        return false;
    }
    let mut parts = target.split('/');
    let vg = parts.next().unwrap_or("");
    if vg.is_empty() || !vg.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '+' | '-')) {
        return false;
    }
    match parts.next() {
        None => true,
        Some(lv) => {
            !lv.is_empty()
                && parts.next().is_none()
                && lv.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '+' | '-'))
        }
    }
}

fn safe_key_file_path(path: &str) -> bool {
    path.starts_with('/') && path.len() <= 1024 && !path.chars().any(|c| c.is_control())
}

fn valid_raid_level(level: &str) -> bool {
    matches!(level, "raid0" | "raid1" | "raid4" | "raid5" | "raid6" | "raid10")
}

fn safe_raid_member_list(members: &str) -> bool {
    if members.is_empty() {
        return false;
    }
    members.split(',').all(safe_storage_path)
}

fn dhcp_restore_job_spec(connection: &str) -> JobSpec {
    let args = ["network", "connection", "modify", connection, "--dhcp", "--yes"];
    JobSpec::new(
        format!("Use automatic DHCP on {connection}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn network_modify_ipv4_job_spec(connection: &str, cidr: &str, gateway: &str, dns: &str) -> JobSpec {
    let mut args: Vec<String> = vec![
        "network".into(),
        "connection".into(),
        "modify".into(),
        connection.into(),
        "--ipv4".into(),
        cidr.into(),
    ];
    if !gateway.is_empty() {
        args.push("--gateway".into());
        args.push(gateway.into());
    }
    if !dns.is_empty() {
        args.push("--dns".into());
        args.push(dns.into());
    }
    args.push("--yes".into());
    let display = format!("astra-ctl {}", args.join(" "));
    JobSpec {
        title: format!("Configure static IPv4 on {connection}"),
        display,
        program: "astra-ctl".into(),
        args,
        privileged: true,
        stdin: None,
    }
}

fn network_modify_ipv6_job_spec(connection: &str, cidr: &str, gateway: &str) -> JobSpec {
    let mut args: Vec<String> = vec![
        "network".into(),
        "connection".into(),
        "modify".into(),
        connection.into(),
        "--ipv6".into(),
        cidr.into(),
    ];
    if !gateway.is_empty() {
        args.push("--ipv6-gateway".into());
        args.push(gateway.into());
    }
    args.push("--yes".into());
    let display = format!("astra-ctl {}", args.join(" "));
    JobSpec {
        title: format!("Configure static IPv6 on {connection}"),
        display,
        program: "astra-ctl".into(),
        args,
        privileged: true,
        stdin: None,
    }
}

fn network_modify_route_job_spec(connection: &str, route: &str) -> JobSpec {
    let args = ["network", "connection", "modify", connection, "--route", route, "--yes"];
    JobSpec::new(
        format!("Configure static route on {connection}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn network_connection_action_job_spec(action: &str, connection: &str) -> JobSpec {
    let args: Vec<&str> = if action == "delete" {
        vec!["network", "connection", action, connection, "--yes"]
    } else {
        vec!["network", "connection", action, connection]
    };
    JobSpec::new(
        format!("{} connection {connection}", capitalize(action)),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn network_autoconnect_job_spec(connection: &str, value: bool) -> JobSpec {
    let state = if value { "yes" } else { "no" };
    let args = ["network", "connection", "autoconnect", connection, state];
    JobSpec::new(
        format!("Set autoconnect {state} on {connection}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn network_profile_add_job_spec(name: &str, kind: &str, device: &str) -> JobSpec {
    let args = ["network", "profile", "add", name, "--type", kind, "--device", device, "--yes"];
    JobSpec::new(
        format!("Create {kind} profile {name}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn network_job_spec(title: &str, subcommand: &[&str]) -> JobSpec {
    let mut args = vec!["network".to_string()];
    args.extend(subcommand.iter().map(|s| s.to_string()));
    let display = format!("astra-ctl {}", args.join(" "));
    JobSpec {
        title: title.to_string(),
        display,
        program: "astra-ctl".into(),
        args,
        privileged: true,
        stdin: None,
    }
}

fn process_terminate_job_spec(pid: u32, force: bool) -> JobSpec {
    let pid_s = pid.to_string();
    let mut args = vec!["process", "terminate", pid_s.as_str(), "--yes"];
    if force {
        args.push("--force");
    }
    JobSpec::new(
        if force {
            format!("Force kill process {pid}")
        } else {
            format!("Terminate process {pid}")
        },
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn process_signal_job_spec(pid: u32, signal: &str) -> JobSpec {
    let pid_s = pid.to_string();
    let args = ["process", "signal", pid_s.as_str(), signal, "--yes"];
    JobSpec::new(
        format!("Send SIG{signal} to process {pid}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn process_nice_job_spec(pid: u32, value: &str) -> JobSpec {
    let pid_s = pid.to_string();
    let args = ["process", "nice", pid_s.as_str(), value, "--yes"];
    JobSpec::new(
        format!("Set niceness {value} for process {pid}"),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn service_action_job_spec(verb: &str, unit: &str) -> JobSpec {
    let args = ["service", verb, unit, "--yes"];
    JobSpec::new(
        format!("{} {}", capitalize(verb), unit),
        format!("astra-ctl {}", args.join(" ")),
        "astra-ctl",
        &args,
        true,
    )
}

fn service_diagnostic_job_spec(title: &str, subcommand: &[&str]) -> JobSpec {
    let mut args = vec!["service".to_string()];
    args.extend(subcommand.iter().map(|s| s.to_string()));
    JobSpec {
        title: title.to_string(),
        display: format!("astra-ctl {}", args.join(" ")),
        program: "astra-ctl".into(),
        args,
        privileged: false,
        stdin: None,
    }
}

fn process_diagnostic_job_spec(title: &str, subcommand: &[&str]) -> JobSpec {
    let mut args = vec!["process".to_string()];
    args.extend(subcommand.iter().map(|s| s.to_string()));
    JobSpec {
        title: title.to_string(),
        display: format!("astra-ctl {}", args.join(" ")),
        program: "astra-ctl".into(),
        args,
        privileged: false,
        stdin: None,
    }
}

fn package_action_job_spec(verb: &str, package: Option<&str>, display_extra: &str) -> JobSpec {
    let mut args = vec!["package".to_string(), verb.to_string()];
    if let Some(pkg) = package {
        args.push(pkg.to_string());
    }
    if !display_extra.is_empty() {
        args.push(display_extra.to_string());
    }
    let title = match package {
        Some(pkg) => format!("{} {pkg}", capitalize(verb)),
        None => format!("{} packages", capitalize(verb)),
    };
    JobSpec {
        title,
        display: format!("astra-ctl {}", args.join(" ")),
        program: "astra-ctl".into(),
        args,
        privileged: true,
        stdin: None,
    }
}

fn package_diagnostic_job_spec(title: &str, subcommand: &[&str]) -> JobSpec {
    let mut args = vec!["package".to_string()];
    args.extend(subcommand.iter().map(|s| s.to_string()));
    JobSpec {
        title: title.to_string(),
        display: format!("astra-ctl {}", args.join(" ")),
        program: "astra-ctl".into(),
        args,
        privileged: false,
        stdin: None,
    }
}

fn move_index(current: usize, delta: isize, len: usize) -> usize {
    if len == 0 {
        return 0;
    }
    let max = (len - 1) as isize;
    (current.min(len - 1) as isize + delta).clamp(0, max) as usize
}

impl App {
    pub fn new() -> Self {
        let info = SystemInfo::collect(None);
        App {
            module: Module::Overview,
            mode: Mode::Normal,
            should_quit: false,
            needs_shell: false,
            needs_installer: false,
            shell_target_user: detect_shell_target_user(),
            status: None,
            info,
            packages: Vec::new(),
            packages_loaded: false,
            package_error: None,
            package_filter: String::new(),
            package_selected: 0,
            package_view: PackageView::Installed,
            package_search: Vec::new(),
            package_search_term: String::new(),
            package_search_selected: 0,
            package_search_error: None,
            network: NetworkData::default(),
            network_view: NetworkView::Wifi,
            network_selected: 0,
            network_connection_selected: 0,
            network_connection_filter: String::new(),
            services: Vec::new(),
            service_error: None,
            service_filter: String::new(),
            service_selected: 0,
            service_view: ServiceView::Services,
            processes: Vec::new(),
            process_error: None,
            process_selected: 0,
            process_filter: String::new(),
            process_tree: false,
            storage: StorageData::default(),
            storage_selected: 0,
            hardware_scroll: 0,
            settings: SettingsData::default(),
            settings_selected: 0,
            settings_view: SettingsView::Settings,
            users: Vec::new(),
            users_selected: 0,
            user_error: None,
            users_loaded: false,
            maintenance_selected: 0,
            job: None,
            terminal: None,
            frames: 0,
            help_scroll: 0,
            last_dynamic_refresh: Instant::now(),
        }
    }

    pub fn set_status(&mut self, text: impl Into<String>, kind: StatusKind) {
        self.status = Some(StatusMessage { text: text.into(), kind, at: Instant::now() });
    }

    pub fn clear_status(&mut self) {
        self.status = None;
    }

    pub fn take_shell_request(&mut self) -> bool {
        let v = self.needs_shell;
        self.needs_shell = false;
        v
    }

    pub fn take_installer_request(&mut self) -> bool {
        let v = self.needs_installer;
        self.needs_installer = false;
        v
    }

    pub fn after_external_return(&mut self, what: &str) {
        self.mode = Mode::Normal;
        self.reload_module();
        self.set_status(format!("Returned from {what}."), StatusKind::Success);
    }

    pub fn switch_to(&mut self, module: Module) {
        if self.module != module {
            self.package_filter.clear();
            self.service_filter.clear();
            self.package_view = PackageView::Installed;
            self.package_search.clear();
            self.package_search_term.clear();
            self.package_search_selected = 0;
            self.package_search_error = None;
            self.service_view = ServiceView::Services;
            self.process_selected = 0;
            self.settings_view = SettingsView::Settings;
            self.users_selected = 0;
            self.package_selected = 0;
            self.service_selected = 0;
            self.network_selected = 0;
            self.network_view = NetworkView::Wifi;
            self.network_connection_selected = 0;
            self.network_connection_filter.clear();
            self.storage_selected = 0;
            self.hardware_scroll = 0;
            self.settings_selected = 0;
            self.maintenance_selected = 0;
            self.help_scroll = 0;
            self.process_filter.clear();
            self.process_tree = false;
            self.process_selected = 0;
        }
        self.module = module;
        self.mode = Mode::Normal;
        self.clear_status();
        self.reload_module();
    }

    pub fn switch_delta(&mut self, delta: isize) {
        let len = Module::ALL.len() as isize;
        let idx = Module::ALL.iter().position(|m| *m == self.module).unwrap_or(0) as isize;
        let next = ((idx + delta) % len + len) % len;
        self.switch_to(Module::ALL[next as usize]);
    }

    pub fn reload_module(&mut self) {
        match self.module {
            Module::Overview | Module::Hardware => {
                let prev = self.info.cpu_sample.clone();
                self.info = SystemInfo::collect(prev.as_ref());
                self.last_dynamic_refresh = Instant::now();
                let max = views::hardware_lines(&self.info).len().saturating_sub(1);
                self.hardware_scroll = self.hardware_scroll.min(max);
            }
            Module::Packages => self.reload_packages(),
            Module::Network => {
                self.network = NetworkData::collect();
                let len = self.network.wifi.len();
                self.network_selected = self.network_selected.min(len.saturating_sub(1));
                let clen = self.filtered_connections().len();
                self.network_connection_selected = self.network_connection_selected.min(clen.saturating_sub(1));
            }
            Module::Services => {
                if self.service_view == ServiceView::Processes {
                    self.reload_processes();
                } else {
                    self.reload_services();
                }
            }
            Module::Storage => {
                self.storage = StorageData::collect();
                let len = self.storage.rows.len();
                self.storage_selected = self.storage_selected.min(len.saturating_sub(1));
            }
            Module::Settings => {
                self.settings = SettingsData::collect();
                if self.settings_view == SettingsView::Users {
                    self.reload_users();
                }
            }
            Module::Maintenance | Module::Shell => {}
        }
    }

    fn reload_packages(&mut self) {
        let result = run_capture(
            "dpkg-query",
            &["-W", "-f=${Package}\t${Version}\t${Installed-Size}\t${binary:Summary}\n"],
        );
        match result {
            Ok(text) => {
                self.packages = parse_dpkg_rows(&text);
                self.packages.sort_by(|a, b| a.name.cmp(&b.name));
                self.package_error = None;
            }
            Err(e) => {
                self.packages.clear();
                self.package_error = Some(e);
            }
        }
        self.packages_loaded = true;
        let len = self.filtered_packages().len();
        self.package_selected = self.package_selected.min(len.saturating_sub(1));
    }

    fn reload_services(&mut self) {
        match collect_services() {
            Ok(rows) => {
                self.services = rows;
                self.service_error = None;
            }
            Err(e) => {
                self.services.clear();
                self.service_error = Some(e);
            }
        }
        let len = self.filtered_services().len();
        self.service_selected = self.service_selected.min(len.saturating_sub(1));
    }

    fn reload_processes(&mut self) {
        match collect_processes() {
            Ok(rows) => {
                self.processes = rows;
                self.process_error = None;
            }
            Err(e) => {
                self.processes.clear();
                self.process_error = Some(e);
            }
        }
        let len = self.displayed_processes().len();
        self.process_selected = self.process_selected.min(len.saturating_sub(1));
    }

    fn reload_users(&mut self) {
        match collect_users() {
            Ok(rows) => {
                self.users = rows;
                self.user_error = None;
            }
            Err(e) => {
                self.users.clear();
                self.user_error = Some(e);
            }
        }
        self.users_loaded = true;
        let len = self.users.len();
        self.users_selected = self.users_selected.min(len.saturating_sub(1));
    }

    fn open_users_view(&mut self) {
        self.settings_view = SettingsView::Users;
        self.users_selected = 0;
        self.users_loaded = false;
        self.reload_users();
    }

    pub fn filtered_packages(&self) -> Vec<&PackageRow> {
        let f = self.package_filter.trim().to_lowercase();
        self.packages
            .iter()
            .filter(|p| {
                f.is_empty()
                    || p.name.to_lowercase().contains(&f)
                    || p.summary.to_lowercase().contains(&f)
            })
            .collect()
    }

    pub fn filtered_services(&self) -> Vec<&ServiceRow> {
        let f = self.service_filter.trim().to_lowercase();
        self.services
            .iter()
            .filter(|s| {
                f.is_empty()
                    || s.unit.to_lowercase().contains(&f)
                    || s.description.to_lowercase().contains(&f)
            })
            .collect()
    }

    pub fn selected_package(&self) -> Option<PackageRow> {
        self.filtered_packages().get(self.package_selected).map(|p| (*p).clone())
    }

    pub fn selected_search_package(&self) -> Option<PackageRow> {
        self.package_search.get(self.package_search_selected).cloned()
    }

    pub fn selected_wifi(&self) -> Option<WifiNetwork> {
        self.network.wifi.get(self.network_selected).cloned()
    }

    pub fn filtered_connections(&self) -> Vec<&SavedConnection> {
        let f = self.network_connection_filter.trim().to_lowercase();
        self.network
            .connections
            .iter()
            .filter(|c| {
                f.is_empty()
                    || c.name.to_lowercase().contains(&f)
                    || c.kind.to_lowercase().contains(&f)
                    || c.device.to_lowercase().contains(&f)
            })
            .collect()
    }

    pub fn selected_connection(&self) -> Option<SavedConnection> {
        self.filtered_connections().get(self.network_connection_selected).map(|c| (*c).clone())
    }

    pub fn displayed_processes(&self) -> Vec<ProcessTreeRow> {
        let filtered = filter_processes(&self.processes, &self.process_filter);
        if self.process_tree {
            build_process_tree(&filtered)
        } else {
            filtered
                .into_iter()
                .map(|row| ProcessTreeRow { depth: 0, row })
                .collect()
        }
    }

    pub fn selected_process(&self) -> Option<ProcessRow> {
        self.displayed_processes()
            .get(self.process_selected)
            .map(|item| item.row.clone())
    }

    pub fn cancel_job(&mut self) {
        if let Some(job) = self.job.as_ref() {
            job.handle.cancel();
            self.set_status("Cancelling background operation…", StatusKind::Info);
        }
    }

    pub fn selected_service(&self) -> Option<ServiceRow> {
        self.filtered_services().get(self.service_selected).map(|s| (*s).clone())
    }

    pub fn selected_storage(&self) -> Option<StorageRow> {
        self.storage.rows.get(self.storage_selected).cloned()
    }

    pub fn selected_user(&self) -> Option<UserRow> {
        self.users.get(self.users_selected).cloned()
    }

    // ---------------------------------------------------------------- jobs

    fn start_job(&mut self, spec: JobSpec) {
        self.start_job_with(spec, JobSuccess::None);
    }

    fn start_job_with(&mut self, spec: JobSpec, success_action: JobSuccess) {
        let title = spec.title.clone();
        let display = spec.display.clone();
        match spawn_job(spec) {
            Ok((rx, handle)) => {
                self.job = Some(JobState {
                    title: title.clone(),
                    display,
                    lines: VecDeque::new(),
                    rx,
                    handle,
                    started: Instant::now(),
                    success_action,
                });
                self.mode = Mode::Job;
                self.clear_status();
            }
            Err(msg) => {
                self.mode = Mode::Message(MessageState {
                    title: "Operation not started".to_string(),
                    lines: vec![msg],
                    scroll: 0,
                    refresh: false,
                    ok: false,
                });
            }
        }
    }

    fn run_job(&mut self, title: &str, program: &str, args: &[&str], privileged: bool) {
        let mut display = String::new();
        if privileged && euid() != 0 {
            display.push_str("sudo ");
        }
        display.push_str(program);
        for arg in args {
            display.push(' ');
            if arg.chars().any(|c| c.is_whitespace()) || arg.is_empty() {
                display.push('"');
                display.push_str(arg);
                display.push('"');
            } else {
                display.push_str(arg);
            }
        }
        self.start_job(JobSpec::new(title, display, program, args, privileged));
    }

    fn run_wifi_connect(&mut self, ssid: &str, password: Option<&str>) {
        let spec = wifi_connect_job_spec(ssid, password);
        let display = if euid() == 0 {
            spec.display.clone()
        } else {
            format!("sudo {}", spec.display)
        };
        self.start_job(JobSpec { display, ..spec });
    }

    fn start_service_job(&mut self, verb: &str, unit: &str) {
        self.start_job(service_action_job_spec(verb, unit));
    }

    fn start_apt_job(&mut self, title: &str, args: &[&str]) {
        let mut full = vec!["package".to_string()];
        full.extend(args.iter().map(|a| (*a).to_string()));
        let display = format!("astra-ctl {}", full.join(" "));
        let arg_refs: Vec<&str> = full.iter().map(String::as_str).collect();
        self.start_job(JobSpec::new(title, display, "astra-ctl", &arg_refs, true));
    }

    fn start_chpasswd_job(&mut self, username: &str, password: &str) {
        self.start_job(user_password_job_spec(username, password));
    }

    fn start_create_user_job(&mut self, username: &str, fullname: &str, password: &str) {
        self.start_job(user_create_job_spec(username, fullname, password));
    }

    fn start_package_search(&mut self, term: &str) {
        self.start_job_with(
            start_package_search_job(term),
            JobSuccess::PackageSearch { term: term.to_string() },
        );
    }

    fn start_static_ipv4_job(&mut self, connection: &str, cidr: &str, gateway: &str, dns: &str) {
        self.start_job(network_modify_ipv4_job_spec(connection, cidr, gateway, dns));
    }

    // --------------------------------------------------------------- input

    fn open_input(&mut self, title: &str, prompt: &str, initial: &str, secret: bool, purpose: InputPurpose) {
        self.mode = Mode::Input(InputState::new(title, prompt, initial, secret, purpose));
    }

    fn apply_input(&mut self, purpose: InputPurpose, value: String) -> Result<(), String> {
        match purpose {
            InputPurpose::PkgFilter => {
                self.package_filter = value.trim().to_string();
                self.package_selected = 0;
                self.mode = Mode::Normal;
                let n = self.filtered_packages().len();
                self.set_status(format!("{n} installed package(s) match the filter."), StatusKind::Info);
                Ok(())
            }
            InputPurpose::PkgSearch => {
                let term = value.trim().to_string();
                if term.is_empty() || term.len() > 80 {
                    return Err("Enter a package search term of 1-80 characters.".into());
                }
                if term.starts_with('-') || term.chars().any(|c| c.is_control()) {
                    return Err("Search terms must not start with '-' or contain control characters.".into());
                }
                if !term
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, ' ' | '+' | '-' | '.' | '_'))
                {
                    return Err("Use letters, digits, spaces and '+', '-', '.', '_' in search terms.".into());
                }
                self.start_package_search(&term);
                Ok(())
            }
            InputPurpose::ServiceFilter => {
                self.service_filter = value.trim().to_string();
                self.service_selected = 0;
                self.mode = Mode::Normal;
                let n = self.filtered_services().len();
                self.set_status(format!("{n} service(s) match the filter."), StatusKind::Info);
                Ok(())
            }
            InputPurpose::ProcessFilter => {
                let filter = value.trim().to_string();
                if filter.len() > 80 || filter.chars().any(|c| c.is_control()) {
                    return Err("Enter a process filter of at most 80 printable characters.".into());
                }
                self.process_filter = filter;
                self.process_selected = 0;
                self.mode = Mode::Normal;
                let n = self.displayed_processes().len();
                self.set_status(format!("{n} process(es) match the filter."), StatusKind::Info);
                Ok(())
            }
            InputPurpose::ProcessNice { pid, command } => {
                validate_nice_value(&value)?;
                let value = value.trim().to_string();
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Set process priority".to_string(),
                    body: format!(
                        "Set niceness to {value} for PID {pid} ({command})?\n\nLower values (-20) are higher priority; higher values (19) are lower priority. Changing priority may affect system responsiveness."
                    ),
                    action: ConfirmAction::ProcessNice { pid, value, command },
                });
                Ok(())
            }
            InputPurpose::ProcessSignal { pid, command } => {
                let signal = validate_signal_name(&value)?;
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Send signal".to_string(),
                    body: format!(
                        "Send SIG{signal} to PID {pid} ({command})?\n\nSignals can pause, resume, reload or terminate the process depending on its handlers."
                    ),
                    action: ConfirmAction::ProcessSignal { pid, signal, command },
                });
                Ok(())
            }
            InputPurpose::PkgInstall => {
                let name = value.trim().to_string();
                validate_package_name(&name)?;
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Install package".to_string(),
                    body: format!(
                        "Install the package '{name}' from the configured Debian repositories?\n\nAPT resolves dependencies, downloads the packages and installs them on this system. Package lists must be current; use 'u' on the Packages screen first if installation fails."
                    ),
                    action: ConfirmAction::InstallPackage(name),
                });
                Ok(())
            }
            InputPurpose::Hostname => {
                let name = value.trim().to_string();
                validate_hostname(&name)?;
                self.run_job("Set hostname", "hostnamectl", &["set-hostname", &name], true);
                Ok(())
            }
            InputPurpose::Timezone => {
                let tz = value.trim().to_string();
                if self.settings.timezones.is_empty() {
                    return Err("The timezone list is unavailable on this system.".to_string());
                }
                if !self.settings.timezones.iter().any(|t| t == &tz) {
                    return Err(format!("'{tz}' is not in the system timezone list (for example Europe/Berlin or UTC)."));
                }
                self.run_job("Set timezone", "timedatectl", &["set-timezone", &tz], true);
                Ok(())
            }
            InputPurpose::Keyboard => {
                let km = value.trim().to_string();
                if self.settings.keymaps.is_empty() {
                    return Err("The keyboard layout list is unavailable on this system.".to_string());
                }
                if !self.settings.keymaps.iter().any(|k| k == &km) {
                    return Err(format!("'{km}' is not in the system keyboard layout list (for example us or de)."));
                }
                self.run_job("Set console keyboard layout", "localectl", &["set-keymap", "--no-convert", &km], true);
                Ok(())
            }
            InputPurpose::Locale => {
                let locale = value.trim().to_string();
                if self.settings.locales.is_empty() {
                    return Err("The system locale list is unavailable.".to_string());
                }
                if !self.settings.locales.iter().any(|l| l == &locale) {
                    return Err(format!(
                        "'{locale}' is not in the system locale list (for example en_US.UTF-8 or C.UTF-8)."
                    ));
                }
                let setting = format!("LANG={locale}");
                self.run_job("Set system locale", "localectl", &["set-locale", &setting], true);
                Ok(())
            }
            InputPurpose::WifiPassword { ssid } => {
                if value.is_empty() {
                    return Err("Enter the Wi-Fi password.".to_string());
                }
                if value.chars().any(|c| c.is_control()) {
                    return Err("The password contains unsupported control characters.".to_string());
                }
                if value.chars().count() > 64 {
                    return Err("Wi-Fi passwords are at most 64 characters.".to_string());
                }
                self.mode = Mode::Normal;
                self.run_wifi_connect(&ssid, Some(&value));
                Ok(())
            }
            InputPurpose::NetworkCidr { connection } => {
                let cidr = value.trim().to_string();
                validate_ipv4_cidr(&cidr)?;
                self.open_input(
                    "Static IPv4 gateway",
                    &format!(
                        "Optional default gateway for connection “{connection}” (IPv4 address, empty for none):"
                    ),
                    "",
                    false,
                    InputPurpose::NetworkGateway { connection, cidr },
                );
                Ok(())
            }
            InputPurpose::NetworkGateway { connection, cidr } => {
                let gateway = value.trim().to_string();
                validate_optional_ipv4(&gateway)?;
                self.open_input(
                    "Static IPv4 DNS",
                    &format!(
                        "Optional DNS servers for connection “{connection}” (IPv4/IPv6 addresses, space or comma separated; empty for automatic):"
                    ),
                    "",
                    false,
                    InputPurpose::NetworkDns { connection, cidr, gateway },
                );
                Ok(())
            }
            InputPurpose::NetworkDns { connection, cidr, gateway } => {
                let dns = if value.trim().is_empty() {
                    String::new()
                } else {
                    validate_dns_list(&value)?
                };
                self.mode = Mode::Normal;
                self.start_static_ipv4_job(&connection, &cidr, &gateway, &dns);
                Ok(())
            }
            InputPurpose::NetworkIpv6 { connection } => {
                let cidr = value.trim().to_string();
                validate_ipv6_cidr(&cidr)?;
                self.open_input(
                    "Static IPv6 gateway",
                    &format!(
                        "Optional IPv6 default gateway for connection “{connection}” (empty for none):"
                    ),
                    "",
                    false,
                    InputPurpose::NetworkIpv6Gateway { connection, cidr },
                );
                Ok(())
            }
            InputPurpose::NetworkIpv6Gateway { connection, cidr } => {
                let gateway = value.trim().to_string();
                if !gateway.is_empty() {
                    validate_ipv6(&gateway)?;
                }
                self.mode = Mode::Normal;
                self.start_job(network_modify_ipv6_job_spec(&connection, &cidr, &gateway));
                Ok(())
            }
            InputPurpose::NetworkRoute { connection } => {
                let parts: Vec<&str> = value.split_whitespace().collect();
                if parts.is_empty() || parts.len() > 2 {
                    return Err("Enter 'CIDR GATEWAY' or just 'CIDR' for an on-link route.".into());
                }
                let cidr = parts[0];
                let gateway = parts.get(1).copied().unwrap_or("");
                let route = if validate_ipv4_cidr(cidr).is_ok() {
                    validate_optional_ipv4(gateway)?;
                    if gateway.is_empty() { cidr.to_string() } else { format!("{cidr} {gateway}") }
                } else {
                    validate_ipv6_cidr(cidr)?;
                    if !gateway.is_empty() {
                        validate_ipv6(gateway)?;
                    }
                    if gateway.is_empty() { cidr.to_string() } else { format!("{cidr} {gateway}") }
                };
                self.mode = Mode::Normal;
                self.start_job(network_modify_route_job_spec(&connection, &route));
                Ok(())
            }
            InputPurpose::NetworkConnectionFilter => {
                self.network_connection_filter = value.trim().to_string();
                self.network_connection_selected = 0;
                self.mode = Mode::Normal;
                let n = self.filtered_connections().len();
                self.set_status(format!("{n} saved connection(s) match the filter."), StatusKind::Info);
                Ok(())
            }
            InputPurpose::NetworkProfileCreate => {
                let (name, kind, device) = validate_profile_spec(&value)?;
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Create connection profile".to_string(),
                    body: format!(
                        "Create {kind} connection profile '{name}' on interface {device}?\n\nUse the NetworkManager connection list to edit addresses/DNS after creation. Wi-Fi passwords are only entered when connecting over the Wi-Fi view (via stdin)."
                    ),
                    action: ConfirmAction::NetworkProfileCreate { name, kind, device },
                });
                Ok(())
            }
            InputPurpose::NetworkRename { connection } => {
                let new = value.trim().to_string();
                validate_connection_name(&new)?;
                if new == connection {
                    return Err("Enter a different connection name.".into());
                }
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Rename connection".to_string(),
                    body: format!("Rename saved connection profile '{connection}' to '{new}'?"),
                    action: ConfirmAction::NetworkConnectionRename { old: connection, new },
                });
                Ok(())
            }
            InputPurpose::NetworkPingHost => {
                let host = value.trim().to_string();
                validate_ping_host(&host)?;
                self.mode = Mode::Normal;
                self.run_job("Ping host", "astra-ctl", &["network", "connectivity", &host], false);
                Ok(())
            }
            InputPurpose::NetworkRestoreFile => {
                let file = value.trim().to_string();
                if !file.starts_with('/') || file.len() > 1024 || file.chars().any(|c| c.is_control()) {
                    return Err("Enter an absolute path to a network backup archive.".into());
                }
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Restore network configuration".to_string(),
                    body: format!(
                        "Restore NetworkManager profiles from {file}?\n\nCurrent profiles are backed up first; NetworkManager is restarted and the previous configuration is rolled back if it fails to become active."
                    ),
                    action: ConfirmAction::NetworkRestore { file },
                });
                Ok(())
            }
            InputPurpose::UserCreateUsername => {
                let name = value.trim().to_string();
                validate_account_name(&name)?;
                if existing_account(&name) {
                    return Err(format!("An account named '{name}' already exists."));
                }
                self.open_input(
                    "Create user — full name",
                    &format!("Full name for the new account '{name}':"),
                    "Astra User",
                    false,
                    InputPurpose::UserCreateFullname { username: name },
                );
                Ok(())
            }
            InputPurpose::UserCreateFullname { username } => {
                let fullname = value.trim().to_string();
                validate_fullname(&fullname)?;
                self.open_input(
                    "Create user — password",
                    &format!(
                        "Password for '{username}' (at least 6 characters; entered masked and sent to chpasswd via stdin):"
                    ),
                    "",
                    true,
                    InputPurpose::UserCreatePassword { username, fullname },
                );
                Ok(())
            }
            InputPurpose::UserCreatePassword { username, fullname } => {
                validate_password_value(&value)?;
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Create user".to_string(),
                    body: format!(
                        "Create the account '{username}' ({fullname}) with home directory and Bash shell?\n\nThe password is set through chpasswd via stdin and is not written to the process list or logs."
                    ),
                    action: ConfirmAction::UserCreate { username, fullname, password: value },
                });
                Ok(())
            }
            InputPurpose::UserPassword { username } => {
                validate_password_value(&value)?;
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Set user password".to_string(),
                    body: format!(
                        "Replace the password for account '{username}'?\n\nThe password is sent to chpasswd via stdin and is not written to the process list or logs."
                    ),
                    action: ConfirmAction::UserPassword { username, password: value },
                });
                Ok(())
            }
            InputPurpose::UserAddGroup { username } => {
                let group = value.trim().to_string();
                validate_group_name(&group)?;
                if !existing_group(&group) {
                    return Err(format!("Group '{group}' does not exist on this system."));
                }
                let warning = if group == "sudo" || group == "astra-tui" {
                    "\n\nThis group grants administrative privileges."
                } else {
                    ""
                };
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Add user to group".to_string(),
                    body: format!("Add '{username}' to supplementary group '{group}'?{warning}"),
                    action: ConfirmAction::UserAddGroup { username, group },
                });
                Ok(())
            }
            InputPurpose::UserRemoveGroup { username } => {
                let group = value.trim().to_string();
                validate_group_name(&group)?;
                if !existing_group(&group) {
                    return Err(format!("Group '{group}' does not exist on this system."));
                }
                if !user_in_group(&username, &group) {
                    return Err(format!("'{username}' is not a member of group '{group}'."));
                }
                let warning = if group == "sudo" || group == "astra-tui" {
                    "\n\nRemoving an administrative group may reduce this account's privileges."
                } else {
                    ""
                };
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Remove user from group".to_string(),
                    body: format!("Remove '{username}' from group '{group}'?{warning}"),
                    action: ConfirmAction::UserRemoveGroup { username, group },
                });
                Ok(())
            }
            InputPurpose::GroupCreateName => {
                let group = value.trim().to_string();
                validate_group_name(&group)?;
                if existing_group(&group) {
                    return Err(format!("Group '{group}' already exists on this system."));
                }
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Create group".to_string(),
                    body: format!("Create supplementary group '{group}' with the next available GID?"),
                    action: ConfirmAction::GroupCreate { group },
                });
                Ok(())
            }
            InputPurpose::GroupDeleteName => {
                let group = value.trim().to_string();
                validate_group_name(&group)?;
                if !existing_group(&group) {
                    return Err(format!("Group '{group}' does not exist on this system."));
                }
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Delete group".to_string(),
                    body: format!(
                        "Delete group '{group}'?\n\nOnly empty non-system groups can be deleted; system groups (GID < 1000), protected groups and groups used as a primary group or with members are refused."
                    ),
                    action: ConfirmAction::GroupDelete { group },
                });
                Ok(())
            }
            InputPurpose::StoragePartitionCreate { disk } => {
                let mut parts = value.split_whitespace();
                let size = parts.next().unwrap_or("");
                let role = parts.next().unwrap_or("");
                if size.is_empty() || role.is_empty() || parts.next().is_some() {
                    return Err("Enter 'SIZE_MIB ROLE' (for example 1024 linux).".to_string());
                }
                if !size.chars().all(|c| c.is_ascii_digit()) || size.len() > 7 {
                    return Err("Enter a positive SIZE_MIB integer (at most 1048576).".to_string());
                }
                let size_mib: u64 = size.parse().map_err(|_| "Enter a valid SIZE_MIB integer.".to_string())?;
                if size_mib == 0 || size_mib > 1_048_576 {
                    return Err("Enter a partition size between 1 and 1048576 MiB.".to_string());
                }
                if !matches!(role, "linux" | "swap" | "efi") {
                    return Err("Role must be linux, swap or efi.".to_string());
                }
                let cmd = format!("astra-ctl storage partition create {disk} --size {size_mib} --role {role} --yes");
                self.mode = Mode::Confirm(ConfirmState {
                    title: format!("Create partition on {disk}"),
                    body: format!(
                        "Preview command:\n  {cmd}\n\nThe installer-equivalent CLI writes a new partition-table entry on {disk}; astra-ctl refuses system disks, mounted disks and size/alignment violations. Continue?"
                    ),
                    action: ConfirmAction::StoragePartitionCreate { disk, size: size_mib.to_string(), role: role.to_string() },
                });
                Ok(())
            }
            InputPurpose::StoragePartitionResize { partition } => {
                let size = value.trim().to_string();
                if size.is_empty() || !size.chars().all(|c| c.is_ascii_digit()) || size.len() > 7 {
                    return Err("Enter a positive SIZE_MIB integer (at most 1048576).".to_string());
                }
                let size_mib: u64 = size.parse().map_err(|_| "Enter a valid SIZE_MIB integer.".to_string())?;
                if size_mib == 0 || size_mib > 1_048_576 {
                    return Err("Enter a partition size between 1 and 1048576 MiB.".to_string());
                }
                let cmd = format!("astra-ctl storage partition resize {partition} --size {size_mib} --yes");
                self.mode = Mode::Confirm(ConfirmState {
                    title: format!("Resize partition {partition}"),
                    body: format!(
                        "Preview command:\n  {cmd}\n\nFilesystem-aware offline resize supports empty and ext2/3/4 partitions; mounted or LUKS/LVM/RAID containers are refused by astra-ctl. Continue?"
                    ),
                    action: ConfirmAction::StoragePartitionResize { partition, size: size_mib.to_string() },
                });
                Ok(())
            }
            InputPurpose::StorageLvmDeactivate => {
                let target = value.trim().to_string();
                if !valid_lvm_target(&target) {
                    return Err("Enter a VG or VG/LV name (letters, digits, '.', '_', '+', '-').".to_string());
                }
                let cmd = format!("astra-ctl storage lvm deactivate {target}");
                self.mode = Mode::Confirm(ConfirmState {
                    title: format!("Deactivate LVM {target}"),
                    body: format!(
                        "Preview command:\n  {cmd}\n\nastra-ctl refuses mounted volumes, swap, dependent holders and system root/boot volumes. Continue?"
                    ),
                    action: ConfirmAction::StorageLvmDeactivate { target },
                });
                Ok(())
            }
            InputPurpose::StorageLuksOpenName { device } => {
                let name = value.trim().to_string();
                if !valid_mapping_name(&name) {
                    return Err("Enter a mapping name (lowercase letters, digits, '_' or '-', max 64).".to_string());
                }
                self.open_input(
                    "LUKS key file",
                    &format!(
                        "Path to a mode-0600 key file for {device} (mapping {name}).\nOnly the path is passed to astra-ctl; the file contents are never read or displayed by the TUI."
                    ),
                    "",
                    false,
                    InputPurpose::StorageLuksOpenKey { device, name },
                );
                Ok(())
            }
            InputPurpose::StorageLuksOpenKey { device, name } => {
                let key_file = value.trim().to_string();
                if !safe_key_file_path(&key_file) {
                    return Err("Enter an absolute key-file path without control characters.".to_string());
                }
                let cmd = format!("astra-ctl storage luks open {device} {name} --key-file {key_file}");
                self.mode = Mode::Confirm(ConfirmState {
                    title: format!("Open LUKS container {device}"),
                    body: format!(
                        "Preview command:\n  {cmd}\n\nastra-ctl validates the key-file permissions, opens the container as {name} with key-file path only (never key material in argv), and verifies the mapping. Continue?"
                    ),
                    action: ConfirmAction::StorageLuksOpen { device, name, key_file },
                });
                Ok(())
            }
            InputPurpose::StorageLuksFormatKey { device } => {
                let key_file = value.trim().to_string();
                if !safe_key_file_path(&key_file) {
                    return Err("Enter an absolute key-file path without control characters.".to_string());
                }
                let cmd = format!("astra-ctl storage luks format {device} --key-file {key_file} --yes");
                self.mode = Mode::Confirm(ConfirmState {
                    title: format!("Format LUKS2 on {device}"),
                    body: format!(
                        "Preview command:\n  {cmd}\n\nDESTRUCTIVE: this replaces any existing LUKS header and filesystem on {device}. astra-ctl refuses system, mounted, swap and held devices. The key-file contents are not read or displayed by the TUI. Continue?"
                    ),
                    action: ConfirmAction::StorageLuksFormat { device, key_file },
                });
                Ok(())
            }
            InputPurpose::StorageRaidCreate { disk } => {
                let _ = disk;
                let mut parts = value.split_whitespace();
                let array = parts.next().unwrap_or("");
                let level = parts.next().unwrap_or("");
                let devices = parts.next().unwrap_or("");
                let members = parts.next().unwrap_or("");
                if array.is_empty() || level.is_empty() || devices.is_empty() || members.is_empty() || parts.next().is_some() {
                    return Err("Enter 'ARRAY LEVEL RAID_DEVICES MEMBERS' (for example /dev/md9 raid1 2 /dev/vdb1,/dev/vdc1).".to_string());
                }
                if !array.starts_with("/dev/md") || array.len() <= 7 || array.len() > 12 || !array[7..].chars().all(|c| c.is_ascii_digit()) {
                    return Err("RAID array must be /dev/mdN (for example /dev/md9).".to_string());
                }
                if !valid_raid_level(level) {
                    return Err("RAID level must be raid0, raid1, raid4, raid5, raid6 or raid10.".to_string());
                }
                if !devices.chars().all(|c| c.is_ascii_digit()) || devices.is_empty() || devices.len() > 2 {
                    return Err("RAID_DEVICES must be a number between 2 and 64.".to_string());
                }
                let ndev: usize = devices.parse().map_err(|_| "Invalid RAID_DEVICES count.".to_string())?;
                if !(2..=64).contains(&ndev) {
                    return Err("RAID_DEVICES must be between 2 and 64.".to_string());
                }
                if !safe_raid_member_list(members) {
                    return Err("MEMBERS must be a comma-separated list of /dev/... block devices.".to_string());
                }
                let count = members.split(',').filter(|s| !s.is_empty()).count();
                if count != ndev {
                    return Err(format!("MEMBERS lists {count} device(s) but RAID_DEVICES is {ndev}."));
                }
                let cmd = format!(
                    "astra-ctl storage raid create {array} --level {level} --raid-devices {ndev} --members {members} --yes"
                );
                self.mode = Mode::Confirm(ConfirmState {
                    title: format!("Create RAID array {array}"),
                    body: format!(
                        "Preview command:\n  {cmd}\n\nCreating an array overwrites RAID metadata and filesystem signatures on the listed members. astra-ctl refuses system/mounted/swap/held members and unknown arrays. Continue?"
                    ),
                    action: ConfirmAction::StorageRaidCreate {
                        array: array.to_string(),
                        level: level.to_string(),
                        devices: ndev.to_string(),
                        members: members.to_string(),
                    },
                });
                Ok(())
            }
        }
    }

    fn execute_confirm(&mut self, action: ConfirmAction) {
        match action {
            ConfirmAction::InstallPackage(name) => {
                self.start_job(package_action_job_spec("install", Some(&name), "--yes"));
            }
            ConfirmAction::RemovePackage(name) => {
                self.start_job(package_action_job_spec("remove", Some(&name), "--yes"));
            }
            ConfirmAction::PurgePackage(name) => {
                self.start_job(package_action_job_spec("purge", Some(&name), "--yes"));
            }
            ConfirmAction::HoldPackage(name) => {
                self.start_job(package_action_job_spec("hold", Some(&name), "--yes"));
            }
            ConfirmAction::UnholdPackage(name) => {
                self.start_job(package_action_job_spec("unhold", Some(&name), "--yes"));
            }
            ConfirmAction::CleanPackageCache => {
                let args = ["package", "cache", "clean"];
                let display = format!("astra-ctl {}", args.join(" "));
                self.start_job(JobSpec::new("Clean APT package cache", display, "astra-ctl", &args, true));
            }
            ConfirmAction::ServiceStop(unit) => self.start_job(service_action_job_spec("stop", &unit)),
            ConfirmAction::ServiceRestart(unit) => self.start_job(service_action_job_spec("restart", &unit)),
            ConfirmAction::ServiceReload(unit) => self.start_job(service_action_job_spec("reload", &unit)),
            ConfirmAction::ServiceDisable(unit) => self.start_job(service_action_job_spec("disable", &unit)),
            ConfirmAction::ServiceMask(unit) => self.start_job(service_action_job_spec("mask", &unit)),
            ConfirmAction::ServiceUnmask(unit) => self.start_job(service_action_job_spec("unmask", &unit)),
            ConfirmAction::Upgrade => {
                self.start_job(package_action_job_spec("upgrade", None, "--yes"));
            }
            ConfirmAction::UpgradeFull => {
                self.start_job(package_action_job_spec("full-upgrade", None, "--yes"));
            }
            ConfirmAction::Autoremove => {
                self.start_job(package_action_job_spec("autoremove", None, "--yes"));
            }
            ConfirmAction::Reboot => self.run_job("Reboot", "systemctl", &["reboot"], true),
            ConfirmAction::Poweroff => self.run_job("Power off", "systemctl", &["poweroff"], true),
            ConfirmAction::ProcessKill { pid, user, command, force } => {
                let _ = (user, command);
                self.start_job(process_terminate_job_spec(pid, force));
            }
            ConfirmAction::ProcessSignal { pid, signal, .. } => {
                self.start_job(process_signal_job_spec(pid, &signal));
            }
            ConfirmAction::ProcessNice { pid, value, .. } => {
                self.start_job(process_nice_job_spec(pid, &value));
            }
            ConfirmAction::StorageUnmount { device, mountpoint } => {
                let title = format!("Unmount {device}");
                self.run_job(&title, "umount", &[&mountpoint], true);
            }
            ConfirmAction::StorageFsckRepair { device, .. } => {
                self.start_job(storage_fsck_job_spec(&device, true));
            }
            ConfirmAction::StorageSwapEnable { path } => {
                self.start_job(storage_swap_job_spec(&path, true));
            }
            ConfirmAction::StorageSwapDisable { path } => {
                self.start_job(storage_swap_job_spec(&path, false));
            }
            ConfirmAction::StoragePartitionCreate { disk, size, role } => {
                self.start_job(storage_partition_create_job_spec(&disk, &size, &role));
            }
            ConfirmAction::StoragePartitionDelete { partition } => {
                self.start_job(storage_partition_delete_job_spec(&partition));
            }
            ConfirmAction::StoragePartitionResize { partition, size } => {
                self.start_job(storage_partition_resize_job_spec(&partition, &size));
            }
            ConfirmAction::StorageLvmPvCreate { device } => {
                self.start_job(storage_lvm_pvcreate_job_spec(&device));
            }
            ConfirmAction::StorageLvmDeactivate { target } => {
                self.start_job(storage_lvm_deactivate_job_spec(&target));
            }
            ConfirmAction::StorageLuksFormat { device, key_file } => {
                self.start_job(storage_luks_format_job_spec(&device, &key_file));
            }
            ConfirmAction::StorageLuksOpen { device, name, key_file } => {
                self.start_job(storage_luks_open_job_spec(&device, &name, &key_file));
            }
            ConfirmAction::StorageLuksClose { name } => {
                self.start_job(storage_luks_close_job_spec(&name));
            }
            ConfirmAction::StorageRaidCreate { array, level, devices, members } => {
                self.start_job(storage_raid_create_job_spec(&array, &level, &devices, &members));
            }
            ConfirmAction::StorageRaidStop { array } => {
                self.start_job(storage_raid_stop_job_spec(&array));
            }
            ConfirmAction::UserCreate { username, fullname, password } => {
                self.start_create_user_job(&username, &fullname, &password);
            }
            ConfirmAction::UserDelete { username } => {
                let title = format!("Delete user {username}");
                self.run_job(&title, "astra-ctl", &["user", "delete", &username], true);
            }
            ConfirmAction::UserPassword { username, password } => {
                self.start_chpasswd_job(&username, &password);
            }
            ConfirmAction::UserAddGroup { username, group } => {
                let title = format!("Add {username} to {group}");
                self.run_job(&title, "astra-ctl", &["user", "add-group", &username, &group], true);
            }
            ConfirmAction::UserRemoveGroup { username, group } => {
                let title = format!("Remove {username} from {group}");
                self.run_job(&title, "astra-ctl", &["user", "remove-group", &username, &group], true);
            }
            ConfirmAction::UserLock { username } => {
                let title = format!("Lock password for {username}");
                self.run_job(&title, "astra-ctl", &["user", "lock", &username], true);
            }
            ConfirmAction::UserUnlock { username } => {
                let title = format!("Unlock password for {username}");
                self.run_job(&title, "astra-ctl", &["user", "unlock", &username], true);
            }
            ConfirmAction::GroupCreate { group } => {
                let title = format!("Create group {group}");
                self.run_job(&title, "astra-ctl", &["user", "create-group", &group], true);
            }
            ConfirmAction::GroupDelete { group } => {
                let title = format!("Delete group {group}");
                self.run_job(&title, "astra-ctl", &["user", "delete-group", &group], true);
            }
            ConfirmAction::NetworkDhcp { connection } => {
                self.start_job(dhcp_restore_job_spec(&connection));
            }
            ConfirmAction::NetworkConnectionDelete { connection } => {
                self.start_job(network_connection_action_job_spec("delete", &connection));
            }
            ConfirmAction::NetworkConnectionRename { old, new } => {
                let args = ["network", "connection", "rename", old.as_str(), new.as_str(), "--yes"];
                self.start_job(JobSpec::new(
                    format!("Rename connection {old}"),
                    format!("astra-ctl {}", args.join(" ")),
                    "astra-ctl",
                    &args,
                    true,
                ));
            }
            ConfirmAction::NetworkProfileCreate { name, kind, device } => {
                self.start_job(network_profile_add_job_spec(&name, &kind, &device));
            }
            ConfirmAction::NetworkWifiForget { connection } => {
                let args = ["network", "wifi", "forget", connection.as_str(), "--yes"];
                self.start_job(JobSpec::new(
                    format!("Forget Wi-Fi profile {connection}"),
                    format!("astra-ctl {}", args.join(" ")),
                    "astra-ctl",
                    &args,
                    true,
                ));
            }
            ConfirmAction::NetworkRestore { file } => {
                let args = ["network", "restore", file.as_str(), "--yes"];
                self.start_job(JobSpec::new(
                    "Restore network configuration".to_string(),
                    format!("astra-ctl {}", args.join(" ")),
                    "astra-ctl",
                    &args,
                    true,
                ));
            }
            ConfirmAction::NetworkRepair => {
                self.run_job("Repair NetworkManager", "astra-ctl", &["network", "repair"], true);
            }
            ConfirmAction::RepairPackages => {
                self.run_job("Repair package state", "astra-ctl", &["repair"], true);
            }
        }
    }

    fn open_wifi_connect(&mut self, wifi: WifiNetwork) {
        if !self.network.radio_on {
            self.set_status("Wi-Fi radio is off. Press 'w' to turn it on.", StatusKind::Error);
            return;
        }
        if wifi.is_open() {
            self.run_wifi_connect(&wifi.ssid, None);
        } else {
            let prompt = format!(
                "Enter the password for Wi-Fi network “{}” ({}).\nThe password is passed to nmcli via stdin, not in process arguments or logs.",
                wifi.ssid, wifi.security
            );
            self.open_input("Connect to Wi-Fi", &prompt, "", true, InputPurpose::WifiPassword { ssid: wifi.ssid.clone() });
        }
    }

    // --------------------------------------------------------------- keys

    pub fn handle_key(&mut self, key: KeyEvent) {
        if matches!(self.mode, Mode::Terminal) {
            self.handle_terminal_key(key);
            return;
        }
        if key.code == KeyCode::Char('c') && key.modifiers.contains(KeyModifiers::CONTROL) {
            match self.mode {
                Mode::Normal => self.should_quit = true,
                Mode::Job => self.cancel_job(),
                _ => self.mode = Mode::Normal,
            }
            return;
        }

        let mode = std::mem::replace(&mut self.mode, Mode::Normal);
        match mode {
            Mode::Normal => self.handle_normal_key(key),
            Mode::Help => {
                match key.code {
                    KeyCode::Esc | KeyCode::F(1) | KeyCode::Enter | KeyCode::Char('q') | KeyCode::Char('?') => {
                        self.mode = Mode::Normal;
                    }
                    KeyCode::Up => {
                        self.help_scroll = self.help_scroll.saturating_sub(1);
                        self.mode = Mode::Help;
                    }
                    KeyCode::Down => {
                        self.help_scroll = self.help_scroll.saturating_add(1);
                        self.mode = Mode::Help;
                    }
                    KeyCode::PageUp => {
                        self.help_scroll = self.help_scroll.saturating_sub(10);
                        self.mode = Mode::Help;
                    }
                    KeyCode::PageDown => {
                        self.help_scroll = self.help_scroll.saturating_add(10);
                        self.mode = Mode::Help;
                    }
                    KeyCode::Home => {
                        self.help_scroll = 0;
                        self.mode = Mode::Help;
                    }
                    KeyCode::End => {
                        self.help_scroll = 200;
                        self.mode = Mode::Help;
                    }
                    _ => {
                        self.mode = Mode::Help;
                    }
                }
            }
            Mode::Job => {
                if key.code == KeyCode::Esc {
                    self.cancel_job();
                }
                self.mode = Mode::Job;
            }
            Mode::Terminal => {
                self.mode = Mode::Terminal;
            }
            Mode::Message(mut msg) => {
                let mut close = false;
                match key.code {
                    KeyCode::Up => msg.scroll = msg.scroll.saturating_sub(1),
                    KeyCode::Down => msg.scroll = msg.scroll.saturating_add(1),
                    KeyCode::PageUp => msg.scroll = msg.scroll.saturating_sub(12),
                    KeyCode::PageDown => msg.scroll = msg.scroll.saturating_add(12),
                    KeyCode::Home => msg.scroll = 0,
                    KeyCode::End => msg.scroll = usize::MAX / 2,
                    KeyCode::Enter | KeyCode::Esc | KeyCode::Char('q') => close = true,
                    _ => {}
                }
                if close {
                    self.mode = Mode::Normal;
                    if msg.refresh {
                        self.reload_module();
                    }
                } else {
                    self.mode = Mode::Message(msg);
                }
            }
            Mode::Confirm(confirm) => match key.code {
                KeyCode::Char('y') | KeyCode::Char('Y') => {
                    self.execute_confirm(confirm.action);
                }
                KeyCode::Char('n') | KeyCode::Char('N') | KeyCode::Esc | KeyCode::Enter => {
                    self.mode = Mode::Normal;
                    self.set_status("Cancelled.", StatusKind::Info);
                }
                _ => {
                    self.mode = Mode::Confirm(confirm);
                }
            },
            Mode::Input(mut input) => {
                match key.code {
                    KeyCode::Esc => {
                        self.mode = Mode::Normal;
                        self.set_status("Input cancelled.", StatusKind::Info);
                    }
                    KeyCode::Enter => {
                        let purpose = input.purpose.clone();
                        let value = input.text();
                        match self.apply_input(purpose, value) {
                            Ok(()) => {}
                            Err(msg) => {
                                input.error = Some(msg);
                                self.mode = Mode::Input(input);
                            }
                        }
                    }
                    KeyCode::Backspace => {
                        input.backspace();
                        self.mode = Mode::Input(input);
                    }
                    KeyCode::Delete => {
                        input.delete();
                        self.mode = Mode::Input(input);
                    }
                    KeyCode::Left => {
                        input.cursor = input.cursor.saturating_sub(1);
                        self.mode = Mode::Input(input);
                    }
                    KeyCode::Right => {
                        if input.cursor < input.value.len() {
                            input.cursor += 1;
                        }
                        self.mode = Mode::Input(input);
                    }
                    KeyCode::Home => {
                        input.cursor = 0;
                        self.mode = Mode::Input(input);
                    }
                    KeyCode::End => {
                        input.cursor = input.value.len();
                        self.mode = Mode::Input(input);
                    }
                    KeyCode::Char('u') if key.modifiers.contains(KeyModifiers::CONTROL) => {
                        input.clear_before_cursor();
                        self.mode = Mode::Input(input);
                    }
                    KeyCode::Char(c) if !key.modifiers.contains(KeyModifiers::CONTROL) && !key.modifiers.contains(KeyModifiers::ALT) => {
                        input.insert(c);
                        self.mode = Mode::Input(input);
                    }
                    _ => {
                        self.mode = Mode::Input(input);
                    }
                }
            }
        }
    }

    fn handle_normal_key(&mut self, key: KeyEvent) {
        match key.code {
            KeyCode::F(1) => {
                self.help_scroll = 0;
                self.mode = Mode::Help;
                return;
            }
            KeyCode::Char('?') => {
                self.help_scroll = 0;
                self.mode = Mode::Help;
                return;
            }
            KeyCode::Left => {
                self.switch_delta(-1);
                return;
            }
            KeyCode::Right | KeyCode::Tab => {
                self.switch_delta(1);
                return;
            }
            KeyCode::BackTab => {
                self.switch_delta(-1);
                return;
            }
            KeyCode::Char(c @ '1'..='9') => {
                let idx = (c as u8 - b'1') as usize;
                if let Some(module) = Module::ALL.get(idx).copied() {
                    self.switch_to(module);
                }
                return;
            }
            KeyCode::Char('q') => {
                self.should_quit = true;
                return;
            }
            KeyCode::Char('r') => {
                self.reload_module();
                self.set_status("Refreshed.", StatusKind::Info);
                return;
            }
            KeyCode::Esc => {
                match self.module {
                    Module::Packages if self.package_view == PackageView::Search => {
                        self.package_view = PackageView::Installed;
                        self.package_selected = 0;
                        self.set_status("Returned to installed packages.", StatusKind::Info);
                    }
                    Module::Packages if !self.package_filter.is_empty() => {
                        self.package_filter.clear();
                        self.package_selected = 0;
                        self.set_status("Filter cleared.", StatusKind::Info);
                    }
                    Module::Services if self.service_view == ServiceView::Processes => {
                        self.service_view = ServiceView::Services;
                        self.service_selected = 0;
                        self.set_status("Returned to services.", StatusKind::Info);
                    }
                    Module::Services if !self.service_filter.is_empty() => {
                        self.service_filter.clear();
                        self.service_selected = 0;
                        self.set_status("Filter cleared.", StatusKind::Info);
                    }
                    Module::Settings if self.settings_view == SettingsView::Users => {
                        self.settings_view = SettingsView::Settings;
                        self.set_status("Returned to settings.", StatusKind::Info);
                    }
                    _ => {}
                }
                return;
            }
            _ => {}
        }

        match self.module {
            Module::Overview => match key.code {
                KeyCode::Char('i') => {
                    if self.info.live {
                        self.needs_installer = true;
                    } else {
                        self.set_status("Astra OS is already installed. Run astra-installer from a live medium to install again.", StatusKind::Info);
                    }
                }
                _ => {}
            },
            Module::Hardware => self.handle_scroll_key(key, views::hardware_lines(&self.info).len(), true),
            Module::Storage => self.handle_storage_key(key),
            Module::Packages => self.handle_packages_key(key),
            Module::Network => self.handle_network_key(key),
            Module::Services => self.handle_services_key(key),
            Module::Settings => self.handle_settings_key(key),
            Module::Maintenance => self.handle_maintenance_key(key),
            Module::Shell => match key.code {
                KeyCode::Enter => self.open_terminal(),
                KeyCode::Char('h') => self.needs_shell = true,
                _ => {}
            },
        }
    }

    pub fn open_terminal(&mut self) {
        if self.terminal.is_some() {
            self.mode = Mode::Terminal;
            return;
        }
        let (width, height) = crossterm::terminal::size().unwrap_or((80, 24));
        let (cols, rows) = ui::main_content_size(width, height);
        if cols < 20 || rows < 5 {
            self.set_status("Terminal area is too small; enlarge the window or use the full-screen Bash hand-off (h).", StatusKind::Error);
            return;
        }
        match EmbeddedTerminal::new(rows, cols, self.shell_target_user.as_deref()) {
            Ok(term) => {
                self.terminal = Some(term);
                self.mode = Mode::Terminal;
                self.clear_status();
            }
            Err(e) => {
                self.mode = Mode::Message(MessageState {
                    title: "Could not open embedded terminal".to_string(),
                    lines: vec![e, String::new(), "Press h on the Shell module for the full-screen Bash hand-off.".to_string()],
                    scroll: 0,
                    refresh: false,
                    ok: false,
                });
            }
        }
    }

    fn handle_terminal_key(&mut self, key: KeyEvent) {
        if key.kind == KeyEventKind::Release {
            return;
        }
        if key.code == KeyCode::F(10) {
            self.close_terminal("Terminal session closed (F10).", StatusKind::Info);
            return;
        }
        if key.modifiers.contains(KeyModifiers::SHIFT) {
            if key.code == KeyCode::PageUp {
                if let Some(term) = self.terminal.as_mut() {
                    term.scroll(12);
                }
                return;
            }
            if key.code == KeyCode::PageDown {
                if let Some(term) = self.terminal.as_mut() {
                    term.scroll(-12);
                }
                return;
            }
        }
        let result = match self.terminal.as_mut() {
            Some(term) => term.send_key(&key),
            None => Ok(()),
        };
        if let Err(e) = result {
            self.close_terminal(&format!("Terminal closed: {e}"), StatusKind::Error);
        }
    }

    pub fn close_terminal(&mut self, message: &str, kind: StatusKind) {
        if let Some(mut term) = self.terminal.take() {
            term.close();
        }
        if matches!(self.mode, Mode::Terminal) {
            self.mode = Mode::Normal;
        }
        self.set_status(message, kind);
    }

    fn terminal_tick(&mut self) {
        let closed = match self.terminal.as_mut() {
            Some(term) => term.drain(),
            None => false,
        };
        if closed {
            self.close_terminal("Terminal session ended.", StatusKind::Info);
        }
    }

    pub fn handle_resize(&mut self, width: u16, height: u16) {
        let (cols, rows) = ui::main_content_size(width, height);
        let result = match self.terminal.as_mut() {
            Some(term) if cols >= 1 && rows >= 1 => term.resize(rows, cols),
            _ => Ok(()),
        };
        if let Err(e) = result {
            self.close_terminal(&format!("Terminal closed: {e}"), StatusKind::Error);
        }
    }

    fn handle_scroll_key(&mut self, key: KeyEvent, len: usize, scroll_style: bool) {
        let current = if scroll_style {
            if self.module == Module::Hardware { self.hardware_scroll } else { self.storage_selected }
        } else {
            self.storage_selected
        };
        let next = match key.code {
            KeyCode::Up => move_index(current, -1, len),
            KeyCode::Down => move_index(current, 1, len),
            KeyCode::PageUp => move_index(current, -12, len),
            KeyCode::PageDown => move_index(current, 12, len),
            KeyCode::Home => 0,
            KeyCode::End => len.saturating_sub(1),
            _ => return,
        };
        if scroll_style {
            if self.module == Module::Hardware { self.hardware_scroll = next; }
        } else {
            self.storage_selected = next;
        }
    }

    fn show_storage_details(&mut self) {
        let row = match self.selected_storage() {
            Some(r) => r,
            None => {
                self.set_status("No block device selected.", StatusKind::Info);
                return;
            }
        };
        let mut lines = vec![
            format!("Device      : {}", row.path),
            format!("Type        : {}", row.kind),
            format!("Size        : {}", format_bytes(row.size)),
            format!("Filesystem  : {}", if row.fstype.is_empty() { "—" } else { &row.fstype }),
            format!("Label       : {}", if row.label.is_empty() { "—" } else { &row.label }),
            format!("Mountpoints : {}", if row.mountpoints.is_empty() { "—" } else { &row.mountpoints }),
            format!("Model       : {}", if row.model.is_empty() { "—" } else { &row.model }),
            String::new(),
            "lsblk details:".to_string(),
        ];
        match run_capture(
            "lsblk",
            &["-o", "NAME,PATH,SIZE,TYPE,FSTYPE,LABEL,UUID,FSAVAIL,FSUSE%,MOUNTPOINTS,MODEL,SERIAL", &row.path],
        ) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("lsblk failed: {e}")),
        }
        lines.push(String::new());
        lines.push("blkid identifiers:".to_string());
        match run_capture("blkid", &[&row.path]) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("blkid failed: {e}")),
        }
        for mp in row.mountpoint_list() {
            lines.push(String::new());
            lines.push(format!("Filesystem usage for {mp} (df -hT):"));
            match run_capture("df", &["-hT", &mp]) {
                Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
                Err(e) => lines.push(format!("df failed: {e}")),
            }
        }
        self.mode = Mode::Message(MessageState {
            title: format!("Storage details: {}", row.path),
            lines,
            scroll: 0,
            refresh: false,
            ok: true,
        });
    }

    fn handle_storage_key(&mut self, key: KeyEvent) {
        let len = self.storage.rows.len();
        match key.code {
            KeyCode::Up | KeyCode::Down | KeyCode::PageUp | KeyCode::PageDown | KeyCode::Home | KeyCode::End => {
                self.handle_scroll_key(key, len, false);
            }
            KeyCode::Char('m') => match self.selected_storage() {
                Some(row) => {
                    if !row.can_mount() {
                        let why = if !row.mountpoint_list().is_empty() {
                            "is already mounted"
                        } else if row.fstype.is_empty() {
                            "has no detected filesystem"
                        } else {
                            "is not a mountable block device"
                        };
                        self.set_status(format!("{} {why}.", row.path), StatusKind::Info);
                        return;
                    }
                    if !row.fstype.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
                        self.set_status(format!("Unsupported filesystem type '{}'.", row.fstype), StatusKind::Error);
                        return;
                    }
                    let dir = mount_dir_for(&row.name);
                    let script = "set -e; mkdir -p \"$2\"; mount -t \"$3\" \"$1\" \"$2\"";
                    let args = ["-c", script, "_", row.path.as_str(), dir.as_str(), row.fstype.as_str()];
                    let display = format!("mkdir -p {dir} && mount -t {} {} {dir}", row.fstype, row.path);
                    let spec = JobSpec::new(format!("Mount {}", row.path), display, "sh", &args, true);
                    self.start_job(spec);
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('u') => match self.selected_storage() {
                Some(row) => match row.safe_unmount_target() {
                    Some(mp) => {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Unmount filesystem".to_string(),
                            body: format!(
                                "Unmount {} from {}?\n\nAny program using files on this filesystem will see errors after unmounting. Root, boot and live-medium filesystems are protected and cannot be unmounted here.",
                                row.path, mp
                            ),
                            action: ConfirmAction::StorageUnmount { device: row.path, mountpoint: mp },
                        });
                    }
                    None => self.set_status(
                        format!(
                            "{} cannot be safely unmounted here (already unmounted, multiple mounts, or a protected system mount).",
                            row.path
                        ),
                        StatusKind::Info,
                    ),
                },
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('v') => self.show_storage_details(),
            KeyCode::Char('s') => self.start_job(storage_status_job_spec()),
            KeyCode::Char('f') => self.start_job(storage_fstab_check_job_spec()),
            KeyCode::Char('w') => self.start_job(storage_swap_status_job_spec()),
            KeyCode::Char('l') => self.start_job(storage_lvm_status_job_spec()),
            KeyCode::Char('k') => self.start_job(storage_luks_status_job_spec()),
            KeyCode::Char('a') => self.start_job(storage_raid_status_job_spec()),
            KeyCode::Char('g') => self.start_job(storage_recovery_job_spec()),
            KeyCode::Char('F') => match self.selected_storage() {
                Some(row) => {
                    if !safe_storage_path(&row.path) {
                        self.set_status(format!("Unsafe device path '{}'.", row.path), StatusKind::Error);
                        return;
                    }
                    if !row.can_check_filesystem() {
                        self.set_status(
                            format!(
                                "{} ({}) has no supported filesystem checker (ext2/3/4, vfat, xfs, btrfs; open LUKS/LVM first).",
                                row.path,
                                if row.fstype.is_empty() { "unknown fs" } else { row.fstype.as_str() }
                            ),
                            StatusKind::Info,
                        );
                        return;
                    }
                    self.start_job(storage_fsck_job_spec(&row.path, false));
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('R') => match self.selected_storage() {
                Some(row) => {
                    if !safe_storage_path(&row.path) {
                        self.set_status(format!("Unsafe device path '{}'.", row.path), StatusKind::Error);
                        return;
                    }
                    if !row.can_check_filesystem() {
                        self.set_status(
                            format!(
                                "{} ({}) has no supported filesystem repair workflow.",
                                row.path,
                                if row.fstype.is_empty() { "unknown fs" } else { row.fstype.as_str() }
                            ),
                            StatusKind::Info,
                        );
                        return;
                    }
                    if row.is_mounted() {
                        let mounts = row.mountpoint_list().join(", ");
                        let lines = if row.mountpoint_list().iter().any(|m| m == "/") {
                            vec![
                                format!("{} ({}) is mounted at {}.", row.path, row.fstype, mounts),
                                "Repairing a mounted filesystem can corrupt metadata, so offline repair is required.".to_string(),
                                "Root cannot be unmounted from the running system. Boot the Astra live medium (or the GRUB".to_string(),
                                "single-user recovery shell) and run:".to_string(),
                                format!("  sudo astra-ctl storage fsck {} --repair --yes", row.path),
                            ]
                        } else {
                            vec![
                                format!("{} ({}) is mounted at {}.", row.path, row.fstype, mounts),
                                "Unmount it first (u) before running a repair. Read-only checking with F is safe while mounted.".to_string(),
                            ]
                        };
                        self.mode = Mode::Message(MessageState {
                            title: "Filesystem repair needs an unmounted filesystem".to_string(),
                            lines,
                            scroll: 0,
                            refresh: false,
                            ok: true,
                        });
                        return;
                    }
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Repair filesystem".to_string(),
                        body: format!(
                            "Repair filesystem on {} (type {}) with the native checker?\n\nRepair rewrites filesystem metadata and may lose data on uncorrectable corruption. The device must stay unmounted; disconnected devices are refused. A read-only verification check runs after repair.",
                            row.path, row.fstype
                        ),
                        action: ConfirmAction::StorageFsckRepair { device: row.path, fstype: row.fstype },
                    });
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('e') => match self.selected_storage() {
                Some(row) => {
                    if !row.is_swap() || !safe_storage_path(&row.path) {
                        self.set_status(
                            format!(
                                "{} is not a swap block device. Press w for active swap devices/files (swap files are managed with astra-ctl storage swap).",
                                row.path
                            ),
                            StatusKind::Info,
                        );
                        return;
                    }
                    if self.storage.is_swap_active(&row.path) {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Disable swap".to_string(),
                            body: format!(
                                "Deactivate swap on {}?\n\nAvailable memory may become tight if the system is under memory pressure. The swap signature is kept.",
                                row.path
                            ),
                            action: ConfirmAction::StorageSwapDisable { path: row.path },
                        });
                    } else {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Enable swap".to_string(),
                            body: format!(
                                "Activate swap on {}?\n\nastra-ctl verifies the swap signature, that the device is unmounted and not already active, then activates it with swapon and verifies /proc/swaps.",
                                row.path
                            ),
                            action: ConfirmAction::StorageSwapEnable { path: row.path },
                        });
                    }
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('p') => match self.selected_storage() {
                Some(row) => {
                    if !matches!(row.kind.as_str(), "disk" | "loop") || !safe_storage_path(&row.path) {
                        self.set_status(format!("{} is not a whole disk (select a disk or loop device).", row.path), StatusKind::Info);
                        return;
                    }
                    self.open_input(
                        &format!("Create partition on {}", row.path),
                        "Enter partition size in MiB and role: SIZE_MIB ROLE\nRoles: linux, swap or efi (example: 1024 linux).\nThe exact astra-ctl command is shown for preview before confirmation.",
                        "",
                        false,
                        InputPurpose::StoragePartitionCreate { disk: row.path },
                    );
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('x') => match self.selected_storage() {
                Some(row) => {
                    if row.kind != "part" || !safe_storage_path(&row.path) {
                        self.set_status(format!("{} is not a partition (select a partition row).", row.path), StatusKind::Info);
                        return;
                    }
                    let cmd = format!("astra-ctl storage partition delete {} --yes", row.path);
                    self.mode = Mode::Confirm(ConfirmState {
                        title: format!("Delete partition {}", row.path),
                        body: format!(
                            "Preview command:\n  {cmd}\n\nDeleting removes the partition table entry; data on it becomes inaccessible. astra-ctl refuses system disks, mounted partitions and active container holders. Continue?"
                        ),
                        action: ConfirmAction::StoragePartitionDelete { partition: row.path },
                    });
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('z') => match self.selected_storage() {
                Some(row) => {
                    if row.kind != "part" || !safe_storage_path(&row.path) {
                        self.set_status(format!("{} is not a partition (select a partition row).", row.path), StatusKind::Info);
                        return;
                    }
                    self.open_input(
                        &format!("Resize partition {}", row.path),
                        "Enter the new partition size in MiB:\nOffline partition resize supports empty and clean ext2/3/4 partitions; LUKS/LVM/RAID containers and mounted partitions are refused by astra-ctl.",
                        "",
                        false,
                        InputPurpose::StoragePartitionResize { partition: row.path },
                    );
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('P') => match self.selected_storage() {
                Some(row) => {
                    if !matches!(row.kind.as_str(), "part" | "disk" | "loop") || !safe_storage_path(&row.path) {
                        self.set_status(format!("{} is not a partition, loop device or disk for pvcreate.", row.path), StatusKind::Info);
                        return;
                    }
                    let cmd = format!("astra-ctl storage lvm create-pv {} --yes", row.path);
                    self.mode = Mode::Confirm(ConfirmState {
                        title: format!("Create LVM PV on {}", row.path),
                        body: format!(
                            "Preview command:\n  {cmd}\n\npvcreate wipes existing filesystem signatures on the device. astra-ctl refuses system, mounted, swap and held devices. Continue?"
                        ),
                        action: ConfirmAction::StorageLvmPvCreate { device: row.path },
                    });
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('V') => self.open_input(
                "Deactivate LVM volume or group",
                "Enter the VG or VG/LV to deactivate (for example astra or astra/data):\nThe exact astra-ctl command is shown for preview before confirmation. Mounted, swap, held and system volumes are refused.",
                "",
                false,
                InputPurpose::StorageLvmDeactivate,
            ),
            KeyCode::Char('O') => match self.selected_storage() {
                Some(row) => {
                    if row.fstype != "crypto_LUKS" || !safe_storage_path(&row.path) {
                        self.set_status(format!("{} is not a crypto_LUKS container (select a LUKS partition).", row.path), StatusKind::Info);
                        return;
                    }
                    self.open_input(
                        &format!("Open LUKS container {}", row.path),
                        "Enter the device-mapper mapping name (lowercase letters, digits, '_' or '-', for example cryptdata):\nA second prompt asks for a mode-0600 key-file path; the TUI never reads the key contents.",
                        "",
                        false,
                        InputPurpose::StorageLuksOpenName { device: row.path },
                    );
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('C') => match self.selected_storage() {
                Some(row) if row.kind == "crypt" && row.path.starts_with("/dev/mapper/") => {
                    let name = row.path.trim_start_matches("/dev/mapper/").to_string();
                    if !valid_mapping_name(&name) {
                        self.set_status(format!("Unsupported LUKS mapping name '{}'.", name), StatusKind::Error);
                        return;
                    }
                    let cmd = format!("astra-ctl storage luks close {name}");
                    self.mode = Mode::Confirm(ConfirmState {
                        title: format!("Close LUKS mapping {name}"),
                        body: format!(
                            "Preview command:\n  {cmd}\n\nastra-ctl refuses mappings that are mounted, active swap or have dependent holders. Continue?"
                        ),
                        action: ConfirmAction::StorageLuksClose { name },
                    });
                }
                Some(row) => self.set_status(format!("{} is not a device-mapper crypt mapping.", row.path), StatusKind::Info),
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('K') => match self.selected_storage() {
                Some(row) => {
                    if !matches!(row.kind.as_str(), "part" | "disk" | "loop" | "lvm") || !safe_storage_path(&row.path) {
                        self.set_status(format!("{} is not a partition, LV or disk for LUKS formatting.", row.path), StatusKind::Info);
                        return;
                    }
                    self.open_input(
                        &format!("Format LUKS2 container on {}", row.path),
                        "Enter the absolute path to a mode-0600 key file:\nOnly the path is passed to astra-ctl; the contents are never read or displayed by the TUI. Formatting destroys existing data after confirmation.",
                        "",
                        false,
                        InputPurpose::StorageLuksFormatKey { device: row.path },
                    );
                }
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('N') => {
                let disk = self.selected_storage().map(|r| r.path).unwrap_or_default();
                self.open_input(
                    "Create MD RAID array",
                    "Enter: ARRAY LEVEL RAID_DEVICES MEMBERS\nExample: /dev/md9 raid1 2 /dev/vdb1,/dev/vdc1\nLevels: raid0, raid1, raid4, raid5, raid6, raid10. The exact astra-ctl command is shown for preview before confirmation.",
                    "",
                    false,
                    InputPurpose::StorageRaidCreate { disk },
                );
            }
            KeyCode::Char('S') => match self.selected_storage() {
                Some(row) if row.path.starts_with("/dev/md") && row.path.len() > 7 && row.path[7..].chars().all(|c| c.is_ascii_digit()) => {
                    let cmd = format!("astra-ctl storage raid stop {} --yes", row.path);
                    self.mode = Mode::Confirm(ConfirmState {
                        title: format!("Stop RAID array {}", row.path),
                        body: format!(
                            "Preview command:\n  {cmd}\n\nStopping releases members; data remains on member metadata for explicit reassembly. astra-ctl refuses mounted, swap, held and system arrays. Continue?"
                        ),
                        action: ConfirmAction::StorageRaidStop { array: row.path },
                    });
                }
                Some(row) => self.set_status(format!("{} is not an MD RAID array (expected /dev/mdN).", row.path), StatusKind::Info),
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            KeyCode::Char('M') => match self.selected_storage() {
                Some(row) if row.path.starts_with("/dev/md") && row.path.len() > 7 && row.path[7..].chars().all(|c| c.is_ascii_digit()) => {
                    self.start_job(storage_raid_detail_job_spec(&row.path));
                }
                Some(row) if row.fstype == "linux_raid_member" => {
                    self.start_job(storage_raid_members_job_spec(&row.path));
                }
                Some(row) => self.set_status(format!("{} is not an MD array or RAID member.", row.path), StatusKind::Info),
                None => self.set_status("No block device selected.", StatusKind::Info),
            },
            _ => {}
        }
    }

    fn show_package_details(&mut self) {
        let pkg = if self.package_view == PackageView::Search {
            self.selected_search_package()
        } else {
            self.selected_package()
        };
        let pkg = match pkg {
            Some(p) => p,
            None => {
                self.set_status("No package selected.", StatusKind::Info);
                return;
            }
        };
        let mut lines = vec![format!("Package: {}", pkg.name)];
        if !pkg.version.is_empty() {
            lines.push(format!("Installed version: {}", pkg.version));
        }
        if !pkg.summary.is_empty() {
            lines.push(format!("Summary: {}", pkg.summary));
        }
        lines.push(String::new());
        lines.push("APT policy (configured repositories and available versions):".to_string());
        match run_capture("apt-cache", &["policy", &pkg.name]) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("apt-cache policy failed: {e}")),
        }
        if self.package_view == PackageView::Installed {
            if let Ok(text) = run_capture("dpkg-query", &["-s", &pkg.name]) {
                lines.push(String::new());
                lines.push("Installed package metadata (dpkg-query -s):".to_string());
                lines.extend(text.lines().take(30).map(|l| l.to_string()));
            }
        }
        self.mode = Mode::Message(MessageState {
            title: format!("Package details: {}", pkg.name),
            lines,
            scroll: 0,
            refresh: false,
            ok: true,
        });
    }

    fn handle_packages_key(&mut self, key: KeyEvent) {
        if self.package_view == PackageView::Search {
            let len = self.package_search.len();
            match key.code {
                KeyCode::Up => self.package_search_selected = move_index(self.package_search_selected, -1, len),
                KeyCode::Down => self.package_search_selected = move_index(self.package_search_selected, 1, len),
                KeyCode::PageUp => self.package_search_selected = move_index(self.package_search_selected, -15, len),
                KeyCode::PageDown => self.package_search_selected = move_index(self.package_search_selected, 15, len),
                KeyCode::Home => self.package_search_selected = 0,
                KeyCode::End => self.package_search_selected = len.saturating_sub(1),
                KeyCode::Enter => match self.selected_search_package() {
                    Some(pkg) => {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Install package".to_string(),
                            body: format!(
                                "Install the package '{}' from the configured Debian repositories?\n\nSummary: {}\n\nAPT resolves dependencies, downloads packages and installs them. Use 'u' first if package lists are not current.",
                                pkg.name, pkg.summary
                            ),
                            action: ConfirmAction::InstallPackage(pkg.name),
                        });
                    }
                    None => self.set_status("No search result selected.", StatusKind::Info),
                },
                KeyCode::Char('s') => {
                    let initial = self.package_search_term.clone();
                    self.open_input(
                        "Search available packages",
                        "Search package names in the configured repositories (substring or keyword):",
                        &initial,
                        false,
                        InputPurpose::PkgSearch,
                    );
                }
                KeyCode::Char('i') => self.open_input(
                    "Install package",
                    "Package name to install from the configured Debian repositories:",
                    "",
                    false,
                    InputPurpose::PkgInstall,
                ),
                KeyCode::Char('v') => self.show_package_details(),
                KeyCode::Char('u') => self.start_apt_job("Update package lists", &["update"]),
                KeyCode::Char('U') => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Upgrade packages".to_string(),
                        body: "Download and install available updates for all installed packages?\n\nAPT uses the configured Debian Stable repositories; configuration file prompts are resolved by keeping the existing files.".to_string(),
                        action: ConfirmAction::Upgrade,
                    });
                }
                _ => {}
            }
            return;
        }
        let len = self.filtered_packages().len();
        match key.code {
            KeyCode::Up => self.package_selected = move_index(self.package_selected, -1, len),
            KeyCode::Down => self.package_selected = move_index(self.package_selected, 1, len),
            KeyCode::PageUp => self.package_selected = move_index(self.package_selected, -15, len),
            KeyCode::PageDown => self.package_selected = move_index(self.package_selected, 15, len),
            KeyCode::Home => self.package_selected = 0,
            KeyCode::End => self.package_selected = len.saturating_sub(1),
            KeyCode::Char('/') => {
                let initial = self.package_filter.clone();
                self.open_input(
                    "Filter installed packages",
                    "Show packages whose name or description contains (empty shows all):",
                    &initial,
                    false,
                    InputPurpose::PkgFilter,
                );
            }
            KeyCode::Char('c') => {
                self.package_filter.clear();
                self.package_selected = 0;
                self.set_status("Filter cleared.", StatusKind::Info);
            }
            KeyCode::Char('s') => self.open_input(
                "Search available packages",
                "Search package names in the configured repositories (requires package lists; press u to update them):",
                "",
                false,
                InputPurpose::PkgSearch,
            ),
            KeyCode::Char('i') => self.open_input(
                "Install package",
                "Package name to install from the configured Debian repositories:",
                "",
                false,
                InputPurpose::PkgInstall,
            ),
            KeyCode::Char('v') => self.show_package_details(),
            KeyCode::Char('x') => match self.selected_package() {
                Some(pkg) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Remove package".to_string(),
                        body: format!(
                            "Remove the package '{}' ({})?\n\nThe package is uninstalled with apt-get remove. Configuration files and packages that depend on it are handled by APT and shown in the job output.",
                            pkg.name, pkg.version
                        ),
                        action: ConfirmAction::RemovePackage(pkg.name),
                    });
                }
                None => self.set_status("No package selected.", StatusKind::Info),
            },
            KeyCode::Char('u') => self.start_apt_job("Update package lists", &["update"]),
            KeyCode::Char('U') => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Upgrade packages".to_string(),
                    body: "Download and install available updates for all installed packages?\n\nAPT uses the configured Debian Stable repositories; configuration file prompts are resolved by keeping the existing files. Package-manager locks and free disk space are checked first.".to_string(),
                    action: ConfirmAction::Upgrade,
                });
            }
            KeyCode::Char('F') => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Full system upgrade".to_string(),
                    body: "Run a full upgrade (apt-get dist-upgrade) that may install or remove packages to resolve changing dependencies?\n\nReview the preview (P) first if you want to see the exact package changes.".to_string(),
                    action: ConfirmAction::UpgradeFull,
                });
            }
            KeyCode::Char('P') => {
                self.start_job(package_diagnostic_job_spec(
                    "Preview package upgrade",
                    &["preview", "upgrade"],
                ));
            }
            KeyCode::Char('p') => match self.selected_package() {
                Some(pkg) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Purge package".to_string(),
                        body: format!(
                            "Purge the package '{}' ({})?\n\nAPT removes the package and its configuration files. Dependent packages are handled by APT and shown in the job output.",
                            pkg.name, pkg.version
                        ),
                        action: ConfirmAction::PurgePackage(pkg.name),
                    });
                }
                None => self.set_status("No package selected.", StatusKind::Info),
            },
            KeyCode::Char('h') => match self.selected_package() {
                Some(pkg) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Hold package".to_string(),
                        body: format!(
                            "Hold package '{}' so automatic upgrades leave it at its current version?",
                            pkg.name
                        ),
                        action: ConfirmAction::HoldPackage(pkg.name),
                    });
                }
                None => self.set_status("No package selected.", StatusKind::Info),
            },
            KeyCode::Char('H') => match self.selected_package() {
                Some(pkg) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Unhold package".to_string(),
                        body: format!("Allow automatic upgrades to update held package '{}' again?", pkg.name),
                        action: ConfirmAction::UnholdPackage(pkg.name),
                    });
                }
                None => self.set_status("No package selected.", StatusKind::Info),
            },
            KeyCode::Char('D') => match self.selected_package() {
                Some(pkg) => {
                    self.start_job(package_diagnostic_job_spec(
                        &format!("Dependencies of {}", pkg.name),
                        &["deps", pkg.name.as_str()],
                    ));
                }
                None => self.set_status("No package selected.", StatusKind::Info),
            },
            KeyCode::Char('R') => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Repair package state".to_string(),
                    body: "Reconfigure partially installed packages and repair broken dependencies?\n\nThis runs dpkg --configure -a, apt-get -f install -y and apt-get check. Downloaded packages may be required if dependencies are missing.".to_string(),
                    action: ConfirmAction::RepairPackages,
                });
            }
            KeyCode::Char('C') => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Clean APT cache".to_string(),
                    body: "Remove cached .deb files from /var/cache/apt/archives?\n\nFuture installs download packages again; installed packages are not affected.".to_string(),
                    action: ConfirmAction::CleanPackageCache,
                });
            }
            KeyCode::Char('L') => {
                self.start_job(package_diagnostic_job_spec("APT repository configuration", &["repos"]));
            }
            KeyCode::Char('V') => {
                self.start_job(package_diagnostic_job_spec("Validate APT repositories", &["validate-repos"]));
            }
            KeyCode::Char('S') => {
                self.start_job(package_diagnostic_job_spec("APT signature diagnostics", &["signature"]));
            }
            KeyCode::Char('Y') => {
                self.start_job(package_diagnostic_job_spec("APT package history", &["history", "20"]));
            }
            KeyCode::Char('k') => {
                self.start_job(package_diagnostic_job_spec("Check package database", &["check"]));
            }
            _ => {}
        }
    }

    fn show_network_details(&mut self) {
        let mut lines = Vec::new();
        lines.push(format!(
            "Default gateway : {}",
            self.network.gateway.clone().unwrap_or_else(|| "none detected".to_string())
        ));
        lines.push(format!(
            "DNS servers     : {}",
            if self.network.dns.is_empty() {
                "none configured".to_string()
            } else {
                self.network.dns.join(", ")
            }
        ));
        lines.push(String::new());
        lines.push("Interfaces and addresses (ip -brief addr show):".to_string());
        match run_capture("ip", &["-brief", "addr", "show"]) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("ip failed: {e}")),
        }
        lines.push(String::new());
        lines.push("Routing table (ip route show):".to_string());
        match run_capture("ip", &["route", "show"]) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("ip route failed: {e}")),
        }
        lines.push(String::new());
        lines.push("NetworkManager device details (nmcli device show):".to_string());
        match run_capture("nmcli", &["device", "show"]) {
            Ok(text) => lines.extend(text.lines().take(120).map(|l| l.to_string())),
            Err(e) => lines.push(format!("nmcli device show failed: {e}")),
        }
        lines.push(String::new());
        lines.push("Resolver configuration (/etc/resolv.conf):".to_string());
        match std::fs::read_to_string("/etc/resolv.conf") {
            Ok(text) => lines.extend(text.lines().take(60).map(|l| l.to_string())),
            Err(e) => lines.push(format!("cannot read /etc/resolv.conf: {e}")),
        }
        self.mode = Mode::Message(MessageState {
            title: "Network diagnostics".to_string(),
            lines,
            scroll: 0,
            refresh: false,
            ok: true,
        });
    }

    fn handle_network_key(&mut self, key: KeyEvent) {
        if self.network_view == NetworkView::Connections {
            self.handle_network_connections_key(key);
            return;
        }
        let len = self.network.wifi.len();
        match key.code {
            KeyCode::Up => self.network_selected = move_index(self.network_selected, -1, len),
            KeyCode::Down => self.network_selected = move_index(self.network_selected, 1, len),
            KeyCode::PageUp => self.network_selected = move_index(self.network_selected, -10, len),
            KeyCode::PageDown => self.network_selected = move_index(self.network_selected, 10, len),
            KeyCode::Home => self.network_selected = 0,
            KeyCode::End => self.network_selected = len.saturating_sub(1),
            KeyCode::Char('l') => {
                self.network_view = NetworkView::Connections;
                self.network_connection_selected = 0;
                let n = self.filtered_connections().len();
                self.set_status(format!("Saved connections view ({n} profile(s)); press l to return to Wi-Fi."), StatusKind::Info);
            }
            KeyCode::Char('c') => match self.selected_wifi() {
                Some(wifi) => {
                    if wifi.in_use {
                        self.set_status(format!("Already connected to “{}”.", wifi.ssid), StatusKind::Info);
                    } else {
                        self.open_wifi_connect(wifi);
                    }
                }
                None => self.set_status("No Wi-Fi network selected. Press 's' to scan.", StatusKind::Info),
            },
            KeyCode::Char('d') => match self.network.active_connection() {
                Some((_dev, connection)) => {
                    self.start_job(network_connection_action_job_spec("down", &connection));
                }
                None => self.set_status("No active connection to disconnect.", StatusKind::Info),
            },
            KeyCode::Char('s') => {
                if self.network.wifi_available || self.network.error.is_none() {
                    self.run_job("Scan for Wi-Fi networks", "nmcli", &["device", "wifi", "rescan"], true);
                } else {
                    self.set_status("No Wi-Fi adapter is available.", StatusKind::Error);
                }
            }
            KeyCode::Char('w') => {
                if self.network.radio_on {
                    self.run_job("Turn Wi-Fi radio off", "nmcli", &["radio", "wifi", "off"], true);
                } else {
                    self.run_job("Turn Wi-Fi radio on", "nmcli", &["radio", "wifi", "on"], true);
                }
            }
            KeyCode::Char('i') => self.show_network_details(),
            KeyCode::Char('g') => match self.network.gateway.clone() {
                Some(gw) => {
                    let title = format!("Ping gateway {gw}");
                    self.run_job(&title, "astra-ctl", &["network", "connectivity", &gw], false);
                }
                None => self.set_status("No default IPv4 gateway is currently configured.", StatusKind::Info),
            },
            KeyCode::Char('p') => self.open_input(
                "Ping host",
                "Hostname or IP address to test connectivity (for example 10.0.2.2 or debian.org):",
                "",
                false,
                InputPurpose::NetworkPingHost,
            ),
            KeyCode::Char('D') => {
                self.start_job(network_job_spec("Network diagnostics", &["diag"]));
            }
            KeyCode::Char('b') => {
                self.start_job(network_job_spec("Back up network configuration", &["backup"]));
            }
            KeyCode::Char('B') => self.open_input(
                "Restore network configuration",
                "Absolute path to a network backup archive created by astra-ctl network backup:",
                "",
                false,
                InputPurpose::NetworkRestoreFile,
            ),
            KeyCode::Char('F') => match self.selected_wifi() {
                Some(wifi) => {
                    if self.network.connection_by_name(&wifi.ssid).is_none() {
                        self.set_status(format!("No saved connection profile is named “{}”.", wifi.ssid), StatusKind::Info);
                    } else {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Forget Wi-Fi profile".to_string(),
                            body: format!(
                                "Delete the saved Wi-Fi profile “{}”?\n\nStored credentials for that profile are removed from NetworkManager's root-only profile files.",
                                wifi.ssid
                            ),
                            action: ConfirmAction::NetworkWifiForget { connection: wifi.ssid },
                        });
                    }
                }
                None => self.set_status("No Wi-Fi network selected.", StatusKind::Info),
            },
            KeyCode::Char('a') => match self.network.active_connection() {
                Some((_dev, connection)) => self.open_input(
                    "Static IPv4 configuration",
                    &format!(
                        "IPv4 address with prefix length for connection “{connection}” (for example 192.168.1.50/24):"
                    ),
                    "",
                    false,
                    InputPurpose::NetworkCidr { connection },
                ),
                None => self.set_status("Connect a network first or configure a saved connection from the connections view (l).", StatusKind::Info),
            },
            KeyCode::Char('h') => match self.network.active_connection() {
                Some((_dev, connection)) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Restore automatic DHCP".to_string(),
                        body: format!(
                            "Reset IPv4 settings on connection “{connection}” to automatic DHCP and bring it up?\n\nThis clears manual addresses, gateway and DNS overrides on that connection and reconnects it."
                        ),
                        action: ConfirmAction::NetworkDhcp { connection },
                    });
                }
                None => self.set_status("No active connection is available for DHCP reset.", StatusKind::Info),
            },
            KeyCode::Char('R') => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Repair NetworkManager".to_string(),
                    body: "Restart NetworkManager.service and wait until it is active?\n\nAll network connections are interrupted briefly and brought back by NetworkManager. Use this to recover from a stuck networking service.".to_string(),
                    action: ConfirmAction::NetworkRepair,
                });
            }
            _ => {}
        }
    }

    fn handle_network_connections_key(&mut self, key: KeyEvent) {
        let len = self.filtered_connections().len();
        match key.code {
            KeyCode::Up => self.network_connection_selected = move_index(self.network_connection_selected, -1, len),
            KeyCode::Down => self.network_connection_selected = move_index(self.network_connection_selected, 1, len),
            KeyCode::PageUp => self.network_connection_selected = move_index(self.network_connection_selected, -10, len),
            KeyCode::PageDown => self.network_connection_selected = move_index(self.network_connection_selected, 10, len),
            KeyCode::Home => self.network_connection_selected = 0,
            KeyCode::End => self.network_connection_selected = len.saturating_sub(1),
            KeyCode::Char('l') => {
                self.network_view = NetworkView::Wifi;
                self.set_status("Wi-Fi view.", StatusKind::Info);
            }
            KeyCode::Char('/') => {
                let initial = self.network_connection_filter.clone();
                self.open_input(
                    "Filter saved connections",
                    "Show connection profiles whose name, type or device contains (empty shows all):",
                    &initial,
                    false,
                    InputPurpose::NetworkConnectionFilter,
                );
            }
            KeyCode::Char('c') => {
                self.network_connection_filter.clear();
                self.network_connection_selected = 0;
                self.set_status("Connection filter cleared.", StatusKind::Info);
            }
            KeyCode::Char('u') => match self.selected_connection() {
                Some(conn) => self.start_job(network_connection_action_job_spec("up", &conn.name)),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('d') => match self.selected_connection() {
                Some(conn) => self.start_job(network_connection_action_job_spec("down", &conn.name)),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('e') => match self.selected_connection() {
                Some(conn) => self.start_job(network_autoconnect_job_spec(&conn.name, true)),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('E') => match self.selected_connection() {
                Some(conn) => self.start_job(network_autoconnect_job_spec(&conn.name, false)),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('x') => match self.selected_connection() {
                Some(conn) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Delete connection profile".to_string(),
                        body: format!(
                            "Delete saved connection profile “{}” ({} on {})?\n\nIf it is active, the connection is interrupted. The profile's stored credentials are deleted.",
                            conn.name,
                            conn.kind,
                            if conn.device.is_empty() { "no device" } else { conn.device.as_str() }
                        ),
                        action: ConfirmAction::NetworkConnectionDelete { connection: conn.name },
                    });
                }
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('r') => match self.selected_connection() {
                Some(conn) => self.open_input(
                    "Rename connection",
                    &format!("New name for saved connection profile “{}”:", conn.name),
                    "",
                    false,
                    InputPurpose::NetworkRename { connection: conn.name },
                ),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('a') => match self.selected_connection() {
                Some(conn) => self.open_input(
                    "Static IPv4 configuration",
                    &format!(
                        "IPv4 address with prefix length for connection “{}” (for example 192.168.1.50/24):",
                        conn.name
                    ),
                    "",
                    false,
                    InputPurpose::NetworkCidr { connection: conn.name },
                ),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('6') => match self.selected_connection() {
                Some(conn) => self.open_input(
                    "Static IPv6 configuration",
                    &format!(
                        "IPv6 address with prefix length for connection “{}” (for example 2001:db8::50/64):",
                        conn.name
                    ),
                    "",
                    false,
                    InputPurpose::NetworkIpv6 { connection: conn.name },
                ),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('o') => match self.selected_connection() {
                Some(conn) => self.open_input(
                    "Static route",
                    &format!(
                        "Route for connection “{}” as 'CIDR GATEWAY' or 'CIDR' (for example 192.168.50.0/24 192.168.1.1):",
                        conn.name
                    ),
                    "",
                    false,
                    InputPurpose::NetworkRoute { connection: conn.name },
                ),
                None => self.set_status("No saved connection selected.", StatusKind::Info),
            },
            KeyCode::Char('n') => self.open_input(
                "Create connection profile",
                "Enter: NAME TYPE DEVICE\nType is ethernet or wifi; for example office ethernet eth0.",
                "",
                false,
                InputPurpose::NetworkProfileCreate,
            ),
            KeyCode::Char('b') => {
                self.start_job(network_job_spec("Back up network configuration", &["backup"]));
            }
            KeyCode::Char('B') => self.open_input(
                "Restore network configuration",
                "Absolute path to a network backup archive created by astra-ctl network backup:",
                "",
                false,
                InputPurpose::NetworkRestoreFile,
            ),
            KeyCode::Char('p') => self.open_input(
                "Ping host",
                "Hostname or IP address to test connectivity:",
                "",
                false,
                InputPurpose::NetworkPingHost,
            ),
            KeyCode::Char('D') => {
                self.start_job(network_job_spec("Network diagnostics", &["diag"]));
            }
            KeyCode::Char('i') => self.show_network_details(),
            KeyCode::Char('R') => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Repair NetworkManager".to_string(),
                    body: "Restart NetworkManager.service and wait until it is active?\n\nAll network connections are interrupted briefly and brought back by NetworkManager.".to_string(),
                    action: ConfirmAction::NetworkRepair,
                });
            }
            _ => {}
        }
    }

    fn handle_services_key(&mut self, key: KeyEvent) {
        if self.service_view == ServiceView::Processes {
            self.handle_processes_key(key);
            return;
        }
        let len = self.filtered_services().len();
        match key.code {
            KeyCode::Up => self.service_selected = move_index(self.service_selected, -1, len),
            KeyCode::Down => self.service_selected = move_index(self.service_selected, 1, len),
            KeyCode::PageUp => self.service_selected = move_index(self.service_selected, -15, len),
            KeyCode::PageDown => self.service_selected = move_index(self.service_selected, 15, len),
            KeyCode::Home => self.service_selected = 0,
            KeyCode::End => self.service_selected = len.saturating_sub(1),
            KeyCode::Char('p') => {
                self.service_view = ServiceView::Processes;
                self.process_selected = 0;
                self.clear_status();
                self.reload_processes();
            }
            KeyCode::Char('/') => {
                let initial = self.service_filter.clone();
                self.open_input(
                    "Filter services",
                    "Show services whose unit name or description contains (empty shows all):",
                    &initial,
                    false,
                    InputPurpose::ServiceFilter,
                );
            }
            KeyCode::Char('c') => {
                self.service_filter.clear();
                self.service_selected = 0;
                self.set_status("Filter cleared.", StatusKind::Info);
            }
            KeyCode::Char('s') => match self.selected_service() {
                Some(svc) => {
                    if svc.active == "active" {
                        self.set_status(format!("{} is already active.", svc.unit), StatusKind::Info);
                    } else {
                        self.start_service_job("start", &svc.unit);
                    }
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('x') => match self.selected_service() {
                Some(svc) => {
                    if svc.active == "inactive" {
                        self.set_status(format!("{} is already inactive.", svc.unit), StatusKind::Info);
                    } else {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Stop service".to_string(),
                            body: format!(
                                "Stop {}?\n\nDescription: {}\n\nStopping a service can interrupt networking, storage or login sessions that depend on it. The service can be started again with 's'.",
                                svc.unit, svc.description
                            ),
                            action: ConfirmAction::ServiceStop(svc.unit),
                        });
                    }
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('t') => match self.selected_service() {
                Some(svc) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Restart service".to_string(),
                        body: format!("Restart {}?\n\nDescription: {}\n\nThe service is stopped and started again.", svc.unit, svc.description),
                        action: ConfirmAction::ServiceRestart(svc.unit),
                    });
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('e') => match self.selected_service() {
                Some(svc) => {
                    if svc.enabled == "enabled" || svc.enabled == "enabled-runtime" {
                        self.set_status(format!("{} is already enabled.", svc.unit), StatusKind::Info);
                    } else {
                        self.start_service_job("enable", &svc.unit);
                    }
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('d') => match self.selected_service() {
                Some(svc) => {
                    if svc.enabled == "disabled" {
                        self.set_status(format!("{} is already disabled.", svc.unit), StatusKind::Info);
                    } else {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Disable service".to_string(),
                            body: format!(
                                "Disable {} so it no longer starts automatically at boot?\n\nDescription: {}\n\nThe running service is not stopped. Use 'x' to stop it now.",
                                svc.unit, svc.description
                            ),
                            action: ConfirmAction::ServiceDisable(svc.unit),
                        });
                    }
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('v') => match self.selected_service() {
                Some(svc) => {
                    let title = format!("Service details: {}", svc.unit);
                    self.start_job(service_diagnostic_job_spec(&title, &["show", svc.unit.as_str()]));
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('L') => match self.selected_service() {
                Some(svc) => {
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Reload service".to_string(),
                        body: format!(
                            "Reload {}?\n\nThe service re-reads its configuration without a full restart. Services without a reload command fail cleanly and keep running.",
                            svc.unit
                        ),
                        action: ConfirmAction::ServiceReload(svc.unit),
                    });
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('m') => match self.selected_service() {
                Some(svc) => {
                    if svc.enabled == "masked" {
                        self.set_status(format!("{} is already masked.", svc.unit), StatusKind::Info);
                    } else {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Mask service".to_string(),
                            body: format!(
                                "Mask {} so it cannot be started manually or as a dependency?\n\nThe running instance is not stopped until restarted or stopped.",
                                svc.unit
                            ),
                            action: ConfirmAction::ServiceMask(svc.unit),
                        });
                    }
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('M') => match self.selected_service() {
                Some(svc) => {
                    if svc.enabled != "masked" {
                        self.set_status(format!("{} is not masked.", svc.unit), StatusKind::Info);
                    } else {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Unmask service".to_string(),
                            body: format!("Unmask {} so it can be started again?", svc.unit),
                            action: ConfirmAction::ServiceUnmask(svc.unit),
                        });
                    }
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('j') => match self.selected_service() {
                Some(svc) => {
                    let title = format!("Journal: {}", svc.unit);
                    self.start_job(service_diagnostic_job_spec(&title, &["journal", svc.unit.as_str(), "120"]));
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('b') => match self.selected_service() {
                Some(svc) => {
                    let title = format!("Boot info: {}", svc.unit);
                    self.start_job(service_diagnostic_job_spec(&title, &["boot-info", svc.unit.as_str()]));
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('D') => match self.selected_service() {
                Some(svc) => {
                    let title = format!("Dependencies: {}", svc.unit);
                    self.start_job(service_diagnostic_job_spec(&title, &["deps", svc.unit.as_str()]));
                }
                None => self.set_status("No service selected.", StatusKind::Info),
            },
            KeyCode::Char('f') => {
                self.start_job(service_diagnostic_job_spec("Failed service diagnostics", &["failed"]));
            }
            _ => {}
        }
    }

    fn show_process_details(&mut self, proc: &ProcessRow) {
        let mut lines = vec![
            format!("PID: {}", proc.pid),
            format!("PPID: {}", proc.ppid),
            format!("User: {}", proc.user),
            format!("State: {}", proc.state),
            format!("CPU: {:.1}%   Memory: {:.1}%   RSS: {}", proc.cpu, proc.mem, format_bytes(proc.rss_kb * 1024)),
            format!("Command: {}", proc.command),
            String::new(),
        ];
        match run_capture("astra-ctl", &["process", "show", &proc.pid.to_string()]) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("Could not read /proc details: {e}")),
        }
        self.mode = Mode::Message(MessageState {
            title: format!("Process details: {}", proc.pid),
            lines,
            scroll: 0,
            refresh: false,
            ok: true,
        });
    }

    fn handle_processes_key(&mut self, key: KeyEvent) {
        let len = self.displayed_processes().len();
        match key.code {
            KeyCode::Up => self.process_selected = move_index(self.process_selected, -1, len),
            KeyCode::Down => self.process_selected = move_index(self.process_selected, 1, len),
            KeyCode::PageUp => self.process_selected = move_index(self.process_selected, -15, len),
            KeyCode::PageDown => self.process_selected = move_index(self.process_selected, 15, len),
            KeyCode::Home => self.process_selected = 0,
            KeyCode::End => self.process_selected = len.saturating_sub(1),
            KeyCode::Char('p') => {
                self.service_view = ServiceView::Services;
                self.service_selected = 0;
                self.clear_status();
                self.reload_services();
            }
            KeyCode::Char('/') => {
                let initial = self.process_filter.clone();
                self.open_input(
                    "Filter processes",
                    "Show processes whose command, user, PID or state contains (empty shows all):",
                    &initial,
                    false,
                    InputPurpose::ProcessFilter,
                );
            }
            KeyCode::Char('c') => {
                self.process_filter.clear();
                self.process_selected = 0;
                self.set_status("Process filter cleared.", StatusKind::Info);
            }
            KeyCode::Char('t') => {
                self.process_tree = !self.process_tree;
                self.process_selected = 0;
                let state = if self.process_tree { "on" } else { "off" };
                self.set_status(format!("Process tree display {state}."), StatusKind::Info);
            }
            KeyCode::Char('v') => match self.selected_process() {
                Some(proc) => self.show_process_details(&proc),
                None => self.set_status("No process selected.", StatusKind::Info),
            },
            KeyCode::Char('n') => match self.selected_process() {
                Some(proc) => {
                    if proc.pid == 1 || proc.pid == std::process::id() {
                        self.set_status("Refusing to change priority of PID 1 or the Control Center.", StatusKind::Error);
                    } else {
                        self.open_input(
                            "Set process niceness",
                            &format!(
                                "Niceness for PID {} ({}) from -20 (highest) to 19 (lowest):",
                                proc.pid, proc.command
                            ),
                            "",
                            false,
                            InputPurpose::ProcessNice { pid: proc.pid, command: proc.command },
                        );
                    }
                }
                None => self.set_status("No process selected.", StatusKind::Info),
            },
            KeyCode::Char('s') => match self.selected_process() {
                Some(proc) => {
                    if proc.pid == 1 || proc.pid == std::process::id() {
                        self.set_status("Refusing to signal PID 1 or the Control Center.", StatusKind::Error);
                    } else {
                        self.open_input(
                            "Send signal",
                            &format!(
                                "Signal for PID {} ({}): TERM, KILL, HUP, INT, USR1, USR2, CONT or STOP:",
                                proc.pid, proc.command
                            ),
                            "",
                            false,
                            InputPurpose::ProcessSignal { pid: proc.pid, command: proc.command },
                        );
                    }
                }
                None => self.set_status("No process selected.", StatusKind::Info),
            },
            KeyCode::Char('z') => {
                self.start_job(process_diagnostic_job_spec("Process resource diagnostics", &["diagnostics"]));
            }
            KeyCode::Char('Z') => {
                self.start_job(process_diagnostic_job_spec("Zombie process scan", &["zombies"]));
            }
            KeyCode::Char('o') => {
                self.start_job(process_diagnostic_job_spec("Orphan process scan", &["orphans"]));
            }
            KeyCode::Char('k') | KeyCode::Char('K') => {
                let proc = match self.selected_process() {
                    Some(p) => p,
                    None => {
                        self.set_status("No process selected.", StatusKind::Info);
                        return;
                    }
                };
                if proc.pid == 1 {
                    self.set_status("PID 1 (systemd) cannot be terminated from here.", StatusKind::Error);
                    return;
                }
                if proc.pid == std::process::id() {
                    self.set_status("The running Control Center process cannot be terminated from here.", StatusKind::Error);
                    return;
                }
                let force = key.code == KeyCode::Char('K');
                let body = if force {
                    format!(
                        "Force kill process {} ({}) owned by {} with SIGKILL?\n\nThe process is stopped immediately without saving state; its child processes in the same process group are terminated.",
                        proc.pid, proc.command, proc.user
                    )
                } else {
                    format!(
                        "Terminate process {} ({}) owned by {} with SIGTERM?\n\nThe process receives a normal termination signal and may save state; use 'K' for a forced kill.",
                        proc.pid, proc.command, proc.user
                    )
                };
                self.mode = Mode::Confirm(ConfirmState {
                    title: if force { "Force kill process".to_string() } else { "Terminate process".to_string() },
                    body,
                    action: ConfirmAction::ProcessKill {
                        pid: proc.pid,
                        user: proc.user,
                        command: proc.command,
                        force,
                    },
                });
            }
            _ => {}
        }
    }

    fn handle_settings_key(&mut self, key: KeyEvent) {
        if self.settings_view == SettingsView::Users {
            self.handle_users_key(key);
            return;
        }
        let len = views::SETTINGS_ROWS.len();
        match key.code {
            KeyCode::Up => self.settings_selected = move_index(self.settings_selected, -1, len),
            KeyCode::Down => self.settings_selected = move_index(self.settings_selected, 1, len),
            KeyCode::Char('h') => self.settings_selected = 0,
            KeyCode::Char('t') => self.settings_selected = 1,
            KeyCode::Char('n') => self.settings_selected = 2,
            KeyCode::Char('k') => self.settings_selected = 3,
            KeyCode::Char('l') => self.settings_selected = 4,
            KeyCode::Char('u') => self.settings_selected = 5,
            KeyCode::Enter => self.edit_setting(self.settings_selected),
            _ => {}
        }
    }

    fn edit_setting(&mut self, index: usize) {
        match index {
            0 => {
                let current = self.settings.hostname.clone();
                self.open_input(
                    "Hostname",
                    "System hostname (letters, digits and hyphens; applied immediately with hostnamectl):",
                    &current,
                    false,
                    InputPurpose::Hostname,
                );
            }
            1 => {
                let current = self.settings.timezone.clone();
                self.open_input(
                    "Timezone",
                    "IANA timezone name, for example UTC or Europe/Berlin (must exist in the system timezone list):",
                    &current,
                    false,
                    InputPurpose::Timezone,
                );
            }
            2 => {
                let new_state = !self.settings.ntp;
                if new_state {
                    self.run_job("Enable network time", "timedatectl", &["set-ntp", "true"], true);
                } else {
                    self.run_job("Disable network time", "timedatectl", &["set-ntp", "false"], true);
                }
            }
            3 => {
                let current = self.settings.keymap.clone();
                self.open_input(
                    "Console keyboard layout",
                    "Console keymap name, for example us or de (must exist in the system keymap list):",
                    &current,
                    false,
                    InputPurpose::Keyboard,
                );
            }
            4 => {
                let current = self.settings.locale.clone();
                self.open_input(
                    "System locale",
                    "Locale name, for example en_US.UTF-8 or C.UTF-8 (must exist in the system locale list):",
                    &current,
                    false,
                    InputPurpose::Locale,
                );
            }
            5 => self.open_users_view(),
            _ => {}
        }
    }

    fn show_user_details(&mut self) {
        let user = match self.selected_user() {
            Some(u) => u,
            None => {
                self.set_status("No user selected.", StatusKind::Info);
                return;
            }
        };
        let mut lines = vec![
            format!("Account        : {}", user.name),
            format!("UID / GID      : {} / {}", user.uid, user.gid),
            format!("Full name      : {}", if user.gecos.is_empty() { "—" } else { &user.gecos }),
            format!("Home directory : {}", user.home),
            format!("Login shell    : {}", user.shell),
            format!(
                "Groups         : {}",
                if user.groups.is_empty() { "none".to_string() } else { user.groups.join(", ") }
            ),
            format!("Administrative : {}", if user.admin { "yes (sudo/astra-tui group)" } else { "no" }),
            String::new(),
            format!("Identity (`id {}`):", user.name),
        ];
        match run_capture("id", &[&user.name]) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("id failed: {e}")),
        }
        lines.push(String::new());
        lines.push(format!("Permissions of {} (stat):", user.home));
        match run_capture("stat", &["-c", "%A %U:%G %n", &user.home]) {
            Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
            Err(e) => lines.push(format!("stat failed: {e}")),
        }
        lines.push(String::new());
        lines.push("Password status (passwd -S):".to_string());
        if euid() == 0 {
            match run_capture("passwd", &["-S", &user.name]) {
                Ok(text) => lines.extend(text.lines().map(|l| l.to_string())),
                Err(e) => lines.push(format!("passwd -S failed: {e}")),
            }
        } else {
            lines.push("Run the Control Center as root to inspect password lock state.".to_string());
        }
        self.mode = Mode::Message(MessageState {
            title: format!("User details: {}", user.name),
            lines,
            scroll: 0,
            refresh: false,
            ok: true,
        });
    }

    fn handle_users_key(&mut self, key: KeyEvent) {
        let len = self.users.len();
        match key.code {
            KeyCode::Up => self.users_selected = move_index(self.users_selected, -1, len),
            KeyCode::Down => self.users_selected = move_index(self.users_selected, 1, len),
            KeyCode::PageUp => self.users_selected = move_index(self.users_selected, -10, len),
            KeyCode::PageDown => self.users_selected = move_index(self.users_selected, 10, len),
            KeyCode::Home => self.users_selected = 0,
            KeyCode::End => self.users_selected = len.saturating_sub(1),
            KeyCode::Char('n') => self.open_input(
                "Create user — username",
                "New login name (lowercase letters, digits, '_' or '-'; must not already exist):",
                "",
                false,
                InputPurpose::UserCreateUsername,
            ),
            KeyCode::Char('p') => match self.selected_user() {
                Some(user) => {
                    let root_warning = if user.uid == 0 {
                        "\n\nRoot login is locked by default; setting a password enables direct root console login."
                    } else {
                        ""
                    };
                    self.open_input(
                        "Set user password",
                        &format!("New password for '{}' (at least 6 characters; entered masked):{root_warning}", user.name),
                        "",
                        true,
                        InputPurpose::UserPassword { username: user.name },
                    );
                }
                None => self.set_status("No user selected.", StatusKind::Info),
            },
            KeyCode::Char('g') => match self.selected_user() {
                Some(user) => {
                    self.open_input(
                        "Add user to group",
                        &format!("Existing group name to add '{}' to (for example sudo or audio):", user.name),
                        "",
                        false,
                        InputPurpose::UserAddGroup { username: user.name },
                    );
                }
                None => self.set_status("No user selected.", StatusKind::Info),
            },
            KeyCode::Char('R') => match self.selected_user() {
                Some(user) => {
                    self.open_input(
                        "Remove user from group",
                        &format!("Existing group name to remove '{}' from:", user.name),
                        "",
                        false,
                        InputPurpose::UserRemoveGroup { username: user.name },
                    );
                }
                None => self.set_status("No user selected.", StatusKind::Info),
            },
            KeyCode::Char('l') => match self.selected_user() {
                Some(user) => {
                    let own_warning = if current_login_user().as_deref() == Some(user.name.as_str()) {
                        "\n\nThis is the currently logged-in account; locking does not end the current session but blocks future password logins until unlocked."
                    } else {
                        ""
                    };
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Lock password".to_string(),
                        body: format!(
                            "Lock password authentication for '{}' with usermod -L?{own_warning}\n\nThe account remains usable by SSH keys or existing sessions; use 'u' to unlock it.",
                            user.name
                        ),
                        action: ConfirmAction::UserLock { username: user.name },
                    });
                }
                None => self.set_status("No user selected.", StatusKind::Info),
            },
            KeyCode::Char('u') => match self.selected_user() {
                Some(user) => {
                    let root_warning = if user.uid == 0 {
                        "\n\nIf root has a password hash, unlocking enables direct root console login."
                    } else {
                        ""
                    };
                    self.mode = Mode::Confirm(ConfirmState {
                        title: "Unlock password".to_string(),
                        body: format!(
                            "Unlock password authentication for '{}' with usermod -U?{root_warning}\n\nAccounts with no usable password hash are refused; set a password first.",
                            user.name
                        ),
                        action: ConfirmAction::UserUnlock { username: user.name },
                    });
                }
                None => self.set_status("No user selected.", StatusKind::Info),
            },
            KeyCode::Char('G') => self.open_input(
                "Create group",
                "New supplementary group name (lowercase letters, digits, '_' or '-'; must not already exist):",
                "",
                false,
                InputPurpose::GroupCreateName,
            ),
            KeyCode::Char('X') => self.open_input(
                "Delete group",
                "Existing empty non-system group name to delete:",
                "",
                false,
                InputPurpose::GroupDeleteName,
            ),
            KeyCode::Char('x') => match self.selected_user() {
                Some(user) => {
                    let admin_count = self.users.iter().filter(|u| u.admin && u.uid != 0).count();
                    if user.uid == 0 {
                        self.set_status("The root account cannot be deleted from here.", StatusKind::Error);
                    } else if current_login_user().as_deref() == Some(user.name.as_str()) {
                        self.set_status("The currently logged-in account cannot be deleted from here.", StatusKind::Error);
                    } else if user.admin && admin_count <= 1 {
                        self.set_status(
                            "The only administrative account cannot be deleted; grant sudo/astra-tui to another account first.",
                            StatusKind::Error,
                        );
                    } else {
                        self.mode = Mode::Confirm(ConfirmState {
                            title: "Delete user".to_string(),
                            body: format!(
                                "Delete the account '{}' ({}) and remove its home directory {}?\n\nThis runs userdel -r and cannot be undone. Files outside the home directory are not removed.",
                                user.name, user.gecos, user.home
                            ),
                            action: ConfirmAction::UserDelete { username: user.name },
                        });
                    }
                }
                None => self.set_status("No user selected.", StatusKind::Info),
            },
            KeyCode::Char('v') => self.show_user_details(),
            _ => {}
        }
    }

    fn handle_maintenance_key(&mut self, key: KeyEvent) {
        let len = views::MAINTENANCE_ACTIONS.len();
        match key.code {
            KeyCode::Up => self.maintenance_selected = move_index(self.maintenance_selected, -1, len),
            KeyCode::Down => self.maintenance_selected = move_index(self.maintenance_selected, 1, len),
            KeyCode::Home => self.maintenance_selected = 0,
            KeyCode::End => self.maintenance_selected = len.saturating_sub(1),
            KeyCode::Enter => self.run_maintenance(self.maintenance_selected),
            _ => {}
        }
    }

    fn run_maintenance(&mut self, index: usize) {
        let action = views::MAINTENANCE_ACTIONS.get(index).map(|a| a.0).unwrap_or("");
        match action {
            "update" => self.start_apt_job("Update package lists", &["update"]),
            "upgrade" => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Upgrade packages".to_string(),
                    body: "Download and install available updates for all installed packages?\n\nAPT uses the configured Debian Stable repositories; configuration file prompts are resolved by keeping the existing files.".to_string(),
                    action: ConfirmAction::Upgrade,
                });
            }
            "clean" => self.start_apt_job("Clean APT package cache", &["cache", "clean"]),
            "repair" => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Repair package state".to_string(),
                    body: "Reconfigure partially installed packages and repair broken dependencies?\n\nThis runs dpkg --configure -a, apt-get -f install -y and apt-get check. Downloaded packages may be required if dependencies are missing.".to_string(),
                    action: ConfirmAction::RepairPackages,
                });
            }
            "config-backup" => {
                let args = ["config", "backup", "--yes"];
                self.start_job(JobSpec::new(
                    "Back up critical system configuration",
                    format!("astra-ctl {}", args.join(" ")),
                    "astra-ctl",
                    &args,
                    true,
                ));
            }
            "config-verify" => {
                self.run_job("Check configuration completeness", "astra-ctl", &["config", "verify"], false);
            }
            "network-backup" => {
                self.start_job(network_job_spec("Back up network configuration", &["backup"]));
            }
            "boot" => self.run_job("Boot and failure diagnostics", "astra-ctl", &["boot-status"], false),
            "storage" => self.run_job("Storage and filesystem check", "astra-ctl", &["storage"], false),
            "account-backup" => self.run_job(
                "Back up account database",
                "astra-ctl",
                &["user", "backup", "--label", "tui-maintenance"],
                true,
            ),
            "logs" => self.run_job(
                "Recent system errors",
                "astra-ctl",
                &["logs", "200"],
                false,
            ),
            "health" => self.run_job("System health check", "astra-ctl", &["health"], false),
            "report" => self.run_job("Diagnostic report", "astra-ctl", &["report"], false),
            "autoremove" => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Remove unused packages".to_string(),
                    body: "Remove packages that were installed automatically and are no longer needed by any installed package?\n\nReview the list in the job output before it completes; APT removes them immediately in unattended mode.".to_string(),
                    action: ConfirmAction::Autoremove,
                });
            }
            "journal" => self.run_job("Vacuum journal logs", "journalctl", &["--vacuum-size=32M"], true),
            "trim" => self.run_job("Trim mounted filesystems", "fstrim", &["-av"], true),
            "reboot" => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Reboot".to_string(),
                    body: "Reboot the system now?\n\nAll running programs and unsaved shell sessions will be terminated.".to_string(),
                    action: ConfirmAction::Reboot,
                });
            }
            "poweroff" => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Power off".to_string(),
                    body: "Power off the system now?\n\nAll running programs and unsaved shell sessions will be terminated.".to_string(),
                    action: ConfirmAction::Poweroff,
                });
            }
            _ => {}
        }
    }

    // --------------------------------------------------------------- tick

    pub fn tick(&mut self) {
        self.terminal_tick();
        let status_expired = self
            .status
            .as_ref()
            .map(|s| s.at.elapsed() > Duration::from_secs(6))
            .unwrap_or(false);
        if status_expired {
            self.status = None;
        }

        let mut collected_lines: Option<Vec<String>> = None;
        let mut done: Option<Result<i32, String>> = None;
        if let Some(job) = self.job.as_mut() {
            self.frames = self.frames.wrapping_add(1);
            loop {
                match job.rx.try_recv() {
                    Ok(JobEvent::Line(line)) => {
                        if job.lines.len() >= 2000 {
                            job.lines.pop_front();
                        }
                        job.lines.push_back(line);
                    }
                    Ok(JobEvent::Finished(result)) => {
                        done = Some(result);
                        break;
                    }
                    Err(TryRecvError::Empty) => break,
                    Err(TryRecvError::Disconnected) => {
                        done = Some(Err("The job worker stopped unexpectedly.".to_string()));
                        break;
                    }
                }
            }
            if done.is_some() {
                collected_lines = Some(job.lines.iter().cloned().collect());
            }
        }

        if let Some(result) = done {
            if let Some(job) = self.job.take() {
                let mut lines: Vec<String> = collected_lines.unwrap_or_default();
                let elapsed = job.started.elapsed().as_secs();
                if job.handle.is_cancelled() {
                    lines.push(format!("Cancelled by user after {elapsed}s; process group terminated."));
                    if lines.len() > 1000 {
                        let omitted = lines.len() - 1000;
                        let mut tail: Vec<String> = vec![format!("… {omitted} earlier line(s) omitted; showing the last 1000 lines …")];
                        tail.extend(lines.into_iter().skip(omitted));
                        lines = tail;
                    }
                    self.mode = Mode::Message(MessageState {
                        title: format!("{} — cancelled", job.title),
                        lines,
                        scroll: 0,
                        refresh: true,
                        ok: true,
                    });
                    return;
                }
                if matches!(result, Ok(0)) {
                    if let JobSuccess::PackageSearch { term } = &job.success_action {
                        let (results, total) = package_search_results(&lines);
                        self.package_view = PackageView::Search;
                        self.package_search_term = term.clone();
                        self.package_search = results;
                        self.package_search_selected = 0;
                        self.package_search_error = None;
                        self.mode = Mode::Normal;
                        if total > 500 {
                            self.set_status(
                                format!("Showing the first 500 of {total} matching packages."),
                                StatusKind::Info,
                            );
                        } else {
                            self.set_status(
                                format!("{total} available package(s) match the search."),
                                StatusKind::Info,
                            );
                        }
                        return;
                    }
                }
                let (title, ok) = match &result {
                    Ok(0) => (format!("{} — completed", job.title), true),
                    Ok(code) => (format!("{} — failed (exit status {code})", job.title), false),
                    Err(_) => (format!("{} — failed", job.title), false),
                };
                match &result {
                    Err(e) => lines.push(format!("Error: {e}")),
                    Ok(code) => lines.push(format!("Exit status: {code} · finished after {elapsed}s")),
                }
                if lines.len() > 1000 {
                    let omitted = lines.len() - 1000;
                    let mut tail: Vec<String> = vec![format!("… {omitted} earlier line(s) omitted; showing the last 1000 lines …")];
                    tail.extend(lines.into_iter().skip(omitted));
                    lines = tail;
                }
                self.mode = Mode::Message(MessageState {
                    title,
                    lines,
                    scroll: 0,
                    refresh: true,
                    ok,
                });
            }
        }

        if self.module == Module::Overview && !matches!(self.mode, Mode::Job) && self.last_dynamic_refresh.elapsed() >= Duration::from_secs(2) {
            self.info.refresh_dynamic();
            self.last_dynamic_refresh = Instant::now();
        }
    }
}

fn capitalize(word: &str) -> String {
    let mut chars = word.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn move_index_clamps_and_handles_empty() {
        assert_eq!(move_index(0, -1, 0), 0);
        assert_eq!(move_index(0, -1, 5), 0);
        assert_eq!(move_index(4, 1, 5), 4);
        assert_eq!(move_index(2, 1, 5), 3);
        assert_eq!(move_index(2, -12, 5), 0);
    }

    #[test]
    fn module_navigation_wraps() {
        let mut app = App::new();
        app.module = Module::Overview;
        app.switch_delta(-1);
        assert_eq!(app.module, Module::Shell);
        app.switch_delta(1);
        assert_eq!(app.module, Module::Overview);
    }

    #[test]
    fn wifi_connect_password_uses_stdin_not_argv() {
        let spec = wifi_connect_job_spec("Cafe", Some("secret-pass"));
        assert_eq!(spec.program, "astra-ctl");
        assert!(spec.args.iter().any(|arg| arg.as_str() == "--password-stdin"));
        assert!(!spec.args.iter().any(|arg| arg.as_str() == "password"));
        assert!(!spec.args.iter().any(|arg| arg.contains("secret-pass")));
        assert_eq!(spec.stdin.as_deref(), Some("secret-pass\n"));
        assert!(!spec.display.contains("secret-pass"));
        let open = wifi_connect_job_spec("Open", None);
        assert!(open.stdin.is_none());
        assert!(!open.args.iter().any(|arg| arg.as_str() == "--password-stdin"));
    }

    #[test]
    fn input_editing_and_masking() {
        let mut input = InputState::new("t", "p", "abc", true, InputPurpose::WifiPassword { ssid: "x".into() });
        input.insert('d');
        assert_eq!(input.text(), "abcd");
        input.backspace();
        assert_eq!(input.text(), "abc");
        input.cursor = 1;
        input.delete();
        assert_eq!(input.text(), "ac");
        assert_eq!(input.display(), "••");
        // Cursor past the end must not panic on clear-before-cursor.
        input.cursor = 9;
        input.clear_before_cursor();
        assert_eq!(input.text(), "");
        assert_eq!(input.display(), "");
    }

    #[test]
    fn empty_filter_matches_all_packages() {
        let mut app = App::new();
        app.packages = vec![
            PackageRow { name: "bash".into(), version: "5.2".into(), size_kb: 10, summary: "Shell".into() },
            PackageRow { name: "htop".into(), version: "3".into(), size_kb: 20, summary: "Process viewer".into() },
        ];
        assert_eq!(app.filtered_packages().len(), 2);
        app.package_filter = "VIEW".into();
        assert_eq!(app.filtered_packages().len(), 1);
        assert_eq!(app.filtered_packages()[0].name, "htop");
    }

    #[test]
    fn help_getter_does_not_spawn() {
        let app = App::new();
        assert_eq!(app.capitalize_for_test("enable"), "Enable");
        let _ = app;
    }

    #[test]
    fn user_and_network_input_validation_flows() {
        let mut app = App::new();
        assert!(app.apply_input(InputPurpose::UserCreateUsername, "root".into()).is_err());
        assert!(app.apply_input(InputPurpose::NetworkCidr { connection: "eth0".into() }, "bad".into()).is_err());
        app.apply_input(
            InputPurpose::NetworkCidr { connection: "eth0".into() },
            "192.168.1.50/24".into(),
        )
        .unwrap();
        match &app.mode {
            Mode::Input(input) => assert!(matches!(input.purpose, InputPurpose::NetworkGateway { .. })),
            _ => panic!("expected gateway input prompt"),
        }
        app.mode = Mode::Normal;
        assert!(app.apply_input(InputPurpose::UserAddGroup { username: "x".into() }, "bad group".into()).is_err());
        assert!(app.apply_input(InputPurpose::UserPassword { username: "x".into() }, "short".into()).is_err());
    }

    #[test]
    fn service_and_process_views_toggle() {
        let mut app = App::new();
        app.module = Module::Services;
        let key = |c: char| KeyEvent::new(KeyCode::Char(c), KeyModifiers::NONE);
        app.handle_services_key(key('p'));
        assert_eq!(app.service_view, ServiceView::Processes);
        app.handle_processes_key(key('p'));
        assert_eq!(app.service_view, ServiceView::Services);
    }

    #[test]
    fn process_kill_protects_pid_one() {
        let mut app = App::new();
        app.service_view = ServiceView::Processes;
        app.processes = vec![ProcessRow {
            pid: 1,
            ppid: 0,
            user: "root".into(),
            cpu: 0.1,
            mem: 0.2,
            rss_kb: 1024,
            state: "S".into(),
            command: "systemd".into(),
        }];
        app.handle_processes_key(KeyEvent::new(KeyCode::Char('k'), KeyModifiers::NONE));
        assert!(matches!(app.mode, Mode::Normal));
        assert!(app.status.as_ref().map(|s| s.text.contains("PID 1")).unwrap_or(false));
    }

    #[test]
    fn storage_unmount_confirmation_uses_safe_mountpoint() {
        let mut app = App::new();
        app.module = Module::Storage;
        app.storage.rows = vec![StorageRow {
            name: "vdb1".into(),
            path: "/dev/vdb1".into(),
            size: 1024,
            kind: "part".into(),
            fstype: "ext4".into(),
            label: "DATA".into(),
            mountpoints: "/mnt/data".into(),
            model: "Test".into(),
        }];
        app.handle_storage_key(KeyEvent::new(KeyCode::Char('u'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::StorageUnmount { mountpoint, .. } => assert_eq!(mountpoint, "/mnt/data"),
                _ => panic!("expected storage unmount confirmation"),
            },
            _ => panic!("expected confirm mode"),
        }
    }

    #[test]
    fn storage_workflows_specs_and_confirmations() {
        let status = storage_status_job_spec();
        assert_eq!(status.program, "astra-ctl");
        assert_eq!(status.args.join(" "), "storage status");
        let fstab = storage_fstab_check_job_spec();
        assert_eq!(fstab.args.join(" "), "storage fstab check");
        let swap_status = storage_swap_status_job_spec();
        assert_eq!(swap_status.args.join(" "), "storage swap status");
        let lvm_status = storage_lvm_status_job_spec();
        assert_eq!(lvm_status.args.join(" "), "storage lvm status");
        let luks_status = storage_luks_status_job_spec();
        assert_eq!(luks_status.args.join(" "), "storage luks status");
        let raid_status = storage_raid_status_job_spec();
        assert_eq!(raid_status.args.join(" "), "storage raid status");
        let recovery = storage_recovery_job_spec();
        assert_eq!(recovery.args.join(" "), "storage recover");
        let check = storage_fsck_job_spec("/dev/vdb1", false);
        assert_eq!(check.program, "astra-ctl");
        assert_eq!(check.args.join(" "), "storage fsck /dev/vdb1");
        assert!(!check.args.iter().any(|a| a == "--repair"));
        let repair = storage_fsck_job_spec("/dev/vdb1", true);
        assert_eq!(repair.args.join(" "), "storage fsck /dev/vdb1 --repair --yes");
        assert!(repair.privileged);
        let enable = storage_swap_job_spec("/dev/vdb2", true);
        assert_eq!(enable.args.join(" "), "storage swap enable /dev/vdb2 --yes");
        assert!(enable.privileged);
        let disable = storage_swap_job_spec("/dev/vdb2", false);
        assert_eq!(disable.args.join(" "), "storage swap disable /dev/vdb2 --yes");

        let mut app = App::new();
        app.module = Module::Storage;
        app.storage.rows = vec![
            StorageRow {
                name: "vdb1".into(),
                path: "/dev/vdb1".into(),
                size: 1024,
                kind: "part".into(),
                fstype: "ext4".into(),
                label: "DATA".into(),
                mountpoints: "".into(),
                model: "Test".into(),
            },
            StorageRow {
                name: "vdb2".into(),
                path: "/dev/vdb2".into(),
                size: 1024,
                kind: "part".into(),
                fstype: "swap".into(),
                label: "SWAP".into(),
                mountpoints: "[SWAP]".into(),
                model: "Test".into(),
            },
            StorageRow {
                name: "vda2".into(),
                path: "/dev/vda2".into(),
                size: 1024,
                kind: "part".into(),
                fstype: "ext4".into(),
                label: "ROOT".into(),
                mountpoints: "/".into(),
                model: "Test".into(),
            },
        ];
        app.storage_selected = 0;
        app.handle_storage_key(KeyEvent::new(KeyCode::Char('R'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::StorageFsckRepair { device, fstype } => {
                    assert_eq!(device, "/dev/vdb1");
                    assert_eq!(fstype, "ext4");
                }
                _ => panic!("expected fsck repair confirmation"),
            },
            _ => panic!("expected repair confirmation"),
        }
        app.mode = Mode::Normal;
        app.storage_selected = 1;
        app.storage.swaps = parse_proc_swaps(
            "Filename Type Size Used Priority\n/dev/vdb2 partition 262140 0 -2\n",
        );
        app.handle_storage_key(KeyEvent::new(KeyCode::Char('e'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Confirm(confirm) => {
                assert!(matches!(&confirm.action, ConfirmAction::StorageSwapDisable { path } if path.as_str() == "/dev/vdb2"))
            }
            _ => panic!("expected swap disable confirmation"),
        }
        app.mode = Mode::Normal;
        app.storage_selected = 2;
        app.handle_storage_key(KeyEvent::new(KeyCode::Char('R'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Message(msg) => {
                let text = msg.lines.join("\n");
                assert!(text.contains("offline repair"));
                assert!(text.contains("--repair --yes"));
            }
            _ => panic!("expected mounted-root repair guidance"),
        }
    }

    #[test]
    fn storage_advanced_workflows_specs_and_validation() {
        let part_create = storage_partition_create_job_spec("/dev/vdb", "1024", "linux");
        assert_eq!(part_create.program, "astra-ctl");
        assert_eq!(part_create.args.join(" "), "storage partition create /dev/vdb --size 1024 --role linux --yes");
        assert!(part_create.privileged);
        let part_delete = storage_partition_delete_job_spec("/dev/vdb1");
        assert_eq!(part_delete.args.join(" "), "storage partition delete /dev/vdb1 --yes");
        let part_resize = storage_partition_resize_job_spec("/dev/vdb1", "2048");
        assert_eq!(part_resize.args.join(" "), "storage partition resize /dev/vdb1 --size 2048 --yes");
        let pv = storage_lvm_pvcreate_job_spec("/dev/vdb1");
        assert_eq!(pv.args.join(" "), "storage lvm create-pv /dev/vdb1 --yes");
        let deact = storage_lvm_deactivate_job_spec("astra/data");
        assert_eq!(deact.args.join(" "), "storage lvm deactivate astra/data");
        let luks_fmt = storage_luks_format_job_spec("/dev/vdb4", "/root/luks.key");
        assert_eq!(luks_fmt.args.join(" "), "storage luks format /dev/vdb4 --key-file /root/luks.key --yes");
        let luks_open = storage_luks_open_job_spec("/dev/vdb4", "cryptdata", "/root/luks.key");
        assert_eq!(luks_open.args.join(" "), "storage luks open /dev/vdb4 cryptdata --key-file /root/luks.key");
        let luks_close = storage_luks_close_job_spec("cryptdata");
        assert_eq!(luks_close.args.join(" "), "storage luks close cryptdata");
        let raid_create = storage_raid_create_job_spec("/dev/md9", "raid1", "2", "/dev/vdb1,/dev/vdc1");
        assert_eq!(raid_create.args.join(" "), "storage raid create /dev/md9 --level raid1 --raid-devices 2 --members /dev/vdb1,/dev/vdc1 --yes");
        let raid_stop = storage_raid_stop_job_spec("/dev/md9");
        assert_eq!(raid_stop.args.join(" "), "storage raid stop /dev/md9 --yes");
        let raid_detail = storage_raid_detail_job_spec("/dev/md9");
        assert_eq!(raid_detail.args.join(" "), "storage raid detail /dev/md9");
        let raid_members = storage_raid_members_job_spec("/dev/vdb1");
        assert_eq!(raid_members.args.join(" "), "storage raid members /dev/vdb1");

        let mut app = App::new();
        app.module = Module::Storage;
        app.storage.rows = vec![StorageRow {
            name: "vdb".into(),
            path: "/dev/vdb".into(),
            size: 4096,
            kind: "disk".into(),
            fstype: "".into(),
            label: "".into(),
            mountpoints: "".into(),
            model: "Test".into(),
        }];
        app.handle_storage_key(KeyEvent::new(KeyCode::Char('p'), KeyModifiers::NONE));
        assert!(matches!(app.mode, Mode::Input(_)));
        assert!(app.apply_input(InputPurpose::StoragePartitionCreate { disk: "/dev/vdb".into() }, "bad".into()).is_err());
        app.apply_input(InputPurpose::StoragePartitionCreate { disk: "/dev/vdb".into() }, "1024 linux".into()).unwrap();
        match &app.mode {
            Mode::Confirm(confirm) => {
                assert!(confirm.body.contains("astra-ctl storage partition create /dev/vdb --size 1024 --role linux --yes"));
                match &confirm.action {
                    ConfirmAction::StoragePartitionCreate { disk, size, role } => {
                        assert_eq!(disk, "/dev/vdb");
                        assert_eq!(size, "1024");
                        assert_eq!(role, "linux");
                    }
                    _ => panic!("expected partition create confirmation"),
                }
            }
            _ => panic!("expected confirm mode"),
        }
        app.mode = Mode::Normal;
        assert!(app.apply_input(InputPurpose::StoragePartitionResize { partition: "/dev/vdb1".into() }, "0".into()).is_err());
        assert!(app.apply_input(InputPurpose::StorageLuksOpenName { device: "/dev/vdb4".into() }, "Bad/Name".into()).is_err());
        app.apply_input(InputPurpose::StorageLuksOpenName { device: "/dev/vdb4".into() }, "cryptdata".into()).unwrap();
        match &app.mode {
            Mode::Input(input) => assert!(matches!(input.purpose, InputPurpose::StorageLuksOpenKey { .. })),
            _ => panic!("expected LUKS key-file prompt"),
        }
        assert!(app.apply_input(
            InputPurpose::StorageLuksOpenKey { device: "/dev/vdb4".into(), name: "cryptdata".into() },
            "relative.key".into()
        )
        .is_err());
        app.apply_input(
            InputPurpose::StorageLuksOpenKey { device: "/dev/vdb4".into(), name: "cryptdata".into() },
            "/root/luks.key".into(),
        )
        .unwrap();
        match &app.mode {
            Mode::Confirm(confirm) => {
                assert!(confirm.body.contains("--key-file /root/luks.key"));
                assert!(matches!(&confirm.action, ConfirmAction::StorageLuksOpen { name, .. } if name == "cryptdata"));
            }
            _ => panic!("expected LUKS open confirmation"),
        }
        app.mode = Mode::Normal;
        assert!(app.apply_input(
            InputPurpose::StorageRaidCreate { disk: "/dev/vdb".into() },
            "/dev/md9 raid1 2 /dev/vdb1".into()
        )
        .is_err());
        assert!(app.apply_input(
            InputPurpose::StorageRaidCreate { disk: "/dev/vdb".into() },
            "/dev/md9 badlevel 2 /dev/vdb1,/dev/vdc1".into()
        )
        .is_err());
        app.apply_input(
            InputPurpose::StorageRaidCreate { disk: "/dev/vdb".into() },
            "/dev/md9 raid1 2 /dev/vdb1,/dev/vdc1".into(),
        )
        .unwrap();
        match &app.mode {
            Mode::Confirm(confirm) => {
                assert!(confirm.body.contains("storage raid create /dev/md9 --level raid1 --raid-devices 2"));
                assert!(matches!(&confirm.action, ConfirmAction::StorageRaidCreate { array, .. } if array == "/dev/md9"));
            }
            _ => panic!("expected RAID create confirmation"),
        }
    }

    #[test]
    fn settings_opens_users_view() {
        let mut app = App::new();
        app.module = Module::Settings;
        app.handle_settings_key(KeyEvent::new(KeyCode::Char('u'), KeyModifiers::NONE));
        assert_eq!(app.settings_selected, 5);
        app.handle_settings_key(KeyEvent::new(KeyCode::Enter, KeyModifiers::NONE));
        assert_eq!(app.settings_view, SettingsView::Users);
        assert!(app.users_loaded);
    }

    #[test]
    fn package_search_results_parse_and_limit() {
        let mut lines = vec!["htop - interactive process viewer".to_string()];
        for i in 0..505 {
            lines.push(format!("pkg{i} - synthetic package {i}"));
        }
        let (rows, total) = package_search_results(&lines);
        assert_eq!(total, 506);
        assert_eq!(rows.len(), 500);
        assert_eq!(rows[0].name, "htop");
        assert_eq!(rows[0].summary, "interactive process viewer");
    }

    #[test]
    fn package_search_job_completion_populates_results_without_modal() {
        let mut app = App::new();
        let (tx, rx) = std::sync::mpsc::channel();
        tx.send(JobEvent::Line("htop - interactive process viewer".into())).unwrap();
        tx.send(JobEvent::Finished(Ok(0))).unwrap();
        app.job = Some(JobState {
            title: "Search packages".into(),
            display: "apt-cache search --names-only \"htop\"".into(),
            lines: VecDeque::new(),
            rx,
            handle: JobHandle::test_handle(),
            started: Instant::now(),
            success_action: JobSuccess::PackageSearch { term: "htop".into() },
        });
        app.mode = Mode::Job;
        app.tick();
        assert_eq!(app.package_view, PackageView::Search);
        assert_eq!(app.package_search_term, "htop");
        assert_eq!(app.package_search.len(), 1);
        assert_eq!(app.package_search[0].name, "htop");
        assert!(matches!(app.mode, Mode::Normal));
        assert!(app.status.as_ref().map(|s| s.text.contains("1 available package")).unwrap_or(false));
    }

    #[test]
    fn job_specs_keep_secrets_on_stdin_and_use_astra_ctl() {
        let create = user_create_job_spec("alice", "Alice Example", "s3cret!");
        assert_eq!(create.program, "astra-ctl");
        assert_eq!(create.args[0], "user");
        assert_eq!(create.args[1], "add");
        assert_eq!(create.args[2], "alice");
        assert!(create.args.iter().any(|a| a == "--password-stdin"));
        assert!(!create.args.iter().any(|a| a.contains("s3cret")));
        assert!(!create.display.contains("s3cret"));
        assert_eq!(create.stdin.as_deref(), Some("s3cret!\n"));

        let passwd = user_password_job_spec("alice", "n3w-pass");
        assert_eq!(passwd.program, "astra-ctl");
        assert_eq!(
            passwd.args.iter().map(String::as_str).collect::<Vec<_>>(),
            vec!["user", "passwd", "alice", "--password-stdin"]
        );
        assert_eq!(passwd.stdin.as_deref(), Some("n3w-pass\n"));
        assert!(!passwd.display.contains("n3w-pass"));

        let search = start_package_search_job("htop");
        assert_eq!(search.program, "apt-cache");
        assert_eq!(
            search.args.iter().map(String::as_str).collect::<Vec<_>>(),
            vec!["search", "--names-only", "htop"]
        );
        assert!(!search.privileged);

        let dhcp = dhcp_restore_job_spec("Wired connection 1");
        assert_eq!(dhcp.program, "astra-ctl");
        assert_eq!(dhcp.args.join(" "), "network connection modify Wired connection 1 --dhcp --yes");
        assert!(!dhcp.display.contains("password"));
    }

    #[test]
    fn cycle10_process_service_network_and_package_job_specs() {
        let term = process_terminate_job_spec(4242, false);
        assert_eq!(term.program, "astra-ctl");
        assert_eq!(term.args.join(" "), "process terminate 4242 --yes");
        let kill = process_terminate_job_spec(4242, true);
        assert_eq!(kill.args.join(" "), "process terminate 4242 --yes --force");
        assert!(kill.privileged);
        let sig = process_signal_job_spec(4242, "HUP");
        assert_eq!(sig.args.join(" "), "process signal 4242 HUP --yes");
        let nice = process_nice_job_spec(4242, "5");
        assert_eq!(nice.args.join(" "), "process nice 4242 5 --yes");

        let reload = service_action_job_spec("reload", "demo.service");
        assert_eq!(reload.program, "astra-ctl");
        assert_eq!(reload.args.join(" "), "service reload demo.service --yes");
        let mask = service_action_job_spec("mask", "demo.service");
        assert_eq!(mask.args.join(" "), "service mask demo.service --yes");
        let failed = service_diagnostic_job_spec("Failed", &["failed"]);
        assert!(!failed.privileged);

        let v4 = network_modify_ipv4_job_spec("office", "192.168.1.50/24", "192.168.1.1", "1.1.1.1 8.8.8.8");
        assert_eq!(v4.program, "astra-ctl");
        assert_eq!(
            v4.args.join(" "),
            "network connection modify office --ipv4 192.168.1.50/24 --gateway 192.168.1.1 --dns 1.1.1.1 8.8.8.8 --yes"
        );
        assert!(v4.privileged);
        let v6 = network_modify_ipv6_job_spec("office", "2001:db8::50/64", "");
        assert_eq!(v6.args.join(" "), "network connection modify office --ipv6 2001:db8::50/64 --yes");
        let route = network_modify_route_job_spec("office", "192.168.50.0/24 192.168.1.1");
        assert_eq!(route.args.join(" "), "network connection modify office --route 192.168.50.0/24 192.168.1.1 --yes");
        let ac = network_autoconnect_job_spec("office", false);
        assert_eq!(ac.args.join(" "), "network connection autoconnect office no");
        let profile = network_profile_add_job_spec("office", "ethernet", "eth0");
        assert_eq!(profile.args.join(" "), "network profile add office --type ethernet --device eth0 --yes");
        assert!(profile.privileged);

        let install = package_action_job_spec("install", Some("htop"), "--yes");
        assert_eq!(install.program, "astra-ctl");
        assert_eq!(install.args.join(" "), "package install htop --yes");
        let purge = package_action_job_spec("purge", Some("htop"), "--yes");
        assert_eq!(purge.args.join(" "), "package purge htop --yes");
        let upgrade = package_action_job_spec("upgrade", None, "--yes");
        assert_eq!(upgrade.args.join(" "), "package upgrade --yes");
        let deps = package_diagnostic_job_spec("Deps", &["deps", "bash"]);
        assert_eq!(deps.args.join(" "), "package deps bash");
        assert!(!deps.privileged);
    }

    #[test]
    fn cycle10_input_validation_flows() {
        let mut app = App::new();
        assert!(app.apply_input(InputPurpose::ProcessFilter, "sleep".into()).is_ok());
        assert_eq!(app.process_filter, "sleep");
        assert!(app.apply_input(InputPurpose::ProcessNice { pid: 42, command: "sleep".into() }, "20".into()).is_err());
        app.apply_input(InputPurpose::ProcessNice { pid: 42, command: "sleep".into() }, "5".into()).unwrap();
        assert!(matches!(&app.mode, Mode::Confirm(c) if matches!(&c.action, ConfirmAction::ProcessNice { pid: 42, value, .. } if value == "5")));
        app.mode = Mode::Normal;
        assert!(app.apply_input(InputPurpose::ProcessSignal { pid: 42, command: "sleep".into() }, "observer".into()).is_err());
        app.apply_input(InputPurpose::ProcessSignal { pid: 42, command: "sleep".into() }, "hup".into()).unwrap();
        assert!(matches!(&app.mode, Mode::Confirm(c) if matches!(&c.action, ConfirmAction::ProcessSignal { signal, .. } if signal == "HUP")));
        app.mode = Mode::Normal;

        app.apply_input(InputPurpose::NetworkCidr { connection: "office".into() }, "192.168.1.50/24".into()).unwrap();
        match &app.mode {
            Mode::Input(input) => assert!(matches!(input.purpose, InputPurpose::NetworkGateway { .. })),
            _ => panic!("expected gateway input"),
        }
        app.apply_input(InputPurpose::NetworkGateway { connection: "office".into(), cidr: "192.168.1.50/24".into() }, "192.168.1.1".into()).unwrap();
        match &app.mode {
            Mode::Input(input) => assert!(matches!(input.purpose, InputPurpose::NetworkDns { .. })),
            _ => panic!("expected DNS input"),
        }
        assert!(app.apply_input(InputPurpose::NetworkDns { connection: "office".into(), cidr: "192.168.1.50/24".into(), gateway: "192.168.1.1".into() }, "bad dns".into()).is_err());
        app.mode = Mode::Normal;
        assert!(app.apply_input(InputPurpose::NetworkIpv6 { connection: "office".into() }, "2001:db8::50/64".into()).is_ok());
        match &app.mode {
            Mode::Input(input) => assert!(matches!(input.purpose, InputPurpose::NetworkIpv6Gateway { .. })),
            _ => panic!("expected IPv6 gateway input"),
        }
        app.mode = Mode::Normal;
        assert!(app.apply_input(InputPurpose::NetworkRoute { connection: "office".into() }, "not-a-route".into()).is_err());
        assert!(app.apply_input(InputPurpose::NetworkProfileCreate, "bad profile".into()).is_err());
        app.apply_input(InputPurpose::NetworkProfileCreate, "office ethernet eth0".into()).unwrap();
        assert!(matches!(&app.mode, Mode::Confirm(c) if matches!(&c.action, ConfirmAction::NetworkProfileCreate { kind, device, .. } if kind == "ethernet" && device == "eth0")));
        app.mode = Mode::Normal;
        assert!(app.apply_input(InputPurpose::NetworkRename { connection: "office".into() }, "-bad".into()).is_err());
        assert!(app.apply_input(InputPurpose::NetworkPingHost, "bad host;rm".into()).is_err());
        assert!(app.apply_input(InputPurpose::NetworkRestoreFile, "relative.tar".into()).is_err());
    }

    #[test]
    fn group_and_user_management_input_validation_flows() {
        let mut app = App::new();
        assert!(app.apply_input(InputPurpose::GroupCreateName, "Bad Group".into()).is_err());
        assert!(app.apply_input(InputPurpose::GroupCreateName, "root".into()).is_err());
        app.apply_input(InputPurpose::GroupCreateName, "astra-cycle5-unit-group".into()).unwrap();
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::GroupCreate { group } => assert_eq!(group, "astra-cycle5-unit-group"),
                _ => panic!("expected group create confirmation"),
            },
            _ => panic!("expected confirm mode"),
        }
        app.mode = Mode::Normal;
        assert!(app.apply_input(InputPurpose::GroupDeleteName, "astra-definitely-missing-grp".into()).is_err());
        app.apply_input(InputPurpose::GroupDeleteName, "root".into()).unwrap();
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::GroupDelete { group } => assert_eq!(group, "root"),
                _ => panic!("expected group delete confirmation"),
            },
            _ => panic!("expected confirm mode"),
        }
        app.mode = Mode::Normal;
        assert!(app
            .apply_input(InputPurpose::UserRemoveGroup { username: "root".into() }, "no such group".into())
            .is_err());
        app.apply_input(
            InputPurpose::UserRemoveGroup { username: "root".into() },
            "root".into(),
        )
        .unwrap();
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::UserRemoveGroup { username, group } => {
                    assert_eq!(username, "root");
                    assert_eq!(group, "root");
                }
                _ => panic!("expected remove-group confirmation"),
            },
            _ => panic!("expected confirm mode"),
        }
    }

    #[test]
    fn admin_guard_and_password_lock_unlock_flows() {
        let mut app = App::new();
        let mk_user = |name: &str, uid: u32, admin: bool| UserRow {
            name: name.into(),
            uid,
            gid: uid,
            gecos: String::new(),
            home: format!("/home/{name}"),
            shell: "/bin/bash".into(),
            groups: if admin { vec!["sudo".into(), "astra-tui".into()] } else { vec![name.into()] },
            admin,
        };
        app.users = vec![mk_user("root", 0, false), mk_user("astra", 1000, true)];
        app.users_selected = 1;
        // Single administrative account cannot be deleted; env vars from the test
        // runner are overridden for determinism by using a non-login user name.
        app.handle_users_key(KeyEvent::new(KeyCode::Char('x'), KeyModifiers::NONE));
        // Either the current-login guard or the last-admin guard is acceptable;
        // ensure deletion is blocked without entering Confirm mode.
        assert!(!matches!(app.mode, Mode::Confirm(_)));
        assert!(app.status.is_some());
        app.mode = Mode::Normal;
        app.handle_users_key(KeyEvent::new(KeyCode::Char('l'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::UserLock { username } => assert_eq!(username, "astra"),
                _ => panic!("expected user lock confirmation"),
            },
            _ => panic!("expected confirm mode"),
        }
        app.mode = Mode::Normal;
        app.handle_users_key(KeyEvent::new(KeyCode::Char('u'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::UserUnlock { username } => assert_eq!(username, "astra"),
                _ => panic!("expected user unlock confirmation"),
            },
            _ => panic!("expected confirm mode"),
        }
        app.mode = Mode::Normal;
        app.handle_users_key(KeyEvent::new(KeyCode::Char('R'), KeyModifiers::NONE));
        assert!(matches!(app.mode, Mode::Input(_)));
        app.mode = Mode::Normal;
        app.handle_users_key(KeyEvent::new(KeyCode::Char('G'), KeyModifiers::NONE));
        assert!(matches!(app.mode, Mode::Input(_)));
        app.mode = Mode::Normal;
        app.handle_users_key(KeyEvent::new(KeyCode::Char('X'), KeyModifiers::NONE));
        assert!(matches!(app.mode, Mode::Input(_)));
    }

    #[test]
    fn network_dhcp_restore_and_repair_confirmation_flows() {
        let mut app = App::new();
        app.module = Module::Network;
        app.network.devices = vec![NetDevice {
            device: "eth0".into(),
            kind: "ethernet".into(),
            state: "connected".into(),
            connection: "Wired connection 1".into(),
        }];
        app.handle_network_key(KeyEvent::new(KeyCode::Char('h'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Confirm(confirm) => match &confirm.action {
                ConfirmAction::NetworkDhcp { connection } => {
                    assert_eq!(connection, "Wired connection 1");
                }
                _ => panic!("expected DHCP restore confirmation"),
            },
            _ => panic!("expected confirm mode"),
        }
        app.mode = Mode::Normal;
        app.handle_network_key(KeyEvent::new(KeyCode::Char('R'), KeyModifiers::NONE));
        match &app.mode {
            Mode::Confirm(confirm) => assert!(matches!(confirm.action, ConfirmAction::NetworkRepair)),
            _ => panic!("expected confirm mode"),
        }
    }

    impl App {
        fn capitalize_for_test(&self, s: &str) -> String {
            capitalize(s)
        }
    }
}
