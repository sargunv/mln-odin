// The Web Worker of chrome.js's page: runs the module's checks and posts what came of
// them.

import { webgpuImports } from "../../backends/webgpu/webgpu.js";
import { engineImports } from "../../engine/web.js";
import { start } from "../../sys/web/module.js";

const lines = [];
let ran = 0;
let failed = 0;

const { promise: requested, resolve: ready } = Promise.withResolvers();
const testImports = (module) => ({
  mln_webgpu_test: {
    device_ready: (error, size) => ready(module.text(error, size)),
    queue_wait: new WebAssembly.Suspending((queue) => module.objects[queue].onSubmittedWorkDone()),
    turn_wait: new WebAssembly.Suspending(() => new Promise((resolve) => setTimeout(resolve))),
    check_ended(name, nameSize, error, errorSize, milliseconds) {
      const text = module.text(error, errorSize);
      ran += 1;
      if (text) failed += 1;
      lines.push(`${text ? "FAIL" : "PASS"} ${module.text(name, nameSize)} (${milliseconds.toFixed(1)} ms)`);
      if (text) lines.push(`     ${text}`);
    },
    array_create: (bytes, size) => module.store(module.bytes(bytes, size).slice()),
  },
});

try {
  const module = await start(fetch("/module.wasm"), { imports: [engineImports, webgpuImports, testImports] });
  module.exports.test_request_device();
  const error = await requested;
  if (error) throw new Error(error);
  await WebAssembly.promising(module.exports.test_run)();
  const held = module.objects.filter((object) => object !== null);
  ran += 1;
  if (held.length > 0) failed += 1;
  lines.push(`${held.length > 0 ? "FAIL" : "PASS"} frees every JavaScript value that the backends held`);
  if (held.length > 0) lines.push(`     ${held.map((object) => object.constructor.name).join(", ")}`);
} catch (error) {
  lines.push(`the checks stopped: ${error.stack ?? error}`);
  failed += 1;
}
const { vendor, architecture } = (await navigator.gpu?.requestAdapter())?.info ?? {};
postMessage({ lines, ran, failed, adapter: vendor && `${vendor} ${architecture}` });
