//! The terminal server: a background process that keeps terminal processes running, and their
//! output on disk, while the clients that show them restart. See `README.md`.

mod client;
mod output;
mod terminal;

use std::ffi::{CString, OsString};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use terminal::{Server, SOCKET_FILENAME};

// TODO: Windows. A named pipe replaces the Unix domain socket, and `output.rs` needs a ranged read.
fn main() {
    // Read the settings: `--folder <path>` and `--idle-seconds <number>`.
    let arguments: Vec<String> = std::env::args().collect();
    let setting = |name: &str| {
        let index = arguments.iter().position(|argument| argument == name)?;
        arguments.get(index + 1).cloned()
    };
    let Some(folder) = setting("--folder").map(PathBuf::from) else {
        eprintln!("usage: terminal-server --folder <path> [--idle-seconds <number>]");
        std::process::exit(2);
    };
    let idle = setting("--idle-seconds").and_then(|text| text.parse().ok()).unwrap_or(60);
    let idle = Duration::from_secs(idle);
    std::fs::create_dir_all(&folder).expect("the folder cannot be made");

    // One server for each folder: a socket that answers belongs to a server that runs. The file
    // `terminal.socket` of the folder holds the path of the socket.
    let found = folder.join(SOCKET_FILENAME);
    if std::fs::read_to_string(&found).is_ok_and(|path| UnixStream::connect(path).is_ok()) {
        eprintln!("a terminal server already runs in {}", folder.display());
        return;
    }
    // The operating system limits a socket path to about 100 bytes, so the socket is in a new
    // temporary folder, which only this user can open, as the socket of the Julia host is.
    let template = std::env::temp_dir().join("databrowser_XXXXXX");
    let template = CString::new(template.as_os_str().as_bytes()).expect("a path has no zero byte");
    let made = unsafe { libc::mkdtemp(template.into_raw()) };
    assert!(!made.is_null(), "the temporary folder cannot be made");
    let made = unsafe { CString::from_raw(made) };
    let socket = PathBuf::from(OsString::from_vec(made.into_bytes())).join("terminal.sock");
    let listener = UnixListener::bind(&socket).expect("the socket cannot be made");
    std::fs::write(&found, socket.as_os_str().as_bytes()).expect("the path of the socket cannot be written");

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
