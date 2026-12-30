#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// Each test draws the pseudo-random views, places and pixels that the oracle,
// the program that wrote the expected hashes, drew, in its order, and compares,
// per function, the hash of the results' bits with the oracle's.

// The generator of the views that the oracle draws too.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// FNV-1a of a group's results.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

hash_bool :: proc(h: ^Hash, value: bool) {
	hash_u64(h, u64(value))
}

hash_mat4 :: proc(h: ^Hash, m: matrix[4, 4]f64) {
	values := glam.d_mat4_to_cols_array(m)
	hash_f64s(h, ..values[:])
}

hash_vec3 :: proc(h: ^Hash, v: [3]f64) {
	hash_f64s(h, v.x, v.y, v.z)
}

hash_vec4 :: proc(h: ^Hash, v: [4]f64) {
	hash_f64s(h, v.x, v.y, v.z, v.w)
}

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

hash_maybe_lat_lng :: proc(h: ^Hash, lat_lng: mln_style.Lat_Lng, ok: bool) {
	hash_bool(h, ok)
	if ok {
		hash_lat_lng(h, lat_lng)
	}
}

hash_camera :: proc(h: ^Hash, camera: Center_And_Bearing) {
	hash_lat_lng(h, camera.center)
	hash_f64s(h, camera.bearing)
}

hash_projected :: proc(h: ^Hash, p: Projected_Tile_Point) {
	hash_f64s(h, p.point.x, p.point.y, p.signed_distance_from_camera)
	hash_bool(h, p.occluded)
}

random_insets :: proc(r: ^Rng) -> Edge_Insets {
	if rng_below(r, 2) == 0 {
		return {}
	}
	top := rng_f64(r, 0.0, 100.0)
	left := rng_f64(r, 0.0, 100.0)
	bottom := rng_f64(r, 0.0, 100.0)
	right := rng_f64(r, 0.0, 100.0)
	return Edge_Insets{top = top, left = left, bottom = bottom, right = right}
}

// Takes ownership of `projection`.
random_view :: proc(r: ^Rng, projection: View_Projection) -> View {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = projection
	width := u32(1 + rng_below(r, 2000))
	height := u32(1 + rng_below(r, 1500))
	params.size = {0, height} if rng_below(r, 50) == 0 else {width, height}
	params.padding = random_insets(r)
	params.frustum_offset = random_insets(r)
	switch rng_below(r, 8) {
	case 0:
		params.north_orientation = .Rightwards
	case 1:
		params.north_orientation = .Downwards
	case 2:
		params.north_orientation = .Leftwards
	}
	if rng_below(r, 5) == 0 {
		x := rng_f64(r, -1.0, 1.0)
		y := rng_f64(r, -1.0, 1.0)
		params.camera_projection = Camera_Projection_Oblique {
			height_offset = {x, y},
		}
	}
	if rng_below(r, 3) == 0 {
		params.terrain_min_elevation = rng_f64(r, -400.0, 3000.0)
	}
	if rng_below(r, 3) == 0 {
		params.min_content_elevation = rng_f64(r, -5000.0, 0.0)
	}
	pose := &params.pose
	if rng_below(r, 2) == 0 {
		x := rng_f64(r, 0.0, 1.0)
		y := rng_f64(r, 0.0, 1.0)
		pose.focus = Focus{x, y}
	}
	pose.center_point.x = rng_f64(r, -1.2, 1.2)
	if rng_below(r, 4) == 0 {
		pose.center_point.y = rng_f64(r, -1.5, 1.5)
	} else {
		pose.center_point.y = rng_f64(r, -0.5, 0.5)
	}
	if rng_below(r, 2) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 4) == 0 {
		pose.scale = zoom_scale(f64(rng_below(r, 23)))
	} else if rng_below(r, 3) == 0 {
		pose.scale = zoom_scale(rng_f64(r, -1.0, 22.0))
	} else {
		pose.scale = zoom_scale(rng_f64(r, -1.0, 6.0))
	}
	if rng_below(r, 3) != 0 {
		pose.bearing = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 4) != 0 {
		pose.pitch = rng_f64(r, -0.4, 1.56)
	}
	if rng_below(r, 3) == 0 {
		pose.roll = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 2) == 0 {
		pose.fov = rng_f64(r, 0.05, 2.5)
	}
	return view_make(params)
}

