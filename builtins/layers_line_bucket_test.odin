#+test
#+private file
package mln_builtins

import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// The type and the points of a feature of `line_bucket`.
Line_Bucket_Feature :: struct {
	feature_type: mln_style.Feature_Type,
	points:       [][2]i16,
}

// A line bucket of a tile at zoom 10 with each line of `features`. Free it with
// `line_bucket_destroy`.
line_bucket :: proc(features: []Line_Bucket_Feature) -> Line_Bucket {
	bucket := empty_line_bucket()
	for f in features {
		geometry := collection({f.points})
		defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
		feature := test_feature_make(f.feature_type, &geometry)
		defer test_feature_destroy(&feature)
		add_feature(&bucket, &feature)
	}
	return bucket
}

// The bucket without features of a tile at zoom 10, with the default layout and
// no binders. Free it with `line_bucket_destroy`.
empty_line_bucket :: proc() -> Line_Bucket {
	tile := mln_engine.overscaled_tile_id_make(10, 0, mln_style.canonical_tile_id_make(10, 0, 0))
	layout: mln_style.Line_Layout_Properties(.Possibly_Evaluated)
	return line_bucket_make(
		layout,
		mln_engine.layer_binders_default(Line_Binders, line_binders_type.destroy),
		tile,
		mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		false,
	)
}

add_feature :: proc(bucket: ^Line_Bucket, feature: ^Test_Feature) {
	canonical := mln_style.canonical_tile_id_make(0, 0, 0)
	world: mln_style.World_Mapping
	tessellator := tessellator_default()
	defer tessellator_destroy(&tessellator)
	line_bucket_add_geometry(
		bucket,
		&feature.geometry,
		&feature.geometry_tile_feature,
		&canonical,
		&world,
		&tessellator,
	)
}

// The feature of the line from (0, 0) to (100, 0). Free it with
// `test_feature_destroy`.
short_line :: proc() -> Test_Feature {
	geometry := collection({{{0, 0}, {100, 0}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
	return test_feature_make(.Line_String, &geometry)
}

insert_double :: proc(feature: ^Test_Feature, key: string, value: f64) {
	mln_style.sorted_map_insert(&feature.properties, strings.clone(key, feature.properties.allocator), value)
}

@(test)
layers__line__bucket__tests__a_line_bucket_with_a_clipped_line_has_progress_for_every_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	half, other_half: Maybe([2]f64) = [2]f64{0.0, 0.5}, [2]f64{0.5, 1.0}
	// The parts of their whole lines that the features' lines are, from and
	// to a fraction of its length, and the rows of the ramp they make.
	Case :: struct {
		clips: []Maybe([2]f64),
		rows:  [][2]f64,
	}
	cases := []Case {
		{{nil, nil}, {}},
		{{nil, half}, {{0.0, 0.5}}},
		{{half, nil}, {{0.0, 0.5}}},
		// Lines of the same part of a whole line share a row.
		{{half, half, other_half}, {{0.0, 0.5}, {0.5, 1.0}}},
		// A part that ends before it starts isn't one.
		{{[2]f64{0.5, 0.0}}, {}},
	}
	for c in cases {
		clips, rows := c.clips, c.rows
		bucket := empty_line_bucket()
		defer line_bucket_destroy(&bucket)
		for clip in clips {
			feature := short_line()
			defer test_feature_destroy(&feature)
			if part, ok := clip.?; ok {
				insert_double(&feature, "mapbox_clip_start", part[0])
				insert_double(&feature, "mapbox_clip_end", part[1])
			}
			add_feature(&bucket, &feature)
		}
		testing.expectf(t, slice.equal(bucket.clips[:], rows), "%v: %v", clips, bucket.clips)
		progress := 0 if len(rows) == 0 else line_mesh_len(&bucket.mesh)
		testing.expectf(t, mln_engine.geometry_list_len(&bucket.progress) == progress, "%v", clips)
	}
}

@(test)
layers__line__bucket__tests__a_line_bucket_skips_lines_too_short_to_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	has_data :: proc(features: []Line_Bucket_Feature) -> bool {
		bucket := line_bucket(features)
		defer line_bucket_destroy(&bucket)
		return line_bucket_has_data(&bucket)
	}
	testing.expect(t, !has_data({{.Point, {{0, 0}}}}))
	testing.expect(t, !has_data({{.Line_String, {{0, 0}}}}))
	testing.expect(t, !has_data({{.Polygon, {{0, 0}, {1, 1}}}}))
	testing.expect(t, has_data({{.Line_String, {{0, 0}, {1, 1}}}}))
}

@(test)
layers__line__bucket__tests__static_heights_move_to_the_tiles_shared_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := line_bucket({})
	defer line_bucket_destroy(&bucket)
	line := collection({{{10, 20}, {30, 40}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&line)
	heights_err := mln_style.tile_feature_geometry_collection_set_heights(
		&line,
		{mode = .Absolute, meters = slice.clone_to_dynamic([]f32{10.0, 20.0})},
	)
	testing.expect(t, heights_err == nil)
	feature := test_feature_make(.Line_String, &line)
	defer test_feature_destroy(&feature)
	add_feature(&bucket, &feature)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, bucket: ^Line_Bucket) {
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			up := mln_engine.upload_geometry(&geometry, res)
			line_bucket_upload(bucket, &up)
			positions := &map_mesh(bucket).positions
			testing.expect(t, mln_engine.geometry_list_is_moved(positions))
			heights, derived := mln_engine.derived_vertices(&geometry, positions)
			defer mln_engine.vertex_buffer_destroy(&heights)
			testing.expect(t, derived)
		}, &bucket)
}

