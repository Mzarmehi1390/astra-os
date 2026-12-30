//! Rendering for the Astra Control Center. Uses only the 16 ANSI colours so
//! the interface looks right on the Linux virtual console as well as in
//! modern terminal emulators over SSH or serial.

use crate::app::*;
use crate::model::*;
use crate::views;
use ratatui::layout::{Alignment, Constraint, Direction, Layout, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{
    Block, Borders, Cell, Clear, HighlightSpacing, List, ListItem, ListState, Paragraph, Row, Table,
    TableState, Wrap,
};
use ratatui::Frame;

const MIN_WIDTH: u16 = 64;
const MIN_HEIGHT: u16 = 20;

pub fn sidebar_width(total_width: u16) -> u16 {
    if total_width >= 100 {
        24
    } else if total_width >= 80 {
        22
    } else {
        18
    }
}

/// Inner size of the main content panel for a full terminal size. Shared by
/// rendering and PTY sizing so the embedded terminal always matches its pane.
pub fn main_content_size(width: u16, height: u16) -> (u16, u16) {
    let body_height = height.saturating_sub(3);
    let main_width = width.saturating_sub(sidebar_width(width));
    (main_width.saturating_sub(2).max(1), body_height.saturating_sub(2).max(1))
}

fn title_style() -> Style {
    Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)
}
fn label_style() -> Style {
    Style::default().fg(Color::Gray)
}
fn dim_style() -> Style {
    Style::default().fg(Color::DarkGray)
}
fn value_style() -> Style {
    Style::default().fg(Color::White)
}
fn header_style() -> Style {
    Style::default().fg(Color::Black).bg(Color::Cyan).add_modifier(Modifier::BOLD)
}
fn selected_style() -> Style {
    Style::default().fg(Color::Black).bg(Color::Cyan).add_modifier(Modifier::BOLD)
}
fn ok_style() -> Style {
    Style::default().fg(Color::Green).add_modifier(Modifier::BOLD)
}
fn warn_style() -> Style {
    Style::default().fg(Color::Yellow).add_modifier(Modifier::BOLD)
}
fn err_style() -> Style {
    Style::default().fg(Color::Red).add_modifier(Modifier::BOLD)
}

fn truncate_chars(s: &str, max: usize) -> String {
    let count = s.chars().count();
    if count <= max {
        return s.to_string();
    }
    if max <= 1 {
        return "…".to_string();
    }
    let mut out: String = s.chars().take(max - 1).collect();
    out.push('…');
    out
}

fn block_with_title(title: impl Into<String>, border: Color) -> Block<'static> {
    Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(border))
        .title(Span::styled(title.into(), title_style()))
}

fn popup_rect(area: Rect, desired_width: u16, desired_height: u16) -> Rect {
    let width = desired_width.min(area.width.saturating_sub(2)).max(1);
    let height = desired_height.min(area.height.saturating_sub(2)).max(1);
    Rect {
        x: area.x + (area.width.saturating_sub(width)) / 2,
        y: area.y + (area.height.saturating_sub(height)) / 2,
        width,
        height,
    }
}

pub fn render(frame: &mut Frame, app: &mut App) {
    let area = frame.area();
    if area.width < MIN_WIDTH || area.height < MIN_HEIGHT {
        render_too_small(frame, area);
        return;
    }
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(2), Constraint::Min(10), Constraint::Length(1)])
        .split(area);
    render_header(frame, app, chunks[0]);
    let body = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Length(sidebar_width(area.width)), Constraint::Min(40)])
        .split(chunks[1]);
    render_sidebar(frame, app, body[0]);
    render_main(frame, app, body[1]);
    render_footer(frame, app, chunks[2]);
    render_modal(frame, app, area);
}

fn render_too_small(frame: &mut Frame, area: Rect) {
    let lines = vec![
        Line::from(Span::styled("ASTRA OS", title_style())),
        Line::from(""),
        Line::from("Terminal too small"),
        Line::from(format!("Minimum size: {MIN_WIDTH} x {MIN_HEIGHT}")),
        Line::from(format!("Current size: {} x {}", area.width, area.height)),
        Line::from(""),
        Line::from("Resize the terminal or press q to quit."),
    ];
    let paragraph = Paragraph::new(lines)
        .alignment(Alignment::Center)
        .wrap(Wrap { trim: true });
    frame.render_widget(paragraph, area);
}

fn render_header(frame: &mut Frame, app: &App, area: Rect) {
    let rows = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(1), Constraint::Length(1)])
        .split(area);
    let host = truncate_chars(&app.info.hostname, 28);
    let right = format!(" {} · {} ", app.info.mode, host);
    let right_width = (right.chars().count() as u16 + 1).min(rows[0].width.saturating_sub(24));
    let cols = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Min(0), Constraint::Length(right_width)])
        .split(rows[0]);

    let left_text = format!("  ASTRA OS {}   ·   CONTROL CENTER", env!("CARGO_PKG_VERSION"));
    let left_style = Style::default().bg(Color::Cyan).fg(Color::Black).add_modifier(Modifier::BOLD);
    frame.render_widget(
        Paragraph::new(Line::from(Span::styled(left_text, left_style.clone()))).style(left_style),
        cols[0],
    );
    let badge_style = if app.info.live {
        Style::default().bg(Color::Yellow).fg(Color::Black).add_modifier(Modifier::BOLD)
    } else {
        Style::default().bg(Color::Green).fg(Color::Black).add_modifier(Modifier::BOLD)
    };
    frame.render_widget(
        Paragraph::new(Line::from(Span::styled(right, badge_style.clone())))
            .style(badge_style)
            .alignment(Alignment::Right),
        cols[1],
    );
    let sub = format!("  {}  ·  {}  ·  kernel {}", app.module.tagline(), app.info.arch, app.info.kernel);
    frame.render_widget(Paragraph::new(Span::styled(truncate_chars(&sub, rows[1].width as usize), label_style())), rows[1]);
}

fn render_sidebar(frame: &mut Frame, app: &App, area: Rect) {
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::DarkGray))
        .title(Span::styled(" Modules ", title_style()));
    let inner = block.inner(area);
    frame.render_widget(block, area);
    let current = Module::ALL.iter().position(|m| *m == app.module).unwrap_or(0);
    let items: Vec<ListItem> = Module::ALL
        .iter()
        .enumerate()
        .map(|(index, module)| {
            let active = *module == app.module;
            let num_style = if active { Style::default().fg(Color::Black) } else { dim_style() };
            let text_style = if active { Style::default().fg(Color::Black).add_modifier(Modifier::BOLD) } else { Style::default().fg(Color::Gray) };
            ListItem::new(Line::from(vec![
                Span::styled(format!(" {:>1}  ", index + 1), num_style),
                Span::styled(module.title().to_string(), text_style),
            ]))
        })
        .collect();
    let mut state = ListState::default();
    state.select(Some(current));
    let list = List::new(items)
        .highlight_style(selected_style())
        .highlight_symbol("› ");
    frame.render_stateful_widget(list, inner, &mut state);
}

fn render_main(frame: &mut Frame, app: &App, area: Rect) {
    if let Some(term) = &app.terminal {
        let title = if term.scroll_offset() > 0 {
            format!(
                " Shell — embedded Bash · scrollback +{} (Shift+PgDn to bottom) · F10 close ",
                term.scroll_offset()
            )
        } else {
            format!(" Shell — embedded Bash · {}×{} · F10 close ", term.cols(), term.rows())
        };
        let block = block_with_title(title, Color::Cyan);
        let inner = block.inner(area);
        frame.render_widget(block, area);
        frame.render_widget(Paragraph::new(term.render_lines()), inner);
        return;
    }
    let title = format!(" {} — {} ", app.module.title(), app.module.tagline());
    let block = block_with_title(title, Color::Cyan);
    let inner = block.inner(area);
    frame.render_widget(block, area);
    match app.module {
        Module::Overview => render_overview(frame, app, inner),
        Module::Hardware => render_hardware(frame, app, inner),
        Module::Packages => render_packages(frame, app, inner),
        Module::Network => render_network(frame, app, inner),
        Module::Services => render_services(frame, app, inner),
        Module::Storage => render_storage(frame, app, inner),
        Module::Settings => render_settings(frame, app, inner),
        Module::Maintenance => render_maintenance(frame, app, inner),
        Module::Shell => render_shell(frame, app, inner),
    }
}

