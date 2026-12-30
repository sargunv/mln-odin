#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
// feature: bench
@(require) import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// A fill bucket whose `fill-color` is the data-driven expression
// `fill_color`, JSON text, with one triangle of a feature whose `c` is "red".
// Free it with `fill_bucket_destroy`.
data_driven_fill_bucket :: proc(t: ^testing.T, fill_color: string, loc := #caller_location) -> Fill_Bucket {
	text := strings.concatenate(
		{`{"type": "fill", "id": "fill", "source": "s", "paint": {"fill-color": `, fill_color, `}}`},
		context.temp_allocator,
	)
	json_, json_err := serde_json.from_str(text)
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
	style := mln_style.layer_style_recover_ref(mln_style.Fill, layer.style)
	if style == nil {
		testing.fail_now(t, "a fill layer", loc)
	}
	expression := mln_style.property_value_as_expression(&style.paint.fill_color.value)
	if expression == nil {
		testing.fail_now(t, "an expression", loc)
	}
	evaluated := mln_style.Fill_Paint_Properties(.Possibly_Evaluated) {
		fill_color = mln_style.Evaluated_Per_Feature(mln_style.Color) {
			expression = mln_style.property_expression_clone(expression),
			default = mln_style.FILL_PAINT_PROPERTIES_DEFAULT_FILL_COLOR,
		},
	}
	layer_type := mln_engine.registry_layer_type(registry_, "fill")
	if layer_type == nil {
		testing.fail_now(t, "the fill layer type", loc)
	}
	properties := mln_engine.evaluated_layer_with_paint(
		mln_style.layer_style_recover(mln_style.Fill, layer.style),
		evaluated,
		layer_type,
	)
	defer support.arc_release(properties)
	bucket := fill_bucket_make(
		mln_engine.layer_binders_make(
			&fill_binders_type,
			[]^mln_engine.Evaluated_Layer(mln_style.Fill){properties},
			5.0,
		),
		mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		false,
		true,
		0.0,
	)

	polygon := collection({{{0, 0}, {0, 1}, {1, 1}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
	feature := test_feature_make(.Polygon, &polygon)
	defer test_feature_destroy(&feature)
	mln_style.sorted_map_insert(
		&feature.properties,
		strings.clone("c", feature.properties.allocator),
		strings.clone("red", feature.properties.allocator),
	)
	canonical := mln_style.canonical_tile_id_make(0, 0, 0)
	tessellator := tessellator_default()
	defer tessellator_destroy(&tessellator)
	length, has_row := fill_bucket_add_geometry(&bucket, &polygon, canonical, &tessellator)
	testing.expect(t, has_row, "a row for the feature", loc = loc)
	fill_bucket_finish(&bucket)
	positions: mln_engine.Image_Positions
	world: mln_style.World_Mapping
	null: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	mln_engine.layer_binders_populate(
		&bucket.paint_property_binders,
		&fill_binders_type,
		mln_engine.Populate_Context {
			feature = &feature.geometry_tile_feature,
			length = length,
			index = 0,
			pattern_positions = &positions,
			pattern_dependencies = nil,
			canonical = &canonical,
			world = &world,
			formatted_section = &null,
		},
		nil,
	)
	return bucket
}

// A bucket without layers, subdivision and rounded corners. Free it with
// `fill_bucket_destroy`.
empty_fill_bucket :: proc(needs_outlines: bool) -> Fill_Bucket {
	return fill_bucket_make(
		mln_engine.layer_binders_default(Fill_Binders, fill_binders_type.destroy),
		mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		false,
		needs_outlines,
		0.0,
	)
}

// Uploads `bucket`, keeping its geometry in `geometry`, through `res`.
upload :: proc(bucket: ^Fill_Bucket, geometry: ^mln_engine.Bucket_Geometry, res: ^mln_engine.Resources) {
	up := mln_engine.upload_geometry(geometry, res)
	fill_bucket_upload(bucket, &up)
}

@(test)
layers__fill__bucket__tests__a_fill_bucket_frees_its_cpu_geometry_once_uploaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captures :: struct {
		bucket:       Fill_Bucket,
		vertex_count: int,
		index_count:  int,
	}
	captures := Captures {
		bucket = data_driven_fill_bucket(t, `["to-color", ["get", "c"]]`),
	}
	defer fill_bucket_destroy(&captures.bucket)
	captures.vertex_count = mln_engine.geometry_list_len(&captures.bucket.row_vertices)
	captures.index_count = mln_engine.geometry_list_len(&captures.bucket.triangles)
	testing.expect(t, captures.vertex_count > 0 && captures.index_count > 0)

	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources, captures: ^Captures) {
			bucket := &captures.bucket
			// The bucket's upload moves its data to the context's stores, freeing
			// the CPU vectors on the bucket while preserving counts.
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			upload(bucket, &geometry, res)
			vertices, vertices_moved := mln_engine.bucket_vertices(&geometry, &bucket.row_vertices)
			if !testing.expect(t, vertices_moved, "moved") {
				return
			}
			defer mln_engine.vertex_buffer_destroy(&vertices)
			testing.expect(
				t,
				mln_engine.geometry_list_is_moved(&bucket.row_vertices) &&
				len(mln_engine.geometry_list_data(&bucket.row_vertices)) == 0,
			)
			testing.expect_value(t, mln_engine.geometry_list_len(&bucket.row_vertices), captures.vertex_count)
			testing.expect_value(t, vertices.count, captures.vertex_count)

			triangles, triangles_moved := mln_engine.bucket_indexes(&geometry, &bucket.triangles)
			if !testing.expect(t, triangles_moved, "moved") {
				return
			}
			defer mln_engine.store_shared_destroy(&triangles)
			testing.expect(
				t,
				mln_engine.geometry_list_is_moved(&bucket.triangles) &&
				len(mln_engine.geometry_list_data(&bucket.triangles)) == 0,
			)
			testing.expect_value(t, mln_engine.geometry_list_len(&bucket.triangles), captures.index_count)

			// A second draw over the same bucket shares the stored handles without
			// reading the freed bucket vectors.
			vertices_again, vertices_again_ok := mln_engine.bucket_vertices(&geometry, &bucket.row_vertices)
			defer mln_engine.vertex_buffer_destroy(&vertices_again)
			testing.expect(t, vertices_again_ok && mln_engine.vertex_buffer_equal(&vertices_again, &vertices))
			triangles_again, triangles_again_ok := mln_engine.bucket_indexes(&geometry, &bucket.triangles)
			defer mln_engine.store_shared_destroy(&triangles_again)
			testing.expect(t, triangles_again_ok && mln_engine.store_shared_equal(&triangles_again, &triangles))

			// Data-driven paint values are freed too when nothing can rewrite them.
			binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, "fill")
			if !testing.expect(t, binders != nil) {
				return
			}
			testing.expect(t, !fill_binders_type.depends_on_feature_state(binders))
			buffer := &binders.interleaved_vertex_buffer
			rows, rows_moved := mln_engine.feature_rows_upload(res, &geometry, buffer, false)
			if !testing.expect(t, rows_moved, "moved") {
				return
			}
			defer mln_engine.feature_rows_destroy(&rows)
			testing.expect_value(t, mln_engine.geometry_list_len(&buffer.shared_vertex_vector), 16)
			testing.expect(
				t,
				mln_engine.geometry_list_is_moved(&buffer.shared_vertex_vector) &&
				len(mln_engine.geometry_list_data(&buffer.shared_vertex_vector)) == 0,
			)
		},
		&captures,
	)
}

