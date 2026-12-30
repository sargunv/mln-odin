#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import glam "mln:third_party/glam"

// The latitude and longitude that the views look at.
CENTER :: [2]f64{46.5, 7.9}

lat_lng :: proc(latitude, longitude: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "%v, %v is no location", latitude, longitude)
	return location
}

// The Web Mercator point at zoom 0 of `location`.
world :: proc(location: ^mln_style.Lat_Lng) -> [2]f64 {
	return mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, location)
}

// The world's y at `px` pixels at zoom 13 south of `CENTER`.
south_of_center :: proc(px: f64) -> f64 {
	center := lat_lng(CENTER.x, CENTER.y)
	return world(&center).y + px / world_size(zoom_scale(13.0))
}

zoom_scale :: proc(zoom: f64) -> f64 {
	return math.pow(f64(2.0), zoom)
}

// Ground drawn as `surface` says, between the heights of `range`.
Ground :: struct {
	elevation: Elevation, // On the stack: no owner.
	surface:   proc(world_: [2]f64) -> (meters: f64, ok: bool),
	range:     [2]f64,
}

@(rodata)
ground_vtable := Elevation_VTable {
	at         = ground_at,
	min_at     = ground_min_at,
	surface_at = ground_surface_at,
	range      = ground_range,
}

ground_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	ground := container_of(self, Ground, "elevation")
	location := location
	return ground.surface(world(&location))
}

ground_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	ground := container_of(self, Ground, "elevation")
	return ground.range[0], true
}

ground_surface_at :: proc(self: ^Elevation, world_: [2]f64) -> (meters: f64, ok: bool) {
	ground := container_of(self, Ground, "elevation")
	return ground.surface(world_)
}

ground_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	ground := container_of(self, Ground, "elevation")
	return ground.range[0], ground.range[1], true
}

// Ground 1000 m high with a ridge 600 m higher across it, 150 pixels
// north of the center at zoom 13.
ridge :: proc() -> Ground {
	surface :: proc(world_: [2]f64) -> (meters: f64, ok: bool) {
		across := (world_.y - south_of_center(-150.0)) / (south_of_center(80.0) - south_of_center(0.0))
		return 1000.0 + 600.0 * math.exp(-across * across), true
	}
	return Ground{elevation = {vtable = &ground_vtable}, surface = surface, range = {1000.0, 1600.0}}
}

// A 512 px square view of `CENTER` at zoom 13, looking north at
// `pitch` degrees, with its far plane reaching down to `lowest`. Free it with
// `view_destroy`.
view :: proc(pitch, center_altitude, lowest: f64) -> View {
	camera := CAMERA_DEFAULT
	camera.center = lat_lng(CENTER.x, CENTER.y)
	camera.center_altitude = center_altitude
	camera.zoom = 13.0
	camera.pitch = pitch
	camera.fov = 36.87
	map_view := Map_View {
		camera = camera,
		extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
		viewport = VIEWPORT_DEFAULT,
		projection = view_projection_mercator(),
	}
	defer map_view_destroy(&map_view)
	state, err := map_view_to_state(&map_view)
	defer transform_state_destroy(&state)
	fmt.assertf(err == nil, "no state for the view")
	transform_state_set_terrain_min_elevation(&state, lowest)
	return view_clone(&state.view)
}

// Points across the view, y down, every 32 pixels from 16.
pixels :: proc() -> (points: [16 * 16]Screen_Coordinate) {
	for row in 0 ..< 16 {
		for column in 0 ..< 16 {
			points[row * 16 + column] = {16.0 + 32.0 * f64(column), 16.0 + 32.0 * f64(row)}
		}
	}
	return points
}

// Fails unless `hit` draws at `pixel`, within 0.01 px.
assert_draws_at :: proc(
	t: ^testing.T,
	view_: ^View,
	hit: ^Ground_Hit,
	pixel: ^Screen_Coordinate,
	loc := #caller_location,
) {
	location := ground_hit_location(hit, view_world(view_), .Unwrapped)
	drawn := view_lat_lng_to_screen_coordinate_at(view_, &location, hit.height)
	off := linalg.length(drawn - pixel^)
	testing.expectf(t, off < 0.01, "%v draws %v px from %v", hit^, off, pixel^, loc = loc)
}

// A ray meets the ground where it draws: the hit draws back at its pixel,
// at the height of the surface there, and the line of sight is above the
// ground all the way to it, over the ridge too.
@(test)
camera__ground__ground_test__a_ray_meets_a_ridge_where_it_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := ridge()
	view_ := view(60.0, 1000.0, 1000.0)
	defer view_destroy(&view_)
	on_the_ridge := 0
	points := pixels()
	for &pixel in points {
		hit, hit_ok := view_ground_at_pixel(&view_, &pixel, &ground.elevation)
		if !testing.expectf(t, hit_ok, "ground under %v", pixel) {
			return
		}
		assert_draws_at(t, &view_, &hit, &pixel)
		expect_present(t, elevation_surface_at(&ground.elevation, hit.world), hit.height)
		near, far, sight_ok := view_line_of_sight(&view_, &pixel)
		if !testing.expectf(t, sight_ok, "a line of sight through %v", pixel) {
			return
		}
		along := far - near
		to_hit := linalg.length(hit.world - near.xy) / linalg.length(along.xy)
		for step in 0 ..< 1000 {
			point := near + along * (to_hit * f64(step) / 1000.0)
			surface, surface_ok := elevation_surface_at(&ground.elevation, point.xy)
			testing.expectf(t, surface_ok && point.z > surface - 1e-3, "%v passes under the ground", pixel)
		}
		if hit.height > 1300.0 {
			on_the_ridge += 1
		}
	}
	testing.expectf(t, on_the_ridge > 16, "%v pixels show the ridge", on_the_ridge)
}

