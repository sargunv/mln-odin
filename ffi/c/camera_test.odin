#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

options :: proc(fields: mln_camera_option_fields) -> mln_camera_options {
	return mln_camera_options {
		size = size_of(mln_camera_options),
		fields = fields,
		center = {latitude = 10.0, longitude = 20.0},
		center_altitude = 0.0,
		focus = {x = 0.25, y = 0.75},
		anchor = {x = 0.0, y = 0.0},
		zoom = 3.0,
		bearing = 0.0,
		pitch = 0.0,
		roll = 0.0,
		field_of_view = math.nan_f64(),
	}
}

@(test)
camera__tests__camera_options_set_only_their_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The error of the options, in temp memory; nil: Ok.
	check :: proc(options_: mln_camera_options) -> Error {
		options_ := options_
		_, err := camera_options(&options_)
		return err
	}
	set := options({.CENTER, .ZOOM})
	camera, err := camera_options(&set)
	testing.expect(t, err == nil, "the options are valid")
	center, has_center := camera.center.?
	testing.expect(t, has_center)
	testing.expect_value(t, center.lon, 20.0)
	testing.expect_value(t, camera.zoom, Maybe(f64)(3.0))
	testing.expect(t, camera.focus == nil)
	testing.expect(t, camera.fov == nil)

	error := check(options({.FOV}))
	if testing.expect(t, error != nil) {
		testing.expect_value(t, error.message, "enabled camera numeric fields must be finite")
	}
	past_the_edge := options({.FOCUS})
	past_the_edge.focus.y = 1.5
	error = check(past_the_edge)
	if testing.expect(t, error != nil) {
		testing.expect_value(t, error.message, "camera focus must be within 0 and 1")
	}
	past_the_edge.focus = {
		x = math.nan_f64(),
		y = 0.5,
	}
	testing.expect(t, check(past_the_edge) != nil)
	error = check(options(transmute(mln_camera_option_fields)u32(1 << 9)))
	if testing.expect(t, error != nil) {
		testing.expect(t, strings.contains(error.message, "unknown bits"), error.message)
	}
	past_the_pole := options({.CENTER})
	past_the_pole.center.latitude = 91.0
	testing.expect(t, check(past_the_pole) != nil)
}

@(test)
camera__tests__camera_options_round_trip_their_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	sent := options({.CENTER, .ZOOM, .FOCUS})
	camera, err := camera_options(&sent)
	testing.expect(t, err == nil, "the options are valid")
	returned := from_camera_options(&camera)
	testing.expect_value(t, returned.fields, sent.fields)
	testing.expect_value(t, returned.center.longitude, 20.0)
	testing.expect_value(t, returned.zoom, 3.0)
	testing.expect_value(t, returned.focus.x, 0.25)
	testing.expect_value(t, returned.focus.y, 0.75)
	defaults: mln_engine.Camera_Options
	testing.expect_value(t, from_camera_options(&defaults).fields, mln_camera_option_fields{})
}

animation :: proc(fields: mln_animation_option_fields) -> mln_animation_options {
	return mln_animation_options{fields = fields}
}

@(test)
camera__tests__animations_check_the_members_they_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The error of the options, in temp memory; nil: Ok.
	check :: proc(options_: ^mln_animation_options) -> Error {
		value, err := animation_make(options_)
		animation_destroy(&value)
		return err
	}
	unread := animation({})
	unread.duration_ms = math.nan_f64()
	unread.velocity = -1.0
	testing.expect(t, check(&unread) == nil)
	Case :: struct {
		fields:   mln_animation_option_fields,
		edit:     proc(a: ^mln_animation_options),
		expected: string,
	}
	cases := [6]Case {
		{{.DURATION}, proc(a: ^mln_animation_options) {a.duration_ms = 1e300}, "native duration range"},
		{{.MAX_DURATION}, proc(a: ^mln_animation_options) {a.max_duration_ms = -1.0}, "native duration range"},
		{{.VELOCITY}, proc(a: ^mln_animation_options) {a.velocity = 0.0}, "positive and finite"},
		{{.MIN_ZOOM}, proc(a: ^mln_animation_options) {a.min_zoom = math.INF_F64}, "min_zoom must be finite"},
		{{.EASING}, proc(a: ^mln_animation_options) {a.easing.x1 = 1.5}, "within [0, 1]"},
		{transmute(mln_animation_option_fields)u32(1 << 31), proc(_: ^mln_animation_options) {}, "unknown bits"},
	}
	for c_ in cases {
		options_ := animation(c_.fields)
		c_.edit(&options_)
		error := check(&options_)
		if !testing.expectf(t, error != nil, "the options are accepted: %s", c_.expected) {
			continue
		}
		testing.expect(t, strings.contains(error.message, c_.expected), error.message)
	}
	retaining := animation({})
	retaining.end_handler.release_user_data = log_release
	error := check(&retaining)
	if testing.expect(t, error != nil) {
		testing.expect(t, strings.contains(error.message, "must not retain user data"), error.message)
	}
}

@(test)
camera__tests__an_end_handler_ends_once_and_cancels_an_unended_command :: proc(t: ^testing.T) {
	testkit.begin(t)
	record :: proc "c" (user_data: rawptr, end: ^mln_camera_transition_end) {
		context = library_context()
		// The log's pointer, and the end that the handler lends.
		log_record(User_Data(user_data), '0' + rune(end.outcome))
	}
	log_ := log_make()
	defer log_destroy(&log_)
	make_handler :: proc(t: ^testing.T, log_: ^Log, token: rune) -> (handler: End_Handler, ok: bool) {
		descriptor := mln_camera_transition_handler {
			callback          = record,
			user_data         = log_pointer(log_, token),
			release_user_data = log_release,
			queue             = NULL,
		}
		value, err := end_handler_make(&descriptor)
		testing.expect(t, err == nil, "the handler is valid") or_return
		handler, ok = value.?
		testing.expect(t, ok, "the handler has a callback")
		return handler, ok
	}

	ended, ended_ok := make_handler(t, &log_, 'e')
	if !ended_ok {
		return
	}
	ownership_accept(&ended.ownership)
	end := mln_engine.Transition_End {
		outcome = .Replaced,
	}
	end_handler_end(&ended, &end)
	end = {}
	end_handler_end(&ended, &end)
	end_handler_destroy(&ended)
	testing.expect_value(t, log_take(&log_), "e3er")

	dropped, dropped_ok := make_handler(t, &log_, 'd')
	if !dropped_ok {
		return
	}
	ownership_accept(&dropped.ownership)
	end_handler_destroy(&dropped)
	testing.expect_value(t, log_take(&log_), "d1dr")

	refused, refused_ok := make_handler(t, &log_, 'x')
	if !refused_ok {
		return
	}
	claim := end_handler_claim(&refused)
	claim_destroy(&claim)
	end_handler_destroy(&refused)
	testing.expect_value(t, log_take(&log_), "")
}

