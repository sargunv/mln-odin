#+test
#+private file
package mln_engine

import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Fails the test if a registration did.
expect_added :: proc(t: ^testing.T, err: mln_plugin.Error, loc := #caller_location) {
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, err)
		testing.fail_now(t, strings.to_string(b), loc)
	}
}

// The status of a registration that must fail.
refused_status :: proc(t: ^testing.T, err: mln_plugin.Error, loc := #caller_location) -> mln_plugin.Status {
	if err == nil {
		testing.fail_now(t, "registered", loc)
	}
	return err.status
}

Planar_Feet_Plugin :: struct {}

@(rodata)
planar_feet_plugin_type := mln_plugin.Projection_Plugin_Type(Planar_Feet_Plugin) {
	desc    = planar_feet_plugin_desc,
	forward = planar_feet_plugin_forward,
	inverse = planar_feet_plugin_inverse,
}

planar_feet_plugin_desc :: proc(plugin: ^Planar_Feet_Plugin) -> mln_plugin.Projection_Desc {
	tms := mln_plugin.Tile_Matrix_Set{{0.0, 1000.0}, 1000.0}
	desc := mln_plugin.projection_desc_make("acme:floor-feet", tms, {-90.0, 90.0})
	desc.valid_bounds = mln_plugin.Crs_Bounds{{0.0, 500.0}, {1000.0, 1000.0}}
	desc.meters_per_unit = 0.3048
	desc.distance_metric = mln_plugin.Distance_Metric_Planar{}
	return desc
}

planar_feet_plugin_forward :: proc(
	plugin: ^Planar_Feet_Plugin,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	if !mln_plugin.lat_lng_is_finite(coord) {
		return {}, false
	}
	return {coord.longitude, coord.latitude}, true
}

planar_feet_plugin_inverse :: proc(
	plugin: ^Planar_Feet_Plugin,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	if !mln_plugin.crs_point_is_finite(point) {
		return {}, false
	}
	return {point.y, point.x}, true
}

@(test)
plugin__projection__tests__projection_plugin_registers_and_applies_metadata :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_added(t, registry_builder_add_projection_plugin(&builder, Planar_Feet_Plugin{}, &planar_feet_plugin_type))
	dup := registry_builder_add_projection_plugin(&builder, Planar_Feet_Plugin{}, &planar_feet_plugin_type)
	testing.expect_value(t, refused_status(t, dup), mln_plugin.Status.Already_Exists)

	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	projection := mln_style.style_registry_projection(registry.style, "acme:floor-feet")
	if projection == nil {
		testing.fail_now(t, "registered")
	}
	// Lent by the projection, valid while `registry` lives.
	world := mln_style.map_projection_world(projection)
	testing.expect_value(t, mln_style.world_mapping_name(&world), "acme:floor-feet")
	testing.expect(t, !mln_style.world_mapping_wraps(&world))
	testkit.expect_abs_diff_eq(t, mln_style.world_mapping_meters_per_unit(&world), 0.3048, epsilon = 1e-12)
	origin, origin_err := mln_style.lat_lng_make(0.0, 0.0)
	testing.expect(t, origin_err == nil)
	testkit.expect_abs_diff_eq(
		t,
		mln_style.world_mapping_height_meters_per_world_unit(&world, &origin),
		304.8,
		epsilon = 1e-9,
	)
	testkit.expect_abs_diff_eq(
		t,
		mln_style.world_mapping_ground_meters_per_world_unit(&world, mln_style.Crs_Lat_Lng{10.0, 10.0}, {1e-4, 0.0}),
		304.8,
		epsilon = 1e-9,
	)
	testing.expect_value(t, mln_style.world_mapping_valid_world_box(&world).max.y, 0.5)
}

Bad_Name_Plugin :: struct {}

@(rodata)
bad_name_plugin_type := mln_plugin.Projection_Plugin_Type(Bad_Name_Plugin) {
	desc    = bad_name_plugin_desc,
	forward = bad_name_plugin_forward,
	inverse = bad_name_plugin_inverse,
}

bad_name_plugin_desc :: proc(plugin: ^Bad_Name_Plugin) -> mln_plugin.Projection_Desc {
	return mln_plugin.projection_desc_make("mercator", mln_plugin.Tile_Matrix_Set{{0.0, 1.0}, 1.0}, {-90.0, 90.0})
}

bad_name_plugin_forward :: proc(
	plugin: ^Bad_Name_Plugin,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	return {coord.longitude, coord.latitude}, true
}

bad_name_plugin_inverse :: proc(
	plugin: ^Bad_Name_Plugin,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	return {point.y, point.x}, true
}

@(test)
plugin__projection__tests__invalid_projection_plugin_returns_invalid_argument :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	err := registry_builder_add_projection_plugin(&builder, Bad_Name_Plugin{}, &bad_name_plugin_type)
	testing.expect_value(t, refused_status(t, err), mln_plugin.Status.Invalid_Argument)
}

// A projection of plain x = longitude, y = latitude, whose points north of 50
// are out of its domain. `batches` counts the batch calls.
Counted_Plugin :: struct {
	drops:   ^int, // Borrowed: valid until the test ends.
	batches: ^int, // Borrowed: valid until the test ends.
}

