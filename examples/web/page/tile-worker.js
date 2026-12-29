// A Web Worker that lays out tiles for the map's, which starts it, on an instance of its
// own of the same module.

import { engineImports } from "./mln/engine/web.js";
import { serveTileWorkers } from "./mln/engine/web_tile_workers.js";
import { start } from "./mln/sys/web/module.js";

// What only the map's instance calls: the page's functions and the GPU's.
const unused = new Proxy({}, { get: () => () => {} });

serveTileWorkers(
  (compiled) =>
    start(compiled, {
      imports: [engineImports, () => ({ mln_example_web: unused, mln_webgpu: unused, mln_webgl2: unused })],
    }),
  (module, session, dataCacheBytes) => module.exports.serve_tile_worker(session, dataCacheBytes),
);