// A line that isn't a line of sight, one through the view's center along
// the line of sight of a point near the top of the view, meets the ground
// as a line of sight does: on the surface, where the line first enters it
// from above.
@(test)
camera__ground__ground_test__a_line_through_the_center_meets_the_ground_where_it_enters_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := ridge()
	view_ := view(60.0, 1000.0, 1000.0)
	defer view_destroy(&view_)
	near, far, sight_ok := view_line_of_sight(&view_, &Screen_Coordinate{256.0, 12.0})
	if !testing.expect(t, sight_ok) {
		return
	}
	along := far - near
	center_location := view_center(&view_, .Unwrapped)
	center_world := world(&center_location)
	center := [3]f64{center_world.x, center_world.y, 1000.0}
	start := center - along
	hit, hit_ok := view_ground_along(&view_, start, center + along, &ground.elevation)
	if !testing.expect(t, hit_ok, "ground along the line") {
		return
	}
	expect_present(t, elevation_surface_at(&ground.elevation, hit.world), hit.height)
	to_hit := linalg.length(hit.world - start.xy) / linalg.length((2.0 * along).xy)
	for step in 0 ..< 1000 {
		point := start + 2.0 * along * (to_hit * f64(step) / 1000.0)
		surface, surface_ok := elevation_surface_at(&ground.elevation, point.xy)
		testing.expect(t, surface_ok && point.z > surface - 1e-3, "the line passes under the ground")
	}
	end := start + 2.0 * along * to_hit
	testkit.expect_abs_diff_eq(t, end.z, hit.height, epsilon = 1e-3)
}

@(test)
camera__ground__ground_test__rays_above_the_horizon_or_beyond_drawn_ground_miss__case_1_mercator :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	high := view(85.0, 1000.0, 1000.0)
	defer view_destroy(&high)
	ground := ridge()
	view_ := view(60.0, 1000.0, 1000.0)
	defer view_destroy(&view_)
	rays_above_the_horizon_or_beyond_drawn_ground_miss(t, &high, &ground, &view_)
}

@(test)
camera__ground__ground_test__rays_above_the_horizon_or_beyond_drawn_ground_miss__case_2_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	high := globe_view(85.0, 0.0, 0.0)
	defer view_destroy(&high)
	ground := plateau()
	view_ := globe_view(60.0, 1000.0, 1000.0)
	defer view_destroy(&view_)
	rays_above_the_horizon_or_beyond_drawn_ground_miss(t, &high, &ground, &view_)
}

rays_above_the_horizon_or_beyond_drawn_ground_miss :: proc(t: ^testing.T, high: ^View, ground: ^Ground, view_: ^View) {
	expect_absent(t, view_ground_at_pixel(high, &Screen_Coordinate{256.0, 12.0}, &ground.elevation))
	_, hits := view_ground_at_pixel(high, &Screen_Coordinate{256.0, 502.0}, &ground.elevation)
	testing.expect(t, hits)

	south := Ground {
		elevation = {vtable = &ground_vtable},
		surface = proc(world_: [2]f64) -> (meters: f64, ok: bool) {
			if world_.y > south_of_center(0.0) {
				return 1000.0, true
			}
			return 0, false
		},
		range = {1000.0, 1000.0},
	}
	expect_absent(t, view_ground_at_pixel(view_, &Screen_Coordinate{256.0, 112.0}, &south.elevation))
	_, hits_south := view_ground_at_pixel(view_, &Screen_Coordinate{256.0, 412.0}, &south.elevation)
	testing.expect(t, hits_south)
}

// A ray that starts under the ground, as the eye of a camera sunk into a
// plateau's side does, finds where it next enters the ground: past the
// plateau, at the center it looks at.
@(test)
camera__ground__ground_test__a_ray_that_starts_under_the_ground_finds_where_it_enters_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	plateau_ := Ground {
		elevation = {vtable = &ground_vtable},
		surface = proc(world_: [2]f64) -> (meters: f64, ok: bool) {
			if world_.y > south_of_center(300.0) {
				return 8000.0, true
			}
			return 0.0, true
		},
		range = {0.0, 8000.0},
	}
	view_ := view(60.0, 0.0, 0.0)
	defer view_destroy(&view_)
	eye := view_eye_position(&view_)
	testing.expectf(t, eye.y > south_of_center(300.0) && eye.z < 8000.0, "%v", eye)

	center := Screen_Coordinate{256.0, 256.0}
	hit, hit_ok := view_ground_at_pixel(&view_, &center, &plateau_.elevation)
	if !testing.expect(t, hit_ok, "the ground past the plateau") {
		return
	}
	testing.expect_value(t, hit.height, 0.0)
	assert_draws_at(t, &view_, &hit, &center)
	center_location := view_center(&view_, .Unwrapped)
	off := linalg.length(hit.world - world(&center_location)) * world_size(view_scale(&view_))
	testing.expectf(t, off < 0.01, "%v px from the center", off)
}

// A tile drawn flat, as while its DEM loads, is met at sea level, where
// the flat map meets it, looking straight down too.
@(test)
camera__ground__ground_test__a_ray_through_a_flat_tile_meets_it_at_sea_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Flat ground at sea level.
	@(static, rodata)
	flat_vtable := Elevation_VTable {
		at = proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {return 0.0, true},
		min_at = proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {return 0.0, true},
		surface_at = proc(self: ^Elevation, world_: [2]f64) -> (meters: f64, ok: bool) {return 0.0, true},
		range = proc(self: ^Elevation) -> (low, high: f64, ok: bool) {return 0.0, 0.0, true},
	}
	flat_ground := Elevation {
		vtable = &flat_vtable,
	}
	for pitch in ([?]f64{0.0, 45.0}) {
		view_ := view(pitch, 0.0, 0.0)
		defer view_destroy(&view_)
		across := pixels()
		points: [len(across) + 1]Screen_Coordinate
		copy(points[:], across[:])
		points[len(across)] = {256.0, 256.0}
		for &pixel in points {
			hit, hit_ok := view_ground_at_pixel(&view_, &pixel, &flat_ground)
			if !testing.expectf(t, hit_ok, "ground under %v", pixel) {
				return
			}
			testing.expect_value(t, hit.height, 0.0)
			location, err := view_screen_coordinate_to_lat_lng(&view_, &pixel, .Unwrapped)
			testing.expect(t, err == nil)
			flat := world(&location)
			off := linalg.length(hit.world - flat) * world_size(view_scale(&view_))
			testing.expectf(t, off < 0.01, "pitch %v: %v px from the flat map's point under %v", pitch, off, pixel)
		}
	}
}

