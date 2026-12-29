#+test
#+private file
package mln_engine

// Terrain depth is only needed for occlusion or visible screen-space fog.

import "core:strings"
import "core:testing"
import mln_style "mln:style"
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