@(test)
layers__line__bucket__tests__line_draws_build_from_the_counts_of_freed_indexes :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captures :: struct {
		bucket:      Line_Bucket,
		index_count: int,
	}
	captures := Captures {
		bucket = line_bucket({{.Line_String, {{0, 0}, {100, 100}, {200, 0}}}}),
	}
	defer line_bucket_destroy(&captures.bucket)
	captures.index_count = mln_engine.geometry_list_len(&captures.bucket.triangles)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources, captures: ^Captures) {
			bucket := &captures.bucket
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			up := mln_engine.upload_geometry(&geometry, res)
			line_bucket_upload(bucket, &up)

			// Moving the indexes frees the bucket's CPU vector while keeping its
			// count so a layer rebuilding its draws shares the stored handle.
			testing.expect(
				t,
				mln_engine.geometry_list_is_moved(&bucket.triangles) &&
				len(mln_engine.geometry_list_data(&bucket.triangles)) == 0,
			)
			testing.expect_value(t, mln_engine.geometry_list_len(&bucket.triangles), captures.index_count)
			triangles, moved := mln_engine.bucket_indexes(&geometry, &bucket.triangles)
			if !testing.expect(t, moved, "moved") {
				return
			}
			defer mln_engine.store_shared_destroy(&triangles)
			again, again_moved := mln_engine.bucket_indexes(&geometry, &bucket.triangles)
			if !testing.expect(t, again_moved, "moved") {
				return
			}
			defer mln_engine.store_shared_destroy(&again)
			testing.expect(t, mln_engine.store_shared_equal(&again, &triangles))
		},
		&captures,
	)
}

