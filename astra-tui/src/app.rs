//! Application state, key handling and action dispatch for the Astra Control
//! Center. Every action maps to a real system command.

use crate::jobs::{spawn_job, JobEvent, JobSpec};
use crate::model::*;
use crate::system::*;
use crate::views;
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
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
            Module::Services => "systemd service management",
            Module::Storage => "Block devices and filesystems",
            Module::Settings => "Hostname, time and console settings",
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

#[derive(Clone, Debug)]
pub struct StatusMessage {
    pub text: String,
    pub kind: StatusKind,
    pub at: Instant,
}

#[derive(Clone, Debug)]
pub enum InputPurpose {
    PkgFilter,
    ServiceFilter,
    PkgInstall,
    Hostname,
    Timezone,
    Keyboard,
    WifiPassword { ssid: String },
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
    pub network: NetworkData,
    pub network_selected: usize,
    pub services: Vec<ServiceRow>,
    pub service_error: Option<String>,
    pub service_filter: String,
    pub service_selected: usize,
    pub storage: StorageData,
    pub storage_selected: usize,
    pub hardware_scroll: usize,
    pub settings: SettingsData,
    pub settings_selected: usize,
    pub maintenance_selected: usize,
    pub job: Option<JobState>,
    pub frames: u64,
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
            network: NetworkData::default(),
            network_selected: 0,
            services: Vec::new(),
            service_error: None,
            service_filter: String::new(),
            service_selected: 0,
            storage: StorageData::default(),
            storage_selected: 0,
            hardware_scroll: 0,
            settings: SettingsData::default(),
            settings_selected: 0,
            maintenance_selected: 0,
            job: None,
            frames: 0,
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
            self.package_selected = 0;
            self.service_selected = 0;
            self.network_selected = 0;
            self.storage_selected = 0;
            self.hardware_scroll = 0;
            self.settings_selected = 0;
            self.maintenance_selected = 0;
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
            Module::Services => self.reload_services(),
            Module::Storage => {
                self.storage = StorageData::collect();
                let len = self.storage.rows.len();
                self.storage_selected = self.storage_selected.min(len.saturating_sub(1));
            }
            Module::Settings => {
                self.settings = SettingsData::collect();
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

    pub fn selected_wifi(&self) -> Option<WifiNetwork> {
        self.network.wifi.get(self.network_selected).cloned()
    }

    pub fn selected_service(&self) -> Option<ServiceRow> {
        self.filtered_services().get(self.service_selected).map(|s| (*s).clone())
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
        let mut args: Vec<String> = vec![
            "-w".into(),
            "30".into(),
            "device".into(),
            "wifi".into(),
            "connect".into(),
            ssid.to_string(),
        ];
        let display = if password.is_some() {
            args.push("password".into());
            args.push(password.unwrap_or("").to_string());
            format!("sudo nmcli -w 30 device wifi connect \"{ssid}\" password ••••••")
        } else {
            format!("sudo nmcli -w 30 device wifi connect \"{ssid}\"")
        };
        let display = if euid() == 0 { display.replacen("sudo ", "", 1) } else { display };
        self.start_job(JobSpec {
            title: format!("Connect to Wi-Fi “{ssid}”"),
            display,
            program: "nmcli".to_string(),
            args,
            privileged: true,
        });
    }

    fn start_service_job(&mut self, verb: &str, unit: &str) {
        let title = format!("{} {}", capitalize(verb), unit);
        self.run_job(&title, "systemctl", &[verb, unit], true);
    }

    fn start_apt_job(&mut self, title: &str, args: &[&str]) {
        self.run_job(title, "apt-get", args, true);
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
                "Enter the password for Wi-Fi network “{}” ({}).\nThe password is passed to NetworkManager and is not logged.",
                wifi.ssid, wifi.security
            );
            self.open_input("Connect to Wi-Fi", &prompt, "", true, InputPurpose::WifiPassword { ssid: wifi.ssid.clone() });
        }
    }

    // --------------------------------------------------------------- keys

    pub fn handle_key(&mut self, key: KeyEvent) {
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
                if matches!(key.code, KeyCode::Esc | KeyCode::F(1) | KeyCode::Enter | KeyCode::Char('q') | KeyCode::Char('?')) {
                    self.mode = Mode::Normal;
                } else {
                    self.mode = Mode::Help;
                }
            }
            Mode::Job => {
                self.mode = Mode::Job;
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
                self.mode = Mode::Help;
                return;
            }
            KeyCode::Char('?') => {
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
                if self.module == Module::Packages && !self.package_filter.is_empty() {
                    self.package_filter.clear();
                    self.package_selected = 0;
                    self.set_status("Filter cleared.", StatusKind::Info);
                } else if self.module == Module::Services && !self.service_filter.is_empty() {
                    self.service_filter.clear();
                    self.service_selected = 0;
                    self.set_status("Filter cleared.", StatusKind::Info);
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
            Module::Storage => {
                let len = self.storage.rows.len();
                self.handle_scroll_key(key, len, false);
            }
            Module::Packages => self.handle_packages_key(key),
            Module::Network => self.handle_network_key(key),
            Module::Services => self.handle_services_key(key),
            Module::Settings => self.handle_settings_key(key),
            Module::Maintenance => self.handle_maintenance_key(key),
            Module::Shell => {
                if matches!(key.code, KeyCode::Enter) {
                    self.needs_shell = true;
                }
            }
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

    fn handle_packages_key(&mut self, key: KeyEvent) {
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
            KeyCode::Char('i') => self.open_input(
                "Install package",
                "Package name to install from the configured Debian repositories:",
                "",
                false,
                InputPurpose::PkgInstall,
            ),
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
            KeyCode::Char('d') => match self.network.active_wifi_device() {
                Some(dev) => self.run_job("Disconnect Wi-Fi", "nmcli", &["device", "disconnect", &dev], true),
                None => self.set_status("No active Wi-Fi connection to disconnect.", StatusKind::Info),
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
            _ => {}
        }
    }

    fn handle_services_key(&mut self, key: KeyEvent) {
        let len = self.filtered_services().len();
        match key.code {
            KeyCode::Up => self.service_selected = move_index(self.service_selected, -1, len),
            KeyCode::Down => self.service_selected = move_index(self.service_selected, 1, len),
            KeyCode::PageUp => self.service_selected = move_index(self.service_selected, -15, len),
            KeyCode::PageDown => self.service_selected = move_index(self.service_selected, 15, len),
            KeyCode::Home => self.service_selected = 0,
            KeyCode::End => self.service_selected = len.saturating_sub(1),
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

    fn handle_settings_key(&mut self, key: KeyEvent) {
        let len = views::SETTINGS_ROWS.len();
        match key.code {
            KeyCode::Up => self.settings_selected = move_index(self.settings_selected, -1, len),
            KeyCode::Down => self.settings_selected = move_index(self.settings_selected, 1, len),
            KeyCode::Char('h') => self.settings_selected = 0,
            KeyCode::Char('t') => self.settings_selected = 1,
            KeyCode::Char('n') => self.settings_selected = 2,
            KeyCode::Char('k') => self.settings_selected = 3,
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
                if lines.len() > 200 {
                    let omitted = lines.len() - 200;
                    let mut tail: Vec<String> = vec![format!("… {omitted} earlier line(s) omitted; showing the last 200 lines …")];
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

    impl App {
        fn capitalize_for_test(&self, s: &str) -> String {
            capitalize(s)
        }
    }
}
