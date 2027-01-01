package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// How a layer type lays out a tile's features on a worker: its `Layout_Type`,
// whose layout selects the features with a `Layout_Cx` and builds the bucket
// with a `Build_Cx`.
//
// A `Tile_Layer` borrows its tile's data, and the worker keeps layouts with
// pending dependencies across messages, so layouts keep the indexes of the
// features they select, and the contexts lend them the layer from the
// layers that the pass decodes once, when they run.

// How a group of layers of the style half `S` that share their layout becomes
// a tile's bucket, on a tile worker: `new` selects the tile's features, and
// once the glyphs and images it asked for are resolved, `build` makes the
// bucket.
//
// Each layer type has one, a package variable that lives as long as the
// process. `L` is the layout's struct, `S` the marker of the layer type's style
// half and `B` the bucket the layout makes.
Layout_Type :: struct($L, $S, $B: typeid) {
	// The style half's table.
	style:           ^mln_style.Style_Layer_Type_Type(S), // Borrowed: a typed table lives as long as the process.
	// The bucket's table.
	bucket_type:     ^Bucket_Type(B), // Borrowed: a typed table lives as long as the process.
	// Whether the layout of `group` may ask for glyphs or images. The
	// engine makes such a layout before it resolves them, and builds it
	// once they are, after every other. nil: false.
	needs_resources: proc(group: []^Evaluated_Layer(S)) -> bool,
	// Selects the features of the tile that the bucket draws. The layout's
	// memory is from `context.allocator`.
	new:             proc(cx: ^Layout_Cx(S)) -> (layout: L, err: mln_style.Error) `debug:"new"`,
	// Makes the bucket of the selected features; not ok for one with
	// nothing to draw. A feature that fails to decode fails the
	// bucket, which the engine reports as the tile's error. Takes ownership of
	// `self` on every path. The bucket's memory is from `context.allocator`.
	build:           proc(self: L, cx: ^Build_Cx(S)) -> (bucket: B, ok: bool, err: mln_style.Error),
	// Destroys a layout that isn't built. nil: `L` owns nothing.
	destroy:         proc(self: ^L),
}

// The layer `name` of `layers`. The worker only creates layouts for layers
// the data has, so neither error is expected. The layer borrows `layers`; free
// it with `tile_layer_destroy`. The error lives in temp memory.
@(private)
source_layer :: proc(layers: ^Tile_Layers, name: string) -> (layer: Tile_Layer, err: mln_style.Error) {
	found, ok, layer_err := tile_layers_layer(layers, name)
	if layer_err != nil {
		return {}, error_from_tile_error(layer_err)
	}
	if !ok {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "the tile data has no layer ")
		support.write_rust_debug_str(&b, name)
		return {}, mln_style.error_failed(strings.to_string(b))
	}
	return found, nil
}

// What a tile's layouts read apart from their group, and where they record
// the glyphs and images they need. Stack-built; never stored.
@(private)
Layout_Parameters :: struct {
	bucket_parameters:           ^Bucket_Parameters, // Borrowed: valid until the layout is made.
	// The tile's layers, which the group's leader names its own of.
	tile_layers:                 ^Tile_Layers, // Borrowed: valid until the layout is made.
	// The style's font faces, and its fallback faces after them.
	font_faces:                  ^Shared_Font_Faces, // Borrowed: valid until the layout is made. May be nil.
	// Whether the style has a `glyphs` URL.
	glyph_pbfs:                  bool,
	has_sprite_providers:        bool,
	glyph_dependencies:          ^Glyph_Dependencies, // Borrowed: valid until the layout is made.
	image_dependencies:          ^Image_Dependencies, // Borrowed: valid until the layout is made.
	layer_resource_dependencies: ^mln_style.Sorted_Set(Layout_Resource_Key), // Borrowed: valid until the layout is made.
	available_images:            ^mln_style.Sorted_Set(string), // Borrowed: valid until the layout is made.
	// Where `image` expressions record the images not in `available_images`.
	unavailable_images:          ^mln_style.Unavailable_Images, // Borrowed: valid until the layout is made.
	// The tile's feature groups, shared by the layouts' filters.
	filter_groups:               ^Filter_Groups, // Borrowed: valid until the layout is made.
}

// What a layout reads of its tile while it selects features. Stack-built;
// never stored.
Layout_Cx :: struct($S: typeid) {
	layers:     []^Evaluated_Layer(S), // Borrowed: valid until the layout is made.
	parameters: Layout_Parameters,
}

// The tile's zoom.
@(require_results)
layout_cx_zoom :: proc(self: ^Layout_Cx($S)) -> f64 {
	return f64(self.parameters.bucket_parameters.tile_id.overscaled_z)
}

