//! The router: the runtime interface for a client, between its views and the hosts.
//!
//! A *host* is a process that holds values, such as the Julia process of a workspace. Each value
//! has an *address*, a string such as `views` or `view/table/input/rows`, and a host owns the
//! addresses that start with its prefix. A [`Router`] connects to every host and sends each
//! `subscribe`, `read`, `write` and `request` to the host that owns its address:
//!
//! ```text
//!     web page ── WebSocket ──▶ Router ──┬── Unix socket ──▶ the Julia host, prefix ""
//!     native renderers ───────▶          └── Unix socket ──▶ the terminal server, prefix "terminal/"
//! ```
//!
//! On a socket, each frame is a 4-byte little-endian length followed by one MessagePack map, whose
//! field `op` names the operation. `docs/runtime-interface.md` lists the maps.
//!
//! [`websocket`] connects web pages to a router: the page of the desktop client, and a page in a
//! browser, through the program `databrowser-web`.
//!
//! A router connects again, every 200 ms, to a host that is away. On the new connection it
//! subscribes again to every address of that host and sends again each read and each request
//! that has no reply.
//!
//! A host can have a function that starts its process, as the terminal server has. The router
//! leaves such a host alone until the first message for one of its addresses, and then starts it
//! whenever it is away.
// TODO: a named pipe on Windows; this crate builds on Unix only.
// TODO: a write made while its host is away is lost.
// TODO: read a stored array in place. Today no store has a file that maps as it is: a
// `MemoryStore` keeps values in Julia memory, and a `DuckDBStore` keeps tables as compressed
// DuckDB blocks and other data as bytes of Julia's Serialization, all inside `values.duckdb`,
// which one process opens at a time. It takes a store that writes each array to an uncompressed
// Arrow IPC file, chosen with `storage(project, T)`, and a read reply that names the file, the
// offset and the length in place of the bytes; the router then maps that range.

pub mod websocket;

use rmpv::{Value, ValueRef};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, Weak};
use std::time::Duration;

/// A host: the prefix of the addresses that it owns, and the path of the socket that it listens
/// on. The prefix `""` owns every address that no longer prefix owns.
///
/// With `start`, the router connects to the host only once a message is sent to one of its
/// addresses, and calls `start` when the host does not answer, and again every 2 seconds while it
/// stays away. `start` starts the process of the host and returns at once.
pub struct Host {
    pub prefix: String,
    pub socket: PathBuf,
    pub start: Option<Box<dyn Fn() + Send + Sync>>,
}

/// The hosts of the project that two environment variables name: the Julia host, and the terminal
/// server. `open_browser` sets these variables, and `serve` logs them. `DATABROWSER_WORKSPACE` is
/// the folder of the project, which holds `databrowser.toml`, and `DATABROWSER_SOCKETS` the start
/// of the path of each socket of the project, such as `/tmp/databrowser-501/0f3a…`.
///
/// The terminal server of the project keeps the output of its terminals in a folder of their own
/// beside `databrowser.toml`, named as the sockets are. A terminal without a folder of its own
/// starts in the folder of the project. Its program is the file `terminal-server` beside the
/// running program.
// TODO: bundle the terminal server with the application.
pub fn workspace_hosts() -> Vec<Host> {
    let (Some(folder), Ok(sockets)) = (std::env::var_os("DATABROWSER_WORKSPACE"), std::env::var("DATABROWSER_SOCKETS")) else {
        eprintln!("Set DATABROWSER_WORKSPACE and DATABROWSER_SOCKETS to the values that `serve(workspace)` logs in Julia");
        std::process::exit(2);
    };
    let folder = PathBuf::from(folder);
    let terminal_socket = PathBuf::from(format!("{sockets}-terminal.sock"));
    let start_terminals = {
        let terminals = folder.join("databrowser.terminals").join(sockets.rsplit('/').next().unwrap_or_default());
        let socket = terminal_socket.clone();
        move || {
            let program = std::env::current_exe().expect("the client has a path").with_file_name("terminal-server");
            match std::process::Command::new(&program).arg("--folder").arg(&terminals).arg("--socket").arg(&socket).current_dir(&folder).spawn() {
                // The server leaves the session of the client, and this thread takes its exit.
                Ok(mut server) => drop(std::thread::spawn(move || server.wait())),
                Err(error) => eprintln!("{} does not start: {error}", program.display()),
            }
        }
    };
    vec![
        Host { prefix: "".into(), socket: format!("{sockets}-host.sock").into(), start: None },
        Host { prefix: "terminal/".into(), socket: terminal_socket, start: Some(Box::new(start_terminals)) },
    ]
}

/// The reply to a read or to a request: the bytes of the MessagePack map that the host sent, or
/// the message of its error.
pub type Reply = Result<Vec<u8>, String>;

type Subscriber = Arc<dyn Fn(u64) + Send + Sync>;

/// Sends each operation to the host that owns its address. See the documentation of the crate.
pub struct Router(Arc<Shared>);

