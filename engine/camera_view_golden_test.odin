#+test
#+private file
package mln_engine

import "core:math"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// Each test draws the pseudo-random views that the oracle, the program that
// wrote the expected hashes, drew, in its order, and compares, per group of the
// procs of `View`, the hash of the results' bits with the oracle's.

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

hash_mat4 :: proc(h: ^Hash, m: matrix[4, 4]f64) {
	values := glam.d_mat4_to_cols_array(m)
	hash_f64s(h, ..values[:])
}

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

hash_result :: proc(h: ^Hash, l: mln_style.Lat_Lng, err: mln_style.Error) {
	if err == nil {
		hash_lat_lng(h, l)
		return
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	for c in transmute([]u8)strings.to_string(b) {
		hash_u64(h, u64(c))
	}
}

hash_north :: proc(h: ^Hash, north: mln_style.North_Direction) {
	switch n in north {
	case mln_style.North_Direction_Unavailable:
		hash_u64(h, 0)
	case f64:
		hash_u64(h, 1)
		hash_f64s(h, n)
	case mln_style.Pole:
		hash_u64(h, 2 if n == .North else 3)
	}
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
	pose.center_point.y = rng_f64(r, -0.5, 0.5)
	if rng_below(r, 2) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 4) == 0 {
		pose.scale = zoom_scale(f64(rng_below(r, 23)))
	} else {
		pose.scale = zoom_scale(rng_f64(r, -1.0, 22.0))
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

// The groups of procs that are hashed apart, as the oracle prints them.
Group :: enum {
	Area,
	Center,
	Scales,
	Distances,
	Far,
	Horizon,
	Matrix,
	Aligned,
	Up,
	Pose,
	Eye,
	Project,
	Unproject,
	Sight,
	North,
	Data,
	Converter,
}

VIEWS :: 50_000

// `projection` draws the projection of the next view, which owns it.
expect_views :: proc(t: ^testing.T, expected: [Group]Hash, projection: proc(r: ^Rng) -> View_Projection) {
	r := Rng(0x1234_5678_9abc_def1)
	h: [Group]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< VIEWS {
		defer free_all(context.temp_allocator)
		view := random_view(&r, projection(&r))
		defer view_destroy(&view)
		size := view_size(&view)
		near := view_center(&view, .Unwrapped)
		near_by := rng_below(&r, 2) == 0
		lat, lon: f64
		if near_by {
			lat = near.lat + rng_f64(&r, -2.0, 2.0) / view_scale(&view)
			lon = near.lon + rng_f64(&r, -2.0, 2.0) / view_scale(&view)
		} else {
			lat = rng_f64(&r, -90.0, 90.0)
			lon = rng_f64(&r, -500.0, 500.0)
		}
		place := mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		x := rng_f64(&r, -0.1, 1.1) * f64(size.width)
		y := rng_f64(&r, -0.1, 1.1) * f64(size.height)
		pixel := Screen_Coordinate{x, y}
		height := 0.0 if rng_below(&r, 2) == 0 else rng_f64(&r, -100.0, 3000.0)
		wrap_mode: mln_style.Wrap_Mode = .Wrapped if rng_below(&r, 2) == 0 else .Unwrapped

		hash_area(&h[.Area], &view, pixel)

		hash_lat_lng(&h[.Center], near)
		hash_lat_lng(&h[.Center], view_center(&view, .Wrapped))
		hash_lat_lng(&h[.Center], view_lat_lng_near_center(&view, &place))
		hash_f64s(&h[.Center], view_zoom(&view), view_world_copy_longitude(&view))
		hash_u64(&h[.Center], u64(view_integer_zoom(&view)))

		hash_f64s(
			&h[.Scales],
			f64(view_apparent_zoom(&view)),
			f64(view_ground_zoom(&view)),
			view_meters_per_pixel(&view),
			view_ground_meters_per_world_unit_at(&view, &place),
			view_meters_per_pixel_at(&view, &place),
		)

		hash_f64s(
			&h[.Distances],
			view_camera_to_center_distance(&view),
			view_camera_to_sea_level_distance(&view),
			view_mercator_horizon(&view),
			view_sky_horizon(&view),
		)

		hash_f64s(
			&h[.Far],
			view_near_z(&view),
			view_far_z(&view),
			view_ground_far_z(&view),
			view_sea_level_reach(&view),
		)

		hash_f64s(&h[.Horizon], view_horizon_near_z(&view))
		hash_u64(&h[.Horizon], u64(view_shows_horizon(&view)))

		hash_mat4(&h[.Matrix], view_projection_matrix_with(&view, view_near_z(&view), false))
		hash_mat4(&h[.Matrix], view_inverse_projection_matrix(&view))

		hash_mat4(&h[.Aligned], view_projection_matrix_with(&view, view_near_z(&view), true))

		pitch, roll := view_upright_pitch_and_roll(&view)
		up := view_up_the_map(&view)
		hash_f64s(&h[.Up], pitch, roll, view_upright_bearing_rad(&view), up.x, up.y)

		pose := view_camera_pose(&view)
		hash_f64s(&h[.Pose], pose.position.x, pose.position.y, pose.position.z)
		orientation := glam.d_quat_to_array(pose.orientation)
		hash_f64s(&h[.Pose], ..orientation[:])

		eye := view_eye_position(&view)
		hash_f64s(&h[.Eye], eye.x, eye.y, eye.z)
		for point in view_near_plane_points(&view) {
			hash_f64s(&h[.Eye], point.x, point.y, point.z)
		}

		world := mln_style.world_mapping_world_from_lat_lng(view_world(&view), &place)
		hash_project(&h[.Project], &view, &place, height, &world)

		hash_result(&h[.Unproject], view_screen_coordinate_to_lat_lng_at(&view, &pixel, height, wrap_mode))
		hash_result(&h[.Unproject], view_screen_coordinate_to_lat_lng(&view, &pixel, wrap_mode))
		tile := view_tile_at_pixel(&view, &pixel, view_integer_zoom(&view))
		hash_f64s(&h[.Unproject], tile.p.x, tile.p.y, tile.z)
		hash_u64(&h[.Unproject], u64(view_has_lat_lng_at(&view, &pixel, height)))

		sight_near, sight_far, sight := view_line_of_sight(&view, &pixel)
		hash_u64(&h[.Sight], u64(sight))
		if sight {
			hash_f64s(&h[.Sight], sight_near.x, sight_near.y, sight_near.z)
			hash_f64s(&h[.Sight], sight_far.x, sight_far.y, sight_far.z)
		}

		hash_north(&h[.North], view_north_direction(&view))
		hash_north(&h[.North], view_north_direction_at(&view, &place))
		bearing, has_bearing := view_bearing_for_heading_at(&view, &place, x)
		hash_u64(&h[.North], u64(has_bearing))
		hash_f64s(&h[.North], bearing if has_bearing else 0.0)

		data := view_projection_data(&view, Unwrapped_Tile_ID{})
		hash_mat4(&h[.Data], data.main_matrix)
		hash_mat4(&h[.Data], data.fallback_matrix)
		clip := data.clipping_plane
		hash_f64s(&h[.Data], clip.x, clip.y, clip.z, clip.w)

		hash_converter(&h[.Converter], &view, place, near, world, pixel, wrap_mode)
	}
	for hash, group in h {
		testing.expectf(
			t,
			testkit.golden_hash(hash, expected[group]),
			"%v: got %#16x, not %#16x",
			group,
			hash,
			expected[group],
		)
	}
}

hash_area :: proc(h: ^Hash, view: ^View, pixel: Screen_Coordinate) {
	area := view_visible_area(view)
	hash_f64s(h, area.left, area.top, area.right, area.bottom, screen_rect_width(&area), screen_rect_height(&area))
	focal := view_focal_point(view)
	offset := view_center_offset(view)
	hash_f64s(h, focal.x, focal.y, offset.x, offset.y)
	hash_u64(h, u64(screen_rect_contains(&area, pixel)))
	if centered, ok := screen_rect_centered_on(&area, pixel); ok {
		hash_f64s(h, centered.left, centered.top, centered.right, centered.bottom)
	}
}

hash_project :: proc(h: ^Hash, view: ^View, place: ^mln_style.Lat_Lng, height: f64, world: ^[2]f64) {
	point, depth := view_lat_lng_to_screen_coordinate_and_depth_at(view, place, height)
	hash_f64s(h, point.x, point.y, depth, view_max_pitch_scale_factor(view))
	at_sea_level := view_lat_lng_to_screen_coordinate(view, place)
	hash_f64s(h, at_sea_level.x, at_sea_level.y)
	hash_u64(h, u64(view_is_location_occluded_at(view, place, height)))
	flat := view_world_to_pixel(view, world)
	hash_f64s(h, flat.x, flat.y)
	hash_u64(h, u64(view_world_point_on_screen(view, world)))
}

hash_converter :: proc(
	h: ^Hash,
	view: ^View,
	place, near: mln_style.Lat_Lng,
	world: [2]f64,
	pixel: Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) {
	place, pixel := place, pixel
	converter := View_Converter {
		view = view_clone(view),
	}
	defer view_converter_destroy(&converter)
	located := view_converter_pixel_for_lat_lng(&converter, &place)
	hash_f64s(h, located.point.x, located.point.y, located.camera_distance)
	hash_u64(h, u64(located.occluded))
	if point, ok := projected_location_screen_point(&located); ok {
		hash_f64s(h, point.x, point.y)
	}
	focal := view_focal_point(view)
	if direction, ok := projected_location_direction_from(&located, &focal); ok {
		hash_f64s(h, direction.x, direction.y)
	}
	hash_north(h, view_converter_north_direction_at_pixel(&converter, &pixel))
	other := pixel / 500.0
	hash_result(h, view_converter_lat_lng_for_world(&converter, &other, wrap_mode))
	list, err := view_converter_lat_lngs_for_world_points(&converter, {world, other}, wrap_mode)
	defer delete(list)
	if err != nil {
		hash_result(h, {}, err)
	}
	for l in list {
		hash_lat_lng(h, l)
	}
	points := view_converter_world_points_for_lat_lngs(&converter, {place, near})
	defer delete(points, context.allocator)
	for p in points {
		hash_f64s(h, p.x, p.y)
	}
}

@(test)
port__camera_view__mercator_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(t, MERCATOR, proc(r: ^Rng) -> View_Projection {return view_projection_mercator()})
}

@(test)
port__camera_view__registered_projection_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(t, IDENTITY, proc(r: ^Rng) -> View_Projection {return view_projection_planar(identity())})
}

