// The checks of the engine as a WebAssembly module, the same in Node and in a Web
// Worker of a browser.

import { engineImports } from "../../engine/web.js";
import { start } from "../../sys/web/module.js";

// How long a check may wait for what it expects.
const PATIENCE = 10_000;

const STYLE = {
  version: 8,
  sources: {
    shapes: {
      type: "geojson",
      data: { type: "Polygon", coordinates: [[[0, 0], [10, 0], [10, 10], [0, 0]]] },
    },
    tiles: { type: "vector", url: "test:tiles.json" },
  },
  layers: [
    {
      id: "background",
      type: "background",
      paint: { "background-color": ["interpolate", ["exponential", 1.5], ["zoom"], 0, "red", 10, "blue"] },
    },
    { id: "shapes", type: "fill", source: "shapes", paint: { "fill-color": "green" } },
    { id: "tiles", type: "line", source: "tiles", "source-layer": "x" },
  ],
};
const TILES = { tilejson: "3.0.0", tiles: ["test:{z}/{x}/{y}.pbf"], minzoom: 0, maxzoom: 14 };

// Runs every check on the module whose bytes, `Response` or `WebAssembly.Module`
// `source` makes, and gives `report` a line for each. Resolves to how many ran
// and how many failed.
export async function run(source, report) {
  const channels = watchChannels();
  const logged = watchConsole();
  const outcome = { ran: 0, failed: 0 };
  const session = await Session.open(source);
  const checks = {
    "starts and registers the built-in types": async () => {
      expect(session.exports.test_open() === 1, "the map wasn't made");
    },
    "loads a style from JSON": async () => {
      const text = JSON.stringify({ ...STYLE, sources: { shapes: STYLE.sources.shapes }, layers: STYLE.layers.slice(0, 2) });
      expect(session.withText(text, (pointer, size) => session.exports.test_set_style_json(pointer, size)) === 1,
        "the style didn't parse");
      await session.until("the style loads", () => session.events.includes("style loaded"));
    },
    "refuses a style that is no JSON": async () => {
      expect(session.withText("{", (pointer, size) => session.exports.test_set_style_json(pointer, size)) === 0,
        "the style parsed");
      session.drain();
      expect(session.events.some((event) => event.startsWith("loading failed: ")), `events: ${session.events}`);
    },
    "loads a style and its sources from the page": async () => {
      session.events = [];
      session.withText("test:style.json", (pointer, size) => session.exports.test_set_style_url(pointer, size));
      session.answer("test:style.json", await session.request("test:style.json"), JSON.stringify(STYLE));
      const tiles = await session.request("test:tiles.json");
      session.answer("test:tiles.json", tiles, JSON.stringify(TILES));
      await session.until("the source loads", () => session.events.includes("source changed: tiles"));
      expect(session.events.includes("style loaded"), `events: ${session.events}`);
    },
    "cancels the request of a style that another replaces": async () => {
      session.withText("test:slow.json", (pointer, size) => session.exports.test_set_style_url(pointer, size));
      const id = await session.request("test:slow.json");
      session.withText("test:missing.json", (pointer, size) => session.exports.test_set_style_url(pointer, size));
      await session.until("the request is cancelled", () => session.cancelled.includes(id));
      session.answer("test:slow.json", id, null);
      session.events = [];
      session.answer("test:missing.json", await session.request("test:missing.json"), null);
      await session.until("loading fails", () => session.events.some((event) => event.startsWith("loading failed: ")));
    },
    "answers a request that no transport serves with an error": async () => {
      session.events = [];
      session.withText("https://example.invalid/style.json",
        (pointer, size) => session.exports.test_set_style_url(pointer, size));
      await session.until("loading fails", () => session.events.some((event) => event.startsWith("loading failed: ")));
    },
    "runs the pool's tasks in slices, with the event loop between them": async () => {
      const done = [session.exports.test_tasks_done()];
      const listener = () => done.push(session.exports.test_tasks_done());
      const port = channels.at(-1).port1;
      port.addEventListener("message", listener);
      session.exports.test_spawn_tasks(20, 3);
      await session.until("the tasks run", () => session.exports.test_tasks_done() === 20);
      port.removeEventListener("message", listener);
      // A slice starts no task once 4 ms have passed. The pump's watchdog may
      // run some slices from a timer instead.
      const slices = done.slice(1).filter((count, index) => count > done[index]).length;
      expect(slices >= 5, `after each message, this many had run: ${done}`);
    },
    "runs a step once its time has come": async () => {
      const begun = performance.now();
      session.exports.test_step_after(50);
      await session.until("the step runs", () => session.steps === 1);
      const waited = performance.now() - begun;
      expect(waited >= 49, `it ran after ${waited} ms`);
    },
    "goes on when the browser closes the pump's channel": async () => {
      const opened = channels.length;
      expect(opened > 0, "the pump opened no channel");
      channels.at(-1).port1.close();
      channels.at(-1).port2.close();
      session.exports.test_step_after(0);
      await session.until("the step runs", () => session.steps === 2);
      expect(channels.length === opened + 1, `the pump opened ${channels.length - opened} channels`);
    },
    "logs the engine's events to the console": async () => {
      const line = logged.find(([level, line]) => level === "error" && line.startsWith("[mln_engine"));
      expect(line, `it has ${JSON.stringify(logged)}`);
    },
    "replies to a tile worker's frame that can't be read": async () => {
      expect(session.exports.test_tile_worker() === 1, "it didn't reply once");
    },
    "draws no frame without a target": async () => {
      expect(session.exports.test_render_unready() === 1, "the target was ready");
    },
    "frees what the map and its context took": async () => {
      session.exports.test_close();
      await session.until("the memory is freed", () => session.exports.test_allocations() === 0);
    },
    "traps on a panic, with its message": async () => {
      let trapped = false;
      try {
        session.exports.test_panic();
      } catch (error) {
        trapped = error instanceof WebAssembly.RuntimeError;
      }
      expect(trapped, "it returned");
      expect(globalThis.mlnPanic === "panic: the page asked for it", `mlnPanic is ${globalThis.mlnPanic}`);
      expect(session.printed.some((line) => line.endsWith("panic: the page asked for it")), `printed: ${session.printed}`);
    },
    // In an instance of its own, as the one above trapped.
    "runs no slice once its pump is stopped": async () => {
      const other = await Session.open(source);
      other.exports.mln_js_pump_stop();
      other.exports.test_step_after(0);
      await new Promise((resolve) => setTimeout(resolve, 300));
      expect(other.steps === 0, "a step ran");
    },
  };
  for (const [name, check] of Object.entries(checks)) {
    outcome.ran += 1;
    const begun = performance.now();
    try {
      await check();
      report(`PASS ${name} (${(performance.now() - begun).toFixed(1)} ms)`);
    } catch (error) {
      outcome.failed += 1;
      report(`FAIL ${name}: ${error.stack ?? error}`);
    }
  }
  report(`the module's memory: ${(session.module.memory.length / 2 ** 20).toFixed(1)} MiB`);
  for (const channel of channels) channel.port1.close();
  return outcome;
}

