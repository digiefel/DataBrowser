//! The terminals held by the server: their settings, their processes and the file that lists them.

use std::collections::BTreeMap;
use std::fs;
use std::io::{Read, Write};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::thread;

use portable_pty::{native_pty_system, ChildKiller, CommandBuilder, MasterPty, PtySize};
use serde::{Deserialize, Serialize};

use crate::client::Client;
use crate::output::Output;

/// The settings and the state of one terminal, as saved in `terminals.json`.
#[derive(Clone, Serialize, Deserialize)]
pub struct Record {
    pub id: String,
    pub command: String,
    pub args: Vec<String>,
    pub folder: String,
    /// Variables added to the environment of the server.
    pub env: BTreeMap<String, String>,
    pub rows: u16,
    pub columns: u16,
    /// The most output bytes to keep; 0 keeps everything.
    pub limit: u64,
    /// How many processes this terminal has started.
    pub starts: u64,
    /// The exit code of the last process, or `None` while it runs.
    pub exit: Option<i64>,
    /// How many times the size changed.
    pub resizes: u64,
}

impl Record {
    /// The revision of the status: each start and each exit adds one.
    pub fn status_revision(&self) -> u64 {
        2 * self.starts - self.exit.is_none() as u64
    }
}

/// The two handles of a running process that the server acts on.
struct Process {
    master: Box<dyn MasterPty + Send>,
    killer: Box<dyn ChildKiller + Send + Sync>,
}

pub struct Terminal {
    pub record: Mutex<Record>,
    pub output: Mutex<Output>,
    process: Mutex<Option<Process>>,
    /// The input of the process. It has its own lock because a write waits while the process
    /// does not read.
    input: Mutex<Option<Box<dyn Write + Send>>>,
}

impl Terminal {
    /// Send `bytes` to the process as if they were typed.
    pub fn write(&self, bytes: &[u8]) -> Result<(), String> {
        match self.input.lock().unwrap().as_mut() {
            Some(input) => input.write_all(bytes).map_err(text),
            None => Err("the process has exited".into()),
        }
    }

    /// Stop the process, if one runs.
    pub fn kill(&self) {
        if let Some(process) = self.process.lock().unwrap().as_mut() {
            let _ = process.killer.kill();
        }
    }
}

/// The text of an error, for the reply to a client.
fn text(error: impl ToString) -> String {
    error.to_string()
}

/// Everything the server holds, shared by all its threads.
pub struct Server {
    pub folder: PathBuf,
    pub socket: PathBuf,
    pub terminals: Mutex<BTreeMap<String, Arc<Terminal>>>,
    pub clients: Mutex<Vec<Arc<Client>>>,
}

impl Server {
    /// Load the terminals saved in the folder. Each one that was running gets a new process.
    pub fn restore(self: &Arc<Self>) {
        let saved = fs::read(self.folder.join("terminals.json")).unwrap_or_default();
        let records: Vec<Record> = serde_json::from_slice(&saved).unwrap_or_default();
        for record in records {
            let run = record.exit.is_none();
            let Ok(terminal) = self.add(record) else { continue };
            // 127 is the exit code that a shell gives for a command it cannot start.
            if run && self.launch(&terminal).is_err() {
                terminal.record.lock().unwrap().exit = Some(127);
            }
        }
        self.save();
    }

    /// Hold a terminal with the settings of `record`, with no process yet.
    pub fn add(&self, record: Record) -> Result<Arc<Terminal>, String> {
        let folder = self.folder.join(format!("{}.output", record.id));
        let output = Output::open(folder, record.limit).map_err(text)?;
        let terminal = Arc::new(Terminal {
            record: Mutex::new(record.clone()),
            output: Mutex::new(output),
            process: Mutex::new(None),
            input: Mutex::new(None),
        });
        self.terminals.lock().unwrap().insert(record.id, terminal.clone());
        Ok(terminal)
    }

