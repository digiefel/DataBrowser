# Timing of the attractor on the WgpuMakie page

A copy of the page (`page/`), changed by `patch.py` so that its steps can be timed. The compiled viewer is missing
from git: put the gzipped `.wasm` file of the WgpuMakie 0.2.1 web viewer at `page/viewer/viewer.bin`.

- `python3 serve.py page times.json` prints an address. Open it in a browser: the page times itself for growing
  numbers of points and writes `times.json`.
- `python3 power.py page power.json "<command that opens Chrome>"` measures the power that the open page takes,
  with `energy`, which `clang -O2 energy.c -o energy -framework CoreFoundation -lIOReport` builds.
- `python3 proto.py particles.json` does the same as `serve.py` for `proto/index.html`, a page that keeps and moves the
  particles on the graphics card and compares four ways to draw them. `power.py` takes `proto` as its page too.
