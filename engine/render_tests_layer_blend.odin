#+test
#+private file
package mln_engine

// A layer that blends in the shader draws onto a frame whose depth and stencil
// draw only with its target's color, as a window's or a canvas's do.

import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

STYLE :: `{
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
render__tests__layer_blend__a_shader_blend_draws_onto_a_frame_of_a_windows_attachments :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_window_attachments({256, 256}, &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {256, 256})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	transform_jump_to(&transform, &Camera_Options{zoom = 2.0})
	parameters := support.arc_create(
		update_parameters(
			mln_style.shared_style_create(style_of(STYLE)),
			view_clone(&transform.state.view),
			.Continuous,
		),
		update_parameters_destroy,
	)
	defer support.arc_release(parameters)
	full := false
	for _ in 0 ..< 10 {
		events := test_renderer_frame(&renderer, parameters)
		defer test_renderer_events_destroy(events)
		for &event in events {
			if finished, ok := &event.(Renderer_Event_Render_Frame_Finished); ok {
				testing.expectf(t, finished.error == nil, "the frame's error: %v", finished.error)
				full = finished.mode == .Full
			}
		}
		if full {
			break
		}
		pool_run_all(&pool_)
	}
	testing.expect(t, full, "the frames never drew the whole map")
}
