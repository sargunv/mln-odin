// The tile workers of a map in a browser: Web Workers, each with an instance of its own
// of the map's module, which lay out the tiles that the map sends them. Both ends of
// what they post are here: the map's (web_tile_workers_js.odin) and a Web Worker's
// (web_tile_worker_js.odin).
//
// The map's side opens a session for each renderer with `{ session, compiled,
// dataCacheBytes }`, sends its jobs as `[session, frame]`, ends it with
// `[session, null]`, and asks whether the Web Worker is alive with `{ ping }`. A Web
// Worker answers with `[session, [frame, ...]]` and `{ pong }`. One whose module panicked
// sends `{ fatal }`, with the `job` that it panicked in, if one ran, and one whose module
// didn't start `{ setupError }`, and nothing after that.
//
// A frame is an array: a `Uint8Array` of its bytes, then its payloads, each a
// `Uint8Array` or an `ImageBitmap`, all transferred. A message of another shape, or one
// that names a bitmap twice, is rejected whole, and its bitmaps are closed.

// The `TileWorkers` of each module that has some.
const pools = new WeakMap();

function poolOf(module) {
  if (!pools.has(module)) pools.set(module, new TileWorkers(module));
  return pools.get(module);
}

// Sets how `module` starts the Web Workers for its maps' tiles: `count` of them, by
// default one fewer than the browser's logical processors, from one to four, each from
// `spawn(instance)`, which returns a new `Worker` whose script calls `serveTileWorkers`.
// Without a `spawn`, or for none, a map lays its tiles out on its own thread.
//
// They start with the first map that draws, all maps of the module share them, and they
// end with the last. Those that run go on for the maps that have them. Each map's caches
// of tile data divide 32 MiB across its Web Workers, but have 4 MiB in each, unless
// `dataCacheBytes` says how much.
export function configureTileWorkers(module, { count = -1, spawn, dataCacheBytes = -1 } = {}) {
  module.exports.mln_js_tile_workers_configure(count, spawn ? module.store(spawn) : 0, dataCacheBytes);
}

// Pings the Web Workers of `module`'s maps, and replaces each that doesn't answer in
// `timeout` milliseconds, as a browser may stop those of a page in the background without
// a word. A page calls it when it becomes visible again. A module on the page's own thread
// does so by itself.
export function ensureTileWorkers(module, timeout = 500) {
  return poolOf(module).ensure(timeout);
}

// What `tile_job_began` told of the job that runs in this Web Worker: its `session` and its
// `header`. A panic leaves it here.
let job;

// Runs tile workers in this Web Worker. `start(compiled)` resolves to the `Module` of the
// `WebAssembly.Module` that the map runs, and `serve(module, session, dataCacheBytes)`
// calls the export of its that calls `web_tile_worker_serve`.
export function serveTileWorkers(start, serve) {
  let module;
  let starting = false;
  let dead = false;
  const queue = [];
  const end = (message) => {
    if (dead) return;
    dead = true;
    queue.length = 0;
    postMessage(message);
  };
  const fatal = (error) => end({ fatal: globalThis.mlnPanic ?? String(error), job });

  const handle = (data) => {
    if (dead) return;
    try {
      if (Array.isArray(data)) receive(data);
      else if ("ping" in data) module.exports.mln_js_tile_worker_ping(data.ping);
      else if ("session" in data) serve(module, data.session, data.dataCacheBytes);
    } catch (error) {
      fatal(error);
    }
  };
  const receive = ([session, frame]) => {
    if (frame === null) {
      module.exports.mln_js_tile_worker_close(session);
      return;
    }
    // The empty request that stands for a malformed one gets an empty reply, by which the
    // map knows that this Web Worker is of no more use.
    const parts = isMessage([frame]) ? frame : [new Uint8Array(0)];
    module.exports.mln_js_tile_worker_request(session, ...put(module, parts));
  };

  // What throws outside `handle`: the module's work between requests.
  addEventListener("error", (event) => {
    event.preventDefault();
    fatal(event.error ?? event.message);
  });
  addEventListener("unhandledrejection", (event) => {
    event.preventDefault();
    fatal(event.reason);
  });
  onmessage = ({ data }) => {
    if (module) {
      handle(data);
      return;
    }
    if (dead) return;
    queue.push(data);
    if (starting || !data.compiled) return;
    starting = true;
    start(data.compiled).then(
      (started) => {
        module = started;
        for (const queued of queue.splice(0)) handle(queued);
      },
      (error) => end({ setupError: String(error) }),
    );
  };
}

