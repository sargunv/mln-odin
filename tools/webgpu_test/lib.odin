// Package webgpu_test is the WebGPU backend's checks as a WebAssembly module,
// which `build.sh webgpu-test` runs in a Web Worker of a headless Chrome: the
// conformance checks of `mln_builtins`, and what a backend's own tests check
// elsewhere. Then maps draw the frames of testdata, which tools/webgpu_test/compare
// compares with those of this system's backend, and views whose tiles other instances
// of the module lay out in Web Workers of their own (pools.js). worker.js runs all of
// it through what main_js.odin and frames_js.odin export.
//
// A check reads texels back in one call, which a browser's event loop answers on a
// later turn: the module suspends its call for it (JavaScript Promise Integration).
package mln_tools_webgpu_test
