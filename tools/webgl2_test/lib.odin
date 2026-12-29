// Package webgl2_test is the checks of the GL backend on a browser's WebGL2 as a
// WebAssembly module, which `build.sh webgl2-test` runs in a Web Worker of a headless
// Chrome: the conformance checks of `mln_builtins`, and what the backend's own tests check
// elsewhere. Then maps draw the frames of tools/webgpu_test's testdata, which its compare/
// compares with those of this system's backend. worker.js runs both through what
// main_js.odin and frames_js.odin export.
//
// A map whose requests wait for the event loop suspends its call for a turn of it
// (JavaScript Promise Integration).
package mln_tools_webgl2_test
