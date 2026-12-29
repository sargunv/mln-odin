#+test
#+private file
// Tests that register the projection plugins on a `mln_engine.Registry_Builder`
// and exercise world mapping, wrapping, rectangular `valid_bounds`,
// `meters_per_unit`, and `Distance_Metric_Planar`.
package mln_plugins_projections_tests_integration

import "core:math"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_projections "mln:plugins/projections"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Whether `err` is nil; the test has failed otherwise.
expect_registered :: proc(t: ^testing.T, err: mln_plugin.Error, message: string, loc := #caller_location) -> bool {
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return testing.expectf(t, err == nil, "%s: %s", message, strings.to_string(b), loc = loc)
}

@(test)
all_plugins_register_and_validate :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	err := mln_engine.registry_builder_add_projection_plugin(
		&builder,
		mln_projections.epsg3413_plugin_make(),
		&mln_projections.epsg3413_plugin_type,
	)
	if !expect_registered(t, err, "EPSG:3413") do return
	err = mln_engine.registry_builder_add_projection_plugin(
		&builder,
		mln_projections.Epsg4326_Plugin{},
		&mln_projections.epsg4326_plugin_type,
	)
	if !expect_registered(t, err, "EPSG:4326") do return
	err = mln_engine.registry_builder_add_projection_plugin(
		&builder,
		mln_projections.planar_plugin_make(200.0, 100.0),
		&mln_projections.planar_plugin_type,
	)
	if !expect_registered(t, err, "planar") do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	style := registry.style
	testing.expect(t, mln_style.style_registry_projection(style, mln_projections.EPSG_3413_NAME) != nil)
	testing.expect(t, mln_style.style_registry_projection(style, mln_projections.EPSG_4326_NAME) != nil)
	testing.expect(t, mln_style.style_registry_projection(style, mln_projections.PLANAR_NAME) != nil)
}

@(test)
epsg4326_wraps_horizontally_and_uses_top_half_valid_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	err := mln_engine.registry_builder_add_projection_plugin(
		&builder,
		mln_projections.Epsg4326_Plugin{},
		&mln_projections.epsg4326_plugin_type,
	)
	if !expect_registered(t, err, "EPSG:4326") do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	projection := mln_style.style_registry_projection(registry.style, mln_projections.EPSG_4326_NAME)
	if !testing.expect(t, projection != nil, "registered") do return
	world := mln_style.map_projection_world(projection) // Borrowed: valid while `registry` lives.

	testing.expect(t, mln_style.world_mapping_wraps(&world))
	testing.expect_value(t, mln_style.world_mapping_name(&world), mln_projections.EPSG_4326_NAME)
	testing.expect(t, mln_style.world_mapping_is_geographic(&world))

	// Valid world box covers full width [0, 1] and top half [0, 0.5].
	valid := mln_style.world_mapping_valid_world_box(&world)
	testkit.expect_relative_eq(t, valid.min.x, 0.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, valid.max.x, 1.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, valid.min.y, 0.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, valid.max.y, 0.5, epsilon = 1e-12)

	// Wrapped longitude shifts by +1.0 in world X.
	origin, origin_err := mln_style.lat_lng_make(0.0, 0.0)
	if !testing.expect(t, origin_err == nil, "ll") do return
	a := mln_style.world_mapping_world_from_lat_lng(&world, &origin)
	wrapped, wrapped_err := mln_style.lat_lng_make(0.0, 360.0)
	if !testing.expect(t, wrapped_err == nil, "ll") do return
	b := mln_style.world_mapping_world_from_lat_lng(&world, &wrapped)
	testkit.expect_relative_eq(t, a.x, 0.5, epsilon = 1e-12)
	testkit.expect_relative_eq(t, a.y, 0.25, epsilon = 1e-12)
	testkit.expect_relative_eq(t, b.x, 1.5, epsilon = 1e-12)
	testkit.expect_relative_eq(t, b.y, 0.25, epsilon = 1e-12)

	// Height scale matches equatorial circumference.
	expected_circ := f64(math.TAU) * mln_plugin.MEAN_EARTH_RADIUS_M
	testkit.expect_relative_eq(
		t,
		mln_style.world_mapping_height_meters_per_world_unit(&world, &origin),
		expected_circ,
		max_relative = 1e-9,
	)
}

@(test)
planar_plugin_uses_euclidean_distance_and_meters_per_unit :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 200 ft x 100 ft floor plan.
	feet_to_meters := 0.3048
	planar := mln_projections.planar_plugin_make(200.0, 100.0)
	defer mln_projections.planar_plugin_destroy(&planar)
	planar = mln_projections.planar_plugin_name(planar, "acme:floor-plan")
	planar = mln_projections.planar_plugin_meters_per_unit(planar, feet_to_meters)
	corner_ll, has_corner := mln_projections.planar_plugin_inverse(&planar, mln_plugin.Crs_Point{200.0, 100.0})
	if !testing.expect(t, has_corner, "corner") do return
	round_trip, has_round_trip := mln_projections.planar_plugin_forward(&planar, corner_ll)
	if !testing.expect(t, has_round_trip, "round-trip") do return
	testkit.expect_relative_eq(t, round_trip.x, 200.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, round_trip.y, 100.0, epsilon = 1e-9)

	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	err := mln_engine.registry_builder_add_projection_plugin(&builder, planar, &mln_projections.planar_plugin_type)
	planar = {}
	if !expect_registered(t, err, "register planar") do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	projection := mln_style.style_registry_projection(registry.style, "acme:floor-plan")
	if !testing.expect(t, projection != nil, "registered") do return
	world := mln_style.map_projection_world(projection) // Borrowed: valid while `registry` lives.

	testing.expect(t, !mln_style.world_mapping_wraps(&world))
	testing.expect_value(t, mln_style.world_mapping_name(&world), "acme:floor-plan")
	testing.expect(t, !mln_style.world_mapping_is_geographic(&world))

	// Valid box covers [0, 1] x [0, 0.5] (200x100 inside 200x200 zoom-0 tile).
	valid := mln_style.world_mapping_valid_world_box(&world)
	testkit.expect_relative_eq(t, valid.min.x, 0.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, valid.max.x, 1.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, valid.min.y, 0.0, epsilon = 1e-12)
	testkit.expect_relative_eq(t, valid.max.y, 0.5, epsilon = 1e-12)

	// Ground and height meters per world unit both equal 200 * 0.3048 m everywhere.
	expected_meters := 200.0 * feet_to_meters
	origin, origin_err := mln_style.lat_lng_make(0.0, 0.0)
	if !testing.expect(t, origin_err == nil, "ll") do return
	testkit.expect_relative_eq(
		t,
		mln_style.world_mapping_height_meters_per_world_unit(&world, &origin),
		expected_meters,
		epsilon = 1e-12,
	)
	testkit.expect_relative_eq(
		t,
		mln_style.world_mapping_ground_meters_per_world_unit(
			&world,
			mln_style.Crs_Lat_Lng{0.0, 0.0},
			[2]f64{1.0, 0.0},
		),
		expected_meters,
		epsilon = 1e-12,
	)
	testkit.expect_relative_eq(
		t,
		mln_style.world_mapping_ground_meters_per_world_unit(
			&world,
			mln_style.Crs_Lat_Lng{20.0, 40.0},
			[2]f64{0.0, 1.0},
		),
		expected_meters,
		epsilon = 1e-12,
	)
}
