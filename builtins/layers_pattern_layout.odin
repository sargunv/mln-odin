package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A pattern layout lays out the features of a layer type whose spec says how it
// reads patterns and sort keys; the fill and line specs are below. A layout
// that sorts its features by key, which the spec's `sorted` asks for, sorts
// them once it has accepted them all.
//
// A `mln_engine.Tile_Layer` borrows its tile data, so the layout keeps feature
// indices and gets the features when it builds the bucket.

// The features that a layout selected. Only sorting and data-driven patterns
// need more than their indexes.
@(private = "file")
Features :: union #no_nil {
	[dynamic]int, // Owned.
	[dynamic]Pattern_Feature, // Owned.
}

@(private = "file")
features_destroy :: proc(self: ^Features) {
	switch &features in self {
	case [dynamic]int:
		delete(features)
	case [dynamic]Pattern_Feature:
		support.destroy_list(&features, pattern_feature_destroy)
	}
	self^ = {}
}

// A selected feature with what the layout evaluated of it. Free it with
// `pattern_feature_destroy`.
@(private)
Pattern_Feature :: struct {
	i:        int,
	sort_key: f32,
	patterns: mln_engine.Pattern_Layer_Map, // Owned, with its keys and values, from the map's allocator.
}

// Returns memory from `allocator`; free it with `pattern_feature_destroy`.
@(private, require_results)
pattern_feature_clone :: proc(self: ^Pattern_Feature, allocator := context.allocator) -> Pattern_Feature {
	patterns := make(mln_engine.Pattern_Layer_Map, allocator)
	for layer_id, &pattern in self.patterns {
		patterns[strings.clone(layer_id, allocator)] = mln_engine.pattern_dependency_clone(&pattern, allocator)
	}
	return {i = self.i, sort_key = self.sort_key, patterns = patterns}
}

@(private)
pattern_feature_destroy :: proc(self: ^Pattern_Feature) {
	for layer_id, &pattern in self.patterns {
		delete(layer_id, self.patterns.allocator)
		mln_engine.pattern_dependency_destroy(&pattern, self.patterns.allocator)
	}
	delete(self.patterns)
	self^ = {}
}

// A spec, the parameter `S` of a `Pattern_Layout`, is a marker struct, never a
// value, whose fields' types are:
//
// - `type`: the marker of the style half of the layer type that the layout lays
//   out (T below).
// - `bucket`: the bucket (B below).
// - `layout`: the layout properties (Y below), whose memory is from
//   `context.allocator`.
//
// It implements these proc groups, whose members take the marker first:
//
// - `pattern_layout_spec_evaluate_layout(S, layer: ^mln_engine.Evaluated_Layer(T),
//   parameters: ^mln_style.Property_Evaluation_Parameters) -> Y`.
// - `pattern_layout_spec_pattern_property(S, layer) ->
//   ^mln_style.Evaluated(mln_style.Expression_Image)`, borrowed from `layer`.
// - `pattern_layout_spec_draws(S, feature: ^mln_style.Geometry_Tile_Feature) ->
//   bool`: whether the layer type draws `feature`'s kind of geometry. A feature
//   it doesn't draw stays out of the bucket and the feature index.
// - `pattern_layout_spec_sorted(S, leader) -> bool`: whether the layout of a
//   group led by `leader` sorts its features by key (see the file comment).
// - `pattern_layout_spec_sort_key(S, layout: ^Y, feature, zoom: f64, canonical:
//   ^mln_style.Canonical_Tile_ID, world: ^mln_style.World_Mapping) -> f32`: the
//   sort key of `feature`, in the tile `canonical` of the world square of
//   `world`, at `zoom`.
// - `pattern_layout_spec_create_bucket(S, layout: ^Y, cx: ^mln_engine.Build_Cx(T))
//   -> B`: the bucket of the layout, with no features yet, in memory from
//   `context.allocator`.
// - `pattern_layout_spec_add_feature(S, bucket: ^B, cx, index: int, feature,
//   geometry: ^mln_style.Tile_Feature_Geometry_Collection, patterns:
//   ^mln_engine.Pattern_Layer_Map, tessellator: ^Tessellator)`: adds `feature`
//   to `bucket` and indexes the geometry it draws for queries.
// - `pattern_layout_spec_finish(S, bucket: ^B) -> bool`: finishes the layout of
//   `bucket` once it has all its features, and returns whether it has anything to
//   draw.
// - `pattern_layout_spec_record_sdf_pattern(S, bucket: ^B, layer_id: string, sdf:
//   bool)`: records whether the layer `layer_id` draws a pattern that is an SDF
//   image.
// - `pattern_layout_spec_destroy_layout(S, layout: ^Y, allocator)`: frees the
//   layout.

