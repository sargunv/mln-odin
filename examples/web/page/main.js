// The page: starts the map on the canvas (map-runtime.js) and gives it the canvas's input,
// and has the style picker, the buttons and the camera in the URL.
//
// The URL's parameters: `style`, a key of styles.json or the URL of a style; `backend`,
// what the map draws with, `webgpu`, the default where the browser has it, or `webgl2`;
// `workers`, how many Web Workers lay out tiles; and `debug`, which shows the frames'
// times. Its hash is the camera (camera-hash.js). With `check`, the page is
// examples/web/check's to drive, through `globalThis.mln`.
//
// `backend` and `download`, the module's response, are index.html's.

import { cameraFromHash, hashFromCamera } from "./camera-hash.js";
import { FrameTimes } from "./frame-times.js";
import { ask, setStyle, startMap, stopMap, withMap } from "./map-runtime.js";
import { wheelDelta } from "./wheel.js";

const element = (id) => document.getElementById(id);
const canvas = element("map");
const picker = element("style");
const parameters = new URLSearchParams(location.search);

// Amsterdam, for a style without a place of its own.
const START = [52.37, 4.89, 13, 0, 0];

function showMessage(text) {
  element("message").textContent = text;
  element("message").hidden = false;
}

function giveUp(text) {
  stopMap(text);
  element("buttons").hidden = true;
  picker.disabled = true;
  showMessage(text);
}

// Browsers offer WebGPU only to pages from a secure origin.
const noWebgpu = !navigator.gpu && !isSecureContext ? "WebGPU requires HTTPS or localhost" : "";

const NO_BACKEND =
  "This map draws with WebGPU or WebGL2, and this browser has neither or has turned them off. " +
  (noWebgpu
    ? `${noWebgpu}, and this page came over plain HTTP.`
    : "Recent versions of Chrome, Edge, Safari and Firefox have one of them on most devices.");

run().catch((error) => giveUp(`The map couldn't start: ${error.message}`));

// Loads the page again, to draw with WebGL2.
function fallBack() {
  flushHash();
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
  const measure = parameters.has("debug");
  const checked = parameters.has("check");
  const tileWorkers = parameters.has("workers") ? Number(parameters.get("workers")) : undefined;
  listen();
  element("buttons").hidden = false;
  picker.disabled = false;
  if (measure) frameTimes.probe();
  const options = { backend, compiled, canvas, ...mapSize(), style, camera, measure, checked, tileWorkers };
  if ((await startMap(options, mapEvents)) && checked) globalThis.mln = hooks;
}

// What examples/web/check drives the page with. Each question's promise rejects when the
// map stops before its answer (questions.js).
const hooks = {
  // Resolves to the camera.
  async idle() {
    await ask("idle");
    flushHash();
    return latestCamera;
  },
  nextFrame: () => ask("nextFrame"),
  pixels: () => ask("pixels"),
  panic: () => ask("panic"),
};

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
    setStyle(next);
    const place = cameraOf(next);
    if (place) jumpTo([...place.slice(0, 3), ...latestCamera.slice(3)]);
  });
  showTheme(chosen);
  return chosen;
}

const jumpTo = (camera) => withMap((map) => map.map_jump_to(...camera));
const cameraOf = ({ camera }) => camera && [camera.center[1], camera.center[0], camera.zoom, 0, 0];

function showTheme({ dark }) {
  document.documentElement.dataset.theme = dark ? "dark" : "light";
}

// What the map tells

let shownBearing = 0;