@(test)
port__camera_view__globe_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(t, GLOBE, proc(r: ^Rng) -> View_Projection {return view_projection_vertical_perspective()})
}

@(test)
port__camera_view__transition_views_match_rust :: proc(t: ^testing.T) {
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

// Which strong reference each handle holds, and which path of
// `view_replace` and the views derived from another keep a handle.
@(test)
port__camera_view__handles_share_and_replace_the_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Rng(7)
	view := random_view(&r, view_projection_planar(identity()))
	defer view_destroy(&view)

	shared := view_clone(&view)
	testing.expect(t, shared == view)
	testing.expect(t, view_equal(&shared, &view))

	// A shared view is replaced by a new one, which leaves the snapshot.
	params := view_params_clone(view_params(&view))
	params.pose.scale = 4.0
	view_replace(&view, params)
	testing.expect(t, shared != view)
	testing.expect(t, !view_equal(&shared, &view))
	view_destroy(&shared)
	testing.expect(t, shared == nil)
	view_destroy(&shared)

	// The only handle's is replaced in place, and its matrices follow.
	before, data := view_projection_matrix(&view), view
	next := view_params_clone(view_params(&view))
	next.pose.scale = 8.0
	view_replace(&view, next)
	testing.expect(t, view == data)
	testing.expect(t, view_projection_matrix(&view) != before)

	// A view that already is what is asked for is its own.
	flat := view_mercator(&view)
	testing.expect(t, flat == view)
	view_destroy(&flat)
	lower := view_with_min_content_elevation(&view, -9000.0)
	testing.expect(t, lower != view)
	testing.expect_value(t, view_params(&lower).min_content_elevation, -9000.0)
	same := view_with_min_content_elevation(&lower, -9000.0)
	testing.expect(t, same == lower)
	raised := view_with_min_content_elevation(&lower, math.nan_f64())
	testing.expect_value(t, view_params(&raised).min_content_elevation, 0.0)
	view_destroy(&raised)
	view_destroy(&same)
	view_destroy(&lower)

	// The empty default shows nothing.
	empty := view_default()
	defer view_destroy(&empty)
	testing.expect(t, !view_is_valid(&empty))
	testing.expect(t, view_projection_matrix(&empty) == {})
	public := view_map_view(&view, 2.0)
	testing.expect_value(t, public.extent, Logical_Extent{size = view_size(&view), scale_factor = 2.0})
	map_view_destroy(&public)
}

