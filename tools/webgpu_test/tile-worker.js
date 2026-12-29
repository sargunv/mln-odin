// The Web Worker of a tile worker, for pools.js. The URL's hash names what goes wrong with
// it: with `crash:<z>/<x>/<y>`, each job of that tile panics, and the others happen once it
// gets its second job.

import { engineImports } from "../../engine/web.js";
import { serveTileWorkers } from "../../engine/web_tile_workers.js";
import { instantiate } from "./module.js";

const fault = location.hash.slice(1);
let module;
let jobs = 0;

const faults = {
  // From the event loop, as when the module panics between two messages.
  panic: () => setTimeout(() => module.exports.test_panic()),
  malformed: ([session]) => postMessage([session, [[new Uint8Array(4), "no payload"]]]),
  stuck() {
    for (;;);
  },
};

addEventListener("message", ({ data }) => {
  if (!Array.isArray(data) || data[1] === null) return;
  jobs += 1;
  if (jobs === 2) faults[fault]?.(data);
});

// Calls back into the module as a job of the tile begins, whose panic then goes through the
// job's own frames.
function crashingImports(made) {
  const crashing = fault.slice("crash:".length);
  const imports = engineImports(made);
  const { tile_job_began: began } = imports.mln_web;
  imports.mln_web.tile_job_began = (session, header, size) => {
    began(session, header, size);
    // `write_job_header` says where the tile is: z after a tag, the source and the
    // overscaled z, then x and y.
    const bytes = made.bytes(header, size);
    const view = new DataView(bytes.buffer, bytes.byteOffset);
    const tile = [bytes[10], view.getUint32(11, true), view.getUint32(15, true)].join("/");
    if (bytes[0] === 0 && tile === crashing) made.exports.test_panic();
  };
  return imports;
}

serveTileWorkers(
  async (compiled) =>
    (module = await instantiate(compiled, undefined, fault.startsWith("crash:") ? crashingImports : undefined)),
  (module, session, dataCacheBytes) => module.exports.test_serve_tile_worker(session, dataCacheBytes),
);
