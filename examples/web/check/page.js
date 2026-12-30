// The page under test (examples/web/page), driven through its `globalThis.mln`. Each
// function takes the check's context, `{ browser, server, backend }`: the browser that opens
// the page, the server that it loads from, and what it draws with.

import { interact } from "./interactions.js";

// How long the page may take to answer, in milliseconds.
const PATIENCE = 60_000;

const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

// Rejects with `what` when `promise` doesn't settle in time.
function within(promise, what) {
  let timer;
  const late = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(`${what} after ${PATIENCE / 1000} s`)), PATIENCE);
  });
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
}

// An error's message, without the rest of its stack.
export const firstLines = (error) => error.split("\n").slice(0, 2).join(" ");

function open({ browser, server, backend }, view) {
  const { center, zoom, bearing, pitch } = view.style;
  const parameters = new URLSearchParams({ style: server.styleUrl(view), backend, check: "" });
  const camera = [zoom, center[1], center[0], bearing, pitch].join("/");
  return browser.open(`${server.origin}/?${parameters}#${camera}`, view);
}

// Evaluates in the page once its map has started, or why it hasn't.
const STARTED = `(async () => {
  while (!globalThis.mln) {
    const message = document.getElementById("message");
    if (message && !message.hidden) throw new Error(message.textContent);
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
})()`;

const PIXELS = `(async () => {
  const { width, height, data } = await mln.pixels();
  let text = "";
  for (let at = 0; at < data.length; at += 0x8000) text += String.fromCharCode(...data.subarray(at, at + 0x8000));
  return { width, height, base64: btoa(text) };
})()`;

// The camera, once the map has loaded and draws no more.
async function settle(tab) {
  await within(tab.evaluate(STARTED), "not started");
  return within(tab.evaluate("mln.idle()"), "not idle");
}

// The frame, drawn for this.
const read = (tab) => within(tab.evaluate(PIXELS), "no frame");

// The name of the page's WebGPU adapter, or undefined.
export const webgpuAdapter = (context) =>
  ask(
    context,
    "navigator.gpu?.requestAdapter().then((a) => a ? `${a.info.vendor} ${a.info.architecture}` : undefined)",
  );

// The renderer of the page's WebGL2, as the browser names it, or undefined.
export const webgl2Renderer = (context) =>
  ask(
    context,
    `(() => {
      const gl = new OffscreenCanvas(1, 1).getContext("webgl2");
      const { UNMASKED_RENDERER_WEBGL: name } = gl?.getExtension("WEBGL_debug_renderer_info") ?? {};
      return gl?.getParameter(name ?? gl.RENDERER);
    })()`,
  );

// The value of `expression` in a page without a map.
async function ask({ browser, server }, expression) {
  // Any page of the server will do, a file of the page's here.
  const tab = await browser.open(`${server.origin}/favicon.svg`, { width: 100, height: 100, ratio: 1 });
  try {
    return await tab.evaluate(expression);
  } finally {
    await tab.close();
  }
}

// Loads `view`, and resolves to how long that took in milliseconds, the page's frame,
// the camera and the fetches after the view's interaction, if it has one, the errors that
// the page and its workers reported, and the `failure` that kept it from its frame.
export async function load(context, view) {
  const began = performance.now();
  const tab = await open(context, view);
  const run = async () => {
    await settle(tab);
    const took = performance.now() - began;
    let camera;
    if (view.interaction) {
      await interact(tab, view.interaction, view);
      camera = await settle(tab);
    }
    return { took, camera, frame: await read(tab) };
  };
  try {
    // An error ends the loading, after those that follow it.
    const failed = tab.failed.then(async () => {
      await sleep(500);
      throw new Error("the page or a worker reported an error");
    });
    const loaded = await Promise.race([run(), failed]);
    return { ...loaded, fetches: tab.fetches, errors: tab.errors };
  } catch (error) {
    return { failure: firstLines(error.message), errors: tab.errors };
  } finally {
    await tab.close();
  }
}

// Has the map's module panic once `view` is loaded. Resolves to how the page failed to
// stop and show the panic, if it did.
export async function checkPanic(context, view) {
  const tab = await open(context, view);
  try {
    await settle(tab);
    const { answer, next, message } = await within(
      tab.evaluate(`(async () => {
        const outcome = (promise) => promise.then(() => "answered", (error) => error.message);
        const answer = await outcome(mln.panic());
        const next = await outcome(mln.pixels());
        const { hidden, textContent } = document.getElementById("message");
        return { answer, next, message: hidden ? "" : textContent };
      })()`),
      "no answer",
    );
    if (!answer.includes("the page was asked for this panic")) return `the map stopped with ${JSON.stringify(answer)}`;
    if (next !== answer) return `the next question's answer is ${JSON.stringify(next)}`;
    if (message !== answer) return `the page shows ${JSON.stringify(message)}`;
    return undefined;
  } catch (error) {
    return firstLines(error.message);
  } finally {
    await tab.close();
  }
}

// Opens `view` in a page that isn't told what to draw with, in a browser that has no WebGPU
// adapter. Resolves to how it failed to load again and draw, with WebGL2, the frame of a
// page that is told to, if it did.
export async function checkNoWebgpu(context, view) {
  const { frame: expected, failure } = await load(context, view);
  if (failure) return failure;
  const tab = await open({ ...context, backend: "" }, view);
  try {
    // The page goes away during an evaluation when it loads again.
    const fallen = async () => {
      while ((await tab.evaluate("backend").catch(() => {})) !== "webgl2") await sleep(20);
    };
    await within(fallen(), "not drawing with WebGL2");
    await settle(tab);
    const frame = await read(tab);
    return frame.base64 === expected.base64 ? undefined : "the frame differs from the one with backend=webgl2";
  } catch (error) {
    return firstLines(error.message);
  } finally {
    await tab.close();
  }
}

// Crashes the browser's GPU process under `view`, which loses the map's device, and then
// again. Resolves to how the page failed to load again by itself and draw the same frame,
// and then to load again and draw with WebGL2, if it did.
export async function checkLostDevice(context, view) {
  const tab = await open(context, view);
  // The map finds its device lost at a frame that it draws once the browser has told the
  // page, so it draws until the page loads again.
  const crash = async () => {
    let gone = false;
    const loaded = tab.load().finally(() => (gone = true));
    await context.browser.crashGpuProcess();
    const drawing = async () => {
      while (!gone) await tab.evaluate("mln.pixels().then(() => {})").catch(() => sleep(100));
    };
    await within(Promise.race([loaded, drawing()]), "the page didn't load again").finally(() => (gone = true));
  };
  try {
    // The page loads again at the camera in its hash, which rounds the view's, so the
    // frame to match is the one drawn from the hash.
    await settle(tab);
    await read(tab);
    const loaded = tab.load();
    await tab.send("Page.reload");
    await within(loaded, "not reloaded");
    await settle(tab);
    const before = await read(tab);

    await crash();
    await settle(tab);
    const after = await read(tab);
    if (after.base64 !== before.base64) return "the frame differs from the one before";

    await crash();
    await settle(tab);
    await read(tab);
    const drawing = await tab.evaluate("backend");
    if (drawing !== "webgl2") return `after a second loss the page draws with ${drawing}`;
    return undefined;
  } catch (error) {
    return firstLines(error.message);
  } finally {
    await tab.close();
  }
}
