#+test
#+private file
package mln_style

import "core:fmt"
import "core:testing"

@(require) import "mln:support" // feature: spatial-expressions
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

when FEATURE_SPATIAL_EXPRESSIONS {
	@(test)
	expression__forms__within__tests__empty_feature_collection_is_a_parse_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		document, json_err := serde_json.from_str(`["within", {"type": "FeatureCollection", "features": []}]`)
		if json_err != nil {
			testing.fail_now(t, "test JSON")
		}
		defer serde_json.value_destroy(&document)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		ctx := parsing_context_make(functions)
		defer parsing_context_destroy(&ctx)
		convertible := convertible_from_t(&document)
		parsed, parsed_ok := parsing_context_parse_expression(&ctx, &convertible, nil)
		if parsed_ok {
			support.arc_release(parsed)
		}
		testing.expect(t, !parsed_ok)
		errors := parsing_context_errors(&ctx, context.temp_allocator)
		testing.expect_value(t, len(errors), 1)
		if len(errors) == 1 {
			testing.expect_value(t, errors[0].message, POLYGON_REQUIRED)
		}
	}
}

Point_Feature :: struct {
	geometry_tile_feature: Geometry_Tile_Feature,
	geometry:              Tile_Feature_Geometry_Collection, // Owned.
}

point_feature_vtable := Geometry_Tile_Feature_VTable {
	feature_type = point_feature_feature_type,
	value_ref    = point_feature_value_ref,
	geometries   = point_feature_geometries,
}

// A point feature of `geometry`. Takes ownership of `geometry`; free the
// feature with `point_feature_destroy`.
point_feature_make :: proc(geometry: Tile_Feature_Geometry_Collection) -> Point_Feature {
	return Point_Feature{geometry_tile_feature = {vtable = &point_feature_vtable}, geometry = geometry}
}

// A collection of one ring of the one point `p`.
one_point :: proc(p: [2]i16) -> Tile_Feature_Geometry_Collection {
	rings := make([dynamic]Geometry_Coordinates, 0, 1)
	ring := make(Geometry_Coordinates, 0, 1)
	append(&ring, p)
	append(&rings, ring)
	return Tile_Feature_Geometry_Collection{rings = rings}
}

point_feature_destroy :: proc(f: ^Point_Feature) {
	tile_feature_geometry_collection_destroy(&f.geometry)
}

point_feature_feature_type :: proc(f: ^Geometry_Tile_Feature) -> Feature_Type {
	return .Point
}

point_feature_value_ref :: proc(f: ^Geometry_Tile_Feature, key: string) -> (value: Value_Ref, ok: bool) {
	return
}

point_feature_geometries :: proc(
	f: ^Geometry_Tile_Feature,
) -> (
	geometries: ^Tile_Feature_Geometry_Collection,
	err: Error,
) {
	self := container_of(f, Point_Feature, "geometry_tile_feature")
	return &self.geometry, nil
}

// A square around `center`, far out in tile coordinates, where the
// cross products of its edges overflow `i64`. Returns memory from
// `context.allocator`; free it with `delete`.
far_square :: proc(half: i64, center: [2]i64) -> [dynamic][2]i64 {
	corners := [?][2]i64{{-half, -half}, {half, -half}, {half, half}, {-half, half}, {-half, -half}}
	result := make([dynamic][2]i64, 0, len(corners))
	for c in corners {
		append(&result, center + c)
	}
	return result
}

@(test)
expression__forms__within__tests__far_coordinates_do_not_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	half := i64(1) << 40
	center := [2]i64{COORDINATE_LIMIT - half, -(COORDINATE_LIMIT - half)}
	polygon := make([dynamic][dynamic][2]i64, 0, 1)
	append(&polygon, far_square(half, center))
	defer {
		for ring in polygon {
			delete(ring)
		}
		delete(polygon)
	}
	testing.expect(t, point_within_polygon(center, polygon[:], .Outside))
	outside := [2]i64{center.x - half - 1, center.y}
	testing.expect(t, !point_within_polygon(outside, polygon[:], .Outside))
	on_edge := [2]i64{center.x + half, center.y + 3}
	testing.expect(t, point_within_polygon(on_edge, polygon[:], .Inside))
	testing.expect(t, !point_within_polygon(on_edge, polygon[:], .Outside))
	// A line from the center out of the square crosses its edge.
	testing.expect(t, !line_string_within_polygon({center, outside}, polygon[:]))
	testing.expect(t, line_string_within_polygon({center, {center.x + 5, center.y - 7}}, polygon[:]))
}