// The values of a line layer whose `line-offset` is its features' `offset`. A
// new strong reference; release it with `support.arc_release`.
layer_offset_by_feature :: proc(
	t: ^testing.T,
	loc := #caller_location,
) -> ^mln_engine.Evaluated_Layer(mln_style.Line) {
	json_, json_err := serde_json.from_str(
		`{"type": "line", "id": "line", "source": "s", "paint": {"line-offset": ["get", "offset"]}}`,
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
	style := mln_style.layer_style_recover_ref(mln_style.Line, layer.style)
	if style == nil {
		testing.fail_now(t, "a line layer", loc)
	}
	expression := mln_style.property_value_as_expression(&style.paint.line_offset.value)
	if expression == nil {
		testing.fail_now(t, "an expression", loc)
	}
	evaluated := mln_style.Line_Paint_Properties(.Possibly_Evaluated) {
		line_offset = mln_style.Evaluated_Per_Feature(f32) {
			expression = mln_style.property_expression_clone(expression),
			default = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_OFFSET,
		},
	}
	layer_type := mln_engine.registry_layer_type(registry_, "line")
	if layer_type == nil {
		testing.fail_now(t, "the line layer type", loc)
	}
	return mln_engine.evaluated_layer_with_paint(
		mln_style.layer_style_recover(mln_style.Line, layer.style),
		evaluated,
		layer_type,
	)
}

@(test)
layers__line__bucket__tests__a_query_reaches_the_lines_offset_farthest_either_way :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := layer_offset_by_feature(t)
	defer support.arc_release(layer)
	tile := mln_engine.overscaled_tile_id_make(10, 0, mln_style.canonical_tile_id_make(10, 0, 0))
	layout: mln_style.Line_Layout_Properties(.Possibly_Evaluated)
	binders := mln_engine.layer_binders_make(
		&line_binders_type,
		[]^mln_engine.Evaluated_Layer(mln_style.Line){layer},
		10.0,
	)
	bucket := line_bucket_make(layout, binders, tile, mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE, false)
	defer line_bucket_destroy(&bucket)
	canonical := mln_style.canonical_tile_id_make(0, 0, 0)
	world: mln_style.World_Mapping
	positions: mln_engine.Image_Positions
	null: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	for offset, index in ([]f64{-10.0, 2.0}) {
		feature := short_line()
		defer test_feature_destroy(&feature)
		insert_double(&feature, "offset", offset)
		add_feature(&bucket, &feature)
		length, has_row := line_bucket_finish_feature(&bucket)
		testing.expect(t, has_row, "a row for the feature")
		mln_engine.layer_binders_populate(
			&bucket.paint_property_binders,
			&line_binders_type,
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
	// These values have no width or translation: the radius is the offset's.
	testing.expect_value(t, line_bucket_query_radius(&bucket, layer), 10.0)
}

// Each vertex of a clipped line has how far along it is and the row of its part
// in the ramp, and those of the other lines zeros, wherever the clipped lines
// are among them. An upload moves them.
@(test)
port__layers__line__bucket__progress_follows_the_vertices_of_its_lines :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := empty_line_bucket()
	defer line_bucket_destroy(&bucket)
	clips := [?]Maybe([2]f64){nil, [2]f64{0.5, 1.0}, nil, [2]f64{0.0, 0.5}, [2]f64{0.0, 0.5}, nil}
	rows := [?]f32{0, 0, 0, 1, 1, 0}
	ends: [len(clips)]int
	for clip, i in clips {
		feature := short_line()
		defer test_feature_destroy(&feature)
		if part, ok := clip.?; ok {
			insert_double(&feature, "mapbox_clip_start", part[0])
			insert_double(&feature, "mapbox_clip_end", part[1])
		}
		add_feature(&bucket, &feature)
		ends[i] = line_mesh_len(&bucket.mesh)
	}
	testing.expect_value(t, len(bucket.clips), 2)
	vertices := mln_engine.geometry_list_data(&map_mesh(&bucket).vertices)
	progress := mln_engine.geometry_list_data(&bucket.progress)
	if !testing.expect_value(t, len(progress), len(vertices)) {
		return
	}
	line := 0
	for vertex, i in vertices {
		for i >= ends[line] {
			line += 1
		}
		along := f32(vertex.a1[0] >> 1) / 100.0 if clips[line] != nil else 0.0
		testing.expectf(
			t,
			progress[i].a1 == {along, rows[line]},
			"vertex %d of line %d: %v, not %v",
			i,
			line,
			progress[i].a1,
			[2]f32{along, rows[line]},
		)
	}

	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, bucket: ^Line_Bucket) {
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			up := mln_engine.upload_geometry(&geometry, res)
			line_bucket_upload(bucket, &up)
		}, &bucket)
	testing.expect(t, mln_engine.geometry_list_is_moved(&map_mesh(&bucket).vertices))
	testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.progress))
}