// Conversions on the plane at sea level are the flat map's to the bit,
// and on any other plane they undo each other.
@(test)
camera__ground__ground_test__height_zero_matches_the_flat_conversions_bit_for_bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	views: [2]View
	defer for &view_ in views {
		view_destroy(&view_)
	}
	for angles, i in ([2][3]f64{{0.0, 0.0, 0.0}, {72.5, 20.0, 9.0}}) {
		viewport := VIEWPORT_DEFAULT
		viewport.padding = Edge_Insets {
			top    = 60.0,
			left   = 0.0,
			bottom = 10.0,
			right  = 25.0,
		}
		map_view := Map_View {
			camera = Camera {
				center = lat_lng(CENTER.x, CENTER.y),
				center_altitude = 1200.0,
				focus = FOCUS_DEFAULT,
				zoom = 12.25,
				bearing = angles[1],
				pitch = angles[0],
				roll = angles[2],
				fov = 37.0,
			},
			extent = Logical_Extent{size = {301, 200}, scale_factor = 1.0},
			viewport = viewport,
			projection = view_projection_mercator(),
		}
		defer map_view_destroy(&map_view)
		err: mln_style.Error
		views[i], err = map_view_to_view(&map_view)
		if !testing.expect(t, err == nil) {
			return
		}
	}
	for &view_ in views {
		for row in 0 ..= 10 {
			for column in 0 ..= 10 {
				pixel := Screen_Coordinate{30.1 * f64(column), 20.0 * f64(row)}
				for wrap in ([?]mln_style.Wrap_Mode{.Wrapped, .Unwrapped}) {
					flat, flat_err := view_screen_coordinate_to_lat_lng(&view_, &pixel, wrap)
					testing.expect(t, flat_err == nil)
					at, at_err := view_screen_coordinate_to_lat_lng_at(&view_, &pixel, 0.0, wrap)
					testing.expect(t, at_err == nil)
					testing.expect_value(t, transmute(u64)at.lat, transmute(u64)flat.lat)
					testing.expect_value(t, transmute(u64)at.lon, transmute(u64)flat.lon)
					flat_pixel := view_lat_lng_to_screen_coordinate(&view_, &flat)
					at_pixel := view_lat_lng_to_screen_coordinate_at(&view_, &at, 0.0)
					testing.expect_value(t, transmute(u64)at_pixel.x, transmute(u64)flat_pixel.x)
					testing.expect_value(t, transmute(u64)at_pixel.y, transmute(u64)flat_pixel.y)
				}

				raised, raised_err := view_screen_coordinate_to_lat_lng_at(&view_, &pixel, 900.0, .Unwrapped)
				testing.expect(t, raised_err == nil)
				back := view_lat_lng_to_screen_coordinate_at(&view_, &raised, 900.0)
				near, far, sight_ok := view_line_of_sight(&view_, &pixel)
				testing.expect(t, sight_ok)
				if near.z > 900.0 && far.z < 900.0 {
					off := linalg.length(back - pixel)
					testing.expectf(t, off < 1e-6, "%v px off at %v", off, pixel)
				}
			}
		}
	}
}

// Meters a degree of latitude spans on the globe's sphere.
METERS_PER_DEGREE :: f64(6_371_008.8) * f64(math.PI) / f64(180.0)

// The latitude 1 km north of `CENTER`, where `plateau` rises.
plateau_edge :: proc() -> f64 {
	return CENTER.x + 1000.0 / METERS_PER_DEGREE
}

// Sea level, with a plateau 600 m high north of `plateau_edge`.
plateau :: proc() -> Ground {
	surface :: proc(world_: [2]f64) -> (meters: f64, ok: bool) {
		edge_location := lat_lng(plateau_edge(), CENTER.y)
		edge := world(&edge_location).y
		if world_.y < edge {
			return 600.0, true
		}
		return 0.0, true
	}
	return Ground{elevation = {vtable = &ground_vtable}, surface = surface, range = {0.0, 600.0}}
}

// `view` on the globe, under `vertical-perspective`. Free it with
// `view_destroy`.
globe_view :: proc(pitch, center_altitude, lowest: f64) -> View {
	camera := CAMERA_DEFAULT
	camera.center = lat_lng(CENTER.x, CENTER.y)
	camera.center_altitude = center_altitude
	camera.zoom = 13.0
	camera.pitch = pitch
	camera.fov = 36.87
	map_view := Map_View {
		camera = camera,
		extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
		viewport = VIEWPORT_DEFAULT,
		projection = view_projection_vertical_perspective(),
	}
	defer map_view_destroy(&map_view)
	state, err := map_view_to_state(&map_view)
	defer transform_state_destroy(&state)
	fmt.assertf(err == nil, "no state for the view")
	transform_state_set_terrain_min_elevation(&state, lowest)
	fmt.assertf(view_is_globe(&state.view), "the view draws no globe")
	return view_clone(&state.view)
}

// How far apart two locations, `height` meters up, are on the globe, in
// meters.
meters_apart :: proc(a, b: ^mln_style.Lat_Lng, height: f64) -> f64 {
	between := vertical_perspective_projection_surface_vector(a) - vertical_perspective_projection_surface_vector(b)
	return linalg.length(between) * (6_371_008.8 + height)
}