fn usage_line(label: &str, pct: Option<f64>, detail: &str, width: usize) -> Line<'static> {
    let clamped = pct.unwrap_or(0.0).clamp(0.0, 100.0);
    let filled = ((clamped / 100.0) * width as f64).round() as usize;
    let filled = filled.min(width);
    let bar_color = if pct.is_none() {
        Color::DarkGray
    } else if clamped >= 90.0 {
        Color::Red
    } else if clamped >= 70.0 {
        Color::Yellow
    } else {
        Color::Green
    };
    Line::from(vec![
        Span::styled(format!("{label:<10}"), label_style()),
        Span::styled("█".repeat(filled), Style::default().fg(bar_color)),
        Span::styled("░".repeat(width - filled), Style::default().fg(Color::DarkGray)),
        Span::raw("  "),
        Span::styled(detail.to_string(), value_style()),
    ])
}

fn kv_line(label: &str, value: &str) -> Line<'static> {
    Line::from(vec![Span::styled(format!("{label:<10}"), label_style()), Span::styled(value.to_string(), value_style())])
}

fn section_line(title: &str) -> Line<'static> {
    Line::from(Span::styled(title.to_string(), title_style()))
}

fn render_overview(frame: &mut Frame, app: &App, area: Rect) {
    let info = &app.info;
    let mut lines: Vec<Line<'static>> = Vec::new();
    let badge_style = if info.live { warn_style() } else { ok_style() };
    lines.push(Line::from(vec![
        Span::styled(info.os_pretty.clone(), title_style()),
        Span::raw("  "),
        Span::styled(format!("[ {} ]", info.mode), badge_style),
    ]));
    lines.push(kv_line("Hostname", &info.hostname));
    lines.push(kv_line("Kernel", &format!("{}  ·  {}", info.kernel, info.arch)));
    lines.push(kv_line("Uptime", &format!("{}  ·  load {}", format_duration(info.uptime_secs), info.load)));
    lines.push(Line::from(""));
    lines.push(section_line("RESOURCES"));
    let cpu_detail = match info.cpu_usage {
        Some(p) => format!("{p:>3.0}%  ·  {} logical CPUs  ·  {}", info.cpu_cores, truncate_chars(&info.cpu_model, 26)),
        None => format!("sampling…  ·  {} logical CPUs  ·  {}", info.cpu_cores, truncate_chars(&info.cpu_model, 26)),
    };
    lines.push(usage_line("CPU", info.cpu_usage.map(|p| p as f64), &cpu_detail, 12));
    let mem_pct = info.mem_percent();
    let mem_detail = format!(
        "{:>3.0}%  ·  {} used of {}",
        mem_pct,
        format_bytes(info.mem_used_kb() * 1024),
        format_bytes(info.mem_total_kb * 1024)
    );
    lines.push(usage_line("Memory", Some(mem_pct), &mem_detail, 12));
    match &info.root {
        Some(root) => {
            let pct = root.percent.trim_end_matches('%').parse::<f64>().ok();
            let detail = format!(
                "{}  ·  {} used of {}  ·  {}",
                root.percent,
                format_bytes(root.used_kb * 1024),
                format_bytes(root.total_kb * 1024),
                truncate_chars(&root.filesystem, 12)
            );
            lines.push(usage_line("Root disk", pct, &detail, 12));
        }
        None => lines.push(Line::from(vec![
            Span::styled(format!("{:<10}", "Root disk"), label_style()),
            Span::styled("unavailable", dim_style()),
        ])),
    }
    lines.push(Line::from(""));
    lines.push(section_line("NETWORK"));
    if info.addresses.is_empty() {
        lines.push(Line::from(Span::styled("  No global IP addresses configured", dim_style())));
    } else {
        for addr in info.addresses.iter().take(3) {
            lines.push(Line::from(vec![Span::raw("  "), Span::styled(addr.clone(), value_style())]));
        }
        if info.addresses.len() > 3 {
            lines.push(Line::from(Span::styled(format!("  … and {} more interface(s)", info.addresses.len() - 3), dim_style())));
        }
    }
    lines.push(Line::from(""));
    lines.push(section_line("SYSTEM"));
    let failed_style = if info.failed_units > 0 { err_style() } else { ok_style() };
    lines.push(Line::from(vec![
        Span::styled(format!("{:<22}", "  Failed systemd units"), label_style()),
        Span::styled(info.failed_units.to_string(), failed_style),
    ]));
    if let Some(count) = info.installed_packages {
        lines.push(Line::from(vec![
            Span::styled(format!("{:<22}", "  Installed packages"), label_style()),
            Span::styled(count.to_string(), value_style()),
        ]));
    }
    if info.live {
        lines.push(Line::from(vec![
            Span::styled("  Live medium: press ", dim_style()),
            Span::styled("i", title_style()),
            Span::styled(" to install Astra OS to a disk.", dim_style()),
        ]));
    }
    frame.render_widget(Paragraph::new(lines).wrap(Wrap { trim: false }), area);
}

fn render_hardware(frame: &mut Frame, app: &App, area: Rect) {
    let content = views::hardware_lines(&app.info);
    let mut lines: Vec<Line<'static>> = Vec::new();
    for raw in &content {
        let trimmed = raw.trim();
        if raw.is_empty() {
            lines.push(Line::from(""));
        } else if !raw.starts_with(' ') && !raw.contains(':') {
            lines.push(Line::from(Span::styled(raw.clone(), title_style())));
        } else if let Some((key, value)) = raw.split_once(':') {
            if raw.starts_with("  ") {
                lines.push(Line::from(vec![
                    Span::styled(format!("{key}:"), label_style()),
                    Span::raw(" "),
                    Span::styled(value.trim().to_string(), value_style()),
                ]));
            } else {
                lines.push(Line::from(Span::raw(raw.clone())));
            }
        } else {
            lines.push(Line::from(Span::styled(trimmed.to_string(), label_style())));
        }
    }
    let total_lines = lines.len();
    let max_scroll = total_lines.saturating_sub(area.height as usize);
    let scroll = app.hardware_scroll.min(max_scroll) as u16;
    frame.render_widget(Paragraph::new(lines).scroll((scroll, 0)), area);
    if total_lines > area.height as usize {
        let hint = format!(" {}–{} of {} lines ", scroll as usize + 1, (scroll as usize + area.height as usize).min(total_lines), total_lines);
        let rect = Rect { x: area.x + area.width.saturating_sub(hint.chars().count() as u16), y: area.y + area.height.saturating_sub(1), width: hint.chars().count() as u16, height: 1 };
        frame.render_widget(Paragraph::new(Span::styled(hint, dim_style())), rect);
    }
}

fn render_packages(frame: &mut Frame, app: &App, area: Rect) {
    if app.package_view == PackageView::Search {
        render_package_search(frame, app, area);
        return;
    }
    if let Some(err) = &app.package_error {
        let text = format!("Could not read the installed package list:\n\n{err}");
        frame.render_widget(Paragraph::new(text).wrap(Wrap { trim: false }).style(Style::default().fg(Color::Red)), area);
        return;
    }
    if !app.packages_loaded {
        frame.render_widget(Paragraph::new("Reading installed packages…"), area);
        return;
    }
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(1), Constraint::Min(0)])
        .split(area);
    let filtered = app.filtered_packages();
    let filter_text = if app.package_filter.is_empty() { "(none)".to_string() } else { format!("“{}”", app.package_filter) };
    let summary = format!(
        "Installed: {}   Matching: {}   Filter: {}",
        app.packages.len(),
        filtered.len(),
        truncate_chars(&filter_text, 28)
    );
    frame.render_widget(Paragraph::new(Span::styled(summary, label_style())), chunks[0]);

    if filtered.is_empty() {
        let message = if app.packages.is_empty() {
            "No packages are registered in the package database."
        } else {
            "No installed packages match the current filter. Press c or Esc to clear it."
        };
        frame.render_widget(Paragraph::new(Span::styled(message, dim_style())).wrap(Wrap { trim: true }), chunks[1]);
        return;
    }

    let wide = area.width >= 92;
    let rows: Vec<Row> = filtered
        .iter()
        .map(|p| {
            if wide {
                Row::new(vec![
                    Cell::from(p.name.clone()),
                    Cell::from(p.version.clone()),
                    Cell::from(format_bytes(p.size_kb * 1024)),
                    Cell::from(p.summary.clone()),
                ])
            } else {
                Row::new(vec![
                    Cell::from(p.name.clone()),
                    Cell::from(p.version.clone()),
                    Cell::from(p.summary.clone()),
                ])
            }
        })
        .collect();
    let (header, widths) = if wide {
        (
            Row::new(vec!["Package", "Version", "Size", "Summary"]).style(header_style()),
            vec![Constraint::Length(26), Constraint::Length(20), Constraint::Length(9), Constraint::Min(10)],
        )
    } else {
        (
            Row::new(vec!["Package", "Version", "Summary"]).style(header_style()),
            vec![Constraint::Length(20), Constraint::Length(13), Constraint::Min(8)],
        )
    };
    let mut state = TableState::default();
    state.select(Some(app.package_selected.min(filtered.len() - 1)));
    let table = Table::new(rows, widths)
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(table, chunks[1], &mut state);
}