const mapEvents = {
  camera(camera) {
    if (camera[3] !== shownBearing) {
      shownBearing = camera[3];
      element("north").firstElementChild.style.rotate = `${-shownBearing}deg`;
    }
    writeHash(camera);
  },
  box(box) {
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
  attributions: showAttributions,
  loaded() {
    document.documentElement.dataset.map = "loaded";
  },
  styleFailed(text) {
    showMessage(`The style didn't load: ${text}`);
  },
  frame: (interval, took) => frameTimes.add(interval, took),
  failed(reason, text) {
    console.error(`The map failed: ${text}`);
    // A second loss counts as no working WebGPU.
    if (reason === "lost" && firstLossInMinutes()) {
      flushHash();
      location.reload();
    } else if (reason !== "error" && backend === "webgpu") fallBack();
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

const drawing = { webgpu: "WebGPU", webgl2: noWebgpu ? `WebGL2, as ${noWebgpu}` : "WebGL2" }[backend];
const frameTimes = new FrameTimes((text) => {
  element("frames").textContent = `${drawing}. ${text}`;
  element("frames").hidden = false;
});

// The URL's hash

let writtenHash = "";
let hashTimer;
let latestCamera = START;

// Browsers allow few changes of the URL in a second, so it follows the camera late.
function writeHash(camera) {
  latestCamera = camera;
  hashTimer ??= setTimeout(flushHash, 300);
}

// Writes the camera that waits for that, before the page goes away.
function flushHash() {
  if (hashTimer === undefined) return;
  clearTimeout(hashTimer);
  hashTimer = undefined;
  writtenHash = hashFromCamera(latestCamera);
  history.replaceState(null, "", writtenHash);
}

addEventListener("pagehide", flushHash);

addEventListener("hashchange", () => {
  const camera = cameraFromHash(location.hash);
  if (camera && location.hash !== writtenHash) jumpTo(camera);
});

// Input, whose numbers are main_js.odin's for what the DOM names.

const pointerKinds = { mouse: 0, touch: 1, pen: 2 };
const keys = { Escape: 0, "+": 1, "=": 1, "-": 2, _: 2, ArrowLeft: 3, ArrowRight: 4, ArrowUp: 5, ArrowDown: 6 };

function listen() {
  const modifiers = (event) => (event.shiftKey ? 1 : 0) | (event.ctrlKey ? 2 : 0);

  // The canvas starts at the page's corner.
  canvas.addEventListener("pointerdown", (event) => {
    canvas.focus({ preventScroll: true });
    const { pointerId, pointerType, button, clientX, clientY, timeStamp } = event;
    if (button !== 0 && button !== 2) return;
    canvas.setPointerCapture(pointerId);
    const kind = pointerKinds[pointerType] ?? 0;
    withMap((map) => map.map_pointer_down(pointerId, kind, button, clientX, clientY, modifiers(event), timeStamp));
  });
  // A mouse that hovers moves nothing.
  canvas.addEventListener("pointermove", ({ buttons, pointerId, clientX, clientY, timeStamp }) => {
    if (buttons !== 0) withMap((map) => map.map_pointer_move(pointerId, clientX, clientY, timeStamp));
  });
  canvas.addEventListener("pointerup", ({ pointerId, clientX, clientY, timeStamp }) =>
    withMap((map) => map.map_pointer_up(pointerId, clientX, clientY, timeStamp)),
  );
  canvas.addEventListener("pointercancel", ({ pointerId, timeStamp }) =>
    withMap((map) => map.map_pointer_cancel(pointerId, timeStamp)),
  );
  canvas.addEventListener("contextmenu", (event) => event.preventDefault());
  canvas.addEventListener(
    "wheel",
    (event) => {
      event.preventDefault();
      const { notches, amount } = wheelDelta(event);
      if (amount === 0) return;
      const { clientX, clientY, timeStamp } = event;
      withMap((map) => map.map_wheel(clientX, clientY, notches, amount, modifiers(event), timeStamp));
    },
    { passive: false },
  );
  // Safari zooms the page by a trackpad's pinch unless these are prevented too.
  for (const type of ["gesturestart", "gesturechange", "gestureend"]) {
    canvas.addEventListener(type, (event) => event.preventDefault(), { passive: false });
  }

  const key = (name, held, repeat, at) => withMap((map) => map.map_key(keys[name], held, repeat, at));
  const held = (event) => {
    if (event.key === "Shift" || event.key === "Control") {
      withMap((map) => map.map_modifiers(modifiers(event), event.timeStamp));
    }
  };
  canvas.addEventListener("keydown", (event) => {
    held(event);
    // Those with Ctrl or Cmd are the browser's, such as its own zoom.
    if (event.ctrlKey || event.metaKey || event.altKey || !Object.hasOwn(keys, event.key)) return;
    event.preventDefault();
    key(event.key, modifiers(event), event.repeat, event.timeStamp);
  });
  canvas.addEventListener("keyup", held);
  canvas.addEventListener("blur", ({ timeStamp }) => withMap((map) => map.map_blur(timeStamp)));

  element("zoom-in").addEventListener("click", ({ timeStamp }) => key("+", 0, false, timeStamp));
  element("zoom-out").addEventListener("click", ({ timeStamp }) => key("-", 0, false, timeStamp));
  element("north").addEventListener("click", () => withMap((map) => map.map_reset_north()));

  const resize = () => {
    const { width, height, ratio } = mapSize();
    withMap((map) => map.map_resize(width, height, ratio));
  };
  addEventListener("resize", resize);
  // Moving the window to another display changes the ratio, and doesn't always resize.
  const watchRatio = () =>
    matchMedia(`(resolution: ${devicePixelRatio}dppx)`).addEventListener(
      "change",
      () => {
        resize();
        frameTimes.probe();
        watchRatio();
      },
      { once: true },
    );
  watchRatio();
}
