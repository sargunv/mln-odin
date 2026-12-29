#+test
#+private file
package mln_engine

// A map whose style names a registered projection: the map finds it in its
// registry, and its views, conversions and camera helpers follow it.

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// A map of `size` pixels square whose registry has the built-in projections
// and `extra`. Takes ownership of each of `extra`. Free the map with
// `map_destroy`.
map_ :: proc(size: u32, extra: []mln_style.Crs, run_loop: ^Queue(struct {})) -> Map {
	builder := registry_builder()
	for crs in extra {
		add_err := registry_builder_add_projection(&builder, crs)
		fmt.assertf(add_err == nil, "the projection registers: %v", add_err)
	}
	options := MAP_OPTIONS_DEFAULT
	options.size = {size, size}
	pool_ := map_tests_pool()
	defer pool_destroy(&pool_)
	self, err := map_with_file_source(
		&stub_file_source_on_queue(run_loop, .Asynchronous).file_source,
		options,
		registry_builder_build(builder),
		&pool_,
	)
	fmt.assertf(err == nil, "map: %v", err)
	map_tests_hold_clock(&self)
	return self
}

// A style without sources in the projection `projection`, centered on
// `lng_lat` at `zoom`. In temp memory.
style :: proc(projection: string, lng_lat: [2]f64, zoom: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"version":8,"projection":{"type":"`)
	strings.write_string(&b, projection)
	strings.write_string(&b, `"},"center":[`)
	support.write_rust_display_f64(&b, lng_lat[0])
	strings.write_byte(&b, ',')
	support.write_rust_display_f64(&b, lng_lat[1])
	strings.write_string(&b, `],"zoom":`)
	support.write_rust_display_f64(&b, zoom)
	strings.write_string(&b, `,"sources":{},"layers":[]}`)
	return strings.to_string(b)
}

ll :: proc(lat, lng: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lng)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lng)
	return location
}

// Fails the test `t` with the error, if there is one.
unwrap :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// A number a test compares, NaN for nil, which passes no comparison.
number :: proc(value: Maybe(f64)) -> f64 {
	return value.? or_else math.nan_f64()
}

// As `number`.
angle_degrees :: proc(direction: mln_style.North_Direction) -> f64 {
	return number(mln_style.north_direction_angle_degrees(direction))
}

// Free it with `view_converter_destroy`.
converter_from_view :: proc(t: ^testing.T, view: ^Map_View, loc := #caller_location) -> View_Converter {
	converter, err := view_converter_from_view(view)
	unwrap(t, err, loc)
	return converter
}

// As `converter_from_view`.
converter_from_snapshot :: proc(t: ^testing.T, self: ^Map, loc := #caller_location) -> View_Converter {
	snapshot := map_snapshot(self)
	defer map_snapshot_destroy(&snapshot)
	return converter_from_view(t, &snapshot.view, loc)
}

meters_per_pixel_at :: proc(self: ^Map, location: mln_style.Lat_Lng) -> f64 {
	location := location
	converter := view_converter_make(self)
	defer view_converter_destroy(&converter)
	return view_converter_meters_per_pixel_at(&converter, &location)
}

converter_pixel :: proc(self: ^View_Converter, location: mln_style.Lat_Lng) -> Screen_Coordinate {
	location := location
	return view_converter_pixel_for_lat_lng(self, &location).point
}

map_pixel :: proc(self: ^Map, location: mln_style.Lat_Lng) -> Screen_Coordinate {
	location := location
	return map_pixel_for_lat_lng(self, &location).point
}

converter_location :: proc(
	t: ^testing.T,
	self: ^View_Converter,
	pixel: Screen_Coordinate,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	pixel := pixel
	location, err := view_converter_lat_lng_for_pixel(self, &pixel, .Unwrapped)
	unwrap(t, err, loc)
	return location
}

map_location :: proc(
	t: ^testing.T,
	self: ^Map,
	pixel: Screen_Coordinate,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	pixel := pixel
	location, err := map_lat_lng_for_pixel(self, &pixel, .Unwrapped)
	unwrap(t, err, loc)
	return location
}

// Borrowed: valid until the map is next changed.
view_of :: proc(self: ^Map) -> ^View {
	return &self.transform.state.view
}

fit_of :: proc(
	t: ^testing.T,
	self: ^Map,
	bounds: mln_style.Lat_Lng_Bounds,
	options: Camera_Fit_Options,
	loc := #caller_location,
) -> Camera_Options {
	bounds, options := bounds, options
	camera, err := map_camera_for_lat_lng_bounds(self, &bounds, &options)
	unwrap(t, err, loc)
	return camera
}

bounds_for :: proc(
	t: ^testing.T,
	self: ^Map,
	camera: Camera_Options,
	loc := #caller_location,
) -> mln_style.Lat_Lng_Bounds {
	camera := camera
	bounds, err := map_lat_lng_bounds_for_camera(self, &camera)
	unwrap(t, err, loc)
	return bounds
}

unwrapped_bounds_for :: proc(
	t: ^testing.T,
	self: ^Map,
	camera: Camera_Options,
	loc := #caller_location,
) -> mln_style.Lat_Lng_Bounds {
	camera := camera
	bounds, err := map_lat_lng_bounds_for_camera_unwrapped(self, &camera)
	unwrap(t, err, loc)
	return bounds
}

free_bearing :: proc(t: ^testing.T, self: ^Map, loc := #caller_location) {
	unwrap(
		t,
		map_set_camera_settings(self, &Camera_Settings_Options{bearing = Bearing_Limit(Bearing_Limit_Free{})}),
		loc,
	)
}

set_projection_json :: proc(t: ^testing.T, self: ^Map, json_: string, loc := #caller_location) {
	edit := map_edit_style(self)
	unwrap(t, mln_style.style_set_root_property_json(edit.style, "projection", json_), loc)
}

// A closure of `crs`.
same_position :: proc() -> support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
	return {call = proc(_: rawptr, position: [2]f64) -> [2]f64 {return position}}
}

