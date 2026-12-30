#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "base:runtime"
// feature: bench
@(require) import "core:fmt"
import "core:hash"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// The values of a heatmap layer whose `heatmap-radius` is the JSON
// `radius_json`. A new strong reference; release it with `support.arc_release`.
heatmap_layer :: proc(
	t: ^testing.T,
	radius_json: string,
	loc := #caller_location,
) -> ^mln_engine.Evaluated_Layer(mln_style.Heatmap) {
	json_, json_err := serde_json.from_str(
		strings.concatenate(
			{`{"type": "heatmap", "id": "heat", "source": "s", "paint": {"heatmap-radius": `, radius_json, `}}`},
			context.temp_allocator,
		),
	)
	defer serde_json.value_destroy(&json_)
	if json_err != nil {
		testing.fail_now(t, "the layer isn't JSON", loc)
	}
	registry_ := registry()
	defer support.arc_release(registry_)
	convertible := mln_style.convertible_from_t(&json_)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	layer, converted := mln_style.convert_layer(registry_.style, &convertible, &error)
	if !converted {
		testing.fail_now(t, error.message, loc)
	}
	defer mln_style.layer_destroy(&layer)
	style := mln_style.layer_style_recover_ref(mln_style.Heatmap, layer.style)
	if style == nil {
		testing.fail_now(t, "a heatmap layer", loc)
	}
	heatmap_radius: mln_style.Evaluated(f32)
	if expression := mln_style.property_value_as_expression(&style.paint.heatmap_radius.value); expression != nil {
		heatmap_radius = mln_style.Evaluated_Per_Feature(f32) {
			expression = mln_style.property_expression_clone(expression),
			default    = mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_RADIUS,
		}
	} else if constant := mln_style.property_value_as_constant(&style.paint.heatmap_radius.value); constant != nil {
		heatmap_radius = constant^
	} else {
		heatmap_radius = mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_RADIUS
	}
	evaluated := mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated) {
		heatmap_radius = heatmap_radius,
	}
	layer_type := mln_engine.registry_layer_type(registry_, "heatmap")
	if layer_type == nil {
		testing.fail_now(t, "the heatmap layer type", loc)
	}
	return mln_engine.evaluated_layer_with_paint(
		mln_style.layer_style_recover(mln_style.Heatmap, layer.style),
		evaluated,
		layer_type,
	)
}

populate_radius :: proc(
	binders: ^mln_engine.Layer_Binders(Heatmap_Binders),
	index: int,
	kind: mln_style.Feature_Type,
	radius: f64,
	length: int,
) {
	canonical := mln_style.canonical_tile_id_make(0, 0, 0)
	world: mln_style.World_Mapping
	positions: mln_engine.Image_Positions
	geometry := collection({{{10, 10}, {20, 20}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
	feature := test_feature_make(kind, &geometry)
	defer test_feature_destroy(&feature)
	mln_style.sorted_map_insert(
		&feature.properties,
		strings.clone("r", feature.properties.allocator),
		mln_style.Feature_Value(radius),
	)
	null: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	mln_engine.layer_binders_populate(
		binders,
		&heatmap_binders_type,
		mln_engine.Populate_Context {
			feature = &feature.geometry_tile_feature,
			length = length,
			index = index,
			pattern_positions = &positions,
			pattern_dependencies = nil,
			canonical = &canonical,
			world = &world,
			formatted_section = &null,
		},
		nil,
	)
}

// The binders of `layer` alone, at zoom 10. Free it with
// `mln_engine.layer_binders_destroy`.
binders_of :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Heatmap),
) -> mln_engine.Layer_Binders(Heatmap_Binders) {
	return mln_engine.layer_binders_make(
		&heatmap_binders_type,
		[]^mln_engine.Evaluated_Layer(mln_style.Heatmap){layer},
		10.0,
	)
}

// A bucket with nothing to draw and the binders of `layer` alone, at zoom 10.
// Free it with `heatmap_bucket_destroy`.
bucket_of :: proc(layer: ^mln_engine.Evaluated_Layer(mln_style.Heatmap)) -> Heatmap_Bucket {
	bucket := heatmap_bucket_default()
	mln_engine.layer_binders_destroy(&bucket.paint_property_binders)
	bucket.paint_property_binders = binders_of(layer)
	return bucket
}

// Replaces `binders` with those of `layer` alone.
bind :: proc(
	binders: ^mln_engine.Layer_Binders(Heatmap_Binders),
	layer: ^mln_engine.Evaluated_Layer(mln_style.Heatmap),
) {
	mln_engine.layer_binders_destroy(binders)
	binders^ = binders_of(layer)
}

// Checks both radii that `heatmap_bucket_min_radius_by_kind` returns.
expect_radii :: proc(
	t: ^testing.T,
	point_or_line, polygon: Maybe(f32),
	expected_point_or_line, expected_polygon: Maybe(f32),
	loc := #caller_location,
) {
	testing.expect_value(t, point_or_line, expected_point_or_line, loc)
	testing.expect_value(t, polygon, expected_polygon, loc)
}

@(test)
layers__heatmap__bucket__tests__query_radius_uses_the_largest_radius_across_points_and_shapes :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := heatmap_layer(t, `["get", "r"]`)
	defer support.arc_release(layer)
	bucket := bucket_of(layer)
	defer heatmap_bucket_destroy(&bucket)
	bind(&bucket.lines, layer)
	lines := shape_bucket_make(.Line)
	populate_radius(&bucket.paint_property_binders, 0, .Point, 24.0, 1)
	populate_radius(&bucket.lines, 1, .Line_String, 48.0, 1)
	append(&bucket.shapes, lines)
	testing.expect_value(t, heatmap_bucket_query_radius(&bucket, layer), 48.0)

	populate_radius(&bucket.paint_property_binders, 2, .Point, 1e9, 2)
	testing.expect_value(t, heatmap_bucket_query_radius(&bucket, layer), MAX_HEATMAP_RADIUS)
}

// Without values per feature the constant one counts, which is a pixel at least
// for shapes, as their shaders draw it.
@(test)
port__layers__heatmap__bucket__query_radius_floors_a_shapes_radius_at_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := mln_engine.Evaluated_Layer(mln_style.Heatmap) {
		paint = {heatmap_radius = f32(0.5)},
	}
	style: mln_style.Layer_Style(mln_style.Heatmap)
	layer.style = &style
	bucket := heatmap_bucket_default()
	defer heatmap_bucket_destroy(&bucket)
	testing.expect_value(t, heatmap_bucket_query_radius(&bucket, &layer), 0.5)
	append(&bucket.shapes, shape_bucket_make(.Line))
	testing.expect_value(t, heatmap_bucket_query_radius(&bucket, &layer), 1.0)
}

