// The Web Worker of chrome.js's page: runs the checks and posts what came of them.

import { run } from "./checks.js";

const lines = [];
const result = await run(
  () => fetch("/module.wasm"),
  (line) => lines.push(line),
).catch((error) => {
  lines.push(`the module didn't start: ${error.stack ?? error}`);
  return { ran: 0, failed: 1 };
});
const agent = navigator.userAgent.match(/Chrome\/[0-9.]+/)?.[0] ?? navigator.userAgent;
postMessage({ ...result, lines, agent: agent.replace("/", " ") });