@(test)
map__tests__registered_projection__a_projection_from_a_view_converts_in_its_registered_projection :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {north_polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {45.0, 70.0}, 3.0))
	map_jump_to(&map_, &Camera_Options{bearing = 20.0, pitch = 30.0})

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	view := &snapshot.view
	planar := view_projection_planar(mln_style.world_mapping_clone(view_world(view_of(&map_))))
	defer view_projection_destroy(&planar)
	testing.expect(t, view_projection_equal(&planar, &view.projection))
	projection := converter_from_view(t, view)
	defer view_converter_destroy(&projection)
	from_map := view_converter_make(&map_)
	defer view_converter_destroy(&from_map)
	for lat_lng in ([3]mln_style.Lat_Lng{ll(70.0, 45.0), ll(75.0, 10.0), ll(66.0, 80.0)}) {
		expected := converter_pixel(&from_map, lat_lng)
		actual := converter_pixel(&projection, lat_lng)
		testkit.expect_abs_diff_eq(t, actual.x, expected.x, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, actual.y, expected.y, epsilon = 1e-6)
		back := converter_location(t, &projection, actual)
		testkit.expect_abs_diff_eq(t, lat_lng.lat, back.lat, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, lat_lng.lon, back.lon, epsilon = 1e-9)
	}
	engine_view, view_err := map_view_to_view(view)
	unwrap(t, view_err)
	defer view_destroy(&engine_view)
	round_trip := view_map_view(&engine_view, view.extent.scale_factor)
	defer map_view_destroy(&round_trip)
	again := map_snapshot(&map_)
	defer map_snapshot_destroy(&again)
	testing.expectf(t, map_view_equal(&again.view, &round_trip), "%v, not %v", again.view, round_trip)
}

// A view says in one value what it draws in, so a view that a map drew on
// the globe, kept until after the map switched to the identity, still
// converts on the globe, and the map's views of the identity convert flat:
// no view pairs the globe's transition with a registered projection. A
// degree of latitude at 20 N spans 2048 / 180 pixels of the identity at
// zoom 2, and about half that on the globe.
@(test)
map__tests__registered_projection__a_kept_globe_view_draws_the_globe_and_the_maps_new_views_draw_flat :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	degree_of_latitude :: proc(t: ^testing.T, view: ^Map_View, loc := #caller_location) -> f64 {
		projection := converter_from_view(t, view, loc)
		defer view_converter_destroy(&projection)
		return abs(converter_pixel(&projection, ll(21.0, 10.0)).y - converter_pixel(&projection, ll(20.0, 10.0)).y)
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("globe", {10.0, 20.0}, 2.0))
	kept_snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&kept_snapshot)
	kept := &kept_snapshot.view
	testing.expectf(t, mln_style.map_projection_is_spherical(&kept.projection.from), "%v", kept.projection)
	on_the_globe := degree_of_latitude(t, kept)
	testing.expectf(t, on_the_globe < 7.0, "%v", on_the_globe)

	map_load_style_json(&map_, style("identity", {10.0, 20.0}, 2.0))
	flat_snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&flat_snapshot)
	flat := &flat_snapshot.view
	testing.expectf(t, mln_style.map_projection_name(&flat.projection.from) == "identity", "%v", flat.projection)
	testing.expect_value(t, degree_of_latitude(t, kept), on_the_globe)
	kept_camera_flat := kept^
	kept_camera_flat.projection = view_projection_clone(&flat.projection)
	defer view_projection_destroy(&kept_camera_flat.projection)
	for view in ([2]^Map_View{flat, &kept_camera_flat}) {
		testkit.expect_relative_eq(t, degree_of_latitude(t, view), f64(2048.0) / f64(180.0), max_relative = 1e-6)
	}
}

// Tile 1/1/0 of the identity spans lng 0..90 and lat 0..90, and fills the
// view of a style centered on its middle at zoom 1, in the map's and its
// views' conversions alike; Mercator would put 45° N well above the view's
// middle.
@(test)
map__tests__registered_projection__a_style_draws_in_the_registered_projection_it_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("identity", {45.0, 45.0}, 1.0))
	view := view_of(&map_)
	testing.expect_value(t, mln_style.world_mapping_name(view_world(view)), "identity")
	testing.expect_value(t, view_center(view, .Unwrapped), ll(45.0, 45.0))

	projection := converter_from_snapshot(t, &map_)
	defer view_converter_destroy(&projection)
	middle := converter_pixel(&projection, ll(45.0, 45.0))
	testkit.expect_abs_diff_eq(t, 256.0, middle.x, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 256.0, middle.y, epsilon = 1e-9)
	corner := Screen_Coordinate{0.0, 0.0}
	for top_left in ([2]mln_style.Lat_Lng{converter_location(t, &projection, corner), map_location(t, &map_, corner)}) {
		testkit.expect_abs_diff_eq(t, 90.0, top_left.lat, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, 0.0, top_left.lon, epsilon = 1e-6)
	}
	bottom_right := map_pixel(&map_, ll(0.0, 90.0))
	testkit.expect_abs_diff_eq(t, 512.0, bottom_right.x, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, 512.0, bottom_right.y, epsilon = 1e-5)
}

// A style that names a projection the registry doesn't have draws in
// Mercator, and the map warns once.
@(test)
map__tests__registered_projection__an_unregistered_projection_draws_mercator_with_a_warning :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:unknown", {10.0, 60.0}, 3.0))

	view := view_of(&map_)
	testing.expect(t, mln_style.world_mapping_wraps(view_world(view)))
	testkit.expect_abs_diff_eq(t, 60.0, view_center(view, .Unwrapped).lat, epsilon = 1e-9)
	testing.expect_value(
		t,
		log_capture_count(
			&log,
			.Warn,
			"mln_engine::general",
			"The style's projection isn't registered: the map draws in Mercator name=test:unknown",
		),
		1,
	)
}

// Checks that `view`'s center is at 70 N, 45 E, within 1e-9 degrees.
expect_center_at_70_45 :: proc(t: ^testing.T, view: ^View, loc := #caller_location) {
	center := view_center(view, .Unwrapped)
	testkit.expect_abs_diff_eq(t, 70.0, center.lat, epsilon = 1e-9, loc = loc)
	testkit.expect_abs_diff_eq(t, 45.0, center.lon, epsilon = 1e-9, loc = loc)
}