// The functions that are hashed apart, as the oracle prints them.
Function :: enum {
	Scales,
	Matrix,
	Plane,
	Position,
	Angles,
	Data,
	Project,
	Drawn,
	Vector,
	Location,
	World,
	Surface,
	Hits,
	Pivot,
	Unproject,
	Screen,
	Hides,
	Center,
	Zoom,
	Zoom_Free,
	Max_Latitude,
	Pan,
	Drag_Camera,
	Trackball,
	Turn,
	Fling,
	Between,
	Drag_Center,
	Holding,
	Paced,
}

VIEWS :: 50_000

// What each function of a view is asked about, drawn as the oracle draws it.
Case :: struct {
	near, place:       mln_style.Lat_Lng,
	pixel:             Screen_Coordinate,
	height:            f64,
	wrap_mode:         mln_style.Wrap_Mode,
	tile:              Unwrapped_Tile_ID,
	point:             [2]f64,
	elevation, radius: f64,
	dx, dy:            f64,
	delta:             Screen_Coordinate,
	zoom_delta, t:     f64,
}

random_case :: proc(r: ^Rng, view: ^View) -> (given: Case) {
	size := view_size(view)
	given.near = view_center(view, .Unwrapped)
	near_by := rng_below(r, 2) == 0
	lat, lon: f64
	if near_by {
		lat = given.near.lat + rng_f64(r, -60.0, 60.0) / view_scale(view)
		lon = given.near.lon + rng_f64(r, -60.0, 60.0) / view_scale(view)
	} else {
		lat = rng_f64(r, -90.0, 90.0)
		lon = rng_f64(r, -500.0, 500.0)
	}
	if rng_below(r, 16) == 0 {
		lat = 90.0
	}
	given.place = mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
	given.radius = view_globe_radius(view)
	focal := view_focal_point(view)
	if rng_below(r, 2) == 0 {
		given.pixel.x = focal.x + rng_f64(r, -0.7, 0.7) * given.radius
		given.pixel.y = focal.y + rng_f64(r, -0.7, 0.7) * given.radius
	} else {
		given.pixel.x = rng_f64(r, -0.1, 1.1) * f64(size.width)
		given.pixel.y = rng_f64(r, -0.1, 1.1) * f64(size.height)
	}
	given.height = 0.0 if rng_below(r, 2) == 0 else rng_f64(r, -100.0, 3000.0)
	given.wrap_mode = .Wrapped if rng_below(r, 2) == 0 else .Unwrapped
	z := u8(rng_below(r, 6))
	x := i64(rng_below(r, u64(1) << z))
	y := i64(rng_below(r, u64(1) << z))
	given.tile = unwrapped_tile_id_make(z, x, y)
	given.point.x = rng_f64(r, -100.0, 8292.0)
	given.point.y = rng_f64(r, -100.0, 8292.0)
	given.elevation = 0.0 if rng_below(r, 2) == 0 else rng_f64(r, -100.0, 100_000.0)
	given.dx = rng_f64(r, -1.0, 1.0)
	given.dy = rng_f64(r, -1.0, 1.0)
	reach := f64(500.0) if rng_below(r, 3) == 0 else f64(20.0)
	given.delta = {given.dx * reach, given.dy * reach}
	given.zoom_delta = 0.0 if rng_below(r, 8) == 0 else rng_f64(r, -1.5, 1.5)
	given.t = rng_f64(r, -0.2, 1.2)
	return given
}

// `projection` draws the projection of the next view, which owns it.
expect_views :: proc(t: ^testing.T, expected: [Function]Hash, projection: proc(r: ^Rng) -> View_Projection) {
	r := Rng(0x1234_5678_9abc_def1)
	h: [Function]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< VIEWS {
		defer free_all(context.temp_allocator)
		view := random_view(&r, projection(&r))
		defer view_destroy(&view)
		given := random_case(&r, &view)
		hash_matrices(&h, &view, &given)
		hash_places(&h, &view, &given)
		hash_cameras(&h, &view, &given, &r)
	}
	for hash, function in h {
		testing.expectf(
			t,
			testkit.golden_hash(hash, expected[function]),
			"%v: got %#16x, not %#16x",
			function,
			hash,
			expected[function],
		)
	}
}

