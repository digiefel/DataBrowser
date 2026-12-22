# The server of power.py: gives the page, an empty page, and collects how many frames the page draws.
import json, base64, pathlib, threading, http.server
def start(page):
    paces = []
    class H(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *a): super().__init__(*a, directory=page)
        extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, '.js': 'text/javascript'}
        def do_GET(self):
            if self.path != '/blank': return super().do_GET()
            self.send_response(200); self.send_header('Content-Type', 'text/html'); self.end_headers(); self.wfile.write(b'<title>blank</title>')
        def do_POST(self):
            body = self.rfile.read(int(self.headers['Content-Length']))
            if self.path.startswith('/shot/'): # a picture of the figure, as a data URL
                pathlib.Path('shots').mkdir(exist_ok=True); pathlib.Path('shots', pathlib.PurePosixPath(self.path).name + '.jpg').write_bytes(base64.b64decode(body.split(b',')[1])); self.send_response(200); self.end_headers(); return
            paces.append(json.loads(body)); self.send_response(200); self.end_headers()
        def log_message(self, *a): pass
    s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H); threading.Thread(target=s.serve_forever, daemon=True).start()
    return f'http://localhost:{s.server_port}', paces