// The map finds a projection in its own registry, and the projection keeps
// its mapping while the style keeps naming it; a style that drops it
// draws Mercator, with the center where it was.
@(test)
map__tests__registered_projection__the_map_finds_a_projection_in_its_own_registry_and_leaves_it_with_the_style :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {north_polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {45.0, 70.0}, 3.0))

	view := view_of(&map_)
	testing.expect_value(t, mln_style.world_mapping_name(view_world(view)), "test:polar")
	expect_center_at_70_45(t, view)

	world := mln_style.world_mapping_clone(view_world(view))
	defer mln_style.world_mapping_destroy(&world)
	set_projection_json(t, &map_, `{"type":"test:polar"}`)
	testing.expect(t, mln_style.world_mapping_equal(world, view_world(view_of(&map_))^))
	set_projection_json(t, &map_, `{"type":"mercator"}`)
	view = view_of(&map_)
	testing.expect(t, mln_style.world_mapping_wraps(view_world(view)))
	expect_center_at_70_45(t, view)
}

@(test)
map__tests__registered_projection__a_view_whose_center_the_projection_has_no_place_for_is_refused :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	northern := crs("test:northern", {
			call = proc(_: rawptr, position: [2]f64) -> [2]f64 {
				if position[1] < 0.0 {
					return {math.nan_f64(), math.nan_f64()}
				}
				return position
			},
		}, same_position(), {-90.0, 90.0}, 180.0)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(256, {}, &run_loop)
	defer map_destroy(&map_)
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	view := &snapshot.view
	view.camera.center = ll(-10.0, 0.0)
	view_projection_destroy(&view.projection)
	view.projection = view_projection_planar(mapping(northern))

	converter, error := view_converter_from_view(view)
	defer view_converter_destroy(&converter)
	if error == nil {
		testing.fail_now(t, "the view is refused")
	}
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_Argument)
}

// A feature of tile `z/x/y` of type `kind`, whose rings are `rings` in
// tile coordinates.
Tile_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	kind:                  mln_style.Feature_Type,
	rings:                 mln_style.Tile_Feature_Geometry_Collection, // Owned.
}

@(rodata)
tile_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = tile_feature_feature_type,
	value_ref    = tile_feature_value_ref,
	geometries   = tile_feature_geometries,
}

tile_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return container_of(f, Tile_Feature, "geometry_tile_feature").kind
}

tile_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	_key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	return {}, false
}

tile_feature_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	return &container_of(f, Tile_Feature, "geometry_tile_feature").rings, nil
}

tile_feature_destroy :: proc(self: ^Tile_Feature) {
	mln_style.tile_feature_geometry_collection_destroy(&self.rings)
}

// Free it with `tile_feature_destroy`.
tile_feature :: proc(kind: mln_style.Feature_Type, rings: [][][2]i16) -> Tile_Feature {
	coordinates := make([dynamic]mln_style.Geometry_Coordinates)
	for ring in rings {
		points := make(mln_style.Geometry_Coordinates)
		append(&points, ..ring)
		append(&coordinates, points)
	}
	return {
		geometry_tile_feature = {vtable = &tile_feature_vtable},
		kind = kind,
		rings = mln_style.Tile_Feature_Geometry_Collection{rings = coordinates},
	}
}

// A queried feature is located through the projection: the top left of
// tile 2/1/2 is a quarter of the way across the identity's square and
// halfway down, at 45° W on the equator, where Web Mercator puts it at
// 90° W.
@(test)
map__tests__registered_projection__a_queried_feature_has_the_location_the_identity_gives_its_tile_coordinates :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Converted :: mln_style.Feature(f64, mln_style.Property_Map)
	// Free it with `mln_style.feature_destroy`.
	convert :: proc(
		t: ^testing.T,
		feature: ^Tile_Feature,
		tile: mln_style.Canonical_Tile_ID,
		world: ^mln_style.World_Mapping,
		loc := #caller_location,
	) -> Converted {
		geometries, geometries_err := mln_style.geometry_tile_feature_geometries(&feature.geometry_tile_feature)
		unwrap(t, geometries_err, loc)
		converted, err := convert_feature(&feature.geometry_tile_feature, geometries, tile, world)
		if err != nil {
			testing.fail_now(t, fmt.tprintf("%v", err), loc)
		}
		return converted
	}
	expect_lng_lats :: proc(
		t: ^testing.T,
		expected: [][2]f64,
		ring: ^geo_types.Line_String(f64),
		loc := #caller_location,
	) {
		same := len(ring.coords) == len(expected)
		if same {
			for coord, i in ring.coords {
				same &&= coord.x == expected[i][0] && coord.y == expected[i][1]
			}
		}
		testing.expectf(t, same, "%v, not %v", ring.coords, expected, loc = loc)
	}

	tile := mln_style.canonical_tile_id_make(2, 1, 2)
	identity_ := identity()
	defer mln_style.world_mapping_destroy(&identity_)
	point := tile_feature(.Point, {{{0, 0}}})
	defer tile_feature_destroy(&point)
	{
		converted := convert(t, &point, tile, &identity_)
		defer mln_style.feature_destroy(&converted)
		location, ok := converted.geometry.?
		expected, is_point := location.(geo_types.Point(f64))
		testing.expectf(
			t,
			ok && is_point && geo_types.point_equal(expected, geo_types.Point(f64){{-45.0, 0.0}}),
			"%v",
			converted.geometry,
		)
	}
	{
		converted := convert(t, &point, tile, &mln_style.mercator)
		defer mln_style.feature_destroy(&converted)
		location, ok := converted.geometry.?
		mercator, is_point := location.(geo_types.Point(f64))
		if !ok || !is_point {
			testing.fail_now(t, fmt.tprintf("a point: %v", converted.geometry))
		}
		testing.expect_value(t, mercator.coord.x, -90.0)
		testkit.expect_abs_diff_eq(t, 0.0, mercator.coord.y, epsilon = 1e-12)
	}

	// A square with a square hole, its rings in order, each corner where the
	// identity puts it: a tile's 8192 units are 45 degrees at zoom 2.
	square := [][2]i16{{0, 0}, {8192, 0}, {8192, 8192}, {0, 8192}, {0, 0}}
	hole := [][2]i16{{2048, 2048}, {2048, 6144}, {6144, 6144}, {6144, 2048}, {2048, 2048}}
	polygon := tile_feature(.Polygon, {square, hole})
	defer tile_feature_destroy(&polygon)
	feature := convert(t, &polygon, tile, &identity_)
	defer mln_style.feature_destroy(&feature)
	geometry, ok := feature.geometry.?
	converted, is_polygon := geometry.(geo_types.Polygon(f64))
	if !ok || !is_polygon {
		testing.fail_now(t, fmt.tprintf("a polygon: %v", feature.geometry))
	}
	expect_lng_lats(t, {{-45.0, 0.0}, {0.0, 0.0}, {0.0, -45.0}, {-45.0, -45.0}, {-45.0, 0.0}}, &converted.exterior)
	expect_lng_lats(
		t,
		{{-33.75, -11.25}, {-33.75, -33.75}, {-11.25, -33.75}, {-11.25, -11.25}, {-33.75, -11.25}},
		&converted.interiors[0],
	)
}

