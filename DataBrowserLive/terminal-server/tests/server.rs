//! Tests that start the real server on a temporary folder and talk to it over its socket.

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::thread::sleep;
use std::time::{Duration, Instant};

use rmpv::Value;

/// Start the server on `folder` and wait until its socket answers.
fn serve(folder: &Path) -> Child {
    let server = Command::new(env!("CARGO_BIN_EXE_terminal-server"))
        .arg("--folder")
        .arg(folder)
        .arg("--socket")
        .arg(folder.join("terminal.sock"))
        .spawn()
        .unwrap();
    while connect(folder).is_none() {
        sleep(Duration::from_millis(10));
    }
    server
}

/// A connection to the server of `folder`, whose socket is in that folder.
fn connect(folder: &Path) -> Option<UnixStream> {
    UnixStream::connect(folder.join("terminal.sock")).ok()
}

/// End the server and delete its folder.
fn finish(mut server: Child, folder: &Path) {
    server.kill().unwrap();
    server.wait().unwrap();
    std::fs::remove_dir_all(folder).unwrap();
}

/// A new empty folder for the test `name`.
fn folder(name: &str) -> PathBuf {
    let folder = std::env::temp_dir().join(format!("ts-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    folder
}

/// A MessagePack map with text keys.
fn map<const N: usize>(fields: [(&str, Value); N]) -> Value {
    Value::Map(fields.into_iter().map(|(key, value)| (key.into(), value)).collect())
}

/// The value of the field `key` of a MessagePack map.
fn field<'a>(message: &'a Value, key: &str) -> &'a Value {
    let fields = message.as_map().unwrap();
    &fields.iter().find(|(name, _)| name.as_str() == Some(key)).expect(key).1
}

/// One connection to the server.
struct Client {
    socket: UnixStream,
    /// The frames read while waiting for a frame with another op.
    waiting: Vec<Value>,
}

impl Client {
    fn connect(folder: &Path) -> Client {
        Client { socket: connect(folder).unwrap(), waiting: Vec::new() }
    }

    /// Send one frame.
    fn send<const N: usize>(&mut self, fields: [(&str, Value); N]) {
        let mut frame = Vec::new();
        rmpv::encode::write_value(&mut frame, &map(fields)).unwrap();
        self.socket.write_all(&(frame.len() as u32).to_le_bytes()).unwrap();
        self.socket.write_all(&frame).unwrap();
    }

    /// Give the oldest frame with the op `op`, reading frames until one arrives.
    fn receive(&mut self, op: &str) -> Value {
        let is = |message: &Value| field(message, "op").as_str() == Some(op);
        loop {
            if let Some(index) = self.waiting.iter().position(is) {
                return self.waiting.remove(index);
            }
            let mut length = [0; 4];
            self.socket.read_exact(&mut length).unwrap();
            let mut frame = vec![0; u32::from_le_bytes(length) as usize];
            self.socket.read_exact(&mut frame).unwrap();
            let message = rmpv::decode::read_value(&mut &frame[..]).unwrap();
            assert!(field(&message, "op").as_str() != Some("error"), "{message}");
            self.waiting.push(message);
        }
    }

    /// Start the terminal `id` with a command and a limit for its output.
    fn start(&mut self, id: &str, command: &str, args: &[&str], limit: u64) {
        let args = Value::Array(args.iter().map(|&argument| argument.into()).collect());
        let arguments = map([("command", command.into()), ("args", args), ("limit", limit.into())]);
        self.send([
            ("op", "request".into()),
            ("request", 1.into()),
            ("address", format!("terminal/{id}").into()),
            ("name", "terminal.start".into()),
            ("arguments", arguments),
        ]);
        self.receive("reply");
    }

    /// Type `text` into the terminal `id`.
    fn write(&mut self, id: &str, text: &str) {
        let address = format!("terminal/{id}/input");
        let value = Value::Binary(text.as_bytes().to_vec());
        self.send([("op", "write".into()), ("address", address.into()), ("value", value)]);
    }

    /// Read the positions `from..to` of the output of the terminal `id`.
    /// The result is the revision, the first position kept and the bytes.
    fn read(&mut self, id: &str, from: u64, to: u64) -> (u64, u64, Vec<u8>) {
        let address = format!("terminal/{id}/output");
        self.send([
            ("op", "read".into()),
            ("request", 2.into()),
            ("address", address.into()),
            ("range", Value::Array(vec![from.into(), to.into()])),
        ]);
        let reply = self.receive("read");
        let number = |key| field(&reply, key).as_u64().unwrap();
        (number("revision"), number("start"), field(&reply, "bytes").as_slice().unwrap().to_vec())
    }

    /// Wait until the output of the terminal `id` from the position `from` contains `text`.
    /// The result is the output read and the position after it.
    fn wait_for(&mut self, id: &str, from: u64, text: &str) -> (Vec<u8>, u64) {
        let address = format!("terminal/{id}/output");
        self.send([("op", "subscribe".into()), ("address", address.as_str().into())]);
        let mut output = Vec::new();
        while !String::from_utf8_lossy(&output).contains(text) {
            let revision = field(&self.receive("revision"), "revision").as_u64().unwrap();
            let position = from + output.len() as u64;
            output.extend(self.read(id, position, revision).2);
        }
        self.send([("op", "unsubscribe".into()), ("address", address.into())]);
        let end = from + output.len() as u64;
        (output, end)
    }

