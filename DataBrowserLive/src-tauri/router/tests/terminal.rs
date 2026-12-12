//! Checks the router against the terminal server: the router starts the real program on a
//! temporary folder at the first message for a terminal, and starts it again when it ends.

use databrowser_router::{Host, Router};
use rmpv::Value;
use std::process::Command;
use std::sync::mpsc;
use std::time::Duration;

const WAIT: Duration = Duration::from_secs(20);

fn field<'a>(map: &'a Value, name: &str) -> &'a Value {
    let fields = map.as_map().unwrap();
    &fields.iter().find(|(key, _)| key.as_str() == Some(name)).unwrap_or_else(|| panic!("the reply has '{name}'")).1
}

/// The reply to a read, as a MessagePack map.
fn read(router: &Router, address: &str, part: Value) -> Value {
    let (sender, receiver) = mpsc::channel();
    router.read(address, &part, move |reply| sender.send(reply).unwrap());
    let bytes = receiver.recv_timeout(WAIT).expect("the server answers a read").unwrap();
    rmpv::decode::read_value(&mut &bytes[..]).unwrap()
}

/// The result of a request.
fn request(router: &Router, address: &str, name: &str, arguments: Value) -> Value {
    let (sender, receiver) = mpsc::channel();
    router.request(address, name, arguments, move |reply| sender.send(reply).unwrap());
    let bytes = receiver.recv_timeout(WAIT).expect("the server answers a request").unwrap();
    field(&rmpv::decode::read_value(&mut &bytes[..]).unwrap(), "result").clone()
}

/// The state of the terminal `a`.
fn state(router: &Router) -> String {
    let status = read(router, "terminal/a/status", Value::Nil);
    field(&field(&status, "fields").as_array().unwrap()[0], "value").as_str().unwrap().to_string()
}

/// The output of the terminal `a` from the position `from`, once it holds `text`, and the position after it.
fn output(router: &Router, from: u64, text: &str) -> (Vec<u8>, u64) {
    let mut bytes = Vec::new();
    for _ in 0..200 {
        let part = Value::Map(vec![("range".into(), Value::Array(vec![(from + bytes.len() as u64).into(), u64::MAX.into()]))]);
        bytes.extend(field(&read(router, "terminal/a/output", part), "bytes").as_slice().unwrap());
        if String::from_utf8_lossy(&bytes).contains(text) {
            let end = from + bytes.len() as u64;
            return (bytes, end);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    panic!("the output never holds '{text}'");
}

#[test]
fn starts_the_terminal_server_and_reaches_a_terminal() {
    // The program of the server is built beside the program of this check.
    assert!(Command::new(env!("CARGO")).args(["build", "-p", "terminal-server"]).status().unwrap().success());
    let program = std::env::current_exe().unwrap().parent().unwrap().with_file_name("terminal-server");
    let folder = std::env::temp_dir().join(format!("databrowser-router-terminal-{}", std::process::id()));
    let socket = folder.join("terminal.sock");
    let start = {
        let (folder, socket) = (folder.clone(), socket.clone());
        move || drop(Command::new(&program).arg("--folder").arg(&folder).arg("--socket").arg(&socket).spawn().unwrap())
    };
    let router = Router::new(vec![Host { prefix: "terminal/".into(), socket, start: Some(Box::new(start)) }]);

    // No message was sent, so no server runs.
    std::thread::sleep(Duration::from_millis(500));
    assert!(!folder.exists());

    // The first request starts the server, and reaches it once it listens.
    let sh = Value::Map(vec![("command".into(), "sh".into())]);
    request(&router, "terminal/a", "terminal.start", sh.clone());
    let (sender, revisions) = mpsc::channel();
    let subscription = router.subscribe("terminal/a/status", move |revision| sender.send(revision).unwrap()).unwrap();
    assert!(revisions.recv_timeout(WAIT).unwrap() > 0);
    router.write("terminal/a/input", Value::Binary(b"echo o''ne\n".to_vec())).unwrap();
    let (old, end) = output(&router, 0, "one");

    // After the server ends, the router starts it again. The new server does not hold the
    // terminal: the subscriber gets the revision 0, and the same request starts a new process,
    // whose output follows the old one.
    request(&router, "terminal/", "server.stop", Value::Nil);
    while revisions.recv_timeout(WAIT).unwrap() != 0 {}
    assert_eq!(state(&router), "absent");
    request(&router, "terminal/a", "terminal.start", sh);
    assert_eq!(state(&router), "running");
    assert_eq!(output(&router, 0, "one").0[..old.len()], old);
    router.write("terminal/a/input", Value::Binary(b"echo t''wo\n".to_vec())).unwrap();
    output(&router, end, "two");

    router.unsubscribe(subscription);
    request(&router, "terminal/a", "terminal.stop", Value::Nil);
    std::fs::remove_dir_all(&folder).unwrap();
}
