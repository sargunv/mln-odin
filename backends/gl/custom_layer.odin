#+build !js
package mln_backends_gl

// What a custom layer's host gets of an OpenGL frame: the context, current.

import mln_gfx "mln:gfx"

// The session's OpenGL context, current, outside the map's framebuffer, for a custom
// layer's prerender. Draw into framebuffers of your own; the map binds its own again before
// it draws.
Custom_Layer_Encoder :: struct {
	// The functions of the current context. Borrowed: valid until the call returns.
	gl: ^Gl,
}

// The map's framebuffer at a custom layer's place in the style, bound, with the viewport
// covering it.
//
// The vertex array bound when the host starts is 0. The host can change the program, vertex
// array, buffer bindings, framebuffer, viewport, textures and the active unit, uniform
// buffer bindings, and the scissor, depth, stencil, blend, color mask, cull face and line
// width state: the map sets what its next draws need again. It leaves any other state as it
// found it, such as sampler objects, the pixel pack and unpack buffers and parameters,
// polygon offset and rasterizer discard, and doesn't clear the framebuffer.
Custom_Layer_Pass :: struct {
	// The functions of the current context. Borrowed: valid until the call returns.
	gl:          ^Gl,
	// The framebuffer the map draws into, 0 for the default one.
	framebuffer: u32,
	// Its size in pixels.
	size:        mln_gfx.Size,
}

// Lends the current context to `f`.
@(private)
lend_encoder :: proc(gl_context: ^Gl_Context, f: Lend) {
	f.call(f.env, Custom_Layer_Encoder{&gl_context.gl})
}

// Lends the current context to `f`, with `framebuffer` bound, of `size` pixels.
@(private)
lend_pass :: proc(gl_context: ^Gl_Context, framebuffer: u32, size: mln_gfx.Size, f: Lend) {
	f.call(f.env, Custom_Layer_Pass{gl = &gl_context.gl, framebuffer = framebuffer, size = size})
}
