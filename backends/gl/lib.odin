// Package mln_backends_gl is the OpenGL backend: OpenGL ES 3.0 or later, and desktop
// OpenGL 3.3 or later, on EGL, and WebGL2 in a browser. A `Device` is the share group that
// renderers render in, the library's or a host's; a `Renderer_Backend` on it is the
// `mln_gfx.Gpu` of one renderer.
//
// EGL and OpenGL are loaded at run time, so a program without either still starts, and
// `device_make` says what is missing.
//
// In a browser (the `_js` files), a `Device` is the host's WebGL2 context, or none: then
// each renderer draws on the context of its canvas. webgl2.js has what those files import,
// which a page gives the module as `webgl2Imports` in sys/web/module.js's `start`.
//
// The shaders are GLSL ES 3.00 for OpenGL ES 3.0 and WebGL2, and the same text as GLSL 3.30
// for desktop OpenGL 3.3, which ignores the precision qualifiers.
package mln_backends_gl

// The log targets of the backend.
LOG_TARGET_GENERAL :: "mln_gl::general"
LOG_TARGET_RENDER :: "mln_gl::render"
LOG_TARGET_GRAPHICS_BACKEND :: "mln_gl::graphics_backend"
