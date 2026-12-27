//! Embedded PTY-backed terminal for the Astra Control Center.
//!
//! Real Bash runs in a pseudo-terminal created by the mature `portable-pty`
//! crate; its output is parsed by the mature `vt100` terminal state machine and
//! rendered into the Ratatui interface using the 16 ANSI colours. No shell or
//! terminal parser is reimplemented here.

use crate::shell::parse_passwd_entry;
use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use portable_pty::{native_pty_system, Child, CommandBuilder, MasterPty, PtySize};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use std::io::{Read, Write};
use std::path::Path;
use std::sync::mpsc::{self, Receiver, TryRecvError};
use std::thread;

const SCROLLBACK_LINES: usize = 500;
const FULL_PATH: &str = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";

#[derive(Debug)]
pub enum TerminalEvent {
    Output(Vec<u8>),
    Closed,
}

/// A real process running on a PTY. Owns the child and drops it safely.
pub struct TerminalSession {
    master: Option<Box<dyn MasterPty + Send>>,
    writer: Option<Box<dyn Write + Send>>,
    child: Box<dyn Child + Send + Sync>,
    rx: Receiver<TerminalEvent>,
    rows: u16,
    cols: u16,
    exited: bool,
}

impl TerminalSession {
    pub fn spawn_shell(rows: u16, cols: u16, target_user: Option<&str>) -> Result<Self, String> {
        let cmd = shell_command_builder(target_user)?;
        Self::spawn_command(cmd, rows, cols)
    }

    pub fn spawn_command(cmd: CommandBuilder, rows: u16, cols: u16) -> Result<Self, String> {
        let rows = rows.max(1);
        let cols = cols.max(1);
        let pty_system = native_pty_system();
        let pair = pty_system
            .openpty(PtySize {
                rows,
                cols,
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| format!("cannot open pseudo-terminal: {e}"))?;
        let child = pair
            .slave
            .spawn_command(cmd)
            .map_err(|e| format!("cannot start shell in pseudo-terminal: {e}"))?;
        let writer = pair
            .master
            .take_writer()
            .map_err(|e| format!("cannot take terminal writer: {e}"))?;
        let reader = pair
            .master
            .try_clone_reader()
            .map_err(|e| format!("cannot clone terminal reader: {e}"))?;
        drop(pair.slave);
        let master = pair.master;

        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            let mut reader = reader;
            let mut buf = [0u8; 8192];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => {
                        if tx.send(TerminalEvent::Output(buf[..n].to_vec())).is_err() {
                            break;
                        }
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                    Err(_) => break,
                }
            }
            let _ = tx.send(TerminalEvent::Closed);
        });

        Ok(TerminalSession {
            master: Some(master),
            writer: Some(writer),
            child,
            rx,
            rows,
            cols,
            exited: false,
        })
    }

    pub fn rows(&self) -> u16 {
        self.rows
    }

    pub fn cols(&self) -> u16 {
        self.cols
    }

    pub fn resize(&mut self, rows: u16, cols: u16) -> Result<(), String> {
        let rows = rows.max(1);
        let cols = cols.max(1);
        if rows == self.rows && cols == self.cols {
            return Ok(());
        }
        if let Some(master) = self.master.as_ref() {
            master
                .resize(PtySize {
                    rows,
                    cols,
                    pixel_width: 0,
                    pixel_height: 0,
                })
                .map_err(|e| format!("cannot resize terminal: {e}"))?;
        }
        self.rows = rows;
        self.cols = cols;
        Ok(())
    }

    pub fn write(&mut self, bytes: &[u8]) -> Result<(), String> {
        let writer = self
            .writer
            .as_mut()
            .ok_or_else(|| "terminal input is closed".to_string())?;
        writer
            .write_all(bytes)
            .and_then(|_| writer.flush())
            .map_err(|e| format!("cannot write to terminal: {e}"))
    }

    pub fn try_recv(&self) -> Result<TerminalEvent, TryRecvError> {
        self.rx.try_recv()
    }

    /// Close the terminal session safely: ask Bash to exit normally so it can
    /// hang up its jobs, then terminate/reap it if it does not stop promptly.
    pub fn close(&mut self) {
        if !self.exited {
            if let Ok(Some(_)) = self.child.try_wait() {
                self.exited = true;
            }
        }
        if !self.exited {
            if let Some(writer) = self.writer.as_mut() {
                let _ = writer.write_all(b"exit\r");
                let _ = writer.flush();
            }
            for _ in 0..20 {
                if let Ok(Some(_)) = self.child.try_wait() {
                    self.exited = true;
                    break;
                }
                thread::sleep(std::time::Duration::from_millis(50));
            }
        }
        if !self.exited {
            if let Some(pid) = self.child.process_id() {
                let pid = pid as libc::pid_t;
                unsafe {
                    // Hang up the shell/session where safe, then make sure the
                    // direct child is gone so no zombie or runaway shell stays.
                    libc::kill(pid, libc::SIGHUP);
                    if libc::getpgid(pid) == pid && libc::getsid(pid) == pid {
                        libc::kill(-pid, libc::SIGHUP);
                    }
                }
            }
            let _ = self.child.kill();
            let _ = self.child.wait();
            self.exited = true;
        }
        self.writer.take();
        self.master.take();
    }
}