// A converter releases a ground of another world mapping, and the ground it
// had; a clone holds references of its own.
@(test)
port__camera_view__converter_releases_a_ground_of_another_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Rng(11)
	ground := plateau_create(0.5, 100.0)
	defer elevation_release(ground)
	view := random_view(&r, view_projection_planar(identity()))
	defer view_destroy(&view)
	params := view_params_clone(view_params(&view))
	params.terrain_min_elevation = 25.0
	view_replace(&view, params)

	converter := View_Converter {
		view = view_clone(&view),
	}
	converter.ground = elevation_retain(ground)
	defer view_converter_destroy(&converter)
	testing.expect_value(t, support.arc_strong_count(ground.owner), 2)
	clone := view_converter_clone(&converter)
	testing.expect_value(t, support.arc_strong_count(ground.owner), 3)
	testing.expect(t, clone.view == converter.view)
	view_converter_destroy(&clone)
	view_converter_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(ground.owner), 2)

	// The ground is Web Mercator's, the view the identity's: its planes fit
	// the flat map again.
	converter = view_converter_with_ground(converter, elevation_retain(ground))
	testing.expect(t, converter.ground == nil)
	testing.expect_value(t, support.arc_strong_count(ground.owner), 1)
	testing.expect_value(t, view_terrain_min_elevation(&converter.view), nil)
	testing.expect(t, converter.view != view)
	testing.expect_value(t, view_terrain_min_elevation(&view), 25.0)
}

