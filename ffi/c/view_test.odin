#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

project :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	latitude, longitude: f64,
	loc := #caller_location,
) -> mln_projected_point {
	projected := mln_projected_point {
		point = {x = -1.0, y = -1.0},
		camera_distance = -1.0,
		occluded = true,
	}
	coordinate := mln_lat_lng {
		latitude  = latitude,
		longitude = longitude,
	}
	status_ := _export_mln_map_pixels_for_lat_lngs(map_, view, &coordinate, 1, &projected, nil)
	fmt.assertf(status_ == .OK, "mln_map_pixels_for_lat_lngs(): %v", status_, loc = loc)
	return projected
}

pixel :: proc(
	map_: mln_map,
	view: ^mln_map_view,
	latitude, longitude: f64,
	loc := #caller_location,
) -> mln_screen_point {
	return project(map_, view, latitude, longitude, loc).point
}

get_snapshot :: proc(map_: mln_map, loc := #caller_location) -> mln_map_snapshot {
	snapshot_ := sized(mln_map_snapshot)
	status_ := _export_mln_map_get_snapshot(map_, &snapshot_, nil)
	fmt.assertf(status_ == .OK, "mln_map_get_snapshot(): %v", status_, loc = loc)
	return snapshot_
}

// Sets `map_`'s style to `json_`, and waits until it is.
set_style :: proc(map_: mln_map, json_: string, loc := #caller_location) {
	styled := waiter_make()
	style := style_text(json_)
	status_ := _export_mln_map_set_style(map_, &style, &styled.descriptor, nil)
	fmt.assertf(status_ == .OK, "mln_map_set_style(): %v", status_, loc = loc)
	status_ = waiter_status(styled, loc)
	fmt.assertf(status_ == .OK, "the style: %v", status_, loc = loc)
}

// Sends `update` to `map_`, and waits until it is applied.
update_camera :: proc(map_: mln_map, update: ^mln_camera_update, loc := #caller_location) {
	moved := waiter_make()
	status_ := _export_mln_map_update_camera(map_, update, &moved.descriptor, nil)
	fmt.assertf(status_ == .OK, "mln_map_update_camera(): %v", status_, loc = loc)
	status_ = waiter_status(moved, loc)
	fmt.assertf(status_ == .OK, "the camera update: %v", status_, loc = loc)
}

// A jump of the camera, whose `camera` has no fields set.
jump :: proc() -> mln_camera_update {
	update := sized(mln_camera_update)
	update.mode = .JUMP
	update.camera.size = size_of(update.camera)
	return update
}

// A saved view keeps its own projection even after the map switches to
// another projection: a globe view stays on the globe after the map
// switches to `identity`, and an `identity` view stays flat in `identity`
// after the map switches back to `globe`.
@(test)
view__tests__saved_views_keep_their_own_projection_after_style_switches :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	set_projection :: proc(map_: mln_map, projection: string) {
		style := strings.concatenate(
			{
				`{"version":8,"projection":{"type":"`,
				projection,
				`"},"center":[10,20],"zoom":2,"sources":{},"layers":[]}`,
			},
			context.temp_allocator,
		)
		set_style(map_, style)
	}
	degree_of_latitude :: proc(map_: mln_map, view: ^mln_map_view) -> f64 {
		return pixel(map_, view, 21.0, 10.0).y - pixel(map_, view, 20.0, 10.0).y
	}
	expect_projection_name :: proc(
		t: ^testing.T,
		name: ^[MLN_PROJECTION_NAME_CAPACITY]u8,
		field, expected: string,
		loc := #caller_location,
	) {
		projection, err := read_projection_name(name, field)
		defer mln_style.projection_name_destroy(&projection)
		testing.expect(t, err == nil, "the name is valid", loc = loc)
		testing.expect_value(t, mln_style.projection_name_as_str(&projection), expected, loc = loc)
	}

	set_projection(map_, "globe")
	globe_snapshot := get_snapshot(map_)
	expect_projection_name(t, &globe_snapshot.view.projection.to, "to", "vertical-perspective")
	globe_deg := abs(degree_of_latitude(map_, &globe_snapshot.view))
	testing.expect(t, globe_deg < 7.0)

	set_projection(map_, "identity")
	identity_snapshot := get_snapshot(map_)
	expect_projection_name(t, &identity_snapshot.view.projection.from, "from", "identity")
	expect_projection_name(t, &identity_snapshot.view.projection.to, "to", "identity")

	// Passing the saved globe view still converts on the globe even though
	// the map is now in `identity`.
	testkit.expect_relative_eq(t, abs(degree_of_latitude(map_, &globe_snapshot.view)), globe_deg, max_relative = 1e-9)

	// Switching back to globe and passing the saved `identity` view still
	// converts flat in `identity`.
	set_projection(map_, "globe")
	testkit.expect_relative_eq(
		t,
		abs(degree_of_latitude(map_, &identity_snapshot.view)),
		f64(2048.0) / f64(180.0),
		max_relative = 1e-6,
	)

	release_map(map_)
	release(runtime_)
}

