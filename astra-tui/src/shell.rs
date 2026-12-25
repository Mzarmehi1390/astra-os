//! Handing the real terminal to external interactive programs (Bash and the
//! installer). The TUI and the shell remain separate responsibilities: no
//! terminal emulation is performed here.
//!
//! Bash is started in a new foreground process group of the same session
//! (setpgid + tcsetpgrp), with the existing controlling terminal. That is the
//! same mechanism an interactive shell uses when launching a job, so Bash
//! job control (Ctrl+Z, fg, bg, Ctrl+C) works. When the Control Center runs
//! as root after a sudo launch, Bash drops back to the invoking account with
//! initgroups/setgid/setuid before exec.

use crossterm::cursor::{Hide, Show};
use crossterm::execute;
use crossterm::terminal::{disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen};
use ratatui::backend::CrosstermBackend;
use ratatui::Terminal;
use std::ffi::CString;
use std::io::{self, Stdout, Write};
use std::os::unix::process::CommandExt;
use std::process::Command;

type TuiTerminal = Terminal<CrosstermBackend<Stdout>>;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PasswdEntry {
    pub name: String,
    pub uid: u32,
    pub gid: u32,
    pub home: String,
}

/// Parse one account from /etc/passwd-style text.
pub fn parse_passwd_entry(text: &str, user: &str) -> Option<PasswdEntry> {
    for line in text.lines() {
        let fields: Vec<&str> = line.split(':').collect();
        if fields.len() >= 7 && fields[0] == user {
            return Some(PasswdEntry {
                name: fields[0].to_string(),
                uid: fields[2].parse().ok()?,
                gid: fields[3].parse().ok()?,
                home: if fields[5].is_empty() { "/".to_string() } else { fields[5].to_string() },
            });
        }
    }
    None
}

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

fn shell_command(target_user: Option<&str>) -> io::Result<Command> {
    let mut cmd = Command::new("/bin/bash");
    cmd.arg("-l");
    cmd.env("ASTRA_SHELL_SESSION", "1");
    cmd.env("SHELL", "/bin/bash");
    cmd.env("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");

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

    if let Some(entry) = drop_entry {
        cmd.env("HOME", &entry.home);
        cmd.env("USER", &entry.name);
        cmd.env("LOGNAME", &entry.name);
        cmd.current_dir(&entry.home);
        let user_c = CString::new(entry.name.clone())
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid account name"))?;
        let uid = entry.uid;
        let gid = entry.gid;
        unsafe {
            cmd.pre_exec(move || {
                // A new process group in the current session; the parent makes
                // it the terminal's foreground group immediately after fork.
                if libc::setpgid(0, 0) != 0 {
                    return Err(io::Error::last_os_error());
                }
                // exec preserves ignored dispositions; restore normal signals.
                libc::signal(libc::SIGTTOU, libc::SIG_DFL);
                libc::signal(libc::SIGTTIN, libc::SIG_DFL);
                libc::signal(libc::SIGINT, libc::SIG_DFL);
                libc::signal(libc::SIGQUIT, libc::SIG_DFL);
                if libc::initgroups(user_c.as_ptr(), gid) != 0 {
                    return Err(io::Error::last_os_error());
                }
                if libc::setgid(gid) != 0 {
                    return Err(io::Error::last_os_error());
                }
                if libc::setuid(uid) != 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
    } else {
        unsafe {
            cmd.pre_exec(|| {
                if libc::setpgid(0, 0) != 0 {
                    return Err(io::Error::last_os_error());
                }
                libc::signal(libc::SIGTTOU, libc::SIG_DFL);
                libc::signal(libc::SIGTTIN, libc::SIG_DFL);
                libc::signal(libc::SIGINT, libc::SIG_DFL);
                libc::signal(libc::SIGQUIT, libc::SIG_DFL);
                Ok(())
            });
        }
    }
    Ok(cmd)
}

fn run_shell_child(target_user: Option<&str>) -> io::Result<i32> {
    let parent_pgrp = unsafe { libc::getpgrp() };
    // While Bash (and its jobs) own the foreground process group, the TUI is
    // in a background group. Ignore SIGTTOU so tcsetpgrp to restore the TUI
    // does not stop it. The child resets its own signal dispositions.
    let saved_ttou = unsafe { libc::signal(libc::SIGTTOU, libc::SIG_IGN) };
    let result = (|| -> io::Result<i32> {
        let mut cmd = shell_command(target_user)?;
        let mut child = cmd.spawn()?;
        let child_pid = child.id() as libc::pid_t;
        unsafe {
            // Both parent and child call setpgid (before and after exec
            // respectively) to close the race; then make the child's group
            // the terminal's foreground process group.
            let _ = libc::setpgid(child_pid, child_pid);
            let _ = libc::tcsetpgrp(0, child_pid);
        }
        let status = child.wait();
        unsafe {
            let _ = libc::tcsetpgrp(0, parent_pgrp);
        }
        status.map(|s| s.code().unwrap_or(0))
    })();
    if result.is_err() {
        unsafe {
            let _ = libc::tcsetpgrp(0, parent_pgrp);
        }
    }
    unsafe {
        libc::signal(libc::SIGTTOU, saved_ttou);
    }
    result
}

/// Run an interactive login shell on the real console, then rebuild the TUI.
pub fn run_shell(terminal: &mut TuiTerminal, target_user: Option<&str>) -> io::Result<i32> {
    suspend_terminal(terminal)?;
    println!("Astra OS — interactive Bash. Type 'exit' or press Ctrl+D to return to the Control Center.\r");
    let _ = io::stdout().flush();

    let result = run_shell_child(target_user);

    resume_terminal(terminal)?;
    result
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
    fn shell_command_uses_real_bash() {
        let cmd = shell_command(None).unwrap();
        assert_eq!(cmd.get_program(), "/bin/bash");
        let args: Vec<String> = cmd.get_args().map(|a| a.to_string_lossy().into_owned()).collect();
        assert_eq!(args, vec!["-l".to_string()]);
    }

    #[test]
    fn passwd_entry_is_parsed() {
        let text = "root:x:0:0:root:/root:/bin/bash\nastra:x:1000:1000:Astra User,,,:/home/astra:/bin/bash\n";
        let entry = parse_passwd_entry(text, "astra").unwrap();
        assert_eq!(entry.uid, 1000);
        assert_eq!(entry.gid, 1000);
        assert_eq!(entry.home, "/home/astra");
        assert!(parse_passwd_entry(text, "missing").is_none());
        assert!(parse_passwd_entry("broken:x:notanumber:0::/home/x:/bin/sh", "broken").is_none());
    }
}