// A fill bucket's upload frees its outline indices from the bucket, and
// stores the kind that the context's outlines draw: line indexes, or the
// derived ends of instanced/pulled quads.
@(test)
layers__fill__bucket__tests__a_fill_bucket_frees_its_outlines_and_stores_the_kind_it_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captures :: struct {
		bucket:   Fill_Bucket,
		segments: int,
	}
	captures := Captures {
		bucket = data_driven_fill_bucket(t, `["to-color", ["get", "c"]]`),
	}
	defer fill_bucket_destroy(&captures.bucket)
	testing.expect(t, len(mln_engine.geometry_list_data(&captures.bucket.basic_lines)) != 0)
	captures.segments = len(captures.bucket.basic_line_segments)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, captures: ^Captures) {
			bucket := &captures.bucket
			quads := draws_outline_quads(&res.context_.caps)
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			upload(bucket, &geometry, res)
			testing.expect(t, len(mln_engine.geometry_list_data(&bucket.basic_lines)) == 0)
			testing.expect_value(t, len(bucket.basic_line_segments), captures.segments)
			if quads {
				ends, derived := mln_engine.derived_vertices(&geometry, &bucket.row_vertices)
				defer mln_engine.vertex_buffer_destroy(&ends)
				testing.expect(t, derived)
			} else {
				lines, moved := mln_engine.bucket_indexes(&geometry, &bucket.basic_lines)
				defer mln_engine.store_shared_destroy(&lines)
				testing.expect(t, moved)
			}
		}, &captures)
}

