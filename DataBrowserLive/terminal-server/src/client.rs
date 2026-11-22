//! One connected client: the frames of the runtime interface and the answer to each message.
//!
//! A frame is a length of 4 bytes, little-endian, followed by one MessagePack map.

use std::collections::BTreeSet;
use std::io::{self, Read, Write};
use std::os::unix::net::UnixStream;
use std::sync::{Arc, Condvar, Mutex};
use std::thread;

use rmpv::Value;

use crate::terminal::{Exit, Record, Server, Terminal};

pub struct Client {
    /// The socket, locked for the time it takes to send one frame.
    socket: Mutex<UnixStream>,
    news: Mutex<News>,
    wake: Condvar,
}

#[derive(Default)]
struct News {
    /// The addresses that the client subscribed to.
    subscribed: BTreeSet<String>,
    /// The subscribed addresses whose latest revision the client has not been sent yet.
    changed: BTreeSet<String>,
    closed: bool,
}

impl Client {
    /// Note that `address` has a new revision, if the client subscribed to it.
    pub fn changed(&self, address: &str) {
        let mut news = self.news.lock().unwrap();
        if news.subscribed.contains(address) && news.changed.insert(address.to_string()) {
            self.wake.notify_one();
        }
    }

    /// Send one frame.
    fn send(&self, message: Value) -> io::Result<()> {
        let mut frame = vec![0; 4];
        rmpv::encode::write_value(&mut frame, &message)?;
        let length = (frame.len() - 4) as u32;
        frame[..4].copy_from_slice(&length.to_le_bytes());
        self.socket.lock().unwrap().write_all(&frame)
    }
}

/// Answer the messages of one client until it disconnects.
pub fn serve(server: Arc<Server>, mut socket: UnixStream) {
    let Ok(writer) = socket.try_clone() else { return };
    let client = Arc::new(Client {
        socket: Mutex::new(writer),
        news: Mutex::default(),
        wake: Condvar::new(),
    });
    server.clients.lock().unwrap().push(client.clone());

    // A second thread sends the revisions. While the socket is busy, the changes of one address
    // collapse into one entry of `changed`, so the client gets only the newest revision.
    let (sender, shared) = (client.clone(), server.clone());
    thread::spawn(move || loop {
        let mut news = sender.news.lock().unwrap();
        while news.changed.is_empty() && !news.closed {
            news = sender.wake.wait(news).unwrap();
        }
        if news.closed {
            return;
        }
        let changed = std::mem::take(&mut news.changed);
        drop(news);
        for address in changed {
            let message = match revision(&shared, &address) {
                Ok(revision) => map([
                    ("op", "revision".into()),
                    ("address", address.into()),
                    ("revision", revision.into()),
                ]),
                Err(message) => failure(None, Some(&address), message),
            };
            if sender.send(message).is_err() {
                return;
            }
        }
    });

    // This thread reads the messages and sends each reply before it reads the next message.
    while let Ok(message) = receive(&mut socket) {
        let request = message_field(&message, "request").cloned();
        let address = message_field(&message, "address").and_then(Value::as_str);
        let reply = match answer(&server, &client, &message) {
            Ok(None) => continue,
            Ok(Some(reply)) => reply,
            Err(text) => failure(request, address, text),
        };
        if client.send(reply).is_err() {
            break;
        }
        // The server ends after the reply, so that the client does not ask again.
        if message_field(&message, "name").and_then(Value::as_str) == Some("server.stop") {
            server.stop();
        }
    }

    // The client is gone: stop its second thread and forget it.
    client.news.lock().unwrap().closed = true;
    client.wake.notify_one();
    let _ = socket.shutdown(std::net::Shutdown::Both);
    server.clients.lock().unwrap().retain(|other| !Arc::ptr_eq(other, &client));
}