// A line's mesh is `add_line`'s of its points, split where the tile draws
// curved, as a ring for a polygon, with the layout's values and the tile's
// overscaling.
@(test)
port__layers__line__bucket__lines_mesh_by_their_layout_their_type_and_their_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := [][2]i16{{0, 0}, {3000, 0}, {3000, 3000}, {0, 0}}
	for kind in ([]mln_style.Feature_Type{.Line_String, .Polygon}) {
		for split in ([]bool{false, true}) {
			layout := mln_style.Line_Layout_Properties(.Possibly_Evaluated) {
				line_cap         = mln_style.Line_Cap_Type.Square,
				line_join        = mln_style.Line_Join_Type.Miter,
				line_miter_limit = f32(3.0),
				line_round_limit = f32(1.05),
			}
			bucket := line_bucket_make(
				layout,
				mln_engine.layer_binders_default(Line_Binders, line_binders_type.destroy),
				mln_engine.overscaled_tile_id_make(12, 0, mln_style.canonical_tile_id_make(10, 0, 0)),
				mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE if split else mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
				false,
			)
			defer line_bucket_destroy(&bucket)
			geometry := collection({points})
			defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
			feature := test_feature_make(kind, &geometry)
			defer test_feature_destroy(&feature)
			add_feature(&bucket, &feature)

			// The tile 0/0/0 of the feature is split in 512.
			line := subdivide_vertex_line(geometry.rings[0][:], 512 if split else 1, false)
			defer delete(line)
			vertices: [dynamic]Line_Layout_Vertex
			defer delete(vertices)
			progress: [dynamic]Line_Progress_Vertex
			defer delete(progress)
			indexes: [dynamic]u16
			defer delete(indexes)
			segments: [dynamic]Segment_Base
			defer delete(segments)
			scratch := line_scratch_default()
			defer line_scratch_destroy(&scratch)
			options := Line_Options {
				closed      = kind == .Polygon,
				join        = .Miter,
				cap         = .Square,
				miter_limit = 3.0,
				round_limit = 1.05,
				overscaling = 4,
			}
			add_line(
				Line_Output_Map{vertices = &vertices},
				{progress = &progress},
				&{indexes = &indexes, segments = &segments},
				&scratch,
				line[:],
				&options,
			)
			testing.expectf(
				t,
				slice.equal(mln_engine.geometry_list_data(&map_mesh(&bucket).vertices), vertices[:]) &&
				slice.equal(mln_engine.geometry_list_data(&bucket.triangles), indexes[:]) &&
				slice.equal(bucket.segments[:], segments[:]),
				"%v, split: %v",
				kind,
				split,
			)
		}
	}
}

// The radius of a query is half of what the line covers, its gap and the lines
// on both sides of it, then its offset to either side and its translation, from
// the layer's constants, or the defaults of what differs by
// feature, for a bucket without statistics.
@(test)
port__layers__line__bucket__a_query_reaches_the_lines_beside_a_gap_and_the_translation :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := mln_style.Layer_Style(mln_style.Line) {
		id = "line",
	}
	layer := mln_engine.Evaluated_Layer(mln_style.Line) {
		style = &style,
		paint = {line_width = f32(4.0), line_offset = f32(-3.0), line_translate = [2]f32{3.0, -4.0}},
	}
	bucket := empty_line_bucket()
	defer line_bucket_destroy(&bucket)
	testing.expect_value(t, line_bucket_query_radius(&bucket, &layer), 10.0)
	layer.paint.line_gap_width = f32(6.0)
	testing.expect_value(t, line_bucket_query_radius(&bucket, &layer), 15.0)
	layer.paint.line_width = mln_style.Evaluated_Per_Feature(f32){}
	testing.expect_value(t, line_bucket_query_radius(&bucket, &layer), 12.0)
	layer.paint.line_gap_width = mln_style.Evaluated_Per_Feature(f32){}
	testing.expect_value(t, line_bucket_query_radius(&bucket, &layer), 8.5)

	append(
		&bucket.paint_property_binders.layers,
		mln_engine.Layer_Binders_Layer(Line_Binders){strings.clone("line"), line_binders_type.new(&layer.paint, 10.0)},
	)
	binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, "line")
	binders.line_width.statistics = {
		min = 2.0,
		max = 8.0,
	}
	binders.line_gap_width.statistics = {
		min = 1.0,
		max = 5.0,
	}
	testing.expect_value(t, line_bucket_query_radius(&bucket, &layer), 18.5)
}

// The dash array of a line whose property "dashes" picks it.
dasharray_by_feature :: proc(t: ^testing.T) -> mln_style.Evaluated([dynamic]f32) {
	json, json_err := serde_json.from_str(`["case", ["get", "dashes"], ["literal", [2, 1]], ["literal", [4, 3]]]`)
	defer serde_json.value_destroy(&json)
	testing.expect(t, json_err == nil)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json)
	expr, ok := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	if !ok {
		testing.fail_now(t, mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator))
	}
	return mln_style.Evaluated_Per_Feature([dynamic]f32) {
		expression = mln_style.property_expression_make([dynamic]f32, expr),
		default = slice.clone_to_dynamic([]f32{1.0, 1.0}),
	}
}

// The bytes of `bucket`. Free them with `delete`.
bucket_bytes :: proc(t: ^testing.T, bucket: ^Line_Bucket) -> []u8 {
	w := mln_wire.writer_make()
	line_bucket_write(bucket, &w)
	bytes_, err := mln_wire.writer_finish(w)
	testing.expect(t, err == nil)
	return bytes_[:]
}