// A projected point says whether its coordinate draws: on a pitched map,
// by its distance in front of the camera, and on a globe, by whether the
// globe hides it.
@(test)
view__tests__a_projected_point_tells_a_coordinate_that_draws_from_one_that_does_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	styled_map :: proc(runtime_: mln_runtime_, projection: string, zoom, pitch: f64) -> mln_map {
		map_options_ := tests_options(1.0)
		map_ := create_map(runtime_, &map_options_)
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, `{"version":8,"projection":{"type":"`)
		strings.write_string(&b, projection)
		strings.write_string(&b, `"},"center":[-77,38],"zoom":`)
		support.write_rust_display_f64(&b, zoom)
		strings.write_string(&b, `,"pitch":`)
		support.write_rust_display_f64(&b, pitch)
		strings.write_string(&b, `,"sources":{},"layers":[]}`)
		set_style(map_, strings.to_string(b))
		return map_
	}

	pitched := styled_map(runtime_, "mercator", 18.0, 60.0)
	center := project(pitched, nil, 38.0, -77.0)
	testkit.expect_relative_eq(t, center.camera_distance, 1.0, max_relative = 1e-9)
	testing.expect(t, !center.occluded)
	behind := project(pitched, nil, 37.9, -77.0)
	testing.expect(t, behind.camera_distance < 0.0)
	testing.expect(t, !behind.occluded)
	release_map(pitched)

	globe := styled_map(runtime_, "globe", 2.0, 0.0)
	near_side := project(globe, nil, 38.0, -77.0)
	testkit.expect_relative_eq(t, near_side.camera_distance, 1.0, max_relative = 1e-9)
	testing.expect(t, !near_side.occluded)
	far_side := project(globe, nil, -38.0, 103.0)
	testing.expect(t, far_side.camera_distance > 1.0)
	testing.expect(t, far_side.occluded)
	release_map(globe)

	release(runtime_)
}

