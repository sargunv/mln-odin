#+test
#+private file
package mln_style

import "base:runtime"
import "core:fmt"
import "core:math"
@(require) import "core:os" // feature: spatial-expressions
import "core:slice"
import "core:strings"
import "core:testing"
import cheap_ruler "mln:third_party/cheap_ruler"

import "mln:support"
import "mln:support/testkit"
@(require) import geo_types "mln:third_party/geo_types" // feature: spatial-expressions
@(require) import geojson "mln:third_party/geojson" // feature: spatial-expressions
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

Feature :: struct {
	geometry_tile_feature: Geometry_Tile_Feature,
	kind:                  Feature_Type,
	geometry:              Tile_Feature_Geometry_Collection, // Owned.
}

feature_vtable := Geometry_Tile_Feature_VTable {
	feature_type = feature_feature_type,
	value_ref    = feature_value_ref,
	id           = feature_id,
	geometries   = feature_geometries,
}

feature_destroy :: proc(f: ^Feature) {
	tile_feature_geometry_collection_destroy(&f.geometry)
}

feature_feature_type :: proc(f: ^Geometry_Tile_Feature) -> Feature_Type {
	self := container_of(f, Feature, "geometry_tile_feature")
	return self.kind
}

feature_value_ref :: proc(f: ^Geometry_Tile_Feature, key: string) -> (value: Value_Ref, ok: bool) {
	return
}

feature_id :: proc(f: ^Geometry_Tile_Feature, allocator: runtime.Allocator) -> Identifier {
	return Identifier_Null{}
}

feature_geometries :: proc(f: ^Geometry_Tile_Feature) -> (geometries: ^Tile_Feature_Geometry_Collection, err: Error) {
	self := container_of(f, Feature, "geometry_tile_feature")
	return &self.geometry, nil
}

CANONICAL :: Canonical_Tile_ID {
	z = 15,
	x = 18653,
	y = 9484,
}

// Parses `expression`, failing the test when it doesn't parse, and evaluates
// it for `feature` in `CANONICAL`. The error lives in temp memory.
evaluate :: proc(
	t: ^testing.T,
	expression: string,
	feature: ^Feature,
	loc := #caller_location,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	parsed, ok := create_expression_from_str(expression, functions)
	if !ok {
		testing.fail_now(t, fmt.tprintf("%s fails to parse", expression), loc)
	}
	defer support.arc_release(parsed)
	canonical := CANONICAL
	params := Evaluation_Context {
		feature   = &feature.geometry_tile_feature,
		canonical = &canonical,
	}
	return expr_evaluate(&parsed.expr, &params)
}