// `Line_Bucket`'s hand-written write, read, clone and destroy, and its
// `Dash_Array_Binder`'s, over a bucket of two raised and clipped lines whose dash
// arrays differ. The bytes cut anywhere don't read back, and leak nothing.
@(test)
port__layers__line__bucket__a_bucket_reads_back_as_it_was_written :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := mln_style.Line_Paint_Properties(.Possibly_Evaluated) {
		line_dasharray = dasharray_by_feature(t),
	}
	defer mln_style.line_paint_properties_destroy(&paint)
	layers := make([dynamic]mln_engine.Layer_Binders_Layer(Line_Binders))
	append(
		&layers,
		mln_engine.Layer_Binders_Layer(Line_Binders){strings.clone("line"), line_binders_type.new(&paint, 10.0)},
	)
	bucket := line_bucket_make(
		mln_style.Line_Layout_Properties(.Possibly_Evaluated){line_cap = mln_style.Line_Cap_Type.Round},
		mln_engine.Layer_Binders(Line_Binders){layers = layers, destroy_p = line_binders_type.destroy},
		mln_engine.overscaled_tile_id_make(12, 0, mln_style.canonical_tile_id_make(10, 0, 0)),
		mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		true,
	)
	defer line_bucket_destroy(&bucket)
	canonical := mln_style.canonical_tile_id_make(0, 0, 0)
	world: mln_style.World_Mapping
	positions: mln_engine.Image_Positions
	null: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	for dashes, index in ([]bool{true, false}) {
		feature := short_line()
		defer test_feature_destroy(&feature)
		heights_err := mln_style.tile_feature_geometry_collection_set_heights(
			&feature.geometry,
			{mode = .Ground, meters = slice.clone_to_dynamic([]f32{5.0, 5.0})},
		)
		testing.expect(t, heights_err == nil)
		insert_double(&feature, "mapbox_clip_start", f64(index) / 2.0)
		insert_double(&feature, "mapbox_clip_end", f64(index + 1) / 2.0)
		mln_style.sorted_map_insert(&feature.properties, strings.clone("dashes", feature.properties.allocator), dashes)
		add_feature(&bucket, &feature)
		length, has_row := line_bucket_finish_feature(&bucket)
		testing.expect(t, has_row, "a row for the feature")
		mln_engine.layer_binders_populate(
			&bucket.paint_property_binders,
			&line_binders_type,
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
	testing.expect_value(t, bucket.overscaling, 4)
	testing.expect_value(t, bucket.max_clip_length, 100.0)
	testing.expect_value(t, line_bucket_type.height_range(&bucket), mln_style.Range(f32){min = 0.0, max = 5.0})
	testing.expect_value(t, mln_engine.geometry_list_len(&map_mesh(&bucket).positions), line_mesh_len(&bucket.mesh))

	// The row of each feature holds its round pattern, one below the other
	// under the atlas's solid row.
	binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, "line")
	base := &binders.line_dasharray.paint_property_binder_base
	buffer := &binders.interleaved_vertex_buffer
	testing.expect_value(t, mln_engine.paint_property_binder_base_binder_vertex_count(base, buffer), 2)
	format, offset, bound := mln_engine.paint_property_binder_base_attribute(base, buffer, 0)
	testing.expect(t, bound && format == .Float4 && offset == 0)
	testing.expect_value(t, buffer.stride, 16)
	values := slice.reinterpret([]f32, mln_engine.geometry_list_data(&buffer.shared_vertex_vector))
	testing.expect_value(t, len(values), 8)
	testing.expect(t, slice.equal(values[:4], []f32{8.0, 14.0, 3.0, 0.0}))
	testing.expect(t, slice.equal(values[len(values) - 4:], []f32{23.0, 14.0, 7.0, 0.0}))

	written := bucket_bytes(t, &bucket)
	defer delete(written, context.allocator)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = written,
		context_ = parts[:],
	}
	read, ok := line_bucket_read(&r)
	defer line_bucket_destroy(&read)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, len(r.bytes), 0)
	written_again := bucket_bytes(t, &read)
	defer delete(written_again, context.allocator)
	testing.expect(t, slice.equal(written, written_again), "a bucket that was read")

	clone := line_bucket_clone(&bucket)
	defer line_bucket_destroy(&clone)
	of_clone := bucket_bytes(t, &clone)
	defer delete(of_clone, context.allocator)
	testing.expect(t, slice.equal(written, of_clone), "a clone")
	atlas := dash_array_binder_atlas(&binders.line_dasharray)
	cloned := mln_engine.layer_binders_get(&clone.paint_property_binders, "line")
	testing.expect(t, dash_atlas_equal(atlas, dash_array_binder_atlas(&cloned.line_dasharray)))

	// Every length near either end, and some between.
	for length := 0; length < len(written); {
		cut := mln_wire.Reader {
			bytes    = written[:length],
			context_ = parts[:],
		}
		partial, partial_ok := line_bucket_read(&cut)
		defer line_bucket_destroy(&partial)
		testing.expectf(t, !partial_ok, "%d of %d bytes", length, len(written))
		length += 1 if length < 1000 || len(written) - length < 1000 else 997
	}
}

