#+test
#+private file
package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

Dummy_Transform :: struct {
	using arc:           support.Arc,
	feature_transformer: Feature_Transformer,
	name:                string, // A constant.
}

@(rodata)
dummy_transform_vtable := Feature_Transformer_VTable {
	name      = dummy_transform_name,
	plan      = dummy_transform_plan,
	transform = dummy_transform_transform,
}

dummy_transform_name :: proc(self: ^Feature_Transformer) -> string {
	return container_of(self, Dummy_Transform, "feature_transformer").name
}

dummy_transform_plan :: proc(self: ^Feature_Transformer, _: ^mln_style.Style, _: ^Transform_Planner) {}

dummy_transform_transform :: proc(
	self: ^Feature_Transformer,
	_: ^Transform_Context,
	_: ^Transform_Edits,
) -> mln_style.Error {
	return nil
}

@(test)
layer__feature_transform__tests__xy_replacements_inherit_the_layer_height_mode_in_any_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	line := []mln_style.Geometry_Coordinate{{10, 20}, {30, 40}}
	for mode in ([]mln_style.Height_Mode{.Absolute, .Ground}) {
		features: [dynamic]Geo_Json_Feature
		heights: [dynamic]mln_style.Heights
		for _ in 0 ..< 2 {
			feature := geo_json_feature_default()
			feature.geometry = geo_types.Geometry(i16)(geo_types.line_string_from_iter([][2]i16{{1, 2}, {3, 4}}))
			append(&features, feature)
			append(&heights, mln_style.Heights{mode = mode, meters = slice.clone_to_dynamic([]f32{2, 3})})
		}
		data := Tile_Tile_Data(
			support.arc_create(
				Feature_Parts{features = shared_geo_json_features_create(features), heights = heights},
				feature_parts_destroy,
			),
		)
		defer tile_tile_data_destroy(&data)
		for replaced in ([][]int{{0}, {1}, {0, 1}}) {
			layer, found, layer_err := tile_tile_data_layer(&data, "")
			if !testing.expect(t, found && layer_err == nil) {
				return
			}
			edits := transform_edits_make(&layer)
			for i in replaced {
				geometry := mln_style.tile_feature_geometry_collection_make()
				append(&geometry.rings, slice.clone_to_dynamic(line))
				testing.expect(t, transform_edits_replace_geometry(&edits, i, .Line_String, geometry) == nil)
			}
			edited := tile_layer_with_edits(
				layer,
				support.arc_create(transformed_features_from_edits(edits.edits), transformed_features_destroy),
			)
			defer tile_layer_destroy(&edited)
			for i in 0 ..< 2 {
				feature, feature_err := tile_layer_feature(&edited, i)
				defer tile_data_feature_destroy(&feature)
				testing.expect(t, feature_err == nil)
				geometry, geometry_err := tile_data_feature_geometry(&feature)
				if !testing.expect(t, geometry_err == nil && geometry.heights != nil) {
					return
				}
				testing.expect_value(t, geometry.heights.mode, mode)
				if slice.contains(replaced, i) {
					testing.expect(t, slice.equal(geometry.rings[0][:], line))
					testing.expect(t, slice.equal(geometry.heights.meters[:], []f32{0, 0}))
				} else {
					testing.expect(t, slice.equal(geometry.heights.meters[:], []f32{2, 3}))
				}
			}
		}
	}
}

// Heights that a transform gives must be of the layer's mode, and a layer
// without heights takes none.
@(test)
port__layer__feature_transform__a_replacement_with_another_height_mode_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	for mode in ([]Maybe(mln_style.Height_Mode){nil, .Absolute}) {
		edits := Transform_Edits {
			feature_count = 1,
			height_mode   = mode,
			edits         = make([dynamic]Transformed_Features_Edit),
		}
		defer transform_edits_destroy(&edits)
		geometry := mln_style.tile_feature_geometry_collection_make()
		append(&geometry.rings, slice.clone_to_dynamic([]mln_style.Geometry_Coordinate{{0, 0}, {1, 1}}))
		heights_err := mln_style.tile_feature_geometry_collection_set_heights(
			&geometry,
			{mode = .Ground, meters = slice.clone_to_dynamic([]f32{1, 2})},
		)
		testing.expect(t, heights_err == nil)
		err := transform_edits_replace_geometry(&edits, 0, .Line_String, geometry)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.message, "a feature transform cannot change the layer's height mode")
		}
		testing.expect_value(t, len(edits.edits), 0)
	}
}

@(test)
layer__feature_transform__tests__transformed_features_and_source_transforms_round_trip_over_wire :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)

	ring := slice.clone_to_dynamic([]mln_style.Geometry_Coordinate{{0, 0}, {100, 0}, {100, 100}, {0, 0}})
	rings := mln_style.Tile_Feature_Geometry_Collection {
		rings = slice.clone_to_dynamic([]mln_style.Geometry_Coordinates{ring}),
	}
	heights_err := mln_style.tile_feature_geometry_collection_set_heights(
		&rings,
		{mode = .Ground, meters = slice.clone_to_dynamic([]f32{1, 2, 3, 1})},
	)
	testing.expect(t, heights_err == nil)
	edits := transformed_features_from_edits(
		slice.clone_to_dynamic(
		[]Transformed_Features_Edit {
			{5, Feature_Edit_Dropped{}},
			{2, Feature_Edit_Geometry{feature_type = .Polygon, rings = rings}},
			{5, Feature_Edit_Dropped{}}, // duplicate index deduplicates cleanly
		},
		),
	)
	defer transformed_features_destroy(&edits)
	w := mln_wire.writer_make()
	wire_write(&edits, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	testing.expect_value(t, write_err, nil)
	defer delete(bytes_)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	decoded, decoded_ok := wire_read(Transformed_Features, &r)
	testing.expect(t, decoded_ok)
	if !decoded_ok {
		return
	}
	defer transformed_features_destroy(&decoded)
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect(t, transformed_features_equal(&decoded, &edits))
	testing.expect(t, transformed_features_is_dropped(&decoded, 5))
	testing.expect(t, !transformed_features_is_dropped(&decoded, 2))

	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	dummy := support.arc_create(Dummy_Transform{name = "test.wire"})
	dummy.feature_transformer = {
		owner  = &dummy.arc,
		vtable = &dummy_transform_vtable,
	}
	register_err := registry_builder_add_arc_feature_transform(&builder, &dummy.feature_transformer)
	testing.expect(t, register_err == nil)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	transformer := registry_feature_transform(registry, "test.wire")
	testing.expect(t, transformer != nil)
	if transformer == nil {
		return
	}
	chain := slice.clone_to_dynamic(
		[]Attached_Transform {
			{
				transformer = transformer,
				config = support.shared_slice_create([]u8{1, 2, 3}),
				empty_aux = .Run,
				aux = Attached_Aux {
					source = Source_Key(7),
					source_layer = strings.clone("clip"),
					filter = nil,
					allocator = context.allocator,
				},
			},
		},
	)
	source_transforms := source_transforms_default()
	defer source_transforms_destroy(&source_transforms)
	mln_style.sorted_map_insert(
		&source_transforms.by_layer,
		strings.clone("buildings"),
		support.shared_slice_from_dynamic(chain, attached_transform_destroy),
	)
	append(&source_transforms.external_aux, Source_Key(7))
	append(&source_transforms.runs_on_empty_aux, Source_Key(7))
	parts := registry_parts(registry)
	wire_w := mln_wire.writer_make()
	wire_w.context_ = parts[:]
	wire_write(&source_transforms, &wire_w)
	wire_bytes, wire_err := mln_wire.writer_finish(wire_w)
	testing.expect_value(t, wire_err, nil)
	defer delete(wire_bytes)
	wire_r := mln_wire.Reader {
		bytes    = wire_bytes[:],
		context_ = parts[:],
	}
	round_tripped, round_tripped_ok := wire_read(Source_Transforms, &wire_r)
	testing.expect(t, round_tripped_ok)
	if !round_tripped_ok {
		return
	}
	defer source_transforms_destroy(&round_tripped)
	testing.expect_value(t, len(wire_r.bytes), 0)
	testing.expect(t, source_transforms_equal(&round_tripped, &source_transforms))
}

