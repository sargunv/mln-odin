package mln_engine

import "core:c/libc"
import "core:math"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Where a location lands on a view's screen
// (`view_converter_pixel_for_lat_lng`).
Projected_Location :: struct {
	// Where the location draws, in logical pixels from the view's top-left
	// corner. Behind the camera, where nothing draws, it is the location's
	// mirror image through the camera. It can be infinite or NaN where
	// `camera_distance` is zero.
	point:           Screen_Coordinate,
	// How far in front of the camera's eye plane the location lies, over
	// the camera's distance to its center: 1 at the center, and zero or less
	// behind the camera.
	camera_distance: f64,
	// Whether the globe hides the location from the camera.
	occluded:        bool,
}

// The point, where the location has one on screen: none behind the
// camera and where the globe hides it. The point can lie outside the
// view's bounds.
@(require_results)
projected_location_screen_point :: proc(self: ^Projected_Location) -> (point: Screen_Coordinate, ok: bool) {
	if !(self.camera_distance > 0.0 && !self.occluded) {
		return {}, false
	}
	return self.point, true
}

// The unit vector on screen from `anchor` toward the location, which
// turns continuously as the location passes behind the camera. Nil
// where the location draws at `anchor` or lies in the camera's eye
// plane.
@(require_results)
projected_location_direction_from :: proc(
	self: ^Projected_Location,
	anchor: ^Screen_Coordinate,
) -> (
	direction: [2]f64,
	ok: bool,
) {
	side: f64
	if self.camera_distance > 0.0 {
		side = 1.0
	} else if self.camera_distance < 0.0 {
		side = -1.0
	} else {
		return {}, false
	}
	direction = side * (self.point - anchor^)
	length := libc.hypot(direction.x, direction.y)
	if !(support.is_finite(length) && length > 0.0) {
		return {}, false
	}
	return direction / length, true
}

// Converts between geographic coordinates and screen points for one camera and
// size, without a map: on the ground a renderer drew of a terrain
// (`view_converter_with_ground`), or else on the flat map. It holds only
// a view and the ground, so it can move to another thread.
//
// Free it with `view_converter_destroy`. Crosses threads.
View_Converter :: struct {
	view:   View, // Owned.
	ground: ^Elevation, // Strong; nil without ground.
}

// Shares the view and the ground. Free it with `view_converter_destroy`.
@(require_results)
view_converter_clone :: proc(self: ^View_Converter) -> View_Converter {
	return {view = view_clone(&self.view), ground = elevation_retain(self.ground)}
}

view_converter_destroy :: proc(self: ^View_Converter) {
	view_destroy(&self.view)
	elevation_release(self.ground)
	self^ = {}
}

// A converter for the map's camera, on the ground it draws
// (`map_ground`), as the map converts. A view that it fits to the ground is
// from `allocator`; free it with `view_converter_destroy`.
@(require_results)
view_converter_make :: proc(map_: ^Map, allocator := context.allocator) -> View_Converter {
	return view_converter_with_ground(
		View_Converter{view = view_clone(&map_.transform.state.view)},
		map_ground(map_),
		allocator,
	)
}

// A converter for one view of a map, from a `Map_Snapshot` or a
// rendered frame, on the flat map. `err`: as `map_view_to_state`. Returns
// memory from `allocator`; free it with `view_converter_destroy`.
view_converter_from_view :: proc(
	view: ^Map_View,
	allocator := context.allocator,
) -> (
	converter: View_Converter,
	err: mln_style.Error,
) {
	state := map_view_to_state(view, allocator) or_return
	defer transform_state_destroy(&state)
	return {view = view_clone(&state.view)}, nil
}

// The converter on `ground`, the ground a renderer drew of a terrain
// (`map_ground`), or on the flat map for nil or when `ground` was
// drawn in a different world mapping. The view's near and far planes fit
// that ground as the map's do, which the line of sight to the ground lies
// between.
//
// Takes ownership of `self` and of `ground`, a strong reference; a view that
// it fits to the ground is from `allocator`. Free it with
// `view_converter_destroy`.
@(require_results)
view_converter_with_ground :: proc(
	self: View_Converter,
	ground: ^Elevation,
	allocator := context.allocator,
) -> View_Converter {
	converter, ground := self, ground
	if ground != nil {
		world := elevation_world(ground)
		defer mln_style.world_mapping_destroy(&world)
		if !mln_style.world_mapping_equal(world, view_world(&converter.view)^) {
			elevation_release(ground)
			ground = nil
		}
	}
	elevation_release(converter.ground)
	converter.ground = ground
	view_converter_fit_planes(&converter, allocator)
	return converter
}