@(test)
layers__fill__bucket__tests__a_fill_bucket_without_outlines_builds_no_outline_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := empty_fill_bucket(needs_outlines = false)
	defer fill_bucket_destroy(&bucket)
	polygon := collection({{{0, 0}, {0, 100}, {100, 100}, {0, 0}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
	tessellator := tessellator_default()
	defer tessellator_destroy(&tessellator)
	_, _ = fill_bucket_add_geometry(&bucket, &polygon, mln_style.canonical_tile_id_make(0, 0, 0), &tessellator)
	testing.expect(t, fill_bucket_has_data(&bucket))
	testing.expect(t, mln_engine.geometry_list_is_empty(&bucket.basic_lines))
	testing.expect_value(t, len(bucket.basic_line_segments), 0)
}

@(test)
layers__fill__bucket__tests__a_fill_bucket_keeps_the_paint_data_that_feature_state_rewrites :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := data_driven_fill_bucket(
		t,
		`["to-color", ["case", ["boolean", ["feature-state", "hover"], false], "red", "blue"]]`,
	)
	defer fill_bucket_destroy(&bucket)

	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, bucket: ^Fill_Bucket) {
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			upload(bucket, &geometry, res)
			binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, "fill")
			if !testing.expect(t, binders != nil) {
				return
			}
			testing.expect(t, fill_binders_type.depends_on_feature_state(binders))
			buffer := &binders.interleaved_vertex_buffer
			rows, copied := mln_engine.feature_rows_upload(res, &geometry, buffer, true)
			if !testing.expect(t, copied, "a copy") {
				return
			}
			defer mln_engine.feature_rows_destroy(&rows)
			testing.expect(t, !mln_engine.geometry_list_is_moved(&buffer.shared_vertex_vector))
			testing.expect_value(t, len(mln_engine.geometry_list_data(&buffer.shared_vertex_vector)), 16)
		}, &bucket)
}

// The lines that the copies of a `Warnings` share.
Warnings_Shared :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	lines:     [dynamic]string, // guarded by mutex. Owned, each.
}

// Collects the warnings logged while it is the default subscriber, each as
// its message and then its fields.
Warnings :: struct {
	shared: ^Warnings_Shared, // Strong.
}

warnings_default :: proc() -> Warnings {
	lines := Warnings_Shared {
		lines = make([dynamic]string),
	}
	return {support.arc_create(lines, proc(self: ^Warnings_Shared) {
			for line in self.lines {
				delete(line, self.lines.allocator)
			}
			delete(self.lines)
		})}
}

warnings_clone :: proc(self: ^Warnings) -> Warnings {
	return {support.arc_clone(self.shared)}
}

warnings_destroy :: proc(self: ^Warnings) {
	support.arc_release(self.shared)
	self^ = {}
}

// The subscriber's `event`; `data` is the `^Warnings`.
warnings_on_event :: proc(data: rawptr, event: ^support.Event) {
	self := (^Warnings)(data).shared
	if event.level == .Warn {
		line := strings.builder_make(self.lines.allocator)
		support.event_write_line(&line, event^)
		sync.guard(&self.mutex)
		append(&self.lines, strings.to_string(line))
	}
}