// The edge's crossing of the point's y is compared exactly, not
// truncated: (1, 1) is left of the edge from (0, 0) to (3, 2), which
// crosses y = 1 at x = 1.5.
@(test)
expression__forms__within__tests__ray_crossing_is_exact :: proc(t: ^testing.T) {
	testkit.begin(t)
	p1, p2 := [2]i64{0, 0}, [2]i64{3, 2}
	testing.expect(t, ray_intersect([2]i64{1, 1}, p1, p2))
	testing.expect(t, !ray_intersect([2]i64{2, 1}, p1, p2))
	testing.expect(t, ray_intersect([2]i64{1, 1}, p2, p1))
	testing.expect(t, !ray_intersect([2]i64{2, 1}, p2, p1))
}

// Parses `json` as an expression, failing the test when it doesn't parse.
// Release the result with `support.arc_release`.
parse_document :: proc(t: ^testing.T, ctx: ^Parsing_Context, json_: string, loc := #caller_location) -> ^Shared_Expr {
	document, json_err := serde_json.from_str(json_)
	if json_err != nil {
		testing.fail_now(t, "test JSON", loc)
	}
	defer serde_json.value_destroy(&document)
	convertible := convertible_from_t(&document)
	within, ok := parsing_context_parse_expression(ctx, &convertible, nil)
	if !ok {
		testing.fail_now(t, "parses", loc)
	}
	return within
}

// Whether `within` holds for a point feature at `point` in `canonical`, as
// the expression evaluates it. The error lives in temp memory.
is_within_at :: proc(
	within: ^Expr,
	canonical: ^Canonical_Tile_ID,
	point: [2]i16,
	world: ^World_Mapping = nil,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	feature := point_feature_make(one_point(point))
	defer point_feature_destroy(&feature)
	params := Evaluation_Context {
		feature   = &feature.geometry_tile_feature,
		canonical = canonical,
	}
	if world != nil {
		params.world = world
	}
	return expr_evaluate(within, &params)
}