// A collection of the one ring (0, 0), (`size`, 0), (`size`, `size`), (0, 0).
// The caller owns it.
triangle :: proc(size: i16) -> mln_style.Tile_Feature_Geometry_Collection {
	ring := slice.clone_to_dynamic([]mln_style.Geometry_Coordinate{{0, 0}, {size, 0}, {size, size}, {0, 0}})
	rings := slice.clone_to_dynamic([]mln_style.Geometry_Coordinates{ring})
	return mln_style.Tile_Feature_Geometry_Collection{rings = rings}
}

// The collector owns the rings it is given on every path: the last edit of a
// feature wins and frees the one before, a geometry without rings or a type
// drops the feature, and an index out of range is refused. The port's tests run
// with leaks and bad frees as failures.
@(test)
port__layer__feature_transform__edits_own_their_rings_and_the_last_of_a_feature_wins :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := Transform_Edits {
		feature_count = 4,
		edits         = make([dynamic]Transformed_Features_Edit),
	}
	testing.expect(t, transform_edits_replace_geometry(&out, 3, .Polygon, triangle(10)) == nil)
	testing.expect(t, transform_edits_replace_geometry(&out, 0, .Polygon, triangle(20)) == nil)
	testing.expect(t, transform_edits_drop_feature(&out, 0) == nil)
	testing.expect(t, transform_edits_replace_geometry(&out, 0, .Line_String, triangle(30)) == nil)
	testing.expect(t, transform_edits_replace_geometry(&out, 1, .Polygon, {}) == nil)
	testing.expect(t, transform_edits_replace_geometry(&out, 2, .Polygon, triangle(40)) == nil)
	testing.expect(t, transform_edits_replace_geometry(&out, 2, .Unknown, triangle(50)) == nil)
	refused := [2]mln_style.Error {
		transform_edits_replace_geometry(&out, 4, .Polygon, triangle(60)),
		transform_edits_drop_feature(&out, 4),
	}
	for err in refused {
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_Argument)
			testing.expect_value(t, err.message, "feature index 4 out of range (count 4)")
		}
	}

	features := transformed_features_from_edits(out.edits)
	out = {}
	defer transformed_features_destroy(&features)
	expect_triangle :: proc(
		t: ^testing.T,
		features: ^Transformed_Features,
		index: int,
		feature_type: mln_style.Feature_Type,
		size: i16,
		loc := #caller_location,
	) {
		expected := Feature_Edit(Feature_Edit_Geometry{feature_type = feature_type, rings = triangle(size)})
		defer feature_edit_destroy(&expected)
		edit := transformed_features_get(features, index)
		testing.expect(t, edit != nil && feature_edit_equal(edit, &expected), loc = loc)
	}
	testing.expect_value(t, len(features.edits), 4)
	expect_triangle(t, &features, 0, .Line_String, 30)
	testing.expect(t, transformed_features_is_dropped(&features, 1))
	testing.expect(t, transformed_features_is_dropped(&features, 2))
	expect_triangle(t, &features, 3, .Polygon, 10)
	testing.expect(t, transformed_features_get(&features, 4) == nil)
	testing.expect(t, features.has_drops)

	// A clone owns rings of its own.
	clone := transformed_features_clone(&features)
	testing.expect(t, transformed_features_equal(&clone, &features))
	transformed_features_destroy(&features)
	transformed_features_destroy(&features)
	expect_triangle(t, &clone, 3, .Polygon, 10)
	transformed_features_destroy(&clone)
}

// What `transformed_features_write` writes: varint lengths and indices, zigzag
// coordinates. Every message cut short is refused, and what was read of it
// freed.
@(test)
port__layer__feature_transform__edits_encode_as_in_rust_and_a_cut_message_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := make([dynamic]Transformed_Features_Edit)
	append(&out, Transformed_Features_Edit{300, Feature_Edit_Dropped{}})
	append(&out, Transformed_Features_Edit{2, Feature_Edit_Geometry{feature_type = .Polygon, rings = triangle(-100)}})
	features := transformed_features_from_edits(out)
	defer transformed_features_destroy(&features)
	w := mln_wire.writer_make()
	wire_write(&features, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect_value(t, write_err, nil)
	expected := [?]u8{2, 2, 1, 3, 1, 4, 0, 0, 199, 1, 0, 199, 1, 199, 1, 0, 0, 0, 0, 172, 2, 0}
	testing.expect(t, slice.equal(bytes_[:], expected[:]))
	for end in 0 ..< len(bytes_) {
		r := mln_wire.Reader {
			bytes = bytes_[:end],
		}
		_, ok := wire_read(Transformed_Features, &r)
		testing.expectf(t, !ok, "%d of the bytes", end)
	}
	for bad in ([2][4]u8{{1, 0, 2, 0}, {1, 0, 1, 4}}) {
		bad := bad
		r := mln_wire.Reader {
			bytes = bad[:],
		}
		_, ok := wire_read(Transformed_Features, &r)
		testing.expect(t, !ok, "an unknown edit or feature type")
	}
}

