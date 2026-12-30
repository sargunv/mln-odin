#+build windows
#+test
#+private file
package mln_examples_desktop

import "core:testing"

import mln_d3d12 "mln:backends/d3d12"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "vendor:directx/dxgi"

// What `frame` draws. Borrowed: valid for the test.
Drawn :: struct {
	gpu:     ^mln_d3d12.D3d12_Gpu,
	texture: mln_gfx.Texture_Id,
	overlay: ^mln_d3d12.Overlay,
}

SIZE :: mln_gfx.Size{OVERLAY_SIZE, OVERLAY_SIZE}

lend_pass :: proc(env: rawptr, value: any) {
	drawn := (^Drawn)(env)
	if pass, is_pass := &value.(mln_d3d12.Custom_Layer_Pass); is_pass {
		drawn.overlay.vtable.draw(drawn.overlay, pass, SIZE)
	}
}

// The next frame: `OVERLAY_BACKGROUND`, with the overlay over it, as a surface
// target draws it. In temp memory.
frame :: proc(env: rawptr, t: ^testing.T, loc := #caller_location) -> (pixels: mln_gfx.Frame_Pixels) {
	drawn := (^Drawn)(env)
	gpu := &drawn.gpu.gpu
	desc := mln_gfx.Pass_Desc {
		label = "background",
		color = mln_gfx.Color_Attachment{texture = drawn.texture, load = OVERLAY_CLEAR},
	}
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_begin_pass(gpu, &desc)), nil, loc)
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_end_pass(gpu)), nil, loc)

	target := mln_d3d12.Overlay_Target{drawn.gpu, SIZE, dxgi.FORMAT.R8G8B8A8_UNORM}
	drawn.overlay.vtable.prepare(drawn.overlay, &target)
	desc = {
		label = "overlay",
		color = mln_gfx.Color_Attachment{texture = drawn.texture, load = mln_gfx.Load_Op_Load{}},
	}
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_begin_pass(gpu, &desc)), nil, loc)
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_lend(gpu, {call = lend_pass, env = drawn})), nil, loc)
	testing.expect_value(t, gpu_error_text(mln_gfx.gpu_end_pass(gpu)), nil, loc)

	readback, read_err := mln_gfx.gpu_read_texture(gpu, drawn.texture, {size = SIZE})
	testing.expect_value(t, gpu_error_text(read_err), nil, loc)
	data, take_err := mln_gfx.gpu_take_readback(gpu, readback, .Until_Done, context.temp_allocator)
	testing.expect_value(t, gpu_error_text(take_err), nil, loc)
	pixels.data, _ = data.?
	return
}

@(test)
port__d3d12_overlay__the_controls_are_blended_over_the_frame_in_their_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, device_err := mln_d3d12.device_make(nil)
	if device_err != nil {
		if !testkit.require_service(t, device_err.kind != .Unsupported, "a D3D12 device") do return
		testing.expect_value(t, device_err.message, "")
		return
	}
	defer mln_d3d12.device_destroy(&device)
	gpu, gpu_err := mln_d3d12.d3d12_gpu_make(&device)
	if !testing.expect_value(t, gpu_error_text(gpu_err), nil) do return
	defer mln_d3d12.d3d12_gpu_destroy(&gpu)
	desc := mln_gfx.Texture_Desc {
		label = "target",
		size = SIZE,
		format = .Rgba8_Unorm,
		usage = {render_target = true, copy_src = true},
		sample_count = 1,
	}
	texture, texture_err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	if !testing.expect_value(t, gpu_error_text(texture_err), nil) do return

	paint := paint_create()
	defer support.arc_release(paint)
	overlay := d3d12_overlay(support.arc_clone(paint))
	defer overlay.vtable.destroy(overlay, &gpu)
	drawn := Drawn{&gpu, texture, overlay}
	overlay_expect_frames(t, paint, {call = frame, env = &drawn})
}