    /// Start a process for `terminal` on a new PTY, and save its output as it arrives.
    pub fn launch(self: &Arc<Self>, terminal: &Arc<Terminal>) -> Result<(), String> {
        let mut record = terminal.record.lock().unwrap();

        // The PTY has the saved size, and the process the saved command, folder and environment.
        let size = PtySize { rows: record.rows, cols: record.columns, pixel_width: 0, pixel_height: 0 };
        let pty = native_pty_system().openpty(size).map_err(text)?;
        let mut command = CommandBuilder::new(&record.command);
        command.args(&record.args);
        command.cwd(&record.folder);
        command.env("TERM", "xterm-256color");
        for (key, value) in &record.env {
            command.env(key, value);
        }
        let mut child = pty.slave.spawn_command(command).map_err(text)?;
        // The server's copy of the process's end of the PTY has to close, or the output never ends.
        drop(pty.slave);
        let mut reader = pty.master.try_clone_reader().map_err(text)?;
        *terminal.input.lock().unwrap() = Some(pty.master.take_writer().map_err(text)?);
        *terminal.process.lock().unwrap() =
            Some(Process { master: pty.master, killer: child.clone_killer() });
        record.starts += 1;
        record.exit = None;
        let (id, starts) = (record.id.clone(), record.starts);
        drop(record);

        // One thread for each process appends the output to disk, then waits for the exit code.
        // The status therefore changes to exited after the whole output is saved, which is when
        // the last process that has the PTY open closes it.
        let status = format!("terminal/{id}/status");
        let (server, terminal, changed) = (self.clone(), terminal.clone(), status.clone());
        thread::spawn(move || {
            let mut bytes = vec![0; 64 << 10];
            loop {
                let count = match reader.read(&mut bytes) {
                    Ok(0) | Err(_) => break,
                    Ok(count) => count,
                };
                if terminal.output.lock().unwrap().append(&bytes[..count]).is_err() {
                    break;
                }
                server.notify(&format!("terminal/{id}/output"));
            }
            let code = child.wait().map(|status| status.exit_code() as i64).unwrap_or(-1);
            // A terminal that started another process since then keeps the state of that one.
            let mut record = terminal.record.lock().unwrap();
            if record.starts != starts {
                return;
            }
            record.exit = Some(code);
            *terminal.process.lock().unwrap() = None;
            *terminal.input.lock().unwrap() = None;
            drop(record);
            server.save();
            server.notify(&changed);
        });
        self.save();
        self.notify(&status);
        Ok(())
    }

    /// Give the PTY of `terminal` a new size and save it.
    pub fn resize(&self, terminal: &Terminal, rows: u16, columns: u16) {
        let mut record = terminal.record.lock().unwrap();
        (record.rows, record.columns, record.resizes) = (rows, columns, record.resizes + 1);
        if let Some(process) = terminal.process.lock().unwrap().as_ref() {
            let size = PtySize { rows, cols: columns, pixel_width: 0, pixel_height: 0 };
            let _ = process.master.resize(size);
        }
        let id = record.id.clone();
        drop(record);
        self.save();
        self.notify(&format!("terminal/{id}/size"));
    }

    /// Stop the process of the terminal `id`, forget the terminal and delete its output.
    pub fn remove(&self, id: &str) -> Result<(), String> {
        let terminal = self.terminals.lock().unwrap().remove(id).ok_or("no such terminal")?;
        terminal.kill();
        terminal.output.lock().unwrap().remove();
        self.save();
        self.notify(&format!("terminal/{id}/status"));
        Ok(())
    }

    /// Write the list of terminals to `terminals.json`, replacing the file in one step.
    pub fn save(&self) {
        let terminals = self.terminals.lock().unwrap();
        let records: Vec<Record> =
            terminals.values().map(|terminal| terminal.record.lock().unwrap().clone()).collect();
        let (new, saved) = (self.folder.join("terminals.json.new"), self.folder.join("terminals.json"));
        if fs::write(&new, serde_json::to_vec_pretty(&records).unwrap()).is_ok() {
            let _ = fs::rename(new, saved);
        }
    }

    /// Tell every client subscribed to `address` that it has a new revision.
    pub fn notify(&self, address: &str) {
        for client in self.clients.lock().unwrap().iter() {
            client.changed(address);
        }
    }

    /// True while a process runs or a client is connected.
    pub fn busy(&self) -> bool {
        let running = |terminal: &Arc<Terminal>| terminal.record.lock().unwrap().exit.is_none();
        !self.clients.lock().unwrap().is_empty() || self.terminals.lock().unwrap().values().any(running)
    }

    /// Stop every process and end the server. The terminals stay saved for the next start.
    pub fn stop(&self) -> ! {
        for terminal in self.terminals.lock().unwrap().values() {
            terminal.kill();
        }
        let _ = fs::remove_file(&self.socket);
        std::process::exit(0)
    }
}