// What a cut message of a source's transforms gave before it ended is freed: the
// transformers' references, the configs, the auxiliary inputs and the chains.
@(test)
port__layer__feature_transform__a_cut_message_of_transforms_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	dummy := support.arc_create(Dummy_Transform{name = "test.wire"})
	dummy.feature_transformer = {
		owner  = &dummy.arc,
		vtable = &dummy_transform_vtable,
	}
	defer support.arc_release(dummy)
	testing.expect(
		t,
		registry_builder_add_arc_feature_transform(&builder, feature_transformer_retain(&dummy.feature_transformer)) ==
		nil,
	)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	strong := support.arc_strong_count(dummy)

	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	for layer_id in ([2]string{"buildings", "roads"}) {
		chain := make([dynamic]Attached_Transform)
		for source in 7 ..< 9 {
			append(
				&chain,
				Attached_Transform {
					transformer = feature_transformer_retain(&dummy.feature_transformer),
					config = support.shared_slice_create([]u8{1, 2, 3}),
					aux = Attached_Aux {
						source = Source_Key(source),
						source_layer = strings.clone("clip"),
						allocator = context.allocator,
					},
				},
			)
		}
		mln_style.sorted_map_insert(
			&transforms.by_layer,
			strings.clone(layer_id),
			support.shared_slice_from_dynamic(chain, attached_transform_destroy),
		)
	}
	append(&transforms.external_aux, Source_Key(7), Source_Key(8))
	parts := registry_parts(registry)
	w := mln_wire.writer_make()
	w.context_ = parts[:]
	wire_write(&transforms, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect_value(t, write_err, nil)
	testing.expect_value(t, support.arc_strong_count(dummy), strong + 4)
	for end in 0 ..< len(bytes_) {
		r := mln_wire.Reader {
			bytes    = bytes_[:end],
			context_ = parts[:],
		}
		_, ok := wire_read(Source_Transforms, &r)
		testing.expectf(t, !ok, "%d of the bytes", end)
	}
	testing.expect_value(t, support.arc_strong_count(dummy), strong + 4)

	// Without a registry to find the transformers in.
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	_, ok := wire_read(Source_Transforms, &r)
	testing.expect(t, !ok)
	testing.expect_value(
		t,
		mln_wire.reader_error(&r),
		mln_wire.Error("a feature transform without a registry to resolve it against"),
	)
}

// A transformer that plans and transforms as a test says.
Script_Transform :: struct {
	using arc:           support.Arc,
	feature_transformer: Feature_Transformer,
	t:                   ^testing.T, // Borrowed: valid until the test ends.
	attach:              proc(plan: ^Transform_Planner), // nil: attaches nothing.
	run:                 proc(t: ^testing.T, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error,
	runs:                int, // of `run`
}

@(rodata)
script_transform_vtable := Feature_Transformer_VTable {
	name = proc(self: ^Feature_Transformer) -> string {return "test.script"},
	plan = proc(self: ^Feature_Transformer, _: ^mln_style.Style, plan: ^Transform_Planner) {
		if script := container_of(self, Script_Transform, "feature_transformer"); script.attach != nil {
			script.attach(plan)
		}
	},
	transform = proc(self: ^Feature_Transformer, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error {
		script := container_of(self, Script_Transform, "feature_transformer")
		script.runs += 1
		return script.run(script.t, cx, out)
	},
}

// A strong reference; release it with `support.arc_release`.
script_transform_create :: proc(script: Script_Transform) -> ^Script_Transform {
	self := support.arc_create(script)
	self.feature_transformer = {
		owner  = &self.arc,
		vtable = &script_transform_vtable,
	}
	return self
}

// The style that `json_` describes, of circle and background layers and GeoJSON
// and raster sources, its expressions of the built-in functions or `functions`
// (a reference it takes over). Free it with `mln_style.style_destroy`.
circle_style :: proc(t: ^testing.T, json_: string, functions: ^mln_style.Functions = nil) -> mln_style.Style {
	registry := support.arc_create(
		mln_style.style_registry_make(
			functions if functions != nil else mln_style.functions_with_builtins(),
			{
				mln_style.style_entry(&mln_style.circle_style_layer_type),
				mln_style.style_entry(&mln_style.background_style_layer_type),
			},
			{
				mln_style.style_source_entry(mln_style.Geo_Json_Source_Type),
				mln_style.style_source_entry(mln_style.Raster_Source_Type),
			},
			{},
			{},
		),
		mln_style.style_registry_destroy,
	)
	defer support.arc_release(registry)
	style, err := mln_style.style_from_json(registry, json_)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	return style
}

PLANNED_STYLE :: `{
	"version": 8,
	"sources": {
		"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}},
		"b": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}},
		"r": {"type": "raster", "tiles": ["r"]}
	},
	"layers": [
		{"id": "background", "type": "background"},
		{"id": "target", "type": "circle", "source": "a"},
		{"id": "aux", "type": "circle", "source": "b", "source-layer": "clip", "minzoom": 3, "maxzoom": 9,
			"filter": ["==", ["global-state", "keep"], true]},
		{"id": "hidden", "type": "circle", "source": "b", "layout": {"visibility": "none"}}
	]
}`

// The attachments of `PLANNED_STYLE` that planning keeps: to the target layer,
// one without auxiliary features, then one of each kind.
attach_kept :: proc(plan: ^Transform_Planner) {
	transform_planner_attach(plan, "target", {}, {1, 2}, .Pass_Through)
	transform_planner_attach(plan, "target", "aux", {3}, .Run)
	transform_planner_attach(plan, "target", Aux_Ref_Source{"b", "clip"}, {}, .Pass_Through)
	transform_planner_attach(plan, "target", Aux_Ref_Source{"a", "own"}, {}, .Run)
}

// An attachment that names what the style lacks, or a layer or source without
// geometry, is dropped with a warning; one to a hidden layer without one. What
// is kept has its chain in the order attached, and its external sources.
@(test)
port__layer__feature_transform__planning_keeps_the_attachments_that_can_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := circle_style(t, PLANNED_STYLE)
	defer mln_style.style_destroy(&style)
	kept := script_transform_create({attach = attach_kept})
	defer support.arc_release(kept)
	dropped := script_transform_create({
		attach = proc(plan: ^Transform_Planner) {
			transform_planner_attach(plan, "missing", {}, {}, .Run)
			transform_planner_attach(plan, "background", {}, {}, .Run)
			transform_planner_attach(plan, "target", "target", {}, .Run)
			transform_planner_attach(plan, "target", "missing", {}, .Run)
			transform_planner_attach(plan, "target", "background", {}, .Run)
			transform_planner_attach(plan, "target", "hidden", {}, .Run)
			transform_planner_attach(plan, "target", Aux_Ref_Source{"missing", "x"}, {}, .Run)
			transform_planner_attach(plan, "target", Aux_Ref_Source{"r", "x"}, {}, .Run)
		},
	})
	defer support.arc_release(dropped)

	none := transform_planning_of({}, &style)
	defer transform_planning_destroy(&none)
	testing.expect(t, transform_planning_is_empty(&none))

	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	planning := transform_planning_of({&dropped.feature_transformer, &kept.feature_transformer}, &style)
	warnings := [?]string {
		"target layer does not exist transform=test.script layer_id=missing",
		"target layer is not a geometry layer transform=test.script layer_id=background",
		"layer cannot transform itself transform=test.script layer_id=target",
		"auxiliary layer does not exist transform=test.script layer_id=target aux_layer_id=missing",
		"auxiliary layer is not a geometry layer transform=test.script layer_id=target aux_layer_id=background",
		"auxiliary source does not exist transform=test.script layer_id=target source=missing",
		"auxiliary source is not a geometry source transform=test.script layer_id=target source=r",
	}
	for warning in warnings {
		line := strings.concatenate({"Feature transform ignored: ", warning}, context.temp_allocator)
		testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_STYLE, line), 1)
	}
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)

	// A clone owns what it holds.
	clone := transform_planning_clone(&planning)
	defer transform_planning_destroy(&clone)
	transform_planning_destroy(&planning)
	transform_planning_destroy(&planning)
	testing.expect(t, !transform_planning_is_empty(&clone))
	testing.expect_value(t, len(clone.by_layer), 1)
	testing.expect(t, transform_planning_is_aux_source(&clone, "b"))
	testing.expect(t, !transform_planning_is_aux_source(&clone, "a"))
	testing.expect(t, slice.equal(transform_planning_aux_sources_for(&clone, "a"), []string{"b"}))
	testing.expect_value(t, len(transform_planning_aux_sources_for(&clone, "b")), 0)
	chain := clone.by_layer["target"]
	if !testing.expect_value(t, len(chain), 4) {
		return
	}
	testing.expect(t, slice.equal(support.shared_slice_items(chain[0].config), []u8{1, 2}))
	testing.expect(t, chain[0].aux == nil)
	if aux, ok := &chain[1].aux.?; testing.expect(t, ok) {
		testing.expect_value(t, aux.source_id, "b")
		testing.expect_value(t, aux.source_layer, "clip")
		testing.expect(t, aux.filter != nil)
		testing.expect(t, aux.zoom_range == [2]f64{3, 9})
	}
	if aux, ok := &chain[2].aux.?; testing.expect(t, ok) {
		testing.expect_value(t, aux.source_id, "b")
		testing.expect_value(t, aux.source_layer, "clip")
		testing.expect(t, aux.filter == nil && aux.zoom_range == nil)
	}
	if aux, ok := &chain[3].aux.?; testing.expect(t, ok) {
		testing.expect_value(t, aux.source_id, "a")
	}
}

