// The instances of the module of tools/webgpu_test.

import { webgpuImports } from "../../backends/webgpu/webgpu.js";
import { engineImports } from "../../engine/web.js";
import { start } from "../../sys/web/module.js";

// Instantiates `source` with the functions that `page(module)` returns, or, for an
// instance that only runs tile workers, with none that it may call. `engine(module)`
// returns what the engine imports.
export function instantiate(
  source,
  page = () => new Proxy({}, { get: () => () => {}, has: () => true }),
  engine = engineImports,
) {
  return start(source, { imports: [engine, webgpuImports, (module) => ({ mln_webgpu_test: page(module) })] });
}
