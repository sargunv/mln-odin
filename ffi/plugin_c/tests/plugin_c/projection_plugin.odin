#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of `mln_plugin.Projection_Plugin_Type` over the Plugin
// ABI (`mln_plugin_c.plugin_registrar_register_projection`), including
// lifecycle/drop, a plugin's panic, and `Source_Plugin` tile-fetch projection
// metadata (`Tile_Fetch_Info.projection_name` and `tile_bounds`).
//
// The library frees a plugin on whichever thread lets go of it last, so a
// plugin's box and what it shares with its test are from
// `support.process_allocator()`.

import "core:math"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import maplibre_native_c "mln:ffi/c"
import mln_plugin "mln:plugin_sdk"
import mln_projections "mln:plugins/projections"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Crosses threads.
Shared_Bool :: struct {
	using arc: support.Arc,
	set:       bool, // atomic
}

// Release it with `support.arc_release`.
shared_bool_create :: proc() -> ^Shared_Bool {
	return support.arc_create(Shared_Bool{set = false}, support.process_allocator())
}

shared_bool_load :: proc(self: ^Shared_Bool) -> bool {
	return sync.atomic_load_explicit(&self.set, .Seq_Cst)
}

Tracked_Identity :: struct {
	dropped: ^Shared_Bool, // Strong.
}

tracked_identity_destroy :: proc(plugin: ^Tracked_Identity) {
	sync.atomic_store_explicit(&plugin.dropped.set, true, .Seq_Cst)
	support.arc_release(plugin.dropped)
	plugin^ = {}
}

@(rodata)
tracked_identity_type := mln_plugin.Projection_Plugin_Type(Tracked_Identity) {
	desc    = tracked_identity_desc,
	forward = tracked_identity_forward,
	inverse = tracked_identity_inverse,
	destroy = tracked_identity_destroy,
}

tracked_identity_desc :: proc(plugin: ^Tracked_Identity) -> mln_plugin.Projection_Desc {
	return mln_plugin.projection_desc_make(
		"acme:tracked-identity",
		mln_plugin.Tile_Matrix_Set{{-90.0, 90.0}, 180.0},
		{-90.0, 90.0},
	)
}

tracked_identity_forward :: proc(
	plugin: ^Tracked_Identity,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	return {coord.longitude, coord.latitude}, true
}

tracked_identity_inverse :: proc(
	plugin: ^Tracked_Identity,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	return {point.y, point.x}, true
}

Panic_Projection :: struct {}

@(rodata)
panic_projection_type := mln_plugin.Projection_Plugin_Type(Panic_Projection) {
	desc    = panic_projection_desc,
	forward = panic_projection_forward,
	inverse = panic_projection_inverse,
}

panic_projection_desc :: proc(plugin: ^Panic_Projection) -> mln_plugin.Projection_Desc {
	return mln_plugin.projection_desc_make(
		"acme:panic",
		mln_plugin.Tile_Matrix_Set{{-90.0, 90.0}, 180.0},
		{-90.0, 90.0},
	)
}

panic_projection_forward :: proc(
	plugin: ^Panic_Projection,
	_coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	panic("boom in projection forward")
}

panic_projection_inverse :: proc(
	plugin: ^Panic_Projection,
	_point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	panic("boom in projection inverse")
}

Invalid_Name_Projection :: struct {}

@(rodata)
invalid_name_projection_type := mln_plugin.Projection_Plugin_Type(Invalid_Name_Projection) {
	desc    = invalid_name_projection_desc,
	forward = invalid_name_projection_forward,
	inverse = invalid_name_projection_inverse,
}

invalid_name_projection_desc :: proc(plugin: ^Invalid_Name_Projection) -> mln_plugin.Projection_Desc {
	return mln_plugin.projection_desc_make(
		"not-namespaced",
		mln_plugin.Tile_Matrix_Set{{-90.0, 90.0}, 180.0},
		{-90.0, 90.0},
	)
}

invalid_name_projection_forward :: proc(
	plugin: ^Invalid_Name_Projection,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	return {coord.longitude, coord.latitude}, true
}

