// What runs in the page: `open` makes the device, `compile` makes the shader
// modules and the pipeline of one shader, and `compileMipmaps` those of the
// shaders that make mip levels. The two latter return what is wrong with them,
// as lines of text.
"use strict";

let device;

// `immediates` is whether the device takes immediate data, as the WebGPU
// backend asks.
async function open() {
  if (!navigator.gpu) throw new Error("no navigator.gpu");
  const adapter = await navigator.gpu.requestAdapter();
  if (!adapter) throw new Error("no WebGPU adapter");
  // The default limits, which every WebGPU implementation has.
  device = await adapter.requestDevice();
  const { vendor, architecture, isFallbackAdapter } = adapter.info;
  return {
    browser: navigator.userAgentData.brands
      .map(({ brand, version }) => brand + " " + version)
      .join(", "),
    adapter: [vendor, architecture, isFallbackAdapter && "(fallback)"]
      .filter(Boolean)
      .join(" "),
    immediates:
      device.limits.maxImmediateSize >= 4 &&
      typeof GPURenderPassEncoder.prototype.setImmediates === "function" &&
      typeof GPURenderBundleEncoder.prototype.setImmediates === "function",
  };
}

// The module of `code`, and what the compiler says of it, each message with the
// line of the code that it is about.
async function shaderModule(stage, code, problems) {
  const module = device.createShaderModule({ code });
  const { messages } = await module.getCompilationInfo();
  for (const { type, message, lineNum } of messages) {
    const line = code.split("\n")[lineNum - 1] ?? "";
    problems.push(
      `${stage} ${type}: line ${lineNum}: ${message}: ${line.trim()}`,
    );
  }
  return module;
}

// Runs `make`, and adds what it throws, and the device's validation and
// internal errors in it, to the problems that it returns.
async function problemsOf(make) {
  const problems = [];
  device.pushErrorScope("internal");
  device.pushErrorScope("validation");
  try {
    await make(problems);
  } catch (error) {
    problems.push(`error: ${error.message}`);
  }
  for (const scope of [device.popErrorScope(), device.popErrorScope()]) {
    const error = await scope;
    if (error) problems.push(`error: ${error.message}`);
  }
  return problems;
}

const bindings = {
  Uniform: { buffer: { type: "uniform" } },
  Storage: { buffer: { type: "read-only-storage" } },
  Filtering: { sampler: { type: "filtering" } },
  Non_Filtering: { sampler: { type: "non-filtering" } },
  Comparison: { sampler: { type: "comparison" } },
  Depth: { texture: { sampleType: "depth" } },
  Float: { texture: { sampleType: "float" } },
  Unfilterable_Float: { texture: { sampleType: "unfilterable-float" } },
};

function groupLayout(entries) {
  return device.createBindGroupLayout({
    entries: entries.map(({ binding, vertex, fragment, kind }) => ({
      binding,
      visibility:
        (vertex && GPUShaderStage.VERTEX) |
        (fragment && GPUShaderStage.FRAGMENT),
      ...bindings[kind],
    })),
  });
}

// `shader` is a `Page_Shader`.
function compile(shader) {
  return problemsOf(async (problems) => {
    const vertex = await shaderModule("vertex", shader.vertex, problems);
    const fragment = await shaderModule("fragment", shader.fragment, problems);
    const bindGroupLayouts = [groupLayout(shader.buffers)];
    if (shader.textures.length > 0) {
      bindGroupLayouts.push(groupLayout(shader.textures));
    }
    if (shader.index_group >= 0) {
      if (shader.index_group !== bindGroupLayouts.length) {
        problems.push(`error: globalIndex is in group ${shader.index_group}`);
      }
      bindGroupLayouts.push(
        device.createBindGroupLayout({
          entries: [
            {
              binding: shader.index_binding,
              visibility: GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT,
              buffer: {
                type: "uniform",
                hasDynamicOffset: true,
                minBindingSize: 32,
              },
            },
          ],
        }),
      );
    }
    const keep = {
      compare: "always",
      failOp: "keep",
      depthFailOp: "keep",
      passOp: "keep",
    };
    const over = {
      operation: "add",
      srcFactor: "one",
      dstFactor: "one-minus-src-alpha",
    };
    await device.createRenderPipelineAsync({
      layout: device.createPipelineLayout({
        bindGroupLayouts,
        ...(shader.immediate && { immediateSize: 4 }),
      }),
      vertex: {
        module: vertex,
        entryPoint: "main",
        buffers: shader.vertex_buffers.map((buffer) => ({
          arrayStride: buffer.stride,
          stepMode: buffer.instance ? "instance" : "vertex",
          attributes: buffer.attributes.map(({ location, format, offset }) => ({
            shaderLocation: location,
            format,
            offset,
          })),
        })),
      },
      fragment: {
        module: fragment,
        entryPoint: "main",
        targets: [{ format: "rgba8unorm", blend: { color: over, alpha: over } }],
      },
      primitive: { topology: "triangle-list" },
      depthStencil: {
        format: "depth24plus-stencil8",
        depthWriteEnabled: false,
        depthCompare: "always",
        stencilFront: keep,
        stencilBack: keep,
      },
    });
  });
}

function compileMipmaps(render, compute) {
  return problemsOf(async (problems) => {
    const drawn = await shaderModule("render", render, problems);
    await device.createRenderPipelineAsync({
      layout: "auto",
      vertex: { module: drawn, entryPoint: "vs_main" },
      fragment: {
        module: drawn,
        entryPoint: "fs_main",
        targets: [{ format: "rgba8unorm" }],
      },
    });
    const written = await shaderModule("compute", compute, problems);
    await device.createComputePipelineAsync({
      layout: "auto",
      compute: { module: written, entryPoint: "main" },
    });
  });
}