// An evaluated layer of which only the style is asked.
Styled_Layer :: struct {
	erased_evaluated_layer: Erased_Evaluated_Layer,
	style:                  ^mln_style.Erased_Layer_Style, // Borrowed: valid while the style lives.
}

@(rodata)
styled_layer_vtable := Erased_Evaluated_Layer_VTable {
	style = proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
		return container_of(self, Styled_Layer, "erased_evaluated_layer").style
	},
}

// The sources of `PLANNED_STYLE`, `b` with tiles from zoom `b_min_zoom` on.
aux_source :: proc(id: string, b_min_zoom: u8) -> (key: Source_Key, min_zoom: Maybe(u8), ok: bool) {
	switch id {
	case "a":
		return 1, nil, true
	case "b":
		return 2, b_min_zoom, true
	}
	return
}

// A source's transforms are those that the zoom and its tiles' zooms let run;
// one whose auxiliary tiles start past the source's is warned about once. A
// change of the global state that an auxiliary filter reads, or an unknown one,
// asks for a new layout.
@(test)
port__layer__feature_transform__a_source_gets_the_transforms_its_zooms_allow :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := circle_style(t, PLANNED_STYLE)
	defer mln_style.style_destroy(&style)
	kept := script_transform_create({attach = attach_kept})
	defer support.arc_release(kept)
	planning := transform_planning_of({&kept.feature_transformer}, &style)
	defer transform_planning_destroy(&planning)
	target := Styled_Layer {
		erased_evaluated_layer = {vtable = &styled_layer_vtable},
		style = mln_style.style_layer(&style, "target").style,
	}
	hidden := Styled_Layer {
		erased_evaluated_layer = {vtable = &styled_layer_vtable},
		style = mln_style.style_layer(&style, "hidden").style,
	}
	layers := [2]^Erased_Evaluated_Layer{&hidden.erased_evaluated_layer, &target.erased_evaluated_layer}

	min_zoom := u8(4)
	all_ := transform_planning_for_source(&planning, "a", 1, 5, 6, layers[:], aux_source, min_zoom)
	defer source_transforms_destroy(&all_)
	testing.expect(t, source_transforms_has_external_aux(&all_))
	testing.expect(t, slice.equal(all_.external_aux[:], []Source_Key{2}))
	testing.expect(t, source_transforms_runs_on_empty_aux(&all_, 2))
	testing.expect(t, !source_transforms_runs_on_empty_aux(&all_, 1))
	testing.expect(t, source_transforms_for_layer(&all_, "hidden") == nil)
	chain := support.shared_slice_items(source_transforms_for_layer(&all_, "target"))
	if testing.expect_value(t, len(chain), 4) {
		testing.expect(t, chain[0].aux == nil)
		testing.expect(t, chain[1].aux.?.source == 2 && chain[1].aux.?.filter != nil)
		testing.expect(t, chain[3].aux.?.source == 1)
	}

	// Another planning of the style gives equal transforms, which hash alike.
	again := transform_planning_of({&kept.feature_transformer}, &style)
	defer transform_planning_destroy(&again)
	same := transform_planning_for_source(&again, "a", 1, 5, 6, layers[:], aux_source, min_zoom)
	defer source_transforms_destroy(&same)
	testing.expect(t, source_transforms_equal(&all_, &same))
	for &item, i in support.shared_slice_items(source_transforms_for_layer(&same, "target")) {
		h, other: support.Hasher
		attached_transform_hash(&item, &h)
		attached_transform_hash(&chain[i], &other)
		testing.expect_value(t, support.hasher_finish(&h), support.hasher_finish(&other))
	}
	clone := source_transforms_clone(&all_)
	defer source_transforms_destroy(&clone)
	testing.expect(t, source_transforms_equal(&all_, &clone))

	// The auxiliary layer ends at zoom 9.
	past := transform_planning_for_source(&planning, "a", 1, 5, 9, layers[:], aux_source, min_zoom)
	defer source_transforms_destroy(&past)
	testing.expect_value(t, len(support.shared_slice_items(source_transforms_for_layer(&past, "target"))), 3)
	testing.expect(t, !source_transforms_runs_on_empty_aux(&past, 2))
	testing.expect(t, !source_transforms_equal(&all_, &past))

	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	min_zoom = 6
	for _ in 0 ..< 2 {
		apart := transform_planning_for_source(&planning, "a", 1, 5, 6, layers[:], aux_source, min_zoom)
		defer source_transforms_destroy(&apart)
		testing.expect(t, !source_transforms_has_external_aux(&apart))
		testing.expect_value(t, len(support.shared_slice_items(source_transforms_for_layer(&apart, "target"))), 2)
	}
	testing.expect_value(
		t,
		log_capture_count(
			&logs,
			.Warn,
			LOG_TARGET_STYLE,
			"Feature transform ignored: auxiliary source minzoom exceeds target source maxzoom transform=test.script " +
			"layer_id=target target_source=a target_max_zoom=5 aux_source=b aux_min_zoom=6",
		),
		1,
	)

	keep := mln_style.sorted_set_make(string, nil)
	defer mln_style.sorted_set_destroy(&keep)
	mln_style.sorted_set_insert(&keep, "keep")
	other := mln_style.sorted_set_make(string, nil)
	defer mln_style.sorted_set_destroy(&other)
	mln_style.sorted_set_insert(&other, "other")
	needs_relayout := transform_planning_aux_filter_needs_relayout
	testing.expect(t, needs_relayout(&planning, layers[:], true, &keep, false, nil))
	testing.expect(t, needs_relayout(&planning, layers[:], true, nil, false, nil))
	testing.expect(t, !needs_relayout(&planning, layers[:], true, &other, false, nil))
	testing.expect(t, !needs_relayout(&planning, layers[:], false, &keep, true, nil))
	testing.expect(t, !needs_relayout(&planning, layers[:1], true, &keep, false, nil))
}

