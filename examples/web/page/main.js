// The page: starts the map's Web Worker on the canvas and forwards the canvas's input
// to it, and has the style picker, the buttons and the camera in the URL.
//
// The URL's parameters: `style`, a key of styles.json or the URL of a style; `backend`,
// what the map draws with, `webgpu`, the default where the browser has it, or `webgl2`;
// `workers`, how many Web Workers lay out tiles; and `debug`, which shows the frames'
// times. Its hash is the camera (camera-hash.js). With `check`, the page is
// examples/web/check's to drive, through `globalThis.mln`.
//
// `backend` and `download`, the module's response, are index.html's.

import { cameraFromHash, hashFromCamera } from "./camera-hash.js";
import { wheelDelta } from "./wheel.js";

const element = (id) => document.getElementById(id);
const canvas = element("map");
const picker = element("style");
const parameters = new URLSearchParams(location.search);

// Amsterdam, for a style without a place of its own.
const START = [52.37, 4.89, 13, 0, 0];

let worker;

function showMessage(text) {
  element("message").textContent = text;
  element("message").hidden = false;
}

function giveUp(text) {
  worker?.terminate();
  worker = undefined;
  stop(text);
  element("buttons").hidden = true;
  picker.disabled = true;
  showMessage(text);
}

// The questions to the map

const unanswered = new Map(); // What settles each question's promise, by its number.
let asked = 0;
let stopped; // Why the map stopped, once it did.

function ask(question) {
  return new Promise((resolve, reject) => {
    if (stopped) throw stopped;
    asked += 1;
    unanswered.set(asked, { resolve, reject });
    send({ type: "question", id: asked, question });
  });
}

// What examples/web/check drives the page with. Each question's promise rejects when the
// map stops before its answer (questions.js).
const hooks = {
  idle: () => ask("idle"),
  nextFrame: () => ask("nextFrame"),
  pixels: () => ask("pixels"),
  panic: () => ask("panic"),
};

function stop(text) {
  stopped = new Error(text);
  for (const { reject } of unanswered.values()) reject(stopped);
  unanswered.clear();
}

const NO_BACKEND =
  "This map draws with WebGPU or WebGL2, and this browser has neither or has turned them off. " +
  "Recent versions of Chrome, Edge, Safari and Firefox have one of them on most devices.";

if (canvas.transferControlToOffscreen) {
  run().catch((error) => giveUp(`The map couldn't start: ${error.message}`));
} else {
  giveUp(NO_BACKEND);
}

// Loads the page again, to draw with WebGL2.
function fallBack() {
  const url = new URL(location.href);
  url.searchParams.set("backend", "webgl2");
  location.replace(url);
}

async function run() {
  const compiling = WebAssembly.compileStreaming(download);
  // Until it is awaited below, a failure of its own is not one of the page's.
  compiling.catch(() => {});
  const catalog = await (await fetch("styles.json")).json();
  const style = fillPicker(catalog, parameters.get("style"));
  const compiled = await compiling;

  const camera = cameraFromHash(location.hash) ?? cameraOf(style) ?? START;
  worker = new Worker("map-worker.js", { type: "module" });
  worker.onmessage = ({ data }) => received[data.type](data);
  worker.onerror = (event) => giveUp(`The map stopped: ${event.message}`);
  const offscreen = canvas.transferControlToOffscreen();
  const size = mapSize();
  const measure = parameters.has("debug");
  const checked = parameters.has("check");
  const tileWorkers = parameters.has("workers") ? Number(parameters.get("workers")) : undefined;
  worker.postMessage(
    { type: "start", backend, compiled, canvas: offscreen, ...size, style, camera, measure, checked, tileWorkers },
    [offscreen],
  );
  listen();
  element("buttons").hidden = false;
  picker.disabled = false;
  if (checked) globalThis.mln = hooks;
}

const send = (message) => worker?.postMessage(message);

// The map's size in CSS pixels. The canvas gets the whole number of device pixels
// that the map draws, so that the browser never scales it.
function mapSize() {
  const width = Math.max(innerWidth, 1);
  const height = Math.max(innerHeight, 1);
  const ratio = devicePixelRatio || 1;
  canvas.style.width = `${Math.round(width * ratio) / ratio}px`;
  canvas.style.height = `${Math.round(height * ratio) / ratio}px`;
  return { width, height, ratio };
}

// Styles

let styles = [];