@(test)
layers__fill__bucket__tests__a_bucket_warns_once_for_each_layer_that_mixes_sdf_and_rgba_patterns :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	warnings := warnings_default()
	defer warnings_destroy(&warnings)
	{
		layer := warnings_clone(&warnings)
		defer warnings_destroy(&layer)
		subscriber := support.Subscriber {
			enabled = proc(data: rawptr, level: support.Level, target: string) -> bool {return true},
			event = warnings_on_event,
			data = &layer,
			text_logger = context.logger,
		}
		context.logger = support.subscriber_logger(&subscriber)

		first := empty_fill_bucket(needs_outlines = true)
		defer fill_bucket_destroy(&first)
		fill_bucket_record_sdf_pattern(&first, "sdf", true)
		fill_bucket_record_sdf_pattern(&first, "rgba", false)
		testing.expect(t, fill_bucket_is_sdf_pattern(&first, "sdf"))
		testing.expect(t, !fill_bucket_is_sdf_pattern(&first, "rgba"))
		testing.expect(t, !fill_bucket_is_sdf_pattern(&first, "missing"))

		fill_bucket_record_sdf_pattern(&first, "mixed", true)
		fill_bucket_record_sdf_pattern(&first, "mixed", false)
		fill_bucket_record_sdf_pattern(&first, "mixed", false)
		second := empty_fill_bucket(needs_outlines = true)
		defer fill_bucket_destroy(&second)
		fill_bucket_record_sdf_pattern(&second, "mixed", true)
		fill_bucket_record_sdf_pattern(&second, "mixed", false)
	}
	mixed :: "Cannot mix SDF and non-SDF fill patterns in a layer layer_id=mixed"
	if sync.guard(&warnings.shared.mutex) {
		lines := warnings.shared.lines[:]
		testing.expectf(t, slice.equal(lines, []string{mixed, mixed}), "%v", lines)
	}
}