// A tile of points: one at (10, 20) for each of `keep`, which is its property
// "keep", with its index as its id. Free it with `tile_tile_data_destroy`.
kept_points :: proc(keep: ..bool) -> Tile_Tile_Data {
	features := make([dynamic]Geo_Json_Feature)
	for keeps, i in keep {
		properties := mln_style.value_object_make()
		mln_style.sorted_map_insert(&properties, strings.clone("keep"), mln_style.Feature_Value(keeps))
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(10), i16(20))),
				properties = mln_style.shared_property_map_create(properties),
				id = u64(i),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return shared_geo_json_features_create(features)
}

// Each transform of a chain sees the features as the ones before it left them,
// and the auxiliary features that its filter selects; one without any runs only
// if it asks to. The edits of all are the chain's, and a failure ends it.
@(test)
port__layer__feature_transform__a_chain_runs_each_transform_on_the_edits_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := circle_style(
		t,
		`{"version": 8, "sources": {"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}},
			"layers": [{"id": "l", "type": "circle", "source": "a", "filter": ["==", ["get", "keep"], true]}]}`,
	)
	defer mln_style.style_destroy(&style)
	style_layer := mln_style.style_layer(&style, "l").style
	filter := mln_style.shared_filter_create(
		mln_style.filter_clone(&mln_style.erased_layer_style_base(style_layer).filter),
	)
	defer support.arc_release(filter)

	edit := script_transform_create({
		t = t,
		run = proc(t: ^testing.T, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error {
			testing.expect_value(t, transform_context_zoom(cx), 3)
			testing.expect(t, slice.equal(cx.config, []u8{9}))
			testing.expect_value(t, transform_context_feature_count(cx), 3)
			testing.expect_value(t, transform_context_aux_feature_count(cx), 0)
			_, none := transform_context_feature_ring(cx, 0)
			testing.expect(t, !none)
			meta := transform_context_load_feature(cx, 1) or_return
			defer transform_feature_meta_destroy(&meta)
			expected := Transform_Feature_Meta{1, .Point, 1, u64(1), [4]i16{10, 20, 10, 20}}
			testing.expect(t, transform_feature_meta_equal(&meta, &expected))
			ring, ok := transform_context_feature_ring(cx, 0)
			testing.expect(t, ok && slice.equal(ring, []mln_style.Geometry_Coordinate{{10, 20}}))
			_, past := transform_context_feature_ring(cx, 1)
			testing.expect(t, !past)
			_, err := transform_context_load_feature(cx, 3)
			if testing.expect(t, err != nil) {
				testing.expect_value(t, err.message, "target feature index 3 out of range (count 3)")
			}
			_, aux_err := transform_context_load_aux_feature(cx, 0)
			if testing.expect(t, aux_err != nil) {
				testing.expect_value(t, aux_err.message, "auxiliary feature index 0 out of range (count 0)")
			}
			transform_edits_drop_feature(out, 0) or_return
			transform_edits_replace_geometry(out, 1, .Polygon, triangle(50)) or_return
			return nil
		},
	})
	defer support.arc_release(edit)
	read_edits := script_transform_create({
		t = t,
		run = proc(t: ^testing.T, cx: ^Transform_Context, _: ^Transform_Edits) -> mln_style.Error {
			testing.expect_value(t, transform_context_aux_feature_count(cx), 0)
			dropped := transform_context_load_feature(cx, 0) or_return
			defer transform_feature_meta_destroy(&dropped)
			expected := Transform_Feature_Meta{0, .Unknown, 0, mln_style.Identifier_Null{}, nil}
			testing.expect(t, transform_feature_meta_equal(&dropped, &expected))
			_, ok := transform_context_feature_ring(cx, 0)
			testing.expect(t, !ok)
			replaced := transform_context_load_feature(cx, 1) or_return
			defer transform_feature_meta_destroy(&replaced)
			expected = {1, .Polygon, 1, u64(1), [4]i16{0, 0, 50, 50}}
			testing.expect(t, transform_feature_meta_equal(&replaced, &expected))
			return nil
		},
	})
	defer support.arc_release(read_edits)
	read_aux := script_transform_create({
		t = t,
		run = proc(t: ^testing.T, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error {
			testing.expect_value(t, transform_context_aux_feature_count(cx), 1)
			meta := transform_context_load_aux_feature(cx, 0) or_return
			defer transform_feature_meta_destroy(&meta)
			testing.expect_value(t, meta.feature_index, 1)
			ring, ok := transform_context_aux_feature_ring(cx, 0)
			testing.expect(t, ok && slice.equal(ring, []mln_style.Geometry_Coordinate{{10, 20}}))
			transform_edits_replace_geometry(out, 0, .Polygon, triangle(70)) or_return
			transform_edits_drop_feature(out, 2) or_return
			return nil
		},
	})
	defer support.arc_release(read_aux)
	fail := script_transform_create({
		t = t,
		run = proc(_: ^testing.T, _: ^Transform_Context, _: ^Transform_Edits) -> mln_style.Error {
			return mln_style.error_failed("no")
		},
	})
	defer support.arc_release(fail)

	config := support.shared_slice_create([]u8{9})
	defer support.arc_release(config)
	empty := Attached_Aux {
		source = 3,
	}
	chain := [5]Attached_Transform {
		{transformer = &edit.feature_transformer, config = config},
		{transformer = &fail.feature_transformer, config = config, aux = empty},
		{transformer = &read_edits.feature_transformer, config = config, aux = empty, empty_aux = .Run},
		{
			transformer = &read_aux.feature_transformer,
			config = config,
			aux = Attached_Aux{source = 2, filter = filter},
		},
		{transformer = &fail.feature_transformer, config = config},
	}
	primary := kept_points(true, true, true)
	defer tile_tile_data_destroy(&primary)
	aux_tiles := [2]Transform_Chain_Input_Aux_Tile{{2, kept_points(false, true)}, {3, nil}}
	defer tile_tile_data_destroy(&aux_tiles[0].tile_data.?)
	base_layer, ok, layer_err := tile_tile_data_layer(&primary, "l")
	if !testing.expect(t, ok && layer_err == nil) {
		return
	}
	defer tile_layer_destroy(&base_layer)
	input := Transform_Chain_Input {
		tile_id = {overscaled_z = 3, canonical = {z = 3, x = 1, y = 1}},
		primary_source = 1,
		primary_data = &primary,
		aux_tiles = aux_tiles[:],
		world = &mln_style.mercator,
	}
	edits, err := run_transform_chain(chain[:4], &base_layer, &input)
	defer support.arc_release(edits)
	testing.expect(t, err == nil)
	testing.expect_value(t, [4]int{edit.runs, fail.runs, read_edits.runs, read_aux.runs}, [4]int{1, 0, 1, 1})
	if testing.expect(t, edits != nil) && testing.expect_value(t, len(edits.edits), 3) {
		first := Feature_Edit(Feature_Edit_Geometry{feature_type = .Polygon, rings = triangle(70)})
		defer feature_edit_destroy(&first)
		second := Feature_Edit(Feature_Edit_Geometry{feature_type = .Polygon, rings = triangle(50)})
		defer feature_edit_destroy(&second)
		testing.expect(t, feature_edit_equal(transformed_features_get(edits, 0), &first))
		testing.expect(t, feature_edit_equal(transformed_features_get(edits, 1), &second))
		testing.expect(t, transformed_features_is_dropped(edits, 2))
	}

	failed_edits, failed_err := run_transform_chain(chain[:], &base_layer, &input)
	testing.expect(t, failed_edits == nil)
	if testing.expect(t, failed_err != nil) {
		testing.expect_value(t, failed_err.message, "no")
	}
	unedited, unedited_err := run_transform_chain(chain[1:2], &base_layer, &input)
	testing.expect(t, unedited == nil && unedited_err == nil)
}

// A host's function of no arguments, true.
Host_Flag :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
}