struct Shared {
    hosts: Vec<Host>,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    /// The connection to each host, or `None` while the host is away.
    streams: Vec<Option<UnixStream>>,
    /// Whether a message was sent to each host.
    wanted: Vec<bool>,
    /// Whether the router was dropped.
    closed: bool,
    /// The number given to the last subscriber, read or request.
    count: u64,
    /// For each address with a subscriber, the last revision that its host sent.
    revisions: HashMap<String, Option<u64>>,
    /// The subscribers, by their number, with their address.
    subscribers: HashMap<u64, (String, Subscriber)>,
    /// The reads and the requests with no reply yet, by their request number: the host, the frame and the caller.
    reads: HashMap<u64, (usize, Vec<u8>, Box<dyn FnOnce(Reply) + Send>)>,
}

/// One frame: the length of the map, then the map.
fn frame(fields: Vec<(&str, Value)>) -> Vec<u8> {
    let map = Value::Map(fields.into_iter().map(|(name, value)| (name.into(), value)).collect());
    let mut bytes = vec![0; 4];
    rmpv::encode::write_value(&mut bytes, &map).expect("a vector takes every write");
    let length = (bytes.len() - 4) as u32;
    bytes[..4].copy_from_slice(&length.to_le_bytes());
    bytes
}

impl State {
    /// Send a frame to a host. A frame for a host that is away is dropped.
    fn send(&mut self, host: usize, frame: &[u8]) {
        self.wanted[host] = true;
        if let Some(stream) = &mut self.streams[host] {
            // After a failed write the read of the same socket fails, and `serve` connects again.
            let _ = stream.write_all(frame);
        }
    }
}

impl Shared {
    /// The host that owns `address`: the one with the longest prefix that `address` starts with.
    fn owner(&self, address: &str) -> Result<usize, String> {
        (0..self.hosts.len())
            .filter(|&host| address.starts_with(&self.hosts[host].prefix))
            .max_by_key(|&host| self.hosts[host].prefix.len())
            .ok_or_else(|| format!("No host owns the address '{address}'"))
    }

    /// Give a frame from a host to the subscribers of its address, or to the read or the request
    /// that it answers.
    fn receive(&self, bytes: Vec<u8>) {
        // The frame is read in place: a binary field, such as the table of a read, is not copied.
        let (op, request, address, revision, message) = {
            let Ok(ValueRef::Map(fields)) = rmpv::decode::read_value_ref(&mut &bytes[..]) else { return };
            let string = |value: &ValueRef| match value {
                ValueRef::String(text) => text.as_str().unwrap_or_default().to_string(),
                _ => String::new(),
            };
            let field = |name: &str| fields.iter().find(|(key, _)| string(key) == name).map(|(_, value)| value);
            let text = |name: &str| field(name).map(string).unwrap_or_default();
            let number = |name: &str| field(name).and_then(|value| value.as_u64());
            (text("op"), number("request"), text("address"), number("revision"), text("message"))
        };
        let mut state = self.state.lock().unwrap();
        if op == "revision" {
            let Some(known) = state.revisions.get_mut(&address) else { return };
            *known = revision;
            let subscribers: Vec<Subscriber> = state.subscribers.values().filter(|(to, _)| *to == address).map(|(_, f)| f.clone()).collect();
            // The subscribers run without the lock, so that they can call the router.
            drop(state);
            subscribers.iter().for_each(|f| f(revision.unwrap_or_default()));
        } else if let Some((_, _, reply)) = request.and_then(|request| state.reads.remove(&request)) {
            drop(state);
            reply(if op == "error" { Err(message) } else { Ok(bytes) });
        }
    }
}

/// Connect to a host, give its frames to the router, and connect again when the connection ends.
/// The thread ends when the router is dropped.
fn serve(shared: Weak<Shared>, host: usize) {
    // The number of connections in a row that failed.
    let mut failed = 0;
    loop {
        let Some(router) = shared.upgrade() else { return };
        let Host { socket, start, .. } = &router.hosts[host];
        // A host that the router starts waits for its first message.
        let wanted = start.is_none() || router.state.lock().unwrap().wanted[host];
        let stream = wanted.then(|| UnixStream::connect(socket).ok()).flatten();
        let Some(mut stream) = stream else {
            // The process gets 2 seconds to listen before the next start.
            if let Some(start) = start.as_ref().filter(|_| wanted && failed % 10 == 0) {
                start();
            }
            failed += wanted as usize;
            drop(router);
            std::thread::sleep(Duration::from_millis(200));
            continue;
        };
        failed = 0;
        {
            // What the host needs to know again: the subscribed addresses, and the reads and the requests without a reply.
            let mut state = router.state.lock().unwrap();
            if state.closed { return }
            state.streams[host] = stream.try_clone().ok();
            state.send(host, &frame(vec![("op", "hello".into())]));
            let addresses: Vec<String> = state.revisions.keys().filter(|address| router.owner(address) == Ok(host)).cloned().collect();
            for address in addresses {
                state.send(host, &frame(vec![("op", "subscribe".into()), ("address", address.into())]));
            }
            let frames: Vec<Vec<u8>> = state.reads.values().filter(|read| read.0 == host).map(|read| read.1.clone()).collect();
            frames.iter().for_each(|frame| state.send(host, frame));
        }
        drop(router);
        loop {
            let mut length = [0; 4];
            if stream.read_exact(&mut length).is_err() { break }
            let mut bytes = vec![0; u32::from_le_bytes(length) as usize];
            if stream.read_exact(&mut bytes).is_err() { break }
            let Some(router) = shared.upgrade() else { return };
            router.receive(bytes);
        }
        let Some(router) = shared.upgrade() else { return };
        router.state.lock().unwrap().streams[host] = None;
    }
}

