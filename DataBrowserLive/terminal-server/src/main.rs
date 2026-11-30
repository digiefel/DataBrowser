//! The terminal server: a background process that keeps terminal processes running, and their
//! output on disk, while the clients that show them restart. See `README.md`.

mod client;
mod output;
mod terminal;

use std::os::unix::fs::MetadataExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use terminal::Server;

// TODO: Windows. A named pipe replaces the Unix domain socket, and `output.rs` needs a ranged read.
fn main() {
    // Read the settings: `--folder <path>`, `--socket <path>` and `--idle-seconds <number>`.
    let arguments: Vec<String> = std::env::args().collect();
    let setting = |name: &str| {
        let index = arguments.iter().position(|argument| argument == name)?;
        arguments.get(index + 1).cloned()
    };
    let path = |name: &str| setting(name).map(PathBuf::from);
    let (Some(folder), Some(socket)) = (path("--folder"), path("--socket")) else {
        eprintln!("usage: terminal-server --folder <path> --socket <path> [--idle-seconds <number>]");
        std::process::exit(2);
    };
    let idle = setting("--idle-seconds").and_then(|text| text.parse().ok()).unwrap_or(60);
    let idle = Duration::from_secs(idle);

    // One server for each socket: a socket that answers belongs to a server that runs, and any
    // other is left from a server that ended without `stop`.
    if UnixStream::connect(&socket).is_ok() {
        eprintln!("a terminal server already listens on {}", socket.display());
        return;
    }
    std::fs::create_dir_all(&folder).expect("the folder cannot be made");
    if let Some(parent) = socket.parent() {
        std::fs::create_dir_all(parent).expect("the folder of the socket cannot be made");
    }
    let _ = std::fs::remove_file(&socket);
    let listener = UnixListener::bind(&socket).expect("the socket cannot be made");
    let inode = std::fs::metadata(&socket).expect("the socket has an inode").ino();

    unsafe {
        // Leave the session of the process that started the server, so the server outlives it.
        libc::setsid();
        // A write to a closed socket gives an error to the server; it does not end it. A handler
        // is used, and not "ignore", so that the terminal processes get the default action back.
        extern "C" fn nothing(_: libc::c_int) {}
        libc::signal(libc::SIGPIPE, nothing as extern "C" fn(libc::c_int) as libc::sighandler_t);
    }

    let server = Arc::new(Server {
        folder,
        socket,
        inode,
        terminals: Default::default(),
        clients: Default::default(),
    });

    // Each client gets a thread that answers its messages.
    let shared = server.clone();
    thread::spawn(move || {
        for socket in listener.incoming().flatten() {
            let shared = shared.clone();
            thread::spawn(move || client::serve(shared, socket));
        }
    });

    // End once no process has run and no client has been connected for the idle time.
    let mut last_busy = Instant::now();
    loop {
        thread::sleep(Duration::from_millis(500));
        if server.busy() {
            last_busy = Instant::now();
        } else if last_busy.elapsed() >= idle {
            server.stop();
        }
    }
}
