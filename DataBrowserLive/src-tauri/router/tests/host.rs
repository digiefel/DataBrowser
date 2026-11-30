//! Checks the router against the Julia host: starts `DataBrowserLive/test/host.jl` on a temporary folder,
//! and reaches it through the socket named in that folder. A second host, which this file runs itself,
//! owns the prefix `other/`.

use databrowser_router::{Host, Router};
use rmpv::Value;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixListener;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

const WAIT: Duration = Duration::from_secs(120);

/// The process of the Julia host, which ends with the check.
struct Julia(Child);

impl Drop for Julia {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// Start the Julia host on `folder`, and return once it serves.
fn julia(folder: &Path) -> Julia {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let mut host = Command::new("julia")
        .args(["--project=examples", "--threads=auto", "DataBrowserLive/test/host.jl"])
        .arg(folder)
        .current_dir(root)
        .stdout(Stdio::piped())
        .spawn()
        .expect("julia starts");
    let mut lines = BufReader::new(host.stdout.take().unwrap()).lines();
    assert!(lines.any(|line| line.unwrap().starts_with("Runtime interface")), "the host serves");
    Julia(host)
}

/// The reply to a read, as a MessagePack map.
fn read(router: &Router, address: &str, part: Value) -> Result<Value, String> {
    let (sender, receiver) = mpsc::channel();
    router.read(address, &part, move |reply| sender.send(reply).unwrap());
    let bytes = receiver.recv_timeout(WAIT).expect("the host answers a read")?;
    Ok(rmpv::decode::read_value(&mut &bytes[..]).unwrap())
}

fn field<'a>(map: &'a Value, name: &str) -> &'a Value {
    let fields = map.as_map().unwrap();
    &fields.iter().find(|(key, _)| key.as_str() == Some(name)).unwrap_or_else(|| panic!("the reply has '{name}'")).1
}

#[test]
fn reaches_the_julia_host() {
    let folder = std::env::temp_dir().join(format!("databrowser-router-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    let host = julia(&folder);

    // A host that answers each read with its name.
    let other = UnixListener::bind(folder.join("other.sock")).unwrap();
    std::thread::spawn(move || {
        let (mut stream, _) = other.accept().unwrap();
        loop {
            let mut length = [0; 4];
            if stream.read_exact(&mut length).is_err() { return }
            let mut bytes = vec![0; u32::from_le_bytes(length) as usize];
            stream.read_exact(&mut bytes).unwrap();
            let message = rmpv::decode::read_value(&mut &bytes[..]).unwrap();
            if field(&message, "op").as_str() != Some("read") { continue }
            let reply = Value::Map(vec![("op".into(), "read".into()), ("request".into(), field(&message, "request").clone()), ("host".into(), "other".into())]);
            let mut bytes = Vec::new();
            rmpv::encode::write_value(&mut bytes, &reply).unwrap();
            stream.write_all(&(bytes.len() as u32).to_le_bytes()).unwrap();
            stream.write_all(&bytes).unwrap();
        }
    });

    let router = Router::new(vec![
        Host { prefix: "".into(), socket: folder.join("databrowser.socket"), start: None },
        Host { prefix: "other/".into(), socket: folder.join("other.sock"), start: None },
    ]);

    // Each address reaches the host that owns it.
    let views = read(&router, "views", Value::Nil).unwrap();
    assert_eq!(field(&views, "total").as_u64(), Some(3));
    // The table is binary, and starts as an Arrow IPC stream does.
    assert_eq!(&field(&views, "table").as_slice().unwrap()[..4], [0xff; 4]);
    assert_eq!(field(&read(&router, "other/value", Value::Nil).unwrap(), "host").as_str(), Some("other"));

    // A part of a table: one row and one column.
    let part = Value::Map(vec![("rows".into(), Value::Array(vec![0.into(), 1.into()])), ("columns".into(), Value::Array(vec!["id".into()]))]);
    let rows = read(&router, "view/table/input/rows", part).unwrap();
    assert!(field(&rows, "total").as_u64() >= Some(1));

    // A read that fails gives the message of the host.
    assert!(read(&router, "view/missing/input/rows", Value::Nil).is_err());

    // A subscriber gets the revision at once, and a later one after a write. A second subscriber
    // of the same address starts from the revision that the router knows.
    let address = "view/table/state/scrollTop";
    let (sender, revisions) = mpsc::channel();
    let first = router.subscribe(address, { let sender = sender.clone(); move |revision| sender.send(revision).unwrap() }).unwrap();
    let before = revisions.recv_timeout(WAIT).unwrap();
    router.write(address, 240.0.into()).unwrap();
    let after = revisions.recv_timeout(WAIT).unwrap();
    assert!(after > before);
    let (again, known) = mpsc::channel();
    let second = router.subscribe(address, move |revision| again.send(revision).unwrap()).unwrap();
    assert_eq!(known.recv_timeout(WAIT).unwrap(), after);
    router.unsubscribe(second);

    // When the host starts again, the router connects again: the subscriber is called, and a read
    // made while the host was away gets its reply.
    drop(host);
    let (sender, reply) = mpsc::channel();
    router.read(address, &Value::Nil, move |reply| sender.send(reply).unwrap());
    let _host = julia(&folder);
    revisions.recv_timeout(WAIT).unwrap();
    reply.recv_timeout(WAIT).unwrap().unwrap();

    router.unsubscribe(first);
    std::fs::remove_dir_all(&folder).unwrap();
}