fn render_package_search(frame: &mut Frame, app: &App, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(1), Constraint::Min(0)])
        .split(area);
    let summary = format!(
        "Available packages   Search: “{}”   Results: {}   (Esc returns to installed)",
        truncate_chars(&app.package_search_term, 24),
        app.package_search.len()
    );
    frame.render_widget(Paragraph::new(Span::styled(summary, label_style())), chunks[0]);
    if let Some(err) = &app.package_search_error {
        let text = format!(
            "Package search failed:\n\n{err}\n\nPress u to update package lists first, s to search again, or Esc to return."
        );
        frame.render_widget(Paragraph::new(text).wrap(Wrap { trim: false }).style(err_style()), chunks[1]);
        return;
    }
    if app.package_search.is_empty() {
        let text = "No available packages match this search.\n\nPress u to update package lists if they are missing, s to search again, or Esc to return to installed packages.";
        frame.render_widget(Paragraph::new(Span::styled(text, dim_style())).wrap(Wrap { trim: true }), chunks[1]);
        return;
    }
    let wide = area.width >= 92;
    let rows: Vec<Row> = app
        .package_search
        .iter()
        .map(|p| {
            if wide {
                Row::new(vec![Cell::from(p.name.clone()), Cell::from(p.summary.clone())])
            } else {
                Row::new(vec![Cell::from(p.name.clone()), Cell::from(p.summary.clone())])
            }
        })
        .collect();
    let widths = vec![Constraint::Length(26), Constraint::Min(12)];
    let header = Row::new(vec!["Available package", "Summary"]).style(header_style());
    let mut state = TableState::default();
    state.select(Some(app.package_search_selected.min(app.package_search.len() - 1)));
    let table = Table::new(rows, widths)
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(table, chunks[1], &mut state);
}

fn render_network(frame: &mut Frame, app: &App, area: Rect) {
    let net = &app.network;
    let device_height = ((net.devices.len() as u16) + 2).min(area.height.saturating_sub(5).max(3)).max(3);
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(device_height), Constraint::Length(1), Constraint::Min(0)])
        .split(area);

    let device_rows: Vec<Row> = net
        .devices
        .iter()
        .map(|d| {
            let state_style = if d.state == "connected" { ok_style() } else if d.state == "unavailable" { err_style() } else { label_style() };
            Row::new(vec![
                Cell::from(d.device.clone()),
                Cell::from(d.kind.clone()),
                Cell::from(Line::from(Span::styled(d.state.clone(), state_style))),
                Cell::from(if d.connection.is_empty() { "—".to_string() } else { d.connection.clone() }),
            ])
        })
        .collect();
    let device_header = Row::new(vec!["Device", "Type", "State", "Connection"]).style(header_style());
    let device_table = Table::new(
        device_rows,
        [Constraint::Length(9), Constraint::Length(7), Constraint::Length(11), Constraint::Min(8)],
    )
    .header(device_header)
    .column_spacing(1)
    .style(Style::default().fg(Color::Gray));
    frame.render_widget(device_table, chunks[0]);

    let status_line = if let Some(err) = &net.error {
        Line::from(Span::styled(format!("NetworkManager error: {err}"), err_style()))
    } else if !net.wifi_available {
        Line::from(Span::styled("No Wi-Fi adapter detected · wired connections are configured automatically by NetworkManager", label_style()))
    } else if !net.radio_on {
        Line::from(Span::styled("Wi-Fi radio is OFF · press w to turn it on", warn_style()))
    } else {
        match net.active_wifi_ssid() {
            Some(ssid) => Line::from(vec![
                Span::styled("Wi-Fi radio ON · connected to ", label_style()),
                Span::styled(format!("“{ssid}”"), ok_style()),
            ]),
            None => Line::from(Span::styled("Wi-Fi radio ON · not connected to a Wi-Fi network", label_style())),
        }
    };
    frame.render_widget(Paragraph::new(status_line), chunks[1]);

    if app.network_view == NetworkView::Connections {
        let filtered = app.filtered_connections();
        let filter_text = if app.network_connection_filter.is_empty() {
            "(none)".to_string()
        } else {
            format!("“{}”", app.network_connection_filter)
        };
        let header_line = format!(
            "Saved connections: {}   Matching: {}   Filter: {}   (u activate · d deactivate · x delete · r rename · a IPv4 · 6 IPv6 · o route · e/E autoconnect · n new · l Wi-Fi)",
            app.network.connections.len(),
            filtered.len(),
            truncate_chars(&filter_text, 24)
        );
        frame.render_widget(
            Paragraph::new(Span::styled(truncate_chars(&header_line, area.width as usize), label_style())),
            chunks[1],
        );
        if filtered.is_empty() {
            let msg = if app.network.connections.is_empty() {
                "No saved NetworkManager connection profiles were found."
            } else {
                "No saved connections match the filter. Press c to clear it."
            };
            frame.render_widget(Paragraph::new(Span::styled(msg, dim_style())).wrap(Wrap { trim: true }), chunks[2]);
            return;
        }
        let rows: Vec<Row> = filtered
            .iter()
            .map(|c| {
                let device = if c.device.is_empty() { "—".to_string() } else { c.device.clone() };
                Row::new(vec![
                    Cell::from(c.name.clone()),
                    Cell::from(c.kind.clone()),
                    Cell::from(device),
                    Cell::from(c.autoconnect.clone()),
                ])
            })
            .collect();
        let header = Row::new(vec!["Connection", "Type", "Device", "Auto"]).style(header_style());
        let mut state = TableState::default();
        state.select(Some(app.network_connection_selected.min(filtered.len() - 1)));
        let table = Table::new(
            rows,
            [Constraint::Min(16), Constraint::Length(16), Constraint::Length(9), Constraint::Length(5)],
        )
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
        frame.render_stateful_widget(table, chunks[2], &mut state);
        return;
    }

    if !net.wifi_available || !net.radio_on || net.error.is_some() {
        let msg = if net.error.is_some() {
            "NetworkManager data is unavailable."
        } else if !net.wifi_available {
            "Wireless networks are not available on this system."
        } else {
            "Wi-Fi is turned off."
        };
        frame.render_widget(Paragraph::new(Span::styled(msg, dim_style())).wrap(Wrap { trim: true }), chunks[2]);
        return;
    }
    if net.wifi.is_empty() {
        frame.render_widget(
            Paragraph::new(Span::styled("No wireless networks found. Press s to scan.", dim_style())).wrap(Wrap { trim: true }),
            chunks[2],
        );
        return;
    }

    let rows: Vec<Row> = net
        .wifi
        .iter()
        .map(|w| {
            let ssid_cell = if w.in_use {
                Cell::from(Line::from(vec![Span::styled("● ", ok_style()), Span::styled(w.ssid.clone(), Style::default().fg(Color::White).add_modifier(Modifier::BOLD))]))
            } else {
                Cell::from(w.ssid.clone())
            };
            Row::new(vec![
                ssid_cell,
                Cell::from(format!("{}%", w.signal)),
                Cell::from(w.security.clone()),
            ])
        })
        .collect();
    let header = Row::new(vec!["Wi-Fi network", "Signal", "Security"]).style(header_style());
    let mut state = TableState::default();
    state.select(Some(app.network_selected.min(net.wifi.len() - 1)));
    let table = Table::new(rows, [Constraint::Min(16), Constraint::Length(7), Constraint::Length(14)])
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(table, chunks[2], &mut state);
}