when mln_engine.FEATURE_BENCH {
	// Three triangles from (100, 0), (200, 0) and (300, 0), with a `rank` and a
	// `pattern` each. Free them with `mln_engine.tile_tile_data_destroy`.
	ranked_triangles :: proc() -> mln_engine.Tile_Tile_Data {
		Ranked :: struct {
			rank:    f64,
			pattern: string,
		}
		features := make([dynamic]mln_engine.Geo_Json_Feature)
		for ranked, i in ([]Ranked{{2.0, "sdf"}, {0.0, ""}, {1.0, "sdf"}}) {
			properties := mln_style.value_object_make(context.allocator)
			allocator := properties.allocator
			mln_style.sorted_map_insert(
				&properties,
				strings.clone("rank", allocator),
				mln_style.Feature_Value(ranked.rank),
			)
			mln_style.sorted_map_insert(
				&properties,
				strings.clone("pattern", allocator),
				mln_style.Feature_Value(strings.clone(ranked.pattern, allocator)),
			)
			x := (i16(i) + 1) * 100
			append(
				&features,
				mln_engine.Geo_Json_Feature {
					geometry = geo_types.polygon_make(
						geo_types.line_string_from_iter([][2]i16{{x, 0}, {x + 50, 0}, {x, 50}}),
						make([dynamic]geo_types.Line_String(i16)),
					),
					properties = mln_style.shared_property_map_create(properties),
					id = mln_style.Identifier_Null{},
					destroy_p = mln_style.shared_property_map_release,
				},
			)
		}
		return mln_engine.shared_geo_json_features_create(features)
	}

	// A fill with a sort key and a pattern that differs by feature, and a line with
	// one pattern, lay out in the order of the key, with the patterns the style has:
	// `sdf`, an SDF image.
	@(test)
	port__layers__pattern_layout__lays_out_by_sort_key_with_its_patterns :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		registry_ := registry()
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(
			registry_.style,
			`{
				"version": 8,
				"sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
				"layers": [
					{
						"id": "fill", "type": "fill", "source": "source",
						"layout": {"fill-sort-key": ["number", ["get", "rank"]]},
						"paint": {"fill-pattern": ["image", ["get", "pattern"]]}
					},
					{
						"id": "line", "type": "line", "source": "source",
						"layout": {"line-sort-key": ["-", ["get", "rank"]]},
						"paint": {"line-pattern": "sdf"}
					}
				]
			}`,
		)
		if err != nil {
			testing.fail_now(t, err.message)
		}
		defer mln_style.style_destroy(&style)
		image, image_err := mln_style.style_image_make(
			strings.clone("sdf"),
			mln_style.bitmap_image_make(mln_style.Premultiplied, {8, 8}),
			1.0,
			true,
			make(mln_style.Image_Stretches),
			make(mln_style.Image_Stretches),
			nil,
			nil,
			nil,
		)
		if image_err != nil {
			testing.fail_now(t, image_err.message)
		}
		edit := mln_style.Edit(support.arc_create(image, mln_style.style_image_destroy))
		if edit_err := mln_style.style_apply(&style, edit); edit_err != nil {
			testing.fail_now(t, edit_err.message)
		}

		data := ranked_triangles()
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
		if layout_err != nil {
			testing.fail_now(t, layout_err.message)
		}
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
		if run_err != nil {
			testing.fail_now(t, run_err.message)
		}
		defer mln_engine.laid_out_destroy(&laid_out)

		// The order the features' vertices are in, by the hundreds of their x.
		order := make([dynamic]int, context.temp_allocator)
		fill := mln_engine.laid_out_bucket(&laid_out, Fill_Bucket, "fill")
		if !testing.expect(t, fill != nil, "a fill bucket") {
			return
		}
		for vertex in mln_engine.geometry_list_data(&fill.row_vertices) {
			append(&order, int(vertex.pos.x / 100))
		}
		testing.expectf(t, slice.equal(slice.unique(order[:]), []int{2, 3, 1}), "%v", order)
		testing.expect(t, fill.needs_outlines && !fill.rounds_corners)
		testing.expect(t, fill_bucket_is_sdf_pattern(fill, "fill"))

		clear(&order)
		line := mln_engine.laid_out_bucket(&laid_out, Line_Bucket, "line")
		if !testing.expect(t, line != nil, "a line bucket") {
			return
		}
		mesh, is_map := &line.mesh.(Line_Mesh_Map)
		if !testing.expect(t, is_map, "a flat line") {
			return
		}
		for vertex in mln_engine.geometry_list_data(&mesh.vertices) {
			append(&order, int(vertex.a1.x / 2 / 100))
		}
		testing.expectf(t, slice.equal(slice.unique(order[:]), []int{1, 3, 2}), "%v", order)
	}
}

// A feature's copy owns its patterns.
@(test)
port__layers__pattern_layout__a_feature_clones_its_patterns :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := Pattern_Feature {
		i        = 3,
		sort_key = 1.5,
		patterns = make(mln_engine.Pattern_Layer_Map),
	}
	feature.patterns[strings.clone("layer")] = {
		min = strings.clone("a"),
		mid = strings.clone("b"),
		max = strings.clone("c"),
	}
	clone := pattern_feature_clone(&feature)
	defer pattern_feature_destroy(&clone)
	pattern_feature_destroy(&feature)
	testing.expect_value(t, clone.i, 3)
	testing.expect_value(t, clone.sort_key, 1.5)
	patterns := &clone.patterns
	testing.expect_value(t, len(patterns), 1)
	testing.expect_value(t, patterns["layer"], mln_engine.Pattern_Dependency{"a", "b", "c"})
}

