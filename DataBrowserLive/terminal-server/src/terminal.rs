//! The terminals held by the server: their settings and their processes. The server keeps no list
//! of them on disk: a client says what to start with `terminal.start`, and only the output of a
//! terminal stays in the folder of the server.

use std::collections::BTreeMap;
use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::MetadataExt;
use std::path::PathBuf;
use std::sync::{mpsc, Arc, Mutex};
use std::thread;

use portable_pty::{native_pty_system, ChildKiller, CommandBuilder, MasterPty, PtySize};

use crate::client::Client;
use crate::output::Output;

/// How a process ended: with an exit code, or by a signal, named as the operating system names it.
#[derive(Clone)]
pub enum Exit {
    Code(i64),
    Signal(String),
}

/// The settings and the state of one terminal.
#[derive(Clone)]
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
    /// How the last process ended, or `None` while it runs.
    pub exit: Option<Exit>,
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
    /// The queue of the input of the process. A thread of its own writes the queue to the PTY,
    /// because a write waits while the process does not read.
    // TODO: the queue has no limit, so it grows while a process reads nothing.
    input: Mutex<Option<mpsc::Sender<Vec<u8>>>>,
}

impl Terminal {
    /// Send `bytes` to the process as if they were typed. The call never waits for the process.
    pub fn write(&self, bytes: &[u8]) -> Result<(), String> {
        let input = self.input.lock().unwrap();
        let sent = input.as_ref().map(|input| input.send(bytes.to_vec()).is_ok());
        if sent == Some(true) { Ok(()) } else { Err("the process has exited".into()) }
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
    /// The number of the file of the socket, which differs from that of a later server.
    pub inode: u64,
    pub terminals: Mutex<BTreeMap<String, Arc<Terminal>>>,
    pub clients: Mutex<Vec<Arc<Client>>>,
}

impl Server {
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

        // The PTY has the size of the settings, and the process their command, folder and environment.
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
        // The thread of the input ends when the queue closes, at the exit of the process, or
        // when a write fails.
        let mut writer = pty.master.take_writer().map_err(text)?;
        let (input, queue) = mpsc::channel::<Vec<u8>>();
        thread::spawn(move || queue.iter().all(|bytes| writer.write_all(&bytes).is_ok()));
        *terminal.input.lock().unwrap() = Some(input);
        *terminal.process.lock().unwrap() =
            Some(Process { master: pty.master, killer: child.clone_killer() });
        record.starts += 1;
        record.exit = None;
        let (id, starts) = (record.id.clone(), record.starts);
        drop(record);

        // One thread for each process appends the output to disk, then waits for the exit.
        // The status therefore changes to exited after the whole output is saved, which is when
        // the last process that has the PTY open closes it.
        let (server, shown, output) = (self.clone(), terminal.clone(), id.clone());
        thread::spawn(move || {
            let (terminal, id) = (shown, output);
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
            let exit = match child.wait() {
                Ok(status) => match status.signal() {
                    Some(signal) => Exit::Signal(signal.to_string()),
                    None => Exit::Code(status.exit_code() as i64),
                },
                Err(_) => Exit::Code(-1),
            };
            // A terminal that started another process since then keeps the state of that one.
            let mut record = terminal.record.lock().unwrap();
            if record.starts != starts {
                return;
            }
            record.exit = Some(exit);
            *terminal.process.lock().unwrap() = None;
            *terminal.input.lock().unwrap() = None;
            drop(record);
            server.notify(&format!("terminal/{id}/status"));
        });
        // A client that subscribed before the terminal started learns that it has values now.
        for part in ["status", "size", "output"] {
            self.notify(&format!("terminal/{id}/{part}"));
        }
        Ok(())
    }

    /// Give the PTY of `terminal` a new size.
    pub fn resize(&self, terminal: &Terminal, rows: u16, columns: u16) {
        let mut record = terminal.record.lock().unwrap();
        (record.rows, record.columns, record.resizes) = (rows, columns, record.resizes + 1);
        if let Some(process) = terminal.process.lock().unwrap().as_ref() {
            let size = PtySize { rows, cols: columns, pixel_width: 0, pixel_height: 0 };
            let _ = process.master.resize(size);
        }
        let id = record.id.clone();
        drop(record);
        self.notify(&format!("terminal/{id}/size"));
    }

    /// Stop the process of the terminal `id`, forget the terminal and delete its output.
    // TODO: delete output that no terminal uses any more. After the server starts again, it holds
    // no terminal, so closing a window before its terminal starts again leaves the output on disk
    // for ever. So does a terminal that leaves the saved layout in another way. Decide first
    // whether output stays after the server or the machine restarts, when its process is lost.
    pub fn remove(&self, id: &str) -> Result<(), String> {
        let terminal = self.terminals.lock().unwrap().remove(id).ok_or("no such terminal")?;
        terminal.kill();
        terminal.output.lock().unwrap().remove();
        self.notify(&format!("terminal/{id}/status"));
        Ok(())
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

    /// Stop every process and end the server. The output of each terminal stays in the folder.
    pub fn stop(&self) -> ! {
        for terminal in self.terminals.lock().unwrap().values() {
            terminal.kill();
        }
        // If something deleted the socket of this server, the path may lead to that of a later one.
        if fs::metadata(&self.socket).is_ok_and(|file| file.ino() == self.inode) {
            let _ = fs::remove_file(&self.socket);
        }
        std::process::exit(0)
    }
}
