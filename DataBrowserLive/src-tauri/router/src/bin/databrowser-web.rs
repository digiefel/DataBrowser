//! Connects web pages to a workspace, without the desktop client:
//!
//! ```text
//!     DATABROWSER_WORKSPACE=FOLDER DATABROWSER_SOCKETS=SOCKETS databrowser-web [PORT]
//! ```
//!
//! In Julia, `FOLDER` is `workspace.folder`, and `SOCKETS` is `DataBrowser.sockets(workspace)`. The program serves the runtime interface at
//! `ws://localhost:PORT`. The port is 1421 unless one is given, and 0 takes a free port.
// TODO: also serve the files of the page. Today Vite serves them, with `npm run dev`.

use databrowser_router::{websocket, workspace_hosts, Router};
use std::net::TcpListener;
use std::sync::Arc;

fn main() {
    let port = std::env::args().nth(1).map_or(1421, |port| port.parse().expect("the port is a number"));
    let listener = TcpListener::bind(("127.0.0.1", port)).expect("the port is free");
    println!("Runtime interface at ws://{}", listener.local_addr().expect("the listener has an address"));
    websocket::listen(Arc::new(Router::new(workspace_hosts())), listener);
    loop {
        std::thread::park();
    }
}
