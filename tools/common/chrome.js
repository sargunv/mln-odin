// Starts a headless Chrome, and runs a Web Worker's checks in one.

import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";

// How long Chrome may take for all of it, in milliseconds.
const PATIENCE = 120_000;

const root = new URL("../../", import.meta.url);

// The entry of `runInChrome`'s `files` that serves the script at `path` of this
// repository.
export function script(path) {
  return [`/${path}`, ["text/javascript", () => readFile(new URL(path, root))]];
}

// Starts `chrome` headless, with a profile of its own and the further `flags`, and
// resolves to its `process`; `ended`, a promise of an error that says how it couldn't
// start or exited; `said()`, the end of what it wrote to its standard error; and
// `close()`, which ends it and removes the profile. With `piped` the DevTools protocol
// is on the process's file descriptors 3, for what it reads, and 4.
export async function startChrome(chrome, flags, { piped = false } = {}) {
  const profile = await mkdtemp(join(tmpdir(), "mln-chrome."));
  const browser = spawn(
    chrome,
    [
      "--headless=new",
      `--user-data-dir=${profile}`,
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-background-networking",
      "--disable-component-update",
      "--disable-sync",
      "--use-mock-keychain",
      ...(piped ? ["--remote-debugging-pipe"] : []),
      ...flags,
    ],
    { stdio: ["ignore", "ignore", "pipe", ...(piped ? ["pipe", "pipe"] : [])] },
  );
  let said = "";
  browser.stderr.on("data", (text) => (said = (said + text).slice(-2000)));
  const exited = new Promise((resolve) => browser.once("exit", resolve));
  const failed = new Promise((resolve) => browser.once("error", resolve));
  return {
    process: browser,
    said: () => said,
    ended: Promise.race([failed, exited.then((code) => new Error(`Chrome exited with ${code}:\n${said}`))]),
    async close() {
      if (browser.pid !== undefined && browser.exitCode === null && browser.signalCode === null) {
        browser.kill();
        await exited;
      }
      // Its helper processes may still write there for a moment.
      await rm(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 });
    },
  };
}

// Opens a page in `chrome` whose Web Worker is the module script `worker`, a path of
// this repository, and resolves to the first message that the worker posts, an object,
// with the browser's name and version as its `agent`. Rejects when the worker or Chrome
// fails before that.
//
// `files` has what the worker fetches, by URL path: the media type, and a function that
// returns the content. They come from a server in this process, on a port of 127.0.0.1
// that the system picks. `answer(request, response)` answers what isn't among the
// files, and resolves to whether it did.
export async function runInChrome(chrome, { worker, files, answer = async () => false }) {
  const { promise: reported, resolve: report, reject: fail } = Promise.withResolvers();
  const pages = { "/": ["text/html", () => page(worker)], ...files };
  const server = createServer(async (request, response) => {
    if (request.method === "POST" && request.url === "/report") {
      let body = "";
      for await (const part of request) body += part;
      response.end();
      const { error, ...message } = JSON.parse(body);
      if (error !== undefined) fail(new Error(error));
      else report(message);
    } else if (Object.hasOwn(pages, request.url)) {
      const [type, content] = pages[request.url];
      response.setHeader("content-type", type);
      response.end(await content());
    } else if (!(await answer(request, response))) {
      response.statusCode = 404;
      response.end();
    }
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));

  const browser = await startChrome(chrome, [`http://127.0.0.1:${server.address().port}/`]);
  browser.ended.then((error) => fail(new Error(`no report: ${error.message}`)));
  const late = () => fail(new Error(`Chrome sent no report in ${PATIENCE / 1000} s:\n${browser.said()}`));
  const timer = setTimeout(late, PATIENCE);
  try {
    return await reported;
  } finally {
    clearTimeout(timer);
    await browser.close();
    server.close();
    server.closeAllConnections();
  }
}

function page(worker) {
  return `<!doctype html><title>checks</title><script type="module">
  const agent = (navigator.userAgent.match(/Chrome\\/[0-9.]+/)?.[0] ?? navigator.userAgent).replace("/", " ");
  const send = (body) => fetch("/report", { method: "POST", body: JSON.stringify({ ...body, agent }) });
  const worker = new Worker(${JSON.stringify(`/${worker}`)}, { type: "module" });
  worker.onmessage = ({ data }) => send(data);
  worker.onerror = (event) => send({ error: "the worker failed: " + event.message });
</script>`;
}
