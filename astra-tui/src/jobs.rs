//! Background command execution with streamed output for long-running
//! operations (APT, NetworkManager, systemd, maintenance tasks).

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

#[derive(Debug)]
pub enum JobEvent {
    Line(String),
    Finished(Result<i32, String>),
}

/// Cancellation handle for a running background job. Jobs run in their own
/// process group so cancellation terminates the command and all children.
#[derive(Clone, Debug)]
pub struct JobHandle {
    cancelled: Arc<AtomicBool>,
    finished: Arc<AtomicBool>,
    pid: Arc<AtomicI32>,
}

impl JobHandle {
    pub fn cancel(&self) {
        if self.cancelled.swap(true, Ordering::SeqCst) {
            return;
        }
        let pid = self.pid.load(Ordering::SeqCst);
        if pid > 0 {
            unsafe {
                libc::kill(-(pid as i32), libc::SIGTERM);
            }
        }
        let finished = Arc::clone(&self.finished);
        let pid_arc = Arc::clone(&self.pid);
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(2000));
            if !finished.load(Ordering::SeqCst) {
                let pid = pid_arc.load(Ordering::SeqCst);
                if pid > 0 {
                    unsafe {
                        libc::kill(-(pid as i32), libc::SIGKILL);
                    }
                }
            }
        });
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }

    #[cfg(test)]
    pub fn test_handle() -> Self {
        JobHandle {
            cancelled: Arc::new(AtomicBool::new(false)),
            finished: Arc::new(AtomicBool::new(true)),
            pid: Arc::new(AtomicI32::new(-1)),
        }
    }
}

#[derive(Clone, Debug)]
pub struct JobSpec {
    pub title: String,
    pub display: String,
    pub program: String,
    pub args: Vec<String>,
    pub privileged: bool,
    /// Optional data written to the process's stdin (for example chpasswd).
    pub stdin: Option<String>,
}

impl JobSpec {
    pub fn new(
        title: impl Into<String>,
        display: impl Into<String>,
        program: impl Into<String>,
        args: &[&str],
        privileged: bool,
    ) -> Self {
        JobSpec {
            title: title.into(),
            display: display.into(),
            program: program.into(),
            args: args.iter().map(|s| s.to_string()).collect(),
            privileged,
            stdin: None,
        }
    }

    pub fn with_stdin(mut self, data: impl Into<String>) -> Self {
        self.stdin = Some(data.into());
        self
    }
}