// A converter keeps a ground of its view's world mapping and fits the view's
// planes to its lowest height under the center.
@(test)
port__camera_view__converter_fits_its_planes_to_its_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Rng(13)
	ground := flat(200.0, 150.0)
	defer elevation_release(ground)
	view := random_view(&r, view_projection_mercator())
	defer view_destroy(&view)
	converter := view_converter_with_ground(View_Converter{view = view_clone(&view)}, elevation_retain(ground))
	defer view_converter_destroy(&converter)
	testing.expect(t, converter.ground == ground)
	testing.expect_value(t, support.arc_strong_count(ground.owner), 2)
	testing.expect_value(t, view_terrain_min_elevation(&converter.view), 150.0)
	converter = view_converter_with_ground(converter, nil)
	testing.expect_value(t, support.arc_strong_count(ground.owner), 1)
	testing.expect_value(t, view_terrain_min_elevation(&converter.view), nil)
}

// What the oracle printed.

MERCATOR :: [Group]Hash {
	.Area      = 0x59a129762f340c29,
	.Center    = 0x669662833214ffa6,
	.Scales    = 0x90e283aeeb167f27,
	.Distances = 0xce1e07a27307fd8a,
	.Far       = 0x7039c6f61d066f3f,
	.Horizon   = 0xe7652a3039e8104d,
	.Matrix    = 0xb929c0e95156d89c,
	.Aligned   = 0x78264403369f7f49,
	.Up        = 0x78a4d66e1ca73491,
	.Pose      = 0x992093e16e7e4201,
	.Eye       = 0x908250085ad05b5c,
	.Project   = 0x2e37e4eac0448a3b,
	.Unproject = 0xf567b913155dd244,
	.Sight     = 0x7036a1c1c7100a0d,
	.North     = 0xa712ec0fde03ef6f,
	.Data      = 0x7ada76cbd8066b15,
	.Converter = 0x6c612081114c4ab6,
}

