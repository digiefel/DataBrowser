// The Tauri client: one OS window that loads the shell, and the Rust side of the runtime
// interface. The webview reaches the workspace only through the four commands below, and the
// router sends each address to the host that owns it:
//
//     webview ── subscribe, unsubscribe, scan, write ──▶ Router ── Unix socket ──▶ Julia host
//
// TODO: several OS windows, libghostty for terminals, a native wgpu surface for the plot view.
// TODO: a page that reloads leaves its subscriptions in the router.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use databrowser_router::{Host, Router};
use tauri::ipc::{Channel, Response};
use tauri::State;

/// Send the current revision of `address` on `on_revision`, and again each new revision. The
/// number returned ends the subscription, with `unsubscribe`.
#[tauri::command]
async fn subscribe(router: State<'_, Router>, address: String, on_revision: Channel<u64>) -> Result<u64, String> {
    router.subscribe(&address, move |revision| {
        // A webview that closed takes no revision.
        let _ = on_revision.send(revision);
    })
}

#[tauri::command]
async fn unsubscribe(router: State<'_, Router>, id: u64) -> Result<(), String> {
    router.unsubscribe(id);
    Ok(())
}

/// The reply of the host to a scan of `part` of the value at `address`: the bytes of its
/// MessagePack map, which reach the webview as they are, in an `ArrayBuffer`.
#[tauri::command]
async fn scan(router: State<'_, Router>, address: String, part: rmpv::Value) -> Result<Response, String> {
    let (sender, mut receiver) = tauri::async_runtime::channel(1);
    router.scan(&address, &part, move |reply| {
        let _ = sender.try_send(reply);
    });
    receiver.recv().await.ok_or("The client closed")?.map(Response::new)
}

#[tauri::command]
async fn write(router: State<'_, Router>, address: String, value: rmpv::Value) -> Result<(), String> {
    router.write(&address, value)
}

fn main() {
    // The folder of the workspace, which holds `databrowser.toml` and `databrowser.socket`, the
    // file with the path of the socket of the Julia host.
    let folder = std::path::PathBuf::from(std::env::var("DATABROWSER_WORKSPACE").unwrap_or_else(|_| ".".into()));
    // The hosts, each with the prefix of the addresses that it owns.
    // TODO: the terminal server (`../terminal-server`), with the prefix "terminal/". The client
    // starts it with `--folder` and a short `--socket`, and the router needs its op `request`,
    // which starts a terminal.
    let hosts = vec![Host { prefix: "".into(), socket: folder.join("databrowser.socket") }];

    tauri::Builder::default()
        .manage(Router::new(hosts))
        .invoke_handler(tauri::generate_handler![subscribe, unsubscribe, scan, write])
        .setup(|app| {
            tauri::WebviewWindowBuilder::new(app, "main", tauri::WebviewUrl::default())
                .title("DataBrowser")
                .inner_size(1200.0, 800.0)
                .build()?;
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("failed to start the Tauri client");
}