// The cap north of 60° N.
polar_cap :: proc() -> mln_style.Lat_Lng_Bounds {
	return mln_style.lat_lng_bounds_hull(ll(60.0, -180.0), ll(90.0, 180.0))
}

// A latitude and longitude of NaN for none.
center_of :: proc(camera: ^Camera_Options) -> (latitude, longitude: f64) {
	center, ok := camera.center.?
	if !ok {
		return math.nan_f64(), math.nan_f64()
	}
	return center.lat, center.lon
}

// The camera for the cap north of 60° N centers on the pole: the box's
// corners are the pole and two points on its edge, but it is fitted by
// samples across it, whose box in the world is the square around the
// pole.
@(test)
map__tests__registered_projection__the_camera_for_a_polar_cap_centers_on_the_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {0.0, 70.0}, 2.0))

	cap_ := polar_cap()
	camera := fit_of(t, &map_, cap_, {})
	latitude, _ := center_of(&camera)
	testkit.expect_abs_diff_eq(t, 90.0, latitude, epsilon = 1e-6)

	// The fitted camera shows the whole cap: its edge at 60° N, down the
	// view along the projection's central meridian, is just inside the
	// view's bottom edge, as far inside as the box grew by how far its
	// edges curve between samples.
	map_jump_to(&map_, &camera)
	edge := map_pixel(&map_, ll(60.0, -45.0))
	testing.expectf(t, 500.0 < edge.y && edge.y <= 512.0, "%v", edge)
}

// A box is fitted at a bearing by its samples turned with the view: a
// polar cap, round about its pole, fits at the same zoom at any bearing,
// where the corners of its world box would stick out at 45° and fit it
// half a zoom level out.
@(test)
map__tests__registered_projection__the_camera_for_a_polar_cap_fits_it_at_any_bearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	free_bearing(t, &map_)
	map_load_style_json(&map_, style("test:polar", {0.0, 70.0}, 2.0))

	cap_ := polar_cap()
	north_up := fit_of(t, &map_, cap_, {bearing = 0.0})
	turned := fit_of(t, &map_, cap_, {bearing = 45.0})
	testkit.expect_abs_diff_eq(t, number(north_up.zoom), number(turned.zoom), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 45.0, number(turned.bearing), epsilon = 1e-9)
	latitude, _ := center_of(&turned)
	testkit.expect_abs_diff_eq(t, 90.0, latitude, epsilon = 1e-6)
}

// A box of the identity is the rectangle of its corners: lng 0..90 and lat
// 0..90, half the square across, fill a 512-pixel view at zoom 1.
@(test)
map__tests__registered_projection__the_camera_for_a_box_of_the_identity_fills_the_view_with_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("identity", {0.0, 0.0}, 0.0))

	quarter := mln_style.lat_lng_bounds_hull(ll(0.0, 0.0), ll(90.0, 90.0))
	camera := fit_of(t, &map_, quarter, {})
	latitude, longitude := center_of(&camera)
	testkit.expect_abs_diff_eq(t, 45.0, latitude, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 45.0, longitude, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 1.0, number(camera.zoom), epsilon = 1e-6)
}

// The view's corners in a registered projection: north is up at the
// center's meridian only, so the area's eastmost location is at the view's
// top-right corner, not at its bottom-right one.
@(test)
map__tests__registered_projection__the_bounds_a_camera_shows_hold_every_corner_of_the_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {north_polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {0.0, 70.0}, 3.0))

	bounds := bounds_for(t, &map_, {})
	for pixel in ([4]Screen_Coordinate{{0.0, 0.0}, {512.0, 0.0}, {512.0, 512.0}, {0.0, 512.0}}) {
		corner := map_location(t, &map_, pixel)
		testing.expectf(t, mln_style.lat_lng_bounds_contains(&bounds, corner), "%v isn't in %v", corner, bounds)
	}
	top_right := map_location(t, &map_, {512.0, 0.0})
	bottom_right := map_location(t, &map_, {512.0, 512.0})
	testing.expectf(t, top_right.lon > bottom_right.lon, "%v %v", top_right, bottom_right)
	unwrapped := unwrapped_bounds_for(t, &map_, {})
	testing.expectf(t, mln_style.lat_lng_bounds_equal(&bounds, &unwrapped), "%v, not %v", unwrapped, bounds)
}

// A view around a pole where the meridians meet shows the pole and every
// longitude, though its corners and the middles of its edges are all south
// of the pole and leave out a quarter of the longitudes. With the pole
// above the view, the area's northmost location is in the middle of the
// view's top edge, north of both its ends.
@(test)
map__tests__registered_projection__the_bounds_a_camera_shows_hold_a_pole_in_the_view_and_the_middles_of_its_edges :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {0.0, 90.0}, 2.0))

	around_the_pole := bounds_for(t, &map_, {})
	corner := map_location(t, &map_, {0.0, 0.0})
	testkit.expect_abs_diff_eq(t, corner.lat, around_the_pole.sw.lat, epsilon = 1e-9)
	testing.expect_value(
		t,
		[3]f64{around_the_pole.ne.lat, around_the_pole.sw.lon, around_the_pole.ne.lon},
		[3]f64{90.0, -180.0, 180.0},
	)

	// North is up on the projection's central meridian.
	map_jump_to(&map_, &Camera_Options{center = ll(70.0, -45.0), zoom = 3.0})
	below_the_pole := bounds_for(t, &map_, {})
	top_left := map_location(t, &map_, {0.0, 0.0})
	top_middle := map_location(t, &map_, {256.0, 0.0})
	testing.expectf(t, top_left.lat < top_middle.lat, "%v %v", top_left, top_middle)
	testing.expect_value(t, below_the_pole.ne.lat, top_middle.lat)
	testing.expectf(t, below_the_pole.ne.lon - below_the_pole.sw.lon < 180.0, "%v", below_the_pole)
}

