// The Web Worker of chrome.js's page: runs the checks and posts what came of them.

import { run } from "./checks.js";

const lines = [];
const result = await run(
  () => fetch("/module.wasm"),
  (line) => lines.push(line),
  { origin: location.origin, browser: true },
).catch((error) => {
  lines.push(`the module didn't start: ${error.stack ?? error}`);
  return { ran: 0, failed: 1 };
});
postMessage({ ...result, lines });