// What the layout properties evaluate with: the tile's zoom and the
// style's global state. It holds a new reference to the global state: free it
// with `mln_style.property_evaluation_parameters_destroy`.
@(require_results)
layout_cx_parameters :: proc(self: ^Layout_Cx($S)) -> mln_style.Property_Evaluation_Parameters {
	parameters := mln_style.property_evaluation_parameters_make(layout_cx_zoom(self))
	parameters.global_state = support.arc_clone(self.parameters.bucket_parameters.global_state)
	parameters.canonical = self.parameters.bucket_parameters.tile_id.canonical
	return parameters
}

// The tile's source layer, which borrows the tile's layers; free it with
// `tile_layer_destroy`. The error lives in temp memory.
layout_cx_source_layer :: proc(self: ^Layout_Cx($S)) -> (layer: Tile_Layer, err: mln_style.Error) {
	return source_layer(self.parameters.tile_layers, self.layers[0].style.source_layer)
}

// What the leader's filter evaluates with apart from the feature: the
// tile's zoom, id and world and the style's global state. It borrows them:
// valid until the layout is made.
@(require_results)
layout_cx_filter_context :: proc(self: ^Layout_Cx($S)) -> mln_style.Evaluation_Context {
	parameters := self.parameters.bucket_parameters
	global_state := parameters.global_state
	return {
		zoom = layout_cx_zoom(self),
		canonical = &parameters.tile_id.canonical,
		world = &parameters.world,
		global_state = &global_state.global_state_map if global_state != nil else nil,
	}
}

// The features of `layer`, the tile's source layer, that the leader's
// filter selects, evaluated with `context_` (`layout_cx_filter_context`).
// Of a filter that reads the camera, it evaluates the part that doesn't
// (`mln_style.filter_tile_filter`), and placement the rest. Free the selection
// with `selection_destroy`; it borrows the leader's filter and what `context_`
// borrows.
layout_cx_select :: proc(
	self: ^Layout_Cx($S),
	layer: ^Tile_Layer,
	context_: mln_style.Evaluation_Context,
	allocator := context.allocator,
) -> Selection {
	Passes_Env :: struct {
		filter:   ^mln_style.Filter,
		context_: mln_style.Evaluation_Context,
	}
	leader := self.layers[0].style
	filter := mln_style.filter_tile_filter(&leader.filter)
	context_ := context_
	env := Passes_Env{filter, context_}
	passes :: proc(feature: ^mln_style.Geometry_Tile_Feature, env: ^Passes_Env) -> bool {
		feature_context := env.context_
		feature_context.feature = feature
		return mln_style.filter_evaluate(env.filter, &feature_context)
	}
	selected, selects := filter_groups_select(
		self.parameters.filter_groups,
		leader.source_layer,
		layer,
		filter,
		&context_,
		passes,
		&env,
		allocator,
	)
	dropped: ^Transformed_Features
	if edits := tile_layer_edits(layer); edits != nil && edits.has_drops {
		dropped = support.arc_clone(edits)
	}
	return {selected = selected if selects else nil, dropped = dropped, filter = filter, context_ = context_}
}

// Whether this style has sprite providers that may use raster scale hints.
@(require_results)
layout_cx_has_sprite_providers :: proc(self: ^Layout_Cx($S)) -> bool {
	return self.parameters.has_sprite_providers
}

// Asks for the style's image `id`, as `kind`. Copies `id`.
layout_cx_need_image :: proc(self: ^Layout_Cx($S), id: string, kind: Image_Store_Image_Type) {
	want := image_request(kind)
	if self.parameters.has_sprite_providers {
		want.scale = raster_scale_bucket(self.parameters.bucket_parameters.pixel_ratio)
	}
	image_dependencies_need(self.parameters.image_dependencies, id, want)
}

// Asks for the style's image `id` as an icon whose visibility placement reports,
// at the highest physical scale that its layout can draw it at. Copies `id`.
layout_cx_need_placed_icon :: proc(self: ^Layout_Cx($S), id: string, physical_scale: f32) {
	want := image_request(.Icon)
	if self.parameters.has_sprite_providers {
		want = image_request_placed_icon(raster_scale_bucket(physical_scale))
	}
	image_dependencies_need(self.parameters.image_dependencies, id, want)
}

// The features of a tile's source layer that a filter selects
// (`layout_cx_select`). Free it with `selection_destroy`.
Selection :: struct {
	// Which features matched where feature groups or an equality index
	// answered the filter; nil where it evaluates each feature.
	selected: Maybe(Selected), // Owned.
	// Sparse feature-transform edits containing dropped features, skipped by
	// `selection_candidates` / `selection_indexes` / `selection_may_select`.
	dropped:  ^Transformed_Features, // Strong; may be nil.
	filter:   ^mln_style.Filter, // Borrowed: valid until the layout is made.
	context_: mln_style.Evaluation_Context `debug:"context"`, // Borrowed: valid until the layout is made.
}

