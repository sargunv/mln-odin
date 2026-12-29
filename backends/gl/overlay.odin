#+build !js
package mln_backends_gl

import mln_gfx "mln:gfx"
import "mln:support"

// What a window target's overlay draws over each frame before it is presented (an app's
// controls).

// What an overlay draws into: the window's framebuffer, bound, through the GL functions of
// the backend's context. Its pointers are Borrowed: valid until the overlay returns.
Overlay_Target :: struct {
	gl:   ^Gl,
	// The size of the framebuffer, in pixels.
	size: mln_gfx.Size,
}

// Draws over a frame before it is presented, with no sampler objects bound. It may leave
// any GL state behind but the framebuffer binding: the context forgets what it had set.
// Make it with `support.closure_create`; free it with `support.closure_destroy`, with the
// context current where it holds GL objects.
Overlay :: support.Closure(proc(env: rawptr, target: ^Overlay_Target))

// Draws `overlay` into the default framebuffer of `size` pixels, with `gl_context` current.
@(private)
overlay_draw :: proc(overlay: Overlay, gl_context: ^Gl_Context, size: mln_gfx.Size) {
	gl, state := &gl_context.gl, &gl_context.state
	state_bind_framebuffer(state, gl, 0)
	state_set_scissor(state, gl, nil)
	state_set_viewport(state, gl, {0, 0, i32(size.width), i32(size.height)})
	state_set_stencil_mode(state, gl, mln_gfx.STENCIL_MODE_DISABLED)
	state_unbind_samplers(state, gl)
	target := Overlay_Target{gl, size}
	overlay.call(overlay.env, &target)
	state^ = {}
}
