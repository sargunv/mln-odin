#+test
#+private file
package mln_engine

// Terrain depth is only needed for occlusion or visible screen-space fog.

import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

draws_ground_depth :: proc(t: ^testing.T, layer_type: string, pitch: f64) -> bool {
	style := strings.concatenate(
		{
			`{
            "version": 8,
            "terrain": {"source": "dem"},
            "sky": {"fog-ground-blend": 0},
            "sources": {
                "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10},
                "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}
            },
            "layers": [{"id": "points", "type": "`,
			layer_type,
			`", "source": "point"}]
        }`,
		},
		context.temp_allocator,
	)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	limits_err := transform_set_limits(&transform, camera_limits_widest())
	testing.expectf(t, limits_err == nil, "takes the limits: %v", limits_err)
	resize_err := transform_resize(&transform, {256, 256})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0, pitch = pitch})
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({256, 256}, &pool_)
	defer test_renderer_destroy(&renderer)
	parameters := update_parameters(
		mln_style.shared_style_create(style_of(style)),
		view_clone(&transform.state.view),
		.Continuous,
	)
	parameters.file_source = sea_level_dem()
	draw_whole_map(&renderer, &pool_, parameters)
	for pass in renderer.gpu.passes {
		if pass.label == "ground depth" {
			return true
		}
	}
	return false
}

draw_ground_depth_only_when_needed :: proc(t: ^testing.T, layer_type: string, pitch: f64, draws: bool) {
	testing.expect_value(t, draws_ground_depth(t, layer_type, pitch), draws)
}

@(test)
render__tests__ground_depth__draw_ground_depth_only_when_needed__case_1_occlusion_without_fog :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw_ground_depth_only_when_needed(t, "circle", 30.0, true)
}

@(test)
render__tests__ground_depth__draw_ground_depth_only_when_needed__case_2_heatmap_with_fog :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw_ground_depth_only_when_needed(t, "heatmap", 75.0, true)
}

@(test)
render__tests__ground_depth__draw_ground_depth_only_when_needed__case_3_heatmap_without_fog :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw_ground_depth_only_when_needed(t, "heatmap", 30.0, false)
}

@(test)
render__tests__ground_depth__static_ground_depth_skips_stationary_repaint_and_invalidates_on_view_or_failed_submit :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	STYLE :: `{
        "version": 8,
        "terrain": {"source": "dem"},
        "sources": {
            "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10},
            "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}
        },
        "layers": [{"id": "points", "type": "circle", "source": "point"}]
    }`
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_set_limits(&transform, camera_limits_widest()) == nil)
	testing.expect(t, transform_resize(&transform, {256, 256}) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0, pitch = 30.0})
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({256, 256}, &pool_)
	defer test_renderer_destroy(&renderer)
	parameters := update_parameters(
		mln_style.shared_style_create(style_of(STYLE)),
		view_clone(&transform.state.view),
		.Continuous,
	)
	defer update_parameters_destroy(&parameters)
	parameters.file_source = sea_level_dem()
	draw_whole_map(&renderer, &pool_, update_parameters_clone(&parameters))

	ground_passes :: proc(renderer: ^Test_Renderer) -> (count: int) {
		for pass in renderer.gpu.passes {
			count += int(pass.label == "ground depth")
		}
		return count
	}
	frame :: proc(renderer: ^Test_Renderer, parameters: ^Update_Parameters) {
		update_ := support.arc_create(update_parameters_clone(parameters), update_parameters_destroy)
		defer support.arc_release(update_)
		test_renderer_events_destroy(test_renderer_frame(renderer, update_))
	}
	after_load := ground_passes(&renderer)
	testing.expect(t, after_load >= 1)

	// Stationary repaint with the same view and elevation skips the ground depth pass.
	elevation_release(parameters.elevation)
	parameters.elevation = elevation_retain(&renderer.renderer.orchestrator.terrain.elevation.elevation)
	frame(&renderer, &parameters)
	testing.expect_value(t, ground_passes(&renderer), after_load)

	// Moving the camera invalidates the cache and re-renders ground depth once.
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0, pitch = 40.0})
	view_destroy(&parameters.view)
	parameters.view = view_clone(&transform.state.view)
	frame(&renderer, &parameters)
	testing.expect_value(t, ground_passes(&renderer), after_load + 1)
	frame(&renderer, &parameters)
	testing.expect_value(t, ground_passes(&renderer), after_load + 1)

	// A failed submission invalidates the cached texture for the next frame.
	{
		gpu := &renderer.gpu.gpu
		update_ := support.arc_create(update_parameters_clone(&parameters), update_parameters_destroy)
		defer support.arc_release(update_)
		updated, drawable := renderer_update(&renderer.renderer, gpu, update_)
		if !testing.expect(t, drawable, "frame") {
			return
		}
		target := mln_gfx.offscreen_target_make({256, 256})
		image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		testing.expect(t, begun, "image")
		drawn := renderer_render(&renderer.renderer, gpu, &image, updated)
		_, _ = mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
		renderer_finish_frame(&renderer.renderer, gpu, drawn, {}, mln_gfx.error_failed("submit failed"))
		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	}

	frame(&renderer, &parameters)
	testing.expect_value(t, ground_passes(&renderer), after_load + 2)
}
