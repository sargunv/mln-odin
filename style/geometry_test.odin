#+test
#+private file
package mln_style

import "core:slice"
import "core:testing"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

@(test)
geometry__tests__for_each_point_visits_every_point_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	p :: proc(x: f64) -> [2]f64 {
		return {x, -x}
	}
	line :: proc(xs: []f64) -> geo_types.Line_String(f64) {
		coords := make([dynamic][2]f64, 0, len(xs))
		for x in xs {
			append(&coords, p(x))
		}
		return geo_types.Line_String(f64){coords}
	}
	empty := geo_types.geometry_collection_make(f64)
	multi_point := make([dynamic]geo_types.Point(f64), 0, 2)
	append(&multi_point, geo_types.Point(f64){p(2.0)}, geo_types.Point(f64){p(3.0)})
	multi_line_string := make([dynamic]geo_types.Line_String(f64), 0, 2)
	append(&multi_line_string, line({5.0}), line({6.0}))
	interiors := make([dynamic]geo_types.Line_String(f64), 0, 1)
	append(&interiors, line({9.0}))
	multi_polygon := make([dynamic]geo_types.Polygon(f64), 0, 1)
	append(&multi_polygon, geo_types.polygon_make(line({10.0}), make([dynamic]geo_types.Line_String(f64))))
	inner := make([dynamic]geo_types.Geometry(f64), 0, 1)
	append(&inner, geo_types.Geometry(f64)(geo_types.Point(f64){p(11.0)}))
	parts := make([dynamic]geo_types.Geometry(f64), 0, 8)
	append(
		&parts,
		geo_types.Geometry(f64)(empty),
		geo_types.Geometry(f64)(geo_types.Point(f64){p(1.0)}),
		geo_types.Geometry(f64)(geo_types.Multi_Point(f64){multi_point}),
		geo_types.Geometry(f64)(line({4.0})),
		geo_types.Geometry(f64)(geo_types.Multi_Line_String(f64){multi_line_string}),
		// `polygon_make` closes the exterior: 7, 8, 7.
		geo_types.Geometry(f64)(geo_types.polygon_make(line({7.0, 8.0}), interiors)),
		geo_types.Geometry(f64)(geo_types.Multi_Polygon(f64){multi_polygon}),
		geo_types.Geometry(f64)(geo_types.Geometry_Collection(f64){geometries = inner}),
	)
	geometry := geo_types.Geometry(f64)(geo_types.Geometry_Collection(f64){geometries = parts})
	defer geo_types.geometry_destroy(&geometry)
	xs: [dynamic]f64
	defer delete(xs)
	for_each_point(&geometry, proc(point: ^[2]f64, xs: ^[dynamic]f64) {
			append(xs, point.x)
		}, &xs)
	testing.expect(t, slice.equal(xs[:], []f64{1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 7.0, 9.0, 10.0, 11.0}))
}

// Every kind of geometry: its feature type, and its points in order.
@(test)
port__geometry__each_kind_has_its_type_and_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	c :: proc(x: f64) -> [2]f64 {
		return {x, -x}
	}
	ring :: proc(x: f64) -> geo_types.Line_String(f64) {
		return geo_types.Line_String(f64){slice.clone_to_dynamic([][2]f64{c(x), c(x + 0.5)})}
	}
	none := make([dynamic]geo_types.Line_String(f64))
	holes := slice.clone_to_dynamic([]geo_types.Line_String(f64){ring(8.0), ring(9.0)})
	polygons := slice.clone_to_dynamic(
		[]geo_types.Polygon(f64){geo_types.polygon_make(ring(7.0), holes), geo_types.polygon_make(ring(10.0), none)},
	)
	points := slice.clone_to_dynamic([]geo_types.Point(f64){geo_types.Point(f64){c(5.0)}})
	lines := slice.clone_to_dynamic([]geo_types.Line_String(f64){ring(6.0)})
	cases := [?]struct {
		geometry: geo_types.Geometry(f64),
		type:     Feature_Type,
		points:   [][2]f64,
	} {
		{geo_types.Point(f64){c(1.0)}, .Point, {{1.0, -1.0}}},
		{geo_types.Line(f64){start = c(1.0), end = c(2.0)}, .Line_String, {{1.0, -1.0}, {2.0, -2.0}}},
		{ring(3.0), .Line_String, {{3.0, -3.0}, {3.5, -3.5}}},
		{geo_types.polygon_make(ring(4.0), none), .Polygon, {{4.0, -4.0}, {4.5, -4.5}, {4.0, -4.0}}},
		{geo_types.Multi_Point(f64){points}, .Point, {{5.0, -5.0}}},
		{geo_types.Multi_Line_String(f64){lines}, .Line_String, {{6.0, -6.0}, {6.5, -6.5}}},
		{
			geo_types.Multi_Polygon(f64){polygons},
			.Polygon,
			{
				{7.0, -7.0},
				{7.5, -7.5},
				{7.0, -7.0},
				{8.0, -8.0},
				{8.5, -8.5},
				{8.0, -8.0},
				{9.0, -9.0},
				{9.5, -9.5},
				{9.0, -9.0},
				{10.0, -10.0},
				{10.5, -10.5},
				{10.0, -10.0},
			},
		},
		{
			geo_types.rect_make(c(11.0), c(12.0)),
			.Polygon,
			{{12.0, -12.0}, {12.0, -11.0}, {11.0, -11.0}, {11.0, -12.0}, {12.0, -12.0}},
		},
		{geo_types.Triangle(f64){c(13.0), c(14.0), c(13.5)}, .Polygon, {{13.0, -13.0}, {14.0, -14.0}, {13.5, -13.5}}},
		{geo_types.geometry_collection_make(f64), .Unknown, {}},
	}
	for &case_ in cases {
		testing.expect_value(t, to_feature_type(&case_.geometry), case_.type)
		visited: [dynamic][2]f64
		for_each_point(&case_.geometry, proc(point: ^[2]f64, visited: ^[dynamic][2]f64) {
				append(visited, point^)
			}, &visited)
		testing.expectf(t, slice.equal(visited[:], case_.points), "%v: %v", case_.type, visited)
	}
	testing.expect_value(t, to_feature_type((^geo_types.Geometry(f64))(nil)), Feature_Type.Unknown)
}