@(test)
layers__heatmap__bucket__tests__min_radius_by_kind_separates_point_line_and_polygon_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The polygons tessellate with the thread's shared tessellator.
	defer support.run_thread_destructors()
	layer := heatmap_layer(t, `["get", "r"]`)
	defer support.arc_release(layer)
	bucket := bucket_of(layer)
	defer heatmap_bucket_destroy(&bucket)
	point := collection({{{100, 100}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&point)
	heatmap_bucket_add_points(&bucket, &point)
	populate_radius(&bucket.paint_property_binders, 0, .Point, 24.0, 1)

	lines := shape_bucket_make(.Line)
	line := collection({{{100, 100}, {200, 200}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&line)
	shape_bucket_add_lines(&lines, &line, false, 1, true, false)
	bind(&bucket.lines, layer)
	populate_radius(&bucket.lines, 1, .Line_String, 6.0, 1)
	append(&bucket.shapes, lines)

	bind(&bucket.polygons, layer)
	fills := shape_bucket_make(.Fill)
	edges := shape_bucket_make(.Boundary)
	polygon := collection({{{100, 100}, {200, 100}, {200, 200}, {100, 200}, {100, 100}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
	shape_bucket_add_polygons(&fills, &edges, nil, &polygon, 1, true)
	populate_radius(&bucket.polygons, 2, .Polygon, 10.0, 1)
	append(&bucket.shapes, fills)
	append(&bucket.shapes, edges)

	id := layer.style.id
	expect_radii(t, heatmap_bucket_min_radius_by_kind(&bucket, id, nil), 6.0, 10.0)
	expect_radii(t, heatmap_bucket_min_radius_by_kind(&bucket, id, 18.0), 18.0, 18.0)
}

@(test)
layers__heatmap__bucket__tests__min_radius_by_kind_floors_shape_radius_at_one_and_ignores_empty_groups :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer := heatmap_layer(t, `["get", "r"]`)
	defer support.arc_release(layer)
	bucket := bucket_of(layer)
	defer heatmap_bucket_destroy(&bucket)
	// Empty point vertices: its binder should not contribute.
	populate_radius(&bucket.paint_property_binders, 0, .Point, 0.25, 0)

	lines := shape_bucket_make(.Line)
	line := collection({{{100, 100}, {200, 200}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&line)
	shape_bucket_add_lines(&lines, &line, false, 1, true, false)
	bind(&bucket.lines, layer)
	populate_radius(&bucket.lines, 1, .Line_String, 0.25, 1)
	append(&bucket.shapes, lines)

	// An empty shape bucket must also be ignored.
	bind(&bucket.polygons, layer)
	empty_shape := shape_bucket_make(.Fill)
	populate_radius(&bucket.polygons, 2, .Polygon, 0.1, 0)
	append(&bucket.shapes, empty_shape)

	id := layer.style.id
	expect_radii(t, heatmap_bucket_min_radius_by_kind(&bucket, id, nil), 1.0, nil)
}

@(test)
layers__heatmap__bucket__tests__min_radius_by_kind_is_none_for_constant_binder_without_override_and_tracks_composite_zoom_stops :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	constant_layer := heatmap_layer(t, "12")
	defer support.arc_release(constant_layer)
	constant_bucket := bucket_of(constant_layer)
	defer heatmap_bucket_destroy(&constant_bucket)
	point := collection({{{100, 100}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&point)
	heatmap_bucket_add_points(&constant_bucket, &point)
	populate_radius(&constant_bucket.paint_property_binders, 0, .Point, 12.0, 1)
	constant_id := constant_layer.style.id
	expect_radii(t, heatmap_bucket_min_radius_by_kind(&constant_bucket, constant_id, nil), nil, nil)
	expect_radii(t, heatmap_bucket_min_radius_by_kind(&constant_bucket, constant_id, 12.0), 12.0, nil)

	composite_layer := heatmap_layer(
		t,
		`["interpolate", ["linear"], ["zoom"], 10, ["get", "r"], 11, ["*", ["get", "r"], 2]]`,
	)
	defer support.arc_release(composite_layer)
	composite_bucket := bucket_of(composite_layer)
	defer heatmap_bucket_destroy(&composite_bucket)
	heatmap_bucket_add_points(&composite_bucket, &point)
	populate_radius(&composite_bucket.paint_property_binders, 0, .Point, 5.0, 1)
	composite_id := composite_layer.style.id
	expect_radii(t, heatmap_bucket_min_radius_by_kind(&composite_bucket, composite_id, nil), 5.0, nil)
}

// A bucket of the binders of a layer `heat` with default paint, made without
// the registry, whose one shape is the triangle over the tile's half toward its
// top left. Free it with `heatmap_bucket_destroy`.
triangle_bucket :: proc() -> Heatmap_Bucket {
	binders_of_heat :: proc() -> mln_engine.Layer_Binders(Heatmap_Binders) {
		evaluated := mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated) {
			heatmap_radius = f32(12.0),
			heatmap_weight = f32(1.0),
		}
		layers := make([dynamic]mln_engine.Layer_Binders_Layer(Heatmap_Binders))
		append(
			&layers,
			mln_engine.Layer_Binders_Layer(Heatmap_Binders) {
				id = strings.clone("heat"),
				binders = heatmap_binders_make(&evaluated, 10.0),
			},
		)
		return mln_engine.Layer_Binders(Heatmap_Binders){layers = layers, destroy_p = heatmap_binders_type.destroy}
	}
	bucket := heatmap_bucket_default()
	mln_engine.layer_binders_destroy(&bucket.polygons)
	bucket.polygons = binders_of_heat()
	fills := shape_bucket_make(.Fill)
	edges := shape_bucket_make(.Boundary)
	shape_bucket_triangle(&fills, &edges, {{0, 0}, {8192, 0}, {0, 8192}})
	for group in ([2]^Shape_Bucket{&fills, &edges}) {
		for _ in mln_engine.geometry_list_data(&group.instances) {
			append(mln_engine.geometry_list_values(&group.features), mln_engine.Feature_Row_Vertex{row = 7})
		}
	}
	for instance in mln_engine.geometry_list_data(&fills.instances) {
		append(&fills.positions, instance.a, instance.b, instance.c)
	}
	// The rows before the triangle's have no instances.
	append(&fills.row_ends, 0, 0, 0, 0, 0, 0, 0, 1)
	append(&bucket.shapes, fills, edges)
	append(&bucket.segments, Segment_Base{vertex_length = 4, index_length = 6, instance_count = 1, sort_key = 2.5})
	append(
		mln_engine.geometry_list_values(&bucket.vertices),
		Heatmap_Layout_Vertex{a1 = {1, 2}},
		Heatmap_Layout_Vertex{a1 = {3, 4}},
	)
	append(
		mln_engine.geometry_list_values(&bucket.features),
		mln_engine.Feature_Row_Vertex{row = 1},
		mln_engine.Feature_Row_Vertex{row = 1},
	)
	append(&bucket.row_ends, 0, 1)
	return bucket
}

// The wire procs and the clone are written by hand.
@(test)
port__layers__heatmap__bucket__crosses_the_wire_and_clones_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := triangle_bucket()
	defer heatmap_bucket_destroy(&bucket)
	writer := mln_wire.writer_make(context.allocator)
	heatmap_bucket_type.write(&bucket, &writer)
	bytes, err := mln_wire.writer_finish(writer)
	defer delete(bytes)
	testing.expect_value(t, err, nil)

	expect_same :: proc(t: ^testing.T, a, b: ^Heatmap_Bucket, loc := #caller_location) {
		testing.expect(t, mln_engine.geometry_list_equal(&a.vertices, &b.vertices), loc = loc)
		testing.expect_value(t, len(a.segments), 1, loc)
		testing.expect_value(t, a.segments[0], b.segments[0], loc)
		testing.expect_value(t, len(a.paint_property_binders.layers), 0, loc)
		testing.expect_value(t, len(a.lines.layers), 0, loc)
		testing.expect(t, mln_engine.layer_binders_get(&a.polygons, "heat") != nil, loc = loc)
		testing.expect(t, mln_engine.geometry_list_equal(&a.features, &b.features), loc = loc)
		testing.expect(t, slice.equal(a.row_ends[:], b.row_ends[:]), loc = loc)
		if !testing.expect_value(t, len(a.shapes), len(b.shapes), loc) do return
		for &shape, i in a.shapes {
			testing.expect_value(t, shape.shape, b.shapes[i].shape, loc)
			testing.expect(t, mln_engine.geometry_list_equal(&shape.instances, &b.shapes[i].instances), loc = loc)
			testing.expect(t, mln_engine.geometry_list_equal(&shape.neighbors, &b.shapes[i].neighbors), loc = loc)
			testing.expect(t, mln_engine.geometry_list_equal(&shape.features, &b.shapes[i].features), loc = loc)
			testing.expect(t, slice.equal(shape.row_ends[:], b.shapes[i].row_ends[:]), loc = loc)
		}
	}
	clone := heatmap_bucket_clone(&bucket)
	defer heatmap_bucket_destroy(&clone)
	expect_same(t, &clone, &bucket)
	testing.expect_value(t, len(clone.shapes[0].positions), 3)

	reader := mln_wire.Reader {
		bytes = bytes[:],
	}
	read, ok := heatmap_bucket_type.read(&reader)
	defer heatmap_bucket_destroy(&read)
	if !testing.expect(t, ok) do return
	expect_same(t, &read, &bucket)
	// The positions are not part of the wire form.
	testing.expect_value(t, len(read.shapes[0].positions), 0)

	// A read that ends early frees what it had read.
	for length in 0 ..< len(bytes) {
		short := mln_wire.Reader {
			bytes = bytes[:length],
		}
		cut, cut_ok := heatmap_bucket_type.read(&short)
		testing.expect(t, !cut_ok)
		heatmap_bucket_destroy(&cut)
	}
}

// The rectangles of the parts `parts` of a tile's mask. Returns temp memory.
@(require_results)
bounds_of :: proc(parts: []mln_style.Canonical_Tile_ID) -> [][4]i16 {
	bounds := make([dynamic][4]i16, context.temp_allocator)
	for part in parts {
		append(&bounds, part_rect(part) or_continue)
	}
	return bounds[:]
}

@(test)
port__layers__heatmap__mask__cuts_a_fill_to_the_parts_of_the_mask :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := triangle_bucket()
	defer heatmap_bucket_destroy(&bucket)
	masked_by :: proc(t: ^testing.T, bucket: ^Heatmap_Bucket, part: mln_style.Canonical_Tile_ID) -> Heatmap_Bucket {
		return heatmap_bucket_masked(bucket, bounds_of({part}))
	}
	// The part's square is all in the triangle, which meets its corner.
	square := masked_by(t, &bucket, mln_style.canonical_tile_id_make(1, 0, 0))
	defer heatmap_bucket_destroy(&square)
	if !testing.expect_value(t, len(square.shapes), 2) do return
	testing.expect_value(t, square.shapes[0].shape, Shape.Fill)
	testing.expect_value(t, square.shapes[1].shape, Shape.Boundary)
	area := 0.0
	for instance in mln_engine.geometry_list_data(&square.shapes[0].instances) {
		points := [3]mln_style.Geometry_Coordinate{instance.a, instance.b, instance.c}
		for p in points {
			testing.expect(t, p.x >= 0 && p.x <= 4096 && p.y >= 0 && p.y <= 4096)
		}
		area += mln_style.signed_area(points[:])
	}
	testing.expect_value(t, area, 2.0 * 4096.0 * 4096.0)
	testing.expect_value(
		t,
		mln_engine.geometry_list_len(&square.shapes[1].instances),
		3 * mln_engine.geometry_list_len(&square.shapes[0].instances),
	)
	for &shape in square.shapes {
		rows := mln_engine.geometry_list_data(&shape.features)
		testing.expect_value(t, len(rows), mln_engine.geometry_list_len(&shape.instances))
		for feature in rows {
			testing.expect_value(t, feature.row, 7)
		}
	}

	// The triangle only touches the part across its long edge.
	empty := masked_by(t, &bucket, mln_style.canonical_tile_id_make(1, 1, 1))
	defer heatmap_bucket_destroy(&empty)
	for &shape in empty.shapes {
		testing.expect(t, !mln_engine.geometry_list_is_empty(&shape.instances))
	}
	testing.expect_value(t, len(empty.shapes), 0)
}

// The upload keeps the centers of the points, the corners of the instances, with
// their neighbors where there are some, and the ends of the features' rows, but not
// the rows or their paint; the next one moves nothing and keeps them.
@(test)
port__layers__heatmap__bucket__an_upload_keeps_what_masks_and_terrain_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := triangle_bucket()
	defer heatmap_bucket_destroy(&bucket)
	for p in ([2][2]i16{{10, -20}, {8191, 0}}) {
		append(
			mln_engine.geometry_list_values(&bucket.vertices),
			Heatmap_Layout_Vertex{p * 2},
			Heatmap_Layout_Vertex{{p.x * 2 + 1, p.y * 2}},
			Heatmap_Layout_Vertex{{p.x * 2, p.y * 2 + 1}},
			Heatmap_Layout_Vertex{p * 2 + 1},
		)
	}
	// The two vertices that the bucket starts with are no quad.
	ordered_remove(mln_engine.geometry_list_values(&bucket.vertices), 0)
	ordered_remove(mln_engine.geometry_list_values(&bucket.vertices), 0)
	for _ in 0 ..< 6 {
		append(mln_engine.geometry_list_values(&bucket.features), mln_engine.Feature_Row_Vertex{row = 1})
	}
	clear(&bucket.shapes[0].positions)
	append(
		mln_engine.geometry_list_values(&bucket.shapes[1].neighbors),
		Neighbor{{1, 2}},
		Neighbor{{3, 4}},
		Neighbor{{5, 6}},
	)
	paint := &mln_engine.layer_binders_get(&bucket.polygons, "heat").interleaved_vertex_buffer
	paint.stride = mln_engine.ROW_ALIGNMENT
	for _ in 0 ..< mln_engine.ROW_ALIGNMENT {
		append(mln_engine.geometry_list_values(&paint.shared_vertex_vector), 7)
	}
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, bucket: ^Heatmap_Bucket) {
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			for _ in 0 ..< 2 {
				up := mln_engine.upload_geometry(&geometry, res)
				heatmap_bucket_type.upload(bucket, &up)
			}
		}, &bucket)
	testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.vertices))
	testing.expect(t, slice.equal(bucket.centers[:], [][2]i16{{10, -20}, {8191, 0}}))
	testing.expect(t, slice.equal(bucket.shapes[0].positions[:], [][2]i16{{0, 0}, {8192, 0}, {0, 8192}}))
	testing.expect(
		t,
		slice.equal(
			bucket.shapes[1].positions[:],
			[][2]i16 {
				{0, 0},
				{8192, 0},
				{0, 8192},
				{1, 2},
				{8192, 0},
				{0, 8192},
				{0, 0},
				{3, 4},
				{0, 8192},
				{0, 0},
				{8192, 0},
				{5, 6},
			},
		),
	)
	for &shape in bucket.shapes {
		testing.expect(t, mln_engine.geometry_list_is_moved(&shape.instances))
		testing.expect(t, mln_engine.geometry_list_is_moved(&shape.features))
	}
	testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.features))
	testing.expect_value(t, len(bucket.row_ends), 2)
	testing.expect_value(t, len(bucket.shapes[0].row_ends), 8)
	testing.expect(t, mln_engine.geometry_list_is_moved(&paint.shared_vertex_vector))
}

