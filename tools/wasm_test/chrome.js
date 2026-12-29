// Runs the checks of checks.js in a Web Worker of a headless Chrome, on the module
// at the path it is given:
//
//   node chrome.js <chrome> <module.wasm>

import { readFile } from "node:fs/promises";

import { runInChrome, script } from "../common/chrome.js";
import { answerer } from "./server.js";

const [chrome, module] = process.argv.slice(2);
const scripts = [
  "backends/webgpu/webgpu.js",
  "engine/web.js",
  "engine/web_services.js",
  "engine/web_tile_workers.js",
  "style/web.js",
  "sys/web/module.js",
  "tools/wasm_test/checks.js",
  "tools/wasm_test/worker.js",
];
try {
  const { lines, ran, failed, agent } = await runInChrome(chrome, {
    worker: "tools/wasm_test/worker.js",
    files: {
      "/module.wasm": ["application/wasm", () => readFile(module)],
      ...Object.fromEntries(scripts.map(script)),
    },
    answer: answerer(),
  });
  for (const line of lines) console.log(line);
  console.log(`${ran - failed} checks of ${ran} passed in a Web Worker of ${agent}`);
  process.exitCode = ran > 0 && failed === 0 ? 0 : 1;
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