// What crosses the wire arrives, a copy shares no memory with its original, and
// truncated bytes read as nothing.
@(test)
port__layers__fill__bucket__crosses_the_wire_and_clones :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_same :: proc(t: ^testing.T, got, want: ^Fill_Bucket) {
		data :: mln_engine.geometry_list_data
		testing.expect(t, slice.equal(data(&got.basic_lines), data(&want.basic_lines)))
		testing.expect(t, slice.equal(got.basic_line_segments[:], want.basic_line_segments[:]))
		testing.expect(t, slice.equal(data(&got.vertices), data(&want.vertices)))
		testing.expect(t, slice.equal(data(&got.triangles), data(&want.triangles)))
		testing.expect(t, slice.equal(got.triangle_segments[:], want.triangle_segments[:]))
		testing.expect_value(t, got.subdivision_granularity, want.subdivision_granularity)
		testing.expect_value(t, got.rounds_corners, want.rounds_corners)
		testing.expect_value(t, got.needs_outlines, want.needs_outlines)
		testing.expect_value(t, got.units_per_meter, want.units_per_meter)
		testing.expect(t, slice.equal(data(&got.arcs), data(&want.arcs)))
		testing.expect(t, mln_engine.layer_binders_get(&got.paint_property_binders, "fill") != nil)
		testing.expect_value(t, len(got.sdf_patterns), len(want.sdf_patterns))
		for layer_id, sdf in want.sdf_patterns {
			testing.expect_value(t, got.sdf_patterns[layer_id], sdf)
		}
		testing.expect_value(t, len(got.mixed_sdf_pattern_layers), len(want.mixed_sdf_pattern_layers))
		for layer_id in want.mixed_sdf_pattern_layers {
			testing.expect(t, layer_id in got.mixed_sdf_pattern_layers, layer_id)
		}
	}
	written :: proc(t: ^testing.T, bucket: ^Fill_Bucket) -> []u8 {
		w := mln_wire.writer_make()
		fill_bucket_type.write(bucket, &w)
		bytes_, err := mln_wire.writer_finish(w)
		testing.expect_value(t, err, nil)
		return bytes_[:]
	}

	binders := mln_engine.layer_binders_default(Fill_Binders, fill_binders_type.destroy)
	append(
		&binders.layers,
		mln_engine.Layer_Binders_Layer(Fill_Binders) {
			strings.clone("fill"),
			{interleaved_vertex_buffer = mln_engine.interleaved_vertex_buffer_default()},
		},
	)
	granularity := mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE
	granularity.fill.min_granularity = 2
	bucket := fill_bucket_make(binders, granularity, true, true, 12.5)
	defer fill_bucket_destroy(&bucket)
	append(mln_engine.geometry_list_values(&bucket.basic_lines), 0, 1)
	append(&bucket.basic_line_segments, Segment_Base{vertex_length = 2, index_length = 2})
	append(mln_engine.geometry_list_values(&bucket.vertices), Fill_Layout_Vertex{{1, -2}}, Fill_Layout_Vertex{{3, 4}})
	append(mln_engine.geometry_list_values(&bucket.triangles), 0, 1, 1)
	append(&bucket.triangle_segments, Segment_Base{vertex_length = 2, index_length = 3})
	append(mln_engine.geometry_list_values(&bucket.arcs), Fill_Arc_Vertex{{1, 2, 3, 4}}, Fill_Arc_Vertex{})

	bytes_ := written(t, &bucket)
	defer delete(bytes_, context.allocator)
	for end in 0 ..< len(bytes_) {
		truncated := mln_wire.Reader {
			bytes = bytes_[:end],
		}
		_, truncated_ok := fill_bucket_type.read(&truncated)
		testing.expectf(t, !truncated_ok, "%d bytes read as a bucket", end)
	}

	fill_bucket_record_sdf_pattern(&bucket, "fill", true)
	fill_bucket_record_sdf_pattern(&bucket, "other", false)
	bucket.mixed_sdf_pattern_layers[strings.clone("fill")] = {}
	clone := fill_bucket_type.clone(&bucket)
	defer fill_bucket_type.destroy(&clone)
	expect_same(t, &clone, &bucket)
	testing.expect_value(t, clone.vertices.key, bucket.vertices.key)

	with_patterns := written(t, &bucket)
	defer delete(with_patterns, context.allocator)
	reader := mln_wire.Reader {
		bytes = with_patterns,
	}
	read, ok := fill_bucket_type.read(&reader)
	defer fill_bucket_type.destroy(&read)
	testing.expect(t, ok)
	expect_same(t, &read, &bucket)
}