// Which triangles of the template each shape's instances draw.
@(test)
port__layers__heatmap__shape__each_shape_draws_its_part_of_the_template :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		shape:  Shape,
		ranges: [][2]u32, // The first index and the count.
	}
	cases := [?]Case{{.Fill, {{0, 3}}}, {.Boundary, {{3, 24}}}, {.Fold, {{3, 24}}}, {.Line, {{27, 6}, {33, 120}}}}
	for c in cases {
		bucket := shape_bucket_make(c.shape)
		defer shape_bucket_destroy(&bucket)
		shape_bucket_segment(&bucket, {{0, 0}, {1, 0}})
		shape_bucket_segment(&bucket, {{1, 0}, {1, 1}})
		ranges := shape_template_ranges(&bucket)
		defer delete(ranges)
		if !testing.expect_value(t, len(ranges), len(c.ranges)) do continue
		for range, i in ranges {
			expected := mln_engine.Draw_Range {
				first_index    = c.ranges[i][0],
				index_count    = c.ranges[i][1],
				instance_count = 2,
			}
			testing.expect_value(t, range, expected)
		}
	}
}

// A point feature at `(x, y)` with the property `r`. Free it with
// `mln_style.feature_destroy`.
point_with_radius :: proc(x, y: i16, r: f64) -> mln_engine.Geo_Json_Feature {
	properties := mln_style.value_object_make(context.allocator)
	mln_style.sorted_map_insert(&properties, strings.clone("r", properties.allocator), mln_style.Feature_Value(r))
	return {
		geometry = geo_types.Geometry(i16)(geo_types.point_make(x, y)),
		properties = mln_style.shared_property_map_create(properties),
		id = mln_style.Identifier_Null{},
		destroy_p = mln_style.shared_property_map_release,
	}
}

// The counts and hashes below (FNV-1a 64 of the bytes) are what the oracle
// makes of the same inputs.

// The oracle's SplitMix64.
random_next :: proc(state: ^u64) -> u64 {
	state^ += 0x9E37_79B9_7F4A_7C15
	z := state^
	z = (z ~ (z >> 30)) * 0xBF58_476D_1CE4_E5B9
	z = (z ~ (z >> 27)) * 0x94D0_49BB_1331_11EB
	return z ~ (z >> 31)
}

// A number from `low` to `high`, both included.
random_range :: proc(state: ^u64, low, high: int) -> int {
	return low + int(random_next(state) % u64(high - low + 1))
}

hash_of :: proc(items: []$T) -> u64 {
	return hash.fnv64a(slice.to_bytes(items))
}

point_at :: proc(x, y: int) -> mln_style.Geometry_Coordinate {
	return {i16(x), i16(y)}
}

