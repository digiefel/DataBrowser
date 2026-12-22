# python3 proto.py <results.json>: measures proto/index.html. Prints the address to open, then one line for each number of particles.
import sys, time, json, serve_pages
url, got = serve_pages.start('proto'); print(url + '/' + (sys.argv[2] if len(sys.argv) > 2 else ''), flush=True); seen = 0
while not (got and got[-1].get('done')):
    time.sleep(.3)
    for r in got[seen:]: print(json.dumps(r), flush=True)
    seen = len(got); open(sys.argv[1], 'w').write(json.dumps(got, indent=1))
