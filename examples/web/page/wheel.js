// Tells a mouse wheel's notches, which the map eases, from continuous scrolling, a
// trackpad's or a precise wheel's, which it follows at once. No browser says which
// device scrolled, so this reads it from how each of them reports a notch:
// - Firefox gives a mouse wheel in lines, but only to a page that reads `deltaMode`
//   before `deltaY`. On Windows and Linux its `wheelDeltaY` is a multiple of 120
//   beside that; on macOS a slow notch is one line.
// - Safari, and Chromium on macOS, give a slow notch as 4.000244140625 pixels, and a
//   faster turn as a whole multiple of that.
// - Chromium gives a notch as 100 pixels on Windows and 120 on Linux, with a
//   `wheelDeltaY` of 120. Its continuous scrolling has one of -3 times `deltaY` on
//   macOS and of about -`deltaY` elsewhere.
// - Every browser sends a trackpad's pinch as pixels with Ctrl. Chromium gives each
//   step of one a `wheelDeltaY` of 120 too, for a few pixels, where a notch has 33 or
//   more.
// Chromium divides both numbers by the page's zoom, so away from 100% its notches read
// as pixels.

const DOM_DELTA_LINE = 1;
const DOM_DELTA_PAGE = 2;
const MAC_NOTCH = 4.000244140625;

// How far a `wheel` event scrolled down: a number of notches or of pixels.
export function wheelDelta(event) {
  // First, for Firefox.
  const mode = event.deltaMode;
  const legacy = event.wheelDeltaY ?? 0;
  const ticks = legacy !== 0 && legacy % 120 === 0 ? -legacy / 120 : undefined;
  const delta = event.deltaY;
  if (mode === DOM_DELTA_LINE) return { notches: true, amount: ticks ?? delta };
  if (mode === DOM_DELTA_PAGE) return { notches: true, amount: delta };
  if (delta !== 0 && delta % MAC_NOTCH === 0) return { notches: true, amount: delta / MAC_NOTCH };
  const continuous = Math.abs(legacy + 3 * delta) < 1;
  const pinch = event.ctrlKey && 4 * Math.abs(delta) < Math.abs(legacy);
  if (ticks !== undefined && !continuous && !pinch) return { notches: true, amount: ticks };
  return { notches: false, amount: delta };
}
