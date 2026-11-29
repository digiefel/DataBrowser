// <grafico-figure>: a figure saved by Grafico that moves between its named states. Julia recorded every
// frame of the motion from one state to the next; the page only picks frames, so it needs no Julia.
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
//
// A position counts states from 0: a whole number is a state at rest, and a fraction is a point on the
// motion to the next state. The recorded motion is linear in the position, so the page that drives it
// chooses the easing. `go` eases in and out.
//
// The attribute `controls` adds buttons for the previous and next state, and the arrow keys.
//
// The web backend that Julia used draws the frames, through a driver that its own script, written
// before this one, puts in `globalThis.graficoDrivers` under the figure's `backend`:
//
//     graficoDrivers.name = async (element, drawing, size) => ({ show(frame) {…}, resize() {…} })
//
// The driver adds what it draws to `element`, from the backend's `drawing` data and the figure's
// `size` in pixels. `show` draws a recorded frame, counted from 0, and `resize` follows a new size of
// the element.
if (!globalThis.customElements?.get("grafico-figure")) (() => {
  "use strict";

  const smooth = (t) => t * t * (3 - 2 * t);

  class GraficoFigure extends HTMLElement {
    constructor() {
      super();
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

      const driver = globalThis.graficoDrivers?.[data.backend];
      if (!driver) throw new Error(`The page has no code that draws figures of ${data.backend}.`);
      this.driver = await driver(this, data.drawing, data.size);
      new ResizeObserver(() => this.driver.resize()).observe(this);

      this._position = 0;
      this.driver.show(this._frameAt(0));
      if (this.hasAttribute("controls")) this._controls();
    }

    /** The position of the state called `name`. */
    position(name) {
      const index = this.states.indexOf(name);
      if (index < 0) throw new RangeError(`The figure has no state called ${JSON.stringify(name)}.`);
      return index;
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
      this.driver.show(this._frameAt(this._position));
      this.dispatchEvent(new CustomEvent("seek", { detail: { position: this._position } }));
    }

    /** Move to the state called `name`, at the speed Julia recorded. Resolves on arrival. */
    go(name) {
      cancelAnimationFrame(this._moving);
      const from = this._position, to = this.position(name);
      const seconds = Math.abs(to - from) * this.data.duration;
      if (seconds === 0) { this._seek(to); return Promise.resolve(); }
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