// Max bounds keep the center inside them, as Mercator's do, or with
// `Constrain_Mode.Screen` the whole view: at zoom 4 the identity's 180
// degrees are 8192 pixels, and a 200-pixel view centered on the bounds'
// corner reaches 100 pixels past it.
@(test)
map__tests__registered_projection__max_bounds_inside_the_identity_keep_the_center_or_with_screen_the_view :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		mode:   Constrain_Mode,
		corner: f64,
	}
	for case_ in ([2]Case{{.Height_Only, 10.0}, {.Screen, 10.0 - 100.0 * 180.0 / 8192.0}}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		options := MAP_OPTIONS_DEFAULT
		options.size = {200, 200}
		options.constrain_mode = case_.mode
		map_ := test_map(&stub_file_source_on_queue(&run_loop, .Asynchronous).file_source, options)
		defer map_destroy(&map_)
		map_load_style_json(&map_, style("identity", {0.0, 0.0}, 4.0))
		bounds := mln_style.lat_lng_bounds_hull(ll(-10.0, -10.0), ll(10.0, 10.0))
		unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{bounds = bounds}))

		map_jump_to(&map_, &Camera_Options{center = ll(80.0, 80.0)})
		center := view_center(view_of(&map_), .Unwrapped)
		testkit.expect_abs_diff_eq(t, case_.corner, center.lat, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, case_.corner, center.lon, epsilon = 1e-6)
	}
}

// A center past the pole, inside max bounds of the cap north of 60° N,
// stays where it is: the cap holds it, though the box of its corners
// doesn't.
@(test)
map__tests__registered_projection__a_center_beyond_the_pole_stays_inside_the_max_bounds_of_a_polar_cap :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {0.0, 70.0}, 3.0))
	cap_ := polar_cap()
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{bounds = cap_}))

	map_jump_to(&map_, &Camera_Options{center = ll(70.0, 45.0)})
	center := view_center(view_of(&map_), .Unwrapped)
	testkit.expect_abs_diff_eq(t, 70.0, center.lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 45.0, center.lon, epsilon = 1e-6)
}

// In a registered projection, meters per pixel are the ground distance on
// a sphere of 6,371,008.8 m from a location to the place 100 pixels from
// it along the screen's x axis, over 100, in pixels of the flat map,
// whatever the pitch; here of a polar stereographic projection at bearing
// 0. Mercator keeps its scale at the latitude.
@(test)
map__tests__registered_projection__meters_per_pixel_are_the_projections :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		center:   mln_style.Lat_Lng,
		zoom:     f64,
		location: mln_style.Lat_Lng,
		meters:   f64,
	}
	assert_meters :: proc(t: ^testing.T, expected, actual: f64, loc := #caller_location) {
		testkit.expect_relative_eq(t, actual, expected, max_relative = 1e-9, loc = loc)
	}
	camera :: proc(center: mln_style.Lat_Lng, zoom, bearing, pitch: f64) -> Camera_Options {
		return {center = center, zoom = zoom, bearing = bearing, pitch = pitch}
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	mercator_map := map_(512, {}, &run_loop)
	defer map_destroy(&mercator_map)
	map_load_style_json(&mercator_map, style("mercator", {10.0, 40.0}, 3.5))
	mercator := view_converter_make(&mercator_map)
	defer view_converter_destroy(&mercator)
	for latitude in ([3]f64{0.0, 40.0, -70.0}) {
		place := ll(latitude, 0.0)
		scale :=
			mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &place) /
			world_size(math.pow(f64(2.0), f64(3.5)))
		location := ll(latitude, 20.0)
		testing.expect_value(t, view_converter_meters_per_pixel_at(&mercator, &location), scale)
	}

	map_ := map_(512, {polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {-45.0, 70.0}, 4.0))
	cameras := [3]Case {
		{ll(70.0, -45.0), 4.0, ll(70.0, -45.0), 1_022.832_584_048_677_6},
		{ll(80.0, 30.0), 6.0, ll(81.0, 40.0), 261.998_661_983_620_9},
		{ll(60.0, -100.0), 8.0, ll(60.1, -100.2), 61.535_774_394_909_105},
	}
	for case_ in cameras {
		jump := camera(case_.center, case_.zoom, 0.0, 0.0)
		map_jump_to(&map_, &jump)
		assert_meters(t, case_.meters, meters_per_pixel_at(&map_, case_.location))
	}
	first := cameras[0]
	jump := camera(first.center, first.zoom, 0.0, 45.0)
	map_jump_to(&map_, &jump)
	assert_meters(t, first.meters, meters_per_pixel_at(&map_, first.location))
}

// In an equirectangular projection, a degree of longitude spans less ground
// than a degree of latitude away from the equator. At bearing 0 the screen's x
// axis runs along the parallel at 20 N; at bearing 90 it runs south, and
// 100 pixels at zoom 2, where the square's 180 degrees are 2048 pixels,
// span that many degrees of a meridian, on the sphere of 6,371,008.8 m.
@(test)
map__tests__registered_projection__meters_per_pixel_follow_the_screens_x_axis :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {equirectangular("test:equirectangular")}, &run_loop)
	defer map_destroy(&map_)
	free_bearing(t, &map_)
	map_load_style_json(&map_, style("test:equirectangular", {10.0, 20.0}, 2.0))
	location := ll(20.0, 10.0)
	testkit.expect_abs_diff_eq(t, 9_182.565_332_549_524, meters_per_pixel_at(&map_, location), epsilon = 1e-6)

	map_jump_to(&map_, &Camera_Options{bearing = 90.0})
	degrees := f64(100.0) * f64(180.0) / f64(2048.0)
	along_the_meridian := f64(6_371_008.8) * math.to_radians(degrees) / f64(100.0)
	testkit.expect_abs_diff_eq(t, along_the_meridian, meters_per_pixel_at(&map_, location), epsilon = 1e-6)
}

// At zoom 25, the 100 pixels that an equirectangular projection's meters per
// pixel are measured across are 6 cm of the parallel at 60 N, which the spherical law
// of cosines rounds to no distance at all: a pixel still spans its share of
// the parallel, whose length is half the earth's mean circumference there.
@(test)
map__tests__registered_projection__meters_per_pixel_hold_at_the_highest_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {equirectangular("test:equirectangular")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:equirectangular", {10.0, 60.0}, 2.0))
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	view := &snapshot.view
	view.camera.zoom = 25.0
	projection := converter_from_view(t, view)
	defer view_converter_destroy(&projection)
	half_parallel := f64(math.PI) * f64(6_371_008.8) * math.cos(math.to_radians(f64(60.0)))
	expected := half_parallel / (f64(512.0) * support.powi(f64(2.0), 25))
	location := ll(60.0, 10.0)
	testkit.expect_relative_eq(
		t,
		expected,
		view_converter_meters_per_pixel_at(&projection, &location),
		max_relative = 1e-6,
	)
}

