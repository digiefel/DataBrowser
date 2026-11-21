// The Tauri client: one OS window that loads the shell and tells it where the host is.
// TODO: several OS windows, libghostty for terminals, a native wgpu surface for the plot view.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    // The address of the host's runtime interface.
    let host = std::env::var("DATABROWSER_HOST")
        .unwrap_or_else(|_| "ws://127.0.0.1:8710/runtime".into());

    tauri::Builder::default()
        .setup(move |app| {
            // The shell reads the address from `window.DATABROWSER_HOST` (see src/main.ts).
            let script = format!("window.DATABROWSER_HOST = {}", serde_json::to_string(&host)?);
            tauri::WebviewWindowBuilder::new(app, "main", tauri::WebviewUrl::default())
                .title("DataBrowser")
                .inner_size(1200.0, 800.0)
                .initialization_script(&script)
                .build()?;
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("failed to start the Tauri client");
}
