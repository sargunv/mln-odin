// Checks the page of `build.sh web` in a headless Chrome, without a network, drawing with
// WebGPU and then with WebGL2: loads views of the render suites' fixtures (views.js) in the
// page, reads each frame back in the page, and compares it with the render suite's runner's
// render of the same view on this system's backend, as the render tests compare images. The
// interaction views drag on the map before their frame, over a slow network. It fails when
// a frame differs by more than its view allows, or when the page, a Web Worker or the
// runner reports an error.
//
// Then it has the map's module panic, and fails unless the page stops and shows that, and
// with WebGPU crashes the browser's GPU process, and fails unless the page loads again and
// draws the same frame, and draws with WebGL2 after a second crash. Without `--gpu`, the
// browser of the WebGL2 views has no WebGPU adapter, and a page that isn't told what to
// draw with must draw with WebGL2 there.
//
//   node check.js --chrome <program> --page <directory> --runner <program>
//                 --output <directory> [options]
//
//   --page <directory>     what `build.sh web` wrote
//   --runner <program>     the build of tools/render_test/main
//   --output <directory>   where the views, the frames, the results and the images of
//                          those that differ go, in a directory for each backend, in
//                          place of an earlier run's
//   --backend <name>       only what the page draws with webgpu, or with webgl2
//   --filter <pattern>     only the views whose names match, and no further checks
//   --gpu                  Chrome draws on the machine's GPU, not on SwiftShader, which it
//                          bundles, so that the frames don't depend on the machine
//   --verbose              prints the pages' and the workers' consoles
//
// A headless Chrome composites WebGPU's canvases as white, so no screenshot would do.

import { existsSync } from "node:fs";
import { rm } from "node:fs/promises";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

import { launch } from "./browser.js";
import { openFixtures } from "./fixtures.js";
import { refetches } from "./interactions.js";
import { renderNative, writeTest } from "./native.js";
import {
  checkLostDevice,
  checkNoWebgpu,
  checkPanic,
  firstLines,
  load,
  webgl2Renderer,
  webgpuAdapter,
} from "./page.js";
import { startServer } from "./server.js";
import { selectViews } from "./views.js";

const { values: options } = parseArgs({
  options: {
    chrome: { type: "string" },
    page: { type: "string" },
    runner: { type: "string" },
    output: { type: "string" },
    backend: { type: "string" },
    filter: { type: "string", default: "" },
    gpu: { type: "boolean", default: false },
    verbose: { type: "boolean", default: false },
  },
});
for (const name of ["chrome", "page", "runner", "output"]) {
  if (!options[name]) throw new Error(`--${name} is missing (the comment at the top of check.js)`);
}
const names = { webgpu: "WebGPU", webgl2: "WebGL2" };
const backends = options.backend ? [options.backend] : Object.keys(names);
if (!backends.every((backend) => backend in names)) {
  throw new Error(`--backend is webgpu or webgl2, not ${options.backend}`);
}

// The render suites, whose tests the views are, and the directories of their fixtures, as
// the suites' manifests name them.
const testdata = fileURLToPath(new URL("../../../upstream/tools/render-test/testdata", import.meta.url));
const suites = ["mln-rs", "style-spec"].map((suite) => join(testdata, suite));
const assets = ["assets", "style-spec/assets", "mln-rs/assets"].map((directory) => join(testdata, directory));
for (const directory of assets) if (!existsSync(directory)) throw new Error(`no ${directory}`);

const percent = (share) => (share === 0 ? "none" : `${(share * 100).toFixed(3)}%`);

const fixtures = openFixtures(assets);
const views = selectViews(options.filter, { suites, fixtures });
const server = await startServer({ page: resolve(options.page), views, fixtures });
process.exitCode = 0;
for (const backend of backends) {
  let browser;
  try {
    browser = await launch(options.chrome, { backend, softwareGpu: !options.gpu, verbose: options.verbose });
    const output = join(resolve(options.output), backend);
    if (!(await run({ browser, server, backend, output }))) process.exitCode = 1;
  } catch (error) {
    console.error(error.stack);
    process.exitCode = 1;
  }
  await browser?.close();
}
server.close();