// The layout of a group of layers of the spec `S`. Free it with
// `pattern_layout_destroy`.
@(private)
Pattern_Layout :: struct($S: typeid) {
	features:  Features, // Owned.
	// The zero value without features.
	layout:    intrinsics.type_field_type(S, "layout"), // Owned, from `allocator`.
	allocator: runtime.Allocator,
}

@(private)
pattern_layout_destroy :: proc(self: ^Pattern_Layout($S)) {
	features_destroy(&self.features)
	pattern_layout_spec_destroy_layout(S, &self.layout, self.allocator)
	self^ = {}
}

// The layout type of the spec `S`, of the layer type of `style` and with
// buckets of `bucket_type`. Each spec declares its table with it.
@(private, require_results)
pattern_layout_type :: proc "contextless" (
	$S: typeid,
	style: ^mln_style.Style_Layer_Type_Type($T),
	bucket_type: ^mln_engine.Bucket_Type($B),
) -> mln_engine.Layout_Type(Pattern_Layout(S), T, B) where T ==
	intrinsics.type_field_type(S, "type"),
	B ==
	intrinsics.type_field_type(S, "bucket") {
	return {
		style = style,
		bucket_type = bucket_type,
		needs_resources = proc(group: []^mln_engine.Evaluated_Layer(T)) -> bool {
			return uses_pattern(S, group)
		},
		new = proc(cx: ^mln_engine.Layout_Cx(T)) -> (layout: Pattern_Layout(S), err: mln_style.Error) {
			return pattern_layout_make(S, cx)
		},
		build = proc(
			self: Pattern_Layout(S),
			cx: ^mln_engine.Build_Cx(T),
		) -> (
			bucket: B,
			ok: bool,
			err: mln_style.Error,
		) {
			return pattern_layout_build(self, cx)
		},
		destroy = proc(self: ^Pattern_Layout(S)) {pattern_layout_destroy(self)},
	}
}