// Adds a ring of the eight points around a box, each moved by up to an eighth of
// it.
append_ring :: proc(
	rings: ^mln_style.Tile_Feature_Geometry_Collection,
	state: ^u64,
	x, y, w, h: int,
	hole, open: bool,
) {
	ring := make(mln_style.Geometry_Coordinates)
	for corner in ([?][2]int{{0, 0}, {1, 0}, {2, 0}, {2, 1}, {2, 2}, {1, 2}, {0, 2}, {0, 1}}) {
		dx := random_range(state, -w / 8, w / 8)
		dy := random_range(state, -h / 8, h / 8)
		append(&ring, point_at(x + corner.x * w / 2 + dx, y + corner.y * h / 2 + dy))
	}
	if hole {
		slice.reverse(ring[:])
	}
	if !open {
		append(&ring, ring[0])
	}
	append(&rings.rings, ring)
}

// One or two polygons with up to two holes each, in and around the tile. Free
// them with `mln_style.tile_feature_geometry_collection_destroy`.
random_polygons :: proc(state: ^u64) -> mln_style.Tile_Feature_Geometry_Collection {
	rings := mln_style.tile_feature_geometry_collection_make()
	// A range's bounds are evaluated again for each item: draw them before it.
	polygons := random_range(state, 1, 2)
	for _ in 0 ..< polygons {
		x := random_range(state, -1500, 7500)
		y := random_range(state, -1500, 7500)
		w := random_range(state, 16, 4000)
		h := random_range(state, 16, 4000)
		open := random_range(state, 0, 3) == 0
		append_ring(&rings, state, x, y, w, h, false, open)
		holes := random_range(state, 0, 2)
		for hole in 0 ..< holes {
			append_ring(&rings, state, x + w / 4 + hole * w / 4, y + h / 4, w / 6, h / 3, true, open)
		}
	}
	return rings
}

// Up to three lines of up to eight points, some repeated and some closed, in and
// around the tile. Free them with
// `mln_style.tile_feature_geometry_collection_destroy`.
random_lines :: proc(state: ^u64) -> mln_style.Tile_Feature_Geometry_Collection {
	lines := mln_style.tile_feature_geometry_collection_make()
	count := random_range(state, 0, 3)
	for _ in 0 ..< count {
		x := random_range(state, -1500, 9500)
		y := random_range(state, -1500, 9500)
		line := make(mln_style.Geometry_Coordinates)
		points := random_range(state, 0, 7)
		for _ in 0 ..< points {
			append(&line, point_at(x, y))
			if random_range(state, 0, 4) != 0 {
				x = clamp(x + random_range(state, -3000, 3000), -4000, 12000)
				y = clamp(y + random_range(state, -3000, 3000), -4000, 12000)
			}
		}
		if len(line) != 0 && random_range(state, 0, 3) == 0 {
			append(&line, line[0])
		}
		append(&lines.rings, line)
	}
	return lines
}

// Binders of the layer `heat` whose `count` rows hold 6 random bytes each.
random_binders :: proc(state: ^u64, count: int) -> mln_engine.Layer_Binders(Heatmap_Binders) {
	evaluated := mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated) {
		heatmap_radius = f32(12.0),
		heatmap_weight = f32(1.0),
	}
	binders := heatmap_binders_make(&evaluated, 10.0)
	binders.interleaved_vertex_buffer.stride = 6
	binders.interleaved_vertex_buffer.vertex_count = count
	bytes := mln_engine.geometry_list_values(&binders.interleaved_vertex_buffer.shared_vertex_vector)
	for _ in 0 ..< count * 6 {
		append(bytes, u8(random_next(state)))
	}
	layers := make([dynamic]mln_engine.Layer_Binders_Layer(Heatmap_Binders))
	append(&layers, mln_engine.Layer_Binders_Layer(Heatmap_Binders){id = strings.clone("heat"), binders = binders})
	return mln_engine.Layer_Binders(Heatmap_Binders){layers = layers, destroy_p = heatmap_binders_type.destroy}
}

// How many instances, and the hash of their bytes.
Hashed :: struct {
	count: int,
	hash:  u64,
}

hashed_instances :: proc(bucket: ^Shape_Bucket) -> Hashed {
	instances := mln_engine.geometry_list_data(&bucket.instances)
	return {len(instances), hash_of(instances)}
}

// How many vertices or instances, the hash of their bytes and that of the bytes of
// each one's paint.
Painted :: struct {
	count: int,
	hash:  u64,
	paint: u64,
}

Painted_Shape :: struct {
	shape:     Shape,
	instances: Painted,
}

// `items` with what their rows, `features`, hold in `binders`: the bytes of each of
// `fields`, a place in the row and a size. Without `fields`, both stops of the
// radius, then the weight's.
painted :: proc(
	t: ^testing.T,
	items: []$T,
	features: ^mln_engine.Geometry_List(mln_engine.Feature_Row_Vertex),
	binders: ^mln_engine.Layer_Binders(Heatmap_Binders),
	fields: [][2]int,
	loc := #caller_location,
) -> Painted {
	heat := mln_engine.layer_binders_get(binders, "heat")
	if !testing.expect(t, heat != nil, loc = loc) do return {}
	buffer := &heat.interleaved_vertex_buffer
	fields := fields
	stops: [2][2]int
	if len(fields) == 0 {
		numbers := [2]^mln_engine.Paint_Property_Binder(f32){&heat.heatmap_radius, &heat.heatmap_weight}
		for number, i in numbers {
			base := &number.paint_property_binder_base
			_, offset, ok := mln_engine.paint_property_binder_base_attribute(base, buffer, 0)
			testing.expect(t, ok, loc = loc)
			stops[i] = {int(offset), 2 * size_of(f32)}
		}
		fields = stops[:]
	}
	rows := mln_engine.geometry_list_data(&buffer.shared_vertex_vector)
	bytes := make([dynamic]u8, context.temp_allocator)
	testing.expect_value(t, mln_engine.geometry_list_len(features), len(items), loc)
	for feature in mln_engine.geometry_list_data(features) {
		row := rows[int(feature.row) * buffer.stride:][:buffer.stride]
		for field in fields {
			append(&bytes, ..row[field[0]:][:field[1]])
		}
	}
	return {len(items), hash_of(items), hash_of(bytes[:])}
}

// Expects `shapes` with the paint of `paint`, as `painted` reads it.
expect_painted_shapes :: proc(
	t: ^testing.T,
	shapes: []Shape_Bucket,
	paint: ^Heatmap_Bucket,
	fields: [][2]int,
	expected: []Painted_Shape,
	loc := #caller_location,
) {
	if !testing.expect_value(t, len(shapes), len(expected), loc) do return
	for &shape, i in shapes {
		testing.expect_value(t, shape.shape, expected[i].shape, loc)
		binders := heatmap_bucket_shape_paint(paint, shape.shape)
		items := mln_engine.geometry_list_data(&shape.instances)
		instances := painted(t, items, &shape.features, binders, fields, loc)
		testing.expect_value(t, instances, expected[i].instances, loc)
	}
}

@(test)
port__layers__heatmap__shape__integral_table_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := integral_table()
	testing.expect_value(t, hash_of(table[:]), u64(0xd8d938640af1aab9))
}

@(test)
port__layers__heatmap__layer__target_scales_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	random := u64(1)
	state: Target_Scale
	bits := make([dynamic]u32)
	defer delete(bits)
	max_scales := [8]f32{1.0, 2.0, 3.0, 2.625, 0.1, 0.0, math.nan_f32(), math.inf_f32(1)}
	for i in 0 ..< 4000 {
		pitch := f64(random_range(&random, -10, 1700)) / 1000.0
		fov := f64(random_range(&random, -1, 1200)) / 1000.0
		shortened := pitch_foreshortening(pitch, fov)
		desired: Maybe(f32)
		if random_range(&random, 0, 9) != 0 {
			desired = f32(4.5) / f32(random_range(&random, 1, 80))
		}
		scale := target_scale_update(&state, desired, shortened, max_scales[(i / 64) % 8])
		append(&bits, transmute(u32)shortened, transmute(u32)scale)
	}
	testing.expect_value(t, hash_of(bits[:]), u64(0xe8c874c70dafa288))
}

