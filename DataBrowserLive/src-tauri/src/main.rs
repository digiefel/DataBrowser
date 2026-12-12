// The Tauri client: one OS window that loads the shell, and the Rust side of the runtime
// interface. The page reaches the workspace only through a WebSocket, as a page in a browser does,
// and the router sends each address to the host that owns it:
//
//     page ── WebSocket ──▶ Router ──┬── Unix socket ──▶ Julia host
//                                    └── Unix socket ──▶ terminal server
//
// TODO: several OS windows.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use databrowser_router::{websocket, workspace_hosts, Router};
use std::sync::Arc;

fn main() {
    // A free port, so that several clients can run. The page gets its address before it loads.
    let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).expect("a port is free");
    let address = listener.local_addr().expect("the listener has an address");
    websocket::listen(Arc::new(Router::new(workspace_hosts())), listener);

    tauri::Builder::default()
        .setup(move |app| {
            tauri::WebviewWindowBuilder::new(app, "main", tauri::WebviewUrl::default())
                .title("DataBrowser")
                .inner_size(1200.0, 800.0)
                .initialization_script(format!("window.databrowser = 'ws://{address}'"))
                .build()?;
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("failed to start the Tauri client");
}