// Selects the features and records the patterns they need. The layout's memory
// is from `context.allocator`; free it with `pattern_layout_destroy`. The error
// lives in temp memory.
@(private = "file")
pattern_layout_make :: proc(
	$S: typeid,
	cx: ^mln_engine.Layout_Cx($T),
) -> (
	layout: Pattern_Layout(S),
	err: mln_style.Error,
) where T ==
	intrinsics.type_field_type(S, "type") {
	group := cx.layers
	sorted := pattern_layout_spec_sorted(S, group[0])
	tile_layer := mln_engine.layout_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&tile_layer)
	available_images := cx.parameters.available_images
	unavailable_images := cx.parameters.unavailable_images
	zoom := mln_engine.layout_cx_zoom(cx)
	canonical := cx.parameters.bucket_parameters.tile_id.canonical
	world := &cx.parameters.bucket_parameters.world
	parameters := mln_engine.layout_cx_parameters(cx)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	layout.allocator = context.allocator

	Data_Driven :: struct {
		layer_id: string, // Borrowed from the group.
		pattern:  ^mln_style.Evaluated(mln_style.Expression_Image), // Borrowed from the group.
	}
	data_driven := make([dynamic]Data_Driven)
	defer delete(data_driven)
	for layer_properties in group {
		pattern_property := pattern_layout_spec_pattern_property(S, layer_properties)
		if mln_style.evaluated_is_constant(pattern_property) {
			pattern := mln_style.evaluated_faded(pattern_property)
			if pattern.to.image_id != "" {
				mln_engine.layout_cx_need_image(cx, pattern.to.image_id, .Pattern)
				mln_engine.layout_cx_need_image(cx, pattern.from.image_id, .Pattern)
			}
		} else {
			append(&data_driven, Data_Driven{layer_properties.style.id, pattern_property})
		}
	}
	context_ := mln_engine.layout_cx_filter_context(cx)
	selection := mln_engine.layout_cx_select(cx, &tile_layer, context_)
	defer mln_engine.selection_destroy(&selection)
	if !sorted && len(data_driven) == 0 {
		indexes, indexes_err := mln_engine.selection_indexes(&selection, &tile_layer)
		if indexes_err != nil {
			pattern_layout_destroy(&layout)
			return {}, indexes_err
		}
		if len(indexes) != 0 {
			layout.layout = pattern_layout_spec_evaluate_layout(S, group[0], &parameters)
		}
		layout.features = indexes
		return layout, nil
	}

	features := make([dynamic]Pattern_Feature)
	candidates := mln_engine.selection_candidates(&selection, mln_engine.tile_layer_len(&tile_layer))
	for i in mln_engine.candidates_next(&candidates) {
		feature, feature_err := mln_engine.tile_layer_feature(&tile_layer, i)
		if feature_err != nil {
			support.destroy_list(&features, pattern_feature_destroy)
			pattern_layout_destroy(&layout)
			return {}, mln_engine.error_from_tile_error(feature_err)
		}
		defer mln_engine.tile_data_feature_destroy(&feature)
		if !pattern_layout_spec_draws(S, &feature.geometry_tile_feature) ||
		   !mln_engine.selection_selects(&selection, &feature.geometry_tile_feature) {
			continue
		}
		if len(features) == 0 {
			layout.layout = pattern_layout_spec_evaluate_layout(S, group[0], &parameters)
		}
		pattern_dependency_map := make(mln_engine.Pattern_Layer_Map)
		for layer in data_driven {
			patterns: [3]mln_style.Faded(mln_style.Expression_Image)
			defer for &pattern in patterns {
				mln_style.faded_destroy(&pattern)
			}
			for at, k in ([3]f64{zoom - 1.0, zoom, zoom + 1.0}) {
				feature_context := mln_style.Evaluation_Context {
					zoom               = at,
					feature            = &feature.geometry_tile_feature,
					available_images   = available_images,
					unavailable_images = unavailable_images,
					canonical          = &canonical,
					world              = world,
				}
				patterns[k] = mln_style.evaluated_evaluate_faded(layer.pattern, &feature_context)
			}

			// An empty pattern name means no pattern, so it is not an
			// image dependency.
			for &pattern in patterns {
				if !mln_style.expression_image_is_empty(&pattern.to) {
					mln_engine.layout_cx_need_image(cx, pattern.to.image_id, .Pattern)
				}
			}
			if layer.layer_id not_in pattern_dependency_map {
				pattern_dependency_map[strings.clone(layer.layer_id)] = {
					min = strings.clone(patterns[0].to.image_id),
					mid = strings.clone(patterns[1].to.image_id),
					max = strings.clone(patterns[2].to.image_id),
				}
			}
		}

		sort_key := f32(0.0)
		if sorted {
			sort_key = pattern_layout_spec_sort_key(
				S,
				&layout.layout,
				&feature.geometry_tile_feature,
				zoom,
				&canonical,
				world,
			)
		}
		append(&features, Pattern_Feature{i = i, sort_key = sort_key, patterns = pattern_dependency_map})
	}
	if sorted {
		sort_by_sort_key(features[:], proc(f: ^Pattern_Feature) -> f32 {return f.sort_key})
	}

	layout.features = features
	return layout, nil
}