@(rodata)
host_flag_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = proc(
		_: ^mln_style.Dynamic_Evaluator,
		_: []mln_style.Expr,
		_: ^mln_style.Evaluation_Context,
		_: runtime.Allocator,
	) -> (
		value: mln_style.Expression_Value,
		err: mln_style.Evaluation_Error,
	) {
		return true, nil
	},
}

// The built-in functions and the host's `test:flag`: a strong reference.
functions_with_flag :: proc(t: ^testing.T) -> ^mln_style.Functions {
	functions := mln_style.functions_make()
	testing.expect(t, mln_style.register_builtin_functions(&functions) == nil)
	flag := support.arc_create(Host_Flag{})
	flag.dynamic_evaluator = {
		owner  = &flag.arc,
		vtable = &host_flag_vtable,
	}
	overloads := make([dynamic]mln_style.Dynamic_Overload)
	append(
		&overloads,
		mln_style.Dynamic_Overload {
			result = mln_style.Type_Boolean{},
			params = make([dynamic]mln_style.Type),
			dependencies = {.Host},
			eval = &flag.dynamic_evaluator,
		},
	)
	testing.expect(t, mln_style.functions_add_dynamic(&functions, "test:flag", overloads) == nil)
	return support.arc_create(functions, mln_style.functions_destroy)
}

