//! The runtime interface for web pages, over a WebSocket.
//!
//! Each message from a page is a MessagePack map. `op` names the operation, and the page gives
//! each subscription, read and request a number `id` of its own:
//!
//! ```text
//!     { op: "subscribe", id, address }        { op: "read", id, address, part }
//!     { op: "unsubscribe", id }               { op: "request", id, address, name, arguments }
//!     { op: "write", address, value }
//! ```
//!
//! An answer is a MessagePack map too: the reply of the host as the host sent it, a map with
//! `op: "error"` and a `message`, or, for a subscription, a map with each `revision`. It travels in
//! parts of at most 1 MB, each a message of its own: the `id` as 4 little-endian bytes, a byte that
//! is 1 in the last part, and the bytes of the part. The answers that wait take turns, one part
//! each, so a small answer waits for no large one.

use crate::{Reply, Router};
use futures_util::{SinkExt, StreamExt};
use rmpv::Value;
use std::collections::{HashMap, VecDeque};
use std::net::TcpListener;
use std::sync::Arc;
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::protocol::{Message, WebSocketConfig};

const PART: usize = 1 << 20;

fn map(fields: Vec<(&str, Value)>) -> Vec<u8> {
    let mut bytes = Vec::new();
    let map = Value::Map(fields.into_iter().map(|(name, value)| (name.into(), value)).collect());
    rmpv::encode::write_value(&mut bytes, &map).expect("a vector takes every write");
    bytes
}

/// Connect the pages that reach `listener` to the hosts of `router`, on a thread of its own.
pub fn listen(router: Arc<Router>, listener: TcpListener) {
    std::thread::spawn(move || {
        let runtime = tokio::runtime::Builder::new_current_thread().enable_io().build().expect("the runtime starts");
        runtime.block_on(async {
            listener.set_nonblocking(true).expect("the listener does not block");
            let listener = tokio::net::TcpListener::from_std(listener).expect("the listener listens");
            loop {
                let Ok((stream, _)) = listener.accept().await else { continue };
                tokio::spawn(serve(router.clone(), stream));
            }
        })
    });
}

/// Serve one page until its connection ends, which also ends its subscriptions.
async fn serve(router: Arc<Router>, stream: tokio::net::TcpStream) {
    // A small message leaves at once.
    let _ = stream.set_nodelay(true);
    let config = WebSocketConfig::default().max_message_size(None).max_frame_size(None);
    let Ok(socket) = tokio_tungstenite::accept_async_with_config(stream, Some(config)).await else { return };
    let (mut to_page, mut from_page) = socket.split();

    let (answers, mut waiting) = mpsc::unbounded_channel::<(u32, Vec<u8>)>();
    let sending = tokio::spawn(async move {
        // The answers to send, with the number of their bytes already sent.
        let mut turns: VecDeque<(u32, Vec<u8>, usize)> = VecDeque::new();
        loop {
            if turns.is_empty() {
                let Some((id, bytes)) = waiting.recv().await else { return };
                turns.push_back((id, bytes, 0));
            }
            while let Ok((id, bytes)) = waiting.try_recv() {
                turns.push_back((id, bytes, 0));
            }
            let (id, bytes, sent) = turns.pop_front().expect("an answer waits");
            let end = bytes.len().min(sent + PART);
            let mut part = Vec::with_capacity(5 + end - sent);
            part.extend(id.to_le_bytes());
            part.push((end == bytes.len()) as u8);
            part.extend(&bytes[sent..end]);
            if to_page.send(Message::binary(part)).await.is_err() { return }
            if end < bytes.len() {
                turns.push_back((id, bytes, end));
            }
        }
    });

    // The number that the router gave each subscription, by the number of the page.
    let mut subscriptions: HashMap<u32, u64> = HashMap::new();
    while let Some(Ok(message)) = from_page.next().await {
        let Message::Binary(bytes) = message else { continue };
        let Ok(Value::Map(fields)) = rmpv::decode::read_value(&mut &bytes[..]) else { continue };
        let mut fields: HashMap<String, Value> = fields.into_iter().filter_map(|(name, value)| Some((name.as_str()?.to_string(), value))).collect();
        let mut take = |name: &str| fields.remove(name).unwrap_or(Value::Nil);
        let (op, id, address) = (take("op"), take("id").as_u64().unwrap_or_default() as u32, take("address"));
        let address = address.as_str().unwrap_or_default();

        let answers = answers.clone();
        let answer = move |reply: Reply| {
            // A page that left takes no answer.
            let _ = answers.send((id, reply.unwrap_or_else(|message| map(vec![("op", "error".into()), ("message", message.into())]))));
        };
        match op.as_str().unwrap_or_default() {
            "subscribe" => {
                let told = answer.clone();
                match router.subscribe(address, move |revision| told(Ok(map(vec![("revision", revision.into())])))) {
                    Ok(number) => drop(subscriptions.insert(id, number)),
                    Err(message) => answer(Err(message)),
                }
            }
            "unsubscribe" => subscriptions.remove(&id).into_iter().for_each(|number| router.unsubscribe(number)),
            "read" => router.read(address, &take("part"), answer),
            "request" => router.request(address, take("name").as_str().unwrap_or_default(), take("arguments"), answer),
            "write" => drop(router.write(address, take("value"))),
            other => answer(Err(format!("The runtime interface has no operation '{other}'"))),
        }
    }
    subscriptions.into_values().for_each(|number| router.unsubscribe(number));
    sending.abort();
}
