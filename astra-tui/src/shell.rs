//! Handing the real terminal to external interactive programs (Bash and the
//! installer). The TUI and the shell remain separate responsibilities: no
//! terminal emulation is performed here.

use crossterm::cursor::{Hide, Show};
use crossterm::execute;
use crossterm::terminal::{disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen};
use ratatui::backend::CrosstermBackend;
use ratatui::Terminal;
use std::io::{self, Stdout, Write};
use std::os::unix::process::CommandExt;
use std::process::Command;

type TuiTerminal = Terminal<CrosstermBackend<Stdout>>;

fn suspend_terminal(terminal: &mut TuiTerminal) -> io::Result<()> {
    disable_raw_mode()?;
    let mut out = io::stdout();
    execute!(out, LeaveAlternateScreen, Show)?;
    out.flush()?;
    let _ = terminal;
    Ok(())
}

fn resume_terminal(terminal: &mut TuiTerminal) -> io::Result<()> {
    enable_raw_mode()?;
    let mut out = io::stdout();
    execute!(out, EnterAlternateScreen, Hide)?;
    out.flush()?;
    terminal.clear()?;
    Ok(())
}

/// Give the child its own session and controlling terminal so interactive
/// Bash job control (Ctrl+Z, fg, bg, Ctrl+C) works normally.
fn attach_controlling_terminal(cmd: &mut Command) {
    unsafe {
        cmd.pre_exec(|| {
            if libc::setsid() < 0 {
                // Already a session leader is still usable; other errors are
                // left for the exec itself to report.
            }
            let _ = libc::ioctl(0, libc::TIOCSCTTY as libc::c_ulong, 0);
            Ok(())
        });
    }
}

fn shell_command(target_user: Option<&str>) -> Command {
    let mut cmd = match target_user {
        Some(user) => {
            let mut c = Command::new("/usr/sbin/runuser");
            c.arg("-l").arg(user);
            c
        }
        None => {
            let mut c = Command::new("/bin/bash");
            c.arg("-l");
            c.env("ASTRA_SHELL_SESSION", "1");
            c
        }
    };
    attach_controlling_terminal(&mut cmd);
    cmd
}

/// Run an interactive login shell on the real console, then rebuild the TUI.
pub fn run_shell(terminal: &mut TuiTerminal, target_user: Option<&str>) -> io::Result<i32> {
    suspend_terminal(terminal)?;
    println!("Astra OS — interactive Bash. Type 'exit' or press Ctrl+D to return to the Control Center.\r");
    let _ = io::stdout().flush();

    let mut cmd = shell_command(target_user);
    let status = cmd.status();

    resume_terminal(terminal)?;
    status.map(|s| s.code().unwrap_or(0))
}

/// Suspend the TUI and run the text-mode installer, then rebuild the TUI.
pub fn run_installer(terminal: &mut TuiTerminal) -> io::Result<i32> {
    suspend_terminal(terminal)?;
    println!("Starting the Astra OS Installer. Follow the on-screen prompts; choose Cancel to return.\r");
    let _ = io::stdout().flush();

    let status = Command::new("/usr/bin/astra-installer").status();

    resume_terminal(terminal)?;
    status.map(|s| s.code().unwrap_or(0))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shell_command_uses_bash_for_current_user() {
        let cmd = shell_command(None);
        assert_eq!(cmd.get_program(), "/bin/bash");
    }

    #[test]
    fn shell_command_uses_runuser_for_target_user() {
        let cmd = shell_command(Some("astra"));
        assert_eq!(cmd.get_program(), "/usr/sbin/runuser");
    }
}