// On the globe, a ray meets a plateau where the sphere puts it: within a
// centimeter of where its line of sight meets the sphere of the plateau's
// height, or of sea level in front of the plateau, or else on the
// plateau's face. Each hit draws back at its pixel.
@(test)
camera__ground__ground_test__a_globe_ray_meets_a_plateau_where_the_sphere_puts_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := plateau()
	view_ := globe_view(65.0, 0.0, 0.0)
	defer view_destroy(&view_)
	on_top, in_front, on_face := 0, 0, 0
	points := pixels()
	for &pixel in points {
		hit, hit_ok := view_ground_at_pixel(&view_, &pixel, &ground.elevation)
		if !testing.expectf(t, hit_ok, "ground under %v", pixel) {
			return
		}
		location := ground_hit_location(&hit, view_world(&view_), .Unwrapped)
		// The pixel's location on the spheres at both heights.
		top, top_err := view_screen_coordinate_to_lat_lng_at(&view_, &pixel, 600.0, .Unwrapped)
		testing.expect(t, top_err == nil)
		sea, sea_err := view_screen_coordinate_to_lat_lng_at(&view_, &pixel, 0.0, .Unwrapped)
		testing.expect(t, sea_err == nil)
		if top.lat > plateau_edge() {
			testing.expectf(t, hit.height == 600.0, "%v: expected 600, got %v", pixel, hit.height)
			off := meters_apart(&location, &top, 600.0)
			testing.expectf(t, off < 0.01, "%v meets the plateau %v m from the sphere's point", pixel, off)
			on_top += 1
		} else if sea.lat < plateau_edge() {
			testing.expectf(t, hit.height == 0.0, "%v: expected 0, got %v", pixel, hit.height)
			off := meters_apart(&location, &sea, 0.0)
			testing.expectf(t, off < 0.01, "%v meets sea level %v m from the sphere's point", pixel, off)
			in_front += 1
		} else {
			off := abs(location.lat - plateau_edge()) * METERS_PER_DEGREE
			testing.expectf(t, off < 0.05, "%v meets the plateau's face %v m from it", pixel, off)
			on_face += 1
			continue
		}
		assert_draws_at(t, &view_, &hit, &pixel)
	}
	testing.expectf(
		t,
		on_top > 16 && in_front > 16 && on_face > 0,
		"%v on top, %v in front, %v on the face",
		on_top,
		in_front,
		on_face,
	)
}

// A 512 px square globe view of latitude 84 at zoom 4, `pitch` degrees
// toward `bearing`, its center `center_altitude` meters up, that shows
// the north polar cap. Free it with `view_destroy`.
polar_view :: proc(pitch, bearing, center_altitude: f64) -> View {
	camera := CAMERA_DEFAULT
	camera.center = lat_lng(84.0, 20.0)
	camera.center_altitude = center_altitude
	camera.zoom = 4.0
	camera.pitch = pitch
	camera.bearing = bearing
	camera.fov = 36.87
	map_view := Map_View {
		camera = camera,
		extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
		viewport = VIEWPORT_DEFAULT,
		projection = view_projection_vertical_perspective(),
	}
	defer map_view_destroy(&map_view)
	state, err := map_view_to_state(&map_view)
	defer transform_state_destroy(&state)
	fmt.assertf(err == nil, "no state for the view")
	transform_state_set_terrain_min_elevation(&state, 0.0)
	fmt.assertf(view_is_globe(&state.view), "the view draws no globe")
	return view_clone(&state.view)
}

// Ground that stands above the globe's horizon draws past it, so a location
// just past the horizon is occluded at sea level and not on a plateau,
// until the planet itself stands in the way.
@(test)
camera__ground__ground_test__raised_ground_just_past_the_globe_s_horizon_is_not_occluded :: proc(t: ^testing.T) {
	testkit.begin(t)
	view_ := polar_view(0.0, 0.0, 0.0)
	defer view_destroy(&view_)
	south :: proc(tenths: u32) -> mln_style.Lat_Lng {
		return lat_lng(84.0 - f64(tenths) * 0.1, 20.0)
	}
	horizon: Maybe(u32)
	for tenths in u32(0) ..< 1000 {
		location := south(tenths)
		if view_is_location_occluded(&view_, &location) {
			horizon = tenths
			break
		}
	}
	tenths, horizon_ok := horizon.?
	if !testing.expect(t, horizon_ok) {
		return
	}
	just_past, far_past := south(tenths), south(tenths + 50)
	ground := high_plateau()

	testing.expect(t, pixel_for_lat_lng(&view_, nil, &just_past).occluded)
	testing.expect(t, !pixel_for_lat_lng(&view_, &ground.elevation, &just_past).occluded)
	testing.expect(t, pixel_for_lat_lng(&view_, &ground.elevation, &far_past).occluded)
}

// A plateau 1000 m high over all of Web Mercator's square, and nothing
// past it.
high_plateau :: proc() -> Ground {
	surface :: proc(world_: [2]f64) -> (meters: f64, ok: bool) {
		if 0.0 <= world_.y && world_.y <= 1.0 {
			return 1000.0, true
		}
		return 0, false
	}
	return Ground{elevation = {vtable = &ground_vtable}, surface = surface, range = {1000.0, 1000.0}}
}

// On the globe, a ray through a polar cap meets it at sea level, where the
// globe draws it, though all the drawn ground stands higher and the center
// stands higher too: within a centimeter of where the line of sight meets
// the sea-level sphere, at the cap's own latitude, and the hit draws back
// at its pixel, as the location on the terrain does.
@(test)
camera__ground__ground_test__a_globe_ray_meets_a_polar_cap_at_sea_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := high_plateau()
	view_ := polar_view(30.0, 0.0, 1000.0)
	defer view_destroy(&view_)
	on_cap, on_plateau := 0, 0
	points := pixels()
	for &pixel in points {
		hit := view_ground_at_pixel(&view_, &pixel, &ground.elevation) or_continue
		sea, sea_err := view_screen_coordinate_to_lat_lng_at(&view_, &pixel, 0.0, .Unwrapped)
		testing.expect(t, sea_err == nil)
		if sea.lat > mln_style.LATITUDE_MAX + 0.01 {
			testing.expectf(t, hit.height == 0.0, "%v: expected 0, got %v", pixel, hit.height)
			location := ground_hit_location(&hit, view_world(&view_), .Unwrapped)
			cap_off := meters_apart(&location, &sea, 0.0)
			testing.expectf(
				t,
				cap_off < 0.01,
				"%v meets the cap at %v, %v m from the sphere's point %v",
				pixel,
				location,
				cap_off,
				sea,
			)
			assert_draws_at(t, &view_, &hit, &pixel)
			on, on_err := lat_lng_for_pixel(&view_, &ground.elevation, &pixel, .Unwrapped)
			testing.expect(t, on_err == nil)
			back := pixel_for_lat_lng(&view_, &ground.elevation, &on).point
			off := linalg.length(back - pixel)
			testing.expectf(t, off < 0.01, "%v shows %v, which comes back %v px off", pixel, on, off)
			on_cap += 1
		} else if hit.height == 1000.0 {
			on_plateau += 1
		}
	}
	testing.expectf(t, on_cap > 16 && on_plateau > 16, "%v on the cap, %v on the plateau", on_cap, on_plateau)
}

