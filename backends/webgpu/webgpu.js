// What the WebGPU backend imports in a browser, as the module `mln_webgpu`
// (imports_js.odin): the browser's WebGPU, called with numbers.
//
// The commands of a whole pass come in one call, as an array of 32-bit words. A
// WebGPU object is an `mln_sys_web.Object`, and the number 0 is an absent
// attachment or layout. An array of words or bytes is a pointer and a count, and
// nothing here keeps a view of the module's memory past its call.

// WebGPU's names in the order of the enums of `mln_gfx`, whose values are the
// numbers that the module gives. A null is what WebGPU lacks.

// `Texture_Format`. Any other number is no format.
const formats = [
  "r8unorm",
  "rg8unorm",
  "r16float",
  "r32float",
  "rgba8unorm",
  "rgba8unorm-srgb",
  "bgra8unorm",
  "bgra8unorm-srgb",
  "rgb10a2unorm",
  "rgba16float",
  "rgba32float",
  "depth16unorm",
  "depth32float",
  "depth24plus-stencil8",
  "depth32float-stencil8",
];

// `Compare_Function`. Any other number is no comparison.
const compare = ["never", "less", "equal", "less-equal", "greater", "not-equal", "greater-equal", "always"];

// `Attribute_Data_Type`.
const vertexFormats = [
  "sint8",
  "sint8x2",
  null,
  "sint8x4",
  "uint8",
  "uint8x2",
  null,
  "uint8x4",
  "sint16",
  "sint16x2",
  null,
  "sint16x4",
  "uint16",
  "uint16x2",
  null,
  "uint16x4",
  "sint32",
  "sint32x2",
  "sint32x3",
  "sint32x4",
  "uint32",
  "uint32x2",
  "uint32x3",
  "uint32x4",
  "float32",
  "float32x2",
  "float32x3",
  "float32x4",
  "unorm8x4",
];

// `Stencil_Op_Type`.
const stencilOps = [
  "zero",
  "keep",
  "replace",
  "increment-clamp",
  "decrement-clamp",
  "invert",
  "increment-wrap",
  "decrement-wrap",
];

// `Color_Blend_Equation_Type`.
const blendOps = ["add", "subtract", "reverse-subtract", "max"];

// `Color_Blend_Factor_Type`.
const factors = [
  "zero",
  "one",
  "src",
  "one-minus-src",
  "src-alpha",
  "one-minus-src-alpha",
  "dst-alpha",
  "one-minus-dst-alpha",
  "dst",
  "one-minus-dst",
  "src-alpha-saturated",
  "constant",
  "one-minus-constant",
  "constant",
  "one-minus-constant",
];

// `Draw_Mode_Type`.
const topologies = ["point-list", "line-list", null, "line-strip", "triangle-list", "triangle-strip", null];

// `Power_Preference`.
const powerPreferences = [undefined, "low-power", "high-performance"];

// `Webgpu_Binding_Kind`, then the index table's entry (index_table_js.odin).
const bindingKinds = [
  { buffer: { type: "uniform" } },
  { buffer: { type: "read-only-storage" } },
  { sampler: { type: "filtering" } },
  { sampler: { type: "non-filtering" } },
  { sampler: { type: "comparison" } },
  { texture: { sampleType: "depth" } },
  { texture: { sampleType: "float" } },
  { texture: { sampleType: "unfilterable-float" } },
  { buffer: { type: "uniform", hasDynamicOffset: true, minBindingSize: 32 } },
];