// An auxiliary layer without a filter is planned without one, and one whose
// filter calls a host's function asks for a new layout when that function, or an
// unknown one, is invalidated.
@(test)
port__layer__feature_transform__auxiliary_filters_follow_the_hosts_functions :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := circle_style(
		t,
		`{"version": 8,
			"sources": {
				"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}},
				"b": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}
			},
			"layers": [
				{"id": "target", "type": "circle", "source": "a"},
				{"id": "plain", "type": "circle", "source": "b"},
				{"id": "flagged", "type": "circle", "source": "b", "filter": ["all", ["test:flag"], true]}
			]}`,
		functions_with_flag(t),
	)
	defer mln_style.style_destroy(&style)
	target := Styled_Layer {
		erased_evaluated_layer = {vtable = &styled_layer_vtable},
		style = mln_style.style_layer(&style, "target").style,
	}
	layers := []^Erased_Evaluated_Layer{&target.erased_evaluated_layer}
	flag := mln_style.sorted_set_make(string, nil)
	defer mln_style.sorted_set_destroy(&flag)
	mln_style.sorted_set_insert(&flag, "test:flag")
	other := mln_style.sorted_set_make(string, nil)
	defer mln_style.sorted_set_destroy(&other)
	mln_style.sorted_set_insert(&other, "test:other")

	plain := script_transform_create({
		attach = proc(plan: ^Transform_Planner) {transform_planner_attach(plan, "target", "plain", {}, .Run)},
	})
	defer support.arc_release(plain)
	flagged := script_transform_create({
		attach = proc(plan: ^Transform_Planner) {transform_planner_attach(plan, "target", "flagged", {}, .Run)},
	})
	defer support.arc_release(flagged)
	needs_relayout := transform_planning_aux_filter_needs_relayout
	for script in ([2]^Script_Transform{plain, flagged}) {
		planning := transform_planning_of({&script.feature_transformer}, &style)
		defer transform_planning_destroy(&planning)
		chain := planning.by_layer["target"]
		if !testing.expect_value(t, len(chain), 1) {
			return
		}
		aux, ok := &chain[0].aux.?
		testing.expect(t, ok && (aux.filter != nil) == (script == flagged))
		testing.expect_value(t, needs_relayout(&planning, layers, false, nil, true, &flag), script == flagged)
		testing.expect_value(t, needs_relayout(&planning, layers, false, nil, true, nil), script == flagged)
		testing.expect(t, !needs_relayout(&planning, layers, false, nil, true, &other))
		testing.expect(t, !needs_relayout(&planning, layers, true, nil, false, &flag))
		testing.expect(t, !needs_relayout(&planning, layers, false, nil, false, nil))
	}
}

// An external source whose tiles start at the target's last zoom, or anywhere,
// serves it, as does any for a target without a last zoom; a layer that starts
// at zoom 0 is there below it too.
@(test)
port__layer__feature_transform__zooms_that_touch_are_compatible :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := circle_style(
		t,
		`{"version": 8,
			"sources": {
				"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}},
				"b": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}
			},
			"layers": [
				{"id": "target", "type": "circle", "source": "a"},
				{"id": "aux", "type": "circle", "source": "b", "minzoom": 0}
			]}`,
	)
	defer mln_style.style_destroy(&style)
	target := Styled_Layer {
		erased_evaluated_layer = {vtable = &styled_layer_vtable},
		style = mln_style.style_layer(&style, "target").style,
	}
	layers := []^Erased_Evaluated_Layer{&target.erased_evaluated_layer}
	script := script_transform_create({
		attach = proc(plan: ^Transform_Planner) {transform_planner_attach(plan, "target", "aux", {}, .Pass_Through)},
	})
	defer support.arc_release(script)
	planning := transform_planning_of({&script.feature_transformer}, &style)
	defer transform_planning_destroy(&planning)
	Case :: struct {
		target_max, aux_min: Maybe(u8),
		zoom:                f64,
		attached:            bool,
	}
	cases := [6]Case {
		{5, 5, 5, true},
		{5, 6, 5, false},
		{nil, 6, 5, true},
		{5, nil, 5, true},
		{5, 0, -0.5, true},
		{0, 1, 0, false},
	}
	for c in cases {
		c := c
		source :: proc(id: string, aux_min: ^Maybe(u8)) -> (key: Source_Key, min_zoom: Maybe(u8), ok: bool) {
			return 2, aux_min^, id == "b"
		}
		transforms := transform_planning_for_source(
			&planning,
			"a",
			1,
			c.target_max,
			c.zoom,
			layers,
			source,
			&c.aux_min,
		)
		defer source_transforms_destroy(&transforms)
		testing.expect_value(t, source_transforms_for_layer(&transforms, "target") != nil, c.attached)
		testing.expect_value(t, len(transforms.external_aux), int(c.attached))
		testing.expect(t, !source_transforms_runs_on_empty_aux(&transforms, 2))
	}
}

// The auxiliary features can be the target's own source's, and their filter
// reads the tile's zoom, place and world and the global state.
@(test)
port__layer__feature_transform__an_auxiliary_filter_reads_the_tile_and_the_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := circle_style(
		t,
		`{"version": 8,
			"sources": {"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}},
			"layers": [{"id": "l", "type": "circle", "source": "a", "filter": ["all",
				["==", ["get", "keep"], ["global-state", "keep"]],
				["==", ["zoom"], 3],
				["within", {"type": "Polygon", "coordinates": [[[-136, 78], [-134, 78], [-134, 80], [-136, 80], [-136, 78]]]}]
			]}]}`,
	)
	defer mln_style.style_destroy(&style)
	filter := mln_style.shared_filter_create(
		mln_style.filter_clone(&mln_style.erased_layer_style_base(mln_style.style_layer(&style, "l").style).filter),
	)
	defer support.arc_release(filter)
	// An equal filter of another planning makes an equal input, which hashes
	// alike; another filter does not.
	same := mln_style.shared_filter_create(mln_style.filter_clone(&filter.filter))
	defer support.arc_release(same)
	none := mln_style.shared_filter_create({})
	defer support.arc_release(none)
	hashes: [3]u64
	inputs := [3]Attached_Aux{{source = 1, filter = filter}, {source = 1, filter = same}, {source = 1, filter = none}}
	for &input, i in inputs {
		h := support.hasher_make()
		attached_aux_hash(&input, &h)
		hashes[i] = support.hasher_finish(&h)
	}
	testing.expect(t, attached_aux_equal(&inputs[0], &inputs[1]) && hashes[0] == hashes[1])
	testing.expect(t, !attached_aux_equal(&inputs[0], &inputs[2]) && hashes[0] != hashes[2])

	script := script_transform_create({
		t = t,
		run = proc(t: ^testing.T, cx: ^Transform_Context, _: ^Transform_Edits) -> mln_style.Error {
			testing.expect_value(t, cx.tile_id.canonical.x, 1)
			testing.expect_value(t, transform_context_aux_feature_count(cx), 2)
			for index in 0 ..< 2 {
				meta := transform_context_load_aux_feature(cx, index) or_return
				defer transform_feature_meta_destroy(&meta)
				testing.expect_value(t, meta.feature_index, index * 2)
				testing.expect_value(t, meta.ring_count, 1)
			}
			return nil
		},
	})
	defer support.arc_release(script)
	primary := kept_points(true, false, true)
	defer tile_tile_data_destroy(&primary)
	base_layer, ok, layer_err := tile_tile_data_layer(&primary, "l")
	if !testing.expect(t, ok && layer_err == nil) {
		return
	}
	defer tile_layer_destroy(&base_layer)
	state := mln_style.value_object_make()
	defer mln_style.sorted_map_destroy(&state)
	mln_style.sorted_map_insert(&state, strings.clone("keep"), mln_style.Feature_Value(true))
	input := Transform_Chain_Input {
		tile_id = {overscaled_z = 3, canonical = {z = 3, x = 1, y = 1}},
		primary_source = 1,
		primary_data = &primary,
		global_state = &state,
		world = &mln_style.mercator,
	}
	chain := []Attached_Transform {
		{transformer = &script.feature_transformer, aux = Attached_Aux{source = 1, filter = filter}},
	}
	edits, err := run_transform_chain(chain, &base_layer, &input)
	testing.expect(t, edits == nil && err == nil)
	testing.expect_value(t, script.runs, 1)
	// Nothing passes the filter in the tile beside it, or without the state.
	input.tile_id.canonical.x = 2
	_, err = run_transform_chain(chain, &base_layer, &input)
	input.tile_id.canonical.x = 1
	input.global_state = nil
	_, state_err := run_transform_chain(chain, &base_layer, &input)
	testing.expect(t, err == nil && state_err == nil)
	testing.expect_value(t, script.runs, 1)
}