// On the globe, the eye and the near plane over a polar cap keep their
// latitudes, past those Web Mercator's square holds: each converts back
// to the location of its point on the sphere.
@(test)
camera__ground__ground_test__the_globe_s_eye_and_near_plane_over_a_polar_cap_keep_their_latitudes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	view_ := polar_view(60.0, 180.0, 0.0)
	defer view_destroy(&view_)
	location :: proc(world_: [3]f64) -> mln_style.Lat_Lng {
		mapping: mln_style.World_Mapping
		hit := Ground_Hit {
			world  = world_.xy,
			height = world_.z,
		}
		return ground_hit_location(&hit, &mapping, .Unwrapped)
	}
	on_sphere :: proc(t: ^testing.T, point: [3]f64, loc := #caller_location) -> mln_style.Lat_Lng {
		at, ok := vertical_perspective_projection_surface_vector_to_lat_lng(glam.d_vec3_normalize(point))
		testing.expect(t, ok, loc = loc)
		return at
	}
	expected := on_sphere(t, view_globe_camera_position(&view_))
	testing.expectf(t, expected.lat > mln_style.LATITUDE_MAX + 1.0, "the eye is over %v", expected)
	eye := location(view_eye_position(&view_))
	testing.expectf(t, meters_apart(&eye, &expected, 0.0) < 0.01, "the eye is over %v, not %v", eye, expected)

	inverse := view_inverse_globe_view_projection_matrix(&view_)
	for point, index in view_near_plane_points(&view_) {
		clip := [3]f64{f64(index % 3) - 1.0, f64(index / 3) - 1.0, 0.0}
		expected_at := on_sphere(t, glam.d_mat4_project_point3(inverse, clip))
		at := location(point)
		testing.expectf(
			t,
			meters_apart(&at, &expected_at, 0.0) < 0.01,
			"near plane point %v is over %v, not %v",
			index,
			at,
			expected_at,
		)
	}
}

// Each `_match_rust` test draws the pseudo-random views, places, boxes and
// grounds that the oracle draws, in its order, and compares, per function, the
// hash of the answers' bits with the one that it printed.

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

// FNV-1a of a function's answers.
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

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

hash_camera :: proc(h: ^Hash, camera: ^Camera_Options, err: mln_style.Error) {
	hash_bool(h, err == nil)
	if err != nil {
		return
	}
	hash_bool(h, camera.center != nil)
	if center, ok := camera.center.?; ok {
		hash_lat_lng(h, center)
	}
	hash_f64s(h, camera.zoom.? or_else -100.0)
}

hash_box :: proc(h: ^Hash, center: mln_style.Lat_Lng, zoom: f64, ok: bool) {
	hash_bool(h, ok)
	if ok {
		hash_lat_lng(h, center)
		hash_f64s(h, zoom)
	}
}

hash_hit :: proc(h: ^Hash, hit: Ground_Hit, hits: bool, view: ^View) {
	hit := hit
	hash_bool(h, hits)
	if hits {
		hash_f64s(h, hit.world.x, hit.world.y, hit.height)
		hash_lat_lng(h, ground_hit_location(&hit, view_world(view), .Unwrapped))
		hash_lat_lng(h, ground_hit_location(&hit, view_world(view), .Wrapped))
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

// Takes ownership of `projection`. Free the result with
// `view_params_destroy`.
random_params :: proc(r: ^Rng, projection: View_Projection) -> View_Params {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = projection
	width := u32(100 + rng_below(r, 1500))
	height := u32(100 + rng_below(r, 1200))
	params.size = {0, height} if rng_below(r, 100) == 0 else {width, height}
	params.padding = random_insets(r)
	if rng_below(r, 4) == 0 {
		params.frustum_offset = random_insets(r)
	}
	switch rng_below(r, 12) {
	case 0:
		params.north_orientation = .Rightwards
	case 1:
		params.north_orientation = .Downwards
	case 2:
		params.north_orientation = .Leftwards
	}
	if rng_below(r, 10) == 0 {
		x := rng_f64(r, -1.0, 1.0)
		y := rng_f64(r, -1.0, 1.0)
		params.camera_projection = Camera_Projection_Oblique {
			height_offset = {x, y},
		}
	}
	if rng_below(r, 3) == 0 {
		params.terrain_min_elevation = rng_f64(r, -400.0, 3000.0)
	}
	pose := &params.pose
	if rng_below(r, 3) == 0 {
		x := rng_f64(r, 0.0, 1.0)
		y := rng_f64(r, 0.0, 1.0)
		pose.focus = Focus{x, y}
	}
	x := rng_f64(r, -0.7, 0.7)
	y := rng_f64(r, -0.45, 0.45)
	pose.center_point = {x, y}
	if rng_below(r, 3) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 2) == 0 {
		pose.scale = support.exp2(rng_f64(r, -1.0, 5.0))
	} else {
		pose.scale = support.exp2(rng_f64(r, -1.0, 18.0))
	}
	if rng_below(r, 3) != 0 {
		pose.bearing = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 3) != 0 {
		pose.pitch = rng_f64(r, 0.0, 1.5)
	}
	if rng_below(r, 4) == 0 {
		pose.roll = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 4) == 0 {
		pose.fov = rng_f64(r, 0.1, 2.0)
	}
	return params
}

// Hills over the world square, `height` meters high at most, drawn south of
// `edge`.
Hills :: struct {
	elevation: Elevation, // On the stack: no owner.
	height:    f64,
	waves:     f64,
	edge:      f64,
}

@(rodata)
hills_vtable := Elevation_VTable {
	at = proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {return 0, false},
	min_at = proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {return 0, false},
	surface_at = hills_surface_at,
	range = proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
		return 0.0, container_of(self, Hills, "elevation").height, true
	},
}