selection_destroy :: proc(self: ^Selection) {
	if selected, ok := &self.selected.?; ok {
		selected_destroy(selected)
	}
	support.arc_release(self.dropped)
	self^ = {}
}

// Iterates candidate feature indices of a `Selection` in ascending order:
// `for index in candidates_next(&it)`.
Candidates :: struct {
	iter:    Selected_Iter, // Borrowed: valid while the selection lives.
	dropped: ^Transformed_Features, // Borrowed: valid while the selection lives. May be nil.
}

candidates_next :: proc(self: ^Candidates) -> (index: int, ok: bool) {
	for candidate in selected_iter_next(&self.iter) {
		if self.dropped == nil || !transformed_features_is_dropped(self.dropped, candidate) {
			return candidate, true
		}
	}
	return 0, false
}

// Iterates the candidate feature indices of a layer of length `len_` in
// ascending order, skipping features already rejected by feature groups
// or an equality index, as well as features dropped by a feature transform.
// Borrows `self`.
selection_candidates :: proc(self: ^Selection, len_: int) -> Candidates {
	iter: Selected_Iter = support.Range(int){0, len_}
	if selected, ok := &self.selected.?; ok {
		iter = selected_candidates(selected, len_)
	}
	return {iter = iter, dropped = self.dropped}
}

// The indexes of the selected features of `layer`, in feature order,
// decoding only those that the filter evaluates. Returns memory from
// `allocator`; free it with `delete`. The error lives in temp memory.
selection_indexes :: proc(
	self: ^Selection,
	layer: ^Tile_Layer,
	allocator := context.allocator,
) -> (
	indexes: [dynamic]int,
	err: mln_style.Error,
) {
	candidates := selection_candidates(self, tile_layer_len(layer))
	indexes = make([dynamic]int, allocator)
	if self.selected != nil || self.filter.expression == nil {
		for index in candidates_next(&candidates) {
			append(&indexes, index)
		}
		return indexes, nil
	}
	for i in candidates_next(&candidates) {
		feature, feature_err := tile_layer_feature(layer, i, allocator)
		if feature_err != nil {
			delete(indexes)
			return nil, error_from_tile_error(feature_err)
		}
		evaluate: {
			// Each feature's evaluation gives its temp memory back.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
			if selection_evaluates(self, &feature.geometry_tile_feature) {
				append(&indexes, i)
			}
		}
		tile_data_feature_destroy(&feature)
	}
	return indexes, nil
}

// Whether the filter may select the feature at `index`: false for one
// that its feature group's evaluation rejected or a transform dropped,
// which needn't decode.
@(require_results)
selection_may_select :: proc(self: ^Selection, index: int) -> bool {
	if self.dropped != nil && transformed_features_is_dropped(self.dropped, index) {
		return false
	}
	selected, ok := &self.selected.?
	return !ok || selected_contains(selected, index)
}

// Whether the filter selects `feature`, a feature that it
// `selection_may_select`.
@(require_results)
selection_selects :: proc(self: ^Selection, feature: ^mln_style.Geometry_Tile_Feature) -> bool {
	return self.selected != nil || selection_evaluates(self, feature)
}

// Whether the filter selects `feature`, evaluated on it: for a feature
// that isn't one of the selection's layer.
@(require_results)
selection_evaluates :: proc(self: ^Selection, feature: ^mln_style.Geometry_Tile_Feature) -> bool {
	feature_context := self.context_
	feature_context.feature = feature
	return mln_style.filter_evaluate(self.filter, &feature_context)
}

// What a layout reads and writes while it builds its bucket. Stack-built;
// never stored.
Build_Cx :: struct($S: typeid) {
	layers:             []^Evaluated_Layer(S), // Borrowed: valid until the bucket is built.
	parameters:         ^Bucket_Parameters, // Borrowed: valid until the bucket is built.
	first_load:         bool,
	// The tile's layers, which the group's leader names its own of.
	tile_layers:        ^Tile_Layers, // Borrowed: valid until the bucket is built.
	resolved:           ^Resolved, // Borrowed: valid until the bucket is built. May be nil.
	feature_index:      ^Feature_Index_Builder, // Borrowed: valid until the bucket is built.
	image_dependencies: ^Image_Dependencies, // Borrowed: valid until the bucket is built.
}