// An instance of the module, with what it told the page.
class Session {
  events = [];
  cancelled = [];
  steps = 0;
  printed = [];
  // The ids of the requests that wait, by their URLs.
  #requests = new Map();

  static async open(source) {
    const session = new Session();
    const page = (module) => ({
      mln_wasm_test: {
        map_woken() {},
        map_event: (text, size) => session.events.push(module.text(text, size)),
        resource_requested: (id, url, size) => session.#requests.set(module.text(url, size), id),
        resource_cancelled: (id) => session.cancelled.push(id),
        step_ran: () => (session.steps += 1),
      },
    });
    session.module = await start(await source(), {
      imports: [engineImports, page],
      print: (_, line) => session.printed.push(line),
    });
    return session;
  }

  get exports() {
    return this.module.exports;
  }

  // Takes the map's events since the last time.
  drain() {
    this.exports.test_drain_events();
  }

  // Calls `take` with `text` in the module's memory, which it doesn't keep.
  withText(text, take) {
    const [pointer, size] = this.#put(text);
    try {
      return take(pointer, size);
    } finally {
      this.exports.mln_js_free(pointer);
    }
  }

  #put(text) {
    const bytes = new TextEncoder().encode(text);
    const pointer = this.exports.mln_js_allocate(bytes.length);
    this.module.bytes(pointer, bytes.length).set(bytes);
    return [pointer, bytes.length];
  }

  // The id of the map's request for `url`, once it asks.
  async request(url) {
    await this.until(`a request for ${url}`, () => this.#requests.has(url));
    return this.#requests.get(url);
  }

  // Answers it with `text`, or that there is none for null.
  answer(url, id, text) {
    this.#requests.delete(url);
    this.exports.test_respond(id, ...(text === null ? [0, -1] : this.#put(text)));
  }

  // Resolves once `done` holds, asked after each turn of the event loop.
  async until(what, done) {
    const end = performance.now() + PATIENCE;
    for (;;) {
      this.drain();
      if (done()) return;
      if (performance.now() > end) throw new Error(`waited in vain: ${what}; events: ${this.events.join(", ")}`);
      await turn();
    }
  }
}

function expect(holds, otherwise) {
  if (!holds) throw new Error(otherwise);
}

// Resolves after one turn of the event loop.
function turn() {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

// The channels that are made from now on.
function watchChannels() {
  const channels = [];
  globalThis.MessageChannel = class extends MessageChannel {
    constructor() {
      super();
      channels.push(this);
    }
  };
  return channels;
}

// What is written to the console from now on, instead of it.
function watchConsole() {
  const logged = [];
  for (const level of ["debug", "log", "warn", "error"]) {
    console[level] = (...values) => logged.push([level, values.join(" ")]);
  }
  return logged;
}
