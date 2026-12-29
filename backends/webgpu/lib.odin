// Package mln_backends_webgpu is the WebGPU backend, on the browser's device and
// queue. A renderer records a pass in the module's memory and hands its commands
// to the browser together.
//
// Only a browser's module draws: the `_js` files. webgpu.js has what they
// import, which a page gives the module as `webgpuImports` in sys/web/module.js's
// `start`. The gathering of small writes (writes.odin) is there on every system.
package mln_backends_webgpu
