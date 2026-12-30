// The map on the page's own thread, one for the page's lifetime: runs the module, whose
// map draws on the page's canvas in the page's animation frames, beside the input that
// moves it. The page calls the module's exports (main_js.odin) through `withMap`, and
// hears of the map through the functions that it gives `startMap`.
//
// The tiles are laid out in Web Workers that this starts (tile-worker.js), or here for a
// page that wants none.

import { engineImports } from "./mln/engine/web.js";
import { configureTileWorkers } from "./mln/engine/web_tile_workers.js";
import { start } from "./mln/sys/web/module.js";
import { Questions } from "./questions.js";

// The imports of a module by what it draws with. A page loads those of its backend alone.
const backends = {
  webgpu: async () => (await import("./mln/backends/webgpu/webgpu.js")).webgpuImports,
  webgl2: async () => (await import("./mln/backends/gl/webgl2.js")).webgl2Imports,
};
// main_js.odin's `Frame_Outcome`.
const DRAWN = 1;
const FAILED = 2;
const DEVICE_LOST = 3;

let page; // What `startMap` got.
let module;
let map; // The module's exports, once the map is there and until it stops.
let stopped = false;
const queue = []; // What waits for the map.
const tileWorkers = new Set();
let frameRequest = 0;
let frameTimer; // For the animation frame after a time to come.
let measuring = false;
let drawnAt = null; // When the animation frame right before this one began, if it drew.
let work = 0; // How long the page's calls took since then, in milliseconds.
let attached; // What `started` resolves.
let questions; // What examples/web/check asked of the map.

const mapImports = () => ({
  mln_example_web: {
    started: (error, size) => attached.resolve(module.text(error, size)),
    frame_wanted: schedule,
    camera_moved: (...camera) => page.camera(camera),
    box_changed: (shown, x0, y0, x1, y1) => page.box(shown ? [x0, y0, x1, y1] : null),
    attributions_changed: (text, size) => page.attributions(module.text(text, size).split("\n").filter(Boolean)),
    loaded: () => page.loaded(),
    style_failed: (text, size) => page.styleFailed(module.text(text, size)),
  },
});

// Starts the map on the element `canvas`, `width * height` CSS pixels at `ratio`, with the
// module `compiled` for `backend`, and resolves to whether it did. `style` is an
// entry of styles.json, `camera` an array (camera-hash.js), `tileWorkers` the number of Web
// Workers, by default the engine's choice, and `measure` asks for the frames' times.
//
// `told` has what the map calls, none of which may call the map again before it returns:
//
// - `camera(camera)`, once a frame has moved it, and `box([x0, y0, x1, y1])`, the box that
//   a drag zooms to, or null once it is gone;
// - `attributions(lines)`, HTML, `loaded()` and `styleFailed(text)`;
// - `frame(interval, took)`, how long after the frame before it one was drawn, in
//   milliseconds, and how long the map kept this thread busy for it;
// - `failed(reason, text)`: the map has stopped, as this browser can't draw it,
//   "unsupported", lost its GPU device, "lost", or for another "error".
export async function startMap(options, told) {
  page = told;
  measuring = options.measure;
  try {
    await run(options);
  } catch (error) {
    fail(error);
  }
  return !stopped;
}

async function run({ backend, compiled, canvas, width, height, ratio, style, camera, checked, tileWorkers: count }) {
  // The style's document, fetched while the module starts.
  const preloaded = new Map();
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
    count,
    spawn() {
      const worker = new Worker(new URL("tile-worker.js", import.meta.url), { type: "module" });
      tileWorkers.add(worker);
      return worker;
    },
  });
  const attach = (target) => {
    attached = Promise.withResolvers();
    module.exports.map_start(module.store(target), width, height, ratio, checked);
    return attached.promise;
  };
  let drawnOn = canvas;
  let error = await attach(canvas);
  if (error && backend === "webgl2") {
    // After its GPU process crashed more than once, Chrome gives a site's elements no
    // WebGL2, but still an `OffscreenCanvas`.
    try {
      drawnOn = canvas.transferControlToOffscreen();
    } catch {
      drawnOn = undefined; // The element has a context, which was lost.
    }
    if (drawnOn) error = await attach(drawnOn);
  }
  if (stopped) return;
  if (error) {
    halt();
    page.failed("unsupported", error);
    return;
  }
  questions = new Questions(drawnOn);
  map = module.exports;
  guard(() => {
    // The camera is held to the limits of the projection, which an inline style sets at once.
    setStyleOf(map, style);
    map.map_jump_to(...camera);
    for (const call of queue.splice(0)) call(map);
    // A style without a document to fetch has no news of its own that wants a frame.
    requestFrame();
  });
}