invalid_name_projection_inverse :: proc(
	plugin: ^Invalid_Name_Projection,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	return {point.y, point.x}, true
}

expect_status :: proc(t: ^testing.T, err: mln_plugin.Error, want: mln_plugin.Status, loc := #caller_location) {
	if !testing.expect(t, err != nil, "the registration succeeded", loc = loc) {
		return
	}
	testing.expect_value(t, err.status, want, loc = loc)
}

// The world bounds of the projection `name`, which must be registered. They
// are valid while `registry` lives.
expect_world :: proc(
	registry: ^mln_engine.Registry,
	name, what: string,
	loc := #caller_location,
) -> mln_style.World_Mapping {
	projection := mln_style.style_registry_projection(registry.style, name)
	assert(projection != nil, what, loc)
	return mln_style.map_projection_world(projection)
}

@(test)
projection_plugin__projection_plugins_round_trip_panic_safely_and_drop_cleanly_over_c_plugin_abi :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	dropped := shared_bool_create()
	defer support.arc_release(dropped)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	epsg3413_err := registry_builder_register_projection(
		&builder,
		mln_projections.epsg3413_plugin_make(),
		&mln_projections.epsg3413_plugin_type,
	)
	expect_ok(epsg3413_err, "EPSG:3413")
	epsg4326_err := registry_builder_register_projection(
		&builder,
		mln_projections.Epsg4326_Plugin{},
		&mln_projections.epsg4326_plugin_type,
	)
	expect_ok(epsg4326_err, "EPSG:4326")
	planar_plugin := mln_projections.planar_plugin_make(200.0, 100.0, support.process_allocator())
	planar_err := registry_builder_register_projection(
		&builder,
		mln_projections.planar_plugin_meters_per_unit(planar_plugin, 0.3048),
		&mln_projections.planar_plugin_type,
	)
	expect_ok(planar_err, "planar")
	tracked_err := registry_builder_register_projection(
		&builder,
		Tracked_Identity{dropped = support.arc_clone(dropped)},
		&tracked_identity_type,
	)
	expect_ok(tracked_err, "tracked")
	expect_ok(registry_builder_register_projection(&builder, Panic_Projection{}, &panic_projection_type), "panic")

	// Duplicate registration fails with `.Already_Exists`.
	dup := registry_builder_register_projection(
		&builder,
		mln_projections.epsg3413_plugin_make(),
		&mln_projections.epsg3413_plugin_type,
	)
	expect_status(t, dup, .Already_Exists)

	// Invalid (unnamespaced) name fails with `.Invalid_Argument` and drops the plugin immediately.
	bad := registry_builder_register_projection(&builder, Invalid_Name_Projection{}, &invalid_name_projection_type)
	expect_status(t, bad, .Invalid_Argument)

	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "extract")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)
	{
		engine_reg := maplibre_native_c.extracted_registry_registry(&extracted)
		defer support.arc_release(engine_reg)

		// EPSG:3413 converts Nuuk as expected.
		polar := expect_world(engine_reg, mln_projections.EPSG_3413_NAME, "EPSG:3413")
		nuuk, nuuk_err := mln_style.lat_lng_make(64.18, -51.72)
		assert(nuuk_err == nil, "nuuk")
		world_pt := mln_style.world_mapping_world_from_lat_lng(&polar, &nuuk)
		back, back_err := mln_style.world_mapping_lat_lng_from_world(&polar, &world_pt)
		assert(back_err == nil, "inverse")
		testkit.expect_relative_eq(t, back.lat, nuuk.lat, epsilon = 1e-6)
		testkit.expect_relative_eq(t, back.lon, nuuk.lon, epsilon = 1e-6)

		// EPSG:4326 wraps horizontally with top-half valid_bounds.
		wgs84 := expect_world(engine_reg, mln_projections.EPSG_4326_NAME, "EPSG:4326")
		testing.expect(t, mln_style.world_mapping_wraps(&wgs84))
		testing.expect_value(t, mln_style.world_mapping_name(&wgs84), mln_projections.EPSG_4326_NAME)
		testkit.expect_relative_eq(t, mln_style.world_mapping_valid_world_box(&wgs84).max.y, 0.5, epsilon = 1e-12)

		// Planar uses Distance_Metric_Planar and meters_per_unit.
		planar := expect_world(engine_reg, mln_projections.PLANAR_NAME, "planar")
		expected_m := f64(200.0) * f64(0.3048)
		testkit.expect_relative_eq(
			t,
			mln_style.world_mapping_ground_meters_per_world_unit(&planar, mln_style.Crs_Lat_Lng{0.0, 0.0}, {1.0, 0.0}),
			expected_m,
			epsilon = 1e-12,
		)

		// Tracked identity converts cleanly.
		tracked := expect_world(engine_reg, "acme:tracked-identity", "tracked")
		ll, ll_err := mln_style.lat_lng_make(45.0, 45.0)
		assert(ll_err == nil, "ll")
		pt := mln_style.world_mapping_world_from_lat_lng(&tracked, &ll)
		testkit.expect_relative_eq(t, pt.x, 0.75, epsilon = 1e-12)
		testkit.expect_relative_eq(t, pt.y, 0.25, epsilon = 1e-12)

		// A projection's panic ends the process: it never unwinds, across the
		// FFI boundary or elsewhere, so a child converts the coordinate.
		panicking := expect_world(engine_reg, "acme:panic", "panic")
		if testkit.in_child_run() {
			out := [1][2]f64{{0.0, 0.0}}
			mln_style.world_mapping_world_from_lat_lngs(&panicking, {mln_style.Crs_Lat_Lng{0.0, 0.0}}, out[:])
			testing.expect(t, math.is_nan(out[0][0]) && math.is_nan(out[0][1]))
			return
		}
		run, ran := testkit.child_run(t, {#procedure})
		if ran {
			testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
			testing.expectf(
				t,
				strings.contains(run.output, "boom in projection forward"),
				"the child printed:\n%s",
				run.output,
			)
		}
	}

	testing.expect(t, !shared_bool_load(dropped))
	maplibre_native_c.extracted_registry_destroy(&extracted)
	registry_destroy(&registry)
	testing.expect(t, shared_bool_load(dropped), "projection plugin user_data should drop once every owner drops")
}

// What a `Recording_Source` saw of a fetch: the active projection's name and
// the tile's bounds in it.
Recording_Source_Fetch :: struct {
	projection: string, // Owned, from the array's allocator.
	bounds:     mln_plugin.Crs_Bounds,
}

// Crosses threads.
Fetches :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	fetches:   [dynamic]Recording_Source_Fetch, // guarded by mutex; Owned.
}

