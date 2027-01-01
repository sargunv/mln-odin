// What the GL backend imports in a browser, as the module `mln_webgl2`: the functions of
// OpenGL ES 3.0 (functions_js.odin), which call a WebGL2 context, and what makes and
// watches the contexts (web_context_js.odin).
//
// A GL function calls the context that `context_make_current` named last. Its objects have
// numbers as OpenGL ES gives them, a context's own (`Context`), and a uniform's location is
// such a number too. The other functions name a JavaScript value by its
// `mln_sys_web.Object`. An array is a pointer, and nothing here keeps a view of the module's
// memory past its call, but for that of the calls that commands.odin queues.
//
// Those are the GL functions that aren't here. They run before any function that is, so
// everything happens in the order that the module called it in.

const VENDOR = 0x1f00;
const RENDERER = 0x1f01;
const VERSION = 0x1f02;
const EXTENSIONS = 0x1f03;
const NUM_EXTENSIONS = 0x821d;
const NUM_SAMPLE_COUNTS = 0x9380;
const SHADING_LANGUAGE_VERSION = 0x8b8c;
const INFO_LOG_LENGTH = 0x8b84;
const ACTIVE_UNIFORM_BLOCK_MAX_NAME_LENGTH = 0x8a35;
const TEXTURE_2D = 0x0de1;
const UNPACK_ALIGNMENT = 0x0cf5;

// What WebGL2 has only once it is asked for, of what the backend uses where it is there:
// rendering into half floats, which the heatmap does, and filtering them, anisotropic
// filtering, and building shaders on threads of the browser's.
const extensions = [
  "EXT_color_buffer_float",
  "EXT_color_buffer_half_float",
  "EXT_float_blend",
  "EXT_texture_filter_anisotropic",
  "KHR_parallel_shader_compile",
  "OES_texture_float_linear",
];

// The browser's losses of a canvas's context, counted on the canvas once `watchForLoss`
// saw it, whichever module draws on it.
const lossesOf = (gl) => gl.canvas?.mlnLosses ?? 0;

// Counts the browser's losses of `gl` from now on. With `restore`, also lets the browser
// restore the context after a loss, which it doesn't unless a listener prevents the event's
// default. The canvas has the count and the listener, which holds nothing.
function watchForLoss(gl, restore) {
  const { canvas } = gl;
  if (!canvas?.addEventListener) return;
  if (restore) canvas.mlnRestores = true;
  if (canvas.mlnLosses !== undefined) return;
  canvas.mlnLosses = 0;
  canvas.addEventListener("webglcontextlost", (event) => {
    const lost = event.currentTarget;
    if (lost.mlnRestores) event.preventDefault();
    lost.mlnLosses += 1;
  });
}

// A backend's use of a WebGL2 context, which backends on one canvas share.
class Context {
  constructor(gl, isHosts) {
    this.gl = gl;
    // Whether a host draws on the context too, between the backend's uses of it.
    this.isHosts = isHosts;
    // The browser's losses of the context before this.
    this.losses = lossesOf(gl);
    // The WebGL objects and uniform locations, by their numbers. The number 0 names none.
    this.names = [null];
    this.vacant = [];
    // The numbers of a host's textures, which are forgotten rather than deleted.
    this.imported = new Set();
    // The numbers of the uniform locations that each program gave out.
    this.locations = new Map();
    // The addresses of the texts that `glGetString` and `glGetStringi` returned.
    this.texts = new Map();
    // What the backend last set the unpack alignment to.
    this.unpackAlignment = 4;
  }

  name(object) {
    if (!object) return 0;
    const name = this.vacant.pop() ?? this.names.length;
    this.names[name] = object;
    return name;
  }

  forget(name) {
    this.names[name] = null;
    this.vacant.push(name);
  }
}

// Sets back what the backend expects as WebGL2 has it at the start and doesn't set itself,
// which a host, such as Skia, may have left otherwise.
function resetHostState(gl) {
  gl.bindBuffer(gl.PIXEL_UNPACK_BUFFER, null);
  gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
  gl.pixelStorei(gl.UNPACK_ROW_LENGTH, 0);
  gl.pixelStorei(gl.UNPACK_SKIP_PIXELS, 0);
  gl.pixelStorei(gl.UNPACK_SKIP_ROWS, 0);
  gl.pixelStorei(gl.UNPACK_IMAGE_HEIGHT, 0);
  gl.pixelStorei(gl.UNPACK_SKIP_IMAGES, 0);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, 0);
  gl.disable(gl.POLYGON_OFFSET_FILL);
  gl.disable(gl.RASTERIZER_DISCARD);
  gl.disable(gl.SAMPLE_COVERAGE);
  gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE);
}