impl Drop for TerminalSession {
    fn drop(&mut self) {
        if !self.exited {
            if let Ok(None) = self.child.try_wait() {
                let _ = self.child.kill();
                let _ = self.child.wait();
            }
            self.exited = true;
        }
    }
}

fn shell_command_builder(target_user: Option<&str>) -> Result<CommandBuilder, String> {
    let is_root = unsafe { libc::geteuid() } == 0;
    let drop_entry = if is_root {
        target_user.and_then(|user| {
            std::fs::read_to_string("/etc/passwd")
                .ok()
                .and_then(|text| parse_passwd_entry(&text, user))
        })
    } else {
        None
    };

    let mut cmd;
    if let Some(entry) = drop_entry {
        let setpriv = ["/usr/bin/setpriv", "/bin/setpriv"]
            .iter()
            .find(|path| Path::new(path).exists())
            .copied()
            .ok_or_else(|| "setpriv (util-linux) is required to drop privileges for the terminal".to_string())?;
        cmd = CommandBuilder::new(setpriv);
        cmd.arg("--reuid");
        cmd.arg(entry.uid.to_string());
        cmd.arg("--regid");
        cmd.arg(entry.gid.to_string());
        cmd.arg("--init-groups");
        cmd.arg("--");
        cmd.arg("/bin/bash");
        cmd.arg("-l");
        cmd.env("HOME", entry.home.as_str());
        cmd.env("USER", entry.name.as_str());
        cmd.env("LOGNAME", entry.name.as_str());
        cmd.env("PWD", entry.home.as_str());
        cmd.cwd(entry.home.as_str());
        cmd.env_remove("SUDO_USER");
        cmd.env_remove("SUDO_UID");
        cmd.env_remove("SUDO_GID");
    } else {
        cmd = CommandBuilder::new("/bin/bash");
        cmd.arg("-l");
    }
    cmd.env("SHELL", "/bin/bash");
    cmd.env("TERM", "xterm-256color");
    cmd.env("PATH", FULL_PATH);
    cmd.env("ASTRA_SHELL_SESSION", "1");
    Ok(cmd)
}

/// The embedded terminal state: PTY session plus parsed screen.
pub struct EmbeddedTerminal {
    session: TerminalSession,
    parser: vt100::Parser,
    rows: u16,
    cols: u16,
    scroll_offset: usize,
    closed: bool,
}

impl EmbeddedTerminal {
    pub fn new(rows: u16, cols: u16, target_user: Option<&str>) -> Result<Self, String> {
        let rows = rows.max(1);
        let cols = cols.max(1);
        let session = TerminalSession::spawn_shell(rows, cols, target_user)?;
        Ok(Self::from_session(session, rows, cols))
    }

    pub fn from_session(session: TerminalSession, rows: u16, cols: u16) -> Self {
        EmbeddedTerminal {
            session,
            parser: vt100::Parser::new(rows, cols, SCROLLBACK_LINES),
            rows,
            cols,
            scroll_offset: 0,
            closed: false,
        }
    }