@(test)
camera__tests__a_fit_area_needs_a_known_kind_and_a_coordinate :: proc(t: ^testing.T) {
	testkit.begin(t)
	area :: proc(kind: mln_camera_fit_area_kind) -> mln_camera_fit_area {
		return mln_camera_fit_area{size = size_of(mln_camera_fit_area), kind = kind}
	}
	empty_geometry := `{"type":"MultiPoint","coordinates":[]}`
	geometry := area(.GEOMETRY_JSON)
	geometry.data.geometry_json = {
		data = raw_data(empty_geometry),
		size = uint(len(empty_geometry)),
	}
	Case :: struct {
		area:     mln_camera_fit_area,
		expected: string,
	}
	cases := [?]Case {
		{area(mln_camera_fit_area_kind(0)), "kind 0 is invalid"},
		{area(.COORDINATES), "coordinate_count must be greater than 0"},
		{geometry, "at least one coordinate"},
	}
	for &c_ in cases {
		// A local area whose views name constant bytes.
		value, err := fit_area(&c_.area)
		mln_engine.camera_fit_area_destroy(&value)
		if !testing.expectf(t, err != nil, "the area is accepted: %s", c_.expected) {
			continue
		}
		testing.expect(t, strings.contains(err.message, c_.expected), err.message)
	}
}

fit :: proc(fields: mln_camera_fit_option_fields) -> mln_camera_fit_options {
	return mln_camera_fit_options {
		size = size_of(mln_camera_fit_options),
		fields = fields,
		focus = {x = 0.5, y = 0.75},
		center = {latitude = 10.0, longitude = 20.0},
	}
}

@(test)
camera__tests__fit_options_read_their_focus_and_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := fit({.FOCUS, .CENTER})
	read, err := fit_fields(&set)
	testing.expect(t, err == nil, "the options are valid")
	testing.expect_value(t, read.focus, Maybe(mln_engine.Focus)(mln_engine.Focus{0.5, 0.75}))
	center, center_err := mln_style.lat_lng_make(10.0, 20.0)
	testing.expect(t, center_err == nil)
	testing.expect_value(t, read.center, Maybe(mln_style.Lat_Lng)(center))

	unread := fit({})
	unread.focus.x = -1.0
	unread.center.latitude = 91.0
	read, err = fit_fields(&unread)
	testing.expect(t, err == nil, "the unread members are not checked")
	testing.expect_value(t, read, mln_engine.Camera_Fit_Options{})

	past_the_edge := fit({.FOCUS})
	past_the_edge.focus.x = -0.25
	_, err = fit_fields(&past_the_edge)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.message, "camera fit focus must be within 0 and 1")
	}
	past_the_pole := fit({.CENTER})
	past_the_pole.center.latitude = 91.0
	_, err = fit_fields(&past_the_pole)
	if testing.expect(t, err != nil) {
		testing.expect(t, strings.has_prefix(err.message, "latitude"), err.message)
	}
}

@(test)
camera__tests__bounds_options_keep_unbounded_apart_from_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	options_: mln_map_options
	// The caller frees the settings.
	bounds :: proc(options_: ^mln_map_options) -> (value: mln_engine.Camera_Settings_Options, err: Error) {
		fields := check_fields(options_.fields, transmute(mln_map_option_fields)max(u32), "fields") or_return
		return camera_settings_options(fields, options_)
	}
	options_.fields = {.UNBOUNDED}
	{
		settings, err := bounds(&options_)
		defer mln_engine.camera_settings_options_destroy(&settings)
		testing.expect(t, err == nil, "the options are valid")
		testing.expect_value(t, settings.bounds, Maybe(mln_style.Lat_Lng_Bounds)(mln_style.LAT_LNG_BOUNDS_INFINITE))
	}
	options_.fields += {.BOUNDS}
	{
		settings, err := bounds(&options_)
		defer mln_engine.camera_settings_options_destroy(&settings)
		if testing.expect(t, err != nil) {
			testing.expect(t, strings.contains(err.message, "mutually exclusive"), err.message)
		}
	}
	options_.fields = {.MIN_PITCH, .MAX_PITCH}
	options_.min_pitch = 30.0
	{
		settings, err := bounds(&options_)
		defer mln_engine.camera_settings_options_destroy(&settings)
		if testing.expect(t, err != nil) {
			testing.expect(t, strings.has_prefix(err.message, "min_pitch"), err.message)
		}
	}
}

// The message of a refused call, or "" when it was accepted.
refusal :: proc(err: Error) -> string {
	return "" if err == nil else err.message
}

// Map options with every camera setting but `UNBOUNDED`, each member with a
// value of its own.
every_camera_setting :: proc() -> mln_map_options {
	raw := sized(mln_map_options)
	raw.fields = {
		.BOUNDS,
		.CONSTRAIN_MODE,
		.MIN_ZOOM,
		.MAX_ZOOM,
		.MIN_PITCH,
		.MAX_PITCH,
		.BEARING_LIMIT,
		.GLOBE_PAN_MODE,
		.ELASTICITY,
		.DETENTS,
		.NOTCHES,
		.MOMENTUM,
		.BOUNDS_ANIMATION,
	}
	raw.bounds = {
		southwest = {latitude = -10.0, longitude = -20.0},
		northeast = {latitude = 30.0, longitude = 40.0},
	}
	raw.constrain_mode = .SCREEN
	raw.min_zoom = 1.5
	raw.max_zoom = 18.5
	raw.min_pitch = 5.0
	raw.max_pitch.kind = .CURVE
	raw.max_pitch.data.curve = {
		low_zoom = 10.0,
		high_zoom = 14.0,
		low_pitch = 45.0,
		high_pitch = 70.0,
		curve = {x1 = 0.25, y1 = 0.5, x2 = 0.75, y2 = 1.5},
	}
	raw.bearing_limit.kind = .LOCKED_BELOW
	raw.bearing_limit.data.locked_below = {
		min_zoom = 6.0,
		bearing  = 12.0,
	}
	raw.globe_pan_mode = .TRACKBALL
	raw.elasticity = {
		zoom = {max_overscroll = 1.0, resistance = 0.125, response_ms = 101, damping_ratio = 0.5},
		pitch = {max_overscroll = 2.0, resistance = 0.25, response_ms = 102, damping_ratio = 0.625},
		bearing = {max_overscroll = 3.0, resistance = 0.375, response_ms = 103, damping_ratio = 0.75},
		// Without an overscroll, the other members may be zero.
		pan = {max_overscroll = 0.0, resistance = 0.0, response_ms = 0, damping_ratio = 0.0},
	}
	raw.detents = {
		zoom = {
			spacing = 1.0,
			offset = -0.25,
			width = 0.125,
			strength = 0.5,
			snap_tolerance = 0.375,
			snap_duration_ms = 250.0,
		},
		bearing = {
			spacing = 90.0,
			offset = 4.0,
			width = 5.0,
			strength = 0.625,
			snap_tolerance = 7.0,
			snap_duration_ms = 500.0,
		},
		pitch = {
			spacing = 30.0,
			offset = 1.0,
			width = 2.0,
			strength = 0.75,
			snap_tolerance = 3.0,
			snap_duration_ms = 0.0,
		},
	}
	raw.notches.zoom.notch_count = 2
	raw.notches.zoom.notches[0] = {
		spacing = 1.0,
		offset  = 0.5,
		kind    = 11,
	}
	raw.notches.zoom.notches[1] = {
		spacing = 2.0,
		offset  = -0.5,
		kind    = 12,
	}
	raw.notches.bearing.notch_count = 1
	raw.notches.bearing.notches[0] = {
		spacing = 45.0,
		offset  = 3.0,
		kind    = 13,
	}
	// Past the count, nothing is read.
	raw.notches.bearing.notches[1].spacing = -1.0
	raw.momentum.pan.model = .FRICTION
	raw.momentum.pan.data.friction = {
		half_life_ms = 250.0,
		stop_speed   = 10.0,
	}
	raw.momentum.pan.min_speed = 50.0
	raw.momentum.pan.max_speed = 5000.0
	raw.momentum.pan.max_distance = math.INF_F64
	raw.momentum.bearing.model = .CURVE
	raw.momentum.bearing.data.curve = {
		reference_speed = 90.0,
		duration_ms = 750.0,
		duration_exponent = -0.5,
		easing = {x1 = 0.125, y1 = 0.25, x2 = 0.375, y2 = 0.5},
	}
	raw.momentum.bearing.min_speed = 1.0
	raw.momentum.bearing.max_speed = 720.0
	raw.momentum.bearing.max_distance = 180.0
	raw.bounds_animation.fields = {.DURATION, .TRANSITION_ID}
	raw.bounds_animation.duration_ms = 125.0
	raw.bounds_animation.transition_id = 9
	return raw
}

