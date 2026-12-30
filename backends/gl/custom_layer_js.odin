package mln_backends_gl

// What a custom layer's host gets of a WebGL2 frame: the context, which is current.

import mln_gfx "mln:gfx"
import web "mln:sys/web"

// The session's WebGL2 context outside the map's framebuffer, for a custom layer's
// prerender. Draw into framebuffers of your own; the map binds its own again before it
// draws.
Custom_Layer_Encoder :: struct {
	// The functions of the current context, for the numbers of its objects. Those that return
	// nothing may only be queued: call `Flush` before you draw with `webgl2`. Borrowed: valid
	// until the call returns.
	gl:     ^Gl,
	// The `WebGL2RenderingContext` that they call. Borrowed: valid until the call returns.
	webgl2: web.Object,
}

// The map's framebuffer at a custom layer's place in the style, bound, with the viewport
// covering it.
//
// The vertex array bound when the host starts is null. The host can change the program, vertex
// array, buffer bindings, framebuffer, viewport, textures and the active unit, uniform
// buffer bindings, and the scissor, depth, stencil, blend, color mask, cull face and line
// width state: the map sets what its next draws need again. It leaves any other state as it
// found it, such as sampler objects, the pixel pack and unpack buffers and parameters,
// polygon offset and rasterizer discard, and doesn't clear the framebuffer.
Custom_Layer_Pass :: struct {
	// As `Custom_Layer_Encoder`'s.
	gl:              ^Gl,
	webgl2:          web.Object,
	// The framebuffer the map draws into, for `gl`; 0 for the default one.
	framebuffer:     u32,
	// Its `WebGLFramebuffer`, or none for the default one. Borrowed: valid until the call
	// returns.
	web_framebuffer: web.Object,
	// Its size in pixels.
	size:            mln_gfx.Size,
}

// Lends the current context to `f`.
@(private)
lend_encoder :: proc(gl_context: ^Gl_Context, f: Lend) {
	f.call(f.env, Custom_Layer_Encoder{&gl_context.gl, web_context_webgl2(gl_context.platform)})
}

// Lends the current context to `f`, with `framebuffer` bound, of `size` pixels.
@(private)
lend_pass :: proc(gl_context: ^Gl_Context, framebuffer: u32, size: mln_gfx.Size, f: Lend) {
	web_framebuffer := object_of(framebuffer) if framebuffer != 0 else {}
	defer web.object_destroy(&web_framebuffer)
	f.call(
		f.env,
		Custom_Layer_Pass {
			gl = &gl_context.gl,
			webgl2 = web_context_webgl2(gl_context.platform),
			framebuffer = framebuffer,
			web_framebuffer = web_framebuffer,
			size = size,
		},
	)
}