// Lists the catalog's styles and returns the one that the page opens with: that of
// `wanted`, a key or a URL, else the catalog's default.
function fillPicker(catalog, wanted) {
  styles = catalog.styles;
  let chosen = styles.find(({ key }) => key === (wanted ?? catalog.default));
  if (!chosen && wanted && URL.canParse(wanted, location.href)) {
    const url = new URL(wanted, location.href);
    chosen = { key: wanted, name: url.pathname.split("/").findLast(Boolean) ?? url.host, provider: url.host, url: url.href };
    styles = [...styles, chosen];
  }
  chosen ??= styles.find(({ key }) => key === catalog.default) ?? styles[0];
  for (const [provider, offered] of Map.groupBy(styles, ({ provider }) => provider)) {
    const group = document.createElement("optgroup");
    group.label = provider;
    group.append(...offered.map(({ key, name }) => new Option(name, key, false, key === chosen.key)));
    picker.append(group);
  }
  picker.addEventListener("change", () => {
    const next = styles.find(({ key }) => key === picker.value);
    const url = new URL(location.href);
    if (next.key === catalog.default) url.searchParams.delete("style");
    else url.searchParams.set("style", next.key);
    history.replaceState(null, "", url);
    showTheme(next);
    element("message").hidden = true;
    send({ type: "style", style: next });
    const place = cameraOf(next);
    if (place) send({ type: "jump", camera: [...place.slice(0, 3), ...latestCamera.slice(3)] });
  });
  showTheme(chosen);
  return chosen;
}

const cameraOf = ({ camera }) => camera && [camera.center[1], camera.center[0], camera.zoom, 0, 0];

function showTheme({ dark }) {
  document.documentElement.dataset.theme = dark ? "dark" : "light";
}

// What the worker tells

const received = {
  camera({ camera }) {
    element("north").firstElementChild.style.rotate = `${-camera[3]}deg`;
    writeHash(camera);
  },
  box({ box }) {
    element("box").hidden = !box;
    if (!box) return;
    const [x0, y0, x1, y1] = box;
    Object.assign(element("box").style, {
      left: `${Math.min(x0, x1)}px`,
      top: `${Math.min(y0, y1)}px`,
      width: `${Math.abs(x1 - x0)}px`,
      height: `${Math.abs(y1 - y0)}px`,
    });
  },
  attributions({ lines }) {
    showAttributions(lines);
  },
  loaded() {
    document.documentElement.dataset.map = "loaded";
  },
  styleFailed({ text }) {
    showMessage(`The style didn't load: ${text}`);
  },
  frame: showFrame,
  answer({ id, value }) {
    unanswered.get(id).resolve(value);
    unanswered.delete(id);
  },
  failed({ reason, text }) {
    console.error(`The map failed: ${text}`);
    // A second loss counts as no working WebGPU.
    if (reason === "lost" && firstLossInMinutes()) location.reload();
    else if (reason !== "error" && backend === "webgpu") fallBack();
    else if (reason === "unsupported") giveUp(`${NO_BACKEND} (${text})`);
    else giveUp(`The map stopped: ${text}`);
  },
};

// Whether the browser lost the WebGPU device or the WebGL2 context for the first time in a
// while: a page that loads again then gets a new one, but one that is lost over and over is
// broken.
function firstLossInMinutes() {
  const last = Number(sessionStorage.getItem("lost"));
  sessionStorage.setItem("lost", Date.now());
  return Date.now() - last > 60_000;
}

// Shows the sources' attributions, which are HTML of someone else's: only their text
// and links.
function showAttributions(lines) {
  const shown = new Map();
  for (const line of lines) {
    const parts = [];
    const walk = (node) => {
      for (const child of node.childNodes) {
        const link = child.nodeName === "A" && /^https?:/.test(child.href);
        if (child.nodeType === Node.TEXT_NODE) parts.push(child.data);
        else if (link) {
          parts.push(Object.assign(document.createElement("a"), { href: child.href, textContent: child.textContent }));
        } else walk(child);
      }
    };
    const { body } = new DOMParser().parseFromString(line, "text/html");
    walk(body);
    shown.set(body.textContent.trim(), parts);
  }
  const footer = element("attribution");
  footer.replaceChildren(...[...shown.values()].flatMap((parts, index) => (index === 0 ? parts : [" | ", ...parts])));
  footer.hidden = shown.size === 0;
}

const intervals = [];
const times = [];