// Whether `value` is the boolean `expected`, without an error.
is_bool :: proc(value: Expression_Value, err: Evaluation_Error, expected: bool) -> bool {
	b, is_bool_value := value.(bool)
	return err == nil && is_bool_value && b == expected
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// A collection's polygons and multi-polygons all count, and its other
	// geometries are skipped.
	@(test)
	expression__forms__within__tests__within_a_collection_is_within_any_of_its_polygons :: proc(t: ^testing.T) {
		testkit.begin(t)
		// At z3, tile (4, 3) spans 0° to 45° east and 0° to about 41° north.
		document := `["within", {"type": "FeatureCollection", "features": [
		{"type": "Feature", "properties": {}, "geometry": {"type": "Polygon", "coordinates": [[[0, 0], [1, 0], [1, 1], [0, 0]]]}},
		{"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [10, 10]}},
		{"type": "Feature", "properties": {}, "geometry": null},
		{"type": "Feature", "properties": {}, "geometry": {"type": "MultiPolygon", "coordinates": [
			[[[2, 2], [3, 2], [3, 3], [2, 2]]],
			[[[30, 0], [40, 0], [40, 10], [30, 10], [30, 0]]]
		]}}
	]}]`
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		ctx := parsing_context_make(functions)
		defer parsing_context_destroy(&ctx)
		within := parse_document(t, &ctx, document)
		defer support.arc_release(within)
		errors := parsing_context_errors(&ctx, context.temp_allocator)
		testing.expectf(t, len(errors) == 0, "%v", errors)
		canonical := canonical_tile_id_make(3, 4, 3)
		// 35°E 5°N, in the last polygon.
		value, err := is_within_at(&within.expr, &canonical, {6372, 7281})
		testing.expect(t, is_bool(value, err, true))
		// 20°E 5°N, in none.
		value, err = is_within_at(&within.expr, &canonical, {3641, 7281})
		testing.expect(t, is_bool(value, err, false))
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// Polygons without a position parse, and contain nothing, even a point
	// in a tile's buffer.
	@(test)
	expression__forms__within__tests__nothing_is_within_polygons_without_a_position :: proc(t: ^testing.T) {
		testkit.begin(t)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		ctx := parsing_context_make(functions)
		defer parsing_context_destroy(&ctx)
		Case :: struct {
			canonical: Canonical_Tile_ID,
			point:     [2]i16,
		}
		for document in ([]string{`["within", {"type": "MultiPolygon", "coordinates": []}]`, `["within", {"type": "Polygon", "coordinates": [[]]}]`}) {
			within := parse_document(t, &ctx, document)
			defer support.arc_release(within)
			for c in ([]Case{{canonical_tile_id_make(3, 3, 3), {10, 10}}, {canonical_tile_id_make(3, 0, 3), {-5, 10}}}) {
				canonical := c.canonical
				value, err := is_within_at(&within.expr, &canonical, c.point)
				testing.expectf(t, is_bool(value, err, false), "%s at %v of %v", document, c.point, c.canonical)
			}
		}
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// A polygon keeps its place past Mercator's latitude limit: a point on
	// the top edge of the tile grid, about 85.05 N, is inside one that
	// reaches 86 N, where the polygon's edge is above the grid.
	@(test)
	expression__forms__within__tests__a_polygon_reaches_past_mercators_latitude_limit :: proc(t: ^testing.T) {
		testkit.begin(t)
		document := `["within", {"type": "Polygon",
		"coordinates": [[[-10, 80], [10, 80], [10, 86], [-10, 86], [-10, 80]]]}]`
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		ctx := parsing_context_make(functions)
		defer parsing_context_destroy(&ctx)
		within := parse_document(t, &ctx, document)
		defer support.arc_release(within)
		canonical := canonical_tile_id_make(0, 0, 0)
		value, err := is_within_at(&within.expr, &canonical, {4096, 0})
		testing.expect(t, is_bool(value, err, true))
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// A feature's tile coordinates are a place in the world square of its
	// map's projection: in the identity's, where tile 0/0/0 spans -90 to 90
	// on both axes, the point at 45 E, 45 N is three quarters across and a
	// quarter down, which Web Mercator's formulas would put at 90 E, 66.5 N.
	@(test)
	expression__forms__within__tests__features_are_within_in_the_world_of_their_tile :: proc(t: ^testing.T) {
		testkit.begin(t)
		document := `["within", {"type": "Polygon",
		"coordinates": [[[44, 44], [46, 44], [46, 46], [44, 46], [44, 44]]]}]`
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		ctx := parsing_context_make(functions)
		defer parsing_context_destroy(&ctx)
		within := parse_document(t, &ctx, document)
		defer support.arc_release(within)
		crs := support.arc_create(crs_identity(), crs_destroy)
		identity := world_mapping_make(crs)
		defer world_mapping_destroy(&identity)
		canonical := canonical_tile_id_make(0, 0, 0)
		point := [2]i16{6144, 2048}
		value, err := is_within_at(&within.expr, &canonical, point, &identity)
		testing.expect(t, is_bool(value, err, true))
		value, err = is_within_at(&within.expr, &canonical, point)
		testing.expect(t, is_bool(value, err, false))
		mercator := World_Mapping{}
		value, err = is_within_at(&within.expr, &canonical, point, &mercator)
		testing.expect(t, is_bool(value, err, false))

		// A world that doesn't wrap has no copy to move a point to: one at
		// the identity's left edge, 90 W, stays there, where a world east
		// would put it at 90 E, inside the polygon.
		document = `["within", {"type": "Polygon",
		"coordinates": [[[80, -10], [100, -10], [100, 10], [80, 10], [80, -10]]]}]`
		within_east := parse_document(t, &ctx, document)
		defer support.arc_release(within_east)
		value, err = is_within_at(&within_east.expr, &canonical, {1, 4096}, &identity)
		testing.expect(t, is_bool(value, err, false))
	}
}

// `json_` as a style value; the test fails when it isn't JSON. Free it with
// `feature_value_destroy`.
style_value :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> Feature_Value {
	document, err := serde_json.from_str(json_, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, "test JSON", loc)
	}
	return json_to_value(&document)
}

// Drops, copies and the wire: a copy equals its original and serializes as
// it does, the wire's copy finds the same geometry, and one of another
// geometry is unequal. The test's allocator reports what isn't freed.
@(test)
port__expression__forms__within__a_copy_and_the_wire_keep_every_kind_of_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	sources := [?]string {
		`{"type":"Polygon","coordinates":[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]],[[4.5,1.5],[5.5,1.5],[5.5,2.5],[4.5,1.5]]]}`,
		`{"type":"MultiPolygon","coordinates":[[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]]],[[[4.5,1.5],[5.5,1.5],[5.5,2.5],[4.5,1.5]]]]}`,
		`{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]]]},"id":"a","properties":{"b":[1,null]},"c":-2}`,
		`{"type":"FeatureCollection","features":[{"type":"Feature","geometry":null,"properties":null},{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]]]},"properties":{}}]}`,
	}
	withins: [len(sources)]Within
	defer for &within in withins {
		within_destroy(&within)
	}
	for source, i in sources {
		within, err := within_try_from_feature_value(style_value(t, source))
		if err != nil {
			testing.fail_now(t, fmt.tprintf("%s: %v", source, err))
		}
		withins[i] = within
	}
	for &within, i in withins {
		for &other, j in withins {
			testing.expectf(t, within_equal(&within, &other) == (i == j), "%s, %s", sources[i], sources[j])
		}

		copied := within_clone(&within)
		testing.expectf(t, within_equal(&within, &copied), "%s", sources[i])
		value := feature_value_from_within(copied)
		defer feature_value_destroy(&value)
		original := style_value(t, sources[i])
		defer feature_value_destroy(&original)
		testing.expectf(t, feature_value_equal(&value, &original), "%s", sources[i])

		w: mln_wire.Writer
		within_write(&within, &w)
		bytes_, write_err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expectf(t, write_err == nil, "%s", sources[i])
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		read, read_ok := within_read(Within, &r)
		defer within_destroy(&read)
		testing.expectf(t, read_ok && len(r.bytes) == 0 && within_equal(&within, &read), "%s", sources[i])
	}
}

// What fails to parse frees what it read before the error, on the wire too.
@(test)
port__expression__forms__within__a_value_that_is_none_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	for source in ([]string{`{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]},"properties":{}},{"type":"Feature","geometry":{"type":"Point","coordinates":[1]},"properties":{}}]}`, `{"type":"Feature","geometry":null,"properties":{}}`, `{"type":"Unknown"}`, `["within",{"type":"Polygon","coordinates":[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]],[[4.5,1.5],[5.5,1.5],[5.5,2.5],[4.5,1.5]]]}]`}) {
		_, err := within_try_from_feature_value(style_value(t, source))
		testing.expectf(t, err != nil, "%s", source)

		value := style_value(t, source)
		defer feature_value_destroy(&value)
		w: mln_wire.Writer
		feature_value_write(&value, &w)
		bytes_, write_err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expectf(t, write_err == nil, "%s", source)
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		_, read_ok := within_read(Within, &r)
		testing.expectf(t, !read_ok, "%s", source)
		testing.expect_value(t, mln_wire.reader_error(&r), mln_wire.Error("invalid within GeoJSON"))
	}
}