// The messages of the errors of parsing `expression`, which must not parse.
// Returns temp memory.
parse_errors :: proc(t: ^testing.T, expression: string, loc := #caller_location) -> []string {
	document, json_err := serde_json.from_str(expression)
	if json_err != nil {
		testing.fail_now(t, "test JSON", loc)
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
	testing.expectf(t, !parsed_ok, "%s parsed", expression, loc = loc)
	// The copy of the errors lives in temp memory.
	messages := make([dynamic]string, context.temp_allocator)
	for e in parsing_context_errors(&ctx, context.temp_allocator) {
		append(&messages, e.message)
	}
	return messages[:]
}

// A feature of `kind` whose geometry is `rings`, in tile coordinates. Free
// it with `feature_destroy`.
tile_feature :: proc(kind: Feature_Type, rings: [][][2]i16) -> Feature {
	geometry_rings := make([dynamic]Geometry_Coordinates, 0, len(rings))
	for ring in rings {
		coordinates := make(Geometry_Coordinates, 0, len(ring))
		append(&coordinates, ..ring)
		append(&geometry_rings, coordinates)
	}
	return Feature {
		geometry_tile_feature = {vtable = &feature_vtable},
		kind = kind,
		geometry = Tile_Feature_Geometry_Collection{rings = geometry_rings},
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// Malformed GeoJSON fails to parse with an error, never a panic.
	@(test)
	expression__forms__distance__tests__malformed_argument_is_a_parse_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		point := `{"type": "Point", "coordinates": [0, 0]}`
		for expression in ([]string{`["distance"]`, strings.concatenate({`["distance", `, point, `, `, point, `]`}, context.temp_allocator), `["distance", 1]`, `["distance", "Point"]`, `["distance", {}]`, `["distance", {"type": "Point"}]`, `["distance", {"type": "Point", "coordinates": "here"}]`, `["distance", {"type": "Unknown", "coordinates": [0, 0]}]`, `["distance", {"type": "GeometryCollection", "geometries": [{"type": "Point", "coordinates": [0, 0]}]}]`, `["distance", {"type": "Feature", "properties": {}, "geometry": {"type": "GeometryCollection", "geometries": []}}]`}) {
			errors := parse_errors(t, expression)
			testing.expectf(t, len(errors) != 0, "%s", expression)
		}
		errors := parse_errors(t, `["distance", {"type": "FeatureCollection", "features": []}]`)
		testing.expect(t, slice.equal(errors, []string{NO_SUPPORTED_GEOMETRY}))
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// A collection's distance is to its nearest supported geometry, wherever
	// it lies in the collection.
	@(test)
	expression__forms__distance__tests__distance_to_a_collection_is_to_its_nearest_geometry :: proc(t: ^testing.T) {
		testkit.begin(t)
		near := `{"type": "Point", "coordinates": [24.93, 60.17]}`
		far := `{"type": "LineString", "coordinates": [[25.0, 60.0], [25.1, 60.0]]}`
		skipped := `{"type": "GeometryCollection", "geometries": []}`
		feature := tile_feature(.Point, {{{10, 10}}})
		defer feature_destroy(&feature)
		near_value, near_err := evaluate(
			t,
			strings.concatenate({`["distance", `, near, `]`}, context.temp_allocator),
			&feature,
		)
		to_near, near_is_number := near_value.(f64)
		if near_err != nil || !near_is_number {
			testing.fail_now(t, "distance to the near point")
		}
		far_value, far_err := evaluate(
			t,
			strings.concatenate({`["distance", `, far, `]`}, context.temp_allocator),
			&feature,
		)
		to_far, far_is_number := far_value.(f64)
		if far_err != nil || !far_is_number {
			testing.fail_now(t, "distance to the far line")
		}
		testing.expectf(t, to_near < to_far, "%v >= %v", to_near, to_far)
		feature_of := proc(geometry_: string) -> string {
			return strings.concatenate(
				{`{"type": "Feature", "properties": {}, "geometry": `, geometry_, `}`},
				context.temp_allocator,
			)
		}
		for features in ([][3]string{{skipped, far, near}, {near, skipped, far}}) {
			joined := strings.join(
				{feature_of(features[0]), feature_of(features[1]), feature_of(features[2])},
				", ",
				context.temp_allocator,
			)
			expression := strings.concatenate(
				{`["distance", {"type": "FeatureCollection", "features": [`, joined, `]}]`},
				context.temp_allocator,
			)
			value, err := evaluate(t, expression, &feature)
			number, is_number := value.(f64)
			testing.expectf(t, err == nil && is_number && number == to_near, "%s", expression)
		}
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// Degenerate geometries on either side give an evaluation error, never a
	// panic.
	@(test)
	expression__forms__distance__tests__degenerate_geometry_is_an_evaluation_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		point := `["distance", {"type": "Point", "coordinates": [24.93, 60.17]}]`
		short_line := `["distance", {"type": "LineString", "coordinates": [[24.93, 60.17]]}]`
		// `geo_types` closes rings, so a ring needs a single position to stay
		// shorter than the three the algorithms need.
		short_ring := `["distance", {"type": "Polygon", "coordinates": [[[24.93, 60.17]]]}]`
		no_rings := `["distance", {"type": "Polygon", "coordinates": []}]`
		empty_points := `["distance", {"type": "MultiPoint", "coordinates": []}]`
		good_point := tile_feature(.Point, {{{10, 10}}})
		defer feature_destroy(&good_point)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		for expression in ([]string{short_line, short_ring, no_rings, empty_points}) {
			document, json_err := serde_json.from_str(expression)
			if json_err != nil {
				testing.fail_now(t, "test JSON")
			}
			defer serde_json.value_destroy(&document)
			ctx := parsing_context_make(functions)
			defer parsing_context_destroy(&ctx)
			convertible := convertible_from_t(&document)
			parsed, parsed_ok := parsing_context_parse_expression(&ctx, &convertible, nil)
			if parsed_ok {
				defer support.arc_release(parsed)
				canonical := CANONICAL
				params := Evaluation_Context {
					feature   = &good_point.geometry_tile_feature,
					canonical = &canonical,
				}
				_, err := expr_evaluate(&parsed.expr, &params)
				testing.expectf(t, err != nil, "%s", expression)
			} else {
				testing.expectf(t, parsing_context_has_errors(&ctx), "%s", expression)
			}
		}

		features := [?]Feature {
			tile_feature(.Point, {}),
			tile_feature(.Point, {{}}),
			tile_feature(.Line_String, {{{10, 10}}}),
			tile_feature(.Line_String, {{{10, 10}, {20, 20}}, {}}),
			tile_feature(.Unknown, {{{10, 10}}}),
		}
		defer for &feature in features {
			feature_destroy(&feature)
		}
		for &feature in features {
			_, err := evaluate(t, point, &feature)
			testing.expectf(t, err != nil, "%v", feature.geometry.rings)
		}

		expression, ok := create_expression_from_str(point, functions)
		if !ok {
			testing.fail_now(t, "expression parses")
		}
		defer support.arc_release(expression)
		from_good_point := Evaluation_Context {
			feature = &good_point.geometry_tile_feature,
		}
		_, err := expr_evaluate(&expression.expr, &from_good_point)
		testing.expect(t, err != nil)
		default_params := Evaluation_Context{}
		_, default_err := expr_evaluate(&expression.expr, &default_params)
		testing.expect(t, default_err != nil)
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	@(test)
	expression__forms__distance__tests__serializes_its_geojson :: proc(t: ^testing.T) {
		testkit.begin(t)
		expression := `["distance", {"type": "LineString", "coordinates": [[0, 0], [0, 5], [5, 5]]}]`
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		parsed, ok := create_expression_from_str(expression, functions)
		if !ok {
			testing.fail_now(t, "expression parses")
		}
		defer support.arc_release(parsed)
		value := expr_serialize(&parsed.expr)
		defer feature_value_destroy(&value)
		serialized, is_array := value.([dynamic]Feature_Value)
		if !is_array {
			testing.fail_now(t, "not an array")
		}
		operator, is_string := serialized[0].(string)
		testing.expect(t, is_string && operator == "distance")
		geojson_object, is_object := serialized[1].(^Value_Object)
		if !is_object {
			testing.fail_now(t, "not an object")
		}
		type_, found := sorted_map_get(geojson_object, "type")
		if !testing.expect(t, found) {
			return
		}
		type_name, type_is_string := type_.(string)
		testing.expect(t, type_is_string && type_name == "LineString")
	}
}

// Pseudo-random points around Helsinki, deterministic. Returns memory from
// `context.allocator`; free it with `delete`.
points :: proc(count: int, seed: u64, x0: f64) -> [dynamic][2]f64 {
	state := seed
	next :: proc(state: ^u64) -> f64 {
		state^ = state^ * 6_364_136_223_846_793_005 + 1_442_695_040_888_963_407
		return f64(state^ >> 11) / f64(u64(1) << 53)
	}
	result := make([dynamic][2]f64, 0, count)
	for _ in 0 ..< count {
		x := x0 + next(&state) * 0.02
		y := 60.16 + next(&state) * 0.01
		append(&result, [2]f64{x, y})
	}
	return result
}

@(test)
expression__forms__distance__tests__invalid_distance_ranges_and_bounding_boxes_are_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	ruler := cheap_ruler.cheap_ruler_make(60.16, .Meters)
	line := points(2, 7, 24.90)
	defer delete(line)
	polygon := make(Polygon, 0, 1)
	append(&polygon, points(3, 8, 24.94))
	defer {
		for ring in polygon {
			delete(ring)
		}
		delete(polygon)
	}
	valid := Index_Range{0, 1}
	bbox := range_bbox(line[:], valid)
	empty := f64_empty_bbox(f64)
	_, empty_first_ok := bbox_to_bbox_distance(&empty, &bbox, &ruler)
	testing.expect(t, !empty_first_ok)
	_, empty_second_ok := bbox_to_bbox_distance(&bbox, &empty, &ruler)
	testing.expect(t, !empty_second_ok)
	same, same_ok := bbox_to_bbox_distance(&bbox, &bbox, &ruler)
	testing.expect(t, same_ok && same == 0.0)
	for invalid in ([]Index_Range{{1, 0}, {0, 2}}) {
		_, ok1 := points_to_points_range_distance(line[:], invalid, line[:], valid, &ruler)
		testing.expect(t, !ok1)
		_, ok2 := points_to_points_range_distance(line[:], valid, line[:], invalid, &ruler)
		testing.expect(t, !ok2)
		_, ok3 := line_to_line_range_distance(line[:], invalid, line[:], valid, &ruler)
		testing.expect(t, !ok3)
		_, ok4 := line_to_line_range_distance(line[:], valid, line[:], invalid, &ruler)
		testing.expect(t, !ok4)
		_, ok5 := line_to_polygon_range_distance(line[:], invalid, polygon[:], &ruler)
		testing.expect(t, !ok5)
	}
}

@(test)
expression__forms__distance__tests__invalid_geometries_are_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	point := points(1, 7, 24.90)
	defer delete(point)
	line := points(2, 8, 24.94)
	defer delete(line)
	polygon_rings := make(Polygon, 0, 1)
	append(&polygon_rings, points(3, 9, 24.95))
	polygon := bounded_polygon_make(polygon_rings)
	defer bounded_polygon_destroy(&polygon)
	// One ring, a copy of `point`.
	rings_of_point :: proc(point: [][2]f64) -> Polygon {
		rings := make(Polygon, 0, 1)
		append(&rings, slice.clone_to_dynamic(point))
		return rings
	}
	multi_polygon := make([dynamic]Bounded_Polygon, 0, 1)
	append(&multi_polygon, bounded_polygon_make(rings_of_point(point[:])))
	multi_line := make(Multi_Line_String, 0, 1)
	append(&multi_line, slice.clone_to_dynamic(point[:]))
	geometries := [?]Geometry {
		Geometry_Multi_Point{},
		Geometry_Line_String(slice.clone_to_dynamic(point[:])),
		multi_line,
		bounded_polygon_make({}),
		bounded_polygon_make(rings_of_point(point[:])),
		multi_polygon,
		Geometry_Collection{},
	}
	defer for &geometry_ in geometries {
		geometry_destroy(&geometry_)
	}
	for &geometry_ in geometries {
		_, ok1 := points_to_geometry_distance(point[:], &geometry_)
		testing.expect(t, !ok1)
		_, ok2 := line_to_geometry_distance(line[:], &geometry_)
		testing.expect(t, !ok2)
		_, ok3 := polygon_to_geometry_distance(&polygon, &geometry_, INFINITE_DISTANCE)
		testing.expect(t, !ok3)
	}
	geometry_ := Geometry(point[0])
	_, ok1 := points_to_geometry_distance({}, &geometry_)
	testing.expect(t, !ok1)
	_, ok2 := line_to_geometry_distance(point[:], &geometry_)
	testing.expect(t, !ok2)
	empty := bounded_polygon_make({})
	defer bounded_polygon_destroy(&empty)
	_, ok3 := polygon_to_geometry_distance(&empty, &geometry_, INFINITE_DISTANCE)
	testing.expect(t, !ok3)
	dist, ok4 := points_to_geometry_distance(point[:], &geometry_)
	testing.expect(t, ok4 && dist == 0.0)
}

when FEATURE_SPATIAL_EXPRESSIONS {
	@(test)
	expression__forms__distance__tests__coincident_points_evaluate_to_zero :: proc(t: ^testing.T) {
		testkit.begin(t)
		canonical := Canonical_Tile_ID {
			z = 0,
			x = 0,
			y = 0,
		}
		feature := tile_feature(.Point, {{{4096, 4096}}})
		defer feature_destroy(&feature)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		expression, ok := create_expression_from_str(
			`["distance", {"type": "Point", "coordinates": [0, 0]}]`,
			functions,
		)
		if !ok {
			testing.fail_now(t, "expression parses")
		}
		defer support.arc_release(expression)
		params := Evaluation_Context {
			feature   = &feature.geometry_tile_feature,
			canonical = &canonical,
		}
		value, err := expr_evaluate(&expression.expr, &params)
		if err != nil {
			testing.fail_now(t, "distance")
		}
		number, is_number := value.(f64)
		testing.expect(t, is_number && number == 0.0)
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// A feature's tile coordinates are a place in the world square of its
	// map's projection: in the identity's, where tile 0/0/0 spans -90 to 90
	// on both axes, the point three quarters across and a quarter down is
	// at 45 E, 45 N, which Web Mercator's formulas would put at 90 E,
	// 66.5 N.
	@(test)
	expression__forms__distance__tests__distance_is_from_the_place_in_the_world_of_the_tile :: proc(t: ^testing.T) {
		testkit.begin(t)
		canonical := canonical_tile_id_make(0, 0, 0)
		feature := tile_feature(.Point, {{{6144, 2048}}})
		defer feature_destroy(&feature)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		expression, ok := create_expression_from_str(
			`["distance", {"type": "Point", "coordinates": [45, 45]}]`,
			functions,
		)
		if !ok {
			testing.fail_now(t, "expression parses")
		}
		defer support.arc_release(expression)
		crs := support.arc_create(crs_identity(), crs_destroy)
		identity := world_mapping_make(crs)
		defer world_mapping_destroy(&identity)
		params := Evaluation_Context {
			feature   = &feature.geometry_tile_feature,
			canonical = &canonical,
		}
		distance_in :: proc(t: ^testing.T, expression: ^Expr, params: ^Evaluation_Context) -> f64 {
			value, err := expr_evaluate(expression, params)
			meters, is_number := value.(f64)
			if err != nil || !is_number {
				testing.fail_now(t, fmt.tprintf("not a distance: %v %v", value, err))
			}
			return meters
		}
		in_identity := params
		in_identity.world = &identity
		testkit.expect_relative_eq(t, distance_in(t, &expression.expr, &in_identity), 0.0)
		in_mercator := distance_in(t, &expression.expr, &params)
		testing.expectf(t, in_mercator > 2_500_000.0, "%v", in_mercator)
	}
}

// The divide-and-conquer searches find the brute-force minimum.
@(test)
expression__forms__distance__tests__divide_and_conquer_matches_brute_force :: proc(t: ^testing.T) {
	testkit.begin(t)
	ruler := cheap_ruler.cheap_ruler_make(60.16, .Meters)
	polygon_rings := make(Polygon, 0, 1)
	append(
		&polygon_rings,
		slice.clone_to_dynamic(
			[][2]f64{{24.95, 60.162}, {24.96, 60.162}, {24.96, 60.168}, {24.95, 60.168}, {24.95, 60.162}},
		),
	)
	polygon := bounded_polygon_make(polygon_rings)
	defer bounded_polygon_destroy(&polygon)
	for sizes in ([][2]int{{1, 1}, {2, 3}, {60, 2}, {101, 51}, {250, 130}}) {
		size1, size2 := sizes[0], sizes[1]
		set1 := points(size1, u64(size1), 24.90)
		defer delete(set1)
		set2 := points(size2, 1000 + u64(size2), 24.925)
		defer delete(set2)

		brute := math.INF_F64
		for p in set1 {
			for q in set2 {
				brute = support.min_num(brute, cheap_ruler.cheap_ruler_distance(&ruler, p, q))
			}
		}
		found, found_ok := points_to_points_distance(set1[:], set2[:], &ruler)
		testing.expect(t, found_ok)
		testkit.expect_relative_eq(t, brute, found, max_relative = 1e-6)

		if size2 >= 2 {
			brute = math.INF_F64
			for p in set1 {
				brute = support.min_num(brute, point_to_line_distance(p, set2[:], &ruler))
			}
			found, found_ok = points_to_line_distance(set1[:], set2[:], &ruler, INFINITE_DISTANCE)
			testing.expect(t, found_ok)
			testkit.expect_relative_eq(t, brute, found, max_relative = 1e-6)
		}
		if size1 >= 2 && size2 >= 2 {
			brute_ok: bool
			brute, brute_ok = line_to_line_range_distance(set1[:], {0, size1 - 1}, set2[:], {0, size2 - 1}, &ruler)
			testing.expect(t, brute_ok)
			found, found_ok = line_to_line_distance(set1[:], set2[:], &ruler, INFINITE_DISTANCE)
			testing.expect(t, found_ok)
			testkit.expect_relative_eq(t, brute, found, max_relative = 1e-6)
			brute, brute_ok = line_to_polygon_range_distance(set1[:], {0, size1 - 1}, polygon_rings[:], &ruler)
			testing.expect(t, brute_ok)
			found, found_ok = line_to_polygon_distance(set1[:], &polygon, &ruler, INFINITE_DISTANCE)
			testing.expect(t, found_ok)
			testkit.expect_relative_eq(t, brute, found, max_relative = 1e-6)
		}
		brute = math.INF_F64
		for p in set1 {
			brute = support.min_num(brute, point_to_polygon_distance(p, polygon_rings[:], &ruler))
		}
		found, found_ok = points_to_polygon_distance(set1[:], &polygon, &ruler, INFINITE_DISTANCE)
		testing.expect(t, found_ok)
		testkit.expect_relative_eq(t, brute, found, max_relative = 1e-6)
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	@(test)
	expression__forms__distance__tests__evaluates_large_geometries_from_tiles :: proc(t: ^testing.T) {
		testkit.begin(t)
		line := points(300, 7, 24.90)
		line_geometry := geo_types.Geometry(f64)(geo_types.Line_String(f64){line})
		feature := Feature {
			geometry_tile_feature = {vtable = &feature_vtable},
			kind = .Line_String,
			geometry = convert_geometry_to_tile(&line_geometry, CANONICAL),
		}
		geo_types.geometry_destroy(&line_geometry)
		defer feature_destroy(&feature)
		multi_point := points(200, 8, 24.94)
		defer delete(multi_point)
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, `["distance", {"type": "MultiPoint", "coordinates": [`)
		for p, i in multi_point {
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_string(&b, "[")
			support.write_rust_display_f64(&b, p.x)
			strings.write_string(&b, ", ")
			support.write_rust_display_f64(&b, p.y)
			strings.write_string(&b, "]")
		}
		strings.write_string(&b, "]}]")
		value, err := evaluate(t, strings.to_string(b), &feature)
		if err != nil {
			testing.fail_now(t, "distance")
		}
		d, is_number := value.(f64)
		testing.expectf(t, is_number && !math.is_inf(d) && !math.is_nan(d) && d >= 0.0, "%v", value)
	}
}

// GeoJSON as written, or the fixture of `geometry_data/` it names. Returns
// temp memory.
geojson_ :: proc(source: string) -> string {
	if strings.has_suffix(source, ".geojson") {
		return read_file(
			strings.concatenate({"geometry_data/", source}, context.temp_allocator),
			context.temp_allocator,
		)
	}
	return source
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// The distance in meters from each kind of geometry to each kind, and 0
	// where one overlaps the other, within 1 cm; between the two multipoints,
	// whose distance differs by centimeters across platforms, within 10 cm.
	@(test)
	expression__forms__distance__tests__distances_between_kinds_of_geometry :: proc(t: ^testing.T) {
		testkit.begin(t)
		point := `{"type": "Point", "coordinates": [24.938492774963375, 60.16980226227959]}`
		line := "[[24.93621826171875, 60.17131789507754], [24.941453933715817, 60.170229208170014], [24.941110610961914, 60.16850004304534]]"
		square := `{"type": "Polygon", "coordinates": [[[24.937891960144043, 60.16730451765011], [24.94892120361328, 60.16730451765011], [24.94892120361328, 60.17010112498546], [24.937891960144043, 60.17010112498546], [24.937891960144043, 60.16730451765011]]]}`
		multi_point := `{"type": "MultiPoint", "coordinates": [[24.931159615516663, 60.16733387258923], [24.936089515686035, 60.169033745694826]]}`
		multi_line := strings.concatenate(
			{
				`{"type": "MultiLineString", "coordinates": [`,
				line,
				`, [[24.937773942947388, 60.16940199546824], [24.933900833129883, 60.17007977773949]]]}`,
			},
			context.temp_allocator,
		)
		line_string := strings.concatenate(
			{`{"type": "LineString", "coordinates": `, line, `}`},
			context.temp_allocator,
		)
		polygon := proc(ring: string) -> string {
			return strings.concatenate({`{"type": "Polygon", "coordinates": [`, ring, `]}`}, context.temp_allocator)
		}
		inside_square := polygon(
			"[[24.941797256469727, 60.16850004304534], [24.94235515594482, 60.16850004304534], [24.94235515594482, 60.169439353910285], [24.941797256469727, 60.169439353910285], [24.941797256469727, 60.16850004304534]]",
		)
		across_square := polygon(
			"[[24.943385124206543, 60.166066249059554], [24.94596004486084, 60.166066249059554], [24.94596004486084, 60.1714246271462], [24.943385124206543, 60.1714246271462], [24.943385124206543, 60.166066249059554]]",
		)
		corner_in_square := polygon(
			"[[24.94797706604004, 60.1694607015724], [24.952354431152344, 60.1694607015724], [24.952354431152344, 60.17082692309542], [24.94797706604004, 60.17082692309542], [24.94797706604004, 60.1694607015724]]",
		)
		near_multi_polygon := polygon(
			"[[24.94171142578125, 60.16777419352904], [24.948577880859375, 60.16777419352904], [24.948577880859375, 60.170122472217564], [24.94171142578125, 60.170122472217564], [24.94171142578125, 60.16777419352904]]",
		)
		line_in_square := `{"type": "LineString", "coordinates": [[24.947097301483154, 60.16921520262075], [24.947311878204346, 60.1680197032483]]}`
		line_across_square := `{"type": "LineString", "coordinates": [[24.93999481201172, 60.17116846959888], [24.940037727355957, 60.16542574699484]]}`
		point_feature := `{"type": "Point", "coordinates": [24.931159615516663, 60.16733387258923]}`
		Case :: struct {
			argument: string,
			feature:  string,
			meters:   f64,
			within:   f64,
		}
		for c in ([]Case{{point, point_feature, 491.307, 0.01}, {point, multi_point, 158.541, 0.01}, {point, line_string, 107.211, 0.01}, {point, multi_line, 59.845, 0.01}, {"multi_point_1.geojson", "multi_point_2.geojson", 283.60, 0.1}, {"multi_point_1.geojson", "line_string_2.geojson", 258.691, 0.01}, {"line_string_2.geojson", "multi_point_1.geojson", 258.691, 0.01}, {"line_string_1.geojson", "line_string_2.geojson", 180.408, 0.01}, {"multi_point_2.geojson", "multi_line_string_1.geojson", 937.632, 0.01}, {"line_string_1.geojson", "multi_line_string_2.geojson", 17.511, 0.01}, {"multi_line_string_1.geojson", "multi_line_string_2.geojson", 384.109, 0.01}, {"multi_polygon_1.geojson", "multi_point_3.geojson", 27.917, 0.01}, {"multi_polygon_1.geojson", "multi_point_2.geojson", 0.0, 0.01}, {"multi_polygon_1.geojson", "multi_line_string_1.geojson", 193.450, 0.01}, {"multi_polygon_1.geojson", "multi_line_string_2.geojson", 0.0, 0.01}, {"multi_polygon_1.geojson", near_multi_polygon, 203.876, 0.01}, {"multi_polygon_1.geojson", "multi_polygon_2.geojson", 21.446, 0.01}, {square, inside_square, 0.0, 0.01}, {square, across_square, 0.0, 0.01}, {square, corner_in_square, 0.0, 0.01}, {square, line_in_square, 0.0, 0.01}, {square, line_across_square, 0.0, 0.01}}) {
			// The parsed fixture lives in temp memory, which the test runner
			// frees.
			parsed, parse_err := geojson.geo_json_from_str(geojson_(c.feature), context.temp_allocator)
			if parse_err != nil {
				testing.fail_now(t, "GeoJSON")
			}
			features_, features_err := features(parsed, context.temp_allocator)
			if features_err != nil {
				testing.fail_now(t, "geometry")
			}
			geometry_, has_geometry := &features_[0].geometry.?
			if !has_geometry {
				testing.fail_now(t, "a geometry")
			}
			kind: Feature_Type
			switch _ in geometry_ {
			case geo_types.Point(f64), geo_types.Multi_Point(f64):
				kind = .Point
			case geo_types.Line_String(f64), geo_types.Multi_Line_String(f64):
				kind = .Line_String
			case geo_types.Polygon(f64),
			     geo_types.Line(f64),
			     geo_types.Multi_Polygon(f64),
			     geo_types.Geometry_Collection(f64),
			     geo_types.Rect(f64),
			     geo_types.Triangle(f64):
				kind = .Polygon
			}
			feature_tile := Feature {
				geometry_tile_feature = {vtable = &feature_vtable},
				kind = kind,
				geometry = convert_geometry_to_tile(geometry_, CANONICAL),
			}
			defer feature_destroy(&feature_tile)
			expression := strings.concatenate({`["distance", `, geojson_(c.argument), `]`}, context.temp_allocator)
			value, err := evaluate(t, expression, &feature_tile)
			distance, is_number := value.(f64)
			if err != nil || !is_number {
				testing.fail_now(t, fmt.tprintf("%s to %s: no distance", c.argument, c.feature))
			}
			testing.expectf(
				t,
				abs(distance - c.meters) < c.within,
				"%s to %s: %v, not %v",
				c.argument,
				c.feature,
				distance,
				c.meters,
			)
		}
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
port__expression__forms__distance__a_copy_and_the_wire_keep_every_kind_of_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	sources := [?]string {
		`["distance",{"type":"Point","coordinates":[1.5,2.5]}]`,
		`["distance",{"type":"MultiPoint","coordinates":[[1.5,2.5],[3.5,4.5]]}]`,
		`["distance",{"type":"LineString","coordinates":[[1.5,2.5],[3.5,4.5]]}]`,
		`["distance",{"type":"MultiLineString","coordinates":[[[1.5,2.5],[3.5,4.5]],[[5.5,6.5],[7.5,8.5]]]}]`,
		`["distance",{"type":"Polygon","coordinates":[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]],[[4.5,1.5],[5.5,1.5],[5.5,2.5],[4.5,1.5]]]}]`,
		`["distance",{"type":"MultiPolygon","coordinates":[[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]]],[[[4.5,1.5],[5.5,1.5],[5.5,2.5],[4.5,1.5]]]]}]`,
		`["distance",{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]]]},"id":"a","properties":{"b":[1,null]},"c":-2}]`,
		`["distance",{"type":"FeatureCollection","features":[{"type":"Feature","geometry":null,"properties":null},{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[0.5,0.5],[9.5,0.5],[9.5,9.5],[0.5,0.5]]]},"properties":{}}]}]`,
	}
	distances: [len(sources)]Distance
	defer for &distance in distances {
		distance_destroy(&distance)
	}
	for source, i in sources {
		distance, err := distance_try_from_feature_value(style_value(t, source))
		if err != nil {
			testing.fail_now(t, fmt.tprintf("%s: %v", source, err))
		}
		distances[i] = distance
	}
	for &distance, i in distances {
		for &other, j in distances {
			testing.expectf(t, distance_equal(&distance, &other) == (i == j), "%s, %s", sources[i], sources[j])
		}

		copied := distance_clone(&distance)
		testing.expectf(t, distance_equal(&distance, &copied), "%s", sources[i])
		value := feature_value_from_distance(copied)
		defer feature_value_destroy(&value)
		original := style_value(t, sources[i])
		defer feature_value_destroy(&original)
		testing.expectf(t, feature_value_equal(&value, &original), "%s", sources[i])

		w: mln_wire.Writer
		distance_write(&distance, &w)
		bytes_, write_err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expectf(t, write_err == nil, "%s", sources[i])
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		read, read_ok := distance_read(Distance, &r)
		defer distance_destroy(&read)
		testing.expectf(t, read_ok && len(r.bytes) == 0 && distance_equal(&distance, &read), "%s", sources[i])
	}
}

// What fails to parse frees what it read before the error, on the wire too.
@(test)
port__expression__forms__distance__a_value_that_is_none_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	for source in ([]string{`["distance",{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]},"properties":{}},{"type":"Feature","geometry":{"type":"Point","coordinates":[1]},"properties":{}}]}]`, `["distance",{"type":"Feature","geometry":null,"properties":{}}]`, `["distance",{"type":"Unknown"}]`, `["distance"]`, `{}`}) {
		_, err := distance_try_from_feature_value(style_value(t, source))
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
		_, read_ok := distance_read(Distance, &r)
		testing.expectf(t, !read_ok, "%s", source)
		testing.expect_value(t, mln_wire.reader_error(&r), mln_wire.Error("invalid distance GeoJSON"))
	}
}

// The features of the golden's first row. Free them with `feature_destroy`,
// then the arrays.
golden_features :: proc(row: serde_json.Value) -> (features: [dynamic]Feature, tiles: [dynamic]Canonical_Tile_ID) {
	int_of :: proc(value: serde_json.Value) -> i64 {
		n, _ := serde_json.value_as_i64(value)
		return n
	}
	list, _ := serde_json.value_index(row, "features").(serde_json.Array)
	for item in list {
		kind: Feature_Type
		switch name, _ := serde_json.value_index(item, "kind").(string); name {
		case "Unknown":
			kind = .Unknown
		case "Point":
			kind = .Point
		case "LineString":
			kind = .Line_String
		case "Polygon":
			kind = .Polygon
		}
		tile, _ := serde_json.value_index(item, "tile").(serde_json.Array)
		append(&tiles, Canonical_Tile_ID{z = u8(int_of(tile[0])), x = u32(int_of(tile[1])), y = u32(int_of(tile[2]))})
		rings := make([dynamic][][2]i16, context.temp_allocator)
		ring_list, _ := serde_json.value_index(item, "rings").(serde_json.Array)
		for ring_value in ring_list {
			ring := make([dynamic][2]i16, context.temp_allocator)
			points, _ := ring_value.(serde_json.Array)
			for point_value in points {
				point, _ := point_value.(serde_json.Array)
				append(&ring, [2]i16{i16(int_of(point[0])), i16(int_of(point[1]))})
			}
			append(&rings, ring[:])
		}
		append(&features, tile_feature(kind, rings[:]))
	}
	return
}

// Whether `operator` of `source` parses as the golden's `name` says, or fails
// with its errors, and evaluates to its values, or errors, for `features`.
expect_golden :: proc(
	t: ^testing.T,
	functions: ^Functions,
	row: serde_json.Value,
	name, operator: string,
	features: []Feature,
	tiles: []Canonical_Tile_ID,
	world: ^World_Mapping,
) {
	expected := serde_json.value_index(row, name)
	if expected == nil {
		return
	}
	source := serde_json.value_index(row, "geojson")
	document := serde_json.json_array(operator, source, allocator = context.temp_allocator)
	shown := serde_json.to_string(document, context.temp_allocator)
	ctx := parsing_context_make(functions)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&document)
	e, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	defer support.arc_release(e)
	results, parses := expected.(serde_json.Array)
	if !parses {
		reported := parsing_context_combined_errors(&ctx, context.temp_allocator)
		testing.expectf(t, !ok && reported == expected.(string), "%s: %q", shown, reported)
		return
	}
	if !testing.expectf(t, ok && len(results) == len(features), "%s: parses", shown) {
		return
	}
	for &feature, i in features {
		cx := Evaluation_Context {
			feature   = &feature.geometry_tile_feature,
			canonical = &tiles[i],
			world     = world,
		}
		value, err := expr_evaluate(&e.expr, &cx)
		defer expression_value_destroy(&value)
		number, is_number := value.(f64)
		contains, is_bool := value.(bool)
		same: bool
		switch result in results[i] {
		case string:
			same = err != nil && evaluation_error_message(err) == result
		case bool:
			same = is_bool && contains == result
		case u64:
			same = is_number && testkit.golden_float(number, f64(result))
		case f64:
			same = is_number && testkit.golden_float(number, result)
		case nil:
			// Infinity, which JSON can't write.
			same = is_number && number == INFINITE_DISTANCE
		case i64, serde_json.Array, serde_json.Object:
		}
		testing.expectf(
			t,
			same,
			"%s of feature %d in %s: %v (%q), want %v",
			name,
			i,
			shown,
			value,
			evaluation_error_message(err),
			results[i],
		)
	}
}

when FEATURE_SPATIAL_EXPRESSIONS {
	// `distance` and `within` of GeoJSON values, for features of every kind,
	// against mln-rs's (see the golden's README).
	@(test)
	port__expression__forms__distance__measures_and_contains_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := testkit.package_file("testdata/style-expression-geo-01/geo.jsonl")
		text, read_err := os.read_entire_file_from_path(path, context.allocator)
		defer delete(text)
		if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
			return
		}
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		projection := map_projection_identity()
		defer map_projection_destroy(&projection)
		identity := map_projection_world(&projection)
		mercator: World_Mapping
		features: [dynamic]Feature
		tiles: [dynamic]Canonical_Tile_ID
		defer {
			for &feature in features {
				feature_destroy(&feature)
			}
			delete(features)
			delete(tiles)
		}
		rows := 0
		rest := string(text)
		for line in strings.split_lines_iterator(&rest) {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			row, json_err := serde_json.from_str(line, context.temp_allocator)
			if !testing.expect(t, json_err == nil, line) {
				return
			}
			rows += 1
			if rows == 1 {
				features, tiles = golden_features(row)
				continue
			}
			expect_golden(t, functions, row, "distance", "distance", features[:], tiles[:], &mercator)
			expect_golden(t, functions, row, "within", "within", features[:], tiles[:], &mercator)
			expect_golden(t, functions, row, "identityDistance", "distance", features[:], tiles[:], &identity)
			expect_golden(t, functions, row, "identityWithin", "within", features[:], tiles[:], &identity)
		}
		testing.expect_value(t, len(features), 59)
		testing.expect_value(t, rows, 74)
	}
}