// Each camera setting reaches its member of the engine's settings, and comes
// back from it as the caller sent it.
@(test)
port__camera__settings_keep_their_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw := every_camera_setting()
	settings, err := map_settings(&raw)
	defer mln_engine.map_map_settings_destroy(&settings.map_)
	if !testing.expect(t, err == nil, refusal(err)) {
		return
	}
	camera := &settings.map_.camera

	bounds, bounded := camera.bounds.?
	testing.expect(t, bounded)
	testing.expect_value(t, from_lat_lng_bounds(bounds), raw.bounds)
	testing.expect_value(t, camera.min_zoom, Maybe(f64)(1.5))
	testing.expect_value(t, camera.max_zoom, Maybe(f64)(18.5))
	testing.expect_value(t, camera.min_pitch, Maybe(f64)(5.0))
	testing.expect_value(t, camera.constrain_mode, Maybe(mln_engine.Constrain_Mode)(.Screen))
	testing.expect_value(t, camera.globe_pan_mode, Maybe(mln_engine.Globe_Pan_Mode)(.Trackball))

	limit, _ := camera.max_pitch.?
	curve, curved := limit.(mln_engine.Pitch_Limit_Curve)
	testing.expect(t, curved)
	testing.expect_value(t, curve.low_zoom, 10.0)
	testing.expect_value(t, curve.high_zoom, 14.0)
	testing.expect_value(t, curve.low_pitch, 45.0)
	testing.expect_value(t, curve.high_pitch, 70.0)
	returned_pitch := from_pitch_limit(limit)
	testing.expect_value(t, returned_pitch.kind, mln_pitch_limit_kind.CURVE)
	testing.expect_value(t, returned_pitch.data.curve, raw.max_pitch.data.curve)

	bearing, _ := camera.bearing.?
	testing.expect_value(
		t,
		bearing,
		mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Locked_Below{min_zoom = 6.0, bearing = 12.0}),
	)
	returned_bearing := from_bearing_limit(bearing)
	testing.expect_value(t, returned_bearing.kind, mln_bearing_limit_kind.LOCKED_BELOW)
	testing.expect_value(t, returned_bearing.data.locked_below, raw.bearing_limit.data.locked_below)

	elasticity, _ := camera.elasticity.?
	testing.expect_value(
		t,
		elasticity.pitch,
		mln_engine.Axis_Elasticity {
			max_overscroll = 2.0,
			resistance = 0.25,
			response = 102 * time.Millisecond,
			damping_ratio = 0.625,
		},
	)
	testing.expect_value(t, elasticity.pan, mln_engine.Axis_Elasticity{})
	testing.expect_value(t, from_camera_elasticity(elasticity), raw.elasticity)

	detents, _ := camera.detents.?
	testing.expect_value(
		t,
		detents.bearing,
		mln_engine.Detent {
			spacing = 90.0,
			offset = 4.0,
			width = 5.0,
			strength = 0.625,
			snap_tolerance = 7.0,
			snap_duration = 500 * time.Millisecond,
		},
	)
	testing.expect_value(t, from_camera_detents(detents), raw.detents)

	notches := &camera.notches.?
	if testing.expect_value(t, len(notches.zoom), 2) {
		testing.expect_value(t, notches.zoom[0], mln_engine.Notch{spacing = 1.0, offset = 0.5, kind = 11})
		testing.expect_value(t, notches.zoom[1], mln_engine.Notch{spacing = 2.0, offset = -0.5, kind = 12})
	}
	expected_notches := raw.notches
	expected_notches.bearing.notches[1] = {}
	testing.expect_value(t, from_camera_notches(notches), expected_notches)

	momentum, _ := camera.momentum.?
	testing.expect_value(
		t,
		momentum.pan,
		Maybe(mln_engine.Momentum_Decay)(
		mln_engine.Momentum_Decay {
			model = mln_engine.Momentum_Decay_Model_Friction{half_life = 250 * time.Millisecond, stop_speed = 10.0},
			min_speed = 50.0,
			max_speed = 5000.0,
			max_distance = math.INF_F64,
		},
		),
	)
	testing.expect_value(
		t,
		momentum.bearing,
		Maybe(mln_engine.Momentum_Decay)(
		mln_engine.Momentum_Decay {
			model = mln_engine.Momentum_Decay_Model_Curve {
				reference_speed = 90.0,
				duration = 750 * time.Millisecond,
				exponent = -0.5,
				easing = {x1 = 0.125, y1 = 0.25, x2 = 0.375, y2 = 0.5},
			},
			min_speed = 1.0,
			max_speed = 720.0,
			max_distance = 180.0,
		},
		),
	)
	testing.expect(t, momentum.zoom == nil && momentum.pitch == nil, "the axes without a model don't glide")
	returned_momentum := from_camera_momentum(&momentum)
	testing.expect_value(t, returned_momentum.pan.model, mln_momentum_model.FRICTION)
	testing.expect_value(t, returned_momentum.pan.data.friction, raw.momentum.pan.data.friction)
	testing.expect_value(t, returned_momentum.pan.min_speed, 50.0)
	testing.expect_value(t, returned_momentum.pan.max_speed, 5000.0)
	testing.expect_value(t, returned_momentum.pan.max_distance, math.INF_F64)
	testing.expect_value(t, returned_momentum.zoom.model, mln_momentum_model.NONE)
	testing.expect_value(t, returned_momentum.bearing.model, mln_momentum_model.CURVE)
	testing.expect_value(t, returned_momentum.bearing.data.curve, raw.momentum.bearing.data.curve)
	testing.expect_value(t, returned_momentum.pitch.model, mln_momentum_model.NONE)

	animated, _ := camera.animation.?
	testing.expect_value(t, animated.duration, Maybe(time.Duration)(125 * time.Millisecond))
	testing.expect_value(t, animated.transition_id, Maybe(u64)(9))
	testing.expect(t, animated.velocity == nil && animated.max_duration == nil && animated.easing == nil)
}