// Raises what is asked for an icon whose final size depends on resolved
// resources, such as the text that it stretches to fit. Copies `id`.
build_cx_need_placed_icon :: proc(self: ^Build_Cx($S), id: string, physical_scale: f32) {
	image_dependencies_need(
		self.image_dependencies,
		id,
		image_request_placed_icon(raster_scale_bucket(physical_scale)),
	)
}

// The group's layers by id, the first of each id kept: `layers_by_id` of the
// group. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(require_results)
build_cx_layers_by_id :: proc(
	self: ^Build_Cx($S),
	allocator := context.allocator,
) -> mln_style.Sorted_Map(string, ^Evaluated_Layer(S)) {
	return layers_by_id(self.layers, allocator)
}

// The tile's zoom.
@(private, require_results)
build_cx_zoom :: proc(self: ^Build_Cx($S)) -> f32 {
	return f32(self.parameters.tile_id.overscaled_z)
}

// No positions, for a build without resolved patterns. Never written.
@(private = "file")
no_patterns: Image_Positions

// The null value, for vertices without a formatted section. Never written.
@(private = "file")
no_section: mln_style.Expression_Value = mln_style.Expression_Value_Null{}

// Where the resolved patterns are, or none. Borrowed: valid until the bucket
// is built.
@(require_results)
build_cx_pattern_positions :: proc(self: ^Build_Cx($S)) -> ^Image_Positions {
	return &self.resolved.patterns if self.resolved != nil else &no_patterns
}

// The tile's source layer, which borrows the tile's layers; free it with
// `tile_layer_destroy`. The error lives in temp memory.
build_cx_source_layer :: proc(self: ^Build_Cx($S)) -> (layer: Tile_Layer, err: mln_style.Error) {
	return source_layer(self.tile_layers, self.layers[0].style.source_layer)
}

// Binders of type `P` for each layer of the group, of its evaluated paint
// values at the tile's zoom. The paint values of `binders_type` must be those
// of the group's layers. Returns memory from `allocator`; free it with
// `layer_binders_destroy`.
@(require_results)
build_cx_binders :: proc(
	self: ^Build_Cx($S),
	binders_type: ^Paint_Binders_Type($P, $V),
	allocator := context.allocator,
) -> Layer_Binders(P) {
	return layer_binders_make(binders_type, self.layers, build_cx_zoom(self), allocator)
}

// Writes the paint of `feature`, the feature at `index`, into the records of
// `binders` added since the last call. `length` counts all paint records so far,
// one per vertex, or one per feature for indexed paint. `section` is
// the formatted section of the feature's text that the vertices draw, which a
// property's `["get", ..]` of the section reads; `patterns` the feature's
// patterns by layer, which the values take where the resolved patterns put
// them. A layer whose vertices draw neither passes nil for both.
build_cx_populate :: proc(
	self: ^Build_Cx($S),
	binders: ^Layer_Binders($P),
	binders_type: ^Paint_Binders_Type(P, $V),
	index: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	length: int,
	section: ^mln_style.Expression_Value,
	patterns: ^Pattern_Layer_Map,
) {
	positions := build_cx_pattern_positions(self) if patterns != nil else &no_patterns
	section_ := section if section != nil else &no_section
	layer_binders_populate(
		binders,
		binders_type,
		Populate_Context {
			feature = feature,
			length = length,
			index = index,
			pattern_positions = positions,
			canonical = &self.parameters.tile_id.canonical,
			world = &self.parameters.world,
			formatted_section = section_,
		},
		patterns,
	)
}

// Adds `geometry`, the geometry of the feature at `index`, to the
// tile's feature index, which queries search. A layer type that places
// its features leaves them out: queries find what placement shows.
build_cx_index :: proc(self: ^Build_Cx($S), index: int, geometry: ^mln_style.Tile_Feature_Geometry_Collection) {
	leader := self.layers[0].style
	feature_index_builder_insert(self.feature_index, geometry, index, leader.source_layer, leader.id)
}

// The group's layers by id, the first of each id kept. The keys are copies and
// the values new references. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
layers_by_id :: proc(
	group: []^Evaluated_Layer($S),
	allocator := context.allocator,
) -> mln_style.Sorted_Map(string, ^Evaluated_Layer(S)) {
	layers := mln_style.sorted_map_make(
		string,
		^Evaluated_Layer(S),
		proc(id: ^string) {delete(id^)},
		proc(layer: ^^Evaluated_Layer(S)) {support.arc_release(layer^)},
		allocator = allocator,
	)
	for layer in group {
		// The key is copied only for a layer that the map takes.
		mln_style.sorted_map_get_or_insert_with(
			&layers,
			layer.style.id,
			proc(layer: ^Evaluated_Layer(S)) -> ^Evaluated_Layer(S) {return support.arc_clone(layer)},
			layer,
		)
	}
	return layers
}
