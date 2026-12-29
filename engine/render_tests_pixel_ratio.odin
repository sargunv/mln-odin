#+test
#+private file
package mln_engine

// The shaders read the pixel ratio from the frame's paint parameters, so a new
// ratio reaches them without new shaders.

import "base:intrinsics"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

STYLE :: `{"version": 8, "sources": {}, "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}}]}`

@(test)
render__tests__pixel_ratio__a_new_pixel_ratio_reaches_the_paint_parameters_without_new_shaders :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := mln_style.shared_style_create(style_of(STYLE))
	defer support.arc_release(style)
	pool_ := pool()
	renderer := test_renderer_make({64, 64}, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {64, 64})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	// Draws a frame of `style` at `pixel_ratio`.
	draw_at :: proc(
		renderer: ^Test_Renderer,
		style: ^mln_style.Shared_Style,
		transform: ^Transform,
		pixel_ratio: f32,
	) {
		parameters := update_parameters(support.arc_clone(style), view_clone(&transform.state.view), .Continuous)
		parameters.pixel_ratio = pixel_ratio
		update := support.arc_create(parameters, update_parameters_destroy)
		defer support.arc_release(update)
		test_renderer_events_destroy(test_renderer_frame(renderer, update))
	}
	// The paint parameters' pixel ratio that the last frame wrote.
	written_pixel_ratio :: proc(t: ^testing.T, renderer: ^Test_Renderer) -> f32 {
		buffer, has_buffer := renderer_paint_params_buffer(&renderer.renderer)
		if !testing.expect(t, has_buffer, "the paint parameters' buffer") {
			return 0.0
		}
		bytes_ := fake_gpu_buffer_bytes(&renderer.gpu, buffer)
		if !testing.expect(t, len(bytes_) >= size_of(mln_gfx.Global_Paint_Params_UBO), "the buffer's bytes") {
			return 0.0
		}
		return intrinsics.unaligned_load((^mln_gfx.Global_Paint_Params_UBO)(raw_data(bytes_))).pixel_ratio
	}

	draw_at(&renderer, style, &transform, 1.0)
	shaders := renderer.gpu.shaders_made
	testing.expect(t, shaders > 0, "the first frame made the background's shaders")
	testing.expect_value(t, written_pixel_ratio(t, &renderer), 1.0)

	for pixel_ratio in ([?]f32{2.0, 1.5}) {
		renderer_set_pixel_ratio(&renderer.renderer, pixel_ratio)
		draw_at(&renderer, style, &transform, pixel_ratio)
		testing.expect_value(t, written_pixel_ratio(t, &renderer), pixel_ratio)
		made := renderer.gpu.shaders_made
		testing.expectf(t, made == shaders, "at %v: %v shaders, not %v", pixel_ratio, made, shaders)
	}
}