// Of edits made one transform after the other, the later one stands, every
// other feature's is kept, and what is dropped is known: after a drop is
// replaced there is none. Auxiliary inputs are equal by their source, source
// layer and filter.
@(test)
port__layer__feature_transform__later_edits_stand_and_drops_are_recounted :: proc(t: ^testing.T) {
	testkit.begin(t)
	merge_steps :: proc(edits: [][2]int) -> Transformed_Features {
		list := make([dynamic]Transformed_Features_Edit)
		for edit in edits {
			// A size of 0 drops the feature.
			append(
				&list,
				Transformed_Features_Edit {
					u32(edit[0]),
					Feature_Edit_Geometry{feature_type = .Polygon, rings = triangle(i16(edit[1]))} if edit[1] != 0 else Feature_Edit(Feature_Edit_Dropped{}),
				},
			)
		}
		return transformed_features_from_edits(list)
	}
	Step :: struct {
		using arc:           support.Arc,
		feature_transformer: Feature_Transformer,
		edits:               [][2]int,
	}
	style_vtable :: proc() -> ^Feature_Transformer_VTable {
		@(static, rodata)
		vtable := Feature_Transformer_VTable {
			name = proc(self: ^Feature_Transformer) -> string {return "test.step"},
			plan = proc(self: ^Feature_Transformer, _: ^mln_style.Style, _: ^Transform_Planner) {},
			transform = proc(
				self: ^Feature_Transformer,
				_: ^Transform_Context,
				out: ^Transform_Edits,
			) -> mln_style.Error {
				for edit in container_of(self, Step, "feature_transformer").edits {
					if edit[1] == 0 {
						transform_edits_drop_feature(out, edit[0]) or_return
					} else {
						transform_edits_replace_geometry(out, edit[0], .Polygon, triangle(i16(edit[1]))) or_return
					}
				}
				return nil
			},
		}
		return &vtable
	}
	Case :: struct {
		first, next, want: [][2]int,
		has_drops:         bool,
	}
	cases := []Case {
		{{{1, 0}}, {{1, 7}}, {{1, 7}}, false},
		{{{1, 7}, {4, 8}}, {{4, 0}}, {{1, 7}, {4, 0}}, true},
		{{{0, 3}, {2, 0}, {5, 4}}, {{1, 5}, {2, 6}, {4, 7}}, {{0, 3}, {1, 5}, {2, 6}, {4, 7}, {5, 4}}, false},
		{{{3, 5}}, {}, {{3, 5}}, false},
		{{}, {{3, 0}}, {{3, 0}}, true},
	}
	primary := kept_points(true, true, true, true, true, true)
	defer tile_tile_data_destroy(&primary)
	base_layer, _, _ := tile_tile_data_layer(&primary, "l")
	defer tile_layer_destroy(&base_layer)
	input := Transform_Chain_Input {
		primary_source = 1,
		primary_data   = &primary,
		world          = &mln_style.mercator,
	}
	for c in cases {
		first := Step {
			feature_transformer = {vtable = style_vtable()},
			edits = c.first,
		}
		next := Step {
			feature_transformer = {vtable = style_vtable()},
			edits = c.next,
		}
		chain := []Attached_Transform {
			{transformer = &first.feature_transformer},
			{transformer = &next.feature_transformer},
		}
		edits, err := run_transform_chain(chain, &base_layer, &input)
		defer support.arc_release(edits)
		want := merge_steps(c.want)
		defer transformed_features_destroy(&want)
		if testing.expect(t, err == nil && edits != nil) {
			testing.expect(t, transformed_features_equal(edits, &want))
			testing.expect_value(t, edits.has_drops, c.has_drops)
		}
	}

	base := Attached_Aux {
		source       = 1,
		source_layer = "l",
	}
	others := [3]Attached_Aux{{source = 2, source_layer = "l"}, {source = 1, source_layer = "m"}, base}
	others[2].filter = mln_style.shared_filter_create({})
	defer support.arc_release(others[2].filter)
	testing.expect(t, attached_aux_equal(&base, &base))
	for &other in others {
		testing.expect(t, attached_aux_equal(&other, &other) && !attached_aux_equal(&base, &other))
	}
}

// The bounds are of every ring's points; there are none without a point.
@(test)
port__layer__feature_transform__bounds_hold_every_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	rings := make([dynamic]mln_style.Geometry_Coordinates)
	append(&rings, make(mln_style.Geometry_Coordinates))
	geometry := mln_style.Tile_Feature_Geometry_Collection {
		rings = rings,
	}
	defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
	testing.expect(t, geometry_bounds(&geometry) == nil)
	append(&geometry.rings, slice.clone_to_dynamic([]mln_style.Geometry_Coordinate{{3, 2}, {7, -4}}))
	append(&geometry.rings, slice.clone_to_dynamic([]mln_style.Geometry_Coordinate{{-1, 9}}))
	testing.expect(t, geometry_bounds(&geometry) == [4]i16{-1, -4, 7, 9})
}
