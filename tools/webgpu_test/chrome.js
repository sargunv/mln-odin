// Runs the checks of tools/webgpu_test, or those of tools/webgl2_test, in a Web Worker of a
// headless Chrome, on the module at the path it is given, and compares the frames that the
// module draws there with those that `compare`, the program of tools/webgpu_test/compare,
// draws:
//
//   node chrome.js <webgpu or webgl2> <chrome> <module.wasm> <compare>

import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import { runInChrome, script } from "../common/chrome.js";
import { answerer } from "../wasm_test/server.js";

const [backend, chrome, module, compare] = process.argv.slice(2);
const worker = `tools/${backend}_test/worker.js`;
const scripts = [
  { webgpu: "backends/webgpu/webgpu.js", webgl2: "backends/gl/webgl2.js" }[backend],
  "engine/web.js",
  "engine/web_services.js",
  "engine/web_tile_workers.js",
  "style/web.js",
  "sys/web/module.js",
  "tools/webgpu_test/module.js",
  "tools/webgpu_test/pools.js",
  "tools/webgpu_test/report.js",
  "tools/webgpu_test/tile-worker.js",
  worker,
];
const testdata = (name) => fileURLToPath(new URL(`testdata/${name}.json`, import.meta.url));

// How many of the frames that the worker drew of `views` are no match.
async function mismatches(views, frames) {
  let count = 0;
  const directory = await mkdtemp(join(tmpdir(), "mln-frames."));
  try {
    for (const [index, drawn] of frames.entries()) {
      const { name, width, height, scale } = views[index];
      const paths = [];
      for (const { target, texels } of drawn) {
        const path = join(directory, `${name}@${scale}x ${target}.rgba`);
        await writeFile(path, texels, "base64");
        paths.push(path);
      }
      if (paths.length === 0) continue;
      const size = [width, height, scale].map(String);
      const { status, error } = spawnSync(compare, [testdata(name), ...size, ...paths], { stdio: "inherit" });
      if (error) throw error;
      if (status !== 0) count += 1;
    }
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
  return count;
}

try {
  const views = JSON.parse(await readFile(testdata("frames"), "utf8"));
  const served = ["frames", ...new Set(views.map(({ name }) => name)), "world", "streets"];
  const { lines, ran, failed, frames, agent, gpu } = await runInChrome(chrome, {
    worker,
    files: {
      "/module.wasm": ["application/wasm", () => readFile(module)],
      ...Object.fromEntries(scripts.map(script)),
      ...Object.fromEntries(
        served.map((name) => [`/testdata/${name}.json`, ["application/json", () => readFile(testdata(name))]]),
      ),
    },
    answer: answerer(),
  });
  for (const line of lines) console.log(line);
  console.log(`${ran - failed} checks of ${ran} passed in ${agent}, on ${gpu}`);
  const mismatched = await mismatches(views, frames);
  process.exitCode = ran > 0 && failed === 0 && mismatched === 0 ? 0 : 1;
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