    /// The status of the terminal `id`: the value of each field, by its name.
    fn status(&mut self, id: &str) -> Vec<(String, Value)> {
        let address = format!("terminal/{id}/status");
        self.send([("op", "read".into()), ("request", 3.into()), ("address", address.into())]);
        let reply = self.receive("read");
        let fields = field(&reply, "fields").as_array().unwrap().iter();
        fields.map(|entry| (field(entry, "name").as_str().unwrap().to_string(), field(entry, "value").clone())).collect()
    }

    /// Wait until the process of the terminal `id` has exited. The result is its status.
    fn wait_for_exit(&mut self, id: &str) -> Vec<(String, Value)> {
        let address = format!("terminal/{id}/status");
        self.send([("op", "subscribe".into()), ("address", address.into())]);
        loop {
            self.receive("revision");
            let status = self.status(id);
            if status[0].1.as_str() == Some("exited") {
                return status;
            }
        }
    }
}

#[test]
fn two_clients_read_the_output_by_position() {
    let folder = folder("echo");
    let server = serve(&folder);
    let mut first = Client::connect(&folder);
    first.start("a", "sh", &[], 0);
    first.write("a", "echo hel''lo\n");
    let (output, end) = first.wait_for("a", 0, "hello");

    let mut second = Client::connect(&folder);
    assert_eq!(second.read("a", 0, end).2, output);
    finish(server, &folder);
}

#[test]
fn output_beyond_the_limit_drops_the_oldest_blocks() {
    let folder = folder("limit");
    let server = serve(&folder);
    let mut client = Client::connect(&folder);
    let limit = 8 << 20;
    // `cat` writes large pieces; `head` alone writes to a terminal line by line, which is slow.
    client.start("a", "sh", &["-c", "yes | head -c 30000000 | cat"], limit);
    client.wait_for_exit("a");

    let (revision, start, bytes) = client.read("a", 0, 100);
    assert!(start > 0 && revision - start <= limit && bytes.is_empty());
    assert_eq!(client.read("a", start - 2, start + 4).2.len(), 4);
    finish(server, &folder);
}

#[test]
fn a_restarted_server_keeps_the_output_and_starts_a_new_process() {
    let folder = folder("restart");
    let mut server = serve(&folder);
    let mut client = Client::connect(&folder);
    client.start("a", "sh", &[], 0);
    client.write("a", "echo o''ne\n");
    let (old, end) = client.wait_for("a", 0, "one");
    server.kill().unwrap();
    server.wait().unwrap();

    // The new server holds no terminal until a client starts it again with the same request.
    let server = serve(&folder);
    let mut client = Client::connect(&folder);
    assert_eq!(client.status("a")[0].1.as_str(), Some("absent"));
    client.start("a", "sh", &[], 0);
    assert_eq!(client.read("a", 0, end).2, old);
    client.write("a", "echo t''wo\n");
    client.wait_for("a", end, "two");
    finish(server, &folder);
}

#[test]
fn input_that_a_process_does_not_read_delays_no_other_message() {
    let folder = folder("input");
    let server = serve(&folder);
    let mut client = Client::connect(&folder);
    // Out of line mode, a PTY takes about 1 KiB of input that its process does not read, and a
    // write of more waits. `sleep` reads nothing.
    client.start("a", "sh", &["-c", "stty -icanon -echo; echo rea''dy; sleep 30"], 0);
    client.wait_for("a", 0, "ready");
    client.write("a", &"x".repeat(1 << 20));
    client.socket.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    assert_eq!(client.status("a")[0].1.as_str(), Some("running"));
    finish(server, &folder);
}

#[test]
fn a_process_ended_by_a_signal_reports_the_signal() {
    let folder = folder("signal");
    let server = serve(&folder);
    let mut client = Client::connect(&folder);
    client.start("a", "sh", &["-c", "kill -TERM $$"], 0);
    let status = client.wait_for_exit("a");
    assert_eq!(status[1].0, "signal");
    assert!(status[1].1.as_str().unwrap().starts_with("Terminated"));
    finish(server, &folder);
}

/// Run with `cargo test --release -- --ignored --nocapture`. It prints the two measurements.
#[test]
#[ignore]
fn large_output_stays_on_disk() {
    let folder = folder("large");
    let server = serve(&folder);
    let mut client = Client::connect(&folder);
    let size: u64 = 200 << 20;
    client.start("a", "sh", &["-c", &format!("yes | head -c {size} | cat")], 0);
    client.wait_for_exit("a");

    // The resident memory of the server, as `ps` gives it in KiB.
    let ps = Command::new("ps").args(["-o", "rss=", "-p", &server.id().to_string()]).output().unwrap();
    let memory: u64 = String::from_utf8_lossy(&ps.stdout).trim().parse().unwrap();
    println!("resident memory of the server: {:.1} MiB", memory as f64 / 1024.0);
    assert!(memory < 64 << 10);

    // A terminal turns each line end into two bytes, so the output is larger than `size`.
    let revision = client.read("a", 0, 0).0;
    assert!(revision >= size);
    let clock = Instant::now();
    let middle = client.read("a", revision / 2, revision / 2 + (64 << 10)).2;
    println!("read of 64 KiB in the middle: {:?}", clock.elapsed());
    assert_eq!(middle.len(), 64 << 10);
    assert_eq!(client.read("a", revision - 3, revision).2, b"y\r\n");
    finish(server, &folder);
}