// Null-view conversions follow the map's camera, work at the globe's
// minimum zoom, and keep the camera's world copy on a globe, while a
// saved view keeps the view it was captured for.
@(test)
view__tests__the_maps_conversions_follow_its_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	before_snapshot := get_snapshot(map_)
	before := pixel(map_, nil, 10.0, 20.0)
	testing.expect_value(t, pixel(map_, &before_snapshot.view, 10.0, 20.0), before)

	update := jump()
	update.camera.fields = {.CENTER}
	update.camera.center = {
		latitude  = 10.0,
		longitude = 20.0,
	}
	update_camera(map_, &update)

	testing.expect(t, before != pixel(map_, nil, 10.0, 20.0))
	testing.expect_value(t, pixel(map_, &before_snapshot.view, 10.0, 20.0), before)
	// Repeating the same explicit view hits the map's cached converter and
	// returns the same point.
	testing.expect_value(t, pixel(map_, &before_snapshot.view, 10.0, 20.0), before)

	// On a globe at minimum zoom near 60°N (where `scale_zoom` snaps the
	// latitude-dependent floor down to -1) and in copy +1 (190°), both live
	// conversions and the saved snapshot view succeed, before and after the
	// camera moves away.
	set_style(map_, `{"version":8,"projection":{"type":"globe"},"sources":{},"layers":[]}`)
	update.camera.fields = {.CENTER, .ZOOM}
	update.camera.center = {
		latitude  = 59.999_999_99,
		longitude = 190.0,
	}
	update.camera.zoom = -2.0
	update_camera(map_, &update)

	globe_snapshot := get_snapshot(map_)
	globe_center := pixel(map_, nil, 59.999_999_99, 190.0)
	saved_before_move := pixel(map_, &globe_snapshot.view, 59.999_999_99, 190.0)
	testing.expect_value(t, saved_before_move, globe_center)
	globe_back := mln_lat_lng {
		latitude  = 0.0,
		longitude = 0.0,
	}
	testing.expect_value(
		t,
		_export_mln_map_lat_lngs_for_pixels(map_, nil, &globe_center, 1, false, &globe_back, nil),
		mln_status.OK,
	)
	testkit.expect_relative_eq(t, globe_back.longitude, 190.0, epsilon = 1e-5)

	// Move away so `globe_snapshot.view` no longer matches the current
	// snapshot and must go through `map_view_to_state` validation.
	update.camera.center = {
		latitude  = 0.0,
		longitude = 0.0,
	}
	update.camera.zoom = 2.0
	update_camera(map_, &update)
	saved_after_move := pixel(map_, &globe_snapshot.view, 59.999_999_99, 190.0)
	testkit.expect_relative_eq(t, saved_after_move.x, saved_before_move.x, epsilon = 1e-6)
	testkit.expect_relative_eq(t, saved_after_move.y, saved_before_move.y, epsilon = 1e-6)

	release_map(map_)
	release(runtime_)
}