@(test)
port__layers__heatmap__shape__lines_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		close:       bool,
		granularity: u32,
		clip:        bool,
		expected:    Hashed,
	}
	cases := [?]Case {
		{false, 1, false, {182, 0xbddb902f3a60007a}},
		{false, 1, true, {119, 0xe6534cf192405395}},
		{false, 2, false, {319, 0x18a2c61c896d399b}},
		{false, 2, true, {157, 0xc41692edefc755ae}},
		{false, 8, false, {724, 0x88bb583c0d0305d4}},
		{false, 8, true, {379, 0xb9d419c9c36b86de}},
		{true, 1, false, {229, 0x1d4354df511cf87b}},
		{true, 1, true, {150, 0xcf4609a2e67277be}},
		{true, 2, false, {413, 0x2cf549d80dc031b3}},
		{true, 2, true, {200, 0x2c706d5c7bcf3f1b}},
		{true, 8, false, {955, 0xa8e0a5643102f411}},
		{true, 8, true, {492, 0x53c6a404646371c7}},
	}
	for c in cases {
		random := u64(2)
		group := shape_bucket_make(.Line)
		defer shape_bucket_destroy(&group)
		for _ in 0 ..< 60 {
			lines := random_lines(&random)
			defer mln_style.tile_feature_geometry_collection_destroy(&lines)
			shape_bucket_add_lines(&group, &lines, c.close, c.granularity, c.clip, false)
		}
		testing.expectf(t, hashed_instances(&group) == c.expected, "%v: %v", c, hashed_instances(&group))
	}
}

@(test)
port__layers__heatmap__shape__polygons_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The polygons tessellate with the thread's shared tessellator.
	defer support.run_thread_destructors()
	Case :: struct {
		with_folds:  bool,
		granularity: u32,
		clip:        bool,
		fills:       Hashed,
		edges:       Hashed,
		folds:       Hashed,
		neighbors:   u64,
	}
	cases := [?]Case {
		{
			false,
			1,
			false,
			{994, 0xea3f0c0dbd25f08d},
			{1000, 0x7af4980fc8c7d371},
			{0, 0xcbf29ce484222325},
			0xcbf29ce484222325,
		},
		{
			false,
			1,
			true,
			{768, 0x2063b384fcf5ffc5},
			{814, 0x396583f64f34d749},
			{0, 0xcbf29ce484222325},
			0xcbf29ce484222325,
		},
		{
			false,
			2,
			false,
			{2100, 0x0093fd05c6560134},
			{1222, 0xfbf682e284af8b62},
			{0, 0xcbf29ce484222325},
			0xcbf29ce484222325,
		},
		{
			false,
			2,
			true,
			{1172, 0xac924017885d0510},
			{898, 0x1041a8b6c8e93b53},
			{0, 0xcbf29ce484222325},
			0xcbf29ce484222325,
		},
		{
			false,
			8,
			false,
			{5447, 0xba99dcbaa3598c93},
			{1827, 0x71785c0f64e9a9cf},
			{0, 0xcbf29ce484222325},
			0xcbf29ce484222325,
		},
		{
			false,
			8,
			true,
			{3695, 0x3d4ef241132744eb},
			{1385, 0xbbfb3ce3368c0e03},
			{0, 0xcbf29ce484222325},
			0xcbf29ce484222325,
		},
		{
			true,
			1,
			false,
			{994, 0x1fdad146dd129311},
			{1000, 0xc369a9c2bcd7faa0},
			{991, 0x0598d8564855a48b},
			0xe3f60de5d229bf6a,
		},
		{
			true,
			1,
			true,
			{768, 0x2b5d09015cf7f775},
			{814, 0x11d73e5f2dc65441},
			{745, 0xa2eba7c3bbc07441},
			0x2a1cfcef9ab4a275,
		},
		{
			true,
			2,
			false,
			{2100, 0x0093fd05c6560134},
			{1222, 0x670d23b5ccf97a87},
			{2539, 0x5d921373cb3dff85},
			0xe333d1758c7ad8b4,
		},
		{
			true,
			2,
			true,
			{1172, 0xac924017885d0510},
			{898, 0x63727141243a0cb6},
			{1309, 0xf2e6fd221b359962},
			0xfa69eaaceb61f1e7,
		},
		{
			true,
			8,
			false,
			{5447, 0xba99dcbaa3598c93},
			{1833, 0x50a56de196610c76},
			{7254, 0xf2bf316d0eb9be5b},
			0xe5c617767db99ed6,
		},
		{
			true,
			8,
			true,
			{3695, 0x3d4ef241132744eb},
			{1385, 0xaf364d91c28cfd60},
			{4850, 0xe2d325a4f4f356da},
			0xdbcfff21f856f335,
		},
	}
	for c in cases {
		random := u64(3)
		fills := shape_bucket_make(.Fill)
		defer shape_bucket_destroy(&fills)
		edges := shape_bucket_make(.Boundary)
		defer shape_bucket_destroy(&edges)
		folds := shape_bucket_make(.Fold)
		defer shape_bucket_destroy(&folds)
		for _ in 0 ..< 40 {
			polygons := random_polygons(&random)
			defer mln_style.tile_feature_geometry_collection_destroy(&polygons)
			shape_bucket_add_polygons(
				&fills,
				&edges,
				&folds if c.with_folds else nil,
				&polygons,
				c.granularity,
				c.clip,
			)
		}
		testing.expect_value(t, shape_bucket_has_neighbors(&folds), c.with_folds)
		neighbors := mln_engine.geometry_list_data(&folds.neighbors)
		testing.expect_value(t, len(neighbors), c.folds.count)
		testing.expectf(
			t,
			hashed_instances(&fills) == c.fills &&
			hashed_instances(&edges) == c.edges &&
			hashed_instances(&folds) == c.folds &&
			hash_of(neighbors) == c.neighbors,
			"%v: %v %v %v %x",
			c,
			hashed_instances(&fills),
			hashed_instances(&edges),
			hashed_instances(&folds),
			hash_of(neighbors),
		)
	}
}

