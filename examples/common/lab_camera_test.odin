#+test
#+private file
package mln_examples_common

import "core:slice"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import "mln:support/testkit"

assert_near :: proc(t: ^testing.T, actual, expected: f64, loc := #caller_location) {
	testing.expectf(t, abs(actual - expected) < 1e-6, "expected %v, got %v", expected, actual, loc = loc)
}

set_camera_control :: proc(lab: ^Lab, id: string, value: Control_Value, map_: ^mln_engine.Map) {
	effects := lab_set_camera_control(lab, id, value, map_)
	lab_effects_destroy(&effects)
}

elasticity :: proc(map_: ^mln_engine.Map) -> mln_engine.Camera_Elasticity {
	settings := mln_engine.map_camera_settings(map_)
	defer mln_engine.camera_settings_destroy(&settings)
	return settings.elasticity
}

detents :: proc(map_: ^mln_engine.Map) -> mln_engine.Camera_Detents {
	settings := mln_engine.map_camera_settings(map_)
	defer mln_engine.camera_settings_destroy(&settings)
	return settings.detents
}

@(test)
lab__camera__tests__camera_panel_tabs_configure_limits_and_per_axis_elasticity :: proc(t: ^testing.T) {
	testkit.begin(t)
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	if context_err != nil {
		testing.fail_now(t, context_err.message)
	}
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	options.scale_factor = 1.0
	map_, map_err := mln_engine.context_create_map(&context_, options)
	defer mln_engine.map_destroy(&map_)
	if map_err != nil {
		testing.fail_now(t, map_err.message)
	}
	lab := lab_make()
	defer lab_destroy(&lab)
	{
		settings := mln_engine.map_camera_settings(&map_)
		defer mln_engine.camera_settings_destroy(&settings)
		lab_sync_camera_settings(&lab, &settings)
	}

	// Pose tab starts active with pose sliders + globe pan.
	{
		snapshot := lab_snapshot(&lab, context.temp_allocator)
		pose_ids := make([dynamic]string, context.temp_allocator)
		for control in snapshot.camera {
			append(&pose_ids, control.id)
		}
		expected := []string{"camera-tab", "pitch", "bearing", "roll", "fov", "globe-pan"}
		testing.expectf(t, slice.equal(pose_ids[:], expected), "expected %v, got %v", expected, pose_ids[:])
	}

	// Switch to Limits tab and configure zoom, pitch curve, and bearing lock threshold.
	set_camera_control(&lab, "camera-tab", "limits", &map_)
	set_camera_control(&lab, "min-zoom", 3.0, &map_)
	set_camera_control(&lab, "max-zoom", 14.0, &map_)
	set_camera_control(&lab, "pitch-high", 70.0, &map_)
	set_camera_control(&lab, "pitch-low-zoom", 4.0, &map_)
	set_camera_control(&lab, "pitch-high-zoom", 12.0, &map_)
	set_camera_control(&lab, "bearing-min-zoom", 7.5, &map_)

	bounds := mln_engine.map_camera_settings(&map_)
	defer mln_engine.camera_settings_destroy(&bounds)
	assert_near(t, bounds.min_zoom, 3.0)
	assert_near(t, bounds.max_zoom, 14.0)
	curve, is_curve := bounds.max_pitch.(mln_engine.Pitch_Limit_Curve)
	testing.expectf(t, is_curve, "expected curved pitch limit, got %v", bounds.max_pitch)
	if !is_curve {
		return
	}
	assert_near(t, curve.low_zoom, 4.0)
	assert_near(t, curve.high_zoom, 12.0)
	assert_near(t, curve.high_pitch, 70.0)
	testing.expect_value(
		t,
		bounds.bearing,
		mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Locked_Below{min_zoom = 7.5, bearing = 0.0}),
	)

	// Switch to Elastic tab: disable pan independently, tune pan & pitch
	// springs, verify bearing stays untouched, and re-enabling pan restores
	// its prior overscroll.
	set_camera_control(&lab, "camera-tab", "elastic", &map_)
	set_camera_control(&lab, "elastic-overscroll", 180.0, &map_)
	assert_near(t, elasticity(&map_).pan.max_overscroll, 180.0)
	set_camera_control(&lab, "elastic-enabled", false, &map_)
	testing.expect(t, !mln_engine.axis_elasticity_is_enabled(elasticity(&map_).pan))
	testing.expect(t, mln_engine.axis_elasticity_is_enabled(elasticity(&map_).zoom))
	testing.expect(t, mln_engine.axis_elasticity_is_enabled(elasticity(&map_).pitch))
	testing.expect(t, mln_engine.axis_elasticity_is_enabled(elasticity(&map_).bearing))

	set_camera_control(&lab, "elastic-axis", "zoom", &map_)
	set_camera_control(&lab, "elastic-enabled", false, &map_)
	testing.expect(t, !mln_engine.axis_elasticity_is_enabled(elasticity(&map_).zoom))

	set_camera_control(&lab, "elastic-axis", "pitch", &map_)
	set_camera_control(&lab, "elastic-overscroll", 18.0, &map_)
	set_camera_control(&lab, "elastic-damping", 0.6, &map_)
	set_camera_control(&lab, "elastic-response", 440.0, &map_)
	pitch_el := elasticity(&map_).pitch
	assert_near(t, pitch_el.max_overscroll, 18.0)
	assert_near(t, pitch_el.damping_ratio, 0.6)
	testing.expect_value(t, pitch_el.response / time.Millisecond, 440)
	// Bearing remained at default.
	assert_near(t, elasticity(&map_).bearing.max_overscroll, 15.0)

	// Re-enabling pan and zoom restores their previous overscroll values.
	set_camera_control(&lab, "elastic-axis", "pan", &map_)
	set_camera_control(&lab, "elastic-enabled", true, &map_)
	assert_near(t, elasticity(&map_).pan.max_overscroll, 180.0)
	set_camera_control(&lab, "elastic-axis", "zoom", &map_)
	set_camera_control(&lab, "elastic-enabled", true, &map_)
	assert_near(t, elasticity(&map_).zoom.max_overscroll, 0.75)

	// Switch to Detents tab: tune bearing, toggle off and back on to verify
	// tuned parameters are restored, and enable zoom detent independently.
	set_camera_control(&lab, "camera-tab", "detents", &map_)
	set_camera_control(&lab, "detent-width", 18.0, &map_)
	assert_near(t, detents(&map_).bearing.width, 18.0)
	set_camera_control(&lab, "detent-enabled", false, &map_)
	testing.expect_value(t, detents(&map_), mln_engine.CAMERA_DETENTS_NONE)
	set_camera_control(&lab, "detent-enabled", true, &map_)
	assert_near(t, detents(&map_).bearing.width, 18.0)
	set_camera_control(&lab, "detent-axis", "zoom", &map_)
	set_camera_control(&lab, "detent-enabled", true, &map_)
	detents_ := detents(&map_)
	testing.expect(
		t,
		mln_engine.detent_is_enabled(&detents_.zoom) &&
		mln_engine.detent_is_enabled(&detents_.bearing) &&
		!mln_engine.detent_is_enabled(&detents_.pitch),
	)
}