impl Router {
    /// Connect to `hosts`, now and again whenever a connection ends.
    pub fn new(hosts: Vec<Host>) -> Router {
        let state = State { streams: hosts.iter().map(|_| None).collect(), wanted: vec![false; hosts.len()], ..State::default() };
        let shared = Arc::new(Shared { hosts, state: Mutex::new(state) });
        for host in 0..shared.hosts.len() {
            let shared = Arc::downgrade(&shared);
            std::thread::spawn(move || serve(shared, host));
        }
        Router(shared)
    }

    /// Call `f` with the current revision of `address`, and again at each new revision. The
    /// number returned ends the calls, with [`Router::unsubscribe`]. `f` runs on the thread that
    /// reads from the host, so it returns quickly.
    pub fn subscribe(&self, address: &str, f: impl Fn(u64) + Send + Sync + 'static) -> Result<u64, String> {
        let host = self.0.owner(address)?;
        let mut state = self.0.state.lock().unwrap();
        state.count += 1;
        let (id, f): (u64, Subscriber) = (state.count, Arc::new(f));
        state.subscribers.insert(id, (address.to_string(), f.clone()));
        match state.revisions.get(address).copied() {
            // The host sends the revision once for each address, so a later subscriber starts from the one already known.
            Some(revision) => {
                drop(state);
                revision.into_iter().for_each(|revision| f(revision));
            }
            None => {
                state.revisions.insert(address.to_string(), None);
                state.send(host, &frame(vec![("op", "subscribe".into()), ("address", address.into())]));
            }
        }
        Ok(id)
    }

    /// End the calls of the subscriber with the number `id`.
    pub fn unsubscribe(&self, id: u64) {
        let mut state = self.0.state.lock().unwrap();
        let Some((address, _)) = state.subscribers.remove(&id) else { return };
        if state.subscribers.values().any(|(to, _)| *to == address) { return }
        state.revisions.remove(&address);
        if let Ok(host) = self.0.owner(&address) {
            state.send(host, &frame(vec![("op", "unsubscribe".into()), ("address", address.into())]));
        }
    }

    /// Ask for a part of the value at `address`, and call `reply` with the answer of the host.
    /// `part` is a map with the fields of the request that say which part, such as `rows` and
    /// `columns` for a table, or nil for the whole value; the router sends the fields as they are.
    pub fn read(&self, address: &str, part: &Value, reply: impl FnOnce(Reply) + Send + 'static) {
        let mut fields = vec![("op", "read".into())];
        fields.extend(part.as_map().into_iter().flatten().filter_map(|(name, value)| Some((name.as_str()?, value.clone()))));
        self.ask(address, fields, reply)
    }

    /// Ask the host that owns `address` to do what `name` names, such as `terminal.start` at
    /// `terminal/<id>`, with the map `arguments`, and call `reply` with the answer of the host: a
    /// map whose field `result` holds the result.
    pub fn request(&self, address: &str, name: &str, arguments: Value, reply: impl FnOnce(Reply) + Send + 'static) {
        self.ask(address, vec![("op", "request".into()), ("name", name.into()), ("arguments", arguments)], reply)
    }

    /// Send `fields` to the host that owns `address`, with the address and a request number, and
    /// keep the frame until the host answers that number.
    fn ask(&self, address: &str, mut fields: Vec<(&str, Value)>, reply: impl FnOnce(Reply) + Send + 'static) {
        let host = match self.0.owner(address) {
            Ok(host) => host,
            Err(message) => return reply(Err(message)),
        };
        let mut state = self.0.state.lock().unwrap();
        state.count += 1;
        let request = state.count;
        fields.extend([("request", request.into()), ("address", address.into())]);
        let bytes = frame(fields);
        state.send(host, &bytes);
        state.reads.insert(request, (host, bytes, Box::new(reply)));
    }

    /// Give the value at `address` the value `value`, with a new revision. Nothing waits for the host.
    pub fn write(&self, address: &str, value: Value) -> Result<(), String> {
        let host = self.0.owner(address)?;
        self.0.state.lock().unwrap().send(host, &frame(vec![("op", "write".into()), ("address", address.into()), ("value", value)]));
        Ok(())
    }
}

impl Drop for Router {
    /// End the connections, which ends the threads that read them.
    fn drop(&mut self) {
        let mut state = self.0.state.lock().unwrap();
        state.closed = true;
        for stream in state.streams.iter().flatten() {
            let _ = stream.shutdown(Shutdown::Both);
        }
    }
}
