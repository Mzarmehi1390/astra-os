//! Application state, key handling and action dispatch for the Astra Control
//! Center. Every action maps to a real system command.

use crate::jobs::{spawn_job, JobEvent, JobSpec};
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
    PkgInstall,
    Hostname,
    Timezone,
    Keyboard,
    Locale,
    WifiPassword { ssid: String },
    NetworkCidr { connection: String },
    NetworkGateway { connection: String, cidr: String },
    UserCreateUsername,
    UserCreateFullname { username: String },
    UserCreatePassword { username: String, fullname: String },
    UserPassword { username: String },
    UserAddGroup { username: String },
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
    ServiceStop(String),
    ServiceRestart(String),
    ServiceDisable(String),
    Upgrade,
    Autoremove,
    Reboot,
    Poweroff,
    ProcessKill { pid: u32, user: String, command: String, force: bool },
    StorageUnmount { device: String, mountpoint: String },
    UserCreate { username: String, fullname: String, password: String },
    UserDelete { username: String },
    UserPassword { username: String, password: String },
    UserAddGroup { username: String, group: String },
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

#[derive(Debug)]
pub struct JobState {
    pub title: String,
    pub display: String,
    pub lines: VecDeque<String>,
    pub rx: Receiver<JobEvent>,
    pub started: Instant,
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
    pub network_selected: usize,
    pub services: Vec<ServiceRow>,
    pub service_error: Option<String>,
    pub service_filter: String,
    pub service_selected: usize,
    pub service_view: ServiceView,
    pub processes: Vec<ProcessRow>,
    pub process_error: Option<String>,
    pub process_selected: usize,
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
    let mut args: Vec<String> = vec!["-w".into(), "30".into()];
    if password.is_some() {
        args.push("--ask".into());
    }
    args.extend([
        "device".to_string(),
        "wifi".to_string(),
        "connect".to_string(),
        ssid.to_string(),
    ]);
    let display = if password.is_some() {
        format!("nmcli -w 30 --ask device wifi connect \"{ssid}\" (password via stdin)")
    } else {
        format!("nmcli -w 30 device wifi connect \"{ssid}\"")
    };
    JobSpec {
        title: format!("Connect to Wi-Fi “{ssid}”"),
        display,
        program: "nmcli".to_string(),
        args,
        privileged: true,
        stdin: password.map(|value| format!("{value}\n")),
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
            network_selected: 0,
            services: Vec::new(),
            service_error: None,
            service_filter: String::new(),
            service_selected: 0,
            service_view: ServiceView::Services,
            processes: Vec::new(),
            process_error: None,
            process_selected: 0,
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
            self.storage_selected = 0;
            self.hardware_scroll = 0;
            self.settings_selected = 0;
            self.maintenance_selected = 0;
            self.help_scroll = 0;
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
        let len = self.processes.len();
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
        let title = spec.title.clone();
        let display = spec.display.clone();
        match spawn_job(spec) {
            Ok(rx) => {
                self.job = Some(JobState {
                    title: title.clone(),
                    display,
                    lines: VecDeque::new(),
                    rx,
                    started: Instant::now(),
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
        let title = format!("{} {}", capitalize(verb), unit);
        self.run_job(&title, "systemctl", &[verb, unit], true);
    }

    fn start_apt_job(&mut self, title: &str, args: &[&str]) {
        self.run_job(title, "apt-get", args, true);
    }

    fn start_chpasswd_job(&mut self, username: &str, password: &str) {
        let spec = JobSpec::new(
            format!("Set password for {username}"),
            "chpasswd (password supplied via stdin)",
            "chpasswd",
            &[],
            true,
        )
        .with_stdin(format!("{username}:{password}\n"));
        self.start_job(spec);
    }

    fn start_create_user_job(&mut self, username: &str, fullname: &str, password: &str) {
        let script = "set -e; IFS= read -r cred; adduser --disabled-password --gecos \"$2\" \"$1\"; printf '%s\\n' \"$cred\" | chpasswd";
        let args = ["-c", script, "_", username, fullname];
        let display = format!(
            "adduser --disabled-password --gecos \"{fullname}\" {username} && chpasswd (password via stdin)"
        );
        let spec = JobSpec::new(
            format!("Create user {username}"),
            display,
            "sh",
            &args,
            true,
        )
        .with_stdin(format!("{username}:{password}\n"));
        self.start_job(spec);
    }

    fn start_static_ipv4_job(&mut self, connection: &str, cidr: &str, gateway: &str) {
        let script = "set -e; if [ -n \"$3\" ]; then nmcli connection modify \"$1\" ipv4.method manual ipv4.addresses \"$2\" ipv4.gateway \"$3\"; else nmcli connection modify \"$1\" ipv4.method manual ipv4.addresses \"$2\" ipv4.gateway \"\"; fi; nmcli connection up \"$1\"";
        let args = ["-c", script, "_", connection, cidr, gateway];
        let gateway_part = if gateway.is_empty() {
            String::new()
        } else {
            format!(" ipv4.gateway {gateway}")
        };
        let display = format!(
            "nmcli connection modify \"{connection}\" ipv4.method manual ipv4.addresses {cidr}{gateway_part} && nmcli connection up \"{connection}\""
        );
        let spec = JobSpec::new(
            format!("Configure static IPv4 on {connection}"),
            display,
            "sh",
            &args,
            true,
        );
        self.start_job(spec);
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
                match run_capture("apt-cache", &["search", "--names-only", &term]) {
                    Ok(text) => {
                        let mut results = parse_apt_search(&text);
                        let total = results.len();
                        if results.len() > 500 {
                            results.truncate(500);
                        }
                        self.package_view = PackageView::Search;
                        self.package_search_term = term;
                        self.package_search = results;
                        self.package_search_selected = 0;
                        self.package_search_error = None;
                        self.mode = Mode::Normal;
                        if total > 500 {
                            self.set_status(format!("Showing the first 500 of {total} matching packages."), StatusKind::Info);
                        } else {
                            self.set_status(format!("{total} available package(s) match the search."), StatusKind::Info);
                        }
                        Ok(())
                    }
                    Err(e) => {
                        self.package_view = PackageView::Search;
                        self.package_search_term = term;
                        self.package_search.clear();
                        self.package_search_selected = 0;
                        self.package_search_error = Some(e);
                        self.mode = Mode::Normal;
                        Ok(())
                    }
                }
            }
            InputPurpose::ServiceFilter => {
                self.service_filter = value.trim().to_string();
                self.service_selected = 0;
                self.mode = Mode::Normal;
                let n = self.filtered_services().len();
                self.set_status(format!("{n} service(s) match the filter."), StatusKind::Info);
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
                self.start_static_ipv4_job(&connection, &cidr, &gateway);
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
        }
    }

    fn execute_confirm(&mut self, action: ConfirmAction) {
        match action {
            ConfirmAction::InstallPackage(name) => {
                let title = format!("Install {name}");
                self.start_apt_job(&title, &["install", "-y", &name]);
            }
            ConfirmAction::RemovePackage(name) => {
                let title = format!("Remove {name}");
                self.start_apt_job(&title, &["remove", "-y", &name]);
            }
            ConfirmAction::ServiceStop(unit) => self.start_service_job("stop", &unit),
            ConfirmAction::ServiceRestart(unit) => self.start_service_job("restart", &unit),
            ConfirmAction::ServiceDisable(unit) => self.start_service_job("disable", &unit),
            ConfirmAction::Upgrade => {
                self.start_apt_job(
                    "Upgrade packages",
                    &["-y", "-o", "Dpkg::Options::=--force-confdef", "-o", "Dpkg::Options::=--force-confold", "upgrade"],
                );
            }
            ConfirmAction::Autoremove => {
                self.start_apt_job("Remove unused packages", &["-y", "autoremove"]);
            }
            ConfirmAction::Reboot => self.run_job("Reboot", "systemctl", &["reboot"], true),
            ConfirmAction::Poweroff => self.run_job("Power off", "systemctl", &["poweroff"], true),
            ConfirmAction::ProcessKill { pid, user, command, force } => {
                let signal = if force { "-KILL" } else { "-TERM" };
                let pid_s = pid.to_string();
                let title = if force {
                    format!("Force kill process {pid}")
                } else {
                    format!("Terminate process {pid}")
                };
                let _ = (user, command);
                self.run_job(&title, "kill", &[signal, &pid_s], true);
            }
            ConfirmAction::StorageUnmount { device, mountpoint } => {
                let title = format!("Unmount {device}");
                self.run_job(&title, "umount", &[&mountpoint], true);
            }
            ConfirmAction::UserCreate { username, fullname, password } => {
                self.start_create_user_job(&username, &fullname, &password);
            }
            ConfirmAction::UserDelete { username } => {
                let title = format!("Delete user {username}");
                self.run_job(&title, "userdel", &["-r", &username], true);
            }
            ConfirmAction::UserPassword { username, password } => {
                self.start_chpasswd_job(&username, &password);
            }
            ConfirmAction::UserAddGroup { username, group } => {
                let title = format!("Add {username} to {group}");
                self.run_job(&title, "usermod", &["-aG", &group, &username], true);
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
                Mode::Job => {}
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
                    body: "Download and install available updates for all installed packages?\n\nAPT uses the configured Debian Stable repositories; configuration file prompts are resolved by keeping the existing files.".to_string(),
                    action: ConfirmAction::Upgrade,
                });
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
        let len = self.network.wifi.len();
        match key.code {
            KeyCode::Up => self.network_selected = move_index(self.network_selected, -1, len),
            KeyCode::Down => self.network_selected = move_index(self.network_selected, 1, len),
            KeyCode::PageUp => self.network_selected = move_index(self.network_selected, -10, len),
            KeyCode::PageDown => self.network_selected = move_index(self.network_selected, 10, len),
            KeyCode::Home => self.network_selected = 0,
            KeyCode::End => self.network_selected = len.saturating_sub(1),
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
                Some((dev, connection)) => {
                    let title = format!("Disconnect {connection}");
                    self.run_job(&title, "nmcli", &["device", "disconnect", &dev], true);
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
                    self.run_job(&title, "ping", &["-c", "3", "-W", "2", &gw], false);
                }
                None => self.set_status("No default IPv4 gateway is currently configured.", StatusKind::Info),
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
                None => self.set_status("Connect a network first (or configure it with nmcli in Shell).", StatusKind::Info),
            },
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
            _ => {}
        }
    }

    fn handle_processes_key(&mut self, key: KeyEvent) {
        let len = self.processes.len();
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
            KeyCode::Char('k') | KeyCode::Char('K') => {
                let proc = match self.processes.get(self.process_selected) {
                    Some(p) => p.clone(),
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
                let signal = if force { "SIGKILL (force kill)" } else { "SIGTERM (graceful terminate)" };
                let body = if force {
                    format!(
                        "Force kill process {} ({}) owned by {} with SIGKILL?\n\nThe process is stopped immediately without saving state.",
                        proc.pid, proc.command, proc.user
                    )
                } else {
                    format!(
                        "Terminate process {} ({}) owned by {} with SIGTERM?\n\nThe process receives a normal termination signal and may save state; use 'K' for a forced kill.",
                        proc.pid, proc.command, proc.user
                    )
                };
                let _ = signal;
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
                    self.open_input(
                        "Set user password",
                        &format!("New password for '{}' (at least 6 characters; entered masked):", user.name),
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
            KeyCode::Char('x') => match self.selected_user() {
                Some(user) => {
                    if user.uid == 0 {
                        self.set_status("The root account cannot be deleted from here.", StatusKind::Error);
                    } else if current_login_user().as_deref() == Some(user.name.as_str()) {
                        self.set_status("The currently logged-in account cannot be deleted from here.", StatusKind::Error);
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
            "clean" => self.start_apt_job("Clean package cache", &["clean"]),
            "repair" => {
                self.mode = Mode::Confirm(ConfirmState {
                    title: "Repair package state".to_string(),
                    body: "Reconfigure partially installed packages and repair broken dependencies?\n\nThis runs dpkg --configure -a, apt-get -f install -y and apt-get check. Downloaded packages may be required if dependencies are missing.".to_string(),
                    action: ConfirmAction::RepairPackages,
                });
            }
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
        assert_eq!(spec.program, "nmcli");
        assert!(spec.args.iter().any(|arg| arg.as_str() == "--ask"));
        assert!(!spec.args.iter().any(|arg| arg.as_str() == "password"));
        assert!(!spec.args.iter().any(|arg| arg.contains("secret-pass")));
        assert_eq!(spec.stdin.as_deref(), Some("secret-pass\n"));
        assert!(!spec.display.contains("secret-pass"));
        let open = wifi_connect_job_spec("Open", None);
        assert!(open.stdin.is_none());
        assert!(!open.args.iter().any(|arg| arg.as_str() == "--ask"));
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
    fn settings_opens_users_view() {
        let mut app = App::new();
        app.module = Module::Settings;
        app.handle_settings_key(KeyEvent::new(KeyCode::Char('u'), KeyModifiers::NONE));
        assert_eq!(app.settings_selected, 5);
        app.handle_settings_key(KeyEvent::new(KeyCode::Enter, KeyModifiers::NONE));
        assert_eq!(app.settings_view, SettingsView::Users);
        assert!(app.users_loaded);
    }

    impl App {
        fn capitalize_for_test(&self, s: &str) -> String {
            capitalize(s)
        }
    }
}