// The kinds and modes that `port__camera__settings_keep_their_members` leaves.
@(test)
port__camera__each_limit_and_mode_keeps_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch, pitch_err := pitch_limit({kind = .FIXED, data = {fixed = 55.0}})
	testing.expect(t, pitch_err == nil)
	testing.expect_value(t, pitch, mln_engine.Pitch_Limit(f64(55.0)))
	returned_pitch := from_pitch_limit(pitch)
	testing.expect_value(t, returned_pitch.kind, mln_pitch_limit_kind.FIXED)
	testing.expect_value(t, returned_pitch.data.fixed, 55.0)

	locked, locked_err := bearing_limit({kind = .LOCKED, data = {locked = -30.0}})
	testing.expect(t, locked_err == nil)
	testing.expect_value(t, locked, mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Locked{bearing = -30.0}))
	returned_locked := from_bearing_limit(locked)
	testing.expect_value(t, returned_locked.kind, mln_bearing_limit_kind.LOCKED)
	testing.expect_value(t, returned_locked.data.locked, -30.0)
	free_, free_err := bearing_limit({kind = .FREE, data = {locked = math.nan_f64()}})
	testing.expect(t, free_err == nil)
	testing.expect_value(t, from_bearing_limit(free_).kind, mln_bearing_limit_kind.FREE)

	for mode in mln_constrain_mode {
		raw := sized(mln_map_options)
		raw.fields = {.CONSTRAIN_MODE}
		raw.constrain_mode = mode
		settings, err := map_settings(&raw)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expect(t, err == nil, refusal(err))
		read, set := settings.map_.camera.constrain_mode.?
		testing.expect(t, set)
		testing.expect_value(t, from_constrain_mode(read), mode)
	}
	testing.expect_value(t, from_constrain_mode(.Height_Only), mln_constrain_mode.HEIGHT_ONLY)
	testing.expect_value(t, from_constrain_mode(.Width_And_Height), mln_constrain_mode.WIDTH_AND_HEIGHT)
	for mode in mln_globe_pan_mode {
		raw := sized(mln_map_options)
		raw.fields = {.GLOBE_PAN_MODE}
		raw.globe_pan_mode = mode
		settings, err := map_settings(&raw)
		defer mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expect(t, err == nil, refusal(err))
		read, set := settings.map_.camera.globe_pan_mode.?
		testing.expect(t, set)
		testing.expect_value(t, from_globe_pan_mode(read), mode)
	}
	testing.expect_value(t, from_globe_pan_mode(.Turntable), mln_globe_pan_mode.TURNTABLE)
}

// Each viewport and tile setting reaches its member of the engine's settings.
@(test)
port__camera__viewport_and_tile_settings_keep_their_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw := sized(mln_map_options)
	raw.fields = {
		.PADDING,
		.NORTH_ORIENTATION,
		.FRUSTUM_OFFSET,
		.CENTER_CLAMPED_TO_GROUND,
		.CAMERA_PROJECTION,
		.PREFETCH_ZOOM_DELTA,
		.LOD_ZOOM_TOLERANCE,
		.LOD_ZOOM_SHIFT,
	}
	raw.padding = {
		top    = 1.0,
		left   = 2.0,
		bottom = 3.0,
		right  = 4.0,
	}
	// Without its bit, the padding keeps the center.
	raw.padding_keep = .PICTURE
	raw.north_orientation = .LEFT
	raw.frustum_offset = {
		top    = 5.0,
		left   = 6.0,
		bottom = 7.0,
		right  = 8.0,
	}
	raw.camera_projection.kind = .OBLIQUE
	raw.camera_projection.data.oblique.height_offset = {
		x = 0.25,
		y = -1.0,
	}
	raw.prefetch_zoom_delta = 255
	raw.lod_zoom_tolerance = 0.0
	raw.lod_zoom_shift = -1.5
	settings, err := map_settings(&raw)
	defer mln_engine.map_map_settings_destroy(&settings.map_)
	testing.expect(t, err == nil, refusal(err))
	viewport := settings.map_.viewport
	testing.expect_value(
		t,
		viewport.padding,
		Maybe(mln_engine.Edge_Insets)(mln_engine.Edge_Insets{top = 1.0, left = 2.0, bottom = 3.0, right = 4.0}),
	)
	testing.expect_value(t, viewport.padding_keep, mln_engine.Padding_Keep.Center)
	testing.expect_value(
		t,
		viewport.frustum_offset,
		Maybe(mln_engine.Edge_Insets)(mln_engine.Edge_Insets{top = 5.0, left = 6.0, bottom = 7.0, right = 8.0}),
	)
	testing.expect_value(t, viewport.center_clamped_to_ground, Maybe(bool)(false))
	projection, projected := viewport.camera_projection.?
	testing.expect(t, projected)
	testing.expect_value(t, projection, mln_engine.camera_projection_oblique(0.25, -1.0))
	returned := from_camera_projection(projection)
	testing.expect_value(t, returned.kind, mln_camera_projection_kind.OBLIQUE)
	testing.expect_value(t, returned.data.oblique, raw.camera_projection.data.oblique)
	testing.expect_value(
		t,
		settings.map_.tiles,
		mln_engine.Tile_Options {
			prefetch_zoom_delta = u8(255),
			lod_zoom_tolerance = f64(0.0),
			lod_zoom_shift = f64(-1.5),
		},
	)

	Orientation :: struct {
		raw:      mln_north_orientation,
		expected: mln_engine.North_Orientation,
	}
	for c_ in ([?]Orientation{{.UP, .Upwards}, {.RIGHT, .Rightwards}, {.DOWN, .Downwards}, {.LEFT, .Leftwards}}) {
		raw.north_orientation = c_.raw
		turned, turned_err := map_settings(&raw)
		defer mln_engine.map_map_settings_destroy(&turned.map_)
		testing.expect(t, turned_err == nil, refusal(turned_err))
		testing.expect_value(
			t,
			turned.map_.viewport.north_orientation,
			Maybe(mln_engine.North_Orientation)(c_.expected),
		)
	}
}

