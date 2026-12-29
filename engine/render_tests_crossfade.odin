#+test
#+private file
package mln_engine

// Once the zoom crosses an integer, a continuous map cross-fades the properties
// that do (patterns, line dash arrays) for its fade duration, and asks for
// frames until the cross-fade ends only when a visible layer uses a cross-faded
// property.

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

PATTERN_STYLE :: `{"version": 8, "transition": {"duration": 0}, "sources": {}, "layers": [{"id": "background", "type": "background", "paint": {"background-pattern": "dots"}}]}`
SOLID_STYLE :: `{"version": 8, "transition": {"duration": 0}, "sources": {}, "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}}]}`

// What the tests' `frame` and `run` closures capture: a renderer and a camera of
// 64 by 64 pixels, and the fade duration of the updates. Free it with
// `fading_destroy`.
Fading :: struct {
	renderer:  Test_Renderer, // Owned.
	transform: Transform, // Owned.
	fade:      time.Duration,
}

@(require_results)
fading_make :: proc(fade: time.Duration) -> Fading {
	pool_ := pool()
	renderer := test_renderer_make({64, 64}, &pool_)
	pool_destroy(&pool_)
	transform := transform_make(.Height_Only)
	err := transform_resize(&transform, {64, 64})
	fmt.assertf(err == nil, "resizes: %v", err)
	return {renderer = renderer, transform = transform, fade = fade}
}

fading_destroy :: proc(self: ^Fading) {
	test_renderer_destroy(&self.renderer)
	transform_destroy(&self.transform)
}

// Draws a frame of `style_`, which it borrows, at `zoom` and `time_`. The caller
// owns the events: free them with `test_renderer_events_destroy`.
@(require_results)
fading_run :: proc(
	self: ^Fading,
	style_: ^mln_style.Shared_Style,
	zoom: f64,
	time_: time.Tick,
) -> [dynamic]Renderer_Event {
	transform_jump_to(&self.transform, &Camera_Options{zoom = zoom})
	parameters := update_parameters(support.arc_clone(style_), view_clone(&self.transform.state.view), .Continuous)
	parameters.time_point = time_
	parameters.fade_duration = self.fade
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	return test_renderer_frame(&self.renderer, update)
}

// Draws a frame at `zoom` and `time_`: whether it asks for another.
@(require_results)
fading_frame :: proc(self: ^Fading, style_: ^mln_style.Shared_Style, zoom: f64, time_: time.Tick) -> bool {
	events := fading_run(self, style_, zoom, time_)
	defer test_renderer_events_destroy(events)
	for &event in events {
		if finished, is := &event.(Renderer_Event_Render_Frame_Finished); is {
			return finished.repaint == Repaint(Repaint_Now{})
		}
	}
	fmt.assertf(false, "the frame's report")
	return false
}

@(test)
render__tests__crossfade__a_cross_fade_asks_for_frames_until_it_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		source:       string,
		expects_fade: bool,
	}
	cases := [?]Case{{PATTERN_STYLE, true}, {SOLID_STYLE, false}}
	for case_ in cases {
		style_ := mln_style.shared_style_create(style_of(case_.source))
		defer support.arc_release(style_)
		fade := 1 * time.Second
		fading := fading_make(fade)
		defer fading_destroy(&fading)
		start := start_time()
		testing.expect(t, !fading_frame(&fading, style_, 2.5, start), "nothing fades at first")
		testing.expect(t, fading_frame(&fading, style_, 3.5, start) == case_.expects_fade, "the zoom crossed 3")
		testing.expect(
			t,
			fading_frame(&fading, style_, 3.5, time.tick_add(start, fade / 2)) == case_.expects_fade,
			"halfway through the cross-fade",
		)
		testing.expect(t, !fading_frame(&fading, style_, 3.5, time.tick_add(start, fade)), "the cross-fade ended")
	}
}

// Removing a pattern property with a nonzero paint transition keeps
// cross-fade parameters active until the transition finishes.
@(test)
render__tests__crossfade__removing_a_pattern_with_a_transition_preserves_crossfade :: proc(t: ^testing.T) {
	testkit.begin(t)
	pattern := style_of(PATTERN_STYLE)
	transition_err := mln_style.style_apply(&pattern, mln_style.Property_Transition{duration = 500 * time.Millisecond})
	testing.expectf(t, transition_err == nil, "sets the transition: %v", transition_err)
	style_ := mln_style.shared_style_create(pattern)
	defer support.arc_release(style_)
	fading := fading_make(1 * time.Second)
	defer fading_destroy(&fading)
	start := start_time()

	test_renderer_events_destroy(fading_run(&fading, style_, 2.5, start))
	// Remove background-pattern while crossing an integer zoom: the prior
	// pattern stays active during the 500ms paint transition, so crossfade
	// scales must be populated (non-zero).
	without := mln_style.style_clone(&style_.style)
	clear_err := mln_style.style_apply(
		&without,
		mln_style.Edit_Set_Layer_Property {
			layer = strings.clone("background"),
			name = strings.clone("background-pattern"),
			value = nil,
		},
	)
	testing.expectf(t, clear_err == nil, "clears the pattern: %v", clear_err)
	cleared := mln_style.shared_style_create(without)
	defer support.arc_release(cleared)
	test_renderer_events_destroy(fading_run(&fading, cleared, 3.5, time.tick_add(start, 100 * time.Millisecond)))
	layer_ := renderer_layer_evaluated(&fading.renderer.renderer, "background")
	if !testing.expect(t, layer_ != nil, "background layer") {
		return
	}
	evaluated, ok := as_evaluated_layer(mln_style.Background, layer_)
	if !testing.expect(t, ok, "a background layer's values") {
		return
	}
	testing.expectf(
		t,
		evaluated.crossfade.from_scale > 0.0 && evaluated.crossfade.to_scale > 0.0,
		"%v",
		evaluated.crossfade,
	)
}