@(test)
port__layers__heatmap__mask__points_and_shapes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The polygons tessellate with the thread's shared tessellator.
	defer support.run_thread_destructors()
	random := u64(4)
	bucket := heatmap_bucket_default()
	defer heatmap_bucket_destroy(&bucket)
	points := mln_style.tile_feature_geometry_collection_make()
	defer mln_style.tile_feature_geometry_collection_destroy(&points)
	append(&points.rings, make(mln_style.Geometry_Coordinates), make(mln_style.Geometry_Coordinates))
	append(
		&points.rings[0],
		point_at(0, 0),
		point_at(8191, 8191),
		point_at(8192, 5),
		point_at(5, 8192),
		point_at(-1, 5),
		point_at(5, -1),
	)
	for i in 0 ..< 500 {
		x := random_range(&random, -500, 8700)
		y := random_range(&random, -500, 8700)
		append(&points.rings[0 if i < 194 else 1], point_at(x, y))
	}
	heatmap_bucket_add_points(&bucket, &points)
	vertices := mln_engine.geometry_list_data(&bucket.vertices)
	testing.expect_value(t, len(vertices), 1568)
	testing.expect_value(t, hash_of(vertices), u64(0xe03c7901c947b9a5))

	for i := 0; i < len(vertices); i += 4 {
		append(&bucket.centers, mln_engine.point_center(vertices[i].a1))
	}
	for i in 0 ..< len(vertices) {
		append(mln_engine.geometry_list_values(&bucket.features), mln_engine.Feature_Row_Vertex{row = u32(i / 4)})
	}
	for i in 0 ..< len(vertices) / 4 {
		append(&bucket.row_ends, u32(i + 1))
	}
	// The oracle draws the paint of every vertex and instance.
	unread := random_binders(&random, len(vertices))
	mln_engine.layer_binders_destroy(&unread)
	fills := shape_bucket_make(.Fill)
	edges := shape_bucket_make(.Boundary)
	lined := shape_bucket_make(.Line)
	for _ in 0 ..< 12 {
		polygons := random_polygons(&random)
		defer mln_style.tile_feature_geometry_collection_destroy(&polygons)
		shape_bucket_add_polygons(&fills, &edges, nil, &polygons, 1, false)
		lines := random_lines(&random)
		defer mln_style.tile_feature_geometry_collection_destroy(&lines)
		shape_bucket_add_lines(&lined, &lines, false, 1, false, false)
	}
	// Its strips cancel inside the mask's parts, so a mask leaves it out.
	folds := shape_bucket_make(.Fold)
	for instance in mln_engine.geometry_list_data(&fills.instances) {
		append(mln_engine.geometry_list_values(&folds.instances), instance)
	}
	append(&bucket.shapes, fills, edges, lined, folds)
	for &group in bucket.shapes {
		for instance in mln_engine.geometry_list_data(&group.instances) {
			append(&group.positions, instance.a, instance.b, instance.c)
		}
		instances := mln_engine.geometry_list_len(&group.instances)
		for i in 0 ..< instances {
			append(mln_engine.geometry_list_values(&group.features), mln_engine.Feature_Row_Vertex{row = u32(i)})
			append(&group.row_ends, u32(i + 1))
		}
		drawn := random_binders(&random, instances)
		// The mask makes its boundaries anew, with the fills' paint.
		if group.shape == .Fill || group.shape == .Line {
			paint := heatmap_bucket_shape_paint(&bucket, group.shape)
			mln_engine.layer_binders_destroy(paint)
			paint^, drawn = drawn, {}
		}
		mln_engine.layer_binders_destroy(&drawn)
	}

	Case :: struct {
		parts:  []mln_style.Canonical_Tile_ID,
		points: Hashed,
		shapes: []Painted_Shape,
	}
	cases := [?]Case {
		{
			parts = {{z = 1, x = 0, y = 0}},
			points = {416, 0xc76e22a273bddf75},
			shapes = {
				{.Fill, {113, 0x811a753cf4e38faf, 0x14057f7bc73dc2ef}},
				{.Boundary, {339, 0x3a593dbb7ab20d07, 0x889fd2bbd7d3cc8f}},
				{.Line, {7, 0x0d51294249f3cfb7, 0x7f8a1a13e1cdb666}},
			},
		},
		{
			parts = {{z = 1, x = 1, y = 0}, {z = 2, x = 1, y = 3}},
			points = {484, 0xbe728fa4b7f27cc9},
			shapes = {
				{.Fill, {110, 0xe3e0c19deed861ad, 0xecc0f6f8025c1d70}},
				{.Boundary, {330, 0xf62762397a0a85cd, 0xb378f3d95ce5792c}},
				{.Line, {8, 0x1365cf6cfd9664f1, 0x0ae1190db7d90d0c}},
			},
		},
		{
			parts = {{z = 2, x = 0, y = 0}, {z = 3, x = 4, y = 4}, {z = 3, x = 7, y = 7}, {z = 4, x = 1, y = 9}},
			points = {192, 0x347c2d727d9dd2e5},
			shapes = {
				{.Fill, {107, 0xd66ac5f5707aa30c, 0xd1819a94ff89288f}},
				{.Boundary, {321, 0x69951025917fc3b4, 0x7fb420d9a0481a73}},
				{.Line, {6, 0xffc8538c2222afa9, 0x7e6ee7334add2cec}},
			},
		},
		{parts = {{z = 14, x = 1, y = 1}}, points = {4, 0xcf7bba439df01885}},
		{
			parts = {{z = 0, x = 0, y = 0}},
			points = {1568, 0xe03c7901c947b9a5},
			shapes = {
				{.Fill, {257, 0x7732cfa812fab6e6, 0xaaf28737d6e7b80d}},
				{.Boundary, {771, 0x0781db70c82d7be6, 0xe8964e35de15e04d}},
				{.Line, {19, 0xbc431b6334bb9b65, 0x72be46d28467822b}},
			},
		},
		{parts = {}, points = {0, 0xcbf29ce484222325}},
	}
	for c in cases {
		masked := heatmap_bucket_masked(&bucket, bounds_of(c.parts))
		defer heatmap_bucket_destroy(&masked)
		kept := mln_engine.geometry_list_data(&masked.vertices)
		testing.expect_value(t, Hashed{len(kept), hash_of(kept)}, c.points)
		rows := mln_engine.geometry_list_data(&masked.features)
		if testing.expect_value(t, len(rows), len(kept)) {
			for feature, i in rows {
				// Each point's row is that of the point it was.
				testing.expect_value(t, kept[i], vertices[4 * int(feature.row) + i % 4])
			}
		}
		expect_painted_shapes(t, masked.shapes[:], &bucket, {{0, 6}}, c.shapes)
	}
}

