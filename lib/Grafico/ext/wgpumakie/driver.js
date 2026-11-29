// Draws a Grafico figure recorded with WgpuMakie, in the page, with WgpuMakie's WebAssembly viewer. See
// `src/motion/figure.js` for what a driver does.
//
// Each recorded frame lists the viewer messages that draw it: one for each plot, scene and axis, and the
// layout. Only the messages that differ from the ones the viewer has go to it, and what the frame lacks
// is removed.
if (!globalThis.graficoDrivers?.wgpumakie) (() => {
  "use strict";

  // The viewer's own JavaScript, which defines `wasm_bindgen`, and its WebAssembly module in base64.
  // Julia writes both in when it saves the figure. They stay inside this function, so a page with two
  // copies of this script does not define `wasm_bindgen` twice.
  /*GRAFICO-VIEWER*/
  const WASM = "/*GRAFICO-WASM*/";

  let loading = null;
  const loadViewer = () => (loading ??= wasm_bindgen({
    module_or_path: Uint8Array.from(atob(WASM), (c) => c.charCodeAt(0)),
  }));
  const decoded = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
  const concat = (parts) => {
    const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
    let at = 0;
    for (const p of parts) { out.set(p, at); at += p.length; }
    return out;
  };

  (globalThis.graficoDrivers ??= {}).wgpumakie = async (element, drawing, size) => {
    const [width, height] = size;
    const canvas = document.createElement("canvas");
    canvas.style.cssText = "display:block;width:100%;height:100%";
    element.append(canvas);

    // The canvas in device pixels, and how many of them one pixel of the recorded layout takes.
    const fit = () => {
      const css = element.getBoundingClientRect().width || width;
      const scale = (css / width) * (window.devicePixelRatio || 1);
      canvas.width = Math.round(width * scale);
      canvas.height = Math.round(height * scale);
      return scale;
    };

    await loadViewer();
    // The canvas needs its size in pixels before the viewer creates its surface on it.
    fit();
    const viewer = await wasm_bindgen.WebViewer.create(canvas);
    const messages = new Map(), applied = new Map();
    const bytes = (index) => {
      let b = messages.get(index);
      if (!b) messages.set(index, (b = decoded(drawing.messages[index])));
      return b;
    };
    viewer.apply_message_bytes(concat(drawing.prelude.map(bytes)));

    // Some frames in a row, since an upload can show one frame late.
    let dirty = 0;
    const redraw = () => {
      if (dirty > 0) { dirty = 3; return; }
      dirty = 3;
      const frame = () => {
        viewer.render_frame();
        // Messages meant for Julia, such as new axis limits: without Julia they are dropped.
        viewer.drain_outbound_bytes();
        if (--dirty > 0) requestAnimationFrame(frame);
      };
      requestAnimationFrame(frame);
    };

    // The recorded hello message sets the density Julia used, so the page's density comes after it.
    const resize = () => { viewer.resize(width, height, fit()); redraw(); };
    resize();

    let shown = -1;
    const show = (frame) => {
      if (frame === shown) return;
      const { keys, removals } = drawing;
      const parts = [], present = new Set();
      for (const index of drawing.frames[frame]) {
        const key = keys[index];
        present.add(key);
        if (applied.get(key) === index) continue;
        applied.set(key, index);
        parts.push(bytes(index));
      }
      for (const key of [...applied.keys()]) {
        if (present.has(key)) continue;
        applied.delete(key);
        if (key in removals) parts.push(bytes(removals[key]));
      }
      if (parts.length) viewer.apply_message_bytes(concat(parts));
      shown = frame;
      redraw();
    };
    return { show, resize, viewer };
  };
})();
