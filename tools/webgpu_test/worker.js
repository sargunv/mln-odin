// The Web Worker of chrome.js's page: runs the module's checks, has it draw the frames
// of testdata/frames.json and the views of pools.js, and posts what came of them.

import { instantiate } from "./module.js";
import { checkPools } from "./pools.js";

// frames_js.odin's `Target_Kind`.
const targets = ["ring", "canvas"];

// How long a check may take, in milliseconds.
const PATIENCE = 20_000;

const lines = [];
let ran = 0;
let failed = 0;

function ended(name, error, milliseconds) {
  ran += 1;
  if (error) failed += 1;
  const took = milliseconds === undefined ? "" : ` (${milliseconds.toFixed(1)} ms)`;
  lines.push(`${error ? "FAIL" : "PASS"} ${name}${took}`);
  if (error) lines.push(`     ${error}`);
}

const { promise: requested, resolve: ready } = Promise.withResolvers();
// What the frame being drawn left: an error's text, or its premultiplied RGBA texels.
let frame = {};
const testImports = (module) => ({
  device_ready: (error, size) => ready(module.text(error, size)),
  queue_wait: new WebAssembly.Suspending((queue) => module.objects[queue].onSubmittedWorkDone()),
  turn_wait: new WebAssembly.Suspending(() => new Promise((resolve) => setTimeout(resolve))),
  check_ended: (name, nameSize, error, errorSize, milliseconds) =>
    ended(module.text(name, nameSize), module.text(error, errorSize), milliseconds),
  array_create: (bytes, size) => module.store(module.bytes(bytes, size).slice()),
  test_ended: (error, size) => (frame.error = module.text(error, size)),
  texture_create: (device, width, height) =>
    module.store(
      module.objects[device].createTexture({
        size: [width, height],
        format: "rgba8unorm",
        usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
      }),
    ),
  texture_take: new WebAssembly.Suspending(async (device, texture) => {
    frame.texels = await texelsOf(module.objects[device], module.objects[texture]);
  }),
  canvas_create: () => module.store(new OffscreenCanvas(1, 1)),
  canvas_take: (canvas) => {
    const { width, height } = module.objects[canvas];
    const copy = new OffscreenCanvas(width, height).getContext("2d");
    copy.drawImage(module.objects[canvas], 0, 0);
    frame.texels = copy.getImageData(0, 0, width, height).data;
  },
});

async function texelsOf(device, texture) {
  const { width, height } = texture;
  const stride = Math.ceil((width * 4) / 256) * 256;
  const buffer = device.createBuffer({ size: stride * height, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ });
  const encoder = device.createCommandEncoder();
  encoder.copyTextureToBuffer({ texture }, { buffer, bytesPerRow: stride }, [width, height]);
  device.queue.submit([encoder.finish()]);
  await buffer.mapAsync(GPUMapMode.READ);
  const padded = new Uint8Array(buffer.getMappedRange());
  const texels = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y += 1) texels.set(padded.subarray(y * stride, y * stride + width * 4), y * width * 4);
  buffer.destroy();
  return texels;
}

// Draws the frame once into each target, and resolves to those that were drawn.
async function draw(module, { name, width, height, scale }) {
  const drawn = [];
  for (const [kind, target] of targets.entries()) {
    await check(`draws ${name}@${scale}x ${target}`, async () => {
      const texels = await drawInto(module, kind, { name, width, height, scale });
      drawn.push({ target, texels: base64(texels) });
    });
  }
  return drawn;
}

// The texels of the frame in a target of `targets`.
async function drawInto(module, kind, { name, width, height, scale }) {
  const text = await (await fetch(`/testdata/${name}.json`)).text();
  const style = new TextEncoder().encode(text.replaceAll("{origin}", location.origin));
  frame = {};
  const memory = module.put(style);
  await WebAssembly.promising(module.exports.test_frame)(memory, style.length, width, height, scale, kind);
  module.exports.mln_js_free(memory);
  if (frame.error) throw new Error(frame.error);
  if (!frame.texels) throw new Error("it left no texels");
  return frame.texels;
}

async function check(name, run) {
  const began = performance.now();
  const late = new Promise((resolve) => setTimeout(resolve, PATIENCE, `it didn't end in ${PATIENCE / 1000} s`));
  const ending = run().then(
    () => "",
    (error) => error.message,
  );
  const error = await Promise.race([ending, late]);
  ended(name, error, performance.now() - began);
}

function base64(bytes) {
  let text = "";
  for (let at = 0; at < bytes.length; at += 0x8000) text += String.fromCharCode(...bytes.subarray(at, at + 0x8000));
  return btoa(text);
}

const frames = [];
try {
  const module = await instantiate(fetch("/module.wasm"), testImports);
  module.exports.test_request_device();
  const error = await requested;
  if (error) throw new Error(error);
  await WebAssembly.promising(module.exports.test_run)();
  for (const view of await (await fetch("/testdata/frames.json")).json()) frames.push(await draw(module, view));
  await checkPools(module, (view) => drawInto(module, 0, view), check);
  module.exports.test_close();
  const held = module.objects.filter((object) => object !== null);
  ended(
    "frees every JavaScript value that the backends held",
    held.map((object) => object.constructor.name).join(", "),
  );
} catch (error) {
  ended("runs to its end", error.stack ?? `${error}`);
}
const { vendor, architecture } = (await navigator.gpu?.requestAdapter())?.info ?? {};
postMessage({ lines, ran, failed, frames, adapter: vendor && `${vendor} ${architecture}` });