/// Read one frame.
fn receive(socket: &mut UnixStream) -> io::Result<Value> {
    let mut length = [0; 4];
    socket.read_exact(&mut length)?;
    let mut frame = vec![0; u32::from_le_bytes(length) as usize];
    socket.read_exact(&mut frame)?;
    rmpv::decode::read_value(&mut &frame[..]).map_err(io::Error::other)
}

/// Do what `message` asks. The result is the reply, if the message has one.
fn answer(server: &Arc<Server>, client: &Client, message: &Value) -> Result<Option<Value>, String> {
    let text = |key| message_field(message, key).and_then(Value::as_str);
    let request = message_field(message, "request").cloned().unwrap_or(Value::Nil);
    match text("op").ok_or("the message has no op")? {
        "hello" => {
            let capabilities = ["subscribe", "scan", "write", "request"].map(Value::from);
            Ok(Some(map([("op", "hello".into()), ("capabilities", capabilities.to_vec().into())])))
        }
        // The second thread sends the current revision at once.
        "subscribe" => {
            let address = text("address").ok_or("no address")?;
            let mut news = client.news.lock().unwrap();
            news.subscribed.insert(address.to_string());
            news.changed.insert(address.to_string());
            client.wake.notify_one();
            Ok(None)
        }
        "unsubscribe" => {
            let address = text("address").ok_or("no address")?;
            let mut news = client.news.lock().unwrap();
            news.subscribed.remove(address);
            news.changed.remove(address);
            Ok(None)
        }
        "scan" => {
            let address = text("address").ok_or("no address")?;
            let (terminal, part) = find(server, address)?;
            let mut reply = vec![
                ("op", "scan".into()),
                ("request", request),
                ("address", address.into()),
            ];
            match (terminal, part) {
                // The bytes are read from disk while the output is locked, so that the revision,
                // the first position kept and the bytes belong together.
                (Some(terminal), "output") => {
                    let range = message_field(message, "range").and_then(Value::as_array);
                    let bound = |index: usize| range.and_then(|range| range.get(index)?.as_u64());
                    let output = terminal.output.lock().unwrap();
                    let from = bound(0).unwrap_or(0).max(output.start).min(output.end);
                    let bytes = output.read(from, bound(1).unwrap_or(u64::MAX)).map_err(|error| error.to_string())?;
                    reply.push(("kind", "bytes".into()));
                    reply.push(("revision", output.end.into()));
                    reply.push(("range", Value::Array(vec![from.into(), (from + bytes.len() as u64).into()])));
                    reply.push(("total", output.end.into()));
                    reply.push(("start", output.start.into()));
                    reply.push(("bytes", Value::Binary(bytes)));
                }
                (Some(terminal), "size") => {
                    let record = terminal.record.lock().unwrap();
                    reply.push(("revision", record.resizes.into()));
                    reply.extend(structure(size(&record)));
                }
                (terminal, "status") => {
                    let record = terminal.as_ref().map(|terminal| terminal.record.lock().unwrap());
                    reply.push(("revision", record.as_ref().map_or(0, |record| record.status_revision()).into()));
                    reply.extend(structure(status(record.as_deref())));
                }
                _ => return Err(format!("{address} cannot be scanned")),
            }
            Ok(Some(map(reply)))
        }
        "write" => {
            let address = text("address").ok_or("no address")?;
            let value = message_field(message, "value").ok_or("no value")?;
            let (terminal, part) = find(server, address)?;
            let terminal = terminal.ok_or(format!("{address} has no terminal"))?;
            match part {
                "input" => {
                    let bytes = value.as_slice().or(value.as_str().map(str::as_bytes));
                    terminal.write(bytes.ok_or("the value is not bytes")?)?;
                }
                "size" => {
                    let side = |key| message_field(value, key)?.as_u64();
                    let rows = side("rows").ok_or("no rows")?;
                    let columns = side("columns").ok_or("no columns")?;
                    server.resize(&terminal, rows as u16, columns as u16);
                }
                _ => return Err(format!("{address} cannot be written")),
            }
            Ok(None)
        }
        // A request names its terminal by the address `terminal/<id>`.
        "request" => {
            let none = Value::Nil;
            let arguments = message_field(message, "arguments").unwrap_or(&none);
            let id = text("address").and_then(|address| address.strip_prefix("terminal/"));
            let id = id.filter(|id| !id.is_empty() && !id.contains('/'));
            let result = match text("name").ok_or("no name")? {
                "terminal.start" => start(server, id.ok_or("the address names no terminal")?, arguments)?,
                "terminal.stop" => {
                    server.remove(id.ok_or("the address names no terminal")?)?;
                    Value::Nil
                }
                "terminal.list" => {
                    let terminals = server.terminals.lock().unwrap();
                    let describe = |terminal: &Arc<Terminal>| describe(&terminal.record.lock().unwrap());
                    Value::Array(terminals.values().map(describe).collect())
                }
                "server.stop" => Value::Nil,
                name => return Err(format!("unknown request {name}")),
            };
            Ok(Some(map([("op", "reply".into()), ("request", request), ("result", result)])))
        }
        op => Err(format!("unknown op {op}")),
    }
}