fn render_services(frame: &mut Frame, app: &App, area: Rect) {
    if app.service_view == ServiceView::Processes {
        render_processes(frame, app, area);
        return;
    }
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(1), Constraint::Min(0)])
        .split(area);
    let filtered = app.filtered_services();
    let filter_text = if app.service_filter.is_empty() { "(none)".to_string() } else { format!("“{}”", app.service_filter) };
    let summary = format!(
        "Services: {}   Matching: {}   Filter: {}",
        app.services.len(),
        filtered.len(),
        truncate_chars(&filter_text, 28)
    );
    frame.render_widget(Paragraph::new(Span::styled(summary, label_style())), chunks[0]);

    if let Some(err) = &app.service_error {
        let text = format!("Could not read systemd services:\n\n{err}");
        frame.render_widget(Paragraph::new(text).wrap(Wrap { trim: false }).style(Style::default().fg(Color::Red)), chunks[1]);
        return;
    }
    if filtered.is_empty() {
        let message = if app.services.is_empty() {
            "systemd reported no services."
        } else {
            "No services match the current filter. Press c or Esc to clear it."
        };
        frame.render_widget(Paragraph::new(Span::styled(message, dim_style())).wrap(Wrap { trim: true }), chunks[1]);
        return;
    }

    let wide = area.width >= 92;
    let rows: Vec<Row> = filtered
        .iter()
        .map(|s| {
            let active_style = if s.active == "active" {
                ok_style()
            } else if s.active == "failed" {
                err_style()
            } else {
                label_style()
            };
            let enabled_style = if s.enabled == "enabled" {
                Style::default().fg(Color::Green)
            } else if s.enabled == "masked" {
                Style::default().fg(Color::Red)
            } else {
                dim_style()
            };
            let mut cells = vec![
                Cell::from(s.unit.clone()),
                Cell::from(Line::from(Span::styled(s.active.clone(), active_style))),
                Cell::from(Line::from(Span::styled(s.enabled.clone(), enabled_style))),
            ];
            if wide {
                cells.push(Cell::from(s.description.clone()));
            }
            Row::new(cells)
        })
        .collect();
    let (header, widths) = if wide {
        (
            Row::new(vec!["Unit", "Active", "Enabled", "Description"]).style(header_style()),
            vec![Constraint::Length(34), Constraint::Length(8), Constraint::Length(10), Constraint::Min(10)],
        )
    } else {
        (
            Row::new(vec!["Unit", "Active", "Enabled"]).style(header_style()),
            vec![Constraint::Min(20), Constraint::Length(8), Constraint::Length(10)],
        )
    };
    let mut state = TableState::default();
    state.select(Some(app.service_selected.min(filtered.len() - 1)));
    let table = Table::new(rows, widths)
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(table, chunks[1], &mut state);
}

fn render_processes(frame: &mut Frame, app: &App, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(1), Constraint::Min(0)])
        .split(area);
    let displayed = app.displayed_processes();
    let zombies = app.processes.iter().filter(|p| p.state.starts_with('Z')).count();
    let filter_text = if app.process_filter.is_empty() {
        "(none)".to_string()
    } else {
        format!("“{}”", app.process_filter)
    };
    let tree_mode = if app.process_tree { "on" } else { "off" };
    let summary = format!(
        "Processes: {}   Matching: {}   Zombies: {}   Tree: {}   Filter: {}   (p services · r refresh)",
        app.processes.len(),
        displayed.len(),
        zombies,
        tree_mode,
        truncate_chars(&filter_text, 20)
    );
    frame.render_widget(Paragraph::new(Span::styled(truncate_chars(&summary, area.width as usize), label_style())), chunks[0]);
    if let Some(err) = &app.process_error {
        let text = format!("Could not read the process list:\n\n{err}");
        frame.render_widget(Paragraph::new(text).wrap(Wrap { trim: false }).style(err_style()), chunks[1]);
        return;
    }
    if displayed.is_empty() {
        let message = if app.processes.is_empty() {
            "No processes reported by ps."
        } else {
            "No processes match the current filter. Press c to clear it."
        };
        frame.render_widget(Paragraph::new(Span::styled(message, dim_style())), chunks[1]);
        return;
    }
    let wide = area.width >= 92;
    let rows: Vec<Row> = displayed
        .iter()
        .map(|item| {
            let p = &item.row;
            let command = if item.depth > 0 {
                format!("{}{}", "  ".repeat(item.depth.saturating_sub(1)), format!("└─ {}", p.command))
            } else {
                p.command.clone()
            };
            let mut cells = vec![
                Cell::from(p.pid.to_string()),
                Cell::from(p.user.clone()),
                Cell::from(format!("{:.1}", p.cpu)),
                Cell::from(format!("{:.1}", p.mem)),
            ];
            if wide {
                cells.push(Cell::from(format_bytes(p.rss_kb * 1024)));
                cells.push(Cell::from(p.state.clone()));
            }
            cells.push(Cell::from(command));
            Row::new(cells)
        })
        .collect();
    let (header, widths) = if wide {
        (
            Row::new(vec!["PID", "User", "CPU%", "MEM%", "RSS", "State", "Command"]).style(header_style()),
            vec![
                Constraint::Length(7),
                Constraint::Length(12),
                Constraint::Length(6),
                Constraint::Length(6),
                Constraint::Length(8),
                Constraint::Length(5),
                Constraint::Min(12),
            ],
        )
    } else {
        (
            Row::new(vec!["PID", "User", "CPU%", "MEM%", "Command"]).style(header_style()),
            vec![
                Constraint::Length(7),
                Constraint::Length(10),
                Constraint::Length(5),
                Constraint::Length(5),
                Constraint::Min(12),
            ],
        )
    };
    let mut state = TableState::default();
    state.select(Some(app.process_selected.min(displayed.len() - 1)));
    let table = Table::new(rows, widths)
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(table, chunks[1], &mut state);
}