IDENTITY :: [Group]Hash {
	.Area      = 0x59a129762f340c29,
	.Center    = 0x40b861111e4963bf,
	.Scales    = 0x807e198d22a4bd2d,
	.Distances = 0x26c1d5c178acbb56,
	.Far       = 0x44e408a31c041d4b,
	.Horizon   = 0x915043a0c0a4796e,
	.Matrix    = 0x43d94f6f53d519f5,
	.Aligned   = 0xe2ed3ca834a3fad0,
	.Up        = 0x78a4d66e1ca73491,
	.Pose      = 0x8f3a9ac8c4c3b24c,
	.Eye       = 0xd5c6c3781d69a132,
	.Project   = 0x8ddbe747698d59a0,
	.Unproject = 0x1d73b34d54b11f0b,
	.Sight     = 0x690183a312177875,
	.North     = 0x3a2af106bb896b25,
	.Data      = 0xbabb3878f383274d,
	.Converter = 0xb43d387162491f43,
}

GLOBE :: [Group]Hash {
	.Area      = 0x59a129762f340c29,
	.Center    = 0xb0bcb438d6072aef,
	.Scales    = 0xbe1649468b12c55d,
	.Distances = 0xce1e07a27307fd8a,
	.Far       = 0x7039c6f61d066f3f,
	.Horizon   = 0x0798f1d3ce36b9ea,
	.Matrix    = 0xb929c0e95156d89c,
	.Aligned   = 0x78264403369f7f49,
	.Up        = 0x78a4d66e1ca73491,
	.Pose      = 0x992093e16e7e4201,
	.Eye       = 0xf05c1bf067718f42,
	.Project   = 0x0f20b077964c99bf,
	.Unproject = 0x0d7d60cd60e0aae2,
	.Sight     = 0xb2da5b69010df525,
	.North     = 0xc361b7bd439111c9,
	.Data      = 0xe7cab67598fc774a,
	.Converter = 0x80fcf290ccc5b998,
}

TRANSITION :: [Group]Hash {
	.Area      = 0xe4d2b7587148a732,
	.Center    = 0xc132569016c87417,
	.Scales    = 0xff931a6ea256b233,
	.Distances = 0x285e7eef11537edd,
	.Far       = 0x6a3463da6e0cdb17,
	.Horizon   = 0x84c22326eb5723b0,
	.Matrix    = 0xfa60b222974ea0ca,
	.Aligned   = 0x57ec56bebe86fe66,
	.Up        = 0x34ab1d9276ca6ff5,
	.Pose      = 0xa86ce9e308fd820c,
	.Eye       = 0xad976b671928f0af,
	.Project   = 0x2c78a08c9b4f8ede,
	.Unproject = 0x1ba4adf6fc1c5995,
	.Sight     = 0xb2da5b69010df525,
	.North     = 0xdd83b824659e6383,
	.Data      = 0x6d32a34033e76fe3,
	.Converter = 0x15ad2cc28954fc86,
}

// Ground `height` meters high in the west of the world, where a frame drew
// it, and none in the east.
Half_Ground :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	height:    f64,
	world:     mln_style.World_Mapping, // Owned.
}

@(rodata)
half_ground_vtable := Elevation_VTable {
	at = proc(
		self: ^Elevation,
		_: mln_style.Lat_Lng,
	) -> (
		meters: f64,
		ok: bool,
	) {return half_ground_height(self), true},
	min_at = proc(
		self: ^Elevation,
		_: mln_style.Lat_Lng,
	) -> (
		meters: f64,
		ok: bool,
	) {return half_ground_height(self), true},
	surface_at = proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
		if support.rem_euclid(world.x, 1.0) >= 0.5 {
			return 0, false
		}
		return half_ground_height(self), true
	},
	range = proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
		height := half_ground_height(self)
		return height, height, true
	},
	world = proc(self: ^Elevation) -> mln_style.World_Mapping {
		return mln_style.world_mapping_clone(&container_of(self, Half_Ground, "elevation").world)
	},
}

half_ground_height :: proc(self: ^Elevation) -> f64 {
	return container_of(self, Half_Ground, "elevation").height
}

