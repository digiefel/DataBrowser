//! The runtime interface, for the Rust side of a client.
//!
//! A *host* is a process that holds values, such as the Julia process of a workspace. Each value
//! has an *address*, a string such as `views` or `view/table/input/rows`, and a host owns the
//! addresses that start with its prefix. A [`Router`] connects to every host and sends each
//! `subscribe`, `scan` and `write` to the host that owns its address:
//!
//! ```text
//!     webview ── Tauri commands ──▶ Router ──┬── Unix socket ──▶ the Julia host, prefix ""
//!     native renderers ───────────▶          └── Unix socket ──▶ another host, such as "terminal/"
//! ```
//!
//! On a socket, each frame is a 4-byte little-endian length followed by one MessagePack map, whose
//! field `op` names the operation. `docs/runtime-interface.md` lists the maps.
//!
//! A router connects again, every 200 ms, to a host that is away. On the new connection it
//! subscribes again to every address of that host and sends again each scan that has no reply.
// TODO: a named pipe on Windows; this crate builds on Unix only.
// TODO: a write made while its host is away is lost.
// TODO: read a stored array in place. Today no store has a file that maps as it is: a
// `MemoryStore` keeps values in Julia memory, and a `DuckDBStore` keeps tables as compressed
// DuckDB blocks and other data as bytes of Julia's Serialization, all inside `values.duckdb`,
// which one process opens at a time. It takes a store that writes each array to an uncompressed
// Arrow IPC file, chosen with `storage(project, T)`, and a scan reply that names the file, the
// offset and the length in place of the bytes; the router then maps that range.
// TODO: the op `request` of the terminal server, which starts and stops a terminal.

use rmpv::{Value, ValueRef};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, Weak};
use std::time::Duration;

/// A host: the prefix of the addresses that it owns, and the socket that it listens on.
/// The prefix `""` owns every address that no longer prefix owns. `socket` is the path of the
/// socket, or of a text file that holds the path of the socket, as the Julia host writes in
/// `databrowser.socket`: the router reads that file before each connection.
pub struct Host {
    pub prefix: String,
    pub socket: PathBuf,
}

/// The reply to a scan: the bytes of the MessagePack map that the host sent, or the message of
/// its error.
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
    /// Whether the router was dropped.
    closed: bool,
    /// The number given to the last subscriber or scan.
    count: u64,
    /// For each address with a subscriber, the last revision that its host sent.
    revisions: HashMap<String, Option<u64>>,
    /// The subscribers, by their number, with their address.
    subscribers: HashMap<u64, (String, Subscriber)>,
    /// The scans with no reply yet, by their request number: the host, the frame and the caller.
    scans: HashMap<u64, (usize, Vec<u8>, Box<dyn FnOnce(Reply) + Send>)>,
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

    /// Give a frame from a host to the subscribers of its address or to the scan that it answers.
    fn receive(&self, bytes: Vec<u8>) {
        // The frame is read in place: a binary field, such as the table of a scan, is not copied.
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
        } else if let Some((_, _, reply)) = request.and_then(|request| state.scans.remove(&request)) {
            drop(state);
            reply(if op == "error" { Err(message) } else { Ok(bytes) });
        }
    }
}

/// Connect to a host, give its frames to the router, and connect again when the connection ends.
/// The thread ends when the router is dropped.
fn serve(shared: Weak<Shared>, host: usize) {
    loop {
        let Some(router) = shared.upgrade() else { return };
        let socket = &router.hosts[host].socket;
        let Ok(mut stream) = UnixStream::connect(std::fs::read_to_string(socket).map_or(socket.clone(), PathBuf::from)) else {
            drop(router);
            std::thread::sleep(Duration::from_millis(200));
            continue;
        };
        {
            // What the host needs to know again: the subscribed addresses and the scans without a reply.
            let mut state = router.state.lock().unwrap();
            if state.closed { return }
            state.streams[host] = stream.try_clone().ok();
            state.send(host, &frame(vec![("op", "hello".into())]));
            let addresses: Vec<String> = state.revisions.keys().filter(|address| router.owner(address) == Ok(host)).cloned().collect();
            for address in addresses {
                state.send(host, &frame(vec![("op", "subscribe".into()), ("address", address.into())]));
            }
            let frames: Vec<Vec<u8>> = state.scans.values().filter(|scan| scan.0 == host).map(|scan| scan.1.clone()).collect();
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
        let state = State { streams: hosts.iter().map(|_| None).collect(), ..State::default() };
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
    pub fn scan(&self, address: &str, part: &Value, reply: impl FnOnce(Reply) + Send + 'static) {
        let host = match self.0.owner(address) {
            Ok(host) => host,
            Err(message) => return reply(Err(message)),
        };
        let mut state = self.0.state.lock().unwrap();
        state.count += 1;
        let request = state.count;
        let mut fields = vec![("op", "scan".into()), ("request", request.into()), ("address", address.into())];
        fields.extend(part.as_map().into_iter().flatten().filter_map(|(name, value)| Some((name.as_str()?, value.clone()))));
        let bytes = frame(fields);
        state.send(host, &bytes);
        state.scans.insert(request, (host, bytes, Box::new(reply)));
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
