//! Measures the router against the Julia host of `measure_host.jl`: the time from a `write!` in
//! Julia to the call of a subscriber, the round trip of a read of 50 rows, and the read of a
//! table of 100 000 rows and 10 columns. It prints the numbers and checks nothing:
//!
//!     cargo test --release -p databrowser-router --test measure -- --ignored --nocapture

use databrowser_router::{Host, Router};
use rmpv::Value;
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// The bytes of the reply to a read.
fn read(router: &Router, address: &str, part: &Value) -> Vec<u8> {
    let (sender, receiver) = mpsc::channel();
    router.read(address, part, move |reply| sender.send(reply).unwrap());
    receiver.recv_timeout(Duration::from_secs(120)).unwrap().unwrap()
}

fn median(mut times: Vec<f64>) -> f64 {
    times.sort_by(f64::total_cmp);
    times[times.len() / 2]
}

#[test]
#[ignore]
fn measure() {
    let folder = std::env::temp_dir().join(format!("databrowser-measure-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let mut julia = Command::new("julia")
        .arg(format!("--project={}", root.display()))
        .args(["--threads=auto", concat!(env!("CARGO_MANIFEST_DIR"), "/tests/measure_host.jl")])
        .arg(&folder)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = julia.stdin.take().unwrap();
    let mut lines = BufReader::new(julia.stdout.take().unwrap()).lines();
    let sockets = lines.find_map(|line| line.unwrap().strip_prefix("Runtime interface at ").map(String::from)).unwrap();
    let router = Router::new(vec![Host { prefix: "".into(), socket: format!("{sockets}-host.sock").into(), start: None }]);

    // The workspace computes the wide table while an address subscribes to it.
    let wide = "view/wide/input/rows";
    let subscription = router.subscribe(wide, |_| ()).unwrap();
    let rows = |first: u64, last: u64| Value::Map(vec![("rows".into(), Value::Array(vec![first.into(), last.into()]))]);
    loop {
        let reply = rmpv::decode::read_value(&mut &read(&router, wide, &rows(0, 1))[..]).unwrap();
        let field = |name: &str| reply.as_map().unwrap().iter().find(|(key, _)| key.as_str() == Some(name)).map(|(_, value)| value.clone());
        if field("total").and_then(|total| total.as_u64()) == Some(100_000) && field("working") == Some(false.into()) { break }
        std::thread::sleep(Duration::from_millis(200));
    }

    // The time at which each revision of the state reaches its subscriber.
    let arrivals = Arc::new(Mutex::new(Vec::<(u64, f64)>::new()));
    let seen = arrivals.clone();
    router.subscribe("view/table/state/scrollTop", move |revision| {
        seen.lock().unwrap().push((revision, SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs_f64()));
    }).unwrap();

    // The first round lets Julia compile.
    for round in ["first", "measured"] {
        writeln!(input, "300").unwrap();
        let line = lines.next().unwrap().unwrap();
        let (before, times) = line.split_once(' ').unwrap();
        let before: u64 = before.parse().unwrap();
        std::thread::sleep(Duration::from_millis(300));
        let arrivals = std::mem::take(&mut *arrivals.lock().unwrap());
        let delays: Vec<f64> = times.split(',').enumerate().filter_map(|(i, written)| {
            let arrived = arrivals.iter().find(|(revision, _)| *revision == before + 1 + i as u64)?.1;
            Some((arrived - written.parse::<f64>().unwrap()) * 1e3)
        }).collect();

        let small: Vec<f64> = (0..1000).map(|_| {
            let start = Instant::now();
            read(&router, wide, &rows(0, 50));
            start.elapsed().as_secs_f64() * 1e3
        }).collect();
        let mut bytes = 0;
        let large: Vec<f64> = (0..20).map(|_| {
            let start = Instant::now();
            bytes = read(&router, wide, &Value::Nil).len();
            start.elapsed().as_secs_f64() * 1e3
        }).collect();
        if round == "measured" {
            println!("write! to subscriber: median {:.3} ms, {} of 300 revisions seen", median(delays.clone()), delays.len());
            println!("read of 50 rows: median {:.3} ms", median(small));
            let time = median(large);
            println!("read of 100000 x 10: median {:.2} ms, {} bytes, {:.0} MB/s", time, bytes, bytes as f64 / 1e6 / (time / 1e3));
        }
    }
    router.unsubscribe(subscription);
    // The host ends, and removes its socket, at the end of its standard input.
    drop(input);
    julia.wait().unwrap();
    std::fs::remove_dir_all(&folder).unwrap();
}