hills_surface_at :: proc(elevation: ^Elevation, world_: [2]f64) -> (meters: f64, ok: bool) {
	self := container_of(elevation, Hills, "elevation")
	across := world_.x * self.waves
	down := world_.y * self.waves
	hill := (1.0 - abs(2.0 * (across - math.floor(across)) - 1.0)) * (down - math.floor(down))
	if !(world_.y > self.edge) {
		return 0, false
	}
	return self.height * hill, true
}

random_place :: proc(r: ^Rng, view: ^View) -> mln_style.Lat_Lng {
	if rng_below(r, 3) != 0 {
		near := view_center(view, .Unwrapped)
		lat := near.lat + rng_f64(r, -60.0, 60.0) / view_scale(view)
		lon := near.lon + rng_f64(r, -90.0, 90.0) / view_scale(view)
		return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
	}
	lat := rng_f64(r, -90.0, 90.0)
	lon := rng_f64(r, -400.0, 400.0)
	return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
}

random_pixel :: proc(r: ^Rng, size: mln_style.Size) -> Screen_Coordinate {
	x := rng_f64(r, -0.05, 1.05) * f64(size.width)
	y := rng_f64(r, -0.05, 1.05) * f64(size.height)
	return {x, y}
}

// An end, `altitude` meters up, of a line near the view's center.
random_end :: proc(r: ^Rng, view: ^View, altitude: f64) -> [3]f64 {
	place := view_center_world(view)
	reach := 2.0 / view_scale(view)
	x := place.x + rng_f64(r, -1.0, 1.0) * reach
	y := place.y + rng_f64(r, -1.0, 1.0) * reach
	return {x, y, altitude}
}

// The functions that are hashed apart, as the oracle prints them.
Function :: enum {
	Shown, // lat_lng_bounds_for_transform
	Bounds, // camera_for_lat_lng_bounds
	Places, // camera_for_lat_lngs
	Box, // camera_for_box
	Ground_Box, // camera_for_box, over ground
	Pixel, // view_ground_at_pixel
	Along, // view_ground_along
	Height, // view_drawn_height_at
}

// Asks each function about one random view as the oracle does. Takes
// ownership of `projection`.
ask :: proc(r: ^Rng, h: ^[Function]Hash, projection: View_Projection) {
	params := random_params(r, projection)
	limits := camera_limits_default()
	transform := transform_from_state(transform_state_from_parts(params, &limits))
	defer transform_destroy(&transform)
	view := &transform.state.view
	size := view_size(view)

	for unwrapped in ([2]bool{false, true}) {
		shown, err := lat_lng_bounds_for_transform(&transform, unwrapped)
		hash_bool(&h[.Shown], err == nil)
		if err == nil {
			hash_f64s(&h[.Shown], shown.sw.lat, shown.sw.lon, shown.ne.lat, shown.ne.lon)
		}
	}

	margin: Edge_Insets
	if rng_below(r, 10) == 0 {
		margin = Edge_Insets {
			top    = 0.0,
			left   = 0.6 * f64(size.width),
			bottom = 0.0,
			right  = 0.0,
		}
	} else if rng_below(r, 2) == 0 {
		margin = random_insets(r)
	}
	around := random_place(r, view)
	center: Maybe(mln_style.Lat_Lng)
	if rng_below(r, 3) == 0 {
		center = around
	}
	max_zoom := 25.5
	if rng_below(r, 2) != 0 {
		max_zoom = rng_f64(r, 0.0, 16.0)
	}

	first := random_place(r, view)
	second := random_place(r, view)
	bounds := mln_style.lat_lng_bounds_hull(first, second)
	fitted, fitted_err := camera_for_lat_lng_bounds(&bounds, &transform, &margin, center, max_zoom)
	hash_camera(&h[.Bounds], &fitted, fitted_err)

	places: [6]mln_style.Lat_Lng
	count := rng_below(r, 6)
	for &place in places[:count] {
		place = random_place(r, view)
	}
	framed, framed_err := camera_for_lat_lngs(places[:count], &transform, &margin, center, max_zoom)
	hash_camera(&h[.Places], &framed, framed_err)

	hills := Hills {
		elevation = {vtable = &hills_vtable},
		edge = -1.0,
	}
	hills.height = rng_f64(r, 0.0, 6000.0)
	hills.waves = support.exp2(rng_f64(r, 0.0, 12.0))
	if rng_below(r, 3) == 0 {
		hills.edge = rng_f64(r, 0.0, 1.0)
	}
	a := random_pixel(r, size)
	b := random_pixel(r, size)
	hash_box(&h[.Box], camera_for_box(view, nil, a, b))
	hash_box(&h[.Ground_Box], camera_for_box(view, &hills.elevation, a, b))

	hash_hit(&h[.Pixel], view_ground_at_pixel(view, &a, &hills.elevation), view)

	top := rng_f64(r, -1000.0, 9000.0)
	near := random_end(r, view, top)
	bottom := top
	if rng_below(r, 8) != 0 {
		bottom = rng_f64(r, -1000.0, 1000.0)
	}
	far := random_end(r, view, bottom)
	hash_hit(&h[.Along], view_ground_along(view, near, far, &hills.elevation), view)

	hash_f64s(&h[.Height], view_drawn_height_at(view, &around, &hills.elevation) or_else -1.0)
}

