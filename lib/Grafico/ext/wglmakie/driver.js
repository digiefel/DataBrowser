// Draws a Grafico figure recorded with WGLMakie, in the page, with WGLMakie's own three.js code. See
// `src/motion/figure.js` for what a driver does.
//
// Each scene and drawing object is made once, from its template; a frame sets the values that differ
// from the template, and shows only the drawing objects that the frame has.
if (!globalThis.graficoDrivers?.wglmakie) (() => {
  "use strict";

  // The JavaScript of Bonito and of WGLMakie, as text. Julia writes both in when it saves the figure.
  // WGLMakie's code reads Bonito from `globalThis.Bonito`.
  const BONITO = /*GRAFICO-BONITO*/;
  const WGLMAKIE = /*GRAFICO-WGLMAKIE*/;
  const load = (code) => import(URL.createObjectURL(new Blob([code], { type: "text/javascript" })));
  let loading = null;
  const libraries = () => (loading ??= (async () => {
    globalThis.Bonito ??= await load(BONITO);
    return load(WGLMAKIE);
  })());

  (globalThis.graficoDrivers ??= {}).wglmakie = async (element, drawing, size) => {
    const WGL = await libraries();
    const bytes = Uint8Array.from(atob(drawing.recording), (c) => c.charCodeAt(0));
    const { description: data, scene_templates: sceneTemplates, actor_templates: actorTemplates } =
      Bonito.decode_binary(bytes, true);

    const clone = (value) => {
      if (ArrayBuffer.isView(value)) return value.slice();
      if (Array.isArray(value)) return value.map(clone);
      if (value && typeof value === "object" && "recorded_buffer" in value) return clone(data.buffers[value.recorded_buffer - 1]);
      if (value && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, clone(item)]));
      return value;
    };
    const observable = (value) => ({ value, listeners: [], on(f) { this.listeners.push(f); },
      notify(next) { this.value = next; this.listeners.forEach((f) => f(next)); } });
    for (const template of sceneTemplates) {
      for (const key of ["viewport", "backgroundcolor", "backgroundcolor_alpha", "clearscene",
        "camera", "light_direction", "camera_relative_light", "ambient", "light_color", "visible"])
        template[key] = observable(template[key]);
      if (template.cam3d_state) for (const key of Object.keys(template.cam3d_state))
        template.cam3d_state[key] = observable(template.cam3d_state[key]);
    }
    actorTemplates.forEach((template) => { template.updater = observable([]); });

    const wrapper = document.createElement("div");
    wrapper.style.cssText = "width:100%;height:100%";
    element.append(wrapper);
    const canvas = document.createElement("canvas");
    canvas.style.cssText = "display:block;width:100%;height:auto";
    wrapper.append(canvas);
    const [width, height] = size;
    WGL.create_scene(wrapper, canvas, observable([width, height]), sceneTemplates[0],
      observable(null), width, height, 30, false, null, null);
    const rootScene = WGL.find_scene(data.scene_ids[0]);
    if (!rootScene) throw new Error("The WebGL scene did not start.");
    const sceneById = new Map();
    for (let i = 0; i < data.scene_ids.length; ++i) {
      const id = data.scene_ids[i];
      sceneById.set(i + 1, WGL.find_scene(id) || WGL.deserialize_scene(sceneTemplates[i], rootScene.screen));
    }
    const missing = actorTemplates.filter((template) => WGL.find_plots([template.uuid]).length === 0);
    if (missing.length) {
      // WGLMakie loads glyphs while it reads a scene. This scene only loads the drawing objects; each
      // frame moves them into the scenes that own them.
      const pool = { ...sceneTemplates[0], uuid: `${data.scene_ids[0]}-recorded-actors`,
        plots: missing, children: [], cam3d_state: null, clearscene: false };
      WGL.deserialize_scene(pool, rootScene.screen);
    }
    const hideCurrent = (scene) => {
      scene.children.forEach((mesh) => { mesh.visible = false; });
      scene.scene_children.forEach(hideCurrent);
    };
    hideCurrent(rootScene);
    const actors = data.actor_ids.map((id) => {
      const mesh = WGL.find_plots([id])[0];
      if (!mesh) throw new Error(`A recorded drawing object did not load: ${id}`);
      return mesh.plot_object;
    });
    actors.forEach((actor) => { actor.mesh.visible = false; });
    const value = (index) => clone(data.values[index - 1]);
    const notify = (object, key, next) => {
      if (object[key] && typeof object[key].notify === "function") object[key].notify(next);
      else object[key] = next;
    };

    const previousScenes = new Map(), previousActors = new Map();
    let liveActors = new Set(), shown = -1;
    const show = (index) => {
      if (index === shown) return;
      const frame = data.frames[index];
      for (const scene of sceneById.values()) {
        notify(scene, "visible", false);
        scene.scene_children = [];
      }
      const nextActors = new Set(frame.actors.map((entry) => entry.id));
      for (const id of liveActors) if (!nextActors.has(id)) {
        actors[id - 1].mesh.visible = false;
        previousActors.delete(id);
      }
      for (const entry of frame.scenes) {
        const scene = sceneById.get(entry.id), p = entry.properties;
        const previous = previousScenes.get(entry.id) || {};
        if (entry.parent) sceneById.get(entry.parent).scene_children.push(scene);
        for (const key of ["viewport", "visible", "backgroundcolor", "backgroundcolor_alpha", "clearscene"])
          if (key === "visible" || p[key] !== previous[key]) notify(scene, key, value(p[key]));
        if (p.camera !== previous.camera) scene.wgl_camera.update_matrices(...value(p.camera));
        if (p.ambient !== previous.ambient) scene.ambient.value.fromArray(value(p.ambient));
        if (p.light_color !== previous.light_color) scene.light_color.value.fromArray(value(p.light_color));
        if (p.light_direction !== previous.light_direction || p.camera_relative_light !== previous.camera_relative_light) {
          if (value(p.camera_relative_light)) scene.wgl_camera.update_light_dir(value(p.light_direction));
          else scene.light_direction.value.fromArray(value(p.light_direction));
        }
        previousScenes.set(entry.id, p);
      }
      for (const entry of frame.actors) {
        const actor = actors[entry.id - 1], previous = previousActors.get(entry.id) || {};
        actor.move_to(sceneById.get(entry.scene));
        const updates = Object.entries(entry.properties)
          .filter(([key, index]) => key !== "__render_state" && index !== previous[key])
          .map(([key, index]) => [key, value(index)]);
        if (updates.length) actor.update(updates);
        const rendering = entry.properties.__render_state;
        if (rendering !== previous.__render_state) {
          const [order, overdraw, transparency] = value(rendering);
          actor.mesh.renderOrder = order;
          actor.mesh.material.depthTest = !overdraw;
          actor.mesh.material.depthWrite = !transparency;
        }
        previousActors.set(entry.id, entry.properties);
      }
      liveActors = nextActors;
      shown = index;
    };
    // TODO: the canvas keeps the pixels of the recorded size, and the page scales them.
    return { show, resize() {} };
  };
})();
