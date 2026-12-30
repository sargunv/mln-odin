// The headless browser, driven through the DevTools protocol.

import { startChrome } from "../../../tools/common/chrome.js";

// Chrome on SwiftShader, which it bundles, for WebGPU or for WebGL2, and for compositing.
const software = {
  webgpu: [
    "--enable-unsafe-webgpu",
    "--enable-features=Vulkan",
    // On macOS Chrome's ANGLE has no Vulkan; Metal can present SwiftShader's frames there.
    process.platform === "darwin" ? "--use-angle=metal" : "--use-angle=vulkan",
    "--use-vulkan=swiftshader",
    "--use-webgpu-adapter=swiftshader",
  ],
  webgl2: ["--use-angle=swiftshader", "--enable-unsafe-swiftshader"],
};
// Chrome on the machine's GPU. A headless one on Linux draws with SwiftShader unless it
// composites through Vulkan.
const hardware = [
  "--enable-unsafe-webgpu",
  "--ignore-gpu-blocklist",
  ...(process.platform === "linux" ? ["--enable-features=Vulkan", "--use-angle=vulkan"] : []),
];
// A request that escapes the local server fails, an error in the page or a worker,
// rather than reaching the network.
const offline = "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1";

// Launches `chrome`, with `backend` on SwiftShader or else on the machine's GPU, and
// without a network. With `verbose`, prints the pages' and workers' consoles. Resolves to
// its `name`, and
//
// - `open(url, size)`, which opens a tab (`Tab`) of `size`, `{ width, height, ratio }`,
//   and resolves once it has loaded;
// - `crashGpuProcess()`, after which every tab has lost its WebGPU devices and Chrome
//   starts another process;
// - `close()`.
export async function launch(chrome, { backend, softwareGpu, verbose }) {
  const browser = await startChrome(chrome, [...(softwareGpu ? software[backend] : hardware), offline], { piped: true });
  const connection = new Connection(browser);
  try {
    const { product } = await connection.send("Browser.getVersion");
    return {
      name: product.replace("/", " "),
      open: (url, size) => Tab.open(connection, url, size, verbose),
      crashGpuProcess: () => connection.send("Browser.crashGpuProcess"),
      close: () => browser.close(),
    };
  } catch (error) {
    await browser.close();
    throw error;
  }
}

// The protocol, whose messages are JSON that a zero byte ends.
class Connection {
  #pipe;
  #calls = new Map();
  #last = 0;
  #ended;
  // What hears of each session's events, by the session's id.
  listeners = new Map();

  constructor({ process: { stdio }, ended }) {
    this.#pipe = stdio[3];
    // The end of Chrome says more than a pipe that broke.
    this.#pipe.on("error", () => {});
    let parts = [];
    stdio[4].on("error", () => {});
    stdio[4].on("data", (data) => {
      for (let end = data.indexOf(0); end !== -1; end = data.indexOf(0)) {
        const message = Buffer.concat([...parts, data.subarray(0, end)]);
        parts = [];
        data = data.subarray(end + 1);
        this.#receive(JSON.parse(message.toString("utf8")));
      }
      if (data.length > 0) parts.push(data);
    });
    ended.then((error) => {
      this.#ended = error;
      for (const { reject } of this.#calls.values()) reject(error);
      this.#calls.clear();
    });
  }

  // Calls a method of a session, or without one of the browser.
  send(method, params = {}, sessionId = undefined) {
    return new Promise((resolve, reject) => {
      if (this.#ended) throw this.#ended;
      this.#last += 1;
      this.#calls.set(this.#last, { method, resolve, reject });
      this.#pipe.write(`${JSON.stringify({ id: this.#last, method, params, sessionId })}\0`);
    });
  }

  #receive({ id, result, error, method, params, sessionId }) {
    if (id === undefined) {
      this.listeners.get(sessionId)?.(method, params);
      return;
    }
    const call = this.#calls.get(id);
    this.#calls.delete(id);
    if (error) call?.reject(new Error(`${call.method}: ${error.message}`));
    else call?.resolve(result);
  }
}

class Tab {
  #connection;
  #target;
  #session;
  #verbose;
  #workers = 0;
  #loads = [];
  #fail;
  // What the page's and its workers' consoles had of errors, and what they didn't catch.
  errors = [];
  // Resolves with the first of the errors.
  failed = new Promise((resolve) => (this.#fail = resolve));
  // How often the page and its workers fetched each URL, also from the cache.
  fetches = new Map();

  constructor(connection, target, session, verbose) {
    this.#connection = connection;
    this.#target = target;
    this.#session = session;
    this.#verbose = verbose;
  }

  static async open(connection, url, { width, height, ratio }, verbose) {
    const { targetId } = await connection.send("Target.createTarget", { url: "about:blank" });
    const { sessionId } = await connection.send("Target.attachToTarget", { targetId, flatten: true });
    const tab = new Tab(connection, targetId, sessionId, verbose);
    try {
      await tab.#listen(sessionId, "page");
      await tab.send("Page.enable");
      await tab.send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: ratio, mobile: false });
      const loaded = tab.load();
      const { errorText } = await tab.send("Page.navigate", { url });
      if (errorText) throw new Error(`${url}: ${errorText}`);
      await loaded;
      return tab;
    } catch (error) {
      await tab.close();
      throw error;
    }
  }

  // Hears of a page's or a worker's errors and fetches, and of the workers it starts,
  // which wait for that before they run.
  async #listen(sessionId, name) {
    const send = (method, params) => this.#connection.send(method, params, sessionId);
    this.#connection.listeners.set(sessionId, (method, params) => this.#hear(name, method, params));
    const heard = [
      send("Runtime.enable"),
      send("Network.enable"),
      send("Target.setAutoAttach", { autoAttach: true, waitForDebuggerOnStart: true, flatten: true }),
    ];
    if (name !== "page") heard.push(send("Runtime.runIfWaitingForDebugger"));
    await Promise.all(heard);
  }

  #hear(name, method, params) {
    if (method === "Runtime.consoleAPICalled") {
      const text = params.args.map(({ value, description }) => value ?? description).join(" ");
      if (this.#verbose) console.error(`[${name}] ${text}`);
      if (params.type === "error") this.#report(`${name}: ${text}`);
    } else if (method === "Runtime.exceptionThrown") {
      const { exception, text } = params.exceptionDetails;
      this.#report(`${name}: ${exception?.description ?? text}`);
    } else if (method === "Network.requestWillBeSent") {
      const { url } = params.request;
      this.fetches.set(url, (this.fetches.get(url) ?? 0) + 1);
    } else if (method === "Page.loadEventFired") {
      for (const resolve of this.#loads.splice(0)) resolve();
    } else if (method === "Target.attachedToTarget") {
      this.#workers += 1;
      // One that ends meanwhile needs no listener.
      this.#listen(params.sessionId, `worker ${this.#workers}`).catch(() => {});
    } else if (method === "Target.detachedFromTarget") {
      this.#connection.listeners.delete(params.sessionId);
    }
  }

  #report(error) {
    this.errors.push(error);
    this.#fail(error);
  }

  send(method, params) {
    return this.#connection.send(method, params, this.#session);
  }

  // Resolves once the page has loaded the next time.
  load() {
    return new Promise((resolve) => this.#loads.push(resolve));
  }

  // The value of `expression` in the page, or what its promise resolves to.
  async evaluate(expression) {
    const { result, exceptionDetails } = await this.send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    return result.value;
  }

  async close() {
    await this.#connection.send("Target.closeTarget", { targetId: this.#target });
    this.#connection.listeners.delete(this.#session);
  }
}