// Calls `call` with the module's exports, or once the map is there, and never once it has
// stopped, and asks for a frame.
export function withMap(call) {
  if (stopped) return;
  if (!map) {
    queue.push(call);
    return;
  }
  const began = performance.now();
  guard(() => {
    call(map);
    requestFrame();
  });
  work += performance.now() - began;
}

export function setStyle(style) {
  withMap((map) => setStyleOf(map, style));
}

function setStyleOf(map, { url, json, terrain }) {
  const text = (value) => (value === undefined ? 0 : module.putText(value));
  map.map_set_style(text(url), text(json && JSON.stringify(json)), text(terrain && JSON.stringify(terrain)));
}

// Asks the map that has started what questions.js lists, for examples/web/check. The
// promise rejects when the map stops before its answer.
export function ask(question) {
  const answer = questions.ask(question);
  withMap((map) => {
    if (question === "panic") map.map_panic();
    if (question === "pixels") map.map_redraw();
  });
  return answer;
}

// Stops the map for good, for the reason `text`, which `ask` rejects with.
export function stopMap(text) {
  halt();
  questions?.stop(new Error(text));
}

function halt() {
  stopped = true;
  map = undefined;
  cancelAnimationFrame(frameRequest);
  clearTimeout(frameTimer);
  if (module?.exports && !module.panicked) module.exports.mln_js_pump_stop();
  for (const worker of tileWorkers) worker.terminate();
}

// Calls into the module, unless the map has stopped.
function guard(call) {
  if (!map) return;
  try {
    call();
  } catch (error) {
    fail(error);
  }
}

// A panic leaves its message in `mlnPanic`, and nothing may run in the module after it, nor
// after another trap.
function fail(error) {
  if (stopped) return;
  if (module && error instanceof WebAssembly.RuntimeError) module.panicked = true;
  halt();
  page.failed("error", globalThis.mlnPanic ?? String(error));
}

// What the module throws in its work between the page's calls. Other errors are the page's.
function uncaught(error) {
  if (module?.panicked || error instanceof WebAssembly.RuntimeError) fail(error);
}
addEventListener("error", (event) => uncaught(event.error));
addEventListener("unhandledrejection", (event) => uncaught(event.reason));

function requestFrame() {
  if (frameRequest === 0 && !stopped) frameRequest = requestAnimationFrame(frame);
}

function frame(time) {
  frameRequest = 0;
  guard(() => {
    const began = performance.now();
    const outcome = map.map_frame(began);
    if (outcome === FAILED || outcome === DEVICE_LOST) {
      halt();
      page.failed(outcome === DEVICE_LOST ? "lost" : "error", "the browser's GPU stopped drawing");
      return;
    }
    const drew = outcome === DRAWN;
    work += performance.now() - began;
    if (measuring && drew) {
      const between = map.map_take_work();
      if (drawnAt !== null) page.frame(time - drawnAt, work + between);
    }
    questions.answerFrame(map, drew);
    if (questions.wantFrame) requestFrame();
    schedule(map.map_next_frame());
    if (drew) work = 0;
    // The next frame's times count only while the map goes on drawing.
    if (frameRequest === 0) drawnAt = null;
    else if (drew) drawnAt = time;
  });
}

// Asks for an animation frame at `at`, as the module's `map_next_frame` gives it. The module
// calls it too, when work that arrived changed that.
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
