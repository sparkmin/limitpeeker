//! The run's log: one line at a time, the runs before kept beside it, and
//! the local time its first line starts with. Every part of the program
//! writes to it.

use std::io::Write;
use std::sync::{Arc, Mutex};
use windows::Win32::Foundation::SYSTEMTIME;
use windows::Win32::System::SystemInformation::{GetLocalTime, GetTickCount64};

pub(crate) type Log = Arc<Mutex<Option<Opened>>>;

/// How much a log may take before the rest of the run goes on in a new one,
/// moved back as at the start: a run left on for days had no bound.
const LOG_MOST: u64 = 8 << 20;

/// The log's file, where it is, and how much this run has written to it.
pub(crate) struct Opened {
    file: std::fs::File,
    path: std::path::PathBuf,
    written: u64,
}

/// Starts the log at `path`, the ones before moved a place back; None when
/// it cannot be made.
pub(crate) fn opened(path: &std::path::Path) -> Option<Opened> {
    rotate(path);
    Some(Opened {
        file: std::fs::File::create(path).ok()?,
        path: path.to_path_buf(),
        written: 0,
    })
}

/// One line, after the milliseconds since the PC started. This clock counts
/// sleep, which suits a log read beside the event log; nothing compares
/// against it.
pub(crate) fn log(file: &Log, text: impl AsRef<str>) {
    if let Ok(mut file) = file.lock() {
        if let Some(current) = file.as_mut() {
            if current.written >= LOG_MOST {
                // Not tried again until as much more is written, should the
                // new one not be made.
                current.written = 0;
                if let Some(next) = opened(&current.path) {
                    *current = next;
                    let before = aged(&current.path, 1);
                    let name = before.file_name().unwrap_or_default().to_string_lossy();
                    let first = format!(
                        "run continued {} local; its lines before are in {name}",
                        local_time()
                    );
                    write_line(current, &first);
                }
            }
            write_line(current, text.as_ref());
        }
    }
}

fn write_line(current: &mut Opened, text: &str) {
    let line = format!("{} {text}\n", unsafe { GetTickCount64() });
    let _ = current.file.write_all(line.as_bytes());
    let _ = current.file.flush();
    current.written += line.len() as u64;
}

/// How many runs' logs are kept: this run's, and the nine before it, the
/// newest first.
const KEPT_LOGS: usize = 10;
/// Where the log of the run `age` runs back is: this run's at 0, the one
/// before at `name.1.log`, and so on.
fn aged(path: &std::path::Path, age: usize) -> std::path::PathBuf {
    if age == 0 {
        path.to_path_buf()
    } else {
        path.with_extension(format!("{age}.log"))
    }
}
/// Moves each kept log one run back, and drops the oldest, before this run
/// starts its own.
pub(crate) fn rotate(path: &std::path::Path) {
    let _ = std::fs::remove_file(aged(path, KEPT_LOGS - 1));
    for age in (0..KEPT_LOGS - 1).rev() {
        let _ = std::fs::rename(aged(path, age), aged(path, age + 1));
    }
}
/// The local wall-clock time, for a log's first line, which the event log
/// and crash dumps can be matched to.
pub(crate) fn local_time() -> String {
    written(&unsafe { GetLocalTime() })
}

/// The same to the millisecond, so that lines a second apart are told
/// apart in order.
pub(crate) fn local_time_ms() -> String {
    let t = unsafe { GetLocalTime() };
    format!("{}.{:03}", written(&t), t.wMilliseconds)
}

fn written(t: &SYSTEMTIME) -> String {
    format!(
        "{:04}-{:02}-{:02} {:02}:{:02}:{:02}",
        t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond
    )
}

/// The whole lines added to a file since last asked, read as they come:
/// what a hidden CLI's status line notes in its heard file. The file is
/// emptied first; one moved aside when full is read again from its start.
pub(crate) struct Tail {
    path: std::path::PathBuf,
    at: u64,
    partial: String,
}
impl Tail {
    pub(crate) fn new(path: std::path::PathBuf) -> Self {
        let _ = std::fs::remove_file(&path);
        Self {
            path,
            at: 0,
            partial: String::new(),
        }
    }
    pub(crate) fn lines(&mut self) -> Vec<String> {
        use std::io::{Read, Seek, SeekFrom};
        let Ok(mut file) = std::fs::File::open(&self.path) else {
            return Vec::new();
        };
        let length = file.metadata().map_or(0, |m| m.len());
        if length < self.at {
            self.at = 0;
            self.partial.clear();
        }
        let mut read = Vec::new();
        if file.seek(SeekFrom::Start(self.at)).is_err() || file.read_to_end(&mut read).is_err() {
            return Vec::new();
        }
        self.at += read.len() as u64;
        self.partial.push_str(&String::from_utf8_lossy(&read));
        let mut lines = Vec::new();
        while let Some(end) = self.partial.find('\n') {
            lines.push(self.partial.drain(..=end).collect());
        }
        lines
    }
}

