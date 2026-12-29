// What the browser does for the engine, beside its event loop: fetch, the network's
// state, image decoding and the glyphs of the device's fonts. engine/web.js puts
// these with the rest of the module `mln_web`.
//
// What the browser answers later goes to an export of the module, with the pointer
// that the import got. Nothing calls into a module that has panicked.

// For `import`s of storage_fetch_transport_js.odin. `preloaded` is `engineImports`'s.
export function fetchImports(module, { preloaded } = {}) {
  // The fetches in flight by their `Fetch`: what aborts each, and its response.
  const fetches = new Map();
  const fail = (fetch, error) => module.exports.mln_js_fetch_failed(fetch, module.putText(error));

  const request = async (url, init, preloads) => {
    if (preloads && preloaded) {
      try {
        const early = await preloaded(url);
        if (early instanceof Response) return early;
      } catch {
        // Fetched again.
      }
    }
    return fetch(url, init);
  };
  const respond = (id, response) => {
    if (module.panicked) return;
    fetches.get(id).response = response;
    let headers = "";
    for (const [name, value] of response.headers) headers += `${name}\0${value}\0`;
    const bytes = new TextEncoder().encode(headers);
    // A redirect that wasn't followed has the status 0 already.
    module.exports.mln_js_fetch_responded(id, response.status, module.put(bytes), bytes.length);
  };

  return {
    fetch_start(id, urlPointer, urlSize, headersPointer, headersSize, cache, follow, preloads) {
      const url = module.text(urlPointer, urlSize);
      const controller = new AbortController();
      const init = {
        signal: controller.signal,
        cache: ["default", "no-cache", "force-cache"][cache],
        redirect: follow ? "follow" : "manual",
      };
      const headers = module.text(headersPointer, headersSize).split("\0");
      if (headers.length > 1) init.headers = {};
      for (let i = 0; i + 1 < headers.length; i += 2) init.headers[headers[i]] = headers[i + 1];
      fetches.set(id, { controller });
      request(url, init, preloads).then(
        (response) => respond(id, response),
        (error) => module.panicked || fail(id, error),
      );
    },
    fetch_read(id) {
      fetches
        .get(id)
        .response.arrayBuffer()
        .then(
          (buffer) => {
            if (module.panicked) return;
            const body = new Uint8Array(buffer);
            module.exports.mln_js_fetch_body(id, module.put(body), body.length);
          },
          (error) => module.panicked || fail(id, error),
        );
    },
    fetch_abort: (id) => fetches.get(id)?.controller.abort(),
    fetch_end(id) {
      fetches.get(id)?.controller.abort();
      fetches.delete(id);
    },
  };
}

// For storage_network_monitor_js.odin.
export function networkImports(module) {
  // Removes the listeners of a monitor, by its pointer.
  const watches = new Map();
  return {
    network_watch(monitor) {
      if (typeof globalThis.addEventListener !== "function") return 0;
      const online = () => module.panicked || module.exports.mln_js_network_changed(monitor, 1);
      const offline = () => module.panicked || module.exports.mln_js_network_changed(monitor, 0);
      globalThis.addEventListener("online", online);
      globalThis.addEventListener("offline", offline);
      watches.set(monitor, () => {
        globalThis.removeEventListener("online", online);
        globalThis.removeEventListener("offline", offline);
      });
      return 1;
    },
    network_unwatch(monitor) {
      watches.get(monitor)?.();
      watches.delete(monitor);
    },
    network_is_online: () => (globalThis.navigator?.onLine === false ? 0 : 1),
  };
}