// The words of device_js.odin's `Device_Info` for `device`.
function deviceInfo(module, device, isFallback) {
  const state = {};
  device.lost.then((info) => {
    state.lost = `the WebGPU device was lost (${info.reason}): ${info.message}`;
  });
  // One listener reports the errors of submissions and of the calls that make
  // resources, rather than three asynchronous scopes for each frame.
  device.addEventListener("uncapturederror", (event) => {
    state.error ??= event.error.message;
  });
  const { limits } = device;
  const setsImmediates = (encoder) => typeof encoder?.prototype.setImmediates === "function";
  return [
    module.store(device),
    module.store(device.queue),
    module.store(state),
    device.features.has("depth32float-stencil8"),
    limits.minUniformBufferOffsetAlignment,
    limits.minStorageBufferOffsetAlignment,
    limits.maxTextureDimension2D,
    limits.maxStorageBuffersPerShaderStage,
    limits.maxStorageTexturesPerShaderStage,
    limits.maxComputeWorkgroupSizeX,
    limits.maxComputeWorkgroupSizeY,
    limits.maxComputeInvocationsPerWorkgroup,
    isFallback,
    Math.min(limits.maxBufferSize, 0xffffffff),
    limits.maxImmediateSize >= 4 &&
      setsImmediates(globalThis.GPURenderPassEncoder) &&
      setsImmediates(globalThis.GPURenderBundleEncoder),
    globalThis.GPUTextureUsage?.TRANSIENT_ATTACHMENT,
  ].map(Number);
}

async function requestDevice(preference) {
  const adapter = await globalThis.navigator?.gpu?.requestAdapter({ powerPreference: powerPreferences[preference] });
  if (!adapter) return null;
  const depth = adapter.features.has("depth32float-stencil8");
  const device = await adapter.requestDevice({
    requiredFeatures: depth ? ["depth32float-stencil8"] : [],
    requiredLimits: { maxTextureDimension2D: adapter.limits.maxTextureDimension2D },
  });
  return [device, adapter.info?.isFallbackAdapter ?? adapter.isFallbackAdapter ?? false];
}

// Whether `texture` is a 2D `GPUTexture` of one sample with `usage`.
function isTexture(texture, usage) {
  return (
    Boolean(globalThis.GPUTexture) &&
    texture instanceof GPUTexture &&
    texture.dimension === "2d" &&
    texture.sampleCount === 1 &&
    Boolean(texture.usage & usage)
  );
}