    pub fn spawn_command(cmd: CommandBuilder, rows: u16, cols: u16) -> Result<Self, String> {
        let rows = rows.max(1);
        let cols = cols.max(1);
        let session = TerminalSession::spawn_command(cmd, rows, cols)?;
        Ok(Self::from_session(session, rows, cols))
    }

    pub fn rows(&self) -> u16 {
        self.rows
    }

    pub fn cols(&self) -> u16 {
        self.cols
    }

    pub fn is_closed(&self) -> bool {
        self.closed
    }

    /// Drain pending PTY output into the terminal parser. Returns true once
    /// the session has closed.
    pub fn drain(&mut self) -> bool {
        let mut closed = self.closed;
        loop {
            match self.session.try_recv() {
                Ok(TerminalEvent::Output(bytes)) => self.parser.process(&bytes),
                Ok(TerminalEvent::Closed) => closed = true,
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => {
                    closed = true;
                    break;
                }
            }
        }
        self.closed = closed;
        closed
    }

    pub fn resize(&mut self, rows: u16, cols: u16) -> Result<(), String> {
        let rows = rows.max(1);
        let cols = cols.max(1);
        if rows == self.rows && cols == self.cols {
            return Ok(());
        }
        self.session.resize(rows, cols)?;
        self.parser.set_size(rows, cols);
        self.rows = rows;
        self.cols = cols;
        self.scroll_offset = 0;
        self.parser.set_scrollback(0);
        Ok(())
    }

    pub fn send_key(&mut self, key: &KeyEvent) -> Result<(), String> {
        if key.kind == KeyEventKind::Release {
            return Ok(());
        }
        let application_cursor = self.parser.screen().application_cursor();
        let bytes = encode_key(key, application_cursor);
        if !bytes.is_empty() {
            self.scroll_offset = 0;
            self.parser.set_scrollback(0);
            self.session.write(&bytes)?;
        }
        Ok(())
    }

    pub fn write_bytes(&mut self, bytes: &[u8]) -> Result<(), String> {
        self.session.write(bytes)
    }

    pub fn scroll(&mut self, delta: isize) {
        let new_offset = (self.scroll_offset as isize + delta).clamp(0, SCROLLBACK_LINES as isize) as usize;
        self.scroll_offset = new_offset;
        self.parser.set_scrollback(self.scroll_offset);
    }

    pub fn scroll_offset(&self) -> usize {
        self.scroll_offset
    }

    pub fn close(&mut self) {
        self.session.close();
    }

    pub fn screen_text(&self) -> String {
        self.parser.screen().contents()
    }

    pub fn render_lines(&self) -> Vec<Line<'static>> {
        let screen = self.parser.screen();
        let (rows, cols) = screen.size();
        let cursor = screen.cursor_position();
        let show_cursor = !screen.hide_cursor() && self.scroll_offset == 0;
        let mut lines = Vec::with_capacity(rows as usize);
        for row in 0..rows {
            let mut spans: Vec<Span<'static>> = Vec::new();
            let mut run_text = String::new();
            let mut run_style: Option<Style> = None;
            for col in 0..cols {
                let mut style = Style::default();
                let mut symbol = " ".to_string();
                if let Some(cell) = screen.cell(row, col) {
                    if cell.is_wide_continuation() {
                        symbol.clear();
                    } else if cell.has_contents() {
                        symbol = cell.contents();
                    }
                    style = cell_style(cell);
                }
                if show_cursor && cursor.0 == row && cursor.1 == col {
                    style = style.add_modifier(Modifier::REVERSED);
                }
                if run_style == Some(style.clone()) {
                    run_text.push_str(&symbol);
                } else {
                    if let Some(prev) = run_style {
                        if !run_text.is_empty() {
                            spans.push(Span::styled(std::mem::take(&mut run_text), prev));
                        }
                    }
                    run_style = Some(style);
                    run_text = symbol;
                }
            }
            if let Some(prev) = run_style {
                if !run_text.is_empty() {
                    spans.push(Span::styled(run_text, prev));
                }
            }
            lines.push(Line::from(spans));
        }
        lines
    }
}

