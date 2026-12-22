# python3 serve.py <page> <results.json> [frames]: serves the page, and gives it one run after the other. Prints the address to open.
import sys, json, base64, http.server, pathlib
page, results, frames = sys.argv[1], pathlib.Path(sys.argv[2]), sys.argv[3] if len(sys.argv) > 3 else '40'
import os
counts = [int(c) for c in os.environ.get("COUNTS", "30000,60000,90000,99900,120000,160000,200000,240000,400000,800000,1600000").split(",")]
runs = [(c, 0) for c in counts] + [(c, 200000) for c in map(int, filter(None, os.environ.get("CHUNKED", "400000,800000,1600000,3200000").split(",")))]
url = lambda c, k: f'/?count={c}&chunk={k}&frames={frames}#wgpumakie'
queue, got = [url(*r) for r in runs], []
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a): super().__init__(*a, directory=page)
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, '.js': 'text/javascript', '.bin': 'application/octet-stream'}
    def end_headers(self):
        # A page that is isolated from other pages gets finer clocks.
        self.send_header('Cross-Origin-Opener-Policy', 'same-origin'); self.send_header('Cross-Origin-Embedder-Policy', 'require-corp'); self.send_header('Cache-Control', 'no-store'); super().end_headers()
    def answer(self, body): self.send_response(200); self.send_header('Content-Type', 'application/json'); self.end_headers(); self.wfile.write(json.dumps(body).encode())
    def do_GET(self):
        if self.path == '/next': return self.answer(queue.pop(0) if queue else None)
        super().do_GET()
    def do_POST(self):
        body = self.rfile.read(int(self.headers['Content-Length']))
        if self.path.startswith('/shot/'): # a picture of the figure, as a data URL
            pathlib.Path('shots').mkdir(exist_ok=True); pathlib.Path('shots', pathlib.PurePosixPath(self.path).name + '.jpg').write_bytes(base64.b64decode(body.split(b',')[1])); self.send_response(200); self.end_headers(); return
        got.append(json.loads(body)); results.write_text(json.dumps(got, indent=1)); print(len(got), 'of', len(runs), json.dumps(got[-1])[:200], flush=True); self.answer(None)
    def log_message(self, *a): pass
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
print(f'http://localhost:{s.server_port}{queue.pop(0)}', flush=True); s.serve_forever()