fn render_storage(frame: &mut Frame, app: &App, area: Rect) {
    if let Some(err) = &app.storage.error {
        let text = format!("Could not read block device information:\n\n{err}");
        frame.render_widget(Paragraph::new(text).wrap(Wrap { trim: false }).style(Style::default().fg(Color::Red)), area);
        return;
    }
    if app.storage.rows.is_empty() {
        frame.render_widget(Paragraph::new(Span::styled("No block devices were reported by lsblk.", dim_style())), area);
        return;
    }
    let compact = area.width < 56;
    let wide = area.width >= 92;
    let rows: Vec<Row> = app
        .storage
        .rows
        .iter()
        .map(|r| {
            let mount = if r.mountpoints.is_empty() { "—".to_string() } else { r.mountpoints.clone() };
            let fstype = if r.fstype.is_empty() { "—".to_string() } else { r.fstype.clone() };
            if compact {
                return Row::new(vec![
                    Cell::from(r.name.clone()),
                    Cell::from(format_bytes(r.size)),
                    Cell::from(r.kind.clone()),
                    Cell::from(mount),
                ]);
            }
            let mut cells = vec![
                Cell::from(r.name.clone()),
                Cell::from(format_bytes(r.size)),
                Cell::from(r.kind.clone()),
                Cell::from(fstype),
                Cell::from(mount),
            ];
            if wide {
                cells.push(Cell::from(if r.label.is_empty() { "—".to_string() } else { r.label.clone() }));
                cells.push(Cell::from(if r.model.is_empty() { "—".to_string() } else { r.model.clone() }));
            }
            Row::new(cells)
        })
        .collect();
    let (header, widths) = if compact {
        (
            Row::new(vec!["Name", "Size", "Type", "Mountpoints"]).style(header_style()),
            vec![
                Constraint::Length(12),
                Constraint::Length(8),
                Constraint::Length(5),
                Constraint::Min(10),
            ],
        )
    } else if wide {
        (
            Row::new(vec!["Name", "Size", "Type", "FSType", "Mountpoints", "Label", "Model"]).style(header_style()),
            vec![
                Constraint::Length(16),
                Constraint::Length(10),
                Constraint::Length(6),
                Constraint::Length(8),
                Constraint::Min(10),
                Constraint::Length(12),
                Constraint::Min(10),
            ],
        )
    } else {
        (
            Row::new(vec!["Name", "Size", "Type", "FSType", "Mountpoints"]).style(header_style()),
            vec![
                Constraint::Length(14),
                Constraint::Length(9),
                Constraint::Length(6),
                Constraint::Length(8),
                Constraint::Min(10),
            ],
        )
    };
    let mut state = TableState::default();
    state.select(Some(app.storage_selected.min(app.storage.rows.len() - 1)));
    let table = Table::new(rows, widths)
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    if area.height >= 4 {
        let chunks = Layout::default()
            .direction(Direction::Vertical)
            .constraints([Constraint::Min(3), Constraint::Length(1)])
            .split(area);
        frame.render_stateful_widget(table, chunks[0], &mut state);
        let swap_text = if app.storage.swaps.is_empty() {
            " Swap: none active · w swap status · e enable/disable selected swap device".to_string()
        } else {
            let list: Vec<String> = app
                .storage
                .swaps
                .iter()
                .map(|s| {
                    format!(
                        "{} {} ({} KiB used, priority {}, {})",
                        s.path,
                        format_bytes(s.size_kb * 1024),
                        s.used_kb,
                        s.priority,
                        s.kind
                    )
                })
                .collect();
            format!(" Active swap: {}", list.join(" · "))
        };
        frame.render_widget(Paragraph::new(Span::styled(swap_text, dim_style())), chunks[1]);
    } else {
        frame.render_stateful_widget(table, area, &mut state);
    }
}

fn render_settings(frame: &mut Frame, app: &App, area: Rect) {
    if app.settings_view == SettingsView::Users {
        render_users_view(frame, app, area);
        return;
    }
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Min(0), Constraint::Length(5)])
        .split(area);
    let values = [
        app.settings.hostname.clone(),
        app.settings.timezone.clone(),
        if app.settings.ntp { "On (systemd-timesyncd)".to_string() } else { "Off".to_string() },
        if app.settings.keymap.is_empty() { "unknown".to_string() } else { app.settings.keymap.clone() },
        if app.settings.locale.is_empty() { "unknown".to_string() } else { app.settings.locale.clone() },
        "Manage accounts and groups".to_string(),
    ];
    let rows: Vec<Row> = views::SETTINGS_ROWS
        .iter()
        .enumerate()
        .map(|(i, label)| {
            let value = values.get(i).cloned().unwrap_or_default();
            let action = if i == 2 { "Toggle" } else if i == 5 { "Open" } else { "Edit" };
            Row::new(vec![
                Cell::from((*label).to_string()),
                Cell::from(if value.is_empty() { "—".to_string() } else { value }),
                Cell::from(action),
            ])
        })
        .collect();
    let header = Row::new(vec!["Setting", "Current value", "Action"]).style(header_style());
    let mut state = TableState::default();
    state.select(Some(app.settings_selected.min(values.len() - 1)));
    let setting_widths = if area.width < 56 {
        [Constraint::Length(21), Constraint::Min(9), Constraint::Length(6)]
    } else {
        [Constraint::Length(24), Constraint::Min(14), Constraint::Length(8)]
    };
    let table = Table::new(rows, setting_widths)
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(table, chunks[0], &mut state);

    let mut note: Vec<Line<'static>> = vec![
        Line::from(Span::styled("Select a setting and press Enter to change it.", label_style())),
        Line::from(Span::styled("Changes apply immediately via hostnamectl, timedatectl or localectl.", dim_style())),
        Line::from(Span::styled("Keys: h hostname · t timezone · n NTP · k keymap · l locale · u users", dim_style())),
        Line::from(Span::styled("Users and permissions manages accounts, passwords, groups and access details.", dim_style())),
    ];
    if let Some(err) = &app.settings.error {
        note.push(Line::from(Span::styled(format!("Note: {err}"), warn_style())));
    }
    frame.render_widget(Paragraph::new(note).wrap(Wrap { trim: true }), chunks[1]);
}

fn render_users_view(frame: &mut Frame, app: &App, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(1), Constraint::Min(0), Constraint::Length(3)])
        .split(area);
    let summary = format!(
        "Users and permissions   Accounts: {}   (Esc returns to settings)",
        app.users.len()
    );
    frame.render_widget(Paragraph::new(Span::styled(summary, label_style())), chunks[0]);
    if let Some(err) = &app.user_error {
        let text = format!("Could not read user accounts:\n\n{err}");
        frame.render_widget(Paragraph::new(text).wrap(Wrap { trim: false }).style(err_style()), chunks[1]);
        return;
    }
    if !app.users_loaded {
        frame.render_widget(Paragraph::new(Span::styled("Reading accounts…", dim_style())), chunks[1]);
        return;
    }
    if app.users.is_empty() {
        frame.render_widget(
            Paragraph::new(Span::styled("No regular user accounts were found in /etc/passwd.", dim_style())),
            chunks[1],
        );
        return;
    }
    let wide = area.width >= 92;
    let rows: Vec<Row> = app
        .users
        .iter()
        .map(|u| {
            let admin_style = if u.admin { warn_style() } else { dim_style() };
            let groups = if u.groups.is_empty() { "—".to_string() } else { u.groups.join(",") };
            let mut cells = vec![
                Cell::from(u.name.clone()),
                Cell::from(u.uid.to_string()),
                Cell::from(Line::from(Span::styled(if u.admin { "admin" } else { "user" }, admin_style))),
                Cell::from(groups),
            ];
            if wide {
                cells.push(Cell::from(u.home.clone()));
                cells.push(Cell::from(u.shell.clone()));
            }
            Row::new(cells)
        })
        .collect();
    let (header, widths) = if wide {
        (
            Row::new(vec!["User", "UID", "Role", "Groups", "Home", "Shell"]).style(header_style()),
            vec![
                Constraint::Length(12),
                Constraint::Length(6),
                Constraint::Length(6),
                Constraint::Min(12),
                Constraint::Length(16),
                Constraint::Length(14),
            ],
        )
    } else {
        (
            Row::new(vec!["User", "UID", "Role", "Groups"]).style(header_style()),
            vec![
                Constraint::Length(12),
                Constraint::Length(6),
                Constraint::Length(6),
                Constraint::Min(10),
            ],
        )
    };
    let mut state = TableState::default();
    state.select(Some(app.users_selected.min(app.users.len() - 1)));
    let table = Table::new(rows, widths)
        .header(header)
        .column_spacing(1)
        .highlight_symbol("› ")
        .highlight_spacing(HighlightSpacing::Always)
        .row_highlight_style(selected_style())
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(table, chunks[1], &mut state);
    let note = vec![
        Line::from(Span::styled("n new user · p password · g add group · R remove group · l lock · u unlock", label_style())),
        Line::from(Span::styled("G new group · X delete group · x delete user · v details · Esc back", label_style())),
        Line::from(Span::styled("Privileges change only through explicit group membership (sudo / astra-tui).", dim_style())),
    ];
    frame.render_widget(Paragraph::new(note).wrap(Wrap { trim: true }), chunks[2]);
}

fn render_maintenance(frame: &mut Frame, app: &App, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Min(0), Constraint::Length(3)])
        .split(area);
    let items: Vec<ListItem> = views::MAINTENANCE_ACTIONS
        .iter()
        .map(|(_, label)| ListItem::new(Line::from(Span::raw((*label).to_string()))))
        .collect();
    let mut state = ListState::default();
    state.select(Some(app.maintenance_selected.min(items.len() - 1)));
    let list = List::new(items)
        .highlight_style(selected_style())
        .highlight_symbol("› ")
        .style(Style::default().fg(Color::Gray));
    frame.render_stateful_widget(list, chunks[0], &mut state);
    let note = vec![
        Line::from(Span::styled("Select an action and press Enter to run it.", label_style())),
        Line::from(Span::styled("Commands run with live output; destructive steps ask for confirmation.", dim_style())),
        Line::from(Span::styled("Updates use the configured Debian Stable repositories.", dim_style())),
    ];
    frame.render_widget(Paragraph::new(note).wrap(Wrap { trim: true }), chunks[1]);
}