// Returns whether everything passed, after a last line that sums it up.
async function run(context) {
  const { browser, backend } = context;
  const gpu = await (backend === "webgpu" ? webgpuAdapter : webgl2Renderer)(context);
  console.log(`${browser.name}, whose ${names[backend]} is ${gpu ?? "missing"}`);
  if (!gpu) throw new Error(`${browser.name} has no ${names[backend]}`);
  if (!options.gpu && !/swiftshader/i.test(gpu)) throw new Error("that is not SwiftShader");

  const { failures, compared, largest } = await compare(context);
  if (!options.filter) {
    const checks = [["a panic", "the page stops and shows it", checkPanic]];
    if (backend === "webgpu") {
      const passes = "the page loads again and draws the same frame, and with WebGL2 after a second loss";
      checks.push(["a lost device", passes, checkLostDevice]);
    } else if (!options.gpu) {
      checks.push(["no WebGPU adapter", "the page draws the same frame with WebGL2", checkNoWebgpu]);
    }
    for (const [name, passes, check] of checks) {
      const failure = await check(context, views[0]);
      console.log(`${name}: ${failure ?? passes}`);
      if (failure) failures.push(`${name}: ${failure}`);
    }
  }
  if (failures.length > 0) console.log(`\nfailed:\n  ${failures.join("\n  ")}\n`);
  let farthest = "";
  if (largest?.difference === 0) farthest = ", and no pixel differs";
  else if (largest) farthest = `, and at most ${percent(largest.difference)} of the pixels differ (${largest.name})`;
  console.log(
    `${names[backend]}: ${compared} views of ${views.length} compared${farthest}${failures.length > 0 ? `; ${failures.length} failures` : ""}`,
  );
  return failures.length === 0;
}

// Loads every view, then compares the frames with the runner's renders. Resolves to what
// failed, how many views were compared, and the one that differed most.
async function compare(context) {
  const { backend, output } = context;
  for (const directory of ["tests", "results"]) await rm(join(output, directory), { recursive: true, force: true });
  const failures = [];
  const written = [];
  for (const view of views) {
    const missing = server.beginView({ slow: view.interaction !== undefined });
    const { took, frame, camera, fetches, errors, failure } = await load(context, view);
    server.endView();
    const said = [failure ?? `loaded in ${Math.round(took)} ms`];
    if (view.interaction && !failure) said.push(`after the ${view.interaction} ${refetches(fetches)} fetches were again`);
    if (missing.length > 0) said.push(`${missing.length} files not in the fixtures`);
    console.log(`${view.name}: ${[said.join(", "), ...errors.map(firstLines)].join("\n  ")}`);
    if (options.verbose && missing.length > 0) console.error(`  not in the fixtures: ${missing.join(", ")}`);
    if (failure || errors.length > 0) failures.push(`${view.name}: ${failure ?? `${errors.length} errors`}`);
    if (failure) continue;
    let { style } = view;
    if (camera) {
      // The interaction's frame is of the camera it left the map at.
      const [latitude, longitude, zoom, bearing, pitch] = camera;
      style = { ...style, center: [longitude, latitude], zoom, bearing, pitch };
      if (view.interaction === "rotate") {
        // The last swing came from a lower bearing, and a label keeps its reading direction
        // until it is 5 degrees past the vertical. The runner's map turns from outside that
        // margin too, so that every label ends as on the page.
        const test = {
          ...style.metadata.test,
          fadeDuration: 0,
          operations: [["wait"], ["setBearing", bearing], ["wait"]],
        };
        style = { ...style, bearing: bearing - 12, metadata: { test } };
      }
    }
    await writeTest(output, view.name, style, frame, view.allowed[backend]);
    written.push(view);
  }
  if (written.length === 0) return { failures, compared: 0 };

  const { said, results } = await renderNative({ output, runner: options.runner, assets });
  if (!results) {
    console.log(said);
    return { failures: [...failures, "the runner wrote no results"], compared: 0 };
  }
  console.log(`\nthe page's frames against the runner's, in ${output}:`);
  let largest;
  let compared = 0;
  for (const { name, allowed: { [backend]: allowed } } of written) {
    const { status, difference, error } = results.get(name) ?? { error: "not rendered" };
    if (typeof difference !== "number") {
      console.log(`  ${name}: ${error}`);
      failures.push(`${name}: the runner: ${error}`);
      continue;
    }
    compared += 1;
    const line = `${percent(difference)} of the pixels differ, at most ${percent(allowed)} may`;
    console.log(`  ${name}: ${line}`);
    if (status !== "Passed" || difference > allowed) failures.push(`${name}: ${line}`);
    if (!largest || difference > largest.difference) largest = { name, difference };
  }
  return { failures, compared, largest };
}