// A style edit sets a registered projection by its name, as it sets a
// built-in one, and the map draws in it, its center where it was.
@(test)
map__tests__registered_projection__a_registered_projection_set_from_rust_draws_the_map_in_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {north_polar_stereographic("test:polar")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("mercator", {45.0, 70.0}, 3.0))
	testing.expect(t, mln_style.world_mapping_wraps(view_world(view_of(&map_))))

	projection := mln_style.Projection{}
	unwrap(t, mln_style.projection_set_name(&projection, "test:polar"))
	{
		edit := map_edit_style(&map_)
		unwrap(t, mln_style.style_apply(edit.style, projection))
	}

	view := view_of(&map_)
	testing.expect_value(t, mln_style.world_mapping_name(view_world(view)), "test:polar")
	testing.expect_value(t, mln_style.projection_plain_name(map_.style.style.projection) or_else "", "test:polar")
	expect_center_at_70_45(t, view)
}

// Over terrain in a registered projection, the ground a screen point shows
// is located through the projection, and a location stands on the ground
// drawn at its place in the projection's world square: here ground that
// rises eastward across the identity's square.
@(test)
map__tests__registered_projection__ground_hits_are_located_through_the_registered_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("identity", {45.0, 45.0}, 1.0))
	map_jump_to(&map_, &Camera_Options{pitch = 50.0})
	// The identity's world is 180 m wide: the eye is about 90 m up.
	ground := slope_create(0.5, 10.0, 20.0)
	defer elevation_release(ground)
	view := view_of(&map_)

	for at in ([3][2]f64{{256.0, 256.0}, {100.0, 362.0}, {400.0, 452.0}}) {
		x, y := at[0], at[1]
		point := Screen_Coordinate{x, y}
		hit, ok := view_ground_at_pixel(view, &point, ground)
		if !ok {
			testing.fail_now(t, "the ground")
		}
		location, location_err := lat_lng_for_pixel(view, ground, &point, .Unwrapped)
		unwrap(t, location_err)
		expected, expected_err := mln_style.world_mapping_lat_lng_from_world(view_world(view), &hit.world)
		unwrap(t, expected_err)
		testing.expect_value(t, location, expected)
		testing.expect_value(t, ground_hit_location(&hit, view_world(view), .Unwrapped), expected)

		drawn := view_drawn_height_at(view, &location, ground) or_else math.nan_f64()
		testkit.expect_abs_diff_eq(t, hit.height, drawn, epsilon = 1e-3)
		back := pixel_for_lat_lng(view, ground, &location).point
		testkit.expect_abs_diff_eq(t, x, back.x, epsilon = 1e-4)
		testkit.expect_abs_diff_eq(t, y, back.y, epsilon = 1e-4)
	}
}

// A queued terrain elevation report from a previous coordinate system is
// ignored after the style switches to another CRS, and a `View_Converter`
// never attaches ground drawn in another world mapping.
@(test)
map__tests__registered_projection__stale_terrain_report_from_previous_crs_is_ignored_after_switch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// In temp memory.
	terrain_style :: proc(projection: string) -> string {
		return strings.concatenate(
			{
				`{"version":8,"projection":{"type":"`,
				projection,
				`"},"terrain":{"source":"dem"},"sources":{"dem":{"type":"raster-dem","tiles":["https://example.invalid/{z}/{x}/{y}.png"]}},"layers":[]}`,
			},
			context.temp_allocator,
		)
	}
	has_ground :: proc(self: ^Map) -> bool {
		ground := map_ground(self)
		defer elevation_release(ground)
		return ground != nil
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(256, {}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, terrain_style("mercator"))
	mercator_ground := flat(1000.0, 1000.0)
	defer elevation_release(mercator_ground)
	report(&map_, ground_event(mercator_ground))
	testing.expect(t, has_ground(&map_))

	// Switching to `identity` drops Mercator terrain, and a queued Mercator
	// terrain report arriving afterward is rejected rather than restoring it.
	map_load_style_json(&map_, terrain_style("identity"))
	testing.expect(t, !has_ground(&map_))
	report(&map_, ground_event(mercator_ground))
	testing.expect(t, !has_ground(&map_))

	// Direct `view_converter_with_ground` also ignores ground from another CRS.
	identity_converter := view_converter_with_ground(
		converter_from_snapshot(t, &map_),
		elevation_retain(mercator_ground),
	)
	defer view_converter_destroy(&identity_converter)
	place := ll(10.0, 20.0)
	expect_absent(t, view_converter_elevation(&identity_converter, &place))
}

// In a wrapping registered CRS, `map_lat_lng_bounds_for_camera` keeps longitudes
// wrapped to `[-180, 180]`, while `map_lat_lng_bounds_for_camera_unwrapped`
// stays continuous across the antimeridian and normalized to the center's
// wrapped world copy.
@(test)
map__tests__registered_projection__wrapping_registered_bounds_respect_unwrapped_and_antimeridian :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_west_east :: proc(
		t: ^testing.T,
		west, east: f64,
		bounds: ^mln_style.Lat_Lng_Bounds,
		loc := #caller_location,
	) {
		testkit.expect_abs_diff_eq(t, west, bounds.sw.lon, epsilon = 1e-6, loc = loc)
		testkit.expect_abs_diff_eq(t, east, bounds.ne.lon, epsilon = 1e-6, loc = loc)
	}

	world_crs := crs("test:wrap4326", same_position(), same_position(), {-180.0, 180.0}, 360.0)
	world_crs.wraps = true

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {world_crs}, &run_loop)
	defer map_destroy(&map_)
	// At zoom 2, a 512px view spans 90° horizontally (±45° around center).
	map_load_style_json(&map_, style("test:wrap4326", {175.0, 0.0}, 2.0))

	wrapped := bounds_for(t, &map_, {})
	expect_west_east(t, -180.0, 180.0, &wrapped)
	testing.expect(t, mln_style.lat_lng_bounds_contains(&wrapped, ll(0.0, 179.0)))
	testing.expect(t, mln_style.lat_lng_bounds_contains(&wrapped, ll(0.0, -179.0)))

	unwrapped := unwrapped_bounds_for(t, &map_, {})
	expect_west_east(t, 130.0, 220.0, &unwrapped)

	// Panned one full world copy east (`365°` = `5°` in copy +1):
	// both wrapped and unwrapped bounds normalize around `5°`.
	center, center_err := mln_style.lat_lng_with_mode(0.0, 365.0, .Unwrapped)
	unwrap(t, center_err)
	copy_east := Camera_Options {
		center = center,
	}
	wrapped_copy := bounds_for(t, &map_, copy_east)
	unwrapped_copy := unwrapped_bounds_for(t, &map_, copy_east)
	expect_west_east(t, -40.0, 50.0, &wrapped_copy)
	expect_west_east(t, -40.0, 50.0, &unwrapped_copy)
}

