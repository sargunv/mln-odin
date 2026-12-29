// The interaction views' input: drags on the map through the page's input, as the
// browser delivers a user's.

// How long an interaction drags back and forth, and how often it moves, in milliseconds.
const DURATION = 2000;
const FRAME = 1000 / 60;
// How long the map may go without drawing before the drag waits for it, and the most of
// the drag's time that one move takes.
const STALL = 3 * FRAME;
const STEP = 2 * FRAME;

const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

// From 0 at `at` 0: to 1, then between -1 and 1, each swing half a second, back to 0
// after each second.
function swing(at) {
  const phase = (((at / 1000 - 0.25) % 1) + 1) % 1;
  return 4 * Math.abs(phase - 0.5) - 1;
}

// Each interaction, given a tab and the middle of its map: `move(at)` moves to where the
// drag is after `at` milliseconds, and pushes the button or the fingers down the first
// time, and `release()` lets go.
const interactions = {
  // A drag with the right button from the middle, which turns the map between -90 and 90
  // degrees (engine/gestures.odin's half a degree a pixel).
  async rotate(tab, x, y) {
    const mouse = (type, at) =>
      tab.send("Input.dispatchMouseEvent", { type, x: x + 180 * swing(at), y, button: "right", buttons: 2 });
    await tab.send("Input.dispatchMouseEvent", { type: "mouseMoved", x, y });
    await mouse("mousePressed", 0);
    return {
      move: (at) => mouse("mouseMoved", at),
      release: () => tab.send("Input.dispatchMouseEvent", { type: "mouseReleased", x, y, button: "right" }),
    };
  },
  // A pinch that pans the map 0.65 of a tile east and west of where it started while it
  // zooms out by 0.9 at each end.
  async "pan-zoom"(tab, x, y) {
    await tab.send("Emulation.setTouchEmulationEnabled", { enabled: true, maxTouchPoints: 2 });
    const touch = (type, touchPoints) => tab.send("Input.dispatchTouchEvent", { type, touchPoints });
    // The fingers are 200 pixels apart where they start, closer by up to 2^-0.9. The
    // map's center follows the fingers' midpoint, at the zoom's scale: 0.65 of a tile a
    // swing, 333 pixels at the zoom of its ends.
    const fingers = (at) => {
      const out = Math.abs(swing(at));
      const middle = x + 333 * swing(at) * 2 ** (0.9 * (1 - out));
      const apart = 100 * 2 ** (-0.9 * out);
      return [
        { x: middle - apart, y, id: 0 },
        { x: middle + apart, y, id: 1 },
      ];
    };
    await touch("touchStart", fingers(0));
    return {
      move: (at) => touch("touchMove", fingers(at)),
      release: () => touch("touchEnd", []),
    };
  },
};

// Runs an interaction on the page in `tab`, whose map is `width * height` CSS pixels, one
// move a frame, and releases where it started. It holds still before the release, longer
// than the recognizer's 40 ms, so that the release starts no momentum. The drag's clock
// stops while the map draws nothing for `STALL`: a map that drew again after a stall
// would apply every move that it missed at once, and sweep the view past tiles faster
// than they load.
export async function interact(tab, interaction, { width, height }) {
  const { move, release } = await interactions[interaction](tab, width / 2, height / 2);
  // When the map last drew, and the request for its next frame.
  let drawn = performance.now();
  let frame;
  const nextFrame = () => {
    frame ??= tab.evaluate("mln.nextFrame()").then(() => {
      drawn = performance.now();
      frame = undefined;
    });
    // The tab's errors tell why it rejects.
    frame.catch(() => {});
    return frame;
  };
  let at = 0;
  let last = performance.now();
  while (at < DURATION) {
    await move(at);
    nextFrame();
    await sleep(Math.max(0, last + FRAME - performance.now()));
    while (performance.now() - drawn > STALL) await nextFrame();
    const now = performance.now();
    at += Math.min(now - last, STEP);
    last = now;
  }
  await move(DURATION);
  await sleep(200);
  await release();
}

// The fetches beyond the first of each URL.
export function refetches(fetches) {
  return [...fetches.values()].reduce((sum, count) => sum + count - 1, 0);
}
