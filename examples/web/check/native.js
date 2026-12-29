// The render suite's runner, which draws each view on this system's backend and compares
// it with the page's frame as the test's expected image.

import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { png } from "./png.js";

// Writes the render test `name` into the suite `output`: `style`, and the page's frame,
// `{ width, height, base64 }` of RGBA, as its expected image, of whose pixels the share
// `allowed` may differ.
export async function writeTest(output, name, style, { width, height, base64 }, allowed) {
  const directory = join(output, "tests", name);
  await mkdir(directory, { recursive: true });
  const test = { ...style, metadata: { test: { ...style.metadata.test, allowed } } };
  await writeFile(join(directory, "style.json"), JSON.stringify(test, null, 1));
  await writeFile(join(directory, "expected.png"), png(width, height, Buffer.from(base64, "base64")));
}

// Runs `runner` on the tests of the suite `output`, which load the fixtures of the
// directories `assets`; its results go to `output`/results. Returns what the runner
// `said`, and `results`, each test's `{ status, difference, error }` by its name, or
// undefined when it wrote none.
export async function renderNative({ output, runner, assets }) {
  const manifest = join(output, "manifest.json");
  // The page drew the expected images, at the map's own level of detail.
  await writeFile(manifest, JSON.stringify({ suites: ["."], assets, level_of_detail: "map" }));
  const native = spawnSync(runner, ["--manifest", manifest, "--output", join(output, "results")], {
    encoding: "utf8",
  });
  if (native.error) throw native.error;
  const said = `${native.stdout}${native.stderr}the runner exited with ${native.status ?? native.signal}`;
  const file = join(output, "results/manifest.json");
  if (!existsSync(file)) return { said };
  const results = JSON.parse(await readFile(file, "utf8"));
  return { said, results: new Map(results.map((result) => [result.id, result])) };
}