// Release it with `support.arc_release`.
fetches_create :: proc() -> ^Fetches {
	allocator := support.process_allocator()
	return support.arc_create(
		Fetches{fetches = make([dynamic]Recording_Source_Fetch, allocator)},
		proc(self: ^Fetches) {
			fetches_clear(self)
			delete(self.fetches)
			self.fetches = nil
		},
		allocator,
	)
}

fetches_push :: proc(self: ^Fetches, projection_name: string, tile_bounds: mln_plugin.Crs_Bounds) {
	sync.guard(&self.mutex)
	name := strings.clone(projection_name, self.fetches.allocator)
	append(&self.fetches, Recording_Source_Fetch{name, tile_bounds})
}

// In temp memory.
fetches_recorded :: proc(self: ^Fetches) -> []Recording_Source_Fetch {
	sync.guard(&self.mutex)
	recorded := make([]Recording_Source_Fetch, len(self.fetches), context.temp_allocator)
	for fetch, i in self.fetches {
		recorded[i] = {strings.clone(fetch.projection, context.temp_allocator), fetch.bounds}
	}
	return recorded
}

fetches_clear :: proc(self: ^Fetches) {
	sync.guard(&self.mutex)
	for fetch in self.fetches {
		delete(fetch.projection, self.fetches.allocator)
	}
	clear(&self.fetches)
}

// Crosses threads.
Recording_Source :: struct {
	source_plugin: mln_plugin.Source_Plugin,
	fetches:       ^Fetches, // Strong.
}