// Fits the view's near and far planes to the ground under the center,
// or to the flat map without ground. The fitted view is from `allocator`.
@(private = "file")
view_converter_fit_planes :: proc(self: ^View_Converter, allocator := context.allocator) {
	lowest: Maybe(f64)
	if self.ground != nil {
		lowest = lowest_ground(&self.view, self.ground)
	}
	if support.is_finite(lowest.? or_else 0.0) && lowest != view_terrain_min_elevation(&self.view) {
		params := view_params_clone(view_params(&self.view), allocator)
		params.terrain_min_elevation = lowest
		view := view_make(params, allocator)
		view_destroy(&self.view)
		self.view = view
	}
}

// Where `lat_lng` lands on screen, in the copy of the world nearest the
// camera's center: standing on the projection's ground, or at sea
// level on the flat map (`map_pixel_for_lat_lng`).
@(require_results)
view_converter_pixel_for_lat_lng :: proc(self: ^View_Converter, lat_lng: ^mln_style.Lat_Lng) -> Projected_Location {
	return pixel_for_lat_lng(&self.view, self.ground, lat_lng)
}

// The height the projection's ground was drawn at, at `lat_lng`, in
// meters with the terrain's exaggeration
// (`view_drawn_height_at`).
// Nil on the flat map, and where no ground was drawn.
@(require_results)
view_converter_elevation :: proc(self: ^View_Converter, lat_lng: ^mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	if self.ground == nil {
		return 0, false
	}
	return view_drawn_height_at(&self.view, lat_lng, self.ground)
}

// How many meters a pixel spans at `lat_lng`, at the camera's zoom,
// whatever its pitch, as `view_meters_per_pixel_at` measures them: in
// a registered projection, along the screen's x axis.
@(require_results)
view_converter_meters_per_pixel_at :: proc(self: ^View_Converter, lat_lng: ^mln_style.Lat_Lng) -> f64 {
	return view_meters_per_pixel_at(&self.view, lat_lng)
}

// Whether the view's projection represents geographic coordinates with a
// meaningful North direction (`view_is_geographic`).
@(require_results)
view_converter_is_geographic :: proc(self: ^View_Converter) -> bool {
	return view_is_geographic(&self.view)
}

// Where true geographic North points on screen at the camera's center,
// ignoring pitch perspective (`view_north_direction`).
@(require_results)
view_converter_north_direction :: proc(self: ^View_Converter) -> mln_style.North_Direction {
	return view_north_direction(&self.view)
}

// Where true geographic North points on screen at `lat_lng`, ignoring
// pitch perspective (`view_north_direction_at`).
@(require_results)
view_converter_north_direction_at :: proc(
	self: ^View_Converter,
	lat_lng: ^mln_style.Lat_Lng,
) -> mln_style.North_Direction {
	return view_north_direction_at(&self.view, lat_lng)
}

// Where true geographic North points on screen at `pixel`, ignoring pitch
// perspective. Returns `North_Direction_Unavailable` when the pixel is
// invalid, outside a registered projection's domain, or on a
// non-geographic projection.
@(require_results)
view_converter_north_direction_at_pixel :: proc(
	self: ^View_Converter,
	pixel: ^Screen_Coordinate,
) -> mln_style.North_Direction {
	view := &self.view
	if !view_is_geographic(view) {
		return mln_style.North_Direction_Unavailable{}
	}
	if !view_is_globe(view) {
		if mln_style.size_is_empty(view_size(view)) {
			return mln_style.North_Direction_Unavailable{}
		}
		if !support.is_finite(pixel.x) || !support.is_finite(pixel.y) {
			return mln_style.North_Direction_Unavailable{}
		}
		hit: Ground_Hit
		found: bool
		if self.ground != nil {
			hit, found = view_ground_at_pixel(view, pixel, self.ground)
		}
		world_pt: [2]f64
		if found {
			world_pt = hit.world
		} else {
			altitude := view_center_altitude(view) if self.ground != nil else 0.0
			world_pt = view_screen_coordinate_to_world_at(view, pixel, altitude)
		}
		coords := [1]mln_style.Crs_Lat_Lng{mln_style.CRS_LAT_LNG_INVALID}
		mln_style.world_mapping_own_lat_lngs_from_world(view_world(view), {world_pt}, coords[:])
		if !mln_style.crs_lat_lng_is_finite(coords[0]) {
			return mln_style.North_Direction_Unavailable{}
		}
		lat_lng, err := mln_style.lat_lng_with_mode(coords[0].latitude, coords[0].longitude, .Unwrapped)
		if err != nil {
			return mln_style.North_Direction_Unavailable{}
		}
		return view_north_direction_at(view, &lat_lng)
	}
	lat_lng, err := view_converter_lat_lng_for_pixel(self, pixel, .Unwrapped)
	if err != nil {
		return mln_style.North_Direction_Unavailable{}
	}
	return view_north_direction_at(view, &lat_lng)
}