/// Answer `terminal.start`: the terminal `id` runs after this request.
fn start(server: &Arc<Server>, id: &str, arguments: &Value) -> Result<Value, String> {
    let text = |key| message_field(arguments, key).and_then(Value::as_str).filter(|text| !text.is_empty()).map(String::from);
    let number = |key| message_field(arguments, key).and_then(Value::as_u64);
    let pairs = |key| message_field(arguments, key).and_then(Value::as_map).into_iter().flatten();

    // A terminal that runs stays as it is: a client that restarts finds its process again.
    let old = server.terminals.lock().unwrap().get(id).cloned();
    let old_record = old.as_ref().map(|terminal| terminal.record.lock().unwrap().clone());
    if let Some(record) = old_record.as_ref().filter(|record| record.exit.is_none()) {
        return Ok(describe(record));
    }

    // A new terminal, or one whose process has exited, takes the settings of this request. A
    // setting left out, or empty, takes the value that the server chooses.
    let folder = std::env::current_dir().map(|folder| folder.to_string_lossy().into_owned());
    let record = Record {
        id: id.to_string(),
        command: text("command").or(std::env::var("SHELL").ok()).unwrap_or("sh".into()),
        args: message_field(arguments, "args")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|argument| argument.as_str().map(String::from))
            .collect(),
        folder: text("folder").or(folder.ok()).unwrap_or("/".into()),
        env: pairs("env")
            .filter_map(|(key, value)| Some((key.as_str()?.to_string(), value.as_str()?.to_string())))
            .collect(),
        rows: number("rows").unwrap_or(24) as u16,
        columns: number("columns").unwrap_or(80) as u16,
        limit: number("limit").unwrap_or(1 << 30),
        starts: old_record.as_ref().map_or(0, |record| record.starts),
        exit: old_record.as_ref().and_then(|record| record.exit.clone()),
        resizes: old_record.as_ref().map_or(0, |record| record.resizes),
    };
    let terminal = match old {
        Some(terminal) => {
            terminal.output.lock().unwrap().limit = record.limit;
            *terminal.record.lock().unwrap() = record;
            terminal
        }
        None => server.add(record)?,
    };
    // A new terminal whose command cannot start is not kept.
    if let Err(message) = server.launch(&terminal) {
        if old_record.is_none() {
            let id = terminal.record.lock().unwrap().id.clone();
            let _ = server.remove(&id);
        }
        return Err(message);
    }
    let record = terminal.record.lock().unwrap();
    Ok(describe(&record))
}

