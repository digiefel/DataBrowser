// <grafico-figure>: a figure saved by Grafico that moves between its named states, drawn by the
// WebAssembly viewer of WgpuMakie. Julia recorded every frame of the motion from one state to the next;
// the page only picks frames, so it needs no Julia.
//
// The element reads its figure from the `<script type="application/json" data-grafico-figure>` inside
// it. A page that holds several figures needs this script once: a second copy does nothing.
//
// Driving a figure from a page:
//
//     const fig = document.querySelector("grafico-figure");
//     await fig.ready;
//     fig.states                  // ["points", "fitted", "colored"]
//     fig.seek(1.5)               // halfway from the second state to the third
//     fig.seek(fig.position("colored"))
//     fig.go("colored")           // move there at the recorded speed
//     fig.bring("fitted", term)   // what "fitted" adds comes out of the element `term`
//
// A position counts states from 0: a whole number is a state at rest, and a fraction is a point on the
// motion to the next state. The recorded motion is linear in the position, so the page that drives it
// chooses the easing. `go` eases in and out.
//
// `bring` connects the figure to the rest of the page. On the motion into a state, a copy of the
// element flies to the lines and points that the state adds, and they draw themselves along their path
// while the copy fades. The figure shows its own copy of them once they have arrived.
//
// The attribute `controls` adds buttons for the previous and next state, and the arrow keys.
if (!globalThis.customElements?.get("grafico-figure")) (() => {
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
  const smooth = (t) => t * t * (3 - 2 * t);

  class GraficoFigure extends HTMLElement {
    constructor() {
      super();
      this._brought = new Map();
      this.ready = new Promise((resolve, reject) => { this._resolve = resolve; this._reject = reject; });
    }

    connectedCallback() {
      if (this._started) return;
      this._started = true;
      this._start().then(() => this._resolve(this), (error) => {
        console.error("grafico: the figure did not start.", error);
        this._reject(error);
      });
    }

    async _start() {
      const source = this.querySelector("script[data-grafico-figure]");
      const data = JSON.parse(source.textContent);
      // Read once: the page need not keep the text, and a page that compares elements by their text,
      // as a presentation that pairs the parts of two slides does, should not see it.
      source.remove();
      this.data = data;
      this.states = data.states;
      const [width, height] = data.size;

      this.style.display = this.style.display || "block";
      this.style.aspectRatio ||= `${width} / ${height}`;
      const canvas = document.createElement("canvas");
      canvas.style.cssText = "display:block;width:100%;height:100%";
      this.append(canvas);

      await loadViewer();
      // The canvas needs its size in pixels before the viewer creates its surface on it.
      this._fit(canvas);
      this.viewer = await wasm_bindgen.WebViewer.create(canvas);
      this._messages = new Map();
      this._applied = new Map();
      this._frame = -1;
      this.viewer.apply_message_bytes(concat(data.prelude.map((i) => this._bytes(i))));
      this._resize(canvas);
      new ResizeObserver(() => { this._resize(canvas); this._redraw(); }).observe(this);

      this._position = 0;
      this._draw(this._frameAt(0));
      if (this.hasAttribute("controls")) this._controls();
    }

    // The canvas in device pixels, and how many of them one pixel of the recorded layout takes.
    _fit(canvas) {
      const [width, height] = this.data.size;
      const css = this.getBoundingClientRect().width || width;
      const scale = (css / width) * (window.devicePixelRatio || 1);
      canvas.width = Math.round(width * scale);
      canvas.height = Math.round(height * scale);
      return scale;
    }

    // The recorded hello message sets the density Julia used, so the page's density comes after it.
    _resize(canvas) {
      const [width, height] = this.data.size;
      this.viewer.resize(width, height, this._fit(canvas));
    }

    _bytes(index) {
      let bytes = this._messages.get(index);
      if (!bytes) this._messages.set(index, (bytes = decoded(this.data.messages[index])));
      return bytes;
    }

    /** The position of the state called `name`. */
    position(name) {
      const index = this.states.indexOf(name);
      if (index < 0) throw new RangeError(`The figure has no state called ${JSON.stringify(name)}.`);
      return index;
    }

    /** On the motion into the state `name`, what it adds comes out of `element`; `null` undoes it. */
    bring(name, element) {
      this.position(name);
      if ((this._brought.get(name) || null) === element) return;
      if (element) this._brought.set(name, element);
      else this._brought.delete(name);
      if (this.viewer) this._seek(this._position);
    }

    /** Where the figure is: a number of states from the first. */
    get current() { return this._position; }

    /** Draw the figure at `position`, between 0 and the number of states less one. */
    seek(position) {
      if (!Number.isFinite(position)) throw new TypeError("A position is a finite number.");
      cancelAnimationFrame(this._moving);
      this._seek(position);
    }

    _seek(position) {
      this._position = Math.max(0, Math.min(this.states.length - 1, position));
      const crossing = this._crossing();
      this._draw(this._frameAt(this._position), crossing);
      this._cross(crossing);
      this.dispatchEvent(new CustomEvent("seek", { detail: { position: this._position } }));
    }

    /** Move to the state called `name`, at the speed Julia recorded. Resolves on arrival. */
    go(name) {
      cancelAnimationFrame(this._moving);
      const from = this._position, to = this.position(name);
      const seconds = Math.abs(to - from) * this.data.duration;
      if (seconds === 0) return Promise.resolve();
      const began = performance.now();
      return new Promise((resolve) => {
        const step = (now) => {
          const t = Math.min(1, (now - began) / 1000 / seconds);
          this._seek(from + (to - from) * smooth(t));
          if (t < 1) this._moving = requestAnimationFrame(step);
          else resolve();
        };
        this._moving = requestAnimationFrame(step);
      });
    }

    // The recorded frame nearest to a position. State k rests at frame `rest[k]`, and the frames of
    // the motion to state k + 1 follow it.
    _frameAt(position) {
      const rest = this.data.rest;
      const k = Math.min(Math.floor(position), rest.length - 1);
      if (k === rest.length - 1) return rest[k];
      return Math.round(rest[k] + (position - k) * (rest[k + 1] - rest[k]));
    }

    // Each frame lists every message that draws it. Only the messages that differ from the ones the
    // viewer already has go to it, and what the frame lacks is removed.
    // While a crossing is under way, the plots it carries are left out: the copy stands in for them.
    _draw(frame, crossing) {
      const { keys, removals } = this.data;
      const held = new Set(crossing ? this.data.carried[crossing.name] : []);
      const drawn = `${frame}:${crossing ? crossing.name : ""}`;
      if (drawn === this._frame) return;
      const parts = [], present = new Set();
      for (const index of this.data.frames[frame]) {
        const key = keys[index];
        if (held.has(key)) continue;
        present.add(key);
        if (this._applied.get(key) === index) continue;
        this._applied.set(key, index);
        parts.push(this._bytes(index));
      }
      for (const key of [...this._applied.keys()]) {
        if (present.has(key)) continue;
        this._applied.delete(key);
        if (key in removals) parts.push(this._bytes(removals[key]));
      }
      if (parts.length) this.viewer.apply_message_bytes(concat(parts));
      this._frame = drawn;
      this._redraw();
    }

    // The crossing under way at the current position, if any: the element it starts from, what the
    // state adds, and how far along it is, from 0 to 1.
    _crossing() {
      for (const [name, element] of this._brought) {
        const k = this.position(name), progress = this._position - (k - 1);
        const parts = this.data.entering[name] || [];
        if (progress > 0 && progress < 1 && parts.length) return { element, parts, progress, name };
      }
      return null;
    }

    // Draws a crossing over the whole page, in the coordinates of the window, so it follows the element
    // and the figure wherever the page has moved them.
    _cross(crossing) {
      if (!crossing) { this._layer?.remove(); this._layer = this._copy = null; return; }
      if (!this._layer) {
        this._layer = document.createElement("div");
        this._layer.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147483647";
        document.body.append(this._layer);
      }
      const layer = this._layer, { element, parts, progress } = crossing;
      const from = element.getBoundingClientRect(), box = this.getBoundingClientRect();
      const scale = box.width / this.data.size[0];
      const phase = (start, end) => smooth(Math.max(0, Math.min(1, (progress - start) / (end - start))));
      const placed = parts.map((part) => {
        const xy = [];
        for (let i = 0; i < part.points.length; i += 2)
          xy.push([box.left + part.points[i] * scale, box.top + part.points[i + 1] * scale]);
        return { ...part, xy };
      });
      const all = placed.flatMap((part) => part.xy);
      const xs = all.map((p) => p[0]), ys = all.map((p) => p[1]);
      const target = { x: (Math.min(...xs) + Math.max(...xs)) / 2, y: (Math.min(...ys) + Math.max(...ys)) / 2 };

      // The copy: flies from the element to the middle of what arrives, and fades on the way.
      const fly = phase(0, 0.6), fade = phase(0.25, 0.6);
      const dx = (target.x - (from.left + from.width / 2)) * fly, dy = (target.y - (from.top + from.height / 2)) * fly;
      if (this._copy?.source !== element) {
        const style = getComputedStyle(element);
        let copy = element.cloneNode(true);
        // A piece of an equation is only drawn inside an equation.
        if (element.closest("math") && element.localName !== "math") {
          const math = document.createElementNS("http://www.w3.org/1998/Math/MathML", "math");
          math.append(copy);
          copy = math;
        }
        this._copy = document.createElement("div");
        this._copy.source = element;
        this._copy.append(copy);
        this._copy.style.cssText = `position:fixed;margin:0;white-space:nowrap;transform-origin:center;` +
          `font:${style.font};color:${style.color};line-height:${style.lineHeight}`;
      }
      layer.replaceChildren(this._copy);
      Object.assign(this._copy.style, {
        left: `${from.left}px`, top: `${from.top}px`, width: `${from.width}px`, height: `${from.height}px`,
        transform: `translate(${dx}px, ${dy}px) scale(${1 + 0.3 * fly})`, opacity: String(1 - fade),
      });

      // What arrives: each line is drawn along its length, and points grow, one after another.
      const draw = phase(0.3, 1);
      const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
      svg.setAttribute("style", "position:fixed;left:0;top:0;overflow:visible");
      svg.setAttribute("width", "1");
      svg.setAttribute("height", "1");
      for (const part of placed) {
        if (part.kind === "lines") {
          const path = document.createElementNS(svg.namespaceURI, "polyline");
          path.setAttribute("points", part.xy.map((p) => p.join(",")).join(" "));
          path.setAttribute("fill", "none");
          path.setAttribute("stroke", part.color);
          path.setAttribute("stroke-width", String(part.width * scale));
          path.setAttribute("pathLength", "1");
          path.setAttribute("stroke-dasharray", "1");
          path.setAttribute("stroke-dashoffset", String(1 - draw));
          svg.append(path);
        } else {
          part.xy.forEach(([x, y], i) => {
            const grow = phase(0.3 + (0.5 * i) / part.xy.length, 0.5 + (0.5 * i) / part.xy.length);
            const dot = document.createElementNS(svg.namespaceURI, "circle");
            Object.entries({ cx: x, cy: y, r: (part.width * scale * grow) / 2, fill: part.color })
              .forEach(([k, v]) => dot.setAttribute(k, String(v)));
            svg.append(dot);
          });
        }
      }
      layer.append(svg);
    }

    // Some frames in a row, since an upload can show one frame late.
    _redraw() {
      if (this._dirty > 0) { this._dirty = 3; return; }
      this._dirty = 3;
      const frame = () => {
        this.viewer.render_frame();
        // Messages meant for Julia, such as new axis limits: without Julia they are dropped.
        this.viewer.drain_outbound_bytes();
        if (--this._dirty > 0) requestAnimationFrame(frame);
      };
      requestAnimationFrame(frame);
    }

    _controls() {
      const bar = document.createElement("div");
      bar.style.cssText = "display:flex;gap:.6em;align-items:center;justify-content:center;padding:.5em;font:14px system-ui";
      const back = document.createElement("button"), next = document.createElement("button");
      const label = document.createElement("output");
      back.textContent = "◀"; next.textContent = "▶";
      back.setAttribute("aria-label", "Previous state");
      next.setAttribute("aria-label", "Next state");
      const step = (by) => {
        const target = Math.max(0, Math.min(this.states.length - 1, Math.round(this._position) + by));
        this.go(this.states[target]);
      };
      back.onclick = () => step(-1);
      next.onclick = () => step(1);
      this.addEventListener("seek", () => { label.value = this.states[Math.round(this._position)]; });
      label.value = this.states[0];
      bar.append(back, label, next);
      this.after(bar);
      addEventListener("keydown", (event) => {
        if (event.key === "ArrowRight") step(1);
        else if (event.key === "ArrowLeft") step(-1);
      });
    }
  }

  customElements.define("grafico-figure", GraficoFigure);
})();