// For image_browser_decoder_js.odin.
export function imageImports(module) {
  // The blob copies the bytes, as the caller keeps its own.
  const bitmapOf = async (pointer, size, array, premultiplyAlpha) =>
    createImageBitmap(new Blob([array === 0 ? module.bytes(pointer, size) : module.objects[array]]), {
      premultiplyAlpha,
      colorSpaceConversion: "none",
    });
  const failed = (id, error) => module.panicked || module.exports.mln_js_image_failed(id, module.putText(error));
  const read = async (bitmap) => {
    try {
      const { width, height } = bitmap;
      return { width, height, texels: (await readFrame(bitmap)) ?? readCanvas(bitmap) };
    } finally {
      bitmap.close();
    }
  };
  return {
    image_decode(id, pointer, size, array) {
      bitmapOf(pointer, size, array, "none")
        .then(read)
        .then(
          ({ width, height, texels }) => {
            if (module.panicked) return;
            const memory = module.exports.mln_js_image_begin(id, width, height);
            if (memory === 0) return;
            module.bytes(memory, texels.length).set(texels);
            module.exports.mln_js_image_decoded(id);
          },
          (error) => failed(id, error),
        );
    },
    image_decode_bitmap(id, pointer, size, array) {
      bitmapOf(pointer, size, array, "premultiply").then(
        (bitmap) => {
          if (module.panicked) bitmap.close();
          else module.exports.mln_js_image_bitmap(id, module.store(bitmap));
        },
        (error) => failed(id, error),
      );
    },
  };
}

// A 4 by 4 PNG whose texels' bytes count up by 37 from 11, with alphas that a canvas
// loses precision at.
const PROBE =
  "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAT0lEQVR42gFEALv/AAswVXqfxOkOM1h9osfsETYAW4Clyu8UOV6DqM3yFzxhhgCr0PUaP2SJrtP4HUJnjLHWAPsgRWqPtNn+I0htkrfcASYmMCAhKZAw6QAAAABJRU5ErkJggg==";
// Resolves to whether this context's frames read exactly. The first readback asks.
let exactFrames;

// The bitmap's straight RGBA8 texels, read through a `VideoFrame`, or undefined where
// this context's frames don't read exactly.
//
// A canvas's readback isn't exact. It keeps texels premultiplied, so translucent ones
// lose precision, and browsers that resist fingerprinting perturb what
// `getImageData` returns, which turns a DEM tile's texels into spikes. A frame is
// exact and, in Chrome, faster than the canvas, so it is the first choice wherever it
// reads exactly.
async function readFrame(bitmap) {
  exactFrames ??= createImageBitmap(new Blob([Uint8Array.from(atob(PROBE), (c) => c.charCodeAt(0))]), {
    premultiplyAlpha: "none",
    colorSpaceConversion: "none",
  })
    .then((probe) => copyFrame(probe).finally(() => probe.close()))
    .then(
      (texels) => texels.every((value, i) => value === (11 + 37 * i) % 256),
      () => false,
    );
  return (await exactFrames) ? copyFrame(bitmap).catch(() => undefined) : undefined;
}

// Copies a frame in its own format, RGBA or BGRA, with X for opaque: a copy with
// `format: "RGBA"` converts, and isn't exact.
async function copyFrame(bitmap) {
  const frame = new VideoFrame(bitmap, { timestamp: 0 });
  try {
    const { width, height } = bitmap;
    const format = frame.format ?? "";
    const bgr = format.startsWith("BGR");
    if (!bgr && !format.startsWith("RGB")) throw new Error(`frame format ${format}`);
    const texels = new Uint8Array(width * height * 4);
    await frame.copyTo(texels, { layout: [{ offset: 0, stride: width * 4 }] });
    const opaque = format.endsWith("X");
    if (bgr || opaque) {
      for (let i = 0; i < texels.length; i += 4) {
        if (bgr) [texels[i], texels[i + 2]] = [texels[i + 2], texels[i]];
        if (opaque) texels[i + 3] = 255;
      }
    }
    return texels;
  } finally {
    frame.close();
  }
}

// A canvas's 2D context that reads back often: the CPU draws it, without the GPU
// context and readback that a GPU canvas costs.
function readbackContext(width, height) {
  const context = new OffscreenCanvas(width, height).getContext("2d", { willReadFrequently: true });
  if (!context) throw new Error("no 2d context");
  return context;
}

// What this thread reads bitmaps back through, made by the first readback.
let readback;