// Returns the `Camera_Options.bearing` value in `(-180, 180]` that aligns
// geographic `heading_deg` (clockwise from true North) with map-up at
// `lat_lng` (`view_bearing_for_heading_at`).
@(require_results)
view_converter_bearing_for_heading_at :: proc(
	self: ^View_Converter,
	lat_lng: ^mln_style.Lat_Lng,
	heading_deg: f64,
) -> (
	degrees: f64,
	ok: bool,
) {
	return view_bearing_for_heading_at(&self.view, lat_lng, heading_deg)
}

// Whether the globe hides `lat_lng`, standing on the projection's
// ground, from the camera; a Mercator view hides nothing.
@(require_results)
view_converter_is_location_occluded :: proc(self: ^View_Converter, lat_lng: ^mln_style.Lat_Lng) -> bool {
	return view_converter_pixel_for_lat_lng(self, lat_lng).occluded
}

// The location under `pixel`: on the projection's ground, or on the
// flat map (`map_lat_lng_for_pixel`). Fails with `.Invalid_Argument` for a
// NaN or infinite pixel.
view_converter_lat_lng_for_pixel :: proc(
	self: ^View_Converter,
	pixel: ^Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	lat_lng: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	return lat_lng_for_pixel(&self.view, self.ground, pixel, wrap_mode)
}

// The place of `lat_lng` in the view's world square (`[0, 1] × [0, 1]`
// for tile `0/0/0`, y down), the coordinate space of `Frame_Transform.matrix_`
// and `Free_Camera_Options.position`.
// Returns `NaN` components where the projection has no place for `lat_lng`.
@(require_results)
view_converter_world_for_lat_lng :: proc(self: ^View_Converter, lat_lng: ^mln_style.Lat_Lng) -> [2]f64 {
	return mln_style.world_mapping_world_from_lat_lng(view_world(&self.view), lat_lng)
}

// Batched `view_converter_world_for_lat_lng` over `lat_lngs`. Returns memory
// from `allocator`.
@(require_results)
view_converter_world_points_for_lat_lngs :: proc(
	self: ^View_Converter,
	lat_lngs: []mln_style.Lat_Lng,
	allocator := context.allocator,
) -> [][2]f64 {
	coords := make([]mln_style.Crs_Lat_Lng, len(lat_lngs), context.temp_allocator)
	for lat_lng, i in lat_lngs {
		coords[i] = mln_style.crs_lat_lng_from_lat_lng(lat_lng)
	}
	world := make([][2]f64, len(coords), context.temp_allocator)
	slice.fill(world, math.nan_f64())
	mln_style.world_mapping_world_from_lat_lngs(view_world(&self.view), coords, world)
	return slice.clone(world, allocator)
}

// The error where the view's projection has no location at `point`.
@(private = "file", require_results)
no_location_at :: proc(world: ^mln_style.World_Mapping, point: [2]f64) -> mln_style.Error {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "the projection \"")
	strings.write_string(&b, mln_style.world_mapping_name(world))
	strings.write_string(&b, "\" has no location at the world position ")
	support.write_rust_display_f64(&b, point.x)
	strings.write_string(&b, ", ")
	support.write_rust_display_f64(&b, point.y)
	return mln_style.error_invalid_argument(strings.to_string(b))
}

// The location that `world` answers for `point`, `coord`, in the world copy
// that `wrap_mode` asks for.
@(private = "file")
converted_lat_lng :: proc(
	world: ^mln_style.World_Mapping,
	coord: mln_style.Crs_Lat_Lng,
	point: [2]f64,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	lat_lng: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	if !mln_style.crs_lat_lng_is_finite(coord) {
		return {}, no_location_at(world, point)
	}
	lat_lng = mln_style.lat_lng_with_mode(coord.latitude, coord.longitude, .Unwrapped) or_return
	return mln_style.world_mapping_wrap(world, lat_lng) if wrap_mode == .Wrapped else lat_lng, nil
}

