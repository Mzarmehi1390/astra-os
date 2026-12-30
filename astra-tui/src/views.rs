//! Plain-text content builders shared by the application (for scroll bounds)
//! and the renderer.

use crate::model::{format_bytes, format_duration};
use crate::system::SystemInfo;

pub fn hardware_lines(info: &SystemInfo) -> Vec<String> {
    let mut lines = Vec::new();
    lines.push(format!("Operating system : {}", info.os_pretty));
    lines.push(format!("Kernel           : {}", info.kernel));
    lines.push(format!("Architecture     : {}", info.arch));
    lines.push(format!("Hostname         : {}", info.hostname));
    lines.push(format!("Mode             : {}", info.mode));
    lines.push(format!("Uptime           : {}", format_duration(info.uptime_secs)));
    lines.push(String::new());
    lines.push("Processor".to_string());
    lines.push(format!("  Model          : {}", info.cpu_model));
    lines.push(format!("  Logical CPUs   : {}", info.cpu_cores));
    match info.cpu_usage {
        Some(p) => lines.push(format!("  Usage          : {:.0}%", p)),
        None => lines.push("  Usage          : sampling…".to_string()),
    }
    lines.push(String::new());
    lines.push("Memory".to_string());
    lines.push(format!("  Installed      : {}", format_bytes(info.mem_total_kb * 1024)));
    lines.push(format!("  Available      : {}", format_bytes(info.mem_avail_kb * 1024)));
    lines.push(format!("  In use         : {}", format_bytes(info.mem_used_kb() * 1024)));
    lines.push(String::new());
    lines.push("Firmware / board".to_string());
    lines.push(format!("  Vendor         : {}", if info.dmi_vendor.is_empty() { "not exposed by firmware" } else { &info.dmi_vendor }));
    lines.push(format!("  Product        : {}", if info.dmi_product.is_empty() { "not exposed by firmware" } else { &info.dmi_product }));
    lines.push(format!("  BIOS           : {}", if info.dmi_bios.is_empty() { "not exposed by firmware" } else { &info.dmi_bios }));
    lines.push(String::new());
    lines.push("Kernel command line".to_string());
    if info.cmdline.is_empty() {
        lines.push("  (unavailable)".to_string());
    } else {
        for chunk in info.cmdline.split_whitespace().collect::<Vec<_>>().chunks(8) {
            lines.push(format!("  {}", chunk.join(" ")));
        }
    }
    lines.push(String::new());
    lines.push("Root filesystem".to_string());
    match &info.root {
        Some(root) => {
            lines.push(format!("  Device         : {}", root.filesystem));
            lines.push(format!("  Size / used    : {} / {} ({} used)", format_bytes(root.total_kb * 1024), format_bytes(root.used_kb * 1024), root.percent));
            lines.push(format!("  Available      : {}", format_bytes(root.avail_kb * 1024)));
        }
        None => lines.push("  (unavailable)".to_string()),
    }
    lines.push(String::new());
    lines.push("Network addresses".to_string());
    if info.addresses.is_empty() {
        lines.push("  (no global addresses configured)".to_string());
    } else {
        for addr in &info.addresses {
            lines.push(format!("  {addr}"));
        }
    }
    lines.push(String::new());
    lines.push("PCI devices".to_string());
    if info.pci_devices.is_empty() {
        lines.push("  (lspci unavailable or no PCI bus)".to_string());
    } else {
        for dev in &info.pci_devices {
            lines.push(format!("  {dev}"));
        }
    }
    lines.push(String::new());
    lines.push("USB devices".to_string());
    if info.usb_devices.is_empty() {
        lines.push("  (lsusb unavailable or no USB bus)".to_string());
    } else {
        for dev in &info.usb_devices {
            lines.push(format!("  {dev}"));
        }
    }
    lines
}

pub const MAINTENANCE_ACTIONS: [(&str, &str); 18] = [
    ("update", "Update package lists"),
    ("upgrade", "Upgrade installed packages"),
    ("clean", "Clean APT package cache"),
    ("autoremove", "Remove unused automatically installed packages"),
    ("repair", "Repair package state (dpkg configure / apt fix)"),
    ("config-backup", "Back up critical system configuration (mode 0600 archive)"),
    ("config-verify", "Check configuration completeness (boot, fstab, packages, first-boot)"),
    ("network-backup", "Back up NetworkManager profiles (contains credentials; mode 0600)"),
    ("boot", "Boot and failure diagnostics (failed units, boot files, journal)"),
    ("storage", "Storage and filesystem check (fstab and mounts)"),
    ("logs", "View recent system errors (journal)"),
    ("health", "Run system health check"),
    ("report", "Generate diagnostic report"),
    ("account-backup", "Back up account database (passwd/group/shadow)"),
    ("journal", "Vacuum journal logs to 32 MiB"),
    ("trim", "Trim mounted SSD/VM filesystems"),
    ("reboot", "Reboot the system"),
    ("poweroff", "Power off the system"),
];

pub const SETTINGS_ROWS: [&str; 6] = [
    "Hostname",
    "Timezone",
    "Network time (NTP)",
    "Console keyboard layout",
    "System locale",
    "Users and permissions",
];