@(test)
view__tests__location_info_and_bearing_for_heading_exports :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)

	update := jump()
	update.camera.fields = {.BEARING, .ZOOM}
	update.camera.zoom = 10.0
	update.camera.bearing = 35.0
	update_camera(map_, &update)

	snapshot_ := get_snapshot(map_)
	testing.expect_value(t, snapshot_.north_direction.kind, mln_north_direction_kind.ANGLE)
	testkit.expect_relative_eq(t, snapshot_.north_direction.data.angle_degrees, -35.0, epsilon = 1e-6)

	// `fields == {}` reads only `is_geographic` without populating optional fields.
	info := sized(mln_view_location_info)
	testing.expect_value(t, _export_mln_map_get_location_info(map_, nil, nil, {}, &info, nil), mln_status.OK)
	testing.expect(t, info.is_geographic)
	testing.expect_value(t, info.fields, mln_view_location_info_fields{})

	// Requesting all fields at a null coordinate (camera center) populates every
	// defined field, and omits `TERRAIN_ELEVATION` when no terrain was drawn.
	info = sized(mln_view_location_info)
	testing.expect_value(
		t,
		_export_mln_map_get_location_info(map_, nil, nil, KNOWN_VIEW_LOCATION_INFO_FIELDS, &info, nil),
		mln_status.OK,
	)
	testing.expect(t, info.is_geographic)
	testing.expect_value(t, info.fields, mln_view_location_info_fields{.OCCLUDED, .METERS_PER_PIXEL, .NORTH_DIRECTION})
	testing.expect(t, !info.occluded)
	testing.expect(t, info.meters_per_pixel > 0.0)
	testing.expect_value(t, info.north_direction.kind, mln_north_direction_kind.ANGLE)
	testkit.expect_relative_eq(t, info.north_direction.data.angle_degrees, -35.0, epsilon = 1e-6)

	// Explicit coordinate at the North Pole reports `AT_POLE` and `NORTH` and
	// only computes requested bits.
	north_pole := mln_lat_lng {
		latitude  = 90.0,
		longitude = 0.0,
	}
	info = sized(mln_view_location_info)
	testing.expect_value(
		t,
		_export_mln_map_get_location_info(map_, nil, &north_pole, {.NORTH_DIRECTION}, &info, nil),
		mln_status.OK,
	)
	testing.expect_value(t, info.fields, mln_view_location_info_fields{.NORTH_DIRECTION})
	testing.expect_value(t, info.north_direction.kind, mln_north_direction_kind.AT_POLE)
	testing.expect_value(t, info.north_direction.data.pole, mln_pole.NORTH)

	// Unknown field bits are rejected without modifying `out_result`.
	untouched := sized(mln_view_location_info)
	untouched.meters_per_pixel = 42.0
	unknown := transmute(mln_view_location_info_fields)u32(1 << 31)
	testing.expect_value(
		t,
		_export_mln_map_get_location_info(map_, nil, nil, unknown, &untouched, nil),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, untouched.meters_per_pixel, 42.0)

	// Undersized result struct is rejected.
	small := sized(mln_view_location_info)
	small.size = 1
	testing.expect_value(
		t,
		_export_mln_map_get_location_info(map_, nil, nil, {}, &small, nil),
		mln_status.INVALID_ARGUMENT,
	)

	// Non-geographic `identity` style reports `!is_geographic` and `UNAVAILABLE` north.
	set_style(map_, `{"version":8,"projection":{"type":"identity"},"sources":{},"layers":[]}`)
	info = sized(mln_view_location_info)
	testing.expect_value(
		t,
		_export_mln_map_get_location_info(map_, nil, nil, {.NORTH_DIRECTION}, &info, nil),
		mln_status.OK,
	)
	testing.expect(t, !info.is_geographic)
	testing.expect_value(t, info.fields, mln_view_location_info_fields{.NORTH_DIRECTION})
	testing.expect_value(t, info.north_direction.kind, mln_north_direction_kind.UNAVAILABLE)

	// `mln_map_get_bearing_for_heading` on the saved Mercator view: null
	// coordinate = center, explicit coord, pole, NaN heading.
	bearing := sized(mln_view_bearing_result)
	testing.expect_value(
		t,
		_export_mln_map_get_bearing_for_heading(map_, &snapshot_.view, nil, 0.0, &bearing, nil),
		mln_status.OK,
	)
	testing.expect(t, bearing.has_bearing)
	testkit.expect_relative_eq(t, bearing.bearing, 0.0, epsilon = 1e-6)

	nyc := mln_lat_lng {
		latitude  = 40.0,
		longitude = -74.0,
	}
	testing.expect_value(
		t,
		_export_mln_map_get_bearing_for_heading(map_, &snapshot_.view, &nyc, 90.0, &bearing, nil),
		mln_status.OK,
	)
	testing.expect(t, bearing.has_bearing)
	testkit.expect_relative_eq(t, bearing.bearing, 90.0, epsilon = 1e-6)

	testing.expect_value(
		t,
		_export_mln_map_get_bearing_for_heading(map_, &snapshot_.view, &north_pole, 0.0, &bearing, nil),
		mln_status.OK,
	)
	testing.expect(t, !bearing.has_bearing)

	testing.expect_value(
		t,
		_export_mln_map_get_bearing_for_heading(map_, &snapshot_.view, nil, math.nan_f64(), &bearing, nil),
		mln_status.INVALID_ARGUMENT,
	)

	release_map(map_)
	release(runtime_)
}