// Takes ownership of `self` on every path. The bucket's memory is from
// `context.allocator`; `ok` is false for one with nothing to draw. The error
// lives in temp memory.
@(private = "file")
pattern_layout_build :: proc(
	self: Pattern_Layout($S),
	cx: ^mln_engine.Build_Cx($T),
) -> (
	bucket: intrinsics.type_field_type(S, "bucket"),
	ok: bool,
	err: mln_style.Error,
) where T ==
	intrinsics.type_field_type(S, "type") {
	self := self
	defer pattern_layout_destroy(&self)
	switch features in self.features {
	case [dynamic]int:
		if len(features) == 0 {
			return {}, false, nil
		}
	case [dynamic]Pattern_Feature:
		if len(features) == 0 {
			return {}, false, nil
		}
	}
	pattern_positions := mln_engine.build_cx_pattern_positions(cx)
	source_layer := mln_engine.build_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&source_layer)
	built := pattern_layout_spec_create_bucket(S, &self.layout, cx)

	for layer_properties in cx.layers {
		layer_id := layer_properties.style.id
		pattern_property := pattern_layout_spec_pattern_property(S, layer_properties)
		if mln_style.evaluated_is_constant(pattern_property) {
			pattern := mln_style.evaluated_faded(pattern_property)
			from, to := pattern.from.image_id, pattern.to.image_id
			record_sdf_pattern(S, &built, pattern_positions, layer_id, from)
			record_sdf_pattern(S, &built, pattern_positions, layer_id, to)
		}
	}

	tessellator := shared_tessellator_take()
	defer shared_tessellator_put(&tessellator)
	build_err: mln_style.Error
	switch &features in self.features {
	case [dynamic]int:
		none: mln_engine.Pattern_Layer_Map
		for i in features {
			build_err = pattern_layout_build_feature(S, &built, cx, &source_layer, i, &none, &tessellator)
			if build_err != nil {
				break
			}
		}
	case [dynamic]Pattern_Feature:
		for &feature in features {
			build_err = pattern_layout_build_feature(
				S,
				&built,
				cx,
				&source_layer,
				feature.i,
				&feature.patterns,
				&tessellator,
			)
			if build_err != nil {
				break
			}
		}
	}
	if build_err != nil {
		pattern_bucket_destroy(&built)
		return {}, false, build_err
	}
	if !pattern_layout_spec_finish(S, &built) {
		pattern_bucket_destroy(&built)
		return {}, false, nil
	}
	return built, true, nil
}

// Records whether the image `image_id`, which the layer `layer_id` draws, is an
// SDF image, if it was resolved.
@(private = "file")
record_sdf_pattern :: proc(
	$S: typeid,
	bucket: ^$B,
	pattern_positions: ^mln_engine.Image_Positions,
	layer_id, image_id: string,
) {
	if position, ok := pattern_positions[image_id]; ok {
		pattern_layout_spec_record_sdf_pattern(S, bucket, layer_id, position.sdf)
	}
}