counted_plugin_desc :: proc(plugin: ^Counted_Plugin) -> mln_plugin.Projection_Desc {
	desc := mln_plugin.projection_desc_make(
		"test:counted",
		mln_plugin.Tile_Matrix_Set{{-200.0, 100.0}, 400.0},
		{-80.0, 85.0},
	)
	desc.wraps = true
	return desc
}

counted_plugin_forward :: proc(
	plugin: ^Counted_Plugin,
	coord: mln_plugin.Lat_Lng,
) -> (
	point: mln_plugin.Crs_Point,
	ok: bool,
) {
	if coord.latitude > 50 {
		return {}, false
	}
	return {coord.longitude, coord.latitude}, true
}

counted_plugin_inverse :: proc(
	plugin: ^Counted_Plugin,
	point: mln_plugin.Crs_Point,
) -> (
	coord: mln_plugin.Lat_Lng,
	ok: bool,
) {
	if point.y > 50 {
		return {}, false
	}
	return {point.y, point.x}, true
}

counted_plugin_destroy :: proc(plugin: ^Counted_Plugin) {
	plugin.drops^ += 1
}

@(rodata)
counted_plugin_type := mln_plugin.Projection_Plugin_Type(Counted_Plugin) {
	desc    = counted_plugin_desc,
	forward = counted_plugin_forward,
	inverse = counted_plugin_inverse,
	destroy = counted_plugin_destroy,
}

// Batch procs, which leave one point of each batch as it was: the first of the
// first, the second of the second and so on.
counted_plugin_forward_batch :: proc(
	plugin: ^Counted_Plugin,
	coords: []mln_plugin.Lat_Lng,
	out: []mln_plugin.Crs_Point,
) {
	for coord, i in coords {
		if i != plugin.batches^ % 3 {
			out[i] = mln_plugin.Crs_Point{coord.longitude, coord.latitude}
		}
	}
	plugin.batches^ += 1
}

counted_plugin_inverse_batch :: proc(
	plugin: ^Counted_Plugin,
	points: []mln_plugin.Crs_Point,
	out: []mln_plugin.Lat_Lng,
) {
	for point, i in points {
		if i != plugin.batches^ % 3 {
			out[i] = mln_plugin.Lat_Lng{point.y, point.x}
		}
	}
	plugin.batches^ += 1
}

// A CRS built from a plugin converts any number of positions, in batches of 64,
// up to the shorter of its slices; what the plugin has no answer for is NaN. It
// destroys the plugin.
@(test)
port__plugin__projection__converts_in_batches_and_drops_the_plugin :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops, batches: int
	batched := counted_plugin_type
	batched.forward_batch = counted_plugin_forward_batch
	batched.inverse_batch = counted_plugin_inverse_batch
	for table in ([?]^mln_plugin.Projection_Plugin_Type(Counted_Plugin){&counted_plugin_type, &batched}) {
		dropped := drops
		crs := build_crs(
			support.erased_make(Counted_Plugin{&drops, &batches}, table.destroy),
			(^mln_plugin.Projection_Plugin_Type(struct {}))(table),
		)
		testing.expect_value(t, crs.name, "test:counted")
		testing.expect_value(t, crs.tile_matrix_set, mln_style.Tile_Matrix_Set{{-200, 100}, 400})
		testing.expect_value(t, crs.valid_bounds, mln_style.Crs_Bounds{{-200, -300}, {200, 100}})
		testing.expect_value(t, crs.latitude_range, [2]f64{-80, 85})
		testing.expect(t, crs.meters_per_unit == 1 && crs.wraps)
		testing.expect_value(t, crs.distance_metric, mln_style.DISTANCE_METRIC_EARTH)

		coords: [130]mln_style.Crs_Lat_Lng
		for &coord, i in coords {
			coord = {f64(i) / 2, -f64(i)}
		}
		points: [131]mln_style.Crs_Point
		points[130] = {7, 7}
		mln_style.crs_converter_forward(crs.converter, coords[:], points[:])
		testing.expect_value(t, points[130], mln_style.Crs_Point{7, 7})
		back: [129]mln_style.Crs_Lat_Lng
		inputs: [130]mln_style.Crs_Point
		for &input, i in inputs {
			input = {-f64(i), f64(i) / 2}
		}
		mln_style.crs_converter_inverse(crs.converter, inputs[:], back[:])
		for i in 0 ..< 130 {
			missing := i % 64 == i / 64 if table.forward_batch != nil else i > 100
			if missing {
				testing.expectf(t, points[i].x != points[i].x && points[i].y != points[i].y, "point %d", i)
			} else {
				testing.expectf(t, points[i] == {-f64(i), f64(i) / 2}, "point %d", i)
			}
			if i == 129 {
				break
			}
			if missing {
				testing.expectf(t, back[i].latitude != back[i].latitude, "position %d", i)
			} else {
				testing.expectf(t, back[i] == {f64(i) / 2, -f64(i)}, "position %d", i)
			}
		}
		first := [2]mln_style.Crs_Point{{7, 7}, {7, 7}}
		mln_style.crs_converter_forward(crs.converter, coords[4:8], first[:1])
		testing.expect_value(t, first[1], mln_style.Crs_Point{7, 7})
		testing.expect_value(t, drops, dropped)
		mln_style.crs_destroy(&crs)
		testing.expect_value(t, drops, dropped + 1)
	}
	testing.expect_value(t, batches, 7)
}