hash_matrices :: proc(h: ^[Function]Hash, view: ^View, given: ^Case) {
	hash_f64s(
		&h[.Scales],
		vertical_perspective_projection_globe_radius_at(view_apparent_zoom(view)),
		vertical_perspective_projection_planet_scale(given.place.lat),
		vertical_perspective_projection_near_z(view),
	)
	hash_f64s(
		&h[.Scales],
		vertical_perspective_projection_map_aligned_scale(view),
		vertical_perspective_projection_pixel_scale(view),
	)
	hash_f64s(&h[.Scales], vertical_perspective_projection_map_aligned_scale_at(view, &given.point, given.tile))
	hash_mat4(&h[.Matrix], vertical_perspective_projection_globe_view_projection_matrix(view, given.radius))
	hash_vec4(&h[.Plane], vertical_perspective_projection_clipping_plane(view, given.radius))
	hash_vec3(&h[.Position], vertical_perspective_projection_camera_position(view, given.radius))
	hash_vec3(&h[.Angles], vertical_perspective_projection_tile_coordinates_to_sphere(&given.point, given.tile))

	mercator := view_projection_matrix_with(view, view_near_z(view), false)
	data := vertical_perspective_projection_projection_data(view, given.tile, &mercator)
	hash_mat4(&h[.Data], data.main_matrix)
	hash_mat4(&h[.Data], data.fallback_matrix)
	hash_vec4(&h[.Data], data.tile_mercator_coords)
	hash_vec4(&h[.Data], data.clipping_plane)
	hash_f64s(&h[.Data], data.projection_transition, data.depth_offset, data.translate.x, data.translate.y)
	hash_vec3(&h[.Data], data.camera_position)
	hash_vec3(&h[.Data], data.sphere_anchor)
	hash_vec4(&h[.Data], data.sphere_anchor_angles)
	hash_projected(
		&h[.Project],
		vertical_perspective_projection_project_tile_point(&data, given.tile, &given.point, given.elevation),
	)
	hash_projected(
		&h[.Drawn],
		vertical_perspective_projection_drawn_tile_point(&data, given.tile, &given.point, given.elevation),
	)
}

hash_places :: proc(h: ^[Function]Hash, view: ^View, given: ^Case) {
	vector := vertical_perspective_projection_surface_vector(&given.place)
	hash_vec3(&h[.Vector], vector)
	hash_maybe_lat_lng(&h[.Location], vertical_perspective_projection_surface_vector_to_lat_lng(vector))
	world, has_world := vertical_perspective_projection_sphere_point_to_world(
		view,
		vector * (1.0 + given.elevation / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS),
	)
	hash_bool(&h[.World], has_world)
	hash_vec3(&h[.World], world)

	hash_vec3(
		&h[.Surface],
		vertical_perspective_projection_screen_coordinate_to_surface(view, &given.pixel, given.height),
	)
	hash_bool(
		&h[.Hits],
		vertical_perspective_projection_screen_coordinate_hits_globe(view, &given.pixel, given.height),
	)
	for changes_pitch in ([2]bool{false, true}) {
		pivot, pivots := vertical_perspective_projection_conditioned_pivot_anchor(
			view,
			&given.pixel,
			given.height,
			changes_pitch,
		)
		hash_bool(&h[.Pivot], pivots)
		hash_f64s(&h[.Pivot], pivot.x, pivot.y)
	}
	hash_maybe_lat_lng(
		&h[.Unproject],
		vertical_perspective_projection_screen_coordinate_to_lat_lng(
			view,
			&given.pixel,
			given.height,
			given.wrap_mode,
		),
	)
	at, clip := vertical_perspective_projection_lat_lng_to_screen_coordinate(view, &given.place, given.height)
	hash_f64s(&h[.Screen], at.x, at.y)
	hash_vec4(&h[.Screen], clip)
	hash_bool(&h[.Hides], vertical_perspective_projection_hides(view, &given.place, given.height))
	hash_maybe_lat_lng(
		&h[.Center],
		vertical_perspective_projection_center_for_location_at_point(view, &given.place, &given.pixel, given.height),
	)
}