// The GPU that `gl` draws on. Chrome and Safari give a placeholder for it, and the name to an
// extension alone, which Firefox warns of and doesn't need: it gives the name at once, or
// hides it from both.
function rendererOf(gl) {
  const renderer = gl.getParameter(gl.RENDERER) ?? "";
  if (renderer !== "" && renderer !== "WebKit WebGL") return renderer;
  const unmasked = gl.getExtension("WEBGL_debug_renderer_info")?.UNMASKED_RENDERER_WEBGL;
  return (unmasked && gl.getParameter(unmasked)) || renderer;
}

// The kinds of typed array that WebGL takes the texels of a type in, for those that aren't
// a `Uint8Array`'s.
const texelArrays = new Map([
  [0x1403, Uint16Array], // UNSIGNED_SHORT
  [0x8363, Uint16Array], // UNSIGNED_SHORT_5_6_5
  [0x8034, Uint16Array], // UNSIGNED_SHORT_5_5_5_1
  [0x8033, Uint16Array], // UNSIGNED_SHORT_4_4_4_4
  [0x140b, Uint16Array], // HALF_FLOAT
  [0x1405, Uint32Array], // UNSIGNED_INT
  [0x8c3e, Uint32Array], // UNSIGNED_INT_5_9_9_9_REV
  [0x8368, Uint32Array], // UNSIGNED_INT_2_10_10_10_REV
  [0x8c3b, Uint32Array], // UNSIGNED_INT_10F_11F_11F_REV
  [0x84fa, Uint32Array], // UNSIGNED_INT_24_8
  [0x1406, Float32Array], // FLOAT
]);

// How many numbers a texel of a format has, RED, DEPTH_COMPONENT, RG, RGB and RGBA, unless
// its type is a packed one, which has the whole texel in a number.
const channels = { 0x1903: 1, 0x1902: 1, 0x8227: 2, 0x1907: 3, 0x1908: 4 };
const packed = new Set([0x8363, 0x8034, 0x8033, 0x8c3e, 0x8368, 0x8c3b, 0x84fa]);

