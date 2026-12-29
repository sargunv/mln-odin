// The Web Worker of ../webgpu_test/chrome.js's page for WebGL2: runs the module's checks,
// has it draw the frames of ../webgpu_test/testdata/frames.json, and posts what came of them.

import { webgl2Imports } from "../../backends/gl/webgl2.js";
import { engineImports } from "../../engine/web.js";
import { start } from "../../sys/web/module.js";
import { Report, base64 } from "../webgpu_test/report.js";

// frames_js.odin's `Target_Kind`.
const targets = ["ring", "canvas", "canvas after a loss"];

const report = new Report();
// What the frame being drawn left: an error's text, or its premultiplied RGBA texels.
let frame = {};

// What draws beside the map, as an app would, in the context of its rings' textures.
const host = new OffscreenCanvas(1, 1).getContext("webgl2");

const testImports = (module) => ({
  mln_webgl2_test: {
    turn_wait: new WebAssembly.Suspending(() => new Promise((resolve) => setTimeout(resolve))),
    check_ended: (name, nameSize, error, errorSize, milliseconds) =>
      report.ended(module.text(name, nameSize), module.text(error, errorSize), milliseconds),
    array_create: (bytes, size) => module.store(module.bytes(bytes, size).slice()),
    test_ended: (error, size) => (frame.error = module.text(error, size)),
    host_context: () => module.store(host),
    texture_create(width, height) {
      const texture = host.createTexture();
      host.bindTexture(host.TEXTURE_2D, texture);
      host.texStorage2D(host.TEXTURE_2D, 1, host.RGBA8, width, height);
      return module.store(texture);
    },
    texture_take(texture, width, height) {
      frame.texels = texelsOf(module.objects[texture], width, height);
      host.deleteTexture(module.objects[texture]);
    },
    canvas_create: () => module.store(new OffscreenCanvas(1, 1)),
    canvas_take: (canvas) => {
      const { width, height } = module.objects[canvas];
      const copy = new OffscreenCanvas(width, height).getContext("2d");
      copy.drawImage(module.objects[canvas], 0, 0);
      frame.texels = copy.getImageData(0, 0, width, height).data;
    },
    canvas_lose: (canvas) => losing(module.objects[canvas]).loseContext(),
    canvas_restore(canvas) {
      const extension = losing(module.objects[canvas]);
      setTimeout(() => extension.restoreContext(), 50);
    },
    canvas_close: (canvas) => losing(module.objects[canvas])?.loseContext(),
  },
});

// The extension of each canvas's context, which a lost context no longer gives.
const extensions = new WeakMap();
function losing(canvas) {
  if (!extensions.has(canvas)) {
    extensions.set(canvas, canvas.getContext("webgl2")?.getExtension("WEBGL_lose_context"));
  }
  return extensions.get(canvas);
}

// The texels of a texture of the host's from the top, which GL has the last row of.
function texelsOf(texture, width, height) {
  const framebuffer = host.createFramebuffer();
  host.bindFramebuffer(host.FRAMEBUFFER, framebuffer);
  host.framebufferTexture2D(host.FRAMEBUFFER, host.COLOR_ATTACHMENT0, host.TEXTURE_2D, texture, 0);
  const texels = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y += 1) {
    host.readPixels(0, height - 1 - y, width, 1, host.RGBA, host.UNSIGNED_BYTE, texels, y * width * 4);
  }
  host.bindFramebuffer(host.FRAMEBUFFER, null);
  host.deleteFramebuffer(framebuffer);
  return texels;
}

// Draws the frame once into each target, and resolves to those that were drawn.
async function draw(module, { name, width, height, scale }) {
  const style = new Uint8Array(await (await fetch(`/testdata/${name}.json`)).arrayBuffer());
  const drawn = [];
  for (const [kind, target] of targets.entries()) {
    const title = `${name}@${scale}x ${target}`;
    const began = performance.now();
    frame = {};
    const memory = module.exports.mln_js_allocate(style.length);
    module.bytes(memory, style.length).set(style);
    await WebAssembly.promising(module.exports.test_frame)(memory, style.length, width, height, scale, kind);
    module.exports.mln_js_free(memory);
    const glError = host.getError();
    const error = frame.error || (frame.texels ? "" : "it left no texels") || (glError ? `GL error ${glError}` : "");
    report.ended(`draws ${title}`, error, performance.now() - began);
    if (!error) drawn.push({ target, texels: base64(frame.texels) });
  }
  return drawn;
}

const frames = [];
try {
  const module = await start(fetch("/module.wasm"), { imports: [engineImports, webgl2Imports, testImports] });
  module.exports.test_run();
  for (const view of await (await fetch("/testdata/frames.json")).json()) frames.push(await draw(module, view));
  report.endedHolding(module);
} catch (error) {
  report.ended("runs to its end", error.stack ?? `${error}`);
}
const { UNMASKED_RENDERER_WEBGL: renderer } = host?.getExtension("WEBGL_debug_renderer_info") ?? {};
postMessage({ ...report.counts, frames, gpu: host?.getParameter(renderer ?? host.RENDERER) });
