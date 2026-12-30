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

set_camera_control :: proc(app: ^App, id: string, value: Control_Value, map_: ^mln_engine.Map) {
	drop_requests(app_edit(app, {panel = Panel_Camera{}, id = id, value = value}, map_))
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
app__camera__tests__a_late_pose_edit_cannot_move_the_camera_after_switching_tabs :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	set_camera_control(app, "roll", 24.0, map_)
	assert_near(t, mln_engine.map_camera(map_).roll, 24.0)
	set_camera_control(app, "camera-tab", "limits", map_)
	set_camera_control(app, "roll", 5.0, map_)
	assert_near(t, mln_engine.map_camera(map_).roll, 24.0)
}

@(test)
app__camera__tests__camera_panel_tabs_configure_limits_and_per_axis_elasticity :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	options.scale_factor = 1.0
	fixture: App_Fixture
	app_fixture_init(t, &fixture, options)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	{
		settings := mln_engine.map_camera_settings(map_)
		defer mln_engine.camera_settings_destroy(&settings)
		app_sync_camera_settings(app, &settings)
	}

	// Pose tab starts active with pose sliders + globe pan.
	{
		snapshot := app_snapshot(app, context.temp_allocator)
		pose_ids := make([dynamic]string, context.temp_allocator)
		for control in snapshot.camera {
			append(&pose_ids, control.id)
		}
		expected := []string{"camera-tab", "pitch", "bearing", "roll", "fov", "globe-pan"}
		testing.expectf(t, slice.equal(pose_ids[:], expected), "expected %v, got %v", expected, pose_ids[:])
	}

	// Switch to Limits tab and configure zoom, pitch curve, and bearing lock threshold.
	set_camera_control(app, "camera-tab", "limits", map_)
	set_camera_control(app, "min-zoom", 3.0, map_)
	set_camera_control(app, "max-zoom", 14.0, map_)
	set_camera_control(app, "pitch-high", 70.0, map_)
	set_camera_control(app, "pitch-low-zoom", 4.0, map_)
	set_camera_control(app, "pitch-high-zoom", 12.0, map_)
	set_camera_control(app, "bearing-min-zoom", 7.5, map_)

	bounds := mln_engine.map_camera_settings(map_)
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
	set_camera_control(app, "camera-tab", "elastic", map_)
	set_camera_control(app, "elastic-overscroll", 180.0, map_)
	assert_near(t, elasticity(map_).pan.max_overscroll, 180.0)
	set_camera_control(app, "elastic-enabled", false, map_)
	testing.expect(t, !mln_engine.axis_elasticity_is_enabled(elasticity(map_).pan))
	testing.expect(t, mln_engine.axis_elasticity_is_enabled(elasticity(map_).zoom))
	testing.expect(t, mln_engine.axis_elasticity_is_enabled(elasticity(map_).pitch))
	testing.expect(t, mln_engine.axis_elasticity_is_enabled(elasticity(map_).bearing))

	set_camera_control(app, "elastic-axis", "zoom", map_)
	set_camera_control(app, "elastic-enabled", false, map_)
	testing.expect(t, !mln_engine.axis_elasticity_is_enabled(elasticity(map_).zoom))

	set_camera_control(app, "elastic-axis", "pitch", map_)
	set_camera_control(app, "elastic-overscroll", 18.0, map_)
	set_camera_control(app, "elastic-damping", 0.6, map_)
	set_camera_control(app, "elastic-response", 440.0, map_)
	pitch_el := elasticity(map_).pitch
	assert_near(t, pitch_el.max_overscroll, 18.0)
	assert_near(t, pitch_el.damping_ratio, 0.6)
	testing.expect_value(t, pitch_el.response / time.Millisecond, 440)
	// Bearing remained at default.
	assert_near(t, elasticity(map_).bearing.max_overscroll, 15.0)

	// Re-enabling pan and zoom restores their previous overscroll values.
	set_camera_control(app, "elastic-axis", "pan", map_)
	set_camera_control(app, "elastic-enabled", true, map_)
	assert_near(t, elasticity(map_).pan.max_overscroll, 180.0)
	set_camera_control(app, "elastic-axis", "zoom", map_)
	set_camera_control(app, "elastic-enabled", true, map_)
	assert_near(t, elasticity(map_).zoom.max_overscroll, 0.75)

	// Switch to Detents tab: tune bearing, toggle off and back on to verify
	// tuned parameters are restored, and enable zoom detent independently.
	set_camera_control(app, "camera-tab", "detents", map_)
	set_camera_control(app, "detent-width", 18.0, map_)
	assert_near(t, detents(map_).bearing.width, 18.0)
	set_camera_control(app, "detent-enabled", false, map_)
	testing.expect_value(t, detents(map_), mln_engine.CAMERA_DETENTS_NONE)
	set_camera_control(app, "detent-enabled", true, map_)
	assert_near(t, detents(map_).bearing.width, 18.0)
	set_camera_control(app, "detent-axis", "zoom", map_)
	set_camera_control(app, "detent-enabled", true, map_)
	detents_ := detents(map_)
	testing.expect(
		t,
		mln_engine.detent_is_enabled(&detents_.zoom) &&
		mln_engine.detent_is_enabled(&detents_.bearing) &&
		!mln_engine.detent_is_enabled(&detents_.pitch),
	)
}

@(test)
port__app__camera__free_bearing_turns_the_globe_freely :: proc(t: ^testing.T) {
	testkit.begin(t)
	free := free_bearing_options(true)
	testing.expect_value(t, free.globe_pan_mode, mln_engine.Globe_Pan_Mode.Trackball)
	_, is_free := free.bearing.?.(mln_engine.Bearing_Limit_Free)
	testing.expect(t, is_free)
	fixed := free_bearing_options(false)
	testing.expect_value(t, fixed.globe_pan_mode, mln_engine.Globe_Pan_Mode.Turntable)
	_, is_free = fixed.bearing.?.(mln_engine.Bearing_Limit_Free)
	testing.expect(t, !is_free)
	testing.expect_value(t, fixed.max_pitch, nil)
}