// Adds the feature at `i` of `source_layer`, with the `patterns` of its layers,
// to `bucket`, if the layer type draws its kind of geometry. The error lives in
// temp memory.
@(private = "file")
pattern_layout_build_feature :: proc(
	$S: typeid,
	bucket: ^$B,
	cx: ^mln_engine.Build_Cx($T),
	source_layer: ^mln_engine.Tile_Layer,
	i: int,
	patterns: ^mln_engine.Pattern_Layer_Map,
	tessellator: ^Tessellator,
) -> mln_style.Error {
	pattern_positions := mln_engine.build_cx_pattern_positions(cx)
	feature, feature_err := mln_engine.tile_layer_feature(source_layer, i)
	if feature_err != nil {
		return mln_engine.error_from_tile_error(feature_err)
	}
	defer mln_engine.tile_data_feature_destroy(&feature)
	if !pattern_layout_spec_draws(S, &feature.geometry_tile_feature) {
		return nil
	}
	// The geometry decodes into temp memory: given back after each feature, but
	// for an error, which lives there.
	temp: runtime.Arena_Temp
	if context.allocator != context.temp_allocator {
		temp = runtime.default_temp_allocator_temp_begin()
	}
	geometries, geometry_err := mln_engine.tile_data_feature_geometry(&feature)
	if geometry_err != nil {
		if temp.arena != nil {
			runtime.arena_temp_ignore(temp)
		}
		return mln_engine.error_from_tile_error(geometry_err)
	}
	defer runtime.default_temp_allocator_temp_end(temp)

	for layer_id, pattern in patterns {
		record_sdf_pattern(S, bucket, pattern_positions, layer_id, pattern.min)
		record_sdf_pattern(S, bucket, pattern_positions, layer_id, pattern.mid)
		record_sdf_pattern(S, bucket, pattern_positions, layer_id, pattern.max)
	}

	pattern_layout_spec_add_feature(
		S,
		bucket,
		cx,
		i,
		&feature.geometry_tile_feature,
		geometries,
		patterns,
		tessellator,
	)
	return nil
}

// Destroys a spec's bucket.
@(private = "file")
pattern_bucket_destroy :: proc {
	fill_bucket_destroy,
	line_bucket_destroy,
	fill_extrusion_bucket_destroy,
}

// The pattern layout spec of the fill layer type: a marker, never a value.
@(private)
Fill_Layout_Spec :: struct {
	type:   mln_style.Fill,
	bucket: Fill_Bucket,
	layout: mln_style.Fill_Layout_Properties(.Possibly_Evaluated),
}

// The layout of the fill layer type. Not written after start.
@(private)
fill_pattern_layout_type := pattern_layout_type(Fill_Layout_Spec, &mln_style.fill_style_layer_type, &fill_bucket_type)