// Each check of the camera, viewport and tile settings names what it refuses.
@(test)
port__camera__settings_name_what_they_refuse :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		edit:    proc(o: ^mln_map_options),
		message: string,
	}
	DETENT :: "a detent needs positive spacing, finite offset, non-negative width and snap tolerance, and strength in [0, 1]"
	DECAY :: "a momentum decay needs positive speeds, distances and durations, a minimum speed that isn't negative, and a curve within [0, 1] that starts rising"
	cases := [?]Case {
		{proc(o: ^mln_map_options) {}, ""},
		{proc(o: ^mln_map_options) {o.constrain_mode = mln_constrain_mode(9)}, "constrain_mode is invalid"},
		{proc(o: ^mln_map_options) {o.globe_pan_mode = mln_globe_pan_mode(9)}, "globe_pan_mode is invalid"},
		{proc(o: ^mln_map_options) {o.min_zoom = math.nan_f64()}, "bound numeric fields must be finite"},
		{proc(o: ^mln_map_options) {o.max_zoom = math.INF_F64}, "bound numeric fields must be finite"},
		{proc(o: ^mln_map_options) {o.min_pitch = math.nan_f64()}, "bound numeric fields must be finite"},
		{proc(o: ^mln_map_options) {o.max_pitch.kind = mln_pitch_limit_kind(9)}, "max_pitch kind 9 is invalid"},
		{proc(o: ^mln_map_options) {o.max_pitch = {
					kind = .FIXED,
					data = {fixed = math.nan_f64()},
				}}, "max_pitch must be finite"},
		{
			proc(o: ^mln_map_options) {o.max_pitch.data.curve.high_pitch = math.INF_F64},
			"max_pitch curve values must be finite",
		},
		{
			proc(o: ^mln_map_options) {o.max_pitch.data.curve.low_zoom = 14.0},
			"max_pitch curve low_zoom must be less than high_zoom",
		},
		{
			proc(o: ^mln_map_options) {o.max_pitch.data.curve.low_pitch = 70.5},
			"max_pitch curve low_pitch must be at most high_pitch",
		},
		{proc(o: ^mln_map_options) {o.max_pitch.data.curve.low_pitch = 70.0}, ""},
		{
			proc(o: ^mln_map_options) {o.max_pitch.data.curve.curve.x2 = 1.5},
			"max_pitch.curve x values must be within [0, 1] and all values must be finite",
		},
		{
			proc(o: ^mln_map_options) {o.bearing_limit.kind = mln_bearing_limit_kind(9)},
			"bearing_limit kind 9 is invalid",
		},
		{proc(o: ^mln_map_options) {o.bearing_limit = {
					kind = .LOCKED,
					data = {locked = math.nan_f64()},
				}}, "bearing_limit must be finite"},
		{
			proc(o: ^mln_map_options) {o.bearing_limit.data.locked_below.bearing = math.nan_f64()},
			"bearing_limit values must be finite",
		},
		{
			proc(o: ^mln_map_options) {o.elasticity.zoom.max_overscroll = -1.0},
			"elasticity.zoom.max_overscroll must be finite and non-negative",
		},
		{
			proc(o: ^mln_map_options) {o.elasticity.pitch.resistance = 1.5},
			"elasticity.pitch.resistance must be finite and in [0, 1]",
		},
		{
			proc(o: ^mln_map_options) {o.elasticity.pan.damping_ratio = -0.5},
			"elasticity.pan.damping_ratio must be finite and non-negative",
		},
		{
			proc(o: ^mln_map_options) {o.elasticity.bearing.resistance = 0.0},
			"elasticity.bearing.resistance must be positive when max_overscroll is positive",
		},
		{
			proc(o: ^mln_map_options) {o.elasticity.bearing.response_ms = 0},
			"elasticity.bearing response_ms and damping_ratio must be positive when max_overscroll is positive",
		},
		{
			proc(o: ^mln_map_options) {o.elasticity.zoom.damping_ratio = 0.0},
			"elasticity.zoom response_ms and damping_ratio must be positive when max_overscroll is positive",
		},
		{proc(o: ^mln_map_options) {o.detents.zoom.spacing = math.nan_f64()}, "detents.zoom: " + DETENT},
		{proc(o: ^mln_map_options) {o.detents.bearing.strength = 1.5}, "detents.bearing: " + DETENT},
		{
			proc(o: ^mln_map_options) {o.detents.pitch.snap_duration_ms = -1.0},
			"detents.pitch.snap_duration_ms must be finite, not negative, and fit the native duration range",
		},
		{
			proc(o: ^mln_map_options) {o.notches.pitch.notch_count = MLN_CAMERA_AXIS_NOTCH_CAPACITY + 1},
			"too many notches on a camera axis",
		},
		{proc(o: ^mln_map_options) {o.momentum.pan.max_speed = 0.0}, "momentum.pan: " + DECAY},
		{proc(o: ^mln_map_options) {o.momentum.bearing.data.curve.easing.x1 = 0.0}, "momentum.bearing: " + DECAY},
		{
			proc(o: ^mln_map_options) {o.momentum.pan.data.friction.half_life_ms = 0.0},
			"momentum.pan.half_life_ms must be positive and fit the native duration range",
		},
		{
			proc(o: ^mln_map_options) {o.momentum.bearing.data.curve.duration_ms = 0.0},
			"momentum.bearing.duration_ms must be positive and fit the native duration range",
		},
		{
			proc(o: ^mln_map_options) {o.momentum.zoom.model = mln_momentum_model(9)},
			"momentum.zoom has invalid model 9",
		},
		{
			proc(o: ^mln_map_options) {o.momentum.pitch.model = mln_momentum_model(9)},
			"momentum.pitch has invalid model 9",
		},
		{
			proc(o: ^mln_map_options) {o.bounds_animation.end_handler.release_user_data = log_release},
			"bounds_animation does not support end_handler",
		},
		{
			proc(o: ^mln_map_options) {o.bounds_animation.duration_ms = -1.0},
			"animation duration_ms must be finite, not negative, and fit the native duration range",
		},
		{proc(o: ^mln_map_options) {o.min_zoom = 19.0}, "min_zoom must be less than or equal to max_zoom"},
		{proc(o: ^mln_map_options) {o.min_zoom = 18.5}, ""},
		// The curve's highest pitch bounds the lowest.
		{proc(o: ^mln_map_options) {o.min_pitch = 70.0}, ""},
		{proc(o: ^mln_map_options) {o.min_pitch = 70.5}, "min_pitch must be less than or equal to max_pitch"},
		{proc(o: ^mln_map_options) {
				o.fields += {.FRUSTUM_OFFSET}
				o.frustum_offset.right = -1.0
			}, "frustum offset values must be finite and greater than or equal to 0"},
		{proc(o: ^mln_map_options) {
				o.fields += {.CAMERA_PROJECTION}
				o.camera_projection.kind = mln_camera_projection_kind(9)
			}, "camera_projection kind 9 is invalid"},
		{proc(o: ^mln_map_options) {
				o.fields += {.LOD_ZOOM_TOLERANCE}
				o.lod_zoom_tolerance = -0.5
			}, "lod_zoom_tolerance must be finite and not negative"},
		{proc(o: ^mln_map_options) {
				o.fields += {.LOD_ZOOM_SHIFT}
				o.lod_zoom_shift = math.nan_f64()
			}, "lod_zoom_shift must be finite"},
	}
	for c_, i in cases {
		raw := every_camera_setting()
		c_.edit(&raw)
		settings, err := map_settings(&raw)
		mln_engine.map_map_settings_destroy(&settings.map_)
		testing.expectf(t, refusal(err) == c_.message, "case %d: %q, not %q", i, refusal(err), c_.message)
	}
}