@(test)
view__tests__world_points_round_trip_for_mercator_and_registered_projections :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)

	// 1. Mercator: (0°, 0°) -> (0.5, 0.5), world copy x=1.5 wraps to 0° or stays 360°.
	coords := [2]mln_lat_lng{{latitude = 0.0, longitude = 0.0}, {latitude = 0.0, longitude = 360.0}}
	world := [2]mln_world_point{{x = -1.0, y = -1.0}, {x = -1.0, y = -1.0}}
	testing.expect_value(
		t,
		_export_mln_map_world_points_for_lat_lngs(map_, nil, &coords[0], len(coords), &world[0], nil),
		mln_status.OK,
	)
	testkit.expect_relative_eq(t, world[0].x, 0.5, epsilon = 1e-12)
	testkit.expect_relative_eq(t, world[0].y, 0.5, epsilon = 1e-12)
	testkit.expect_relative_eq(t, world[1].x, 1.5, epsilon = 1e-12)
	testkit.expect_relative_eq(t, world[1].y, 0.5, epsilon = 1e-12)

	wrapped: [2]mln_lat_lng
	unwrapped: [2]mln_lat_lng
	testing.expect_value(
		t,
		_export_mln_map_lat_lngs_for_world_points(map_, nil, &world[0], len(world), true, &wrapped[0], nil),
		mln_status.OK,
	)
	testing.expect_value(
		t,
		_export_mln_map_lat_lngs_for_world_points(map_, nil, &world[0], len(world), false, &unwrapped[0], nil),
		mln_status.OK,
	)
	testkit.expect_relative_eq(t, wrapped[1].longitude, 0.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, unwrapped[1].longitude, 360.0, epsilon = 1e-12)

	// Rejects non-finite world point without writing output.
	bad := [1]mln_world_point{{x = math.nan_f64(), y = 0.5}}
	untouched := [1]mln_lat_lng{{latitude = -9.0, longitude = -9.0}}
	testing.expect_value(
		t,
		_export_mln_map_lat_lngs_for_world_points(map_, nil, &bad[0], len(bad), true, &untouched[0], nil),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, untouched[0].latitude, -9.0)

	// 2. Registered projection (`identity`: [-90, 90] -> [0, 1]).
	set_style(map_, `{"version":8,"projection":{"type":"identity"},"sources":{},"layers":[]}`)

	id_coord := mln_lat_lng {
		latitude  = 45.0,
		longitude = 45.0,
	}
	id_world: mln_world_point
	testing.expect_value(
		t,
		_export_mln_map_world_points_for_lat_lngs(map_, nil, &id_coord, 1, &id_world, nil),
		mln_status.OK,
	)
	testkit.expect_relative_eq(t, id_world.x, 0.75, epsilon = 1e-12)
	testkit.expect_relative_eq(t, id_world.y, 0.25, epsilon = 1e-12)

	id_back: mln_lat_lng
	testing.expect_value(
		t,
		_export_mln_map_lat_lngs_for_world_points(map_, nil, &id_world, 1, true, &id_back, nil),
		mln_status.OK,
	)
	testkit.expect_relative_eq(t, id_back.latitude, 45.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, id_back.longitude, 45.0, epsilon = 1e-12)

	release_map(map_)
	release(runtime_)
}