// impl(PatternLayoutSpec)
@(private, require_results)
fill_layout_spec_evaluate_layout :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill),
	parameters: ^mln_style.Property_Evaluation_Parameters,
) -> mln_style.Fill_Layout_Properties(.Possibly_Evaluated) where S ==
	Fill_Layout_Spec {
	return mln_style.fill_layout_properties_evaluate(&layer.style.layout, parameters)
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_layout_spec_pattern_property :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill),
) -> ^mln_style.Evaluated(mln_style.Expression_Image) where S ==
	Fill_Layout_Spec {
	return &layer.paint.fill_pattern
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_layout_spec_draws :: proc(
	$S: typeid,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> bool where S ==
	Fill_Layout_Spec {
	return true
}

// Whether the leader's unevaluated layout sets `fill-sort-key`.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_layout_spec_sorted :: proc(
	$S: typeid,
	leader: ^mln_engine.Evaluated_Layer(mln_style.Fill),
) -> bool where S ==
	Fill_Layout_Spec {
	return !mln_style.property_value_is_undefined(&leader.style.layout.fill_sort_key)
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_layout_spec_sort_key :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Layout_Properties(.Possibly_Evaluated),
	feature: ^mln_style.Geometry_Tile_Feature,
	zoom: f64,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> f32 where S ==
	Fill_Layout_Spec {
	context_ := mln_style.Evaluation_Context {
		zoom      = zoom,
		feature   = feature,
		canonical = canonical,
		world     = world,
	}
	return mln_style.evaluated_evaluate(&layout.fill_sort_key, &context_)
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_layout_spec_create_bucket :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Layout_Properties(.Possibly_Evaluated),
	cx: ^mln_engine.Build_Cx(mln_style.Fill),
) -> Fill_Bucket where S ==
	Fill_Layout_Spec {
	// Layers that differ in whether they round or outline lay out apart.
	layers := cx.layers
	rounds_corners := len(layers) != 0 && mln_style.rounds_corners(layers[0].style)
	needs_outlines := false
	for layer in layers {
		if mln_style.needs_outlines(layer.style) {
			needs_outlines = true
			break
		}
	}
	units_per_meter := 0.0
	if rounds_corners {
		units_per_meter = tile_units_per_ground_meter(&cx.parameters.world, cx.parameters.tile_id.canonical)
	}
	return fill_bucket_make(
		mln_engine.build_cx_binders(cx, &fill_binders_type),
		cx.parameters.subdivision_granularity,
		rounds_corners,
		needs_outlines,
		units_per_meter,
	)
}

// impl(PatternLayoutSpec)
@(private)
fill_layout_spec_add_feature :: proc(
	$S: typeid,
	bucket: ^Fill_Bucket,
	cx: ^mln_engine.Build_Cx(mln_style.Fill),
	index: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	patterns: ^mln_engine.Pattern_Layer_Map,
	tessellator: ^Tessellator,
) where S ==
	Fill_Layout_Spec {
	mln_engine.build_cx_index(cx, index, geometry)
	length, has_row := fill_bucket_add_geometry(bucket, geometry, cx.parameters.tile_id.canonical, tessellator)
	if has_row {
		mln_engine.build_cx_populate(
			cx,
			&bucket.paint_property_binders,
			&fill_binders_type,
			index,
			feature,
			length,
			nil,
			patterns,
		)
	}
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_layout_spec_finish :: proc($S: typeid, bucket: ^Fill_Bucket) -> bool where S == Fill_Layout_Spec {
	fill_bucket_finish(bucket)
	return fill_bucket_has_data(bucket)
}

// impl(PatternLayoutSpec)
@(private)
fill_layout_spec_record_sdf_pattern :: proc(
	$S: typeid,
	bucket: ^Fill_Bucket,
	layer_id: string,
	sdf: bool,
) where S ==
	Fill_Layout_Spec {
	fill_bucket_record_sdf_pattern(bucket, layer_id, sdf)
}

// impl(PatternLayoutSpec)
@(private)
fill_layout_spec_destroy_layout :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Layout_Properties(.Possibly_Evaluated),
	allocator := context.allocator,
) where S ==
	Fill_Layout_Spec {
	mln_style.fill_layout_properties_destroy(layout, allocator)
}

// The pattern layout spec of the line layer type: a marker, never a value.
@(private)
Line_Layout_Spec :: struct {
	type:   mln_style.Line,
	bucket: Line_Bucket,
	layout: mln_style.Line_Layout_Properties(.Possibly_Evaluated),
}

// The layout of the line layer type. Not written after start.
@(private)
line_pattern_layout_type := pattern_layout_type(Line_Layout_Spec, &mln_style.line_style_layer_type, &line_bucket_type)

// impl(PatternLayoutSpec)
@(private, require_results)
line_layout_spec_evaluate_layout :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Line),
	parameters: ^mln_style.Property_Evaluation_Parameters,
) -> mln_style.Line_Layout_Properties(.Possibly_Evaluated) where S ==
	Line_Layout_Spec {
	return mln_style.line_layout_properties_evaluate(&layer.style.layout, parameters)
}

// impl(PatternLayoutSpec)
@(private, require_results)
line_layout_spec_pattern_property :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Line),
) -> ^mln_style.Evaluated(mln_style.Expression_Image) where S ==
	Line_Layout_Spec {
	return &layer.paint.line_pattern
}