@(rodata)
recording_source_vtable := mln_plugin.Source_Plugin_VTable {
	options = recording_source_options,
	fetch_tile = recording_source_fetch_tile,
	destroy = proc(plugin: ^mln_plugin.Source_Plugin) {
		self := container_of(plugin, Recording_Source, "source_plugin")
		recording_source_destroy(self)
		free(self, support.process_allocator())
	},
}

recording_source_destroy :: proc(self: ^Recording_Source) {
	support.arc_release(self.fetches)
	self^ = {}
}

recording_source_options :: proc(plugin: ^mln_plugin.Source_Plugin) -> mln_plugin.Source_Type_Options {
	return {name = "acme:recording-source", min_zoom = 0.0, max_zoom = 4.0}
}

recording_source_fetch_tile :: proc(
	plugin: ^mln_plugin.Source_Plugin,
	info: mln_plugin.Tile_Fetch_Info,
	request: ^mln_plugin.Tile_Request,
) {
	self := container_of(plugin, Recording_Source, "source_plugin")
	fetches_push(self.fetches, info.projection_name, info.tile_bounds)
	_ = mln_plugin.tile_request_deliver(request, mln_plugin.Tile_Response_Empty{times = {}})
}

// Expects the bounds of a fetch to be `[-side, side]` on each axis, within
// `epsilon`.
expect_bounds :: proc(t: ^testing.T, bounds: mln_plugin.Crs_Bounds, side, epsilon: f64, loc := #caller_location) {
	testkit.expect_relative_eq(t, bounds.min.x, -side, epsilon = epsilon, loc = loc)
	testkit.expect_relative_eq(t, bounds.min.y, -side, epsilon = epsilon, loc = loc)
	testkit.expect_relative_eq(t, bounds.max.x, side, epsilon = epsilon, loc = loc)
	testkit.expect_relative_eq(t, bounds.max.y, side, epsilon = epsilon, loc = loc)
}

@(test)
projection_plugin__source_plugin_receives_registered_projection_name_and_tile_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	fetches := fetches_create()
	defer support.arc_release(fetches)
	dropped := shared_bool_create()

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	tracked_err := registry_builder_register_projection(
		&builder,
		Tracked_Identity{dropped = dropped},
		&tracked_identity_type,
	)
	expect_ok(tracked_err, "tracked")
	source := new_clone(
		Recording_Source{source_plugin = {vtable = &recording_source_vtable}, fetches = support.arc_clone(fetches)},
		support.process_allocator(),
	)
	expect_ok(registry_builder_register_source(&builder, &source.source_plugin), "source")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 256, 256)
	defer c_map_host_destroy(&host)
	style := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "projection": {"type": "acme:tracked-identity"},
        "sources": {"rec": {"type": "acme:recording-source"}},
        "layers": [{"id": "rec", "type": "circle", "source": "rec"}]
    }`
	c_map_host_set_style_json(&host, style)
	c_map_host_render_still(&host)

	recorded := fetches_recorded(fetches)
	testing.expect(t, len(recorded) != 0, "expected at least one tile fetch")
	for fetch in recorded {
		testing.expect_value(t, fetch.projection, "acme:tracked-identity")
		expect_bounds(t, fetch.bounds, 90.0, 1e-9)
	}

	// Switching back to Mercator reports "mercator" and Web Mercator tile bounds.
	fetches_clear(fetches)
	mercator_style := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "projection": {"type": "mercator"},
        "sources": {"rec": {"type": "acme:recording-source"}},
        "layers": [{"id": "rec", "type": "circle", "source": "rec"}]
    }`
	c_map_host_set_style_json(&host, mercator_style)
	c_map_host_render_still(&host)

	merc_recorded := fetches_recorded(fetches)
	testing.expect(t, len(merc_recorded) != 0, "expected Mercator tile fetch")
	half_world := f64(20_037_508.342_789_244)
	for fetch in merc_recorded {
		testing.expect_value(t, fetch.projection, "mercator")
		expect_bounds(t, fetch.bounds, half_world, 1e-3)
	}
}

Stretched_Projection :: struct {}