// What a converter answers on a ground is what its view answers at the height
// that was drawn there, or at the center's altitude where none was.
@(test)
port__camera_view__a_converter_answers_on_its_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Rng(17)
	drawn, undrawn, hits, misses: int
	for i in 0 ..< 2000 {
		defer free_all(context.temp_allocator)
		projection: View_Projection
		switch i % 3 {
		case 0:
			projection = view_projection_mercator()
		case 1:
			projection = view_projection_vertical_perspective()
		case:
			// North turns with the longitude there.
			projection = view_projection_planar(mapping(north_polar_stereographic("polar")))
		}
		view := random_view(&r, projection)
		defer view_destroy(&view)
		ground := Half_Ground {
			height = rng_f64(&r, -100.0, 2000.0),
			world  = mln_style.world_mapping_clone(view_world(&view)),
		}
		shared := support.arc_create(ground, proc(self: ^Half_Ground) {
			mln_style.world_mapping_destroy(&self.world)
		})
		shared.elevation = {&shared.arc, &half_ground_vtable}
		converter := view_converter_with_ground(View_Converter{view = view_clone(&view)}, &shared.elevation)
		defer view_converter_destroy(&converter)
		on := &converter.view
		size := view_size(on)

		center := view_center(on, .Unwrapped)
		place := mln_style.lat_lng_saturating(
			center.lat + rng_f64(&r, -2.0, 2.0) / view_scale(on),
			center.lon + rng_f64(&r, -300.0, 300.0),
			.Unwrapped,
		)
		near := view_lat_lng_near_center(on, &place)
		height, ok := view_converter_elevation(&converter, &place)
		drawn_height, was_drawn := view_drawn_height_at(on, &place, converter.ground)
		testing.expect(t, ok == was_drawn && height == drawn_height)
		if ok {
			drawn += 1
		} else {
			undrawn += 1
			height = view_center_altitude(on)
		}
		located := view_converter_pixel_for_lat_lng(&converter, &place)
		point, depth := view_lat_lng_to_screen_coordinate_and_depth_at(on, &near, height)
		expect_bits(t, located.point.x, point.x)
		expect_bits(t, located.point.y, point.y)
		expect_bits(t, located.camera_distance, depth)
		testing.expect_value(t, located.occluded, view_is_location_occluded_at(on, &near, height))
		testing.expect_value(t, view_converter_is_location_occluded(&converter, &place), located.occluded)

		pixel := Screen_Coordinate{rng_f64(&r, 0.0, 1.0) * f64(size.width), rng_f64(&r, 0.0, 1.0) * f64(size.height)}
		wrap_mode: mln_style.Wrap_Mode = .Wrapped if rng_below(&r, 2) == 0 else .Unwrapped
		under, err := view_converter_lat_lng_for_pixel(&converter, &pixel, wrap_mode)
		expected: mln_style.Lat_Lng
		expected_err: mln_style.Error
		// What `north_direction_at_pixel` looks at: the hit's own place.
		north: mln_style.North_Direction = mln_style.North_Direction_Unavailable{}
		if hit, met := view_ground_at_pixel(on, &pixel, converter.ground); met {
			hits += 1
			expected = ground_hit_location(&hit, view_world(on), wrap_mode)
			unwrapped := ground_hit_location(&hit, view_world(on), .Unwrapped)
			north = view_north_direction_at(on, &unwrapped)
		} else {
			misses += 1
			altitude := view_center_altitude(on)
			expected, expected_err = view_screen_coordinate_to_lat_lng_at(on, &pixel, altitude, wrap_mode)
			unwrapped, unwrapped_err := view_screen_coordinate_to_lat_lng_at(on, &pixel, altitude, .Unwrapped)
			if unwrapped_err == nil {
				north = view_north_direction_at(on, &unwrapped)
			}
		}
		testing.expect_value(t, err == nil, expected_err == nil)
		expect_bits(t, under.lat, expected.lat)
		expect_bits(t, under.lon, expected.lon)
		if mln_style.size_is_empty(size) && !view_is_globe(on) {
			north = mln_style.North_Direction_Unavailable{}
		}
		testing.expect_value(t, view_converter_north_direction_at_pixel(&converter, &pixel), north)
	}
	testing.expectf(
		t,
		min(drawn, undrawn, hits, misses) > 100,
		"%d drawn, %d not, %d hits, %d misses",
		drawn,
		undrawn,
		hits,
		misses,
	)
}

// Every NaN equal to every NaN.
expect_bits :: proc(t: ^testing.T, got, expected: f64, loc := #caller_location) {
	same := transmute(u64)got == transmute(u64)expected || math.is_nan(got) && math.is_nan(expected)
	testing.expectf(t, same, "%v != %v", got, expected, loc = loc)
}