// A ring whose ends differ, which `geo_types` closes but the algorithms take,
// has the edge that closes it.
@(test)
port__expression__forms__distance__an_open_ring_has_its_closing_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	ruler := cheap_ruler.cheap_ruler_make(60, .Meters)
	ring_of :: proc(points: [][2]f64) -> Polygon {
		polygon := make(Polygon, 0, 1)
		append(&polygon, slice.clone_to_dynamic(points))
		return polygon
	}
	// A triangle whose closing edge, x = 0, is nearest to what lies east of it.
	open := bounded_polygon_make(ring_of({{0, 0}, {-1, 0.5}, {0, 1}}))
	defer bounded_polygon_destroy(&open)
	closed := bounded_polygon_make(ring_of({{0, 0}, {-1, 0.5}, {0, 1}, {0, 0}}))
	defer bounded_polygon_destroy(&closed)
	east := [][2]f64{{0.25, 0.4}, {0.125, 0.5}}
	to_edge := point_to_line_distance(east[1], {{0, 0}, {0, 1}}, &ruler)
	testing.expect(t, to_edge > 0)
	for polygon in ([]^Bounded_Polygon{&open, &closed}) {
		testing.expect_value(t, point_to_polygon_distance(east[1], polygon.rings[:], &ruler), to_edge)
		to_line, ok := line_to_polygon_range_distance(east, {0, 1}, polygon.rings[:], &ruler)
		testing.expect(t, ok)
		testing.expect_value(t, to_line, to_edge)
	}
}
