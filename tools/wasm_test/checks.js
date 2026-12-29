// The checks of the engine as a WebAssembly module, the same in Node and in a Web
// Worker of a browser.

import { webgpuImports } from "../../backends/webgpu/webgpu.js";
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
// The engine's test images, and their sizes.
const IMAGES = {
  "no_profile.png": "1x1",
  "no_profile_alpha.png": "1x1",
  "profile.png": "1x1",
  "profile_alpha.png": "1x1",
  "tile.jpeg": "256x256",
  "tile.png": "256x256",
  "tile.webp": "256x256",
};
const TILES = { tilejson: "3.0.0", tiles: ["test:{z}/{x}/{y}.pbf"], minzoom: 0, maxzoom: 14 };

// A style with a source of each kind, a sprite and glyphs, whose view at zoom 2 has
// the four tiles of the vector source and those that the others are scaled from.
// The Latin labels take glyphs from the server, and the Japanese one the
// device's fonts.
function served(assets) {
  const labels = { "text-font": ["Open Sans Semibold", "Arial Unicode MS Bold"] };
  return {
    version: 8,
    sprite: `${assets}/sprites/emerald`,
    glyphs: `${assets}/glyphs/{fontstack}/{range}.pbf`,
    sources: {
      satellite: {
        type: "raster",
        tiles: [`${assets}/tiles/{z}-{x}-{y}.satellite.png`],
        minzoom: 1,
        maxzoom: 1,
        tileSize: 512,
      },
      terrain: {
        type: "raster-dem",
        tiles: [`${assets}/tiles/jaxa/{z}-{x}-{y}.terrain.webp`],
        minzoom: 1,
        maxzoom: 1,
        tileSize: 512,
      },
      streets: { type: "vector", tiles: [`${assets}/tiles/{z}-{x}-{y}.mvt`], minzoom: 2, maxzoom: 2 },
      tokyo: {
        type: "geojson",
        data: { type: "Feature", properties: { name: "東京" }, geometry: { type: "Point", coordinates: [30, 10] } },
      },
    },
    layers: [
      { id: "satellite", type: "raster", source: "satellite" },
      { id: "terrain", type: "hillshade", source: "terrain" },
      { id: "land", type: "fill", source: "streets", "source-layer": "landcover", paint: { "fill-pattern": "grass_noise" } },
      { id: "borders", type: "line", source: "streets", "source-layer": "admin" },
      {
        id: "countries",
        type: "symbol",
        source: "streets",
        "source-layer": "country_label",
        layout: { ...labels, "text-field": ["get", "name_en"], "icon-image": "us_highway_2" },
      },
      { id: "tokyo", type: "symbol", source: "tokyo", layout: { ...labels, "text-field": ["get", "name"] } },
    ],
  };
}

// The same with what Node can load, which decodes no images and has no fonts.
function servedToNode(assets) {
  const { sprite, ...style } = served(assets);
  const { satellite, terrain, tokyo, ...sources } = style.sources;
  const layers = style.layers.filter(({ source, paint }) => sources[source] && !paint);
  delete layers.find(({ id }) => id === "countries").layout["icon-image"];
  return { ...style, sources, layers };
}

