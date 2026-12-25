// Does macOS draw in a web view that nobody sees, opened by a page in its own process? No window appears, and no Dock
// icon. One run tries one case: hidden-window-macos <folder for the pictures> <place> <graphics>
//   place     never: the window is never placed on the screen; outside: it is placed outside every screen;
//             always: as never, and WebKit is told to draw also where nobody can see it
//   graphics  canvas: a curve on a 2D canvas; webgpu: also a triangle drawn with WebGPU into the hidden window;
//             copy: the triangle is drawn on a canvas of the first page, then copied into the hidden window
import AppKit
import WebKit
import Darwin

let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory()
let place = CommandLine.arguments[2], graphics = CommandLine.arguments[3]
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
<body>page of the user<script>
let w, c, gpu = 'not tried', frames = 0, device, context, pipeline, source, target
function open_() {
  frames = 0
  w = window.open('about:blank', '_blank')
  if (!w) return 'refused'
  w.document.body.style.margin = 0
  w.document.body.innerHTML = '<canvas id=a width=640 height=200></canvas><br><canvas id=b width=640 height=200></canvas><p>drawn by the page of the user</p>'
  c = w.document.querySelector('#a').getContext('2d')
  const mine = w, loop = () => { frames++; if (!mine.closed) mine.requestAnimationFrame(loop) }
  loop()
  return 'opened'
}
async function startGPU(copy) {
  try {
    if (!navigator.gpu) return gpu = 'no WebGPU'
    device = await (await navigator.gpu.requestAdapter()).requestDevice()
    const b = w.document.querySelector('#b')
    source = copy ? Object.assign(document.createElement('canvas'), { width: 640, height: 200 }) : b
    target = copy ? b.getContext('2d') : undefined
    context = source.getContext('webgpu')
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
  c.fillStyle = 'white'; c.fillRect(0, 0, 640, 200); c.beginPath()
  for (let x = 0; x < 640; x++) c.lineTo(x, 100 + 90 * Math.sin(k * x / 100))
  c.stroke()
  if (gpu === 'ok') {
    const e = device.createCommandEncoder()
    const p = e.beginRenderPass({ colorAttachments: [{ view: context.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store', clearValue: [1, 1, 1, 1] }] })
    p.setPipeline(pipeline); p.draw(3); p.end(); device.queue.submit([e.finish()])
    if (target) target.drawImage(source, 0, 0)
  }
}
const frame = () => Promise.race([new Promise(r => w.requestAnimationFrame(() => r('frame'))), new Promise(r => setTimeout(() => r('no frame in 1 s'), 1000))])
</script>
"""

@MainActor final class Trial: NSObject, WKUIDelegate, WKNavigationDelegate {
    var shown = false
    var other: WKWebView?
    var otherWindow: NSWindow?
    var loaded: CheckedContinuation<Void, Never>?

    func window(_ view: WKWebView, _ width: CGFloat, _ height: CGFloat, ordered: Bool) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        if ordered { window.orderBack(nil) }
        return window
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        other = view
        otherWindow = window(view, 640, 480, ordered: shown)
        return view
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
        let mainWindow = window(main, 1200, 700, ordered: false)
        await withCheckedContinuation { loaded = $0; main.loadHTMLString(page, baseURL: URL(string: "http://localhost/")) }
        await pause(1)
        say("== \(place), \(graphics); macOS \(ProcessInfo.processInfo.operatingSystemVersionString); page alone: \(memory(process(main))) MB")
        shown = place == "outside"
        var start = Date()
        say("open: " + (await js(main, "return open_()")) + String(format: " in %.0f ms", -start.timeIntervalSinceNow * 1000))
        guard let view = other else { say("no web view"); exit(1) }
        if place == "always" {
            let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if view.responds(to: occlusion) { view.perform(occlusion, with: nil) } else { say("WebKit has no such setting") }
        }
        say("same process: \(process(view) == process(main))")
        _ = await js(main, "frames = 0; return 0")
        await pause(1)
        say("frames in 1 s: " + (await js(main, "return frames")))
        if graphics != "canvas" {
            say("WebGPU: " + (await js(main, "return await Promise.race([startGPU(\(graphics == "copy")), new Promise(r => setTimeout(() => r('no answer in 3 s'), 3000))])")))
        }
        for waits in [false, true] {
            var times: [Double] = [], drawn = "", last: NSImage?
            for k in 1...(waits ? 5 : 20) {
                start = Date()
                drawn = await js(main, "draw(\(k)); return " + (waits ? "await frame()" : "'drawn'"))
                do { last = try await view.takeSnapshot(configuration: nil) } catch { last = nil; drawn += ", picture failed: \(error.localizedDescription)" }
                times.append(-start.timeIntervalSinceNow * 1000)
                await pause(0.05)
            }
            times.sort()
            say((waits ? "change, one frame, picture" : "change, picture") + String(format: ": median %.1f ms, longest %.1f ms; last: ", times[times.count / 2], times.last!) + drawn)
            if let tiff = last?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let file = folder + "/\(place)-\(graphics)-\(waits ? "frame" : "direct").png"
                try? png.write(to: URL(fileURLWithPath: file)); say("picture: \(file)")
            } else { say("no picture") }
        }
        say("web process with the hidden window: \(memory(process(main))) MB")
        _ = await js(main, "w.close(); return 0")
        otherWindow?.close(); otherWindow = nil; other = nil
        await pause(1)
        say("after closing it: \(memory(process(main))) MB")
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