// Ground of `mapping` where no tile was drawn.
Empty_Ground :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	mapping:   mln_style.World_Mapping, // Owned.
}

@(rodata)
empty_ground_vtable := Elevation_VTable {
	at         = empty_ground_at,
	min_at     = empty_ground_at,
	surface_at = empty_ground_surface_at,
	range      = empty_ground_range,
	world      = empty_ground_world,
}

// A new strong reference; release it with `elevation_release`. Takes ownership
// of `world`.
empty_ground_create :: proc(world: mln_style.World_Mapping) -> ^Elevation {
	self := support.arc_create(Empty_Ground{mapping = world}, proc(self: ^Empty_Ground) {
		mln_style.world_mapping_destroy(&self.mapping)
	})
	self.elevation = {
		owner  = &self.arc,
		vtable = &empty_ground_vtable,
	}
	return &self.elevation
}

// For `at` and `min_at`.
empty_ground_at :: proc(self: ^Elevation, _: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0, false
}

empty_ground_surface_at :: proc(self: ^Elevation, _: [2]f64) -> (meters: f64, ok: bool) {
	return 0, false
}

empty_ground_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return 0.0, 0.0, false
}

empty_ground_world :: proc(self: ^Elevation) -> mln_style.World_Mapping {
	return mln_style.world_mapping_clone(&container_of(self, Empty_Ground, "elevation").mapping)
}

@(test)
map__tests__registered_projection__north_direction_and_bearing_for_heading_follow_projection_and_camera :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	UNAVAILABLE :: mln_style.North_Direction(mln_style.North_Direction_Unavailable{})
	at_pole :: proc(pole: mln_style.Pole) -> mln_style.North_Direction {
		return pole
	}
	direction_at :: proc(self: ^View_Converter, location: mln_style.Lat_Lng) -> mln_style.North_Direction {
		location := location
		return view_converter_north_direction_at(self, &location)
	}
	direction_at_pixel :: proc(self: ^View_Converter, pixel: Screen_Coordinate) -> mln_style.North_Direction {
		pixel := pixel
		return view_converter_north_direction_at_pixel(self, &pixel)
	}
	bearing_at :: proc(self: ^View_Converter, location: mln_style.Lat_Lng, heading: f64) -> Maybe(f64) {
		location := location
		bearing, ok := view_converter_bearing_for_heading_at(self, &location, heading)
		return bearing if ok else nil
	}
	snapshot_direction :: proc(self: ^Map) -> mln_style.North_Direction {
		snapshot := map_snapshot(self)
		defer map_snapshot_destroy(&snapshot)
		return snapshot.north_direction
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(
		512,
		{north_polar_stereographic("test:polar"), equirectangular("test:eq4326"), disc("test:disc")},
		&run_loop,
	)
	defer map_destroy(&map_)
	free_bearing(t, &map_)

	// 1. Mercator: bearing, roll, north_orientation, and pole handling.
	map_load_style_json(&map_, style("mercator", {0.0, 20.0}, 3.0))
	map_jump_to(&map_, &Camera_Options{bearing = 35.0, roll = 15.0})
	{
		conv := map_view_converter(&map_)
		defer view_converter_destroy(&conv)
		testing.expect(t, view_converter_is_geographic(&conv))
		testkit.expect_abs_diff_eq(t, -50.0, angle_degrees(view_converter_north_direction(&conv)), epsilon = 1e-6)
		testing.expect_value(t, snapshot_direction(&map_), view_converter_north_direction(&conv))
		testing.expect_value(t, direction_at(&conv, ll(90.0, 0.0)), at_pole(.North))
		testing.expect_value(t, direction_at(&conv, ll(-90.0, 0.0)), at_pole(.South))
		testkit.expect_abs_diff_eq(t, 90.0, number(bearing_at(&conv, ll(20.0, 0.0), 90.0)), epsilon = 1e-6)
		testing.expect_value(t, bearing_at(&conv, ll(90.0, 0.0), 0.0), nil)
	}

	map_set_viewport_options(&map_, &Viewport_Options{north_orientation = .Rightwards})
	{
		conv := map_view_converter(&map_)
		defer view_converter_destroy(&conv)
		testkit.expect_abs_diff_eq(t, 40.0, angle_degrees(view_converter_north_direction(&conv)), epsilon = 1e-6)
	}
	map_set_viewport_options(&map_, &Viewport_Options{north_orientation = .Upwards})
	map_jump_to(&map_, &Camera_Options{bearing = 0.0, roll = 0.0})

	// 2. Globe: convergence off-center, occlusion on far side, and poles.
	map_load_style_json(&map_, style("globe", {0.0, 0.0}, 1.0))
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 1.0, bearing = 25.0})
	{
		globe := map_view_converter(&map_)
		defer view_converter_destroy(&globe)
		testing.expect(t, view_converter_is_geographic(&globe))
		testkit.expect_abs_diff_eq(t, -25.0, angle_degrees(view_converter_north_direction(&globe)), epsilon = 1e-6)
		testing.expect_value(t, direction_at(&globe, ll(0.0, 180.0)), UNAVAILABLE)
		// Off-center in northern-eastern hemisphere tilts meridian toward the pole.
		ne := angle_degrees(direction_at(&globe, ll(45.0, 45.0)))
		testing.expectf(t, ne < -25.0, "expected meridian convergence toward pole, got %v", ne)
	}

	// 3. Polar stereographic: north points toward the pole, bearing_for_heading_at
	//    resets true North to screen-up, and the pole reports AtPole(North).
	map_load_style_json(&map_, style("test:polar", {90.0, 70.0}, 3.0))
	map_jump_to(&map_, &Camera_Options{center = ll(70.0, 90.0), zoom = 3.0, bearing = 0.0})
	{
		polar := map_view_converter(&map_)
		defer view_converter_destroy(&polar)
		testing.expect(t, view_converter_is_geographic(&polar))
		testkit.expect_abs_diff_eq(t, -90.0, angle_degrees(view_converter_north_direction(&polar)), epsilon = 1e-3)
		testkit.expect_abs_diff_eq(t, -90.0, angle_degrees(direction_at_pixel(&polar, {256.0, 256.0})), epsilon = 1e-3)
		reset_bearing := number(bearing_at(&polar, ll(70.0, 90.0), 0.0))
		testkit.expect_abs_diff_eq(t, -90.0, reset_bearing, epsilon = 1e-3)
		map_jump_to(&map_, &Camera_Options{bearing = reset_bearing})
		testkit.expect_abs_diff_eq(t, 0.0, angle_degrees(snapshot_direction(&map_)), epsilon = 1e-3)
		conv := map_view_converter(&map_)
		defer view_converter_destroy(&conv)
		testing.expect_value(t, direction_at(&conv, ll(90.0, 0.0)), at_pole(.North))
		testing.expect_value(t, bearing_at(&conv, ll(90.0, 0.0), 0.0), nil)
	}

	// 4. Non-conformal equirectangular at 60°N (cos 60° = 0.5):
	//    a 45° geographic heading projects to atan2(2, 1) ≈ 63.4349°.
	map_load_style_json(&map_, style("test:eq4326", {0.0, 60.0}, 3.0))
	map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = 3.0, bearing = 0.0})
	{
		eq := map_view_converter(&map_)
		defer view_converter_destroy(&eq)
		testing.expect(t, view_converter_is_geographic(&eq))
		testkit.expect_abs_diff_eq(t, 0.0, angle_degrees(view_converter_north_direction(&eq)), epsilon = 1e-4)
		testkit.expect_abs_diff_eq(
			t,
			math.to_degrees(libc.atan2(f64(2.0), f64(1.0))),
			number(bearing_at(&eq, ll(60.0, 0.0), 45.0)),
			epsilon = 1e-3,
		)
	}

	// 5. Out-of-domain pixel and coordinate in a bounded disc projection report `Unavailable` or nothing,
	//    even when terrain ground is attached.
	map_load_style_json(&map_, style("test:disc", {0.0, 0.0}, 0.0))
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 0.0, bearing = 0.0})
	{
		// `view_converter_with_ground` uses `bare` up.
		bare := map_view_converter(&map_)
		testing.expect_value(t, direction_at_pixel(&bare, {2.0, 2.0}), UNAVAILABLE)
		testing.expect_value(t, direction_at(&bare, ll(70.0, 70.0)), UNAVAILABLE)
		testing.expect_value(t, bearing_at(&bare, ll(70.0, 70.0), 0.0), nil)

		disc_world := mln_style.world_mapping_clone(view_world(view_of(&map_)))
		disc_with_ground := view_converter_with_ground(bare, empty_ground_create(disc_world))
		defer view_converter_destroy(&disc_with_ground)
		testing.expect_value(t, direction_at_pixel(&disc_with_ground, {2.0, 2.0}), UNAVAILABLE)
	}

	// 6. Planar projection (`identity`) is non-geographic.
	map_load_style_json(&map_, style("identity", {0.0, 0.0}, 2.0))
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 2.0, bearing = 0.0})
	id := map_view_converter(&map_)
	defer view_converter_destroy(&id)
	testing.expect(t, !view_converter_is_geographic(&id))
	testing.expect_value(t, view_converter_north_direction(&id), UNAVAILABLE)
	testing.expect_value(t, snapshot_direction(&map_), UNAVAILABLE)
	testing.expect_value(t, bearing_at(&id, ll(0.0, 0.0), 0.0), nil)
}