// A view's names are cut to fit and closed by a NUL, its focus and insets are
// checked by name, and only the bytes before a name's NUL count.
@(test)
port__view__a_view_is_checked_by_its_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	name: [MLN_PROJECTION_NAME_CAPACITY]u8
	for &byte_ in name {
		byte_ = 'x'
	}
	_, unterminated := read_projection_name(&name, "view.projection.to")
	if testing.expect(t, unterminated != nil) {
		testing.expect_value(t, unterminated.message, "view.projection.to must be NUL-terminated")
	}
	name[1] = 0
	name[2] = 0xFF
	read, read_err := read_projection_name(&name, "view.projection.to")
	defer mln_style.projection_name_destroy(&read)
	testing.expect(t, read_err == nil)
	testing.expect_value(t, mln_style.projection_name_as_str(&read), "x")
	name[0] = 0xFF
	_, malformed := read_projection_name(&name, "view.projection.to")
	if testing.expect(t, malformed != nil) {
		testing.expect_value(t, malformed.message, "view.projection.to must be valid UTF-8")
	}

	south := from_north_direction(mln_style.Pole.South)
	testing.expect_value(t, south.kind, mln_north_direction_kind.AT_POLE)
	testing.expect_value(t, south.data.pole, mln_pole.SOUTH)

	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	Case :: struct {
		edit:    proc(v: ^mln_map_view),
		message: string,
	}
	cases := [?]Case {
		{proc(v: ^mln_map_view) {}, ""},
		{proc(v: ^mln_map_view) {v.projection.from[0] = 0xFF}, "view.projection.from must be valid UTF-8"},
		{proc(v: ^mln_map_view) {v.camera.focus.x = 1.5}, "view camera focus must be within 0 and 1"},
		{
			proc(v: ^mln_map_view) {v.viewport.padding.top = -1.0},
			"view padding values must be finite and greater than or equal to 0",
		},
		{
			proc(v: ^mln_map_view) {v.viewport.north_orientation = mln_north_orientation(9)},
			"north_orientation 9 is invalid",
		},
		{
			proc(v: ^mln_map_view) {v.viewport.frustum_offset.left = -1.0},
			"view frustum offset values must be finite and greater than or equal to 0",
		},
		{
			proc(v: ^mln_map_view) {v.viewport.camera_projection.kind = mln_camera_projection_kind(9)},
			"camera_projection kind 9 is invalid",
		},
	}
	for c_, i in cases {
		saved := get_snapshot(map_).view
		c_.edit(&saved)
		coordinate: mln_lat_lng
		point: mln_projected_point
		err := mln_map_pixels_for_lat_lngs(map_, &saved, &coordinate, 1, &point)
		message := "" if err == nil else err.message
		testing.expectf(t, message == c_.message, "case %d: %q", i, message)
	}

	// Every viewport member of a saved view reaches its conversions: the map's
	// own view gives the same point as the view that names its settings.
	settings := sized(mln_map_options)
	settings.fields = {.PADDING, .NORTH_ORIENTATION, .FRUSTUM_OFFSET, .CENTER_CLAMPED_TO_GROUND, .CAMERA_PROJECTION}
	settings.padding = {
		top    = 1.0,
		left   = 2.0,
		bottom = 3.0,
		right  = 8.0,
	}
	settings.north_orientation = .RIGHT
	settings.frustum_offset = {
		top    = 2.0,
		left   = 4.0,
		bottom = 6.0,
		right  = 8.0,
	}
	settings.camera_projection.kind = .OBLIQUE
	settings.camera_projection.data.oblique.height_offset = {
		x = 0.25,
		y = -1.0,
	}
	applied := waiter_make()
	accepted := _export_mln_map_set_options(map_, &settings, &applied.descriptor, nil)
	testing.expect_value(t, accepted, mln_status.OK)
	testing.expect_value(t, waiter_status(applied), mln_status.OK)
	moved := get_snapshot(map_).view
	testing.expect_value(t, moved.viewport.padding, settings.padding)
	testing.expect_value(t, moved.viewport.north_orientation, mln_north_orientation.RIGHT)
	testing.expect_value(t, moved.viewport.frustum_offset, settings.frustum_offset)
	testing.expect(t, !moved.viewport.center_clamped_to_ground)
	testing.expect_value(t, moved.viewport.camera_projection.kind, mln_camera_projection_kind.OBLIQUE)
	testing.expect_value(t, moved.viewport.camera_projection.data.oblique, settings.camera_projection.data.oblique)
	settled := pixel(map_, nil, 10.0, 20.0)

	// Elsewhere, so that the saved view isn't the map's.
	settings.fields = {.PADDING, .NORTH_ORIENTATION}
	settings.padding = {}
	settings.north_orientation = .UP
	reset := waiter_make()
	accepted = _export_mln_map_set_options(map_, &settings, &reset.descriptor, nil)
	testing.expect_value(t, accepted, mln_status.OK)
	testing.expect_value(t, waiter_status(reset), mln_status.OK)
	testing.expect(t, pixel(map_, nil, 10.0, 20.0) != settled)
	saved := pixel(map_, &moved, 10.0, 20.0)
	testkit.expect_relative_eq(t, saved.x, settled.x, epsilon = 1e-9)
	testkit.expect_relative_eq(t, saved.y, settled.y, epsilon = 1e-9)

	release_map(map_)
	release(runtime_)
}