fn render_shell(frame: &mut Frame, app: &App, area: Rect) {
    let user_line = match &app.shell_target_user {
        Some(user) => format!("The shell runs as '{user}' (the account that launched the Control Center)."),
        None => "The shell runs as the account running the Control Center.".to_string(),
    };
    let lines = vec![
        Line::from(Span::styled("Embedded Bash terminal", title_style())),
        Line::from(""),
        Line::from("Press Enter to open a real Bash shell inside the Control Center. It runs on a pseudo-terminal with interactive input/output, ANSI colours, signals, resizing, foreground/background jobs and job control."),
        Line::from(""),
        Line::from(Span::styled("Interactive terminal controls", label_style())),
        Line::from("  Enter    open the embedded Bash terminal"),
        Line::from("  F10      close the terminal session and return to the Control Center"),
        Line::from("  exit     end the shell and return (Ctrl+D also ends Bash)"),
        Line::from("  Shift+PgUp / Shift+PgDn  scroll terminal scrollback"),
        Line::from("  Ctrl+C   interrupt the running command (not the Control Center)"),
        Line::from(""),
        Line::from(Span::styled("Full-screen Bash hand-off", label_style())),
        Line::from("  Press h to hand the entire real console to a Bash login shell until exit."),
        Line::from("  Useful for full-screen terminal applications; the Control Center resumes on exit."),
        Line::from(""),
        Line::from(Span::styled(user_line, value_style())),
        Line::from(""),
        Line::from(Span::styled("Things to try", label_style())),
        Line::from("  astra-ctl info                         system summary"),
        Line::from("  sudo apt update && sudo apt upgrade    keep Astra OS updated"),
        Line::from("  nmcli device wifi list                wireless networks"),
        Line::from("  systemctl status NetworkManager       service health"),
        Line::from("  astra-installer                       install Astra OS to disk"),
        Line::from(""),
        Line::from(Span::styled("Press Enter for the embedded Bash terminal · h for full-screen Bash.", title_style())),
    ];
    frame.render_widget(Paragraph::new(lines).wrap(Wrap { trim: false }), area);
}

fn footer_hints(app: &App) -> String {
    match app.module {
        Module::Overview => "←→ Modules · 1-9 Jump · r Refresh · i Install to disk (live) · F1 Help · q Quit".to_string(),
        Module::Hardware => "↑↓ PgUp PgDn Scroll · ←→ Modules · r Refresh · F1 Help · q Quit".to_string(),
        Module::Packages => {
            if app.package_view == PackageView::Search {
                "↑↓ Select · Enter Install · s Search · v Details · u Update lists · U Upgrade · Esc Back · F1 Help · q Quit".to_string()
            } else {
                "↑↓ Select · / Filter · i Install · x Remove · p Purge · h/H Hold/Unhold · v Details · D Deps · U Upgrade · F Full upgrade · P Preview · R Repair · L Repos · V Validate · S Signatures · Y History · C Clean · k Check · u Update".to_string()
            }
        }
        Module::Network => {
            if app.network_view == NetworkView::Connections {
                "↑↓ Select · / Filter · c Clear · u Up · d Down · e/E Autoconnect · x Delete · r Rename · a IPv4 · 6 IPv6 · o Route · n New · b Backup · B Restore · p Ping · D Diag · l Wi-Fi · i Info · R Repair".to_string()
            } else {
                "↑↓ Select · c Connect · d Disconnect · s Scan · w Radio · F Forget · l Saved connections · i Info · g Gateway ping · p Ping host · D Diag · a Static IPv4 · h DHCP · b Backup · B Restore · R Repair".to_string()
            }
        }
        Module::Services => {
            if app.service_view == ServiceView::Processes {
                "↑↓ Select · / Filter · c Clear · t Tree · v Details · n Nice · s Signal · k Terminate · K Force kill · z Diagnostics · Z Zombies · o Orphans · p Services · r Refresh".to_string()
            } else {
                "↑↓ Select · / Filter · c Clear · s Start · x Stop · t Restart · L Reload · e Enable · d Disable · m/M Mask/Unmask · v Details · b Boot info · D Deps · j Journal · f Failed · p Processes".to_string()
            }
        }
        Module::Storage => "↑↓ Select · m Mount · u Unmount · F Check · R Repair · v Details · p New part · z Resize · x Del part · P LVM PV · V LVM off · O/K/C LUKS · N/S/M RAID · l/k/a Status · g Recovery · s Health · f fstab · w Swap · e Toggle swap · r Refresh · F1 Help · q Quit".to_string(),
        Module::Settings => {
            if app.settings_view == SettingsView::Users {
                "↑↓ Select · n New · p Password · g Add group · R Remove group · l Lock · u Unlock · G New group · X Del group · x Delete · v Details · Esc Back".to_string()
            } else {
                "↑↓ Select · Enter Edit · h Host · t Timezone · n NTP · k Keymap · l Locale · u Users · r Refresh · F1 Help · q Quit".to_string()
            }
        }
        Module::Maintenance => "↑↓ Select · Enter Run · ←→ Modules · r Refresh · F1 Help · q Quit".to_string(),
        Module::Shell => "Enter Embedded terminal · h Full-screen Bash · ←→ Modules · r Refresh · F1 Help · q Quit".to_string(),
    }
}

fn render_footer(frame: &mut Frame, app: &App, area: Rect) {
    let width = area.width as usize;
    let hint = |text: &str| truncate_chars(text, width);
    let line = match &app.mode {
        Mode::Input(_) => Line::from(Span::styled(hint(" Enter Confirm · Esc Cancel · ←→ Home End Edit · Ctrl+U Clear line "), label_style())),
        Mode::Confirm(_) => Line::from(Span::styled(hint(" y Confirm · n / Enter / Esc Cancel "), warn_style())),
        Mode::Message(_) => Line::from(Span::styled(hint(" ↑↓ PgUp PgDn Home End Scroll · Enter / Esc Close "), label_style())),
        Mode::Help => Line::from(Span::styled(hint(" ↑↓ PgUp PgDn Scroll · Esc / F1 / Enter Close help "), label_style())),
        Mode::Terminal => Line::from(Span::styled(hint(" Integrated terminal · F10 close · Shift+PgUp/PgDn scroll · type exit to return "), title_style())),
        Mode::Job => Line::from(Span::styled(hint(" Operation in progress — output streams live; press Esc or Ctrl+C to cancel "), label_style())),
        Mode::Normal => {
            if let Some(status) = &app.status {
                let (prefix, style) = match status.kind {
                    StatusKind::Info => (" » ", label_style()),
                    StatusKind::Success => (" ✓ ", ok_style()),
                    StatusKind::Error => (" ! ", err_style()),
                };
                let text = format!("{prefix}{}", status.text);
                let limit = area.width.saturating_sub(2) as usize;
                Line::from(Span::styled(truncate_chars(&text, limit), style))
            } else {
                Line::from(Span::styled(truncate_chars(&format!(" {}", footer_hints(app)), width), dim_style()))
            }
        }
    };
    frame.render_widget(Paragraph::new(line), area);
}

fn render_modal(frame: &mut Frame, app: &App, area: Rect) {
    match &app.mode {
        Mode::Normal | Mode::Terminal => {}
        Mode::Input(input) => render_input_modal(frame, input, area),
        Mode::Confirm(confirm) => render_confirm_modal(frame, confirm, area),
        Mode::Message(msg) => render_message_modal(frame, msg, area),
        Mode::Help => render_help_modal(frame, area, app.help_scroll),
        Mode::Job => {
            if let Some(job) = &app.job {
                render_job_modal(frame, job, app.frames, area);
            }
        }
    }
}

