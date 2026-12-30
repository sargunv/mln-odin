#+test
#+private file
package mln_engine

// The multisampled attachments of the frame's pass: the count that the renderer
// draws with, and whether they are transient.

import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

STYLE_OPAQUE :: `{
    "version": 8,
    "transition": {"duration": 0},
    "sources": {
        "shapes": {
            "type": "geojson",
            "data": {"type": "Polygon", "coordinates": [[[-60, -60], [60, -60], [60, 60], [-60, 60], [-60, -60]]]}
        }
    },
    "layers": [
        {"id": "background", "type": "background", "paint": {"background-color": "white"}},
        {"id": "fill", "type": "fill", "source": "shapes", "paint": {"fill-color": "blue"}}
    ]
}`

STYLE_WITH_SHADER_BLEND :: `{
    "version": 8,
    "transition": {"duration": 0},
    "sources": {
        "shapes": {
            "type": "geojson",
            "data": {"type": "Polygon", "coordinates": [[[-60, -60], [60, -60], [60, 60], [-60, 60], [-60, -60]]]}
        }
    },
    "layers": [
        {"id": "background", "type": "background", "paint": {"background-color": "white"}},
        {"id": "fill", "type": "fill", "source": "shapes", "paint": {"fill-color": "blue", "fill-layer-blend": "multiply"}}
    ]
}`

@(test)
render__tests__msaa__msaa_selects_transient_vs_backed_attachments_and_toggles_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({128, 128}, &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {128, 128})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	transform_jump_to(&transform, &{zoom = 2.0})

	// Draws the whole map twice, since the second frame destroys the textures
	// that the first released.
	draw :: proc(
		renderer: ^Test_Renderer,
		pool_: ^Pool,
		transform: ^Transform,
		style: ^mln_style.Shared_Style,
		sample_count: u32,
	) {
		for _ in 0 ..< 2 {
			parameters := update_parameters(support.arc_clone(style), view_clone(&transform.state.view), .Continuous)
			parameters.antialiasing_sample_count = sample_count
			draw_whole_map(renderer, pool_, parameters)
		}
	}
	// The multisampled textures that are live, all of 4 samples.
	expect_multisampled :: proc(
		t: ^testing.T,
		renderer: ^Test_Renderer,
		count: int,
		transient := false,
		loc := #caller_location,
	) {
		found := 0
		textures := mln_gfx.slot_map_values(&renderer.gpu.textures)
		for info in mln_gfx.slot_map_values_next(&textures) {
			if info.sample_count > 1 {
				found += 1
				testing.expect_value(t, info.sample_count, 4, loc)
				testing.expect_value(t, info.usage.transient, transient, loc)
			}
		}
		testing.expect_value(t, found, count, loc)
	}

	opaque := mln_style.shared_style_create(style_of(STYLE_OPAQUE))
	defer support.arc_release(opaque)
	blend := mln_style.shared_style_create(style_of(STYLE_WITH_SHADER_BLEND))
	defer support.arc_release(blend)

	// A frame of one pass clears and discards its color and its depth.
	draw(&renderer, &pool_, &transform, opaque, 4)
	expect_multisampled(t, &renderer, 2, transient = true)
	// A layer that blends in the shader suspends the pass, which then loads
	// what it stored.
	draw(&renderer, &pool_, &transform, blend, 4)
	expect_multisampled(t, &renderer, 2)
	draw(&renderer, &pool_, &transform, opaque, 4)
	expect_multisampled(t, &renderer, 2, transient = true)

	draw(&renderer, &pool_, &transform, blend, 1)
	expect_multisampled(t, &renderer, 0)
	// More than the device has.
	draw(&renderer, &pool_, &transform, blend, 8)
	expect_multisampled(t, &renderer, 2)

	caps := mln_gfx.gpu_caps(&renderer.gpu.gpu)^
	caps.sample_counts = {.One}
	fake_gpu_set_caps(&renderer.gpu, caps)
	draw(&renderer, &pool_, &transform, blend, 4)
	expect_multisampled(t, &renderer, 0)
}