NULL_MAP :: "mln_map handle must not be null"

// Each camera call checks its arguments before the map, and a refused call
// leaves the user data of its completion and its end handler with the caller.
@(test)
port__camera__calls_check_their_arguments_before_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	waiter := waiter_make()
	defer waiter_unused(waiter)
	completion := &waiter.descriptor
	user_data := log_pointer(&log_, 'h')
	ended :: proc "c" (user_data: rawptr, end: ^mln_camera_transition_end) {
		context = library_context()
		log_record(User_Data(user_data), '0' + rune(end.outcome))
	}
	handler := mln_camera_transition_handler {
		callback          = ended,
		user_data         = user_data,
		release_user_data = log_release,
	}

	{
		message := refusal(mln_map_update_camera(0, nil, completion))
		testing.expect_value(t, message, "camera update must have a valid size")
		update := sized(mln_camera_update)
		update.mode = mln_camera_update_mode(9)
		update.animation.end_handler = handler
		testing.expect_value(
			t,
			refusal(mln_map_update_camera(0, &update, completion)),
			"camera update mode is invalid",
		)
		update.mode = .FLY
		testing.expect_value(t, refusal(mln_map_update_camera(0, &update, completion)), NULL_MAP)
	}

	Delta_Case :: struct {
		edit:    proc(d: ^mln_camera_delta),
		message: string,
	}
	delta_cases := [?]Delta_Case {
		{proc(d: ^mln_camera_delta) {}, NULL_MAP},
		{proc(d: ^mln_camera_delta) {d.size = 1}, "camera delta must have a valid size"},
		{proc(d: ^mln_camera_delta) {
				d.fields = {.PITCH}
				d.pitch = math.nan_f64()
			}, "camera delta offset, anchor, bearing and pitch must be finite"},
		{proc(d: ^mln_camera_delta) {
				d.fields = {.SCALE, .ANCHOR}
				d.scale = 2.0
				d.anchor.y = math.INF_F64
			}, "camera delta offset, anchor, bearing and pitch must be finite"},
		{proc(d: ^mln_camera_delta) {d.fields = {.SCALE}}, "camera delta scale must be finite and positive"},
		{
			proc(d: ^mln_camera_delta) {d.fields = {.ANCHOR}},
			"a camera delta anchor requires scale, bearing, or pitch, or an offset to hold",
		},
		{proc(d: ^mln_camera_delta) {
				d.fields = {.ANCHOR, .OFFSET, .BEARING}
				d.animation.fields = {.DURATION}
				d.animation.duration_ms = 10.0
			}, "a camera delta anchor combines with offset only in an immediate delta"},
	}
	for c_, i in delta_cases {
		delta := sized(mln_camera_delta)
		delta.animation.end_handler = handler
		c_.edit(&delta)
		message := refusal(mln_map_apply_camera_delta(0, &delta, completion))
		testing.expectf(t, message == c_.message, "delta %d: %q", i, message)
	}

	center := mln_lat_lng{}
	area := sized(mln_camera_fit_area)
	area.kind = .COORDINATES
	area.data.coordinates = {
		coordinates      = &center,
		coordinate_count = 1,
	}
	{
		update := sized(mln_camera_fit_update)
		update.animation.end_handler = handler
		update.mode = mln_camera_update_mode(9)
		message := refusal(mln_map_fit_camera(0, &area, nil, completion))
		testing.expect_value(t, message, "camera fit update must have a valid size")
		message = refusal(mln_map_fit_camera(0, nil, &update, completion))
		testing.expect_value(t, message, "camera fit area must have a valid size")
		message = refusal(mln_map_fit_camera(0, &area, &update, completion))
		testing.expect_value(t, message, "camera fit update mode is invalid")
		update.mode = .EASE
		update.fit.fields = {.MARGIN}
		update.fit.margin.left = -1.0
		message = refusal(mln_map_fit_camera(0, &area, &update, completion))
		testing.expect_value(t, message, "margin values must be finite and greater than or equal to 0")
		update.fit.fields = {.PITCH}
		update.fit.pitch = math.nan_f64()
		message = refusal(mln_map_fit_camera(0, &area, &update, completion))
		testing.expect_value(t, message, "camera fit bearing, pitch and max_zoom must be finite")
		update.fit.fields = {}
		testing.expect_value(t, refusal(mln_map_fit_camera(0, &area, &update, completion)), NULL_MAP)
		testing.expect_value(t, refusal(mln_map_camera_for_area(0, &area, nil, completion)), NULL_MAP)
	}

	Free_Case :: struct {
		edit:    proc(o: ^mln_free_camera_options),
		message: string,
	}
	free_cases := [?]Free_Case {
		{proc(o: ^mln_free_camera_options) {o.position.x = math.nan_f64()}, NULL_MAP},
		{proc(o: ^mln_free_camera_options) {
				o.fields = {.POSITION}
				o.position.z = math.INF_F64
			}, "free camera position values must be finite"},
		{proc(o: ^mln_free_camera_options) {
				o.fields = {.ORIENTATION}
				o.orientation.w = math.nan_f64()
			}, "free camera orientation values must be finite"},
		{
			proc(o: ^mln_free_camera_options) {o.fields = {.ORIENTATION}},
			"free camera orientation must not be zero length",
		},
		{proc(o: ^mln_free_camera_options) {
				o.fields = {.POSITION, .ORIENTATION}
				o.orientation.y = -0.5
			}, NULL_MAP},
	}
	for c_, i in free_cases {
		options_ := sized(mln_free_camera_options)
		c_.edit(&options_)
		message := refusal(mln_map_set_free_camera_options(0, &options_, completion))
		testing.expectf(t, message == c_.message, "free camera %d: %q", i, message)
	}

	id: u64 = 7
	testing.expect_value(t, refusal(mln_map_cancel_camera_transitions(0, &id, completion)), NULL_MAP)
	testing.expect_value(t, refusal(mln_map_get_camera(0, completion)), NULL_MAP)
	null_camera := refusal(mln_map_lat_lng_bounds_for_camera(0, nil, completion))
	testing.expect_value(t, null_camera, "mln_camera_options must not be null")

	testing.expect_value(t, log_take(&log_), "")
}