hash_cameras :: proc(h: ^[Function]Hash, view: ^View, given: ^Case, r: ^Rng) {
	for free_bearing in ([2]bool{false, true}) {
		hash := &h[.Zoom_Free] if free_bearing else &h[.Zoom]
		center, bearing, zooms := vertical_perspective_projection_zoom_around_point(
			view,
			&given.pixel,
			&given.place,
			given.height,
			given.zoom_delta,
			free_bearing,
		)
		hash_bool(hash, zooms)
		if zooms {
			hash_lat_lng(hash, center)
			hash_bool(hash, bearing != nil)
			hash_f64s(hash, bearing.? or_else 0.0)
		}
	}

	hash_f64s(
		&h[.Max_Latitude],
		vertical_perspective_projection_max_latitude(view_size(view), view_apparent_zoom(view)),
	)
	hash_lat_lng(&h[.Pan], vertical_perspective_projection_pan_center(view, &given.delta))
	dragged := vertical_perspective_projection_drag_camera(view, &given.pixel, &given.delta, given.height)
	hash_camera(&h[.Drag_Camera], dragged)

	to := given.pixel + given.delta
	hold := vertical_perspective_projection_trackball_grab(view, &given.pixel, given.height)
	defer trackball_hold_destroy(&hold)
	held, holds := vertical_perspective_projection_trackball_drag(&hold, &to, given.height, &given.place)
	hash_bool(&h[.Trackball], holds)
	if holds {
		hash_camera(&h[.Trackball], held)
	}

	length := support.hypot(given.dx, given.dy)
	direction := Screen_Coordinate{given.dx / length, given.dy / length}
	turn_at_point := rng_below(r, 4) != 0
	turn, turns := vertical_perspective_projection_drag_turn(
		view,
		&given.pixel if turn_at_point else nil,
		&direction,
		given.height,
	)
	hash_bool(&h[.Turn], turns)
	if turns {
		hash_f64s(&h[.Turn], turn.radians_per_pixel)
		hash_camera(&h[.Turn], vertical_perspective_projection_turn_camera(view, &turn, given.t))
	}

	offset := given.delta
	if rng_below(r, 20) == 0 {
		offset = {}
	}
	hash_camera(&h[.Fling], vertical_perspective_projection_fling_camera(view, &given.pixel, &offset))
	from := Center_And_Bearing {
		center  = given.near,
		bearing = given.pixel.x,
	}
	hash_camera(&h[.Between], vertical_perspective_projection_interpolate_camera(&from, &dragged, given.t))
	hash_lat_lng(
		&h[.Drag_Center],
		vertical_perspective_projection_drag_center(view, &given.pixel, &given.delta, given.height),
	)
	hash_maybe_lat_lng(
		&h[.Holding],
		vertical_perspective_projection_drag_center_holding(view, &given.place, &given.pixel, given.height),
	)
	delta_latitude := given.place.lat - given.near.lat
	hash_lat_lng(
		&h[.Paced],
		vertical_perspective_projection_interpolate_lat_lng(&given.near, delta_latitude, given.pixel.x, given.t),
	)
	hash_f64s(
		&h[.Paced],
		vertical_perspective_projection_difference_of_angles_degrees(given.near.lon, given.place.lon),
		vertical_perspective_projection_surface_distance_pixels(given.radius, &given.near, &given.place),
	)
}

@(test)
port__camera_vertical_perspective_projection__globe_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(t, GLOBE, proc(r: ^Rng) -> View_Projection {return view_projection_vertical_perspective()})
}

@(test)
port__camera_vertical_perspective_projection__transition_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(t, TRANSITION, proc(r: ^Rng) -> View_Projection {
		transition := rng_f64(r, 0.0, 1.0)
		projection, _ := view_projection_between(
			mln_style.map_projection_mercator(),
			mln_style.map_projection_vertical_perspective(),
			transition,
		)
		return projection
	})
}