// A projection whose axes and descriptor fields all differ, so that one taken
// for another shows. It owns nothing, so `destroy` is nil.
@(rodata)
stretched_projection_type := mln_plugin.Projection_Plugin_Type(Stretched_Projection) {
	desc    = stretched_projection_desc,
	forward = stretched_projection_forward,
	inverse = stretched_projection_inverse,
}

stretched_projection_desc :: proc(plugin: ^Stretched_Projection) -> mln_plugin.Projection_Desc {
	return {
		name = "acme:stretched",
		tile_matrix_set = mln_plugin.Tile_Matrix_Set{{-300.0, 400.0}, 800.0},
		valid_bounds = mln_plugin.Crs_Bounds{{-300.0, -80.0}, {500.0, 90.0}},
		latitude_range = {-70.0, 85.0},
		meters_per_unit = 2.5,
		wraps = true,
		distance_metric = mln_plugin.Distance_Metric_Spherical{radius_m = 1000.0},
	}
}

stretched_projection_forward :: proc(
	plugin: ^Stretched_Projection,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	if coord.latitude > 80.0 {
		return {}, false
	}
	return {coord.longitude * 2.0, coord.latitude}, true
}

stretched_projection_inverse :: proc(
	plugin: ^Stretched_Projection,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	if point.y > 80.0 {
		return {}, false
	}
	return {point.y, point.x / 2.0}, true
}

@(test)
port__projection_plugin__a_projection_keeps_its_axes_and_descriptor_over_the_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	stretched_err := registry_builder_register_projection(&builder, Stretched_Projection{}, &stretched_projection_type)
	expect_ok(stretched_err, "stretched")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "extract")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)
	engine_reg := maplibre_native_c.extracted_registry_registry(&extracted)
	defer support.arc_release(engine_reg)
	stretched := expect_world(engine_reg, "acme:stretched", "stretched")

	testing.expect_value(t, mln_style.world_mapping_name(&stretched), "acme:stretched")
	testing.expect(t, mln_style.world_mapping_wraps(&stretched))
	testing.expect_value(t, mln_style.world_mapping_meters_per_unit(&stretched), 2.5)
	testing.expect_value(t, mln_style.world_mapping_latitude_range(&stretched), [2]f64{-70.0, 85.0})
	tiles := mln_style.world_mapping_tile_matrix_set(&stretched)
	testing.expect_value(t, tiles.origin, mln_style.Crs_Point{-300.0, 400.0})
	testing.expect_value(t, tiles.extent_at_zoom0, 800.0)
	metric, spherical := mln_style.world_mapping_distance_metric(&stretched).(mln_style.Distance_Metric_Spherical)
	testing.expect(t, spherical && metric.radius_m == 1000.0)
	box := mln_style.world_mapping_valid_world_box(&stretched)
	testkit.expect_relative_eq(t, box.min.x, 0.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, box.min.y, 0.3875, epsilon = 1e-12)
	testkit.expect_relative_eq(t, box.max.x, 1.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, box.max.y, 0.6, epsilon = 1e-12)

	// Only the coordinate without an answer has none.
	coords := [?]mln_style.Crs_Lat_Lng{{30.0, 50.0}, {82.0, 10.0}, {-40.0, -100.0}}
	world: [3][2]f64
	mln_style.world_mapping_world_from_lat_lngs(&stretched, coords[:], world[:])
	testkit.expect_relative_eq(t, world[0], [2]f64{0.5, 0.4625}, epsilon = 1e-12)
	testing.expect(t, math.is_nan(world[1][0]) && math.is_nan(world[1][1]))
	testkit.expect_relative_eq(t, world[2], [2]f64{0.125, 0.55}, epsilon = 1e-12)

	world[1] = {0.5, 0.39}
	back: [3]mln_style.Crs_Lat_Lng
	mln_style.world_mapping_own_lat_lngs_from_world(&stretched, world[:], back[:])
	for i in ([2]int{0, 2}) {
		testkit.expect_relative_eq(t, back[i].latitude, coords[i].latitude, epsilon = 1e-12)
		testkit.expect_relative_eq(t, back[i].longitude, coords[i].longitude, epsilon = 1e-12)
	}
	testing.expect(t, math.is_nan(back[1].latitude) && math.is_nan(back[1].longitude))
}