expect_hashes :: proc(t: ^testing.T, h, expected: [Function]Hash, loc := #caller_location) {
	h, expected := h, expected
	for function in Function {
		testing.expectf(
			t,
			testkit.golden_hash(h[function], expected[function]),
			"%v: expected 0x%16x, got 0x%16x",
			function,
			u64(expected[function]),
			u64(h[function]),
			loc = loc,
		)
	}
}

start :: proc() -> (h: [Function]Hash) {
	for &hash in h {
		hash = HASH_START
	}
	return h
}

// Asks about `count` views in what `projection` draws from the generator.
views :: proc {
	views_plain,
	views_data,
}

views_plain :: proc(count: int, seed: Rng, projection: proc(r: ^Rng) -> View_Projection) -> [Function]Hash {
	return views_data(
		count,
		seed,
		proc(r: ^Rng, projection: proc(r: ^Rng) -> View_Projection) -> View_Projection {return projection(r)},
		projection,
	)
}

views_data :: proc(
	count: int,
	seed: Rng,
	projection: proc(r: ^Rng, data: $D) -> View_Projection,
	data: D,
) -> [Function]Hash {
	r, h := seed, start()
	for _ in 0 ..< count {
		ask(&r, &h, projection(&r, data))
		free_all(context.temp_allocator)
	}
	return h
}

@(test)
port__camera_fit__mercator_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := views(5_000, 0x1234_5678_9abc_def1, proc(r: ^Rng) -> View_Projection {
		return view_projection_mercator()
	})
	expected := [Function]Hash {
		.Shown      = 0xc050e5b54c013dd3,
		.Bounds     = 0x8bcddcab4819e476,
		.Places     = 0xdd6ed45b9e8d86b8,
		.Box        = 0x4530c28883deb093,
		.Ground_Box = 0x5ab401d2e6d239c0,
		.Pixel      = 0xcccb856c31b4ad62,
		.Along      = 0x7e63fe39a7c2d1cc,
		.Height     = 0x04c33758382ac710,
	}
	expect_hashes(t, h, expected)
}

@(test)
port__camera_fit__globe_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := views(5_000, 0x2234_5678_9abc_def1, proc(r: ^Rng) -> View_Projection {
		return view_projection_vertical_perspective()
	})
	expected := [Function]Hash {
		.Shown      = 0x891b8cdabe38e961,
		.Bounds     = 0x17c24d49d25befe0,
		.Places     = 0x8c2ce7e9c96d5565,
		.Box        = 0xe2255c3780e2f05c,
		.Ground_Box = 0x0d831606e996f26c,
		.Pixel      = 0xa83bb74b2ebb19e9,
		.Along      = 0x099ee124f5d80108,
		.Height     = 0xa0beea9655fc7e7d,
	}
	expect_hashes(t, h, expected)
}

@(test)
port__camera_fit__transition_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := views(5_000, 0x3234_5678_9abc_def1, proc(r: ^Rng) -> View_Projection {
		projection, err := view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			rng_f64(r, 0.0, 1.0),
		)
		fmt.assertf(err == nil, "the globe blends into Mercator")
		return projection
	})
	expected := [Function]Hash {
		.Shown      = 0xf3a85a32c3db8e61,
		.Bounds     = 0x022887590a0a0553,
		.Places     = 0xc017176b5d4c28b9,
		.Box        = 0xac32a2b393358e1f,
		.Ground_Box = 0x8274538fdfac24af,
		.Pixel      = 0xdf470455d96937eb,
		.Along      = 0x774b102d1a96597e,
		.Height     = 0x2e784c1fdedc0a82,
	}
	expect_hashes(t, h, expected)
}

@(test)
port__camera_fit__identity_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	identity_ := mln_style.map_projection_identity()
	defer mln_style.map_projection_destroy(&identity_)
	h := views(5_000, 0x4234_5678_9abc_def1, registered, &identity_)
	expected := [Function]Hash {
		.Shown      = 0x0da00332a66d54ed,
		.Bounds     = 0x2362a971fbc10ea4,
		.Places     = 0xdc27fadfbb69a17f,
		.Box        = 0x3ad56d38f3722ad1,
		.Ground_Box = 0x260be858331b9bc6,
		.Pixel      = 0x4aee3dd3adf11345,
		.Along      = 0x79349cde45224a95,
		.Height     = 0x4027cef8b2a5c7ae,
	}
	expect_hashes(t, h, expected)
}

@(test)
port__camera_fit__polar_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	polar := mln_style.map_projection_planar(mapping(north_polar_stereographic("test:north-polar")))
	defer mln_style.map_projection_destroy(&polar)
	h := views(5_000, 0x5234_5678_9abc_def1, registered, &polar)
	expected := [Function]Hash {
		.Shown      = 0xdd907775bbb977e1,
		.Bounds     = 0x57acae1d4bb11145,
		.Places     = 0x87d5c0bb40a40943,
		.Box        = 0x833383c31ece575b,
		.Ground_Box = 0x123428b365742c52,
		.Pixel      = 0x1fc7c575a001827a,
		.Along      = 0xd8796bf3fa363494,
		.Height     = 0x5e749aace1631e8f,
	}
	expect_hashes(t, h, expected)
}

// A view projection of the `Map_Projection` that `env` lends.
registered :: proc(r: ^Rng, identity_: ^mln_style.Map_Projection) -> View_Projection {
	return view_projection_single(mln_style.map_projection_clone(identity_))
}

// One area of each kind, equal to the ones of another call.
areas :: proc() -> (areas: [3]Camera_Fit_Area) {
	areas[0] = mln_style.lat_lng_bounds_hull(lat_lng(1.0, 2.0), lat_lng(3.0, 4.0))
	coordinates := make([dynamic]mln_style.Lat_Lng)
	append(&coordinates, lat_lng(1.0, 2.0), lat_lng(3.0, 4.0))
	areas[1] = coordinates
	line: geo_types.Line_String(f64)
	line.coords = make([dynamic][2]f64)
	append(&line.coords, [2]f64{2.0, 1.0}, [2]f64{4.0, 3.0})
	areas[2] = Camera_Fit_Area_Geometry{line}
	return areas
}

