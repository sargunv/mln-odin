#+test
#+private file
// The ring target on a `Gl_Gpu`: what each slot keeps from one frame to the next.
package mln_backends_gl_tests_unit

import "core:testing"

import mln_gl "mln:backends/gl"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import gl "vendor:OpenGL"

// A ring of `count` host textures of `size`, made on `backend`'s context.
textures_make :: proc(
	backend: ^mln_gl.Renderer_Backend,
	count: int,
	size: mln_gfx.Size,
) -> (
	textures: mln_gl.Borrowed_Textures,
) {
	functions := mln_gl.testing_gl_gpu_gl(&backend.gpu)
	textures.size = size
	for _ in 0 ..< count {
		texture := mln_gl.testing_generate(functions.GenTextures)
		functions.BindTexture(gl.TEXTURE_2D, texture)
		width, height := i32(size.width), i32(size.height)
		functions.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		append(&textures.textures, texture)
	}
	return textures
}

// The textures of the ring that a frame drew into.
Drawn :: struct {
	color:         mln_gfx.Texture_Id,
	depth_stencil: Maybe(mln_gfx.Texture_Id),
}

// Draws a frame into `slot` and gives it back.
draw :: proc(
	t: ^testing.T,
	backend: ^mln_gl.Renderer_Backend,
	target: ^mln_gl.Borrowed_Target,
	slot: int,
	loc := #caller_location,
) -> Drawn {
	mln_gfx.borrowed_target_select(target, slot)
	gpu := mln_gfx.renderer_backend_gpu(&backend.renderer_backend)
	image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
	testing.expect(t, begun, "a frame", loc = loc)
	desc := mln_gfx.Pass_Desc {
		label = "ring",
		color = mln_gfx.Color_Attachment{texture = image.color, load = mln_gfx.Rgba{1, 0, 0, 1}},
	}
	if depth, has_depth := image.depth_stencil.?; has_depth {
		desc.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth, .Discard)
	}
	testing.expect(t, mln_gfx.gpu_begin_pass(gpu, &desc) == nil, "the frame", loc = loc)
	testing.expect(t, mln_gfx.gpu_end_pass(gpu) == nil, "the frame", loc = loc)
	testing.expect(t, mln_gfx.gpu_flush(gpu, .No) == nil, "the frame", loc = loc)
	handoff, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
	testing.expect(t, end_err == nil, "the handoff", loc = loc)
	given, given_back := &handoff.(mln_gfx.Handoff_Given_Back)
	testing.expect(t, given_back && given.slot == slot, "the slot is given back", loc = loc)
	released := mln_gfx.borrowed_target_release(
		target,
		gpu,
		slot,
		mln_gfx.Consumer_Sync{sync = {kind = .Cpu_Complete}},
	)
	testing.expect(t, released == nil, "the release", loc = loc)
	return {image.color, image.depth_stencil}
}

// Each slot keeps its imports, and the `Gl_Gpu` the framebuffer of them, from one frame to the
// next, until the ring's textures are replaced or the target is torn down.
@(test)
tests__borrowed_target_test__a_ring_keeps_each_slots_framebuffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := gl_device(t)
	if !has_device do return
	defer mln_gl.device_destroy(&device)
	backend, backend_err := mln_gl.renderer_backend_make(&device)
	if !testing.expectf(t, backend_err == nil, "%v", backend_err) do return
	defer mln_gl.renderer_backend_destroy(&backend)
	size := mln_gfx.Size{4, 4}
	target, target_err := mln_gfx.borrowed_target_make(
		mln_gl.gl_ring_type,
		&backend.renderer_backend,
		textures_make(&backend, 2, size),
		.Cpu_Complete,
	)
	if !testing.expectf(t, target_err == nil, "%v", target_err) do return
	defer mln_gfx.borrowed_target_destroy(&target)
	first := [2]Drawn{draw(t, &backend, &target, 0), draw(t, &backend, &target, 1)}
	testing.expect_value(t, len(backend.gpu.framebuffers), 2)
	second := [2]Drawn{draw(t, &backend, &target, 0), draw(t, &backend, &target, 1)}
	testing.expect(t, first == second, "the slots draw into the textures of their first frames")
	// The slots draw through the framebuffers of their first frames.
	testing.expect_value(t, len(backend.gpu.framebuffers), 2)

	{
		replacement := textures_make(&backend, 2, size)
		gpu := mln_gfx.renderer_backend_gpu(&backend.renderer_backend)
		_, replaced := mln_gfx.borrowed_target_replace(&target, gpu, replacement)
		testing.expectf(t, replaced == nil, "%v", replaced)
	}
	// The old textures' framebuffers go with them.
	testing.expect_value(t, len(backend.gpu.framebuffers), 0)
	draw(t, &backend, &target, 0)
	testing.expect_value(t, len(backend.gpu.framebuffers), 1)
	{
		gpu := mln_gfx.renderer_backend_gpu(&backend.renderer_backend)
		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	}
	// The framebuffers go with the target.
	testing.expect_value(t, len(backend.gpu.framebuffers), 0)
}
