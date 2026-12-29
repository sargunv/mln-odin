// The Web Worker of a tile worker, for pools.js. The URL's hash names what goes wrong with
// it once it gets its second job.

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

serveTileWorkers(
  async (compiled) => (module = await instantiate(compiled)),
  (module, session, dataCacheBytes) => module.exports.test_serve_tile_worker(session, dataCacheBytes),
);