/// Text for the log, cut short and on one line.
pub(crate) fn short(text: &str) -> String {
    text.chars()
        .take(200)
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect()
}

/// The most a hidden CLI's own logs, in this program's home for it, may take
/// before they go, as each read adds some: about 10 KB for Grok's, 20 KB for
/// the Antigravity CLI's.
const CLI_LOGS_MOST: u64 = 1 << 20;

/// Takes away all in a hidden CLI's log folder, in this program's home for
/// it, once it passes CLI_LOGS_MOST. The folder stays for the CLI to write
/// in again.
pub(crate) fn trim_cli_logs(logs: &std::path::Path) {
    if size_of(logs) <= CLI_LOGS_MOST {
        return;
    }
    if let Ok(entries) = std::fs::read_dir(logs) {
        for entry in entries.flatten() {
            let path = entry.path();
            let _ = if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
                std::fs::remove_dir_all(&path)
            } else {
                std::fs::remove_file(&path)
            };
        }
    }
}

/// The bytes of the files in a folder and the folders in it.
fn size_of(dir: &std::path::Path) -> u64 {
    std::fs::read_dir(dir)
        .map(|entries| {
            entries
                .flatten()
                .map(|entry| match entry.file_type() {
                    Ok(kind) if kind.is_dir() => size_of(&entry.path()),
                    Ok(_) => entry.metadata().map_or(0, |m| m.len()),
                    Err(_) => 0,
                })
                .sum()
        })
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ten_runs_of_logs_are_kept() {
        // Each run moves the ones before a place back and drops the
        // eleventh; the run before is `name.1.log`.
        let dir = std::env::temp_dir().join(format!("limitpeeker-logs-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("limitpeeker.log");
        for run in 1..=12 {
            rotate(&path);
            std::fs::write(&path, format!("run {run}")).unwrap();
        }
        let kept: Vec<String> = (0..KEPT_LOGS + 1)
            .map(|age| std::fs::read_to_string(aged(&path, age)).unwrap_or_default())
            .collect();
        assert_eq!(kept[0], "run 12");
        assert_eq!(kept[1], "run 11");
        assert_eq!(kept[KEPT_LOGS - 1], "run 3");
        assert_eq!(kept[KEPT_LOGS], "");
        assert_eq!(aged(&path, 1).file_name().unwrap(), "limitpeeker.1.log");
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), KEPT_LOGS);
        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(local_time().len(), "2026-09-25 02:47:45".len());
        assert_eq!(short("a\nb"), "a b");
        assert_eq!(short(&"x".repeat(300)).len(), 200);
    }

    #[test]
    fn a_log_past_its_most_goes_on_in_a_new_one() {
        // The run's lines so far move back to `name.1.log`, as at the start,
        // and the new one says it goes on from there.
        let dir = std::env::temp_dir().join(format!("limitpeeker-long-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("limitpeeker.log");
        let file: Log = Arc::new(Mutex::new(opened(&path)));
        log(&file, "first");
        assert!(file.lock().unwrap().as_ref().unwrap().written > 0);
        log(&file, "second");
        file.lock().unwrap().as_mut().unwrap().written = LOG_MOST;
        log(&file, "third");
        let before = std::fs::read_to_string(aged(&path, 1)).unwrap();
        let after = std::fs::read_to_string(&path).unwrap();
        assert!(before.contains(" first\n"));
        assert!(before.ends_with(" second\n"));
        let lines: Vec<_> = after.lines().collect();
        assert_eq!(lines.len(), 2, "{after}");
        assert!(lines[0].contains(" run continued "));
        assert!(lines[0].ends_with(" local; its lines before are in limitpeeker.1.log"));
        assert!(lines[1].ends_with(" third"));
        assert!(file.lock().unwrap().as_ref().unwrap().written < LOG_MOST);
        drop(file);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_hidden_clis_own_logs_go_once_past_a_megabyte() {
        // Each read adds to the CLI's logs in its own home; all of them go
        // together once they pass CLI_LOGS_MOST, and the folder stays.
        let logs =
            std::env::temp_dir().join(format!("limitpeeker-cli-logs-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&logs);
        std::fs::create_dir_all(logs.join("mcp")).unwrap();
        std::fs::write(logs.join("unified.jsonl"), vec![b'x'; 600_000]).unwrap();
        std::fs::write(logs.join("mcp").join("a.log"), vec![b'x'; 400_000]).unwrap();
        trim_cli_logs(&logs);
        assert!(logs.join("unified.jsonl").is_file());
        std::fs::write(logs.join("mcp").join("b.log"), vec![b'x'; 100_000]).unwrap();
        trim_cli_logs(&logs);
        assert!(logs.is_dir());
        assert_eq!(std::fs::read_dir(&logs).unwrap().count(), 0);
        trim_cli_logs(&logs);
        trim_cli_logs(&logs.join("missing"));
        std::fs::remove_dir_all(&logs).unwrap();
    }
}