fn render_input_modal(frame: &mut Frame, input: &InputState, area: Rect) {
    let popup = popup_rect(area, 78, 12);
    frame.render_widget(Clear, popup);
    let block = block_with_title(format!(" {} ", input.title), Color::Yellow);
    let inner = block.inner(popup);
    frame.render_widget(block, popup);
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Min(0), Constraint::Length(1)])
        .split(inner);

    let mut display = String::new();
    for (i, ch) in input.value.iter().enumerate() {
        if i == input.cursor {
            display.push('█');
        }
        display.push(if input.secret { '•' } else { *ch });
    }
    if input.cursor >= input.value.len() {
        display.push('█');
    }
    let mut lines: Vec<Line<'static>> = vec![
        Line::from(Span::raw(input.prompt.clone())),
        Line::from(""),
        Line::from(vec![
            Span::styled("› ", title_style()),
            Span::styled(display, Style::default().fg(Color::White).add_modifier(Modifier::BOLD)),
        ]),
    ];
    if let Some(err) = &input.error {
        lines.push(Line::from(""));
        lines.push(Line::from(Span::styled(format!("! {err}"), err_style())));
    }
    frame.render_widget(Paragraph::new(lines).wrap(Wrap { trim: false }), chunks[0]);
    frame.render_widget(Paragraph::new(Span::styled("Enter Confirm · Esc Cancel", dim_style())), chunks[1]);
}

fn render_confirm_modal(frame: &mut Frame, confirm: &ConfirmState, area: Rect) {
    let popup = popup_rect(area, 80, 16);
    frame.render_widget(Clear, popup);
    let block = block_with_title(format!(" ! {} ", confirm.title), Color::Yellow);
    let inner = block.inner(popup);
    frame.render_widget(block, popup);
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Min(0), Constraint::Length(1)])
        .split(inner);
    frame.render_widget(Paragraph::new(confirm.body.clone()).wrap(Wrap { trim: false }).style(value_style()), chunks[0]);
    frame.render_widget(
        Paragraph::new(Line::from(vec![
            Span::styled(" y", title_style()),
            Span::styled(" Confirm   ", label_style()),
            Span::styled("n", title_style()),
            Span::styled(" / Enter / Esc", label_style()),
            Span::styled("  Cancel", label_style()),
        ])),
        chunks[1],
    );
}

fn render_message_modal(frame: &mut Frame, msg: &MessageState, area: Rect) {
    let popup = popup_rect(area, 94, area.height.saturating_sub(4).max(8));
    frame.render_widget(Clear, popup);
    let border = if msg.ok { Color::Green } else { Color::Red };
    let block = block_with_title(format!(" {} ", msg.title), border);
    let inner = block.inner(popup);
    frame.render_widget(block, popup);
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Min(0), Constraint::Length(1)])
        .split(inner);
    let lines: Vec<Line> = msg
        .lines
        .iter()
        .map(|l| {
            if l.starts_with("Exit status:") || l.starts_with("Error:") || l.starts_with('…') {
                Line::from(Span::styled(l.clone(), dim_style()))
            } else {
                Line::from(Span::raw(l.clone()))
            }
        })
        .collect();
    let total_lines = lines.len();
    let max_scroll = total_lines.saturating_sub(chunks[0].height as usize);
    let scroll = msg.scroll.min(max_scroll) as u16;
    frame.render_widget(Paragraph::new(lines).scroll((scroll, 0)), chunks[0]);
    let hint = if max_scroll > 0 {
        format!(" ↑↓ PgUp PgDn Home End Scroll ({}/{}) · Enter Close ", (scroll as usize) + 1, total_lines)
    } else {
        " Enter Close ".to_string()
    };
    frame.render_widget(Paragraph::new(Span::styled(hint, dim_style())), chunks[1]);
}

fn render_job_modal(frame: &mut Frame, job: &JobState, frames: u64, area: Rect) {
    let popup = popup_rect(area, 94, area.height.saturating_sub(4).max(10));
    frame.render_widget(Clear, popup);
    let block = block_with_title(format!(" Running: {} ", job.title), Color::Cyan);
    let inner = block.inner(popup);
    frame.render_widget(block, popup);
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(2), Constraint::Min(1), Constraint::Length(1)])
        .split(inner);
    let spinner = ['|', '/', '-', '\\'][(frames as usize) % 4];
    let elapsed = job.started.elapsed().as_secs();
    let header = vec![
        Line::from(vec![
            Span::styled(format!(" {spinner} "), title_style()),
            Span::styled(job.title.clone(), Style::default().fg(Color::White).add_modifier(Modifier::BOLD)),
            Span::styled(format!("   {elapsed}s"), dim_style()),
        ]),
        Line::from(Span::styled(format!(" $ {}", truncate_chars(&job.display, inner.width.saturating_sub(4) as usize)), dim_style())),
    ];
    frame.render_widget(Paragraph::new(header), chunks[0]);

    let available = chunks[1].height as usize;
    let tail: Vec<Line> = job
        .lines
        .iter()
        .rev()
        .take(available)
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .map(|l| Line::from(Span::raw(l.clone())))
        .collect();
    if tail.is_empty() {
        frame.render_widget(Paragraph::new(Span::styled("Waiting for output…", dim_style())), chunks[1]);
    } else {
        frame.render_widget(Paragraph::new(tail), chunks[1]);
    }
    frame.render_widget(
        Paragraph::new(Span::styled("Working… the command streams its real output here. Press Esc or Ctrl+C to cancel and return to the Control Center.", dim_style())),
        chunks[2],
    );
}

fn render_help_modal(frame: &mut Frame, area: Rect, scroll: usize) {
    let popup = popup_rect(area, 96, area.height.saturating_sub(2).min(30));
    frame.render_widget(Clear, popup);
    let block = block_with_title(" Help — Keyboard reference ", Color::Cyan);
    let inner = block.inner(popup);
    frame.render_widget(block, popup);
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Min(0), Constraint::Length(1)])
        .split(inner);

    let mut lines: Vec<Line<'static>> = Vec::new();
    let section = |text: &str, lines: &mut Vec<Line<'static>>| {
        lines.push(Line::from(Span::styled(text.to_string(), title_style())));
    };
    section("Navigation", &mut lines);
    lines.push(Line::from(" 1-9, ←/→, Tab/Shift+Tab  Switch module"));
    lines.push(Line::from(" ↑/↓ PgUp PgDn Home/End  Move selection / scroll"));
    lines.push(Line::from(" Enter Activate · r Refresh · Esc Back/Cancel · F1/? Help · q Quit"));
    section("Module actions", &mut lines);
    lines.push(Line::from(" Overview    i Install to disk (live medium)"));
    lines.push(Line::from(" Packages    / filter · c clear · s search available · v details"));
    lines.push(Line::from("             i install · x remove · u update lists · U upgrade"));
    lines.push(Line::from(" Network     c connect · d disconnect · s scan · w Wi-Fi radio"));
    lines.push(Line::from("             i diagnostics/DNS · g ping gateway · a static IPv4"));
    lines.push(Line::from("             h restore DHCP · R repair NetworkManager (restart)"));
    lines.push(Line::from(" Services    s start · x stop · t restart · e enable · d disable"));
    lines.push(Line::from("             v details/boot info/journal/deps · f failed services · p switch to processes"));
    lines.push(Line::from(" Processes   / filter · t tree · v details · n nice · s signal · k terminate · K force kill · z diagnostics"));
    lines.push(Line::from("             Z zombies · o orphan candidates · p back to services"));
    lines.push(Line::from(" Network     l saved connections: u/d up/down · x delete · r rename · e/E autoconnect · a/6/o IPv4/IPv6/route"));
    lines.push(Line::from("             n new profile · b/B backup/restore · D diagnostics · p ping host · F forget Wi-Fi profile"));
    lines.push(Line::from(" Packages    p purge · h/H hold/unhold · D deps · P upgrade preview · F full upgrade · R repair · C clean cache"));
    lines.push(Line::from("             L repos · V validate repos · S signatures · Y history · k check · u update · U upgrade"));
    lines.push(Line::from(" Jobs        Esc or Ctrl+C cancels a running background job and its child processes"));
    lines.push(Line::from(" Storage     m mount · u unmount (confirm) · v details"));
    lines.push(Line::from("             F read-only fsck · R repair unmounted filesystem (confirm)"));
    lines.push(Line::from("             w swap status · e enable/disable selected swap device (confirm)"));
    lines.push(Line::from("             s storage health (devices/swap/LVM/LUKS/RAID/fstab) · f fstab check"));
    lines.push(Line::from("             l LVM status · k LUKS status · a RAID diagnostics · g recovery guidance"));
    lines.push(Line::from("             p create partition · z resize · x delete (preview + confirm)"));
    lines.push(Line::from("             P create LVM PV · V deactivate VG/LV (preview + confirm)"));
    lines.push(Line::from("             O open LUKS (key-file path) · C close mapping · K format LUKS2"));
    lines.push(Line::from("             N create RAID array · S stop array · M RAID array/member detail"));
    lines.push(Line::from("             Key files: only the path is passed to astra-ctl; contents are never shown"));
    lines.push(Line::from(" Settings    Enter edit · h host · t zone · n NTP · k keymap · l locale"));
    lines.push(Line::from("             u users: n new · p password · g add group · R remove group"));
    lines.push(Line::from("             l lock · u unlock · G new group · X delete group · x delete · v info"));
    lines.push(Line::from(" Maintenance Enter run selected action"));
    lines.push(Line::from(" Shell       Enter opens embedded PTY Bash; F10 closes; exit returns"));
    lines.push(Line::from("             h hands the real console to a full-screen Bash shell"));
    section("Safety", &mut lines);
    lines.push(Line::from(" Destructive actions ask y/n first and show the exact astra-ctl command."));
    lines.push(Line::from(" Passwords go to chpasswd via stdin; Wi-Fi passwords via nmcli --ask."));
    lines.push(Line::from(" LUKS operations take a key-file path only; TUI never reads key contents."));
    lines.push(Line::from(" Jobs stream real command output; press Enter on the result to refresh."));
    lines.push(Line::from(" Every control runs a real tool: apt-get, dpkg, systemctl, nmcli, kill,"));
    lines.push(Line::from(" mount/umount, astra-ctl storage/user/network, journalctl, fstrim,"));
    lines.push(Line::from(" localectl, timedatectl, hostnamectl. Esc or F1 closes this help."));
    let total = lines.len();
    let max_scroll = total.saturating_sub(chunks[0].height as usize);
    let effective = scroll.min(max_scroll) as u16;
    frame.render_widget(Paragraph::new(lines).wrap(Wrap { trim: false }).scroll((effective, 0)), chunks[0]);
    let hint = if max_scroll > 0 {
        format!(" ↑↓ PgUp PgDn Scroll ({}/{}) · Esc / F1 / Enter Close help ", effective as usize + 1, total)
    } else {
        " Esc / F1 / Enter Close help ".to_string()
    };
    frame.render_widget(Paragraph::new(Span::styled(hint, dim_style())), chunks[1]);
}