// Runs a map query, which must be accepted and succeed, and gives the
// `T` that its completion lends.
query_value :: proc(
	$T: typeid,
	query: proc(completion: ^mln_completion, data: $D) -> Error,
	data: D,
	loc := #caller_location,
) -> T {
	Answer :: struct {
		status:      mln_status,
		value_size:  u32,
		value_count: uint,
		value:       T,
	}
	answered :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
		context = library_context()
		answer := Answer {
			status      = result.status,
			value_size  = result.value_size,
			value_count = result.value_count,
		}
		if result.value != nil {
			answer.value = (^T)(result.value)^
		}
		// The sender that `channel_completion` boxed.
		support.sender_send((^support.Sender(Answer))(user_data)^, answer)
	}
	completion, receiver := channel_completion(Answer, answered)
	defer support.receiver_destroy(&receiver)
	err := query(&completion, data)
	fmt.assertf(err == nil, "the query was refused: %s", refusal(err), loc = loc)
	answer, ran := support.receiver_recv(receiver)
	fmt.assertf(ran, "the completion ran", loc = loc)
	fmt.assertf(
		answer.status == .OK && answer.value_size == size_of(T) && answer.value_count == 1,
		"the query's answer: %v",
		answer,
		loc = loc,
	)
	return answer.value
}

current_camera :: proc(map_: mln_map, loc := #caller_location) -> mln_camera {
	return query_value(mln_camera_query_result, proc(completion: ^mln_completion, map_: mln_map) -> Error {
				return mln_map_get_camera(map_, completion)
			}, map_, loc).camera
}

// Waits for a command that must be accepted, and gives its status.
settled :: proc(waiter: Waiter, err: Error, loc := #caller_location) -> mln_status {
	fmt.assertf(err == nil, "the command was refused: %s", refusal(err), loc = loc)
	return waiter_status(waiter, loc)
}

