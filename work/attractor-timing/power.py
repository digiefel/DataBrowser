# python3 power.py <page> <results.json> "<command that opens Chrome>": the power that the open page takes while it turns by itself.
# The command gets the address as its last argument, and is stopped before the next measurement.
import sys, json, subprocess, time, shlex, threading, http.server, serve_pages
page, results, chrome = sys.argv[1], sys.argv[2], shlex.split(sys.argv[3])
url, paces = serve_pages.start(page)
# With `proto` as <page>, the cases are particles that stay on the graphics card.
particles = [('empty page', '/blank'), ('120,000 squares', '/?watch=quads&n=120000'), ('120,000 particles', '/?watch=near4&n=120000'), ('1 million', '/?watch=near&n=1000000'), ('10 million', '/?watch=near&n=10000000'),
             ('10 million, every second frame', '/?watch=near&n=10000000&every=2'), ('10 million that only turn', '/?watch=near&n=10000000&still')]
cases = particles if page == 'proto' else [('empty page', '/blank'), ('120,000 points', '/?watch=1'), ('every second frame', '/?watch=1&every=2'), ('one pixel per point of the screen', '/?watch=1&dpr=1'),
         ('30,000 points', '/?watch=1&count=30000'), ('1,000 points', '/?watch=1&count=1000'), ('empty page again', '/blank')]
out = []
for name, path in cases:
    paces.clear(); p = subprocess.Popen([*chrome, url + path + '#wgpumakie'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(9); first = len(paces); watts = json.loads(subprocess.check_output(['./energy', '12'])); seen = paces[first:]
    finally: p.terminate(); p.wait(20)
    pace = 1000 * (seen[-1]['frames'] - seen[0]['frames']) / (seen[-1]['at'] - seen[0]['at']) if len(seen) > 1 else None
    out.append({'case': name, **watts, 'frames per second': pace, 'last': seen[-1] if seen else None}); print(out[-1], flush=True); time.sleep(2)
open(results, 'w').write(json.dumps(out, indent=1))