// The bitmap's straight RGBA8 texels, read through the canvas, sized to it.
function readCanvas(bitmap) {
  const { width, height } = bitmap;
  readback ??= readbackContext(width, height);
  const { canvas } = readback;
  if (canvas.width === width && canvas.height === height) {
    readback.clearRect(0, 0, width, height);
  } else {
    // Resizing clears the canvas.
    canvas.width = width;
    canvas.height = height;
  }
  readback.drawImage(bitmap, 0, 0);
  return readback.getImageData(0, 0, width, height).data;
}

// How many glyphs are read back at once, in a grid.
const GLYPH_COLUMNS = 16;
const GLYPH_ROWS = 8;

// For text_browser_glyph_rasterizer_js.odin.
export function glyphImports(module) {
  // The canvas's context, made by the first glyph; null when there is none.
  let context;
  const open = (size) => {
    try {
      context = readbackContext(size * GLYPH_COLUMNS, size * GLYPH_ROWS);
    } catch (error) {
      console.warn("Unable to create a canvas for local glyphs:", error);
      context = null;
      return;
    }
    context.textBaseline = "alphabetic";
    context.textAlign = "left";
    context.fillStyle = "black";
  };

  // Draws `character` in the cell at `x`, `y`. Returns how far it rises above the
  // baseline and advances.
  const draw = (character, x, y, size, buffer) => {
    const measured = context.measureText(character);
    const top = Math.max(Math.ceil(measured.actualBoundingBoxAscent), 0);
    const bottom = Math.max(Math.ceil(measured.actualBoundingBoxDescent), 0);
    const clips =
      measured.actualBoundingBoxLeft > 0 ||
      measured.actualBoundingBoxRight > size ||
      buffer + top + bottom > size;
    if (clips) {
      context.save();
      context.beginPath();
      context.rect(x, y, size, size);
      context.clip();
    }
    context.fillText(character, x, y + buffer + top);
    if (clips) context.restore();
    return [top, measured.width];
  };

  return {
    glyphs_draw(fontPointer, fontSize, languagePointer, languageSize, codes, count, glyphs, bitmaps, size, buffer) {
      if (context === undefined) open(size);
      if (context === null) return 0;
      context.font = module.text(fontPointer, fontSize);
      // Browsers without the property ignore it, and draw the default forms.
      context.lang = module.text(languagePointer, languageSize) || "inherit";
      const characters = new Uint32Array(module.bytes(codes, Number(count) * 4).slice().buffer);
      const measured = new Float64Array(characters.length * 2).fill(NaN);
      const batch = GLYPH_COLUMNS * GLYPH_ROWS;
      for (let first = 0; first < characters.length; first += batch) {
        const cells = characters.subarray(first, first + batch);
        const width = size * Math.min(cells.length, GLYPH_COLUMNS);
        const height = size * Math.ceil(cells.length / GLYPH_COLUMNS);
        try {
          context.clearRect(0, 0, width, height);
          const drawn = Array.from(cells, (code, cell) =>
            draw(
              String.fromCodePoint(code),
              size * (cell % GLYPH_COLUMNS),
              size * Math.floor(cell / GLYPH_COLUMNS),
              size,
              buffer,
            ),
          );
          const { data } = context.getImageData(0, 0, width, height);
          for (let cell = 0; cell < cells.length; cell += 1) {
            const alpha = module.bytes(bitmaps + (first + cell) * size * size, size * size);
            const corner = (Math.floor(cell / GLYPH_COLUMNS) * width + (cell % GLYPH_COLUMNS)) * size;
            for (let y = 0; y < size; y += 1) {
              for (let x = 0; x < size; x += 1) alpha[y * size + x] = data[(corner + y * width + x) * 4 + 3];
            }
            measured.set(drawn[cell], (first + cell) * 2);
          }
        } catch (error) {
          console.warn("Unable to draw a batch of local glyphs:", error);
        }
      }
      const bytes = new Uint8Array(measured.buffer);
      module.bytes(glyphs, bytes.length).set(bytes);
      return 1;
    },
  };
}
