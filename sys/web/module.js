// Instantiates a WebAssembly module that Odin's compiler built for js_wasm64p32,
// in a page, a Web Worker or Node, and gives it what every such module imports:
// `odin_env`, which Odin's own packages call, `mln_math`, the functions of
// support/math_js.odin, and `mln_objects`, those of sys/web/lib_js.odin.
//
// In such a module an `int` is a 64-bit integer, which JavaScript sees as a
// `BigInt`, and a pointer a 32-bit one. So an Odin string arrives as a pointer
// and a `BigInt`. Procedures meant for JavaScript take `i32` and `f64` instead.

// An instance and its memory.
export class Module {
  // The module's exports, once it is instantiated.
  exports = null;
  // The `WebAssembly.Module` that it is an instance of, which a Web Worker can be sent.
  compiled = null;
  // The JavaScript values that the module's code names by number, an
  // `mln_sys_web.Object` in Odin. The number 0 names none.
  objects = [null];
  #vacant = [];
  // Whether the module panicked, after which nothing may call into it.
  panicked = false;
  #bytes = new Uint8Array(0);

  // The module's memory as it is now. An array over it, this one and what
  // `bytes` returns, is empty once the memory has grown, as it may in any call
  // into the module: don't keep one across a call.
  get memory() {
    if (this.#bytes.length === 0) this.#bytes = new Uint8Array(this.exports.memory.buffer);
    return this.#bytes;
  }

  // The `size` bytes at `pointer`.
  bytes(pointer, size) {
    const start = Number(pointer) >>> 0;
    return this.memory.subarray(start, start + Number(size));
  }

  // The UTF-8 text of `size` bytes at `pointer`.
  text(pointer, size) {
    return new TextDecoder().decode(this.bytes(pointer, size));
  }

  // The `count` 32-bit integers at `pointer`, as unsigned ones.
  words(pointer, count) {
    return new Uint32Array(this.memory.buffer, Number(pointer) >>> 0, count);
  }

  // A number for `value`, which holds it until `free`.
  store(value) {
    const object = this.#vacant.pop() ?? this.objects.length;
    this.objects[object] = value;
    return object;
  }

  free(object) {
    if (object === 0) return;
    this.objects[object] = null;
    this.#vacant.push(object);
  }

  // Copies `bytes` into memory of the module's, for an export that takes ownership of
  // it. Returns its address, 0 for no bytes.
  put(bytes) {
    const pointer = this.exports.mln_js_allocate(bytes.length);
    this.bytes(pointer, bytes.length).set(bytes);
    return pointer;
  }

  // `put` of the UTF-8 of `text`, which a zero byte ends: a `cstring` that the module
  // frees.
  putText(text) {
    return this.put(new TextEncoder().encode(`${text}\0`));
  }

  // The text at `pointer`, which a zero byte ends and an export returned for its caller
  // to own. Frees it.
  takeText(pointer) {
    const text = this.text(pointer, this.memory.indexOf(0, pointer) - pointer);
    this.exports.mln_js_free(pointer);
    return text;
  }
}

// Compiles and instantiates the module in `source`: its bytes, a `Response`, a
// promise of one, or a `WebAssembly.Module`. Then runs its `main`.
//
// Each of `imports` is a function that takes the `Module` and returns an object
// of import modules, as engine/web.js's `engineImports`. `print` gets each line
// that the module writes to its standard output (1) and error (2); without it,
// the console does.
export async function start(source, { imports = [], print = printToConsole } = {}) {
  const module = new Module();
  const given = Object.assign({}, odinImports(module, print), ...imports.map((made) => made(module)));
  const { module: compiled, instance } = await instantiate(await source, given);
  module.compiled = compiled;
  module.exports = instance.exports;
  module.exports._start();
  return module;
}

async function instantiate(source, imports) {
  if (source instanceof WebAssembly.Module) {
    return { module: source, instance: await WebAssembly.instantiate(source, imports) };
  }
  if (!(source instanceof Response)) return WebAssembly.instantiate(source, imports);
  if (!source.ok) throw new Error(`${source.url}: ${source.status} ${source.statusText}`);
  return WebAssembly.instantiateStreaming(source, imports);
}

function printToConsole(file, line) {
  if (file === 2) console.error(line);
  else console.log(line);
}

function odinImports(module, print) {
  // For each file, what was written after its last line end.
  const files = new Map();
  const write = (file, pointer, size) => {
    if (!files.has(file)) files.set(file, { decoder: new TextDecoder(), rest: "" });
    const state = files.get(file);
    const lines = (state.rest + state.decoder.decode(module.bytes(pointer, size), { stream: true })).split("\n");
    state.rest = lines.pop();
    for (const line of lines) print(file, line);
  };
  const { acos, asin, atan, tan, acosh, asinh, cosh, sinh, tanh, expm1, log, log10, log1p, log2, cbrt, atan2, hypot } =
    Math;
  return {
    odin_env: {
      write,
      trap() {
        throw new WebAssembly.RuntimeError("trap");
      },
      abort() {
        throw new WebAssembly.RuntimeError("abort");
      },
      rand_bytes: (pointer, size) => void crypto.getRandomValues(module.bytes(pointer, size)),
      time_now: () => BigInt(Date.now()),
      tick_now: () => performance.now(),
      // The event loop's thread can't sleep.
      time_sleep() {},
      sqrt: Math.sqrt,
      sin: Math.sin,
      cos: Math.cos,
      pow,
      fmuladd: (a, b, c) => a * b + c,
      ln: Math.log,
      exp: Math.exp,
      ldexp: (x, exponent) => x * 2 ** exponent,
    },
    mln_math: {
      acos,
      asin,
      atan,
      tan,
      acosh,
      asinh,
      cosh,
      sinh,
      tanh,
      exp2: (x) => 2 ** x,
      expm1,
      log,
      log10,
      log1p,
      log2,
      cbrt,
      atan2,
      hypot,
    },
    mln_objects: {
      object_free: (object) => module.free(object),
      object_store_again: (object) => module.store(module.objects[object]),
      object_same: (a, b) => module.objects[a] === module.objects[b],
      object_bytes_make: (bytes, size) => module.store(module.bytes(bytes, size).slice()),
      object_bytes_size: (bytes) => module.objects[bytes].length,
      object_bytes_copy(bytes, from, size, output) {
        module.bytes(output, size).set(module.objects[bytes].subarray(from, from + size));
      },
      object_bitmap_size(bitmap, size) {
        const { width, height } = module.objects[bitmap];
        module.words(size, 2).set([width, height]);
      },
      object_bitmap_close: (bitmap) => module.objects[bitmap].close(),
    },
  };
}

// C's `pow`, which is 1 where JavaScript's `**` is NaN: 1 to the power of
// anything, and -1 to an infinite power.
function pow(x, power) {
  if (x === 1 || (x === -1 && Math.abs(power) === Infinity)) return 1;
  return x ** power;
}