// The location of a point in the view's world square (`[0, 1] × [0, 1]`
// for tile `0/0/0`, y down), in the world copy `wrap_mode` asks for where
// the world wraps. Fails with `.Invalid_Argument` for a NaN or
// infinite point, or where the projection has no location.
view_converter_lat_lng_for_world :: proc(
	self: ^View_Converter,
	point: ^[2]f64,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	lat_lng: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	if !support.is_finite(point.x) || !support.is_finite(point.y) {
		return {}, mln_style.error_invalid_argument("world point coordinates must be finite")
	}
	world := view_world(&self.view)
	coords := [1]mln_style.Crs_Lat_Lng{mln_style.CRS_LAT_LNG_INVALID}
	mln_style.world_mapping_own_lat_lngs_from_world(world, {point^}, coords[:])
	return converted_lat_lng(world, coords[0], point^, wrap_mode)
}

// Batched `view_converter_lat_lng_for_world` over `points`. Returns memory
// from `allocator`, nothing on failure.
view_converter_lat_lngs_for_world_points :: proc(
	self: ^View_Converter,
	points: [][2]f64,
	wrap_mode: mln_style.Wrap_Mode,
	allocator := context.allocator,
) -> (
	lat_lngs: [dynamic]mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	for point in points {
		if !support.is_finite(point.x) || !support.is_finite(point.y) {
			return nil, mln_style.error_invalid_argument("world point coordinates must be finite")
		}
	}
	world := view_world(&self.view)
	coords := make([]mln_style.Crs_Lat_Lng, len(points), context.temp_allocator)
	slice.fill(coords, mln_style.CRS_LAT_LNG_INVALID)
	mln_style.world_mapping_own_lat_lngs_from_world(world, points, coords)
	lat_lngs = make([dynamic]mln_style.Lat_Lng, 0, len(coords), allocator)
	for coord, i in coords {
		lat_lng, lat_lng_err := converted_lat_lng(world, coord, points[i], wrap_mode)
		if lat_lng_err != nil {
			delete(lat_lngs)
			return nil, lat_lng_err
		}
		append(&lat_lngs, lat_lng)
	}
	return lat_lngs, nil
}

// The `(center, zoom)` that fits the screen box from `a` to `b` (logical
// pixels, y down) into the visible area, its middle at the focal point,
// at the current bearing, pitch, and roll, over the projection's ground.
// `ok` is false when the box is degenerate or covers no visible ground
// (such as a box drawn in the sky or off the globe).
@(require_results)
view_converter_camera_for_box :: proc(
	self: ^View_Converter,
	a, b: Screen_Coordinate,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	return camera_for_box(&self.view, self.ground, a, b)
}

// The camera, with its center in the copy of the world that it is in.
@(require_results)
view_converter_camera :: proc(self: ^View_Converter) -> Camera {
	return view_camera(&self.view)
}

// Where `lat_lng` lands on `view`'s screen (y down), in the copy of the world
// nearest its center: standing on `ground`, the ground a renderer drew of a
// terrain (`view_drawn_height_at`), or at sea level
// without one (nil).
@(private)
pixel_for_lat_lng :: proc(view: ^View, ground: ^Elevation, lat_lng: ^mln_style.Lat_Lng) -> Projected_Location {
	near := view_lat_lng_near_center(view, lat_lng)
	height := f64(0.0)
	if ground != nil {
		height = view_drawn_height_at(view, &near, ground) or_else view_center_altitude(view)
	}
	point, camera_distance := view_lat_lng_to_screen_coordinate_and_depth_at(view, &near, height)
	return {
		point = point,
		camera_distance = camera_distance,
		occluded = view_is_location_occluded_at(view, &near, height),
	}
}

// The location under `pixel` (y down) in `view`: on `ground`
// (`view_ground_at_pixel`), or at sea level without one (nil).
// Fails as `view_screen_coordinate_to_lat_lng_at`.
@(private)
lat_lng_for_pixel :: proc(
	view: ^View,
	ground: ^Elevation,
	pixel: ^Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	lat_lng: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	if ground != nil {
		if hit, ok := view_ground_at_pixel(view, pixel, ground); ok {
			return ground_hit_location(&hit, view_world(view), wrap_mode), nil
		}
	}
	return view_screen_coordinate_to_lat_lng_at(
		view,
		pixel,
		view_center_altitude(view) if ground != nil else 0.0,
		wrap_mode,
	)
}