// The median and the worst of the last frames that were drawn one after the other.
function showFrame({ interval, took }) {
  if (interval === null) return;
  for (const [list, value] of [
    [intervals, interval],
    [times, took],
  ]) {
    list.push(value);
    if (list.length > 120) list.shift();
  }
  const text = (list) => {
    const sorted = list.toSorted((a, b) => a - b);
    return `${sorted[sorted.length >> 1].toFixed(1)} ms, at most ${sorted.at(-1).toFixed(1)}`;
  };
  element("frames").textContent = `A frame every ${text(intervals)}; drawing one takes ${text(times)}`;
  element("frames").hidden = false;
}

// The URL's hash

let writtenHash = "";
let hashTimer;
let latestCamera = START;

// Browsers allow few changes of the URL in a second, so it follows the camera late.
function writeHash(camera) {
  latestCamera = camera;
  hashTimer ??= setTimeout(() => {
    hashTimer = undefined;
    writtenHash = hashFromCamera(latestCamera);
    history.replaceState(null, "", writtenHash);
  }, 300);
}

addEventListener("hashchange", () => {
  const camera = cameraFromHash(location.hash);
  if (camera && location.hash !== writtenHash) send({ type: "jump", camera });
});

// Input

function listen() {
  const time = (event) => performance.timeOrigin + event.timeStamp;
  // main_js.odin's `Dom_Modifiers`.
  const modifiers = (event) => (event.shiftKey ? 1 : 0) | (event.ctrlKey ? 2 : 0);
  // The canvas starts at the page's corner.
  const pointer = (event, type) =>
    send({ type, id: event.pointerId, x: event.clientX, y: event.clientY, time: time(event) });

  canvas.addEventListener("pointerdown", (event) => {
    canvas.focus({ preventScroll: true });
    if (event.button !== 0 && event.button !== 2) return;
    canvas.setPointerCapture(event.pointerId);
    send({
      type: "down",
      id: event.pointerId,
      kind: event.pointerType,
      button: event.button,
      x: event.clientX,
      y: event.clientY,
      modifiers: modifiers(event),
      time: time(event),
    });
  });
  canvas.addEventListener("pointermove", (event) => {
    if (event.buttons !== 0) pointer(event, "move");
  });
  canvas.addEventListener("pointerup", (event) => pointer(event, "up"));
  canvas.addEventListener("pointercancel", (event) => pointer(event, "cancel"));
  canvas.addEventListener("contextmenu", (event) => event.preventDefault());
  canvas.addEventListener(
    "wheel",
    (event) => {
      event.preventDefault();
      const delta = wheelDelta(event);
      if (delta.amount === 0) return;
      send({
        type: "wheel",
        x: event.clientX,
        y: event.clientY,
        ...delta,
        modifiers: modifiers(event),
        time: time(event),
      });
    },
    { passive: false },
  );

  const held = (event) => {
    if (event.key === "Shift" || event.key === "Control") {
      send({ type: "modifiers", modifiers: modifiers(event), time: time(event) });
    }
  };
  const moving = ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "+", "=", "-", "_"];
  canvas.addEventListener("keydown", (event) => {
    held(event);
    // Those with Ctrl or Cmd are the browser's, such as its own zoom.
    if (event.ctrlKey || event.metaKey || event.altKey) return;
    if (!moving.includes(event.key) && event.key !== "Escape") return;
    event.preventDefault();
    key(event.key, modifiers(event), event.repeat);
  });
  canvas.addEventListener("keyup", held);
  canvas.addEventListener("blur", (event) => send({ type: "blur", time: time(event) }));

  const key = (name, modifiers = 0, repeat = false) =>
    send({ type: "key", key: name, modifiers, repeat, time: performance.timeOrigin + performance.now() });
  element("zoom-in").addEventListener("click", () => key("+"));
  element("zoom-out").addEventListener("click", () => key("-"));
  element("north").addEventListener("click", () => send({ type: "north" }));

  // A browser may have stopped some of a page's Web Workers while it was hidden.
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") send({ type: "visible" });
  });
  addEventListener("resize", () => send({ type: "resize", ...mapSize() }));
  // Moving the window to another display changes the ratio, and doesn't always resize.
  const watchRatio = () =>
    matchMedia(`(resolution: ${devicePixelRatio}dppx)`).addEventListener(
      "change",
      () => {
        send({ type: "resize", ...mapSize() });
        watchRatio();
      },
      { once: true },
    );
  watchRatio();
}
