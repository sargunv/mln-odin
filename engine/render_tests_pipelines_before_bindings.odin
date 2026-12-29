#+test
#+private file
package mln_engine

// A frame makes a pipeline of a shader before the shader's bindings, so a
// backend can learn what the shader reads from the pipeline
// (`mln_gfx.gpu_create_bindings`).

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
        {"id": "fill", "type": "fill", "source": "shapes", "paint": {"fill-color": "blue"}},
        {"id": "line", "type": "line", "source": "shapes", "paint": {"line-width": 4}}
    ]
}`

@(test)
render__tests__pipelines_before_bindings__a_frame_makes_a_shaders_pipeline_before_its_bindings :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({256, 256}, &pool_)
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
		full = false
		for &event in events {
			finished, ok := &event.(Renderer_Event_Render_Frame_Finished)
			if ok && finished.mode == .Full && finished.error == nil {
				full = true
				break
			}
		}
		if full {
			break
		}
		pool_run_all(&pool_)
	}
	testing.expect(t, full, "the frames never drew the whole map")
	bound := renderer.gpu.bound[:]
	testing.expect(t, len(bound) != 0, "the frames made no bindings")
	unpiped := make([dynamic]string, context.temp_allocator)
	for entry in bound {
		if label, piped := entry.label, entry.pipeline_made; !piped {
			append(&unpiped, label)
		}
	}
	testing.expectf(t, len(unpiped) == 0, "bindings made before a pipeline of their shader: %v", unpiped)
}
