// The Tauri client: one OS window that loads the shell, and the Rust side of the runtime
// interface. The webview reaches the workspace only through the five commands below, and the
// router sends each address to the host that owns it:
//
//     webview ── subscribe, unsubscribe, ──▶ Router ──┬── Unix socket ──▶ Julia host
//                scan, write, request                 └── Unix socket ──▶ terminal server
//
// TODO: several OS windows, a native wgpu surface for the plot view.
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

/// The reply of the host that owns `address` to the request `name` with `arguments`: the bytes of
/// its MessagePack map, whose field `result` holds the result.
#[tauri::command]
async fn request(router: State<'_, Router>, address: String, name: String, arguments: rmpv::Value) -> Result<Response, String> {
    let (sender, mut receiver) = tauri::async_runtime::channel(1);
    router.request(&address, &name, arguments, move |reply| {
        let _ = sender.try_send(reply);
    });
    receiver.recv().await.ok_or("The client closed")?.map(Response::new)
}

fn main() {
    // The folder of the workspace, which holds `databrowser.toml` and `databrowser.socket`, the
    // file with the path of the socket of the Julia host.
    let folder = std::path::PathBuf::from(std::env::var("DATABROWSER_WORKSPACE").unwrap_or_else(|_| ".".into()));
    // The terminal server keeps the output of the terminals of the workspace in a folder beside
    // `databrowser.toml`, and writes the path of its socket there. A terminal without a folder of
    // its own starts in the folder of the workspace. The program is the file `terminal-server`
    // beside this one.
    // TODO: bundle the terminal server with the application.
    let terminals = folder.join("databrowser.terminals");
    let start_terminals = {
        let (workspace, terminals) = (folder.clone(), terminals.clone());
        move || {
            let program = std::env::current_exe().expect("the client has a path").with_file_name("terminal-server");
            match std::process::Command::new(&program).arg("--folder").arg(&terminals).current_dir(&workspace).spawn() {
                // The server leaves the session of the client, and this thread takes its exit.
                Ok(mut server) => drop(std::thread::spawn(move || server.wait())),
                Err(error) => eprintln!("{} does not start: {error}", program.display()),
            }
        }
    };
    // The hosts, each with the prefix of the addresses that it owns.
    let hosts = vec![
        Host { prefix: "".into(), socket: folder.join("databrowser.socket"), start: None },
        Host { prefix: "terminal/".into(), socket: terminals.join("terminal.socket"), start: Some(Box::new(start_terminals)) },
    ];

    tauri::Builder::default()
        .manage(Router::new(hosts))
        .invoke_handler(tauri::generate_handler![subscribe, unsubscribe, scan, write, request])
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