// A hold and its clone each keep the view of the start of the drag, through
// the drop of the view they came from.
@(test)
port__camera_vertical_perspective_projection__trackball_holds_keep_their_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Rng(7)
	view := random_view(&r, view_projection_vertical_perspective())
	start := view
	point := view_focal_point(&view)
	near := view_center(&view, .Unwrapped)
	hold := vertical_perspective_projection_trackball_grab(&view, &point, 0.0)
	view_destroy(&view)

	clone := trackball_hold_clone(&hold)
	testing.expect(t, hold.start == start)
	testing.expect(t, clone.start == start)
	trackball_hold_destroy(&hold)
	testing.expect(t, hold == {})
	trackball_hold_destroy(&hold)

	// Back where it was grabbed, the camera is the one the drag started from.
	camera, holds := vertical_perspective_projection_trackball_drag(&clone, &point, 0.0, &near)
	testing.expect(t, holds)
	testkit.expect_abs_diff_eq(t, camera.center.lat, near.lat, epsilon = 1e-9)
	trackball_hold_destroy(&clone)
	testing.expect(t, clone == {})
}

// The branches that the random views don't reach: points that are no location,
// angles half a turn apart, an anchor of a flat view or off the planet, a zoom
// around a pole straight up from the center, which keeps the center's meridian,
// and a camera over a pole, whose longitude stays. The bits are the oracle's.
@(test)
port__camera_vertical_perspective_projection__edges_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A view 800 by 600 at zoom 2 over (`lat`, `lng`); takes ownership of
	// `projection`.
	over :: proc(projection: View_Projection, lat, lng: f64) -> View {
		params := view_params_make()
		view_projection_destroy(&params.projection)
		params.projection = projection
		params.size = {800, 600}
		center := mln_style.lat_lng_saturating(lat, lng, .Unwrapped)
		params.pose.center_point = mln_style.world_mapping_project_from_center(
			view_projection_world(&params.projection),
			&center,
			1.0 / mln_style.TILE_SIZE_D,
		)
		params.pose.scale = 4.0
		return view_make(params)
	}
	expect_bits :: proc(t: ^testing.T, value: f64, bits_: u64, loc := #caller_location) {
		testing.expectf(
			t,
			testkit.golden_float(value, transmute(f64)bits_),
			"%v (%#x), not %#x",
			value,
			transmute(u64)value,
			bits_,
			loc = loc,
		)
	}
	globe := over(view_projection_vertical_perspective(), 40.0, 10.0)
	defer view_destroy(&globe)
	expect_absent(t, vertical_perspective_projection_sphere_point_to_world(&globe, math.nan_f64()))
	expect_absent(t, vertical_perspective_projection_sphere_point_to_world(&globe, {}))

	testing.expect_value(t, vertical_perspective_projection_difference_of_angles_degrees(0.0, 180.0), -180.0)
	testing.expect_value(t, vertical_perspective_projection_difference_of_angles_degrees(180.0, 0.0), 180.0)
	testing.expect_value(t, vertical_perspective_projection_difference_of_angles_degrees(350.0, 10.0), 20.0)
	testing.expect_value(t, vertical_perspective_projection_difference_of_angles_degrees(25.0, 25.0), 0.0)

	flat := over(view_projection_mercator(), 40.0, 10.0)
	defer view_destroy(&flat)
	anchor := Screen_Coordinate{-5000.0, 20.0}
	expect_present(t, vertical_perspective_projection_conditioned_pivot_anchor(&flat, &anchor, 0.0, true), anchor)
	expect_absent(t, vertical_perspective_projection_conditioned_pivot_anchor(&globe, &anchor, 0.0, true))

	pole := over(view_projection_vertical_perspective(), 90.0, 0.0)
	defer view_destroy(&pole)
	testing.expect_value(t, view_center(&pole, .Unwrapped).lat, 90.0)
	focal := view_focal_point(&pole)
	expect_absent(t, vertical_perspective_projection_conditioned_pivot_anchor(&pole, &focal, 0.0, false))

	north := over(view_projection_vertical_perspective(), 70.0, 0.0)
	defer view_destroy(&north)
	above := Screen_Coordinate{400.0, 250.0}
	Zoom :: struct {
		delta, lng: f64,
	}
	for zoom in ([]Zoom{{0.5, 37.0}, {-0.5, 37.0}, {0.5, -120.0}}) {
		location := mln_style.lat_lng_saturating(90.0, zoom.lng, .Unwrapped)
		center, bearing, zooms := vertical_perspective_projection_zoom_around_point(
			&north,
			&above,
			&location,
			0.0,
			zoom.delta,
			false,
		)
		testing.expect(t, zooms && bearing == nil)
		expect_bits(t, center.lat, 0x4055bf3e57527c9e)
		expect_bits(t, center.lon, 0)
	}

	Over_Pole :: struct {
		lat:     f64,
		bearing: u64,
	}
	for c in ([]Over_Pole{{90.0, 0x4038ffffffffffff}, {-90.0, 0x4039000000000002}}) {
		camera := Center_And_Bearing {
			center  = mln_style.lat_lng_saturating(c.lat, 30.0, .Unwrapped),
			bearing = 25.0,
		}
		between := vertical_perspective_projection_interpolate_camera(&camera, &camera, 0.5)
		testing.expect_value(t, between.center.lat, c.lat)
		testing.expect_value(t, between.center.lon, 30.0)
		expect_bits(t, between.bearing, c.bearing)
	}
}