// For `imports` of sys/web/module.js's `start`.
export function webgpuImports(module) {
  const { objects } = module;
  const store = (value) => module.store(value);
  const free = (object) => module.free(object);
  const destroy = (object) => {
    objects[object].destroy();
    free(object);
  };

  // The text that the last call gave, as UTF-8, until `text_take` copies it. Such
  // a call returns its size, or 0 for no text.
  let said = new Uint8Array(0);
  const say = (text) => {
    if (text === undefined) return 0;
    said = new TextEncoder().encode(text || "unknown");
    return said.length;
  };
  // Calls `run`, and says what it throws.
  const attempt = (run) => {
    try {
      run();
      return 0;
    } catch (error) {
      return say(String(error));
    }
  };

  // Runs the commands of `Command` on a render pass or a bundle encoder, which
  // take the same draws. Only a pass sets dynamic state and replays bundles.
  const run = (pass, pointer, count) => {
    const words = module.words(pointer, count);
    const floats = new Float32Array(words.buffer, words.byteOffset, count);
    for (let i = 0; i < count;) {
      switch (words[i++]) {
        case 0:
          pass.setPipeline(objects[words[i++]]);
          break;
        case 1:
          pass.setBindGroup(words[i++], objects[words[i++]]);
          break;
        case 2:
          pass.setBindGroup(words[i++], objects[words[i++]], words, i++, 1);
          break;
        case 3:
          pass.setVertexBuffer(words[i++], objects[words[i++]], words[i++], words[i++]);
          break;
        case 4:
          pass.setIndexBuffer(objects[words[i++]], "uint16");
          break;
        case 5:
          pass.drawIndexed(words[i++], words[i++], words[i++], words[i++] | 0, words[i++]);
          break;
        case 6:
          pass.setViewport(0, 0, words[i++], words[i++], floats[i++], floats[i++]);
          break;
        case 7:
          pass.setScissorRect(words[i++], words[i++], words[i++], words[i++]);
          break;
        case 8:
          pass.setStencilReference(words[i++]);
          break;
        case 9:
          pass.setBlendConstant({ r: floats[i++], g: floats[i++], b: floats[i++], a: floats[i++] });
          break;
        case 10:
          pass.executeBundles(objects[words[i++]]);
          break;
        case 11:
          pass.setImmediates(0, words, i++, 1);
          break;
      }
    }
  };

  return {
    mln_webgpu: {
      text_take(output) {
        module.bytes(output, said.length).set(said);
        said = new Uint8Array(0);
      },

      device_start_request(preference, request) {
        requestDevice(preference).then(
          (made) => {
            const info = made && deviceInfo(module, ...made);
            // The memory's view is taken once nothing more grows it.
            if (info) module.words(module.exports.mln_js_webgpu_request_info(request), info.length).set(info);
            module.exports.mln_js_webgpu_requested(request, info ? 1 : 0, 0);
          },
          (error) => module.exports.mln_js_webgpu_requested(request, 0, say(String(error))),
        );
      },
      device_wrap(object, info) {
        const device = objects[object];
        if (!device?.queue || !device.limits || !device.features) return 0;
        const words = deviceInfo(module, device, false);
        module.words(info, words.length).set(words);
        return 1;
      },
      device_lost_reason: (state) => say(objects[state].lost),
      device_error_take(state) {
        const { error } = objects[state];
        objects[state].error = undefined;
        return say(error);
      },

      canvas_format_preferred: () => formats.indexOf(navigator.gpu.getPreferredCanvasFormat()),
      canvas_is(value) {
        // A Web Worker has no elements.
        const kinds = [globalThis.OffscreenCanvas, globalThis.HTMLCanvasElement];
        return kinds.some((kind) => kind !== undefined && objects[value] instanceof kind) ? 1 : 0;
      },
      canvas_context(canvas, made) {
        return attempt(() => {
          const context = objects[canvas].getContext("webgpu");
          module.words(made, 1)[0] = context ? store(context) : 0;
        });
      },
      canvas_configure(context, device, format, usage, width, height) {
        return attempt(() => {
          const { canvas } = objects[context];
          if (canvas.width !== width) canvas.width = width;
          if (canvas.height !== height) canvas.height = height;
          objects[context].configure({
            device: objects[device],
            format: formats[format],
            usage,
            alphaMode: "premultiplied",
          });
        });
      },
      canvas_unconfigure(context) {
        objects[context].unconfigure();
        free(context);
      },
      canvas_texture(context, size) {
        try {
          const texture = objects[context].getCurrentTexture();
          module.words(size, 2).set([texture.width, texture.height]);
          return store(texture);
        } catch {
          return 0;
        }
      },

      texture_info(object, info) {
        const texture = objects[object];
        if (!isTexture(texture, 0x10) || texture.mipLevelCount !== 1 || texture.depthOrArrayLayers !== 1) return 0;
        module.words(info, 4).set([texture.width, texture.height, formats.indexOf(texture.format), texture.usage]);
        return 1;
      },
      image_info(object, info) {
        const texture = objects[object];
        if (!isTexture(texture, 0x01) || texture.format !== "rgba8unorm") return 0;
        module.words(info, 2).set([texture.width, texture.height]);
        return 1;
      },
      texture_create: (device, width, height, mipLevelCount, sampleCount, format, usage) =>
        store(
          objects[device].createTexture({
            size: [width, height],
            mipLevelCount,
            sampleCount,
            format: formats[format],
            usage,
          }),
        ),
      texture_view_create: (texture, baseMipLevel, mipLevelCount) =>
        store(objects[texture].createView(mipLevelCount ? { baseMipLevel, mipLevelCount } : undefined)),
      texture_write(queue, texture, x, y, width, height, bytesPerRow, data, size) {
        objects[queue].writeTexture(
          { texture: objects[texture], origin: [x, y] },
          module.bytes(data, size),
          { bytesPerRow },
          [width, height],
        );
      },
      texture_copy(encoder, source, target, regions, count) {
        const words = module.words(regions, count);
        for (let i = 0; i < count; i += 6) {
          objects[encoder].copyTextureToTexture(
            { texture: objects[source], origin: [words[i], words[i + 1]] },
            { texture: objects[target], origin: [words[i + 2], words[i + 3]] },
            [words[i + 4], words[i + 5]],
          );
        }
      },
      bitmap_size(object, size) {
        const { width, height } = objects[object];
        module.words(size, 2).set([width, height]);
      },
      bitmap_copy(queue, texture, x, y, width, height, bitmap) {
        return attempt(() =>
          objects[queue].copyExternalImageToTexture(
            { source: objects[bitmap] },
            { texture: objects[texture], origin: [x, y], premultipliedAlpha: true },
            [width, height],
          ),
        );
      },

      buffer_create: (device, size, usage) => store(objects[device].createBuffer({ size, usage })),
      buffer_write(queue, buffer, offset, data, size) {
        objects[queue].writeBuffer(objects[buffer], offset, module.bytes(data, size));
      },
      host_bytes_write(queue, buffer, offset, object, size) {
        return attempt(() => objects[queue].writeBuffer(objects[buffer], offset, objects[object], 0, size));
      },
      buffers_copy(encoder, staging, copies, count) {
        const words = module.words(copies, count);
        for (let i = 0; i < count; i += 4) {
          objects[encoder].copyBufferToBuffer(
            objects[staging],
            words[i],
            objects[words[i + 1]],
            words[i + 2],
            words[i + 3],
          );
        }
      },
      destroy_all(list, count) {
        for (const object of module.words(list, count)) destroy(object);
      },

      readback_copy(encoder, texture, x, y, width, height, buffer, bytesPerRow) {
        objects[encoder].copyTextureToBuffer(
          { texture: objects[texture], origin: [x, y] },
          { buffer: objects[buffer], bytesPerRow },
          [width, height],
        );
      },
      readback_start(buffer) {
        const state = { status: 0 };
        objects[buffer].mapAsync(GPUMapMode.READ).then(
          () => (state.status = 1),
          () => (state.status = 2),
        );
        return store(state);
      },
      readback_status: (state) => objects[state].status,
      readback_finish(buffer, stride, rowSize, rows, output) {
        return attempt(() => {
          const source = objects[buffer];
          const bytes = new Uint8Array(source.getMappedRange());
          const target = module.bytes(output, rowSize * rows);
          for (let row = 0; row < rows; row++) {
            target.set(bytes.subarray(row * stride, row * stride + rowSize), row * rowSize);
          }
          source.unmap();
        });
      },

      sampler_create(device, flags, maxAnisotropy, comparison) {
        const filter = flags & 1 ? "linear" : "nearest";
        const mips = Boolean(flags & 8);
        return store(
          objects[device].createSampler({
            addressModeU: flags & 2 ? "repeat" : "clamp-to-edge",
            addressModeV: flags & 4 ? "repeat" : "clamp-to-edge",
            magFilter: filter,
            minFilter: filter,
            mipmapFilter: mips ? "linear" : "nearest",
            lodMaxClamp: mips ? 32 : 0,
            maxAnisotropy,
            compare: compare[comparison],
          }),
        );
      },
      shader_module_create: (device, code, size) =>
        store(objects[device].createShaderModule({ code: module.text(code, size) })),
      bind_group_layout_create(device, data, count) {
        const words = module.words(data, count);
        const entries = [];
        for (let i = 0; i < count; i += 3) {
          entries.push({ binding: words[i], visibility: words[i + 1], ...bindingKinds[words[i + 2]] });
        }
        return store(objects[device].createBindGroupLayout({ entries }));
      },
      pipeline_layout_create: (device, layouts, count, immediateSize) =>
        store(
          objects[device].createPipelineLayout({
            bindGroupLayouts: Array.from(module.words(layouts, count), (layout) => objects[layout]),
            immediateSize,
          }),
        ),
      bind_group_create(device, layout, data, count) {
        const words = module.words(data, count);
        const entries = [];
        for (let i = 0; i < count; i += 5) {
          const value = objects[words[i + 2]];
          const resource = words[i + 1] ? value : { buffer: value, offset: words[i + 3], size: words[i + 4] };
          entries.push({ binding: words[i], resource });
        }
        return store(objects[device].createBindGroup({ layout: objects[layout], entries }));
      },
      // The words of gpu_resources_js.odin's `pipeline_words`.
      render_pipeline_create(device, layout, vertex, fragment, data, size) {
        const words = module.words(data, size);
        const [
          color,
          depth,
          sampleCount,
          writeMask,
          blend,
          operation,
          src,
          dst,
          topology,
          clockwise,
          cull,
          depthWrite,
          depthTest,
          stencil,
          stencilTest,
          fail,
          depthFail,
          pass,
          readMask,
          stencilMask,
          count,
        ] = words;
        const buffers = [];
        let i = 21;
        for (let slot = 0; slot < count; slot++) {
          const arrayStride = words[i++];
          const stepMode = words[i++] ? "instance" : "vertex";
          const attributes = Array.from({ length: words[i++] }, () => ({
            format: vertexFormats[words[i++]],
            offset: words[i++],
            shaderLocation: words[i++],
          }));
          buffers.push({ arrayStride, stepMode, attributes });
        }
        const targets = [];
        if (formats[color]) {
          const target = { format: formats[color], writeMask };
          if (blend) {
            const component = { operation: blendOps[operation], srcFactor: factors[src], dstFactor: factors[dst] };
            target.blend = { color: component, alpha: component };
          }
          targets.push(target);
        }
        const primitive = {
          topology: topologies[topology],
          frontFace: clockwise ? "cw" : "ccw",
          cullMode: ["none", "front", "back"][cull],
        };
        if (primitive.topology.endsWith("-strip")) primitive.stripIndexFormat = "uint16";
        const descriptor = {
          layout: objects[layout],
          primitive,
          multisample: { count: sampleCount },
          vertex: { module: objects[vertex], entryPoint: "main", buffers },
          fragment: { module: objects[fragment], entryPoint: "main", targets },
        };
        if (formats[depth]) {
          const depthStencil = {
            format: formats[depth],
            depthWriteEnabled: Boolean(depthWrite),
            depthCompare: compare[depthTest],
          };
          if (stencil) {
            const face = {
              compare: compare[stencilTest],
              failOp: stencilOps[fail],
              depthFailOp: stencilOps[depthFail],
              passOp: stencilOps[pass],
            };
            Object.assign(depthStencil, {
              stencilFront: face,
              stencilBack: face,
              stencilReadMask: readMask,
              stencilWriteMask: stencilMask,
            });
          }
          descriptor.depthStencil = depthStencil;
        }
        return store(objects[device].createRenderPipeline(descriptor));
      },

      // Every texture of a format shares the pipeline that makes its mips, and
      // each has its own chain of bind groups.
      mip_pipeline_create(device, code, size, format, compute) {
        const gpu = objects[device];
        const shader = gpu.createShaderModule({ code: module.text(code, size) });
        const pipeline = compute
          ? gpu.createComputePipeline({ layout: "auto", compute: { module: shader, entryPoint: "main" } })
          : gpu.createRenderPipeline({
              layout: "auto",
              vertex: { module: shader, entryPoint: "vs_main" },
              fragment: { module: shader, entryPoint: "fs_main", targets: [{ format: formats[format] }] },
            });
        return store({
          pipeline,
          layout: pipeline.getBindGroupLayout(0),
          sampler: gpu.createSampler({ minFilter: "linear", magFilter: "linear" }),
        });
      },
      mip_chain_create(device, program, texture, levels, compute) {
        const { pipeline, layout, sampler } = objects[program];
        const views = Array.from({ length: levels }, (_, baseMipLevel) =>
          objects[texture].createView({ baseMipLevel, mipLevelCount: 1 }),
        );
        const groups = [];
        for (let i = 1; i < levels; i++) {
          const entries = [
            { binding: 0, resource: views[i - 1] },
            { binding: 1, resource: sampler },
          ];
          if (compute) entries.push({ binding: 2, resource: views[i] });
          groups.push(objects[device].createBindGroup({ layout, entries }));
        }
        return store({ pipeline, groups, views });
      },
      mip_chain_run(encoder, chain, width, height, compute) {
        const { pipeline, groups, views } = objects[chain];
        const target = objects[encoder];
        if (compute) {
          const pass = target.beginComputePass();
          pass.setPipeline(pipeline);
          for (const group of groups) {
            width = Math.max(1, width >> 1);
            height = Math.max(1, height >> 1);
            pass.setBindGroup(0, group);
            pass.dispatchWorkgroups(Math.ceil(width / 8), Math.ceil(height / 8));
          }
          pass.end();
          return;
        }
        groups.forEach((group, i) => {
          const pass = target.beginRenderPass({
            colorAttachments: [{ view: views[i + 1], loadOp: "clear", storeOp: "store" }],
          });
          pass.setPipeline(pipeline);
          pass.setBindGroup(0, group);
          pass.draw(3);
          pass.end();
        });
      },

      encoder_create: (device) => store(objects[device].createCommandEncoder()),
      // `clears` has the color's four floats, the depth and the stencil.
      pass_begin(encoder, color, clearColor, storeColor, resolve, depth, ops, clears) {
        const words = module.words(clears, 6);
        const clear = new Float32Array(words.buffer, words.byteOffset, 6);
        const colorAttachments = [];
        if (color) {
          const attachment = {
            view: objects[color],
            loadOp: clearColor ? "clear" : "load",
            storeOp: storeColor ? "store" : "discard",
          };
          if (resolve) attachment.resolveTarget = objects[resolve];
          if (clearColor) attachment.clearValue = [clear[0], clear[1], clear[2], clear[3]];
          colorAttachments.push(attachment);
        }
        const descriptor = { colorAttachments };
        if (depth) {
          // The bits of `Depth_Op`.
          const attachment = {
            view: objects[depth],
            depthLoadOp: ops & 1 ? "clear" : "load",
            depthStoreOp: ops & 2 ? "store" : "discard",
          };
          if (ops & 1) attachment.depthClearValue = clear[4];
          if (ops & 4) {
            attachment.stencilLoadOp = ops & 8 ? "clear" : "load";
            attachment.stencilStoreOp = ops & 16 ? "store" : "discard";
            if (ops & 8) attachment.stencilClearValue = clear[5];
          }
          descriptor.depthStencilAttachment = attachment;
        }
        return store(objects[encoder].beginRenderPass(descriptor));
      },
      pass_run: (pass, words, count) => run(objects[pass], words, count),
      pass_end(pass) {
        objects[pass].end();
        free(pass);
      },
      bundle_record(device, color, depth, sampleCount, words, count) {
        const encoder = objects[device].createRenderBundleEncoder({
          colorFormats: formats[color] ? [formats[color]] : [],
          depthStencilFormat: formats[depth],
          sampleCount,
        });
        run(encoder, words, count);
        // `executeBundles` takes a list.
        return store([encoder.finish()]);
      },
      submit(queue, writes, commands) {
        const buffers = [];
        for (const encoder of [writes, commands]) {
          if (encoder === 0) continue;
          buffers.push(objects[encoder].finish());
          free(encoder);
        }
        if (buffers.length) objects[queue].submit(buffers);
      },
    },
  };
}