// The mesh of a bucket whose lines lie in the map plane. Borrowed: valid while
// the bucket is.
map_mesh :: proc(bucket: ^Line_Bucket) -> ^Line_Mesh_Map {
	mesh, _ := &bucket.mesh.(Line_Mesh_Map)
	return mesh
}

// The raised lines of a viewport-aligned layout share the heights of a corner,
// which the bucket keeps where the ground can move and derives where it can't.
@(test)
port__layers__line__bucket__a_bucket_facing_the_viewport_derives_heights_and_reads_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := empty_line_bucket()
	bucket.layout.line_pitch_alignment = mln_style.Alignment_Type.Viewport
	defer line_bucket_destroy(&bucket)
	line := collection({{{10, 20}, {30, 40}, {50, 40}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&line)
	heights_err := mln_style.tile_feature_geometry_collection_set_heights(
		&line,
		{mode = .Absolute, meters = slice.clone_to_dynamic([]f32{10.0, 20.0, 5.0})},
	)
	testing.expect(t, heights_err == nil)
	feature := test_feature_make(.Line_String, &line)
	defer test_feature_destroy(&feature)
	add_feature(&bucket, &feature)
	mesh, viewport := &bucket.mesh.(Line_Mesh_Viewport)
	if !testing.expect(t, viewport) {
		return
	}
	corners := mln_engine.geometry_list_data(&mesh.corners)
	if !testing.expect_value(t, len(corners), 3) {
		return
	}
	testing.expect_value(t, int(corners[2].end), line_mesh_len(&bucket.mesh))
	heights := viewport_heights(corners, nil)
	defer delete(heights)
	testing.expect_value(t, len(heights), line_mesh_len(&bucket.mesh))
	testing.expect_value(t, heights[0].meters, [3]f32{10.0, 10.0, 20.0})
	testing.expect_value(t, heights[corners[1].end - 1].meters, [3]f32{10.0, 20.0, 5.0})
	testing.expect_value(t, heights[len(heights) - 1].meters, [3]f32{20.0, 5.0, 5.0})

	written := bucket_bytes(t, &bucket)
	defer delete(written, context.allocator)
	r := mln_wire.Reader {
		bytes = written,
	}
	read, ok := line_bucket_read(&r)
	defer line_bucket_destroy(&read)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, len(r.bytes), 0)
	written_again := bucket_bytes(t, &read)
	defer delete(written_again, context.allocator)
	testing.expect(t, slice.equal(written, written_again), "a bucket that was read")
	clone := line_bucket_clone(&bucket)
	defer line_bucket_destroy(&clone)
	of_clone := bucket_bytes(t, &clone)
	defer delete(of_clone, context.allocator)
	testing.expect(t, slice.equal(written, of_clone), "a clone")

	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, bucket: ^Line_Bucket) {
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			up := mln_engine.upload_geometry(&geometry, res)
			line_bucket_upload(bucket, &up)
			mesh, _ := &bucket.mesh.(Line_Mesh_Viewport)
			testing.expect(t, mln_engine.geometry_list_is_moved(&mesh.corners))
			heights, derived := mln_engine.derived_vertices(&geometry, &mesh.corners)
			defer mln_engine.vertex_buffer_destroy(&heights)
			testing.expect(t, derived)
		}, &bucket)
}

// Whether the images, next rows and entries are equal.
dash_atlas_equal :: proc(a, b: ^Dash_Atlas) -> bool {
	if !mln_style.bitmap_image_equal(&a.image, &b.image) ||
	   a.next_row != b.next_row ||
	   len(a.entries) != len(b.entries) {
		return false
	}
	for x, i in a.entries {
		y := b.entries[i]
		if !slice.equal(x.dash_bits[:], y.dash_bits[:]) || x.cap != y.cap || x.entry != y.entry {
			return false
		}
	}
	return true
}