// What the oracle prints.

GLOBE :: [Function]Hash {
	.Scales       = 0x1dfb6823c6bf09a7,
	.Matrix       = 0x58836dceda2b5711,
	.Plane        = 0xc8bdac61b3ff7164,
	.Position     = 0x8d148a93463d9d60,
	.Angles       = 0x0be3539a8f9394c0,
	.Data         = 0x61de1e6089c1368a,
	.Project      = 0x19921d4da2e56247,
	.Drawn        = 0x19921d4da2e56247,
	.Vector       = 0xc373b7227f6812eb,
	.Location     = 0xa13ffb4f11143be9,
	.World        = 0xa134e8798fdfe1cd,
	.Surface      = 0xd1f83c7d56fc1ed1,
	.Hits         = 0xe9757a1f5d968825,
	.Pivot        = 0xd8dd0234decfafb1,
	.Unproject    = 0xff63f12ddddfdc80,
	.Screen       = 0x8a720e196a5fdefa,
	.Hides        = 0x5ce789360cfbe584,
	.Center       = 0xa8b88bb5151e9296,
	.Zoom         = 0x9e836173b18623c8,
	.Zoom_Free    = 0x1425dbed8937d458,
	.Max_Latitude = 0xc7d96a6d390d9719,
	.Pan          = 0xd3449e2e4b94d77c,
	.Drag_Camera  = 0x54110ef3f411ebc1,
	.Trackball    = 0x5dac19c0ee115c37,
	.Turn         = 0xc1c2587a30502bb0,
	.Fling        = 0xd16879089f09890e,
	.Between      = 0x3771aaf8135ade8d,
	.Drag_Center  = 0xa823539cee50ccb8,
	.Holding      = 0x40884ac4bf3b9c9b,
	.Paced        = 0x6ac6a0117e1656bc,
}

TRANSITION :: [Function]Hash {
	.Scales       = 0xe3d23b360154a8d7,
	.Matrix       = 0xe7ddfd68620372b6,
	.Plane        = 0x2195cd3c33bf9322,
	.Position     = 0x94e09250b96db850,
	.Angles       = 0xd7b328d56958523c,
	.Data         = 0xf8796620b7962d52,
	.Project      = 0x5de83eb5ec8c8740,
	.Drawn        = 0xaa6dafb649f3edd3,
	.Vector       = 0xa6e48fd008831300,
	.Location     = 0x38968071733aa5cd,
	.World        = 0x0dd1af93324f8a97,
	.Surface      = 0xc158a21d04ab45ef,
	.Hits         = 0x0f50ec01b183e8c4,
	.Pivot        = 0x8591bedd6653c286,
	.Unproject    = 0xbcff84ab43888339,
	.Screen       = 0x2e894b905875c894,
	.Hides        = 0x41146920b4af1ea5,
	.Center       = 0x41a5b134751116e6,
	.Zoom         = 0x7f0cfe9016f0ad11,
	.Zoom_Free    = 0x33375db4bc6c3526,
	.Max_Latitude = 0xd3dbd3ec27e20e60,
	.Pan          = 0x3ea0b70a65a306c3,
	.Drag_Camera  = 0x91e32eed130c0502,
	.Trackball    = 0xdd5ee62b8eb79ae7,
	.Turn         = 0xe0137bfe139e990e,
	.Fling        = 0x7100ead831c0a718,
	.Between      = 0x2b196a7d250b90da,
	.Drag_Center  = 0x2c0e1e96fe049508,
	.Holding      = 0x974917dfbd23487e,
	.Paced        = 0xebb02153d874eada,
}