/// The terminal named by `address`, or `None` when the server holds no terminal with that id,
/// and the part of the address after the id.
fn find<'a>(server: &Server, address: &'a str) -> Result<(Option<Arc<Terminal>>, &'a str), String> {
    let mut parts = address.splitn(3, '/');
    let (Some("terminal"), Some(id), Some(part)) = (parts.next(), parts.next(), parts.next()) else {
        return Err(format!("{address} is not an address of a terminal"));
    };
    Ok((server.terminals.lock().unwrap().get(id).cloned(), part))
}

/// The current revision of `address`, which is 0 for a terminal that the server does not hold.
fn revision(server: &Server, address: &str) -> Result<u64, String> {
    let (terminal, part) = find(server, address)?;
    if !["output", "size", "status"].contains(&part) {
        return Err(format!("{address} has no revisions"));
    }
    let Some(terminal) = terminal else { return Ok(0) };
    let record = terminal.record.lock().unwrap();
    Ok(match part {
        "output" => terminal.output.lock().unwrap().end,
        "size" => record.resizes,
        _ => record.status_revision(),
    })
}

/// The value of the address `terminal/<id>/size`.
fn size(record: &Record) -> Vec<(&'static str, Value)> {
    vec![("rows", record.rows.into()), ("columns", record.columns.into())]
}

/// The value of the address `terminal/<id>/status`. A terminal that the server does not hold,
/// because no client started it since the server started, is absent.
fn status(record: Option<&Record>) -> Vec<(&'static str, Value)> {
    match record.map(|record| &record.exit) {
        None => vec![("state", "absent".into())],
        Some(None) => vec![("state", "running".into())],
        Some(Some(Exit::Code(code))) => vec![("state", "exited".into()), ("code", (*code).into())],
        Some(Some(Exit::Signal(signal))) => vec![("state", "exited".into()), ("signal", signal.as_str().into())],
    }
}

/// The fields of a scan reply whose value is a structure with the fields `fields`, as the Julia
/// host writes a structure: each field with its name, its kind, a summary and its value.
fn structure(fields: Vec<(&'static str, Value)>) -> Vec<(&'static str, Value)> {
    let total = fields.len();
    let field = |(name, value): (&str, Value)| {
        let kind = if value.is_str() { "text" } else { "scalar" };
        let summary = value.as_str().map_or(value.to_string(), String::from);
        map([("name", name.into()), ("kind", kind.into()), ("summary", summary.into()), ("value", value)])
    };
    vec![
        ("kind", "structure".into()),
        ("fields", Value::Array(fields.into_iter().map(field).collect())),
        ("total", total.into()),
    ]
}

/// One terminal as `terminal.start` and `terminal.list` give it.
fn describe(record: &Record) -> Value {
    let text = |text: &String| Value::from(text.as_str());
    map([
        ("id", text(&record.id)),
        ("command", text(&record.command)),
        ("args", Value::Array(record.args.iter().map(text).collect())),
        ("folder", text(&record.folder)),
        ("env", Value::Map(record.env.iter().map(|(key, value)| (text(key), text(value))).collect())),
        ("rows", record.rows.into()),
        ("columns", record.columns.into()),
        ("limit", record.limit.into()),
        ("status", map(status(Some(record)))),
    ])
}

/// An error message, with the request or the address that it answers.
fn failure(request: Option<Value>, address: Option<&str>, message: String) -> Value {
    let mut fields = vec![("op", "error".into()), ("message", message.into())];
    fields.extend(request.map(|request| ("request", request)));
    fields.extend(address.map(|address| ("address", address.into())));
    map(fields)
}

/// A MessagePack map with text keys.
fn map(fields: impl IntoIterator<Item = (&'static str, Value)>) -> Value {
    Value::Map(fields.into_iter().map(|(key, value)| (key.into(), value)).collect())
}

/// The value of the field `key` of a MessagePack map.
fn message_field<'a>(message: &'a Value, key: &str) -> Option<&'a Value> {
    let fields = message.as_map()?;
    fields.iter().find(|(name, _)| name.as_str() == Some(key)).map(|(_, value)| value)
}