// impl(PatternLayoutSpec)
@(private, require_results)
line_layout_spec_draws :: proc(
	$S: typeid,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> bool where S ==
	Line_Layout_Spec {
	return true
}

// Whether the leader's unevaluated layout sets `line-sort-key`.
// impl(PatternLayoutSpec)
@(private, require_results)
line_layout_spec_sorted :: proc(
	$S: typeid,
	leader: ^mln_engine.Evaluated_Layer(mln_style.Line),
) -> bool where S ==
	Line_Layout_Spec {
	return !mln_style.property_value_is_undefined(&leader.style.layout.line_sort_key)
}

// impl(PatternLayoutSpec)
@(private, require_results)
line_layout_spec_sort_key :: proc(
	$S: typeid,
	layout: ^mln_style.Line_Layout_Properties(.Possibly_Evaluated),
	feature: ^mln_style.Geometry_Tile_Feature,
	zoom: f64,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> f32 where S ==
	Line_Layout_Spec {
	context_ := mln_style.Evaluation_Context {
		zoom      = zoom,
		feature   = feature,
		canonical = canonical,
		world     = world,
	}
	return mln_style.evaluated_evaluate(&layout.line_sort_key, &context_)
}

// Clones `layout`, which the bucket keeps.
// impl(PatternLayoutSpec)
@(private, require_results)
line_layout_spec_create_bucket :: proc(
	$S: typeid,
	layout: ^mln_style.Line_Layout_Properties(.Possibly_Evaluated),
	cx: ^mln_engine.Build_Cx(mln_style.Line),
) -> Line_Bucket where S ==
	Line_Layout_Spec {
	// Both cross-faded properties trigger layout when they change.
	patterned := false
	for layer in cx.layers {
		paint := &layer.style.paint
		patterned |=
			!mln_style.property_value_is_undefined(&paint.line_pattern.value) ||
			!mln_style.property_value_is_undefined(&paint.line_dasharray.value)
	}
	return line_bucket_make(
		mln_style.line_layout_properties_clone(layout),
		mln_engine.build_cx_binders(cx, &line_binders_type),
		cx.parameters.tile_id,
		cx.parameters.subdivision_granularity,
		patterned,
	)
}

// impl(PatternLayoutSpec)
@(private)
line_layout_spec_add_feature :: proc(
	$S: typeid,
	bucket: ^Line_Bucket,
	cx: ^mln_engine.Build_Cx(mln_style.Line),
	index: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	patterns: ^mln_engine.Pattern_Layer_Map,
	tessellator: ^Tessellator,
) where S ==
	Line_Layout_Spec {
	mln_engine.build_cx_index(cx, index, geometry)
	line_bucket_add_geometry(
		bucket,
		geometry,
		feature,
		&cx.parameters.tile_id.canonical,
		&cx.parameters.world,
		tessellator,
	)
	if length, has_row := line_bucket_finish_feature(bucket); has_row {
		mln_engine.build_cx_populate(
			cx,
			&bucket.paint_property_binders,
			&line_binders_type,
			index,
			feature,
			length,
			nil,
			patterns,
		)
	}
}

// impl(PatternLayoutSpec)
@(private, require_results)
line_layout_spec_finish :: proc($S: typeid, bucket: ^Line_Bucket) -> bool where S == Line_Layout_Spec {
	return line_bucket_has_data(bucket)
}

// impl(PatternLayoutSpec)
@(private)
line_layout_spec_record_sdf_pattern :: proc(
	$S: typeid,
	bucket: ^Line_Bucket,
	layer_id: string,
	sdf: bool,
) where S ==
	Line_Layout_Spec {

}

// impl(PatternLayoutSpec)
@(private)
line_layout_spec_destroy_layout :: proc(
	$S: typeid,
	layout: ^mln_style.Line_Layout_Properties(.Possibly_Evaluated),
	allocator := context.allocator,
) where S ==
	Line_Layout_Spec {
	mln_style.line_layout_properties_destroy(layout, allocator)
}

// Whether a layer of `group` uses its `*-pattern` property, so that the
// group's layout needs images.
@(private, require_results)
uses_pattern :: proc(
	$S: typeid,
	group: []^mln_engine.Evaluated_Layer($T),
) -> bool where T ==
	intrinsics.type_field_type(S, "type") {
	for layer_properties in group {
		pattern_property := pattern_layout_spec_pattern_property(S, layer_properties)
		if !mln_style.evaluated_is_constant(pattern_property) ||
		   mln_style.evaluated_faded(pattern_property).to.image_id != "" {
			return true
		}
	}
	return false
}
