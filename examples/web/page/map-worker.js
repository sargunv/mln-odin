// The map's Web Worker: runs the module, whose map draws on the page's canvas, an
// `OffscreenCanvas` here. The page sends a "start" and then what happens to the map,
// each message an object with its `type`; what the map tells the page is posted the
// same way. After a "failed" the worker is of no more use.
//
// The tiles are laid out in Web Workers that this one starts (tile-worker.js), or here for
// a page that wants none.

import { engineImports } from "./mln/engine/web.js";
import { configureTileWorkers, ensureTileWorkers } from "./mln/engine/web_tile_workers.js";
import { start } from "./mln/sys/web/module.js";
import { Questions } from "./questions.js";

// The imports of a module by what it draws with. A page loads those of its backend alone.
const backends = {
  webgpu: async () => (await import("./mln/backends/webgpu/webgpu.js")).webgpuImports,
  webgl2: async () => (await import("./mln/backends/gl/webgl2.js")).webgl2Imports,
};
// How the module numbers what the DOM names (main_js.odin).
const pointerKinds = { mouse: 0, touch: 1, pen: 2 };
const keys = { Escape: 0, "+": 1, "=": 1, "-": 2, _: 2, ArrowLeft: 3, ArrowRight: 4, ArrowUp: 5, ArrowDown: 6 };
// Its `Frame_Outcome`.
const DRAWN = 1;
const FAILED = 2;
const DEVICE_LOST = 3;

let module;
let map; // The module's exports, once the map is there and until it fails.
let frameRequest = 0;
let frameTimer; // For the animation frame after a time to come.
let measuring = false;
let drawnAt = null; // When the animation frame right before this one began, if it drew.
// The style's document, fetched while the module compiles, by its URL.
const preloaded = new Map();
let questions; // What examples/web/check asked of the map.

const { promise: attached, resolve: attach } = Promise.withResolvers();
const mapImports = () => ({
  mln_example_web: {
    started: (error, size) => attach(module.text(error, size)),
    frame_wanted: requestFrame,
    camera_moved(...camera) {
      questions.cameraMoved(camera);
      postMessage({ type: "camera", camera });
    },
    box_changed: (shown, x0, y0, x1, y1) => postMessage({ type: "box", box: shown ? [x0, y0, x1, y1] : null }),
    attributions_changed: (text, size) =>
      postMessage({ type: "attributions", lines: module.text(text, size).split("\n").filter(Boolean) }),
    loaded: () => postMessage({ type: "loaded" }),
    style_failed: (text, size) => postMessage({ type: "styleFailed", text: module.text(text, size) }),
  },
});

const queue = [];
onmessage = ({ data }) => {
  if (data.type === "start") run(data).catch(fail);
  else if (map) guard(() => handle(data));
  else queue.push(data);
};

async function run(options) {
  const { backend, compiled, canvas, width, height, ratio, style, camera, measure, checked, tileWorkers } = options;
  measuring = measure;
  questions = new Questions(canvas, (answer, moved) => postMessage({ type: "answer", ...answer }, moved));
  if (style.url) preloaded.set(style.url, fetch(style.url));
  const engine = (made) =>
    engineImports(made, {
      preloaded(url) {
        const response = preloaded.get(url);
        preloaded.delete(url);
        return response;
      },
    });
  // The imports are called only with the module that `start` makes.
  const held = (made) => {
    module = made;
    return mapImports();
  };
  await start(compiled, { imports: [engine, await backends[backend](), held] });
  configureTileWorkers(module, {
    count: tileWorkers,
    spawn: () => new Worker(new URL("tile-worker.js", import.meta.url), { type: "module" }),
  });
  module.exports.map_start(module.store(canvas), width, height, ratio, checked);
  const error = await attached;
  if (error) {
    postMessage({ type: "failed", reason: "unsupported", text: error });
    return;
  }
  map = module.exports;
  guard(() => {
    // The camera is held to the limits of the projection, which an inline style sets at once.
    setStyle(style);
    map.map_jump_to(...camera);
    for (const data of queue.splice(0)) handle(data);
    // A style without a document to fetch has no news of its own that wants a frame.
    requestFrame();
  });
}

// Calls into the module, unless the map has failed. A panic leaves its message in
// `mlnPanic`, and nothing may run in the module after it.
function guard(call) {
  if (!map) return;
  try {
    call();
  } catch (error) {
    fail(error);
  }
}

function fail(error) {
  map = undefined;
  postMessage({ type: "failed", reason: "error", text: globalThis.mlnPanic ?? String(error) });
}

addEventListener("error", (event) => fail(event.error ?? event.message));

function setStyle({ url, json, terrain }) {
  const text = (value) => (value === undefined ? 0 : module.putText(value));
  map.map_set_style(text(url), text(json && JSON.stringify(json)), text(terrain && JSON.stringify(terrain)));
}

function handle(data) {
  // The events' times are the page's, whose clock began at another time.
  const at = data.time - performance.timeOrigin;
  const { id, x, y, modifiers } = data;
  switch (data.type) {
    case "resize":
      map.map_resize(data.width, data.height, data.ratio);
      break;
    case "style":
      setStyle(data.style);
      break;
    case "question":
      questions.ask(map, data);
      break;
    case "jump":
      map.map_jump_to(...data.camera);
      break;
    case "north":
      map.map_reset_north();
      break;
    case "down":
      map.map_pointer_down(id, pointerKinds[data.kind] ?? 0, data.button, x, y, modifiers, at);
      break;
    case "move":
      map.map_pointer_move(id, x, y, at);
      break;
    case "up":
      map.map_pointer_up(id, x, y, at);
      break;
    case "cancel":
      map.map_pointer_cancel(id, at);
      break;
    case "wheel":
      map.map_wheel(x, y, data.notches, data.amount, modifiers, at);
      break;
    case "key":
      map.map_key(keys[data.key], modifiers, data.repeat, at);
      break;
    case "modifiers":
      map.map_modifiers(modifiers, at);
      break;
    case "blur":
      map.map_blur(at);
      break;
    case "visible":
      ensureTileWorkers(module);
      break;
  }
  requestFrame();
}

function requestFrame() {
  if (frameRequest === 0) frameRequest = requestAnimationFrame(frame);
}

function frame(time) {
  frameRequest = 0;
  guard(() => {
    const began = performance.now();
    const outcome = map.map_frame(began);
    if (outcome === FAILED || outcome === DEVICE_LOST) {
      map = undefined;
      const reason = outcome === DEVICE_LOST ? "lost" : "error";
      postMessage({ type: "failed", reason, text: "the browser's GPU stopped drawing" });
      return;
    }
    if (measuring && outcome === DRAWN) {
      const interval = drawnAt === null ? null : time - drawnAt;
      postMessage({ type: "frame", interval, took: performance.now() - began });
    }
    drawnAt = outcome === DRAWN ? time : null;
    questions.answer(map, outcome === DRAWN);
    if (questions.pending) requestFrame();
    schedule(map.map_next_frame());
    if (frameRequest === 0) drawnAt = null;
  });
}

// Asks for an animation frame at `at`, as the module's `map_next_frame` gives it.
function schedule(at) {
  if (at < 0) return;
  const delay = at - performance.now();
  if (delay <= 0) {
    requestFrame();
    return;
  }
  clearTimeout(frameTimer);
  frameTimer = setTimeout(requestFrame, delay);
}