/// Poll the terminal screen until `needle` appears or the timeout expires.
fn wait_for_screen_text(term: &mut EmbeddedTerminal, needle: &str, timeout: std::time::Duration) -> bool {
    let deadline = std::time::Instant::now() + timeout;
    while std::time::Instant::now() < deadline {
        term.drain();
        if term.screen_text().contains(needle) {
            return true;
        }
        thread::sleep(std::time::Duration::from_millis(10));
    }
    term.drain();
    term.screen_text().contains(needle)
}

/// Measure real embedded-terminal startup and command round-trip latency by
/// spawning Bash on a PTY and exchanging real output. Used by astra-bench.
pub fn benchmark_terminal() -> Result<(u128, u128), String> {
    if !Path::new("/bin/bash").exists() {
        return Err("/bin/bash is missing".to_string());
    }
    let mut cmd = CommandBuilder::new("/bin/bash");
    cmd.args(["--noprofile", "--norc", "-i"]);
    cmd.env("TERM", "xterm-256color");
    cmd.env("PATH", FULL_PATH);
    let start = std::time::Instant::now();
    let mut term = EmbeddedTerminal::spawn_command(cmd, 24, 80)?;
    // Use a printf format so the echoed input line does not itself contain the
    // marker; only real shell output matches.
    term.write_bytes(b"printf 'ASTRA-TERM-%s\\n' READY\r")?;
    if !wait_for_screen_text(&mut term, "ASTRA-TERM-READY", std::time::Duration::from_secs(15)) {
        return Err("terminal shell did not become ready within 15s".to_string());
    }
    let spawn_ready_ms = start.elapsed().as_millis();
    let roundtrip_start = std::time::Instant::now();
    term.write_bytes(b"printf 'ASTRA-TERM-OK-%s\\n' 42\r")?;
    if !wait_for_screen_text(&mut term, "ASTRA-TERM-OK-42", std::time::Duration::from_secs(15)) {
        return Err("terminal command round-trip timed out".to_string());
    }
    let roundtrip_ms = roundtrip_start.elapsed().as_millis();
    let _ = term.write_bytes(b"exit\r");
    term.close();
    Ok((spawn_ready_ms, roundtrip_ms))
}

fn cell_style(cell: &vt100::Cell) -> Style {
    let mut style = Style::default()
        .fg(map_color(cell.fgcolor()))
        .bg(map_color(cell.bgcolor()));
    if cell.bold() {
        style = style.add_modifier(Modifier::BOLD);
    }
    if cell.italic() {
        style = style.add_modifier(Modifier::ITALIC);
    }
    if cell.underline() {
        style = style.add_modifier(Modifier::UNDERLINED);
    }
    if cell.inverse() {
        style = style.add_modifier(Modifier::REVERSED);
    }
    style
}

fn ansi16(index: u8) -> Color {
    match index {
        0 => Color::Black,
        1 => Color::Red,
        2 => Color::Green,
        3 => Color::Yellow,
        4 => Color::Blue,
        5 => Color::Magenta,
        6 => Color::Cyan,
        7 => Color::Gray,
        8 => Color::DarkGray,
        9 => Color::LightRed,
        10 => Color::LightGreen,
        11 => Color::LightYellow,
        12 => Color::LightBlue,
        13 => Color::LightMagenta,
        14 => Color::LightCyan,
        _ => Color::White,
    }
}

fn rgb_to_ansi16(r: u8, g: u8, b: u8) -> Color {
    let hi_r = r >= 128;
    let hi_g = g >= 128;
    let hi_b = b >= 128;
    let bright = r >= 200 || g >= 200 || b >= 200;
    match (hi_r, hi_g, hi_b) {
        (false, false, false) => {
            if r.max(g).max(b) >= 64 {
                Color::DarkGray
            } else {
                Color::Black
            }
        }
        (true, false, false) => {
            if bright {
                Color::LightRed
            } else {
                Color::Red
            }
        }
        (false, true, false) => {
            if bright {
                Color::LightGreen
            } else {
                Color::Green
            }
        }
        (false, false, true) => {
            if bright {
                Color::LightBlue
            } else {
                Color::Blue
            }
        }
        (true, true, false) => {
            if bright {
                Color::LightYellow
            } else {
                Color::Yellow
            }
        }
        (true, false, true) => {
            if bright {
                Color::LightMagenta
            } else {
                Color::Magenta
            }
        }
        (false, true, true) => {
            if bright {
                Color::LightCyan
            } else {
                Color::Cyan
            }
        }
        (true, true, true) => {
            if r.min(g).min(b) >= 200 {
                Color::White
            } else {
                Color::Gray
            }
        }
    }
}

