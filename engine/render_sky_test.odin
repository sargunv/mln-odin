#+test
#+private file
package mln_engine

import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Takes ownership of `sky`.
shared_sky :: proc(sky: mln_style.Sky) -> ^mln_style.Sky {
	return support.arc_create(sky, mln_style.sky_destroy)
}

// A changed sky eases from its last value to the new one over the
// transition's duration, which the time of each evaluation measures.
@(test)
render__sky__tests__a_changed_sky_transitions_over_the_duration :: proc(t: ^testing.T) {
	testkit.begin(t)
	sky := mln_style.Sky{}
	sky.properties.atmosphere_blend.value = f32(0.4)
	changed := mln_style.Sky {
		properties = mln_style.sky_properties_clone(&sky.properties),
	}
	changed.properties.atmosphere_blend.value = f32(0.9)
	render_sky := render_sky_make(shared_sky(sky))
	defer render_sky_destroy(&render_sky)
	support.arc_release(render_sky.sky)
	render_sky.sky = shared_sky(changed)
	start := start_time()
	duration := 100 * time.Millisecond
	parameters := mln_style.Transition_Parameters {
		now = start,
		transition = mln_style.Property_Transition{duration = duration},
	}
	defer mln_style.transition_parameters_destroy(&parameters)
	render_sky_transition(&render_sky, &parameters)
	testing.expect(t, render_sky_has_transition(&render_sky))

	blend_at :: proc(render_sky: ^Render_Sky, start: time.Tick, elapsed: time.Duration) -> f32 {
		evaluation := mln_style.property_evaluation_parameters_make(0.0)
		defer mln_style.property_evaluation_parameters_destroy(&evaluation)
		evaluation.now = time.tick_add(start, elapsed)
		render_sky_evaluate(render_sky, &evaluation)
		return mln_style.evaluated_uniform(&render_sky.evaluated.atmosphere_blend)
	}
	testkit.expect_ulps_eq(t, f32(0.4), blend_at(&render_sky, start, 0))
	halfway := blend_at(&render_sky, start, duration / 2)
	testing.expectf(t, 0.4 < halfway && halfway < 0.9, "%v", halfway)
	testkit.expect_ulps_eq(t, f32(0.9), blend_at(&render_sky, start, duration))
	testing.expect(t, !render_sky_has_transition(&render_sky))
}

// The style's light transitions and evaluates as its sky does.
@(test)
port__render__light__a_changed_light_transitions_over_the_duration :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared_light :: proc(intensity: f32) -> ^mln_style.Light {
		light := mln_style.Light{}
		light.properties.intensity.value = intensity
		return support.arc_create(light, mln_style.light_destroy)
	}
	render_light := render_light_make(shared_light(0.4))
	defer render_light_destroy(&render_light)
	testing.expect_value(t, mln_style.evaluated_uniform(&render_light.evaluated.intensity), 0)
	testing.expect(t, !render_light_has_transition(&render_light))
	testing.expect_value(t, render_light_dependencies(&render_light), mln_style.Dependencies{})
	support.arc_release(render_light.light)
	render_light.light = shared_light(0.9)
	start := start_time()
	transition := mln_style.Property_Transition {
		duration = 100 * time.Millisecond,
	}
	parameters := mln_style.Transition_Parameters {
		now        = start,
		transition = transition,
	}
	defer mln_style.transition_parameters_destroy(&parameters)
	render_light_transition(&render_light, &parameters)
	testing.expect(t, render_light_has_transition(&render_light))

	intensity_at :: proc(render_light: ^Render_Light, now: time.Tick) -> f32 {
		evaluation := mln_style.property_evaluation_parameters_make(0.0)
		defer mln_style.property_evaluation_parameters_destroy(&evaluation)
		evaluation.now = now
		render_light_evaluate(render_light, &evaluation)
		return mln_style.evaluated_uniform(&render_light.evaluated.intensity)
	}
	testkit.expect_ulps_eq(t, f32(0.4), intensity_at(&render_light, start))
	halfway := intensity_at(&render_light, time.tick_add(start, 50 * time.Millisecond))
	testing.expectf(t, 0.4 < halfway && halfway < 0.9, "%v", halfway)
	testkit.expect_ulps_eq(t, f32(0.9), intensity_at(&render_light, time.tick_add(start, 100 * time.Millisecond)))
	// The properties that the style leaves out have the spec's defaults.
	evaluated := &render_light.evaluated
	testing.expect_value(t, mln_style.evaluated_uniform(&evaluated.anchor), mln_style.Light_Anchor_Type.Viewport)
	testing.expect_value(t, mln_style.evaluated_uniform(&evaluated.color), mln_style.COLOR_WHITE)
}
