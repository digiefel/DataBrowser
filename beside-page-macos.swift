// Can WebKit give a picture of a part of the page beside the visible part, so that a view that nobody sees needs no
// window of its own? And does a page still get animation frames when its window is covered? The window is placed outside
// every screen, which macOS treats as covered. Nothing appears, and no Dock icon.
// Run: beside-page-macos <folder for the pictures> <plain or always>; always tells WebKit to draw also where nobody can see it.
import AppKit
import WebKit
import Darwin

let place = CommandLine.arguments[2]
let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory()
func say(_ text: String) { print(text); fflush(stdout) }

// Memory of a process, in MB, as Activity Monitor counts it.
func memory(_ pid: pid_t) -> Int {
    var info = rusage_info_v4()
    let failed = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return failed == 0 ? Int(info.ri_phys_footprint / 1_048_576) : -1
}
func process(_ view: WKWebView) -> pid_t { (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? -1 }

let page = """
<style>html, body { margin: 0; height: 100%; overflow: hidden }
#beside { position: absolute; left: calc(100vw + 100px); top: 0; width: 640px; height: 480px; background: #eef; z-index: 9 }
#palette { position: fixed; inset: 20px; background: #fc8 }</style>
<body>page of the user<div id=palette>palette over everything</div>
<div id=beside><canvas id=a width=640 height=150></canvas><br><canvas id=b width=640 height=150></canvas><p>text beside the page</p>
<iframe sandbox="allow-scripts" style="border:0;width:300px;height:80px" srcdoc="<body style='background:#cfc'>frame<script>document.body.append(' with script')</script>"></iframe></div>
<script>
let gpu = 'not tried', frames = 0, resized = 0, device, context, pipeline
const c = document.querySelector('#a').getContext('2d')
const loop = () => { frames++; requestAnimationFrame(loop) }
loop()
new ResizeObserver(() => resized++).observe(document.querySelector('#beside'))
async function startGPU() {
  try {
    if (!navigator.gpu) return gpu = 'no WebGPU'
    device = await (await navigator.gpu.requestAdapter()).requestDevice()
    context = document.querySelector('#b').getContext('webgpu')
    const format = navigator.gpu.getPreferredCanvasFormat()
    context.configure({ device, format })
    const module = device.createShaderModule({ code: `
      @vertex fn v(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
        let p = array(vec2f(0, 0.9), vec2f(-0.9, -0.9), vec2f(0.9, -0.9)); return vec4f(p[i], 0, 1); }
      @fragment fn f() -> @location(0) vec4f { return vec4f(0.9, 0.2, 0.1, 1); }` })
    pipeline = await device.createRenderPipelineAsync({ layout: 'auto', vertex: { module }, fragment: { module, targets: [{ format }] } })
    return gpu = 'ok'
  } catch (error) { return gpu = 'failed: ' + error }
}
function draw(k) {
  c.fillStyle = 'white'; c.fillRect(0, 0, 640, 150); c.beginPath()
  for (let x = 0; x < 640; x++) c.lineTo(x, 75 + 70 * Math.sin(k * x / 100))
  c.stroke()
  if (gpu === 'ok') {
    const e = device.createCommandEncoder()
    const p = e.beginRenderPass({ colorAttachments: [{ view: context.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store', clearValue: [k / 20, 1, 1, 1] }] })
    p.setPipeline(pipeline); p.draw(3); p.end(); device.queue.submit([e.finish()])
  }
}
</script>
"""

@MainActor final class Trial: NSObject, WKUIDelegate, WKNavigationDelegate {
    var loaded: CheckedContinuation<Void, Never>?

    func window(_ view: WKWebView, _ width: CGFloat, _ height: CGFloat, ordered: Bool) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        if ordered { window.orderBack(nil) }
        return window
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { say("THE WEB PROCESS ENDED"); exit(2) }

    func js(_ view: WKWebView, _ code: String) async -> String {
        do { return "\(try await view.callAsyncJavaScript(code, arguments: [:], in: nil, contentWorld: .page) ?? "nothing")" } catch { return "error: \(error)" }
    }
    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    func run() async {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let main = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 700), configuration: configuration)
        main.uiDelegate = self
        main.navigationDelegate = self
        if place == "always" {
            let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if main.responds(to: occlusion) { main.perform(occlusion, with: nil) } else { say("WebKit has no such setting") }
        }
        let mainWindow = window(main, 1200, 700, ordered: true)
        await withCheckedContinuation { loaded = $0; main.loadHTMLString(page, baseURL: URL(string: "http://localhost/")) }
        await pause(1)
        say("== \(place); page: \(memory(process(main))) MB; visible to AppKit: \(mainWindow.occlusionState.contains(.visible))")
        _ = await js(main, "frames = 0; return 0")
        await pause(1)
        say("frames in 1 s: " + (await js(main, "return frames")) + ", sizes observed: " + (await js(main, "return resized")))
        say("WebGPU: " + (await js(main, "return await Promise.race([startGPU(), new Promise(r => setTimeout(() => r('no answer in 3 s'), 3000))])")))
        let area = WKSnapshotConfiguration()
        area.rect = CGRect(x: 1300, y: 0, width: 640, height: 480)
        for (name, configuration) in [("beside", area), ("visible", WKSnapshotConfiguration())] {
            var times: [Double] = [], last: NSImage?, problem = ""
            for k in 1...20 {
                let start = Date()
                _ = await js(main, "draw(\(k)); return 0")
                do { last = try await main.takeSnapshot(configuration: configuration) } catch { last = nil; problem = error.localizedDescription }
                times.append(-start.timeIntervalSinceNow * 1000)
                await pause(0.05)
            }
            times.sort()
            say(name + String(format: ": change and picture: median %.1f ms, longest %.1f ms ", times[10], times[19]) + problem)
            if let tiff = last?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let file = folder + "/\(place)-\(name).png"
                try? png.write(to: URL(fileURLWithPath: file)); say("picture: \(file)")
            } else { say("no picture") }
        }
        say("page after it: \(memory(process(main))) MB")
        _ = mainWindow
        exit(0)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
DispatchQueue.global().asyncAfter(deadline: .now() + 20) { say("stopped after 20 s"); exit(1) }
let trial = MainActor.assumeIsolated { Trial() }
Task { @MainActor in await trial.run() }
app.run()
