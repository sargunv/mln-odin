// Runs the checks of checks.js in a Web Worker of a headless Chrome, on the module
// at the path it is given:
//
//   node chrome.js <chrome> <module.wasm>
//
// The page, its scripts and the module come from a server in this process, on a
// port of 127.0.0.1 that the system picks.

import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";

// How long Chrome may take for all of it, in milliseconds.
const PATIENCE = 120_000;

const PAGE = `<!doctype html><title>wasm-test</title><script type="module">
  const worker = new Worker("/tools/wasm_test/worker.js", { type: "module" });
  const send = (body) => fetch("/report", { method: "POST", body: JSON.stringify(body) });
  worker.onmessage = ({ data }) => send(data);
  worker.onerror = (event) => send({ lines: ["the worker failed: " + event.message], ran: 0, failed: 1 });
</script>`;

const root = new URL("../../", import.meta.url);
const [chrome, module] = process.argv.slice(2);
const files = {
  "/": ["text/html", () => PAGE],
  "/module.wasm": ["application/wasm", () => readFile(module)],
};
for (const path of ["engine/web.js", "sys/web/module.js", "tools/wasm_test/checks.js", "tools/wasm_test/worker.js"]) {
  files[`/${path}`] = ["text/javascript", () => readFile(new URL(path, root))];
}

const { promise: reported, resolve: report, reject: fail } = Promise.withResolvers();
const server = createServer(async (request, response) => {
  if (request.method === "POST" && request.url === "/report") {
    let body = "";
    for await (const part of request) body += part;
    response.end();
    report(JSON.parse(body));
  } else if (Object.hasOwn(files, request.url)) {
    const [type, content] = files[request.url];
    response.setHeader("content-type", type);
    response.end(await content());
  } else {
    response.statusCode = 404;
    response.end();
  }
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));

const profile = await mkdtemp(join(tmpdir(), "mln-wasm-test."));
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
    `http://127.0.0.1:${server.address().port}/`,
  ],
  { stdio: ["ignore", "ignore", "pipe"] },
);
// The end of what Chrome wrote to its standard error, for a failure.
let said = "";
browser.stderr.on("data", (text) => (said = (said + text).slice(-2000)));
const exited = new Promise((resolve) => browser.once("exit", resolve));
browser.once("error", fail);
exited.then((code) => fail(new Error(`Chrome exited with ${code} before its report:\n${said}`)));
const timer = setTimeout(() => fail(new Error(`Chrome sent no report in ${PATIENCE / 1000} s:\n${said}`)), PATIENCE);

try {
  const { lines, ran, failed, agent } = await reported;
  for (const line of lines) console.log(line);
  console.log(`${ran - failed} checks of ${ran} passed in a Web Worker of ${agent}`);
  process.exitCode = ran > 0 && failed === 0 ? 0 : 1;
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
} finally {
  clearTimeout(timer);
  if (browser.pid !== undefined && browser.exitCode === null) {
    browser.kill();
    await exited;
  }
  server.close();
  server.closeAllConnections();
  // Its helper processes may still write there for a moment.
  await rm(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 });
}