// For web_tile_workers_js.odin and web_tile_worker_js.odin.
export function tileWorkerImports(module) {
  // The frames of the next message, and what it transfers.
  let frames = [];
  let transfer = new Set();
  const post = (target, session, batch) => {
    const message = [session, batch ? frames : frames[0]];
    const transferred = [...transfer];
    frames = [];
    transfer = new Set();
    try {
      target.postMessage(message, transferred);
      return 1;
    } catch (error) {
      console.error("posting to or from a tile worker failed:", error);
      for (const value of transferred) if (isBitmap(value)) value.close();
      return 0;
    }
  };
  return {
    hardware_threads: () => globalThis.navigator?.hardwareConcurrency ?? 2,
    tile_worker_start(worker, spawn, instance) {
      try {
        poolOf(module).start(worker, module.objects[spawn](instance));
        return 0;
      } catch (error) {
        return module.putText(error);
      }
    },
    tile_worker_stop: (worker) => poolOf(module).stop(worker),
    tile_worker_open: (worker, session, dataCacheBytes) => poolOf(module).open(worker, session, dataCacheBytes),
    tile_worker_close: (worker, session) => poolOf(module).workers.get(worker).worker.postMessage([session, null]),
    tile_frame_add(bytes, size, payloads, count) {
      const frame = [module.bytes(bytes, size).slice()];
      for (const object of module.words(payloads, count)) {
        frame.push(module.objects[object]);
        module.free(object);
      }
      for (const part of frame) transfer.add(isBitmap(part) ? part : part.buffer);
      frames.push(frame);
    },
    tile_requests_post: (worker, session) => post(poolOf(module).workers.get(worker).worker, session, false),
    tile_replies_post(session) {
      if (post(globalThis, session, true)) return 1;
      // Without a header the map's side takes this Web Worker as lost, and its jobs go to
      // another.
      globalThis.postMessage([session, [[new Uint8Array(0)]]]);
      return 0;
    },
    tile_worker_pong: (token) => globalThis.postMessage({ pong: token }),
    tile_job_began: (session, header, size) => (job = { session, header: module.bytes(header, size).slice() }),
    tile_job_ended: () => (job = undefined),
  };
}

// The Web Workers that a module's maps have, by the address of the module's
// `Worker_Handle`.
class TileWorkers {
  workers = new Map();
  #module;
  #ensuring;
  #lastToken = 0;
  #watching = false;

  constructor(module) {
    this.#module = module;
  }