// The camera commands and queries reach a map with every member that they
// carry, and each command's handler hears its end once. The expected numbers
// are the oracle's answers to the same calls.
@(test)
port__camera__commands_move_the_camera_as_they_say :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	handler :: proc(log_: ^Log, tag: rune) -> mln_camera_transition_handler {
		return {callback = proc "c" (user_data: rawptr, end: ^mln_camera_transition_end) {
				context = library_context()
				log_record(User_Data(user_data), '0' + rune(end.outcome))
			}, user_data = log_pointer(log_, tag), release_user_data = log_release}
	}
	runtime_ := create()
	map_options_ := tests_options(1.0) // 64 by 32
	map_ := create_map(runtime_, &map_options_)

	jump := sized(mln_camera_update)
	jump.mode = .JUMP
	jump.camera.fields = {.CENTER, .ZOOM, .BEARING, .PITCH}
	jump.camera.center = {
		latitude  = 0.0,
		longitude = 20.0,
	}
	jump.camera.zoom = 3.0
	jump_back :: proc(t: ^testing.T, map_: mln_map, jump: ^mln_camera_update) {
		waiter := waiter_make()
		err := mln_map_update_camera(map_, jump, &waiter.descriptor)
		testing.expect_value(t, settled(waiter, err), mln_status.OK)
	}
	apply :: proc(t: ^testing.T, map_: mln_map, delta: ^mln_camera_delta) {
		waiter := waiter_make()
		err := mln_map_apply_camera_delta(map_, delta, &waiter.descriptor)
		testing.expect_value(t, settled(waiter, err), mln_status.OK)
	}
	jump_back(t, map_, &jump)
	camera := current_camera(map_)
	testkit.expect_relative_eq(t, camera.center.longitude, 20.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, camera.zoom, 3.0, epsilon = 1e-9)
	testing.expect_value(t, camera.focus, mln_focus{x = 0.5, y = 0.5})

	// The world is 4096 pixels wide at zoom 3: the content moves 8 right and 4
	// down, so the center moves west and north.
	delta := sized(mln_camera_delta)
	delta.fields = {.OFFSET}
	delta.offset = {
		x = 8.0,
		y = 4.0,
	}
	// Not read without their bits.
	delta.scale = -1.0
	delta.bearing = 90.0
	apply(t, map_, &delta)
	camera = current_camera(map_)
	testkit.expect_relative_eq(t, camera.center.longitude, 19.296875006877706, epsilon = 1e-12)
	testkit.expect_relative_eq(t, camera.center.latitude, 0.35156029055348775, epsilon = 1e-12)
	testkit.expect_relative_eq(t, camera.zoom, 3.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, camera.bearing, 0.0, epsilon = 1e-9)

	// The default limits keep a low zoom flat and north up.
	jump.camera.zoom = 14.0
	jump_back(t, map_, &jump)
	jump.camera.zoom = 3.0
	delta = sized(mln_camera_delta)
	delta.fields = {.SCALE, .BEARING, .PITCH}
	delta.scale = 2.0
	delta.bearing = 40.0
	delta.pitch = 45.0
	apply(t, map_, &delta)
	camera = current_camera(map_)
	testkit.expect_relative_eq(t, camera.zoom, 15.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, camera.bearing, 40.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, camera.pitch, 45.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, camera.center.longitude, 20.0, epsilon = 1e-9)

	// What draws under an anchor 16 pixels right of the center stays there.
	jump_back(t, map_, &jump)
	delta = sized(mln_camera_delta)
	delta.fields = {.SCALE, .ANCHOR}
	delta.scale = 2.0
	delta.anchor = {
		x = 48.0,
		y = 16.0,
	}
	apply(t, map_, &delta)
	camera = current_camera(map_)
	testkit.expect_relative_eq(t, camera.center.longitude, 20.703124993122351, epsilon = 1e-12)

	// 64 pixels show 5.625 degrees at zoom 3.
	{
		Env :: struct {
			map_:    mln_map,
			options: mln_camera_options,
		}
		env := Env{map_, options({.CENTER, .ZOOM})}
		env.options.center = {
			latitude  = 0.0,
			longitude = 40.0,
		}
		shown := query_value(mln_lat_lng_bounds, proc(completion: ^mln_completion, env: ^Env) -> Error {
				return mln_map_lat_lng_bounds_for_camera(env.map_, &env.options, completion)
			}, &env)
		testkit.expect_relative_eq(t, shown.southwest.longitude, 37.187500027510652, epsilon = 1e-12)
		testkit.expect_relative_eq(t, shown.northeast.longitude, 42.812499972489384, epsilon = 1e-12)
		testkit.expect_relative_eq(t, shown.southwest.latitude, -1.4061088216839814, epsilon = 1e-12)
		testkit.expect_relative_eq(t, shown.northeast.latitude, 1.4061088216839814, epsilon = 1e-12)
	}

	// 20 degrees of longitude, which are 32 pixels at the fit's zoom.
	area := sized(mln_camera_fit_area)
	area.kind = .BOUNDS
	area.data.bounds = {
		southwest = {latitude = -1.0, longitude = 50.0},
		northeast = {latitude = 1.0, longitude = 70.0},
	}
	fit_ := sized(mln_camera_fit_options)
	fit_.fields = {.MARGIN, .BEARING, .PITCH}
	fit_.margin = {
		left  = 16.0,
		right = 16.0,
	}
	Fit_Env :: struct {
		map_: mln_map,
		area: ^mln_camera_fit_area,
		fit:  ^mln_camera_fit_options,
	}
	fitted :: proc(env: ^Fit_Env) -> mln_camera_options {
		return query_value(mln_camera_options, proc(completion: ^mln_completion, env: ^Fit_Env) -> Error {
				return mln_map_camera_for_area(env.map_, env.area, env.fit, completion)
			}, env)
	}
	fit_env := Fit_Env{map_, &area, &fit_}
	found := fitted(&fit_env)
	testing.expect(t, found.fields >= {.CENTER, .ZOOM})
	testkit.expect_relative_eq(t, found.center.longitude, 60.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, found.center.latitude, 0.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, found.zoom, 0.16992499634731575, epsilon = 1e-12)
	fit_.fields += {.MAX_ZOOM}
	fit_.max_zoom = 0.125
	testkit.expect_relative_eq(t, fitted(&fit_env).zoom, 0.125, epsilon = 1e-9)
	fit_.fields -= {.MAX_ZOOM}

	{
		corners := [2]mln_lat_lng{{latitude = 1.0, longitude = 30.0}, {latitude = -1.0, longitude = 50.0}}
		listed := sized(mln_camera_fit_area)
		listed.kind = .COORDINATES
		listed.data.coordinates = {
			coordinates      = &corners[0],
			coordinate_count = 2,
		}
		update := sized(mln_camera_fit_update)
		update.mode = .JUMP
		update.fit = fit_
		update.fit.bearing = 0.0
		update.animation.end_handler = handler(&log_, 'f')
		waiter := waiter_make()
		err := mln_map_fit_camera(map_, &listed, &update, &waiter.descriptor)
		testing.expect_value(t, settled(waiter, err), mln_status.OK)
		camera = current_camera(map_)
		testkit.expect_relative_eq(t, camera.center.longitude, 40.0, epsilon = 1e-9)
		testkit.expect_relative_eq(t, camera.zoom, 0.16992499634733482, epsilon = 1e-12)
		testing.expect_value(t, log_take(&log_), "f0fr")
	}

	// Only a cancel of the ease's own ID ends it.
	{
		ease := sized(mln_camera_update)
		ease.mode = .EASE
		ease.camera.fields = {.ZOOM}
		ease.camera.zoom = 5.0
		ease.animation.fields = {.DURATION, .TRANSITION_ID}
		ease.animation.duration_ms = 3_600_000.0
		ease.animation.transition_id = 7
		ease.animation.end_handler = handler(&log_, 'e')
		cancel :: proc(t: ^testing.T, map_: mln_map, id: ^u64) {
			waiter := waiter_make()
			err := mln_map_cancel_camera_transitions(map_, id, &waiter.descriptor)
			testing.expect_value(t, settled(waiter, err), mln_status.OK)
		}
		started := waiter_make()
		err := mln_map_update_camera(map_, &ease, &started.descriptor)
		testing.expect_value(t, settled(started, err), mln_status.OK)
		id: u64 = 8
		cancel(t, map_, &id)
		testing.expect_value(t, log_take(&log_), "")
		id = 7
		cancel(t, map_, &id)
		testing.expect_value(t, log_take(&log_), "e1er")

		// Without an ID, every change ends.
		ease.animation.end_handler = handler(&log_, 'a')
		restarted := waiter_make()
		err = mln_map_update_camera(map_, &ease, &restarted.descriptor)
		testing.expect_value(t, settled(restarted, err), mln_status.OK)
		cancel(t, map_, nil)
		testing.expect_value(t, log_take(&log_), "a1ar")
	}

	// A quarter of the way across the world, looking straight down.
	free_ := sized(mln_free_camera_options)
	free_.fields = {.POSITION, .ORIENTATION}
	free_.position = {
		x = 0.25,
		y = 0.5,
		z = 0.05,
	}
	free_.orientation = {
		w = 1.0,
	}
	placed := waiter_make()
	err := mln_map_set_free_camera_options(map_, &free_, &placed.descriptor)
	testing.expect_value(t, settled(placed, err), mln_status.OK)
	camera = current_camera(map_)
	testkit.expect_relative_eq(t, camera.center.longitude, -90.0, epsilon = 1e-6)
	testkit.expect_relative_eq(t, camera.center.latitude, 0.0, epsilon = 1e-6)
	testkit.expect_relative_eq(t, camera.pitch, 0.0, epsilon = 1e-6)

	// A fit with every option that shapes it, each margin of its own.
	{
		corners := [2]mln_lat_lng{{latitude = 0.001, longitude = 50.0}, {latitude = -0.001, longitude = 50.002}}
		listed := sized(mln_camera_fit_area)
		listed.kind = .COORDINATES
		listed.data.coordinates = {
			coordinates      = &corners[0],
			coordinate_count = 2,
		}
		update := sized(mln_camera_fit_update)
		update.mode = .JUMP
		update.fit = sized(mln_camera_fit_options)
		update.fit.fields = {.MARGIN, .BEARING, .PITCH, .FOCUS}
		update.fit.margin = {
			top    = 1.0,
			left   = 2.0,
			bottom = 3.0,
			right  = 4.0,
		}
		update.fit.bearing = 30.0
		update.fit.pitch = 35.0
		update.fit.focus = {
			x = 0.25,
			y = 0.5,
		}
		waiter := waiter_make()
		fit_err := mln_map_fit_camera(map_, &listed, &update, &waiter.descriptor)
		testing.expect_value(t, settled(waiter, fit_err), mln_status.OK)
		camera = current_camera(map_)
		testkit.expect_relative_eq(t, camera.center.latitude, -4.4826057905562467e-05, epsilon = 1e-12)
		testkit.expect_relative_eq(t, camera.center.longitude, 50.001044826057893, epsilon = 1e-12)
		testkit.expect_relative_eq(
			t,
			camera.zoom,
			12.817909818689678,
			epsilon = 1e-12 when testkit.GOLDEN_BITS else 1e-9,
		)
		testkit.expect_relative_eq(t, camera.bearing, 30.0, epsilon = 1e-9)
		testkit.expect_relative_eq(t, camera.pitch, 35.0, epsilon = 1e-9)
		testing.expect_value(t, camera.focus, mln_focus{x = 0.25, y = 0.5})
	}

	release_map(map_)
	release(runtime_)
	testing.expect_value(t, log_take(&log_), "")
}
