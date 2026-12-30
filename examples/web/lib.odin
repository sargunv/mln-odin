// Package examples_web is a map in a web page, as a WebAssembly module that
// draws with the browser's WebGPU, or in a build of its own with WebGL2. `build.sh web`
// builds both and puts them beside the page in one directory of static files.
//
// The module runs on the page's own thread (page/map-runtime.js), so that input and
// frames keep the display's pace. main_js.odin is what the page calls: it starts the map
// on the page's canvas, feeds it the page's input, which moves the camera through
// `mln_engine`'s gesture recognizer, and draws in the page's animation frames. The
// tiles are laid out by further instances of the module, each in a Web Worker of its own
// (page/tile-worker.js).
// The page (page/main.js) has the style picker, the buttons and the camera in its
// URL. check/ compares the page's frames with this system's renders of the same views
// (`build.sh web-check`).
package mln_examples_web