  start(handle, worker) {
    const entry = { worker, pings: new Map(), end: null };
    this.workers.set(handle, entry);
    // Nothing calls into a module that has panicked, or for a Web Worker that is gone.
    const listen = (type, listener) =>
      worker.addEventListener(type, (event) => {
        if (!this.#module.panicked && this.workers.get(handle) === entry) listener(event);
      });
    listen("message", ({ data }) => this.#receive(handle, entry, data));
    // The script didn't load: errors in it are its own to report.
    listen("error", (event) => this.#fail(handle, entry, { message: event.message || "its script didn't load", atStart: true }));
    this.#watch();
  }

  stop(handle) {
    const entry = this.workers.get(handle);
    if (!entry) return;
    this.workers.delete(handle);
    entry.worker.terminate();
    for (const answer of entry.pings.values()) answer(false);
  }

  open(handle, session, dataCacheBytes) {
    const entry = this.workers.get(handle);
    entry.worker.postMessage({ session, compiled: this.#module.compiled, dataCacheBytes });
    // One that ended before says so again, once this call into the module is over.
    if (entry.end) queueMicrotask(() => this.#fail(handle, entry, entry.end));
  }

  #receive(handle, entry, data) {
    if (Array.isArray(data)) {
      const [session, batch] = data;
      if (!isMessage(batch)) {
        this.#module.exports.mln_js_tile_worker_reply(handle, session, 0, 0, 0, 0);
        return;
      }
      for (const frame of batch) {
        this.#module.exports.mln_js_tile_worker_reply(handle, session, ...put(this.#module, frame));
      }
    } else if ("pong" in data) entry.pings.get(data.pong)?.(true);
    else if ("setupError" in data) this.#fail(handle, entry, { message: data.setupError, atStart: true });
    else if ("fatal" in data) this.#fail(handle, entry, { message: data.fatal, atStart: false, job: data.job });
  }

  // `end` says how the Web Worker ended: its `message`, whether that was `atStart`, before
  // its module ran, and the `job` that it ran.
  #fail(handle, entry, end) {
    entry.end = end;
    const module = this.#module;
    if (module.panicked || this.workers.get(handle) !== entry) return;
    const { session, header } = end.job ?? { session: 0, header: new Uint8Array(0) };
    const message = module.putText(end.message);
    module.exports.mln_js_tile_worker_failed(handle, message, end.atStart, session, module.put(header), header.length);
  }

  // Calls that come while one runs share it.
  ensure(timeout) {
    this.#ensuring ??= Promise.all([...this.workers].map((worker) => this.#check(worker, timeout))).finally(() => {
      this.#ensuring = undefined;
    });
    return this.#ensuring;
  }

  async #check([handle, entry], timeout) {
    if (this.#module.panicked || !this.#module.exports.mln_js_tile_worker_is_used(handle)) return;
    if (await this.#ping(entry, timeout)) return;
    if (this.#module.panicked || this.workers.get(handle) !== entry) return;
    this.#module.exports.mln_js_tile_worker_restart(handle);
  }

  async #ping({ worker, pings }, timeout) {
    const token = (this.#lastToken += 1);
    const { promise, resolve } = Promise.withResolvers();
    const timer = setTimeout(() => resolve(false), timeout);
    pings.set(token, resolve);
    worker.postMessage({ ping: token });
    const alive = await promise;
    clearTimeout(timer);
    pings.delete(token);
    return alive;
  }

  #watch() {
    if (this.#watching || !globalThis.document) return;
    this.#watching = true;
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") this.ensure(500);
    });
  }
}

const isBitmap = (value) => typeof ImageBitmap !== "undefined" && value instanceof ImageBitmap;

// Whether `frames` is an array of frames, whose bitmaps it closes if it isn't.
function isMessage(frames) {
  const bitmaps = new Set();
  let valid = Array.isArray(frames);
  for (const frame of valid ? frames : [frames]) {
    const parts = Array.isArray(frame) ? frame : [frame];
    valid &&= Array.isArray(frame) && parts[0] instanceof Uint8Array;
    for (const part of parts) {
      valid &&= part instanceof Uint8Array || (isBitmap(part) && !bitmaps.has(part));
      if (isBitmap(part)) bitmaps.add(part);
    }
  }
  if (!valid) for (const bitmap of bitmaps) bitmap.close();
  return valid;
}

// Puts a frame into the module, for `tile_frame_take`: its bytes and their number, then
// a pair for each payload, whether it is a bitmap and its number in `module.objects`, and
// how many there are.
function put(module, [bytes, ...payloads]) {
  const pairs = Uint32Array.from(payloads.flatMap((part) => [isBitmap(part) ? 1 : 0, module.store(part)]));
  return [module.put(bytes), bytes.length, module.put(new Uint8Array(pairs.buffer)), payloads.length];
}
