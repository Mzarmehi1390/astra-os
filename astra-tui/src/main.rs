//! astra-tui — Astra OS Control Center.

mod app;
mod jobs;
mod model;
mod shell;
mod system;
mod terminal;
mod ui;
mod views;

use app::{App, Module, StatusKind};
use crossterm::cursor::{Hide, Show};
use crossterm::event::{self, Event, KeyEventKind};
use crossterm::execute;
use crossterm::terminal::{disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen};
use ratatui::backend::CrosstermBackend;
use ratatui::Terminal;
use std::io::{self, IsTerminal, Write};
use std::time::Duration;

const VERSION: &str = env!("CARGO_PKG_VERSION");

fn print_help() {
    println!(
        "astra-tui {VERSION} — Astra OS Control Center

Usage: astra-tui [OPTION]

Without options, starts the interactive, keyboard-driven Control Center on
the current terminal. System changes require root (or passwordless sudo via
membership in the astra-tui group).

Options:
  -V, --version      Print the version and exit
      --check        Verify the binary runs and exit
      --selftest-ui  Render every module on an in-memory terminal and exit
      --benchmark-terminal
                     Measure embedded PTY terminal startup/interaction and exit
  -h, --help         Show this help

Inside the Control Center press F1 for the keyboard reference.
"
    );
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("-V") | Some("--version") => {
            println!("astra-tui {VERSION}");
            return;
        }
        Some("--check") => {
            println!("astra-tui {VERSION} ok");
            return;
        }
        Some("--selftest-ui") => match ui::selftest_render() {
            Ok(()) => return,
            Err(e) => {
                eprintln!("TUI-SELFTEST: FAIL {e}");
                std::process::exit(1);
            }
        },
        Some("--benchmark-terminal") => match terminal::benchmark_terminal() {
            Ok((spawn_ready_ms, roundtrip_ms)) => {
                println!("ASTRA-TERM-BENCH: spawn_ready_ms={spawn_ready_ms} roundtrip_ms={roundtrip_ms}");
                return;
            }
            Err(e) => {
                eprintln!("ASTRA-TERM-BENCH: FAIL {e}");
                std::process::exit(1);
            }
        },
        Some("-h") | Some("--help") => {
            print_help();
            return;
        }
        Some(other) => {
            eprintln!("astra-tui: unknown option '{other}' (try --help)");
            std::process::exit(2);
        }
        None => {}
    }

    if let Err(e) = run() {
        eprintln!("astra-tui: {e}");
        std::process::exit(1);
    }
}

fn install_panic_hook() {
    let original = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let _ = disable_raw_mode();
        let mut out = io::stdout();
        let _ = execute!(out, LeaveAlternateScreen, Show);
        let _ = out.flush();
        original(info);
    }));
}

/// Some serial consoles and pseudo-terminals report a 0x0 window size. Give
/// them a sensible 80x24 default so the interface is usable instead of blank.
fn ensure_terminal_size() {
    match crossterm::terminal::size() {
        Ok((w, h)) if w > 0 && h > 0 => {}
        _ => unsafe {
            let ws = libc::winsize {
                ws_row: 24,
                ws_col: 80,
                ws_xpixel: 0,
                ws_ypixel: 0,
            };
            let _ = libc::ioctl(1, libc::TIOCSWINSZ, &ws);
        },
    }
}

fn run() -> io::Result<()> {
    if !io::stdout().is_terminal() || !io::stdin().is_terminal() {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "astra-tui needs an interactive terminal (try --help for non-interactive options)",
        ));
    }
    install_panic_hook();
    enable_raw_mode()?;
    let mut stdout = io::stdout();
    execute!(stdout, EnterAlternateScreen, Hide)?;
    stdout.flush()?;
    ensure_terminal_size();

    let backend = CrosstermBackend::new(stdout);
    let mut terminal = Terminal::new(backend)?;
    terminal.clear()?;

    let mut app = App::new();
    let result = event_loop(&mut terminal, &mut app);

    let _ = disable_raw_mode();
    let mut out = io::stdout();
    let _ = execute!(out, LeaveAlternateScreen, Show);
    let _ = out.flush();
    result
}

fn event_loop(
    terminal: &mut Terminal<CrosstermBackend<io::Stdout>>,
    app: &mut App,
) -> io::Result<()> {
    while !app.should_quit {
        terminal.draw(|frame| ui::render(frame, app))?;

        if app.take_shell_request() {
            let result = shell::run_shell(terminal, app.shell_target_user.as_deref());
            app.after_external_return("Bash shell");
            match result {
                Ok(0) => {}
                Ok(code) => app.set_status(format!("Shell exited with status {code}."), StatusKind::Info),
                Err(e) => app.set_status(format!("Could not start Bash: {e}"), StatusKind::Error),
            }
            continue;
        }

        if app.take_installer_request() {
            let result = shell::run_installer(terminal);
            app.after_external_return("Astra Installer");
            match result {
                Ok(0) => {}
                Ok(code) => app.set_status(format!("Installer exited with status {code}."), StatusKind::Info),
                Err(e) => app.set_status(format!("Could not start the installer: {e}"), StatusKind::Error),
            }
            continue;
        }

        let timeout = if app.terminal.is_some() {
            Duration::from_millis(25)
        } else if app.job.is_some() {
            Duration::from_millis(100)
        } else if app.module == Module::Overview {
            Duration::from_millis(500)
        } else {
            Duration::from_millis(1000)
        };

        if event::poll(timeout)? {
            match event::read()? {
                Event::Key(key) if key.kind == KeyEventKind::Press || key.kind == KeyEventKind::Repeat => {
                    app.handle_key(key)
                }
                Event::Resize(width, height) => app.handle_resize(width, height),
                _ => {}
            }
        }
        app.tick();
    }
    Ok(())
}