// Runs every check on the module whose bytes, `Response` or `WebAssembly.Module`
// `source` makes, and gives `report` a line for each. `origin` is server.js's, and
// `browser` whether this is a browser's Web Worker, which has more services than
// Node. Resolves to how many ran and how many failed.
export async function run(source, report, { origin, browser }) {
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
    "fetches from a server": async () => {
      // Without caching headers, a response counts as expired at once.
      expectText(await session.fetch({ url: `${origin}/whole` }), "data: 0123456789\nexpired");
      expectText(await session.fetch({ url: `${origin}/empty` }), "no content\nexpired");
      expectText(await session.fetch({ url: `${origin}/ranged`, first: 2, last: 4 }), "data: 234\ntotal size: 10\nexpired");
    },
    "says why a server gives nothing": async () => {
      expectText(await session.fetch({ url: `${origin}/images/none.png` }), "Not_Found error: HTTP status code 404");
      expectText(await session.fetch({ url: `${origin}/broken` }), "Server error: HTTP status code 503");
      for (const path of ["unreachable", "cut"]) {
        const text = await session.fetch({ url: `${origin}/${path}` });
        expect(text.startsWith("Connection error: "), `for ${path} it has ${text}`);
      }
      const whole = await session.fetch({ url: `${origin}/whole`, first: 2, last: 4 });
      expect(whole.startsWith("Other error: "), `for a range of a server that has none it has ${whole}`);
    },
    "asks for images as what it decodes, and sends the host's headers": async () => {
      await session.fetch({ url: `${origin}/whole?image`, image: true, header: "X-Key", value: "secret" });
      const { headers } = (await logOf(origin)).at(-1);
      expectText(headers.accept, "image/png, image/webp, image/jpeg, */*;q=0.1");
      expectText(headers["x-key"], "secret");
      expectText(await session.fetch({ url: `${origin}/moved` }), "data: 0123456789\nexpired");
      const moved = await session.fetch({ url: `${origin}/moved`, header: "X-Key", value: "secret" });
      expect(moved.startsWith("Other error: "), `it followed a redirect with the host's header: ${moved}`);
    },
    "stops the transfer of a request that is dropped": async () => {
      for (const path of ["/slow", "/stuck"]) {
        const id = session.startFetch({ url: `${origin}${path}` });
        await until(`the server has the request for ${path}`, async () =>
          (await logOf(origin)).some((entry) => entry.path === path));
        // Time for the head of the response to come.
        await new Promise((resolve) => setTimeout(resolve, 50));
        session.exports.test_fetch_drop(id);
        await until(`the server sees the client of ${path} go`, async () =>
          (await logOf(origin)).some((entry) => entry.path === path && entry.dropped));
        expect(!session.responses.has(id), "it was answered");
      }
    },
    "takes a response that the page fetched ahead": async () => {
      const url = `${origin}/ahead`;
      session.preloaded.set(url, Promise.resolve(new Response("fetched ahead")));
      expectText(await session.fetch({ url }), "data: fetched ahead\nexpired");
      expectText(await session.fetch({ url }), "Not_Found error: HTTP status code 404");
      session.preloaded.set(url, Promise.reject(new Error("it failed")));
      expectText(await session.fetch({ url }), "Not_Found error: HTTP status code 404");
    },
    ...(browser && {
      "asks the server whether a copy is current": async () => {
        const url = `${origin}/tagged`;
        const tagged = (entry) => entry.path === "/tagged";
        expectText(await session.fetch({ url }), 'data: 0123456789\netag: "one"');
        expectText(await session.fetch({ url }), 'data: 0123456789\netag: "one"');
        expect((await logOf(origin)).filter(tagged).length === 1, "the browser's cache didn't serve the copy");
        await session.fetch({ url, etag: '"one"' });
        const asked = (await logOf(origin)).filter(tagged);
        expect(asked.length === 2, `the server was asked ${asked.length} times`);
        expectText(asked[1].headers["if-none-match"], '"one"');
      },
      "shows a stored copy when the server can't be reached": async () => {
        const url = `${origin}/stored`;
        expectText(await session.fetch({ url }), 'data: 0123456789\netag: "kept"\nexpired');
        expectText(await session.fetch({ url }), 'data: 0123456789\netag: "kept"\nexpired');
        const asked = (await logOf(origin)).filter((entry) => entry.path === "/stored");
        expect(asked.length >= 2, "the server wasn't asked again");
        const checked = await session.fetch({ url, etag: '"kept"' });
        expect(checked.startsWith("Connection error: "), `a requester with a copy got ${checked}`);
      },
      "follows the browser's network state": async () => {
        expect(session.exports.test_network_online() === 1, "it starts offline");
        globalThis.dispatchEvent(new Event("offline"));
        expect(session.exports.test_network_online() === 0, "it stays online");
        globalThis.dispatchEvent(new Event("online"));
        expect(session.exports.test_network_online() === 1, "it stays offline");
      },
      "decodes images as the engine's own decoder does": async () => {
        for (const [name, size] of Object.entries(IMAGES)) {
          const image = await session.decode(await bytesOf(`${origin}/images/${name}`));
          expect(image.error === "", `${name}: ${image.error}`);
          expectText(`${image.width}x${image.height}`, size);
          // Decoders may round a JPEG's texels differently.
          const most = name.endsWith(".jpeg") ? 4 : 0;
          expect(image.difference <= most, `${name}: a byte differs by ${image.difference}`);
        }
        const broken = (await bytesOf(`${origin}/images/tile.png`)).slice(0, 100);
        expect((await session.decode(broken)).error !== "", "it decoded a part of an image");
        expect((await session.decode(new TextEncoder().encode("text"))).error !== "", "it decoded text");
      },
      "draws glyphs in the device's fonts": async () => {
        const letter = session.glyph("Open Sans Bold", "A", "");
        expect(letter.inked > 100, `A has ${letter.text}`);
        const comma = session.glyph("Open Sans Bold", ",", "");
        expect(comma.advance < letter.advance && comma.inked < letter.inked, `a comma has ${comma.text}`);
        const wide = session.glyph("Noto Sans CJK JP", "東", "ja");
        expect(wide.advance >= 22 && wide.advance <= 26, `東 has ${wide.text}`);
        expectText(session.glyph("sans-serif", "\ud800", "").text, "none");
      },
    }),
    "sorts and formats in the locale of an expression": async () => {
      const evaluate = (expression) => session.evaluate(expression);
      const collator = (options) => ["collator", options];
      expectText(evaluate(["<", "z", "ä", collator({ locale: "sv" })]), "Bool(true)");
      expectText(evaluate(["<", "z", "ä", collator({ locale: "de" })]), "Bool(false)");
      expectText(evaluate(["==", "resume", "Résumé", collator({ locale: "fr" })]), "Bool(true)");
      expectText(
        evaluate(["==", "a", "A", collator({ locale: "fr", "case-sensitive": true })]),
        "Bool(false)",
      );
      expectText(evaluate(["resolved-locale", collator({ locale: "sv" })]), 'String("sv")');
      const format = (options) => evaluate(["number-format", 1234.565, options]);
      expectText(format({ locale: "de-DE" }), 'String("1.234,565")');
      expectText(format({ locale: "en-US", currency: "USD" }), 'String("$1,234.56")');
      expectText(format({ locale: "en-US", "max-fraction-digits": 0 }), 'String("1,235")');
      expectText(format({ locale: "en-US", unit: "kilometer" }), 'String("1,234.565 km")');
      // What `Intl` accepts no tag of is formatted in the default locale.
      expect(!format({ locale: "not a locale" }).startsWith("error"), format({ locale: "not a locale" }));
      const refused = format({ locale: "en-US", currency: "none" });
      expect(refused.startsWith("error: "), `for no currency it has ${refused}`);
    },
    "loads a map's tiles, sprite and glyphs from a server": async () => {
      session.events = [];
      const style = browser ? served(`${origin}/assets`) : servedToNode(`${origin}/assets`);
      session.withText(JSON.stringify(style), (pointer, size) => session.exports.test_set_style_json(pointer, size));
      session.exports.test_jump_to(0, 0, 2);
      expect(session.exports.test_open_renderer() === 1, "there is no renderer");
      await session.until("the map is loaded and at rest", () => {
        session.exports.test_render_frame();
        return session.events.includes("loading finished") && session.events.includes("idle");
      });
      const { events } = session;
      const failures = events.filter((event) => /error|failed/i.test(event));
      expect(failures.length === 0, `it reports ${failures.join(", ")}`);
      const parsed = (tiles) =>
        tiles.forEach((tile) => expect(events.includes(`tile End_Parse: ${tile}`), `no ${tile} in ${events.join(", ")}`));
      const corners = (source, z, from) =>
        [0, 1].flatMap((x) => [0, 1].map((y) => `${source}/${z}/${from + x}/${from + y}`));
      parsed(corners("streets", 2, 1));
      expect(events.includes("style loaded"), "the style isn't loaded");
      expect(events.some((event) => event.startsWith("glyphs loaded: 0-255")), "the glyphs aren't loaded");
      const paths = (await logOf(origin)).map(({ path }) => path);
      const ranges = paths.filter((path) => path.endsWith(".pbf")).map((path) => path.match(/(\d+)-\d+\.pbf$/)[1]);
      if (browser) {
        parsed([...corners("satellite", 1, 0), ...corners("terrain", 1, 0)]);
        expect(events.includes("sprite loaded"), "the sprite isn't loaded");
        expect(ranges.every((first) => Number(first) < 0x2000), `it asked the server for the ranges ${ranges}`);
      }
      report(`     it reports ${tally(events)}; the server had ${paths.filter((path) => path.startsWith("/assets/tiles")).length} requests for tiles`);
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
  // The responses to `startFetch`, by its ids.
  responses = new Map();
  // What the page fetched ahead, by URL.
  preloaded = new Map();
  #lastFetch = 0;
  #decoded = null;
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
        fetched: (id, text, size) => session.responses.set(id, module.text(text, size)),
        image_decoded: (width, height, difference, error, size) =>
          session.#decoded({ width, height, difference, error: module.text(error, size) }),
      },
    });
    const preloaded = (url) => {
      const response = session.preloaded.get(url);
      session.preloaded.delete(url);
      return response;
    };
    session.module = await start(await source(), {
      imports: [(module) => engineImports(module, { preloaded }), webgpuImports, page],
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

  // Has the engine's transport fetch `url`. Returns the request's id.
  startFetch({ url, header = "", value = "", etag = "", first = "", last = "", image = false }) {
    const id = (this.#lastFetch += 1);
    const text = [url, header, value, etag, first, last, image ? "image" : ""].join("\n");
    this.withText(text, (pointer, size) => this.exports.test_fetch(id, pointer, size));
    return id;
  }

  // Resolves to what came of `startFetch`.
  async fetch(options) {
    const id = this.startFetch(options);
    await until(`a response from ${options.url}`, () => this.responses.has(id));
    this.exports.test_fetch_drop(id);
    return this.responses.get(id);
  }

  // Has the browser decode the image in `bytes`, as the engine does for a map.
  decode(bytes) {
    return new Promise((resolve) => {
      this.#decoded = resolve;
      const pointer = this.module.put(bytes);
      this.exports.test_decode(pointer, bytes.length);
      this.exports.mln_js_free(pointer);
    });
  }

  // The glyph of `character` in the device's font `name`.
  glyph(name, character, language) {
    const text = this.module.takeText(
      this.withText(name, (pointer, size) =>
        this.withText(language, (languagePointer, languageSize) =>
          this.exports.test_glyph(pointer, size, character.charCodeAt(0), languagePointer, languageSize))),
    );
    const [, advance, inked] = text.match(/advance (\d+) .*inked (\d+)/)?.map(Number) ?? [];
    return { text, advance, inked };
  }

  // What the expression evaluates to, as text.
  evaluate(expression) {
    return this.module.takeText(
      this.withText(JSON.stringify(expression), (pointer, size) => this.exports.test_evaluate(pointer, size)),
    );
  }

  // Resolves once `done` holds, asked after each turn of the event loop.
  async until(what, done) {
    await until(what, () => (this.drain(), done()), () => `; events: ${this.events.join(", ")}`);
  }
}

// Resolves once `done` holds, or resolves to true, asked after each turn of the event
// loop. `otherwise` adds to the error when it doesn't in time.
async function until(what, done, otherwise = () => "") {
  const end = performance.now() + PATIENCE;
  while (!(await done())) {
    if (performance.now() > end) throw new Error(`waited in vain: ${what}${otherwise()}`);
    await turn();
  }
}

function expectText(text, expected) {
  expect(text === expected, `it has ${JSON.stringify(text)} rather than ${JSON.stringify(expected)}`);
}

// The requests that the server had, and what became of each.
async function logOf(origin) {
  return (await fetch(`${origin}/log`)).json();
}

async function bytesOf(url) {
  return new Uint8Array(await (await fetch(url)).arrayBuffer());
}

// How many there are of each kind of event.
function tally(events) {
  const counts = new Map();
  for (const event of events) {
    const kind = event.split(":")[0];
    counts.set(kind, (counts.get(kind) ?? 0) + 1);
  }
  return [...counts].map(([kind, count]) => `${count} ${kind}`).join(", ");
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
