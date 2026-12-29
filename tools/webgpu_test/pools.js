// Draws views whose tiles tile workers lay out, in pools of several sizes and with
// faults. Each must give the pixels that the module draws by itself, but for a tile whose job
// panics each time, with which the still image fails.

import { configureTileWorkers, ensureTileWorkers } from "../../engine/web_tile_workers.js";

const VIEWS = [
  { name: "world", width: 512, height: 512, scale: 1 },
  { name: "streets", width: 512, height: 384, scale: 2, crashing: "15/17605/10749" },
];
const COUNTS = [1, 4];
// What befalls the first Web Worker of a pool, and how many start for its map then.
const FAULTS = [
  { fault: "panic", count: 1, started: 2 },
  { fault: "malformed", count: 1, started: 2 },
  { fault: "panic", count: 3, started: 4 },
  // It never answers again, which nothing tells the map until a page asks.
  { fault: "stuck", count: 2, started: 3, ensure: true },
  // Its script isn't there, nor would another's be: the other Web Worker does its jobs.
  { fault: "missing", count: 2, started: 2 },
];

// `draw(view)` resolves to the texels of a map that draws the view and ends, and `check`
// runs a check by its name.
export async function checkPools(module, draw, check) {
  for (const view of VIEWS) {
    const { name, scale, crashing } = view;
    let expected;
    await check(`draws ${name}@${scale}x on its own thread`, async () => {
      const { texels } = await drawWith(module, draw, view, { count: 0 });
      const colors = new Set(new Uint32Array(texels.buffer));
      if (colors.size < 100) throw new Error(`the frame has only ${colors.size} colors`);
      expected = texels;
    });
    for (const count of COUNTS) {
      await check(`draws ${name}@${scale}x the same with ${count} tile workers`, async () => {
        const { texels, workers } = await drawWith(module, draw, view, { count });
        expectSame(texels, expected);
        if (workers.length !== count) throw new Error(`${workers.length} Web Workers started`);
        const idle = workers.filter(({ replies }) => replies === 0).length;
        if (idle > 0) throw new Error(`${idle} of them had nothing to do`);
      });
    }
    for (const { fault, count, started, ensure } of FAULTS) {
      const pool = `${count} tile workers, the first ${fault === "missing" ? "without a script" : `with "${fault}"`}`;
      await check(`draws ${name}@${scale}x the same with ${pool}`, async () => {
        const { texels, workers } = await drawWith(module, draw, view, { count, fault, ensure });
        expectSame(texels, expected);
        if (workers.length !== started) throw new Error(`${workers.length} Web Workers started`);
      });
    }
    if (!crashing) continue;
    for (const count of [1, 3]) {
      // The still image fails with its first tile, and the panic takes one Web Worker of the
      // pool, not one after the other.
      await check(`fails ${name}@${scale}x for a tile that panics ${count} tile workers`, async () => {
        const workers = [];
        const drawn = drawWith(module, draw, view, { count, fault: `crash:${crashing}`, workers });
        const error = await drawn.then(
          () => "none",
          ({ message }) => message,
        );
        if (!error.includes(`tile ${crashing}`) || !error.includes("the page asked for it")) {
          throw new Error(`its error is: ${error}`);
        }
        if (workers.length !== count + 1) throw new Error(`${workers.length} Web Workers started`);
      });
    }
  }
  configureTileWorkers(module);
}

// The texels, and the Web Workers that started, with the messages that each replied, which
// are added to `workers`.
async function drawWith(module, draw, view, { count, fault, ensure, workers = [] }) {
  configureTileWorkers(module, {
    count,
    spawn() {
      const faulty = fault !== undefined && (workers.length === 0 || fault.startsWith("crash:"));
      const url = new URL(faulty && fault === "missing" ? "none.js" : "tile-worker.js", import.meta.url);
      if (faulty) url.hash = fault;
      const worker = new Worker(url, { type: "module" });
      const entry = { replies: 0 };
      worker.addEventListener("message", ({ data }) => (entry.replies += Array.isArray(data) ? 1 : 0));
      workers.push(entry);
      return worker;
    },
  });
  const ensuring = ensure && setInterval(() => ensureTileWorkers(module), 500);
  try {
    return { texels: await draw(view), workers };
  } finally {
    clearInterval(ensuring);
  }
}

function expectSame(texels, expected) {
  if (!expected) throw new Error("there is no frame to compare with");
  if (texels.length !== expected.length) throw new Error(`it has ${texels.length} bytes, not ${expected.length}`);
  let different = 0;
  for (let i = 0; i < texels.length; i += 4) {
    if (texels.subarray(i, i + 4).some((value, channel) => value !== expected[i + channel])) different += 1;
  }
  if (different > 0) throw new Error(`${different} of its ${texels.length / 4} pixels differ`);
}