/// Map a vt100 colour to the 16 ANSI colours used by the Linux console.
pub fn map_color(color: vt100::Color) -> Color {
    match color {
        vt100::Color::Default => Color::Reset,
        vt100::Color::Idx(index) => match index {
            0..=15 => ansi16(index),
            16..=231 => {
                let i = index - 16;
                let levels = [0u8, 95, 135, 175, 215, 255];
                let r = levels[(i / 36) as usize];
                let g = levels[((i / 6) % 6) as usize];
                let b = levels[(i % 6) as usize];
                rgb_to_ansi16(r, g, b)
            }
            232..=255 => {
                let v = 8u16 + (index as u16 - 232) * 10;
                let v = v.min(255) as u8;
                if v < 64 {
                    Color::Black
                } else if v < 128 {
                    Color::DarkGray
                } else if v < 210 {
                    Color::Gray
                } else {
                    Color::White
                }
            }
        },
        vt100::Color::Rgb(r, g, b) => rgb_to_ansi16(r, g, b),
    }
}

/// Encode a crossterm key event into the byte sequence a terminal program
/// expects on its PTY.
pub fn encode_key(key: &KeyEvent, application_cursor: bool) -> Vec<u8> {
    let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
    let alt = key.modifiers.contains(KeyModifiers::ALT);
    let mut prefix: Vec<u8> = Vec::new();
    if alt {
        prefix.push(0x1b);
    }
    let control_byte = |c: char| -> Option<u8> {
        match c.to_ascii_lowercase() {
            'a'..='z' => Some((c.to_ascii_lowercase() as u8) & 0x1f),
            '@' | ' ' => Some(0),
            '[' => Some(0x1b),
            '\\' => Some(0x1c),
            ']' => Some(0x1d),
            '^' => Some(0x1e),
            '_' => Some(0x1f),
            '?' => Some(0x7f),
            _ => None,
        }
    };
    let seq: Vec<u8> = match key.code {
        KeyCode::Char(' ') if ctrl => vec![0],
        KeyCode::Char(c) if ctrl => {
            if let Some(byte) = control_byte(c) {
                vec![byte]
            } else {
                let mut buf = [0u8; 4];
                c.encode_utf8(&mut buf).as_bytes().to_vec()
            }
        }
        KeyCode::Char(c) => {
            let mut buf = [0u8; 4];
            c.encode_utf8(&mut buf).as_bytes().to_vec()
        }
        KeyCode::Enter => vec![b'\r'],
        KeyCode::Tab => vec![b'\t'],
        KeyCode::BackTab => b"\x1b[Z".to_vec(),
        KeyCode::Backspace => vec![0x7f],
        KeyCode::Esc => vec![0x1b],
        KeyCode::Up => {
            if application_cursor {
                b"\x1bOA".to_vec()
            } else {
                b"\x1b[A".to_vec()
            }
        }
        KeyCode::Down => {
            if application_cursor {
                b"\x1bOB".to_vec()
            } else {
                b"\x1b[B".to_vec()
            }
        }
        KeyCode::Right => {
            if application_cursor {
                b"\x1bOC".to_vec()
            } else {
                b"\x1b[C".to_vec()
            }
        }
        KeyCode::Left => {
            if application_cursor {
                b"\x1bOD".to_vec()
            } else {
                b"\x1b[D".to_vec()
            }
        }
        KeyCode::Home => b"\x1b[H".to_vec(),
        KeyCode::End => b"\x1b[F".to_vec(),
        KeyCode::PageUp => b"\x1b[5~".to_vec(),
        KeyCode::PageDown => b"\x1b[6~".to_vec(),
        KeyCode::Insert => b"\x1b[2~".to_vec(),
        KeyCode::Delete => b"\x1b[3~".to_vec(),
        KeyCode::F(1) => b"\x1bOP".to_vec(),
        KeyCode::F(2) => b"\x1bOQ".to_vec(),
        KeyCode::F(3) => b"\x1bOR".to_vec(),
        KeyCode::F(4) => b"\x1bOS".to_vec(),
        KeyCode::F(5) => b"\x1b[15~".to_vec(),
        KeyCode::F(6) => b"\x1b[17~".to_vec(),
        KeyCode::F(7) => b"\x1b[18~".to_vec(),
        KeyCode::F(8) => b"\x1b[19~".to_vec(),
        KeyCode::F(9) => b"\x1b[20~".to_vec(),
        KeyCode::F(10) => b"\x1b[21~".to_vec(),
        KeyCode::F(11) => b"\x1b[23~".to_vec(),
        KeyCode::F(12) => b"\x1b[24~".to_vec(),
        _ => Vec::new(),
    };
    if prefix.is_empty() {
        seq
    } else if seq.is_empty() {
        prefix
    } else {
        let mut out = prefix;
        out.extend(seq);
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crossterm::event::{KeyEvent, KeyModifiers};
    use std::time::Duration;

    fn key(code: KeyCode, mods: KeyModifiers) -> KeyEvent {
        KeyEvent::new(code, mods)
    }

    #[test]
    fn key_encoding_maps_control_and_navigation_keys() {
        let none = KeyModifiers::NONE;
        assert_eq!(encode_key(&key(KeyCode::Char('c'), KeyModifiers::CONTROL), false), vec![3]);
        assert_eq!(encode_key(&key(KeyCode::Char('C'), KeyModifiers::CONTROL), false), vec![3]);
        assert_eq!(encode_key(&key(KeyCode::Char('d'), KeyModifiers::CONTROL), false), vec![4]);
        assert_eq!(encode_key(&key(KeyCode::Char('a'), KeyModifiers::ALT), false), vec![0x1b, b'a']);
        assert_eq!(encode_key(&key(KeyCode::Enter, none), false), vec![b'\r']);
        assert_eq!(encode_key(&key(KeyCode::Backspace, none), false), vec![0x7f]);
        assert_eq!(encode_key(&key(KeyCode::Up, none), false), b"\x1b[A".to_vec());
        assert_eq!(encode_key(&key(KeyCode::Up, none), true), b"\x1bOA".to_vec());
        assert_eq!(encode_key(&key(KeyCode::PageUp, none), false), b"\x1b[5~".to_vec());
        assert_eq!(encode_key(&key(KeyCode::F(10), none), false), b"\x1b[21~".to_vec());
        assert_eq!(encode_key(&key(KeyCode::Char('x'), none), false), b"x".to_vec());
    }

    #[test]
    fn colors_map_to_the_16_ansi_palette() {
        assert_eq!(map_color(vt100::Color::Default), Color::Reset);
        assert_eq!(map_color(vt100::Color::Idx(1)), Color::Red);
        assert_eq!(map_color(vt100::Color::Idx(9)), Color::LightRed);
        assert_eq!(map_color(vt100::Color::Idx(196)), Color::LightRed);
        assert_eq!(map_color(vt100::Color::Idx(21)), Color::LightBlue);
        assert_eq!(map_color(vt100::Color::Idx(244)), Color::Gray);
        assert_eq!(map_color(vt100::Color::Rgb(10, 200, 20)), Color::LightGreen);
    }

    fn wait_for_text(term: &mut EmbeddedTerminal, needle: &str, timeout: Duration) -> bool {
        super::wait_for_screen_text(term, needle, timeout)
    }

    #[test]
    fn terminal_benchmark_measures_real_pty_roundtrip() {
        if !Path::new("/bin/bash").exists() {
            return;
        }
        let (spawn_ms, roundtrip_ms) = benchmark_terminal().expect("terminal benchmark");
        assert!(spawn_ms < 15_000, "terminal startup too slow: {spawn_ms} ms");
        assert!(roundtrip_ms < 15_000, "terminal round-trip too slow: {roundtrip_ms} ms");
    }

    #[test]
    fn close_terminates_shell_with_foreground_job_and_reaps_child() {
        if !Path::new("/bin/bash").exists() {
            return;
        }
        let mut cmd = CommandBuilder::new("/bin/bash");
        cmd.args(["--noprofile", "--norc", "-i"]);
        cmd.env("TERM", "xterm-256color");
        cmd.env("PATH", FULL_PATH);
        let mut session = TerminalSession::spawn_command(cmd, 12, 40).expect("spawn shell");
        let pid = session.child.process_id().expect("shell pid");
        session.write(b"sleep 30\r").expect("write foreground job");
        thread::sleep(Duration::from_millis(400));
        let started = std::time::Instant::now();
        session.close();
        assert!(session.exited, "session was not marked exited");
        assert!(started.elapsed() < Duration::from_secs(6), "close() took too long");
        let alive = unsafe { libc::kill(pid as libc::pid_t, 0) };
        assert_ne!(alive, 0, "shell process {pid} was not reaped after close()");
    }

    #[test]
    fn pty_runs_bash_resizes_and_handles_job_control() {
        if !Path::new("/bin/bash").exists() {
            return;
        }
        let mut cmd = CommandBuilder::new("/bin/bash");
        cmd.args(["--noprofile", "--norc", "-i"]);
        cmd.env("TERM", "xterm-256color");
        cmd.env("PS1", "astra-test$ ");
        cmd.env("PATH", FULL_PATH);
        let mut term = match EmbeddedTerminal::spawn_command(cmd, 12, 40) {
            Ok(t) => t,
            Err(e) => panic!("could not spawn PTY test shell: {e}"),
        };
        // Bash buffers PTY input if it is still starting; send a probe rather
        // than depending on a specific prompt string.
        let _ = wait_for_text(&mut term, "astra-test$", Duration::from_millis(800));
        term.write_bytes(b"printf 'PTY-READY\\n'\r").expect("write probe");
        assert!(wait_for_text(&mut term, "PTY-READY", Duration::from_secs(8)), "shell did not respond in PTY");
        term.write_bytes(b"stty size\r").expect("write stty");
        assert!(wait_for_text(&mut term, "12 40", Duration::from_secs(5)), "initial PTY size missing");

        term.resize(20, 90).expect("resize pty");
        term.write_bytes(b"stty size\r").expect("write stty after resize");
        assert!(wait_for_text(&mut term, "20 90", Duration::from_secs(5)), "resized PTY size missing");

        term.write_bytes(b"sleep 30 &\r").expect("write background job");
        assert!(wait_for_text(&mut term, "[1]", Duration::from_secs(5)), "background job id missing");
        term.write_bytes(b"jobs\r").expect("write jobs");
        assert!(wait_for_text(&mut term, "sleep 30", Duration::from_secs(5)), "jobs output missing");
        term.write_bytes(b"kill %1\r").expect("write kill");
        term.write_bytes(b"echo PTY-OK-$((6*7))\r").expect("write echo");
        assert!(wait_for_text(&mut term, "PTY-OK-42", Duration::from_secs(5)), "command output missing");

        term.write_bytes(b"exit\r").expect("write exit");
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline && !term.drain() {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(term.is_closed(), "shell session did not close on exit");
        term.close();
    }

    #[test]
    fn unexpected_child_exit_is_detected_and_output_drained() {
        if !Path::new("/bin/sh").exists() {
            return;
        }
        let mut cmd = CommandBuilder::new("/bin/sh");
        cmd.args(["-c", "printf 'TERM-EXIT-MARKER\\n'; exit 7"]);
        cmd.env("PATH", FULL_PATH);
        let mut term = EmbeddedTerminal::spawn_command(cmd, 12, 40).expect("spawn short command");
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline && !term.drain() {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(term.is_closed(), "terminal did not detect unexpected child exit");
        assert!(term.screen_text().contains("TERM-EXIT-MARKER"), "child output missing");
        term.close();
    }
}