// Sixty features in turn of points, lines and a polygon with a hole, with the
// properties `r` and `w`. Free the list and each feature with
// `mln_engine.tile_tile_data_destroy`.
random_features :: proc(state: ^u64) -> [dynamic]mln_engine.Geo_Json_Feature {
	line_of :: proc(ring: []mln_style.Geometry_Coordinate) -> geo_types.Line_String(i16) {
		return geo_types.line_string_from_iter(ring)
	}
	features := make([dynamic]mln_engine.Geo_Json_Feature)
	for i in 0 ..< 60 {
		geometry: geo_types.Geometry(i16)
		switch i % 3 {
		case 0:
			points := make([dynamic]geo_types.Point(i16))
			count := random_range(state, 1, 4)
			for _ in 0 ..< count {
				x := random_range(state, -200, 8400)
				y := random_range(state, -200, 8400)
				append(&points, geo_types.point_make(i16(x), i16(y)))
			}
			geometry = geo_types.Multi_Point(i16){points}
		case 1:
			lines := random_lines(state)
			defer mln_style.tile_feature_geometry_collection_destroy(&lines)
			strings_ := make([dynamic]geo_types.Line_String(i16))
			for line in lines.rings {
				append(&strings_, line_of(line[:]))
			}
			geometry = geo_types.Multi_Line_String(i16){strings_}
		case:
			x := random_range(state, -1500, 7500)
			y := random_range(state, -1500, 7500)
			w := random_range(state, 16, 4000)
			h := random_range(state, 16, 4000)
			rings := mln_style.tile_feature_geometry_collection_make()
			defer mln_style.tile_feature_geometry_collection_destroy(&rings)
			append_ring(&rings, state, x, y, w, h, false, false)
			append_ring(&rings, state, x + w / 4, y + h / 4, w / 6, h / 3, true, false)
			holes := make([dynamic]geo_types.Line_String(i16))
			append(&holes, line_of(rings.rings[1][:]))
			geometry = geo_types.polygon_make(line_of(rings.rings[0][:]), holes)
		}
		properties := mln_style.value_object_make(context.allocator)
		radius := f64(random_range(state, 1, 400)) / 8.0
		weight := f64(random_range(state, 1, 40)) / 8.0
		mln_style.sorted_map_insert(
			&properties,
			strings.clone("r", properties.allocator),
			mln_style.Feature_Value(radius),
		)
		mln_style.sorted_map_insert(
			&properties,
			strings.clone("w", properties.allocator),
			mln_style.Feature_Value(weight),
		)
		append(
			&features,
			mln_engine.Geo_Json_Feature {
				geometry = geometry,
				properties = mln_style.shared_property_map_create(properties),
				id = mln_style.Identifier_Null{},
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return features
}

// A mask's parts share no point: those on a part's right and bottom edges are the
// next one's.
@(test)
port__layers__heatmap__mask__a_point_is_in_one_part :: proc(t: ^testing.T) {
	testkit.begin(t)
	centers := [][2]i16{{0, 0}, {4095, 4095}, {4096, 0}, {0, 4096}, {4096, 4096}, {8191, 8191}}
	bucket := heatmap_bucket_default()
	defer heatmap_bucket_destroy(&bucket)
	append(&bucket.centers, ..centers)
	kept := [2][2]int{{2, 1}, {1, 2}} // By the part's x, then its y.
	for column, x in kept {
		for count, y in column {
			masked := heatmap_bucket_masked(&bucket, bounds_of({{z = 1, x = u32(x), y = u32(y)}}))
			defer heatmap_bucket_destroy(&masked)
			testing.expect_value(t, mln_engine.geometry_list_len(&masked.vertices), 4 * count)
		}
	}
}

// Of a polygon's holes, the 500 largest stay; one with a corner on the tile's far
// edges is in the tile, and keeps its points in their order.
@(test)
port__layers__heatmap__shape__polygons_keep_500_holes_and_their_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The polygons tessellate with the thread's shared tessellator.
	defer support.run_thread_destructors()
	fills := shape_bucket_make(.Fill)
	defer shape_bucket_destroy(&fills)
	edges := shape_bucket_make(.Boundary)
	defer shape_bucket_destroy(&edges)
	rings := mln_style.tile_feature_geometry_collection_make()
	defer mln_style.tile_feature_geometry_collection_destroy(&rings)
	append_box :: proc(rings: ^mln_style.Tile_Feature_Geometry_Collection, x, y, size: int, hole: bool) {
		ring := make(mln_style.Geometry_Coordinates)
		append(&ring, point_at(x + size, y + size), point_at(x, y + size), point_at(x, y), point_at(x + size, y))
		if hole {
			slice.reverse(ring[:])
		}
		append(&rings.rings, ring)
	}
	append_box(&rings, 0, 0, 8192, false)
	for i in 0 ..< 510 {
		append_box(&rings, 16 + i % 30 * 256, 16 + i / 30 * 256, 100 if i % 51 == 7 else 200, true)
	}
	shape_bucket_add_polygons(&fills, &edges, nil, &rings, 1, true)
	instances := mln_engine.geometry_list_data(&edges.instances)
	if !testing.expect_value(t, len(instances), 4 * 501) do return
	testing.expect_value(t, instances[0], Shape_Instance{{8192, 8192}, {0, 8192}, {0, 8192}})
	for instance in instances[4:] {
		size := max(abs(int(instance.b.x) - int(instance.a.x)), abs(int(instance.b.y) - int(instance.a.y)))
		testing.expect_value(t, size, 200)
	}
}

when mln_engine.FEATURE_BENCH {
	@(test)
	layers__heatmap__bucket__tests__layout_skips_out_of_tile_features_when_recording_min_radius :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style, style_err := mln_style.style_from_json(
			registry_.style,
			`{
            "version": 8,
            "sources": { "source": { "type": "vector", "tiles": ["tiles"] } },
            "layers": [{
                "id": "heat",
                "type": "heatmap",
                "source": "source",
                "paint": { "heatmap-radius": ["get", "r"] }
            }]
        }`,
		)
		defer mln_style.style_destroy(&style)
		if !testing.expectf(t, style_err == nil, "valid style: %v", style_err) do return
		features := make([dynamic]mln_engine.Geo_Json_Feature)
		append(
			&features,
			// Outside [0, EXTENT) so no point quad is emitted.
			point_with_radius(-100, 100, 1.0),
			// Inside the tile with radius 24.
			point_with_radius(100, 100, 24.0),
		)
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
		defer mln_engine.tile_tile_data_destroy(&data)
		layout, layout_err := mln_engine.tile_layout_make(
			registry_,
			&style,
			"source",
			proc(type_name: string) -> bool {return true},
			0,
			0,
			0,
			&data,
			proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {return},
			t,
		)
		defer mln_engine.tile_layout_destroy(&layout)
		if !testing.expectf(t, layout_err == nil, "layout: %v", layout_err) do return
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
		defer mln_engine.laid_out_destroy(&laid_out)
		if !testing.expectf(t, run_err == nil, "buckets: %v", run_err) do return
		bucket := mln_engine.laid_out_bucket(&laid_out, Heatmap_Bucket, "heat")
		if !testing.expect(t, bucket != nil, "heatmap bucket") do return
		expect_radii(t, heatmap_bucket_min_radius_by_kind(bucket, "heat", nil), 24.0, nil)
	}

	// The layout of the tile `z`/0/0 of `data` for the heatmap layer `heat` of its
	// layer `shapes`, in the geometry mode `mode`, empty for the property's default,
	// for a map of the mode `map_mode`. Free it with
	// `mln_engine.laid_out_destroy`.
	lay_out :: proc(
		t: ^testing.T,
		registry_: ^mln_engine.Registry,
		projection, mode: string,
		z: u8,
		data: ^mln_engine.Tile_Tile_Data,
		map_mode := mln_engine.Map_Mode.Continuous,
	) -> (
		laid_out: mln_engine.Laid_Out,
		ok: bool,
	) {
		layout_json := ""
		if mode != "" {
			layout_json = fmt.tprintf(`, "layout": {{"heatmap-geometry-mode": "%s"}}`, mode)
		}
		json := fmt.tprintf(
			`{{"version": 8, "projection": {{"type": "%s"}},
"sources": {{"source": {{"type": "vector", "tiles": ["tiles"]}}}},
"layers": [{{"id": "heat", "type": "heatmap", "source": "source", "source-layer": "shapes",
"paint": {{"heatmap-radius": ["get", "r"], "heatmap-weight": ["get", "w"]}}%s}}]}}`,
			projection,
			layout_json,
		)
		style, style_err := mln_style.style_from_json(registry_.style, json)
		defer mln_style.style_destroy(&style)
		testing.expectf(t, style_err == nil, "valid style: %v", style_err) or_return
		layout, layout_err := mln_engine.tile_layout_make(
			registry_,
			&style,
			"source",
			proc(type_name: string) -> bool {return true},
			z,
			0,
			0,
			data,
			proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {return},
			t,
		)
		defer mln_engine.tile_layout_destroy(&layout)
		testing.expectf(t, layout_err == nil, "layout: %v", layout_err) or_return
		layout.params.mode = map_mode
		run_err: mln_style.Error
		laid_out, run_err = mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(data))
		return laid_out, testing.expectf(t, run_err == nil, "buckets: %v", run_err)
	}

	// A line outside the tile leaves its values out of its layer's, and makes no
	// bucket where it is alone.
	@(test)
	port__layers__heatmap__layout__lines_outside_the_tile_leave_nothing :: proc(t: ^testing.T) {
		testkit.begin(t)
		line_with_radius :: proc(x: i16, r: f64) -> mln_engine.Geo_Json_Feature {
			coords := make([dynamic][2]i16)
			append(&coords, [2]i16{x, 0}, [2]i16{x, 100})
			properties := mln_style.value_object_make(context.allocator)
			for key in ([]string{"r", "w"}) {
				mln_style.sorted_map_insert(
					&properties,
					strings.clone(key, properties.allocator),
					mln_style.Feature_Value(r),
				)
			}
			return {
				geometry = geo_types.Geometry(i16)(geo_types.Line_String(i16){coords}),
				properties = mln_style.shared_property_map_create(properties),
				id = mln_style.Identifier_Null{},
				destroy_p = mln_style.shared_property_map_release,
			}
		}
		registry_ := registry()
		defer support.arc_release(registry_)
		for with_inside in ([2]bool{false, true}) {
			features := make([dynamic]mln_engine.Geo_Json_Feature)
			append(&features, line_with_radius(-100, 2.0))
			if with_inside {
				append(&features, line_with_radius(100, 24.0))
			}
			data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
			defer mln_engine.tile_tile_data_destroy(&data)
			laid_out, ok := lay_out(t, registry_, "mercator", "line", 0, &data)
			defer mln_engine.laid_out_destroy(&laid_out)
			if !ok do return
			bucket := mln_engine.laid_out_bucket(&laid_out, Heatmap_Bucket, "heat")
			testing.expect_value(t, bucket != nil, with_inside)
			if bucket != nil {
				point_or_line, polygon := heatmap_bucket_min_radius_by_kind(bucket, "heat", nil)
				testing.expect_value(t, point_or_line, 24.0)
				testing.expect_value(t, polygon, nil)
			}
		}
	}

	// MVT tiles of a layer `shapes`, 8192 units across: a polygon of the ring
	// (1000, 1000), (3000, 1000), (3000, 4000), with an `r` of 24 and a `w` of 1. A
	// `ClosePath` ends the first one's ring, and nothing the second one's.
	OPEN_RING_TILES :: [2]string {
		"1a4278020a0673686170657312171204000001011803220d09d00fd00f12a01f0000f02e0f1a01721a01772209190000000000003840220919000000000000f03f288040",
		"1a4178020a0673686170657312161204000001011803220c09d00fd00f12a01f0000f02e1a01721a01772209190000000000003840220919000000000000f03f288040",
	}

	// The heat of a polygon runs along its whole outline, also where its tile
	// leaves its ring open: as lines, and around its inside. The instances are
	// the oracle's.
	@(test)
	port__layers__heatmap__layout__an_open_ring_is_closed :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The polygons tessellate with the thread's shared tessellator.
		defer support.run_thread_destructors()
		registry_ := registry()
		defer support.arc_release(registry_)
		A :: [2]i16{1000, 1000}
		B :: [2]i16{3000, 1000}
		C :: [2]i16{3000, 4000}
		for tile, i in OPEN_RING_TILES {
			tile_bytes := make([dynamic]u8)
			for at := 0; at < len(tile); at += 2 {
				byte, _ := support.parse_int_radix(u8, tile[at:][:2], 16)
				append(&tile_bytes, byte)
			}
			data := mln_engine.Tile_Tile_Data(mln_engine.mvt_tile_create(mln_wire.shared_bytes_create(tile_bytes)))
			defer mln_engine.tile_tile_data_destroy(&data)
			for mode in ([]string{"line", "polygon"}) {
				laid_out, ok := lay_out(t, registry_, "mercator", mode, 0, &data)
				defer mln_engine.laid_out_destroy(&laid_out)
				if !ok do return
				bucket := mln_engine.laid_out_bucket(&laid_out, Heatmap_Bucket, "heat")
				if !testing.expect(t, bucket != nil, "heatmap bucket") do return
				if !testing.expect_value(t, len(bucket.shapes), 1 if mode == "line" else 2) do return
				outline := &bucket.shapes[len(bucket.shapes) - 1]
				testing.expect_value(t, outline.shape, Shape.Line if mode == "line" else Shape.Boundary)
				instances := mln_engine.geometry_list_data(&outline.instances)
				testing.expectf(
					t,
					slice.equal(instances, []Shape_Instance{{A, B, B}, {B, C, C}, {C, A, A}}),
					"%s: %v",
					mode,
					instances,
				)
				if mode == "polygon" {
					testing.expect_value(t, bucket.shapes[0].shape, Shape.Fill)
					instances = mln_engine.geometry_list_data(&bucket.shapes[0].instances)
					testing.expectf(
						t,
						slice.equal(instances, []Shape_Instance{{C, A, B} if i == 0 else {B, C, A}}),
						"%v",
						instances,
					)
				}
			}
		}
	}

	// A map cuts the shapes to the tile, whose neighbours draw the rest of them, but
	// for a single tile, which has none.
	@(test)
	port__layers__heatmap__layout__a_single_tile_keeps_what_it_has_outside :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The polygons tessellate with the thread's shared tessellator.
		defer support.run_thread_destructors()
		registry_ := registry()
		defer support.arc_release(registry_)
		// Both leave the tile at its left and its bottom.
		ring := [][2]i16{{-1000, 7000}, {2000, 7000}, {2000, 9000}, {-1000, 9000}, {-1000, 7000}}
		line := [][2]i16{{-500, 100}, {4000, 200}, {5000, 9000}}
		string_of :: proc(points: [][2]i16) -> geo_types.Line_String(i16) {
			return geo_types.line_string_from_iter(points)
		}
		features := make([dynamic]mln_engine.Geo_Json_Feature)
		geometries := [2]geo_types.Geometry(i16) {
			geo_types.polygon_make(string_of(ring), make([dynamic]geo_types.Line_String(i16))),
			string_of(line),
		}
		for geometry in geometries {
			properties := mln_style.value_object_make(context.allocator)
			for key in ([]string{"r", "w"}) {
				mln_style.sorted_map_insert(
					&properties,
					strings.clone(key, properties.allocator),
					mln_style.Feature_Value(f64(1.0)),
				)
			}
			append(
				&features,
				mln_engine.Geo_Json_Feature {
					geometry = geometry,
					properties = mln_style.shared_property_map_create(properties),
					id = mln_style.Identifier_Null{},
					destroy_p = mln_style.shared_property_map_release,
				},
			)
		}
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
		defer mln_engine.tile_tile_data_destroy(&data)
		polygon, path := collection({ring}), collection({line})
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		defer mln_style.tile_feature_geometry_collection_destroy(&path)

		seen: [2][3]Hashed
		for map_mode, i in ([2]mln_engine.Map_Mode{.Continuous, .Tile}) {
			clip := map_mode == .Continuous
			fills, edges := shape_bucket_make(.Fill), shape_bucket_make(.Boundary)
			lines := shape_bucket_make(.Line)
			defer shape_bucket_destroy(&fills)
			defer shape_bucket_destroy(&edges)
			defer shape_bucket_destroy(&lines)
			shape_bucket_add_polygons(&fills, &edges, nil, &polygon, 1, clip)
			shape_bucket_add_lines(&lines, &path, false, 1, clip, false)
			laid_out, ok := lay_out(t, registry_, "mercator", "polygon", 0, &data, map_mode)
			defer mln_engine.laid_out_destroy(&laid_out)
			if !ok do return
			bucket := mln_engine.laid_out_bucket(&laid_out, Heatmap_Bucket, "heat")
			if !testing.expect(t, bucket != nil, "heatmap bucket") do return
			if !testing.expect_value(t, len(bucket.shapes), 3) do return
			for expected, j in ([3]^Shape_Bucket{&fills, &edges, &lines}) {
				testing.expect_value(t, bucket.shapes[j].shape, expected.shape)
				seen[i][j] = hashed_instances(&bucket.shapes[j])
				testing.expect_value(t, seen[i][j], hashed_instances(expected))
			}
		}
		for cut, j in seen[0] {
			testing.expectf(t, cut != seen[1][j], "shape %d isn't cut", j)
		}
	}

	@(test)
	port__layers__heatmap__layout__layouts_match_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The polygons tessellate with the thread's shared tessellator.
		defer support.run_thread_destructors()
		Case :: struct {
			projection: string,
			mode:       string, // Empty: the property's default.
			z:          u8,
			points:     Painted,
			shapes:     []Painted_Shape,
		}
		cases := [?]Case {
			{"mercator", "", 0, {1520, 0x1ce92aba92d55fe5, 0x7395eb22940146c5}, {}},
			{
				"mercator",
				"line",
				0,
				{204, 0xe15e0518b29805dd, 0x6b85df8fa85d66ad},
				{{.Line, {307, 0xd38728db49b71e88, 0xdb9822750287f600}}},
			},
			{
				"mercator",
				"polygon",
				0,
				{204, 0xe15e0518b29805dd, 0x6b85df8fa85d66ad},
				{
					{.Fill, {256, 0x6eec2211bd88d4fb, 0x3d225786d4994bd5}},
					{.Boundary, {266, 0x9ad6bf62c9186d50, 0xc748a2a2cb7ee435}},
					{.Line, {58, 0xf5837f693f0fca1e, 0x0dbfc7d7013bd73d}},
				},
			},
			{"vertical-perspective", "point", 0, {1520, 0x1ce92aba92d55fe5, 0x7395eb22940146c5}, {}},
			{
				"vertical-perspective",
				"line",
				0,
				{204, 0xe15e0518b29805dd, 0x6b85df8fa85d66ad},
				{{.Line, {20449, 0x4468f43b6ac2cec1, 0x57dcc6ad91af59d2}}},
			},
			{
				"vertical-perspective",
				"line",
				4,
				{204, 0xe15e0518b29805dd, 0x6b85df8fa85d66ad},
				{{.Line, {1543, 0x9767e70a57e992cf, 0xc89d521c5b8b78c2}}},
			},
			{
				"vertical-perspective",
				"polygon",
				0,
				{204, 0xe15e0518b29805dd, 0x6b85df8fa85d66ad},
				{
					{.Fill, {49806, 0x7c4227ff3338ba7e, 0xc5f26ffe3195b423}},
					{.Boundary, {3233, 0x518838bb26e1bf4f, 0xb8c8502328be0d59}},
					{.Line, {9404, 0x2b13e3aa2e8a12ff, 0x29a6f0871d29890d}},
				},
			},
			{
				"vertical-perspective",
				"polygon",
				4,
				{204, 0xe15e0518b29805dd, 0x6b85df8fa85d66ad},
				{
					{.Fill, {1148, 0x31053d644210c52e, 0xf7e127c3fba422e9}},
					{.Boundary, {434, 0x2db8842e9886d5ee, 0xaa90481d05087e95}},
					{.Line, {638, 0xe4a3d49bdf4575d0, 0x377b6868ca65a713}},
				},
			},
		}
		registry_ := registry()
		defer support.arc_release(registry_)
		random := u64(5)
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(random_features(&random)))
		defer mln_engine.tile_tile_data_destroy(&data)
		for c in cases {
			laid_out, ok := lay_out(t, registry_, c.projection, c.mode, c.z, &data)
			defer mln_engine.laid_out_destroy(&laid_out)
			if !ok do return
			bucket := mln_engine.laid_out_bucket(&laid_out, Heatmap_Bucket, "heat")
			if !testing.expect(t, bucket != nil, "heatmap bucket") do return
			points := painted(
				t,
				mln_engine.geometry_list_data(&bucket.vertices),
				&bucket.features,
				&bucket.paint_property_binders,
				{},
			)
			testing.expect_value(t, points, c.points)
			expect_painted_shapes(t, bucket.shapes[:], bucket, {}, c.shapes)
		}
	}
}