// An area owns its coordinates or geometry: a clone outlives it, and
// destroying one twice frees nothing twice.
@(test)
port__camera_options__a_fit_area_owns_what_it_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second := areas(), areas()
	for &area, i in first {
		clone := camera_fit_area_clone(&area)
		testing.expect(t, camera_fit_area_equal(&area, &second[i]))
		for &other, j in second {
			testing.expect_value(t, camera_fit_area_equal(&area, &other), i == j)
		}
		camera_fit_area_destroy(&area)
		camera_fit_area_destroy(&area)
		testing.expect(t, camera_fit_area_equal(&clone, &second[i]))
		camera_fit_area_destroy(&clone)
		camera_fit_area_destroy(&second[i])
	}
}

// `camera_for` refuses an area without a coordinate before it reads the map.
@(test)
port__camera_options__a_fit_needs_a_coordinate :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_refused :: proc(t: ^testing.T, area: Camera_Fit_Area, message: string, loc := #caller_location) {
		area := area
		defer camera_fit_area_destroy(&area)
		options: Camera_Fit_Options
		_, err := camera_for(nil, &area, &options)
		if !testing.expect(t, err != nil, loc = loc) {
			return
		}
		testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_Argument, loc = loc)
		testing.expect_value(t, err.message, message, loc = loc)
	}
	expect_refused(t, make([dynamic]mln_style.Lat_Lng), "coordinates must not be empty")
	empty: geo_types.Line_String(f64)
	expect_refused(t, Camera_Fit_Area_Geometry{empty}, "geometry must contain at least one coordinate")
}

// The globe closes its poles at sea level over ground that is all under it,
// too: a ray through the cap comes down on the cap.
@(test)
port__camera_ground__a_globe_ray_meets_a_polar_cap_over_ground_under_the_sea :: proc(t: ^testing.T) {
	testkit.begin(t)
	basin := Ground {
		elevation = {vtable = &ground_vtable},
		surface = proc(world_: [2]f64) -> (meters: f64, ok: bool) {
			if 0.0 <= world_.y && world_.y <= 1.0 {
				return -500.0, true
			}
			return 0, false
		},
		range = {-500.0, -500.0},
	}
	view_ := polar_view(30.0, 0.0, 0.0)
	defer view_destroy(&view_)
	on_cap := 0
	points := pixels()
	for &pixel in points {
		sea, err := view_screen_coordinate_to_lat_lng_at(&view_, &pixel, 0.0, .Unwrapped)
		if err != nil ||
		   !vertical_perspective_projection_screen_coordinate_hits_globe(&view_, &pixel, 0.0) ||
		   sea.lat <= mln_style.LATITUDE_MAX + 0.01 {
			continue
		}
		hit, met := view_ground_at_pixel(&view_, &pixel, &basin.elevation)
		testing.expectf(t, met && hit.height == 0.0, "%v meets %v", pixel, hit)
		on_cap += 1
	}
	testing.expectf(t, on_cap > 16, "%v pixels show the cap", on_cap)
}

// Two opposite places of the globe have no middle, so a fit without a center
// keeps the view's.
@(test)
port__camera_fit__opposite_places_fit_around_the_center_of_the_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(lat_lng(30.0, 40.0), 2.0)
	defer transform_destroy(&transform)
	places := [2]mln_style.Lat_Lng{lat_lng(0.0, 0.0), lat_lng(0.0, 180.0)}
	camera, err := camera_for_lat_lngs(places[:], &transform, &Edge_Insets{}, nil, 22.0)
	testing.expect(t, err == nil)
	testing.expect_value(t, camera.center, view_center(&transform.state.view, .Unwrapped))
}

// A box that reaches under the horizon with a corner of less than a pixel of the
// ground, along the horizon and up the screen, covers none.
@(test)
port__camera_fit__a_box_with_under_a_pixel_of_ground_fits_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	params := view_params_make()
	params.size = {800, 600}
	params.pose.pitch = 1.1
	params.pose.roll = math.PI / 4.0
	params.pose.scale = zoom_scale(8.0)
	center := lat_lng(CENTER.x, CENTER.y)
	params.pose.center_point = mln_style.world_mapping_project_from_center(
		&mln_style.mercator,
		&center,
		1.0 / mln_style.TILE_SIZE_D,
	)
	view_ := view_make(params)
	defer view_destroy(&view_)
	frame := flat_camera_frame_from_view(&view_)
	horizon := frame.d * support.tan(max_mercator_horizon_angle() - 1.1) * 0.95
	limit := support.min_num(horizon, frame.d * (4.0 * frame.cos_p) / (4.0 * frame.sin_p + 1.0))
	covered := [2]int{}
	for step in 0 ..< 60 {
		middle := flat_camera_frame_to_screen(&frame, 0.0, limit - 0.9 + 0.033 * f64(step))
		a := middle - 0.6
		b := middle + 0.6
		lowest := math.INF_F64
		for corner in ([4]Screen_Coordinate{a, b, {a.x, b.y}, {b.x, a.y}}) {
			corner := corner
			_, v := flat_camera_frame_to_unrolled(&frame, &corner)
			lowest = support.min_num(lowest, v)
		}
		// The box stands on a corner, so this much of it is twice as wide.
		shown := limit - lowest
		_, _, fits := camera_for_box(&view_, nil, a, b)
		testing.expectf(t, fits == (2.0 * shown >= 1.0), "%v pixels up the screen: %v", shown, fits)
		if shown > 0.0 {
			covered[int(fits)] += 1
		}
	}
	testing.expectf(t, covered[0] > 5 && covered[1] > 5, "%v", covered)
}

// A point of the ground that has no location counts as null island.
@(test)
port__camera_ground__a_hit_without_a_location_is_at_null_island :: proc(t: ^testing.T) {
	testkit.begin(t)
	hit := Ground_Hit {
		world = {math.nan_f64(), math.nan_f64()},
	}
	testing.expect_value(t, ground_hit_location(&hit, &mln_style.mercator, .Unwrapped), mln_style.Lat_Lng{})
}