/// Headless self-test: render every module on an in-memory terminal. Used by
/// `astra-tui --selftest-ui` and by the booted-system self-test.
pub fn selftest_render() -> Result<(), String> {
    use ratatui::backend::TestBackend;
    use ratatui::Terminal;

    let backend = TestBackend::new(100, 32);
    let mut terminal = Terminal::new(backend).map_err(|e| format!("cannot create test terminal: {e}"))?;
    let mut app = App::new();
    for module in Module::ALL {
        app.switch_to(module);
        terminal
            .draw(|frame| render(frame, &mut app))
            .map_err(|e| format!("render failed for {}: {e}", module.title()))?;
        let buffer = terminal.backend().buffer();
        let text: String = buffer.content().iter().map(|cell| cell.symbol()).collect();
        if !text.contains("ASTRA OS") {
            return Err(format!("header missing while rendering {}", module.title()));
        }
        if !text.contains(module.tagline()) {
            return Err(format!("content missing while rendering {}", module.title()));
        }
    }
    println!("TUI-SELFTEST: PASS ({} modules rendered at 100x32)", Module::ALL.len());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ratatui::backend::TestBackend;
    use ratatui::Terminal;

    fn buffer_text(terminal: &Terminal<TestBackend>) -> String {
        terminal.backend().buffer().content().iter().map(|cell| cell.symbol()).collect()
    }

    #[test]
    fn all_modules_render_at_minimum_size() {
        let backend = TestBackend::new(80, 24);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        for module in Module::ALL {
            app.switch_to(module);
            terminal.draw(|frame| render(frame, &mut app)).unwrap();
            let text = buffer_text(&terminal);
            assert!(text.contains("ASTRA OS"), "missing header for {:?}", module);
            assert!(text.contains(module.title()), "missing module title for {:?}", module);
        }
    }

    #[test]
    fn responsive_minimum_and_wide_terminals_render() {
        for (width, height) in [(64u16, 20u16), (120, 40)] {
            let backend = TestBackend::new(width, height);
            let mut terminal = Terminal::new(backend).unwrap();
            let mut app = App::new();
            for module in Module::ALL {
                app.switch_to(module);
                terminal.draw(|frame| render(frame, &mut app)).unwrap();
                let text = buffer_text(&terminal);
                assert!(!text.contains("Terminal too small"), "layout broke at {width}x{height} for {:?}", module);
                assert!(text.contains("ASTRA OS"), "missing header at {width}x{height} for {:?}", module);
                assert!(text.contains(module.title()), "missing title at {width}x{height} for {:?}", module);
            }
        }
        assert_eq!(sidebar_width(64), 18);
        assert_eq!(sidebar_width(80), 22);
        assert_eq!(sidebar_width(120), 24);
        assert_eq!(main_content_size(80, 24), (56, 19));
        assert_eq!(main_content_size(120, 40), (94, 35));
    }

    #[test]
    fn tiny_terminal_shows_resize_message() {
        let backend = TestBackend::new(60, 15);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Terminal too small"));
    }

    #[test]
    fn help_and_input_dialogs_render() {
        let backend = TestBackend::new(100, 32);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        app.mode = Mode::Help;
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Keyboard reference"));
        assert!(text.contains("Navigation"));

        app.mode = Mode::Input(InputState::new("Test input", "Enter a value:", "abc", false, InputPurpose::PkgFilter));
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Test input"));
        assert!(text.contains("Enter Confirm"));
    }

    #[test]
    fn confirm_and_message_dialogs_render() {
        let backend = TestBackend::new(100, 32);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        app.mode = Mode::Confirm(ConfirmState {
            title: "Remove package".into(),
            body: "Remove htop?".into(),
            action: ConfirmAction::RemovePackage("htop".into()),
        });
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Remove package"));
        assert!(text.contains("Confirm"));

        app.mode = Mode::Message(MessageState {
            title: "Update — completed".into(),
            lines: vec!["line one".into(), "Exit status: 0".into()],
            scroll: 0,
            refresh: false,
            ok: true,
        });
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("line one"));
    }

    #[test]
    fn extended_views_render_at_minimum_size() {
        let backend = TestBackend::new(80, 24);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();

        app.module = Module::Packages;
        app.package_view = PackageView::Search;
        app.package_search_term = "htop".into();
        app.package_search = vec![PackageRow {
            name: "htop".into(),
            version: String::new(),
            size_kb: 0,
            summary: "interactive process viewer".into(),
        }];
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Available packages"));
        assert!(text.contains("htop"));

        app.module = Module::Services;
        app.service_view = ServiceView::Processes;
        app.processes = vec![ProcessRow {
            pid: 42,
            ppid: 1,
            user: "astra".into(),
            cpu: 1.5,
            mem: 0.5,
            rss_kb: 2048,
            state: "S".into(),
            command: "bash".into(),
        }];
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Processes:"));
        assert!(text.contains("bash"));

        app.module = Module::Settings;
        app.settings_view = SettingsView::Users;
        app.users_loaded = true;
        app.users = vec![UserRow {
            name: "astra".into(),
            uid: 1000,
            gid: 1000,
            gecos: "Astra User".into(),
            home: "/home/astra".into(),
            shell: "/bin/bash".into(),
            groups: vec!["sudo".into()],
            admin: true,
        }];
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Users and permissions"));
        assert!(text.contains("astra"));

        app.mode = Mode::Help;
        app.help_scroll = 5;
        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let text = buffer_text(&terminal);
        assert!(text.contains("Keyboard reference"));
    }
}