export function webgl2Imports(module) {
  const { objects } = module;
  const store = (value) => module.store(value);

  // The context that the GL functions call, and its WebGL2 context and objects.
  let current;
  let gl;
  let names;

  // The calls that commands.odin queues: a `Commands`' numbers, its words, the same as
  // floats, and its bytes. A view is empty once the module's memory has grown.
  const queued = { at: 0, counts: new Uint32Array(0) };
  const findQueued = () => {
    const { at, wordsAt, bytesAt } = queued;
    const { buffer } = module.memory;
    queued.counts = new Uint32Array(buffer, at, 3);
    queued.words = new Uint32Array(buffer, wordsAt, (bytesAt - wordsAt) / 4);
    queued.reals = new Float32Array(buffer, wordsAt, (bytesAt - wordsAt) / 4);
    queued.bytes = new Uint8Array(buffer, bytesAt);
  };

  // Runs the calls queued, and empties the queue.
  const runQueued = () => {
    if (queued.at === 0) return;
    if (queued.counts.length === 0) findQueued();
    const { counts, words, reals } = queued;
    const end = counts[1];
    if (end === 0) return;
    counts.fill(0);
    let i = 0;
    while (i < end) {
      switch (words[i++]) {
        // The numbers of `Command`.
        case 0: // Use_Program
          gl.useProgram(names[words[i++]]);
          break;
        case 1: // Bind_Vertex_Array
          gl.bindVertexArray(names[words[i++]]);
          break;
        case 2: // Bind_Buffer
          gl.bindBuffer(words[i++], names[words[i++]]);
          break;
        case 3: // Bind_Buffer_Range
          gl.bindBufferRange(words[i++], words[i++], names[words[i++]], words[i++], words[i++]);
          break;
        case 4: // Uniform_1i
          gl.uniform1i(names[words[i++]], words[i++] | 0);
          break;
        case 5: // Active_Texture
          gl.activeTexture(words[i++]);
          break;
        case 6: // Bind_Texture
          gl.bindTexture(words[i++], names[words[i++]]);
          break;
        case 7: // Bind_Texture_2d
          gl.activeTexture(words[i++]);
          gl.bindTexture(TEXTURE_2D, names[words[i++]]);
          break;
        case 8: // Bind_Sampler
          gl.bindSampler(words[i++], names[words[i++]]);
          break;
        case 9: // Draw_Elements
          gl.drawElements(words[i++], words[i++], words[i++], words[i++]);
          break;
        case 10: // Draw_Elements_Instanced
          gl.drawElementsInstanced(words[i++], words[i++], words[i++], words[i++], words[i++]);
          break;
        case 11: // Enable
          gl.enable(words[i++]);
          break;
        case 12: // Disable
          gl.disable(words[i++]);
          break;
        case 13: // Depth_Func
          gl.depthFunc(words[i++]);
          break;
        case 14: // Depth_Mask
          gl.depthMask(words[i++] !== 0);
          break;
        case 15: // Depth_Range
          gl.depthRange(reals[i++], reals[i++]);
          break;
        case 16: // Stencil_Func
          gl.stencilFunc(words[i++], words[i++] | 0, words[i++]);
          break;
        case 17: // Stencil_Op
          gl.stencilOp(words[i++], words[i++], words[i++]);
          break;
        case 18: // Stencil_Mask
          gl.stencilMask(words[i++]);
          break;
        case 19: // Blend_Color
          gl.blendColor(reals[i++], reals[i++], reals[i++], reals[i++]);
          break;
        case 20: // Blend_Equation
          gl.blendEquation(words[i++]);
          break;
        case 21: // Blend_Func
          gl.blendFunc(words[i++], words[i++]);
          break;
        case 22: { // Color_Mask
          const mask = words[i++];
          gl.colorMask((mask & 1) !== 0, (mask & 2) !== 0, (mask & 4) !== 0, (mask & 8) !== 0);
          break;
        }
        case 23: // Cull_Face
          gl.cullFace(words[i++]);
          break;
        case 24: // Front_Face
          gl.frontFace(words[i++]);
          break;
        case 25: // Line_Width
          gl.lineWidth(reals[i++]);
          break;
        case 26: // Viewport
          gl.viewport(words[i++] | 0, words[i++] | 0, words[i++] | 0, words[i++] | 0);
          break;
        case 27: // Scissor
          gl.scissor(words[i++] | 0, words[i++] | 0, words[i++] | 0, words[i++] | 0);
          break;
        case 28: // Bind_Framebuffer
          gl.bindFramebuffer(words[i++], names[words[i++]]);
          break;
        case 29: // Clear_Color
          gl.clearColor(reals[i++], reals[i++], reals[i++], reals[i++]);
          break;
        case 30: // Clear_Depth
          gl.clearDepth(reals[i++]);
          break;
        case 31: // Clear_Stencil
          gl.clearStencil(words[i++] | 0);
          break;
        case 32: // Clear
          gl.clear(words[i++]);
          break;
        case 33: // Buffer_Data_Size
          gl.bufferData(words[i++], words[i++], words[i++]);
          break;
        case 34: // Buffer_Sub_Data
          gl.bufferSubData(words[i++], words[i++], queued.bytes, words[i++], words[i++]);
          break;
        case 35: { // Invalidate_Framebuffer
          const target = words[i++];
          const count = words[i++];
          gl.invalidateFramebuffer(target, [...words.subarray(i, i + count)]);
          i += count;
          break;
        }
        case 36: // Blit_Framebuffer
          gl.blitFramebuffer(
            words[i++] | 0,
            words[i++] | 0,
            words[i++] | 0,
            words[i++] | 0,
            words[i++] | 0,
            words[i++] | 0,
            words[i++] | 0,
            words[i++] | 0,
            words[i++],
            words[i++],
          );
          break;
        case 37: // Enable_Vertex_Attrib_Array
          gl.enableVertexAttribArray(words[i++]);
          break;
        case 38: // Vertex_Attrib_Pointer
          gl.vertexAttribPointer(words[i++], words[i++], words[i++], words[i++] !== 0, words[i++], words[i++]);
          break;
        case 39: // Vertex_Attrib_Divisor
          gl.vertexAttribDivisor(words[i++], words[i++]);
          break;
        case 40: // Uniform_1ui
          gl.uniform1ui(names[words[i++]], words[i++]);
          break;
        case 41: // Uniform_1f
          gl.uniform1f(names[words[i++]], reals[i++]);
          break;
        case 42: // Uniform_2f
          gl.uniform2f(names[words[i++]], reals[i++], reals[i++]);
          break;
        case 43: // Uniform_3f
          gl.uniform3f(names[words[i++]], reals[i++], reals[i++], reals[i++]);
          break;
        case 44: { // Uniform_4fv
          const location = names[words[i++]];
          const count = words[i++];
          gl.uniform4fv(location, reals, i, count);
          i += count;
          break;
        }
        case 45: { // Uniform_4uiv
          const location = names[words[i++]];
          const count = words[i++];
          gl.uniform4uiv(location, words, i, count);
          i += count;
          break;
        }
        case 46: // Uniform_Matrix_4fv
          gl.uniformMatrix4fv(names[words[i++]], false, reals, i, 16);
          i += 16;
          break;
        case 47: // Buffer_Data
          gl.bufferData(words[i++], queued.bytes, words[i++], words[i++], words[i++]);
          break;
      }
    }
  };

  // The text that the last call gave, as UTF-8, until `text_take` copies it. Such a call
  // gives its size, 0 for none.
  let said = new Uint8Array(0);
  const say = (text) => {
    said = new TextEncoder().encode(text ?? "");
    return said.length;
  };

  // The integers and floats at a pointer, a multiple of 4.
  const integers = (pointer, count) => new Int32Array(module.memory.buffer, pointer >>> 0, count);
  const floats = (pointer, count) => new Float32Array(module.memory.buffer, pointer >>> 0, count);
  // The text at `pointer`, which a zero byte ends.
  const text = (pointer) => module.text(pointer, module.memory.indexOf(0, pointer >>> 0) - (pointer >>> 0));

  // Writes a text of GL's as OpenGL ES does: at most `size` bytes with the zero byte that
  // ends it, and its length without that.
  const writeText = (value, size, length, output) => {
    if (size <= 0) return;
    const bytes = module.bytes(output, size);
    const { written } = new TextEncoder().encodeInto(value, bytes.subarray(0, size - 1));
    bytes[written] = 0;
    if (length) integers(length, 1)[0] = written;
  };
  const textSize = (value) => new TextEncoder().encode(value).length + 1;

  // A text of the context's, kept in the module's memory while the context is.
  const lasting = (key, value) => {
    if (!current.texts.has(key)) current.texts.set(key, module.putText(value));
    return current.texts.get(key);
  };

  // What WebGL says a parameter is, as numbers.
  const numbers = (value) => {
    if (typeof value === "number" || typeof value === "boolean") return [Number(value)];
    return ArrayBuffer.isView(value) ? value : [0];
  };

  const generate = (count, output, make) => {
    const made = Array.from({ length: count }, () => current.name(make()));
    module.words(output, count).set(made);
  };
  const destroy = (count, pointer, free) => {
    for (const name of module.words(pointer, count).slice()) {
      if (!names[name]) continue;
      free(names[name], name);
      current.forget(name);
    }
  };

  // The texels of `type` at `pointer`, of an image of `width * height`, for WebGL to read
  // from the element at `at`. Those of numbers wider than a byte are copied, as an array of
  // them starts at a multiple of their size.
  const texels = (pointer, width, height, format, type) => {
    const Texels = texelArrays.get(type);
    if (!Texels) return { data: module.memory, at: pointer >>> 0 };
    const row = width * (packed.has(type) ? 1 : channels[format]) * Texels.BYTES_PER_ELEMENT;
    const alignment = current.unpackAlignment;
    const size = height === 0 ? 0 : Math.ceil(row / alignment) * alignment * (height - 1) + row;
    return { data: new Texels(module.bytes(pointer, size).slice().buffer), at: 0 };
  };

  const functions = {
    glAttachShader: (program, shader) => gl.attachShader(names[program], names[shader]),
    glBindRenderbuffer: (target, renderbuffer) => gl.bindRenderbuffer(target, names[renderbuffer]),
    glBeginQuery: (target, query) => gl.beginQuery(target, names[query]),
    // WebGL takes a size of 0 for the rest of the array, but there is none here.
    glBufferData: (target, size, data, usage) => gl.bufferData(target, module.memory, usage, data >>> 0, size),
    glBufferSubData: (target, offset, size, data) =>
      gl.bufferSubData(target, offset, module.memory, data >>> 0, size),
    glCheckFramebufferStatus: (target) => gl.checkFramebufferStatus(target),
    glClientWaitSync: (sync, flags, nanoseconds) =>
      gl.clientWaitSync(names[sync], flags, Math.min(nanoseconds, gl.getParameter(gl.MAX_CLIENT_WAIT_TIMEOUT_WEBGL))),
    glCompileShader: (shader) => gl.compileShader(names[shader]),
    glCopyTexSubImage2D: (target, level, toX, toY, x, y, width, height) =>
      gl.copyTexSubImage2D(target, level, toX, toY, x, y, width, height),
    glCreateProgram: () => current.name(gl.createProgram()),
    glCreateShader: (stage) => current.name(gl.createShader(stage)),
    glDeleteBuffers: (count, buffers) => destroy(count, buffers, (buffer) => gl.deleteBuffer(buffer)),
    glDeleteFramebuffers: (count, framebuffers) =>
      destroy(count, framebuffers, (framebuffer) => gl.deleteFramebuffer(framebuffer)),
    glDeleteProgram(program) {
      if (!names[program]) return;
      gl.deleteProgram(names[program]);
      for (const location of current.locations.get(program) ?? []) current.forget(location);
      current.locations.delete(program);
      current.forget(program);
    },
    glDeleteQueries: (count, queries) => destroy(count, queries, (query) => gl.deleteQuery(query)),
    glDeleteRenderbuffers: (count, renderbuffers) =>
      destroy(count, renderbuffers, (renderbuffer) => gl.deleteRenderbuffer(renderbuffer)),
    glDeleteSamplers: (count, samplers) => destroy(count, samplers, (sampler) => gl.deleteSampler(sampler)),
    glDeleteShader(shader) {
      if (!names[shader]) return;
      gl.deleteShader(names[shader]);
      current.forget(shader);
    },
    glDeleteSync(sync) {
      if (!names[sync]) return;
      gl.deleteSync(names[sync]);
      current.forget(sync);
    },
    glDeleteTextures: (count, textures) =>
      destroy(count, textures, (texture, name) => {
        if (!current.imported.delete(name)) gl.deleteTexture(texture);
      }),
    glDeleteVertexArrays: (count, vertexArrays) =>
      destroy(count, vertexArrays, (vertexArray) => gl.deleteVertexArray(vertexArray)),
    glDrawBuffers: (count, buffers) => gl.drawBuffers([...module.words(buffers, count)]),
    glEndQuery: (target) => gl.endQuery(target),
    glFenceSync: (condition, flags) => current.name(gl.fenceSync(condition, flags)),
    glFinish: () => gl.finish(),
    glFlush: () => gl.flush(),
    glFramebufferRenderbuffer: (target, attachment, renderbufferTarget, renderbuffer) =>
      gl.framebufferRenderbuffer(target, attachment, renderbufferTarget, names[renderbuffer]),
    glFramebufferTexture2D: (target, attachment, textureTarget, texture, level) =>
      gl.framebufferTexture2D(target, attachment, textureTarget, names[texture], level),
    glGenBuffers: (count, buffers) => generate(count, buffers, () => gl.createBuffer()),
    glGenFramebuffers: (count, framebuffers) => generate(count, framebuffers, () => gl.createFramebuffer()),
    glGenQueries: (count, queries) => generate(count, queries, () => gl.createQuery()),
    glGenRenderbuffers: (count, renderbuffers) => generate(count, renderbuffers, () => gl.createRenderbuffer()),
    glGenSamplers: (count, samplers) => generate(count, samplers, () => gl.createSampler()),
    glGenTextures: (count, textures) => generate(count, textures, () => gl.createTexture()),
    glGenVertexArrays: (count, vertexArrays) => generate(count, vertexArrays, () => gl.createVertexArray()),
    glGenerateMipmap: (target) => gl.generateMipmap(target),
    glGetActiveUniformBlockName: (program, index, size, length, name) =>
      writeText(gl.getActiveUniformBlockName(names[program], index) ?? "", size, length, name),
    glGetActiveUniformBlockiv(program, index, parameter, output) {
      const value = numbers(gl.getActiveUniformBlockParameter(names[program], index, parameter));
      integers(output, value.length).set(value);
    },
    glGetAttribLocation: (program, name) => gl.getAttribLocation(names[program], text(name)),
    glGetError: () => gl.getError(),
    glGetFloatv(parameter, output) {
      const value = numbers(gl.getParameter(parameter));
      floats(output, value.length).set(value);
    },
    glGetIntegerv(parameter, output) {
      const value =
        parameter === NUM_EXTENSIONS ? [gl.getSupportedExtensions()?.length ?? 0] : numbers(gl.getParameter(parameter));
      integers(output, value.length).set(value);
    },
    glGetInternalformativ(target, format, parameter, size, output) {
      // WebGL has the sample counts alone, as an array.
      const counts = gl.getInternalformatParameter(target, format, gl.SAMPLES) ?? [];
      const value = parameter === NUM_SAMPLE_COUNTS ? [counts.length] : counts;
      const written = Math.min(value.length, size);
      integers(output, written).set(value.slice(0, written));
    },
    glGetProgramInfoLog: (program, size, length, output) =>
      writeText(gl.getProgramInfoLog(names[program]) ?? "", size, length, output),
    glGetProgramiv(program, parameter, output) {
      const object = names[program];
      let value;
      if (parameter === INFO_LOG_LENGTH) value = textSize(gl.getProgramInfoLog(object) ?? "");
      else if (parameter === ACTIVE_UNIFORM_BLOCK_MAX_NAME_LENGTH) {
        value = 0;
        const count = gl.getProgramParameter(object, gl.ACTIVE_UNIFORM_BLOCKS) ?? 0;
        for (let index = 0; index < count; index += 1) {
          value = Math.max(value, textSize(gl.getActiveUniformBlockName(object, index) ?? ""));
        }
      } else value = Number(gl.getProgramParameter(object, parameter));
      integers(output, 1)[0] = value;
    },
    glGetQueryObjectuiv(query, parameter, output) {
      module.words(output, 1)[0] = Number(gl.getQueryParameter(names[query], parameter));
    },
    glGetShaderInfoLog: (shader, size, length, output) =>
      writeText(gl.getShaderInfoLog(names[shader]) ?? "", size, length, output),
    glGetShaderiv(shader, parameter, output) {
      const value =
        parameter === INFO_LOG_LENGTH
          ? textSize(gl.getShaderInfoLog(names[shader]) ?? "")
          : Number(gl.getShaderParameter(names[shader], parameter));
      integers(output, 1)[0] = value;
    },
    glGetString(name) {
      switch (name) {
        case VERSION:
          return lasting(name, `OpenGL ES 3.0 (${gl.getParameter(name)})`);
        case SHADING_LANGUAGE_VERSION:
          return lasting(name, `OpenGL ES GLSL ES 3.00 (${gl.getParameter(name)})`);
        case VENDOR:
          return lasting(name, gl.getParameter(name) ?? "");
        case RENDERER:
          return lasting(name, rendererOf(gl));
        default:
          return 0;
      }
    },
    glGetStringi(name, index) {
      const supported = name === EXTENSIONS && gl.getSupportedExtensions()?.[index];
      return supported ? lasting(`extension ${index}`, `GL_${supported}`) : 0;
    },
    glGetUniformLocation(program, name) {
      const location = gl.getUniformLocation(names[program], text(name));
      if (!location) return -1;
      const number = current.name(location);
      if (!current.locations.has(program)) current.locations.set(program, []);
      current.locations.get(program).push(number);
      return number;
    },
    glIsFramebuffer: (framebuffer) => gl.isFramebuffer(names[framebuffer]),
    glIsTexture: (texture) => gl.isTexture(names[texture]),
    glLinkProgram: (program) => gl.linkProgram(names[program]),
    glPixelStorei(parameter, value) {
      if (parameter === UNPACK_ALIGNMENT) current.unpackAlignment = value;
      gl.pixelStorei(parameter, value);
    },
    glReadBuffer: (source) => gl.readBuffer(source),
    glReadPixels(x, y, width, height, format, type, pixels) {
      const Texels = texelArrays.get(type);
      if (!Texels) gl.readPixels(x, y, width, height, format, type, module.memory, pixels >>> 0);
      else {
        const read = new Texels(module.memory.buffer, pixels >>> 0);
        gl.readPixels(x, y, width, height, format, type, read);
      }
    },
    glRenderbufferStorage: (target, format, width, height) => gl.renderbufferStorage(target, format, width, height),
    glRenderbufferStorageMultisample: (target, samples, format, width, height) =>
      gl.renderbufferStorageMultisample(target, samples, format, width, height),
    glSamplerParameterf: (sampler, parameter, value) => gl.samplerParameterf(names[sampler], parameter, value),
    glSamplerParameteri: (sampler, parameter, value) => gl.samplerParameteri(names[sampler], parameter, value),
    glShaderSource(shader, count, texts, lengths) {
      const parts = [...module.words(texts, count)];
      const sizes = lengths ? [...integers(lengths, count)] : [];
      const source = parts.map((part, i) => (sizes[i] >= 0 ? module.text(part, sizes[i]) : text(part))).join("");
      gl.shaderSource(names[shader], source);
    },
    glTexImage2D(target, level, internalFormat, width, height, border, format, type, pixels) {
      if (!pixels) {
        gl.texImage2D(target, level, internalFormat, width, height, border, format, type, null);
        return;
      }
      const { data, at } = texels(pixels, width, height, format, type);
      gl.texImage2D(target, level, internalFormat, width, height, border, format, type, data, at);
    },
    glTexParameteri: (target, parameter, value) => gl.texParameteri(target, parameter, value),
    glTexSubImage2D(target, level, x, y, width, height, format, type, pixels) {
      const { data, at } = texels(pixels, width, height, format, type);
      gl.texSubImage2D(target, level, x, y, width, height, format, type, data, at);
    },
    glUniform4fv: (location, count, values) => gl.uniform4fv(names[location], floats(values, count * 4)),
    glUniform4uiv: (location, count, values) => gl.uniform4uiv(names[location], module.words(values, count * 4)),
    glUniformBlockBinding: (program, index, binding) => gl.uniformBlockBinding(names[program], index, binding),
    glUniformMatrix4fv: (location, count, transpose, values) =>
      gl.uniformMatrix4fv(names[location], transpose, floats(values, count * 16)),
    glWaitSync: (sync, flags, nanoseconds) => gl.waitSync(names[sync], flags, nanoseconds),
  };

  // The backend's calls for its contexts, and for values of JavaScript's that OpenGL ES
  // takes from memory.
  const contexts = {
    text_take(output) {
      module.bytes(output, said.length).set(said);
      said = new Uint8Array(0);
    },

    canvas_create: () => store(new OffscreenCanvas(1, 1)),
    canvas_is(value) {
      // A Web Worker has no elements.
      const kinds = [globalThis.OffscreenCanvas, globalThis.HTMLCanvasElement];
      return kinds.some((kind) => kind !== undefined && objects[value] instanceof kind);
    },
    canvas_resize(canvas, width, height) {
      objects[canvas].width = width;
      objects[canvas].height = height;
    },
    canvas_restored_wait(canvas, waiting) {
      const element = objects[canvas];
      if (!element.mlnWebGl2?.isContextLost()) return false;
      element.addEventListener("webglcontextrestored", () => module.exports.mln_js_webgl2_restored(waiting), {
        once: true,
      });
      return true;
    },

    webgl2_open(canvas, preference, error) {
      const element = objects[canvas];
      let made;
      try {
        made = element.getContext("webgl2", {
          // `Power_Preference`.
          powerPreference: ["default", "low-power", "high-performance"][preference],
          alpha: true,
          premultipliedAlpha: true,
          antialias: false,
          depth: true,
          stencil: true,
        });
      } catch (thrown) {
        integers(error, 1)[0] = say(String(thrown));
        return 0;
      }
      if (!made) return 0;
      if (!made.isContextLost()) {
        watchForLoss(made, true);
        // The context that `canvas_restored_wait` waits for.
        element.mlnWebGl2 = made;
      }
      return store(made);
    },
    webgl2_is: (value) =>
      globalThis.WebGL2RenderingContext !== undefined && objects[value] instanceof WebGL2RenderingContext,
    webgl2_is_lost: (webgl2) => objects[webgl2].isContextLost(),
    webgl2_has_canvas: (webgl2, canvas) => objects[webgl2].canvas === objects[canvas],
    webgl2_drawing_info(webgl2, info) {
      const on = objects[webgl2];
      const whole = (value) => (Number.isFinite(value) && value >= 1 ? value : 0xffffffff);
      const side = whole(on.getParameter(on.MAX_TEXTURE_SIZE));
      const viewport = on.getParameter(on.MAX_VIEWPORT_DIMS) ?? [];
      module
        .words(info, 3)
        .set([
          Math.min(side, whole(viewport[0])),
          Math.min(side, whole(viewport[1])),
          on.getContextAttributes()?.preserveDrawingBuffer ? 1 : 0,
        ]);
    },
    webgl2_drawing_buffer_size(webgl2, size) {
      const { drawingBufferWidth, drawingBufferHeight } = objects[webgl2];
      module.words(size, 2).set([Math.max(drawingBufferWidth, 0), Math.max(drawingBufferHeight, 0)]);
    },
    webgl2_forget_user(webgl2) {
      objects[webgl2].mlnLastUser = undefined;
    },
    webgl2_texture_create(webgl2, width, height, error) {
      const on = objects[webgl2];
      if (Math.max(width, height) > on.getParameter(on.MAX_TEXTURE_SIZE)) return 0;
      const texture = on.createTexture();
      on.bindTexture(TEXTURE_2D, texture);
      on.texParameteri(TEXTURE_2D, on.TEXTURE_MIN_FILTER, on.LINEAR);
      on.texParameteri(TEXTURE_2D, on.TEXTURE_MAG_FILTER, on.LINEAR);
      on.texParameteri(TEXTURE_2D, on.TEXTURE_WRAP_S, on.CLAMP_TO_EDGE);
      on.texParameteri(TEXTURE_2D, on.TEXTURE_WRAP_T, on.CLAMP_TO_EDGE);
      // The errors before the storage are other calls'. A lost context has one error alone.
      while (on.getError() !== on.NO_ERROR);
      on.texStorage2D(TEXTURE_2D, 1, on.RGBA8, width, height);
      const failed = on.getError();
      on.bindTexture(TEXTURE_2D, null);
      if (!failed) return store(texture);
      on.deleteTexture(texture);
      module.words(error, 1)[0] = failed;
      return 0;
    },
    webgl2_texture_delete(webgl2, texture) {
      objects[webgl2].deleteTexture(objects[texture]);
      module.free(texture);
    },

    context_create(webgl2, isHosts) {
      const on = objects[webgl2];
      if (isHosts) watchForLoss(on, false);
      for (const extension of extensions) on.getExtension(extension);
      return store(new Context(on, Boolean(isHosts)));
    },
    context_destroy(context, lose) {
      const ended = objects[context];
      for (const pointer of ended.texts.values()) module.exports.mln_js_free(pointer);
      if (lose) ended.gl.getExtension("WEBGL_lose_context")?.loseContext();
      if (current === ended) current = gl = names = undefined;
      module.free(context);
    },
    context_is_lost(context) {
      const { gl: on, losses } = objects[context];
      return on.isContextLost() || lossesOf(on) !== losses;
    },
    context_make_current(context) {
      current = objects[context];
      ({ gl, names } = current);
      if (current.isHosts) {
        resetHostState(gl);
        return true;
      }
      const changed = gl.mlnLastUser !== current;
      gl.mlnLastUser = current;
      return changed;
    },

    context_has_alpha: () => gl.getContextAttributes()?.alpha ?? true,
    texture_import(texture) {
      const name = current.name(objects[texture]);
      current.imported.add(name);
      return name;
    },
    object_of: (name) => store(names[name]),
    buffer_fill: (target, array, usage) => gl.bufferData(target, objects[array], usage),
    buffer_write(target, offset, array) {
      const bytes = objects[array];
      if (bytes.length > 0) gl.bufferSubData(target, offset, bytes);
    },
    bitmap_size(bitmap, size) {
      const { width, height } = objects[bitmap];
      module.words(size, 2).set([width, height]);
    },
    // `texSubImage2D` of an `ImageBitmap`, whose texels it takes as they are: WebGL ignores
    // the unpack parameters for one.
    texture_write_bitmap: (x, y, format, type, bitmap) =>
      gl.texSubImage2D(TEXTURE_2D, 0, x, y, format, type, objects[bitmap]),
  };

  // What is queued was called before any other function.
  const imports = {};
  for (const [name, call] of Object.entries({ ...functions, ...contexts })) {
    imports[name] = (...values) => {
      runQueued();
      return call(...values);
    };
  }
  imports.commands_of = (at, wordsAt, bytesAt) => Object.assign(queued, { at, wordsAt, bytesAt });
  imports.commands_run = runQueued;
  return { mln_webgl2: imports };
}