@(test)
map__tests__registered_projection__view_converter_world_points_match_the_active_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(512, {north_polar_stereographic("test:polar"), disc("test:disc")}, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style("test:polar", {45.0, 70.0}, 3.0))

	conv := map_view_converter(&map_)
	defer view_converter_destroy(&conv)
	samples := [3]mln_style.Lat_Lng{ll(90.0, 0.0), ll(70.0, 45.0), ll(65.0, -120.0)}
	batched := view_converter_world_points_for_lat_lngs(&conv, samples[:])
	defer delete(batched, context.allocator)
	if len(batched) != len(samples) {
		testing.fail_now(t, "a point for each sample")
	}
	testkit.expect_abs_diff_eq(t, 0.5, batched[0].x, epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, 0.5, batched[0].y, epsilon = 1e-12)
	for &coord, i in samples {
		world := &batched[i]
		testing.expect_value(t, view_converter_world_for_lat_lng(&conv, &coord), world^)
		back, back_err := view_converter_lat_lng_for_world(&conv, world, .Unwrapped)
		unwrap(t, back_err)
		testkit.expect_abs_diff_eq(t, coord.lat, back.lat, epsilon = 1e-7)
		if coord.lat < 90.0 {
			testkit.expect_abs_diff_eq(t, coord.lon, back.lon, epsilon = 1e-7)
		}
	}
	back_batch, batch_err := view_converter_lat_lngs_for_world_points(&conv, batched, .Unwrapped)
	unwrap(t, batch_err)
	defer delete(back_batch)
	testing.expect_value(t, len(back_batch), len(samples))
	expect_invalid_argument :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
		testing.expect(t, err != nil && err.kind == .Invalid_Argument, loc = loc)
	}
	no_place := [2]f64{math.nan_f64(), 0.5}
	_, no_place_err := view_converter_lat_lng_for_world(&conv, &no_place, .Wrapped)
	expect_invalid_argument(t, no_place_err)

	// Out-of-domain world points on a bounded disc projection are rejected rather than clamped.
	map_load_style_json(&map_, style("test:disc", {0.0, 0.0}, 0.0))
	disc_ := map_view_converter(&map_)
	defer view_converter_destroy(&disc_)
	outside := [2]f64{1.0, 1.0}
	_, outside_err := view_converter_lat_lng_for_world(&disc_, &outside, .Wrapped)
	expect_invalid_argument(t, outside_err)
	outside_batch, outside_batch_err := view_converter_lat_lngs_for_world_points(&disc_, {outside}, .Wrapped)
	defer delete(outside_batch)
	expect_invalid_argument(t, outside_batch_err)
}