fn sudo_without_password() -> bool {
    Command::new("sudo")
        .args(["-n", "true"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

fn sanitize_line(raw: &str) -> String {
    raw.chars()
        .filter(|c| !c.is_control() || *c == '\t')
        .take(600)
        .collect::<String>()
        .trim_end()
        .to_string()
}

fn forward_lines<R: Read + Send + 'static>(reader: R, tx: Sender<JobEvent>) {
    let mut reader = BufReader::new(reader);
    let mut buf = Vec::new();
    loop {
        buf.clear();
        match reader.read_until(b'\n', &mut buf) {
            Ok(0) => break,
            Ok(_) => {
                let text = String::from_utf8_lossy(&buf);
                let line = sanitize_line(text.trim_end_matches(['\n', '\r']));
                if !line.is_empty() && tx.send(JobEvent::Line(line)).is_err() {
                    break;
                }
            }
            Err(_) => break,
        }
    }
}

/// Start a job in a worker thread. Returns a receiver for its events and a
/// cancellation handle, or an error if administrative privileges are required
/// but unavailable.
pub fn spawn_job(spec: JobSpec) -> Result<(Receiver<JobEvent>, JobHandle), String> {
    let is_root = unsafe { libc::geteuid() } == 0;
    if spec.privileged && !is_root && !sudo_without_password() {
        return Err(
            "Administrative privileges are required. Start astra-tui as root (sudo astra-tui) or as a member of the astra-tui group."
                .to_string(),
        );
    }

    let cancelled = Arc::new(AtomicBool::new(false));
    let finished = Arc::new(AtomicBool::new(false));
    let pid_arc = Arc::new(AtomicI32::new(-1));
    let handle = JobHandle {
        cancelled: Arc::clone(&cancelled),
        finished: Arc::clone(&finished),
        pid: Arc::clone(&pid_arc),
    };
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        let mut command = if spec.privileged && !is_root {
            let mut c = Command::new("sudo");
            c.arg("-n").arg("--").arg(&spec.program);
            c
        } else {
            Command::new(&spec.program)
        };
        command
            .args(&spec.args)
            .env("LC_ALL", "C")
            .env("DEBIAN_FRONTEND", "noninteractive")
            .stdin(if spec.stdin.is_some() { Stdio::piped() } else { Stdio::null() })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        unsafe {
            command.pre_exec(|| {
                libc::setpgid(0, 0);
                Ok(())
            });
        }

        let mut child = match command.spawn() {
            Ok(child) => child,
            Err(e) => {
                finished.store(true, Ordering::SeqCst);
                let _ = tx.send(JobEvent::Finished(Err(format!("cannot start {}: {e}", spec.program))));
                return;
            }
        };
        let child_pid = child.id() as i32;
        pid_arc.store(child_pid, Ordering::SeqCst);
        if cancelled.load(Ordering::SeqCst) {
            unsafe {
                libc::kill(-child_pid, libc::SIGTERM);
            }
        }

        if let Some(input) = spec.stdin.as_ref() {
            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(input.as_bytes());
                let _ = stdin.flush();
                // Dropping stdin closes the pipe so programs such as chpasswd
                // finish reading and exit.
            }
        }

        let mut readers = Vec::new();
        if let Some(stdout) = child.stdout.take() {
            let tx_out = tx.clone();
            readers.push(thread::spawn(move || forward_lines(stdout, tx_out)));
        }
        if let Some(stderr) = child.stderr.take() {
            let tx_err = tx.clone();
            readers.push(thread::spawn(move || forward_lines(stderr, tx_err)));
        }

        let result = match child.wait() {
            Ok(status) => {
                if cancelled.load(Ordering::SeqCst) {
                    Err("Cancelled by user.".to_string())
                } else {
                    let code = status.code();
                    if status.success() {
                        Ok(code.unwrap_or(0))
                    } else if let Some(c) = code {
                        let _ = tx.send(JobEvent::Line(format!("Command exited with status {c}.")));
                        Ok(c)
                    } else {
                        Err("Command was terminated by a signal.".to_string())
                    }
                }
            }
            Err(e) => Err(format!("failed waiting for {}: {e}", spec.program)),
        };
        finished.store(true, Ordering::SeqCst);

        for reader in readers {
            let _ = reader.join();
        }
        let _ = tx.send(JobEvent::Finished(result));
    });

    Ok((rx, handle))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitizer_strips_control_characters() {
        assert_eq!(sanitize_line("  hello\u{1b}[0m  \n"), "  hello[0m");
        assert_eq!(sanitize_line("plain\r"), "plain");
    }

    #[test]
    fn job_streams_output_and_exit_code() {
        let spec = JobSpec::new(
            "Echo test",
            "sh -c echo",
            "sh",
            &["-c", "echo ASTRA_JOB_LINE; echo err-line >&2; exit 3"],
            false,
        );
        let (rx, _handle) = spawn_job(spec).unwrap();
        let mut lines = Vec::new();
        let mut finished = None;
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline && finished.is_none() {
            match rx.recv_timeout(Duration::from_millis(200)) {
                Ok(JobEvent::Line(l)) => lines.push(l),
                Ok(JobEvent::Finished(r)) => finished = Some(r),
                Err(_) => {}
            }
        }
        assert!(lines.iter().any(|l| l == "ASTRA_JOB_LINE"), "lines: {lines:?}");
        assert!(lines.iter().any(|l| l == "err-line"), "lines: {lines:?}");
        assert_eq!(finished.unwrap().unwrap(), 3);
    }

    #[test]
    fn missing_program_is_reported() {
        let spec = JobSpec::new("Missing", "missing", "/no/such/program-astra", &[], false);
        let (rx, _handle) = spawn_job(spec).unwrap();
        let mut finished = None;
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline && finished.is_none() {
            if let Ok(JobEvent::Finished(r)) = rx.recv_timeout(Duration::from_millis(200)) {
                finished = Some(r);
            }
        }
        assert!(finished.unwrap().is_err());
    }

    #[test]
    fn job_cancel_terminates_process_group() {
        let spec = JobSpec::new("Cancel test", "sh -c sleep", "sh", &["-c", "sleep 30"], false);
        let (rx, handle) = spawn_job(spec).unwrap();
        thread::sleep(Duration::from_millis(150));
        handle.cancel();
        assert!(handle.is_cancelled());
        let mut finished = None;
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline && finished.is_none() {
            if let Ok(JobEvent::Finished(r)) = rx.recv_timeout(Duration::from_millis(100)) {
                finished = Some(r);
            }
        }
        let result = finished.expect("cancelled job did not finish promptly");
        assert!(result.as_ref().err().map(|e| e.contains("Cancelled")).unwrap_or(false), "result: {result:?}");
    }

    #[test]
    fn job_feeds_stdin_to_process() {
        let spec = JobSpec::new("Stdin test", "cat", "cat", &[], false).with_stdin("astra-secret\n");
        let (rx, _handle) = spawn_job(spec).unwrap();
        let mut lines = Vec::new();
        let mut finished = None;
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline && finished.is_none() {
            match rx.recv_timeout(Duration::from_millis(200)) {
                Ok(JobEvent::Line(l)) => lines.push(l),
                Ok(JobEvent::Finished(r)) => finished = Some(r),
                Err(_) => {}
            }
        }
        assert!(lines.iter().any(|l| l == "astra-secret"), "lines: {lines:?}");
        assert_eq!(finished.unwrap().unwrap(), 0);
    }
}