// Boxes, boundaries and crossings where they touch: a box that shares a side
// with another isn't within it, a boundary ends at its corners, and segments
// that only meet don't cross.
@(test)
port__expression__forms__spatial__touching_is_not_crossing :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer := [4]i64{0, 0, 10, 10}
	testing.expect(t, box_within_box(&[4]i64{1, 1, 9, 9}, &outer))
	for &inner in ([][4]i64{{0, 1, 9, 9}, {1, 0, 9, 9}, {1, 1, 10, 9}, {1, 1, 9, 10}, {-5, 1, 9, 9}, {1, 1, 9, 50}}) {
		testing.expectf(t, !box_within_box(&inner, &outer), "%v", inner)
	}

	Edge :: [2][2]i64
	point :: proc(x, y: i64) -> [2]i64 {
		return {x, y}
	}
	vertical, horizontal := Edge{point(4, 0), point(4, 8)}, Edge{point(0, 4), point(8, 4)}
	for y in ([]i64{0, 3, 8}) {
		testing.expectf(t, point_on_boundary(point(4, y), vertical[0], vertical[1]), "%d", y)
		testing.expectf(t, point_on_boundary(point(y, 4), horizontal[0], horizontal[1]), "%d", y)
	}
	for y in ([]i64{-1, 9}) {
		testing.expectf(t, !point_on_boundary(point(4, y), vertical[0], vertical[1]), "%d", y)
		testing.expectf(t, !point_on_boundary(point(y, 4), horizontal[0], horizontal[1]), "%d", y)
	}

	crosses :: proc(a, b: Edge) -> bool {
		return segment_intersect_segment(a[0], a[1], b[0], b[1]) && segment_intersect_segment(b[0], b[1], a[1], a[0])
	}
	meets :: proc(a, b: Edge) -> bool {
		return segment_intersect_segment(a[0], a[1], b[0], b[1]) || segment_intersect_segment(b[0], b[1], a[1], a[0])
	}
	testing.expect(t, crosses(vertical, horizontal))
	// From, to and through an end of the vertical segment, along it, and past
	// it.
	for other in ([]Edge{{point(4, 3), point(9, 3)}, {point(0, 3), point(4, 3)}, {point(0, 0), point(9, 0)}, {point(4, 2), point(4, 12)}, {point(5, 0), point(5, 8)}, {point(0, 9), point(9, 9)}}) {
		testing.expectf(t, !meets(vertical, other), "%v", other)
	}
}
