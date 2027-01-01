package mln_builtins

import "base:runtime"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// The layout keeps the indices (and sort keys) of the features its filter
// accepted and gets the features again from the source layer when it
// builds the bucket.

// A feature the filter accepted, by index (see the file comment).
@(private)
Circle_Feature :: struct {
	i:        int,
	sort_key: f32,
}

// The features a tile's circles draw, in `circle-sort-key` order. Free it with
// `circle_layout_destroy`.
@(private)
Circle_Layout :: struct {
	features: [dynamic]Circle_Feature, // Owned.
}

@(private = "file")
circle_layout_destroy :: proc(self: ^Circle_Layout) {
	delete(self.features)
	self^ = {}
}

// The table of `Circle_Layout`. Not written after start.
@(private)
circle_layout_type := mln_engine.Layout_Type(Circle_Layout, mln_style.Circle, Circle_Bucket) {
	style       = &mln_style.circle_style_layer_type,
	bucket_type = &circle_bucket_type,
	new         = circle_layout_make,
	build       = circle_layout_build,
	destroy     = circle_layout_destroy,
}

// The layout's memory is from `context.allocator`; the error lives in temp
// memory.
@(private = "file")
circle_layout_make :: proc(
	cx: ^mln_engine.Layout_Cx(mln_style.Circle),
) -> (
	layout: Circle_Layout,
	err: mln_style.Error,
) {
	zoom := mln_engine.layout_cx_zoom(cx)
	canonical := cx.parameters.bucket_parameters.tile_id.canonical
	world := &cx.parameters.bucket_parameters.world
	unevaluated_layout := &cx.layers[0].style.layout
	sort_features_by_key := !mln_style.property_value_is_undefined(&unevaluated_layout.circle_sort_key)
	parameters := mln_engine.layout_cx_parameters(cx)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	evaluated := mln_style.circle_layout_properties_evaluate(unevaluated_layout, &parameters)
	defer mln_style.circle_layout_properties_destroy(&evaluated)
	sort_key_property := &evaluated.circle_sort_key

	tile_layer := mln_engine.layout_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&tile_layer)
	context_ := mln_engine.layout_cx_filter_context(cx)
	selection := mln_engine.layout_cx_select(cx, &tile_layer, context_)
	defer mln_engine.selection_destroy(&selection)
	features := make([dynamic]Circle_Feature)
	candidates := mln_engine.selection_candidates(&selection, mln_engine.tile_layer_len(&tile_layer))
	for i in mln_engine.candidates_next(&candidates) {
		feature, feature_err := mln_engine.tile_layer_feature(&tile_layer, i)
		if feature_err != nil {
			delete(features)
			return {}, mln_engine.error_from_tile_error(feature_err)
		}
		defer mln_engine.tile_data_feature_destroy(&feature)
		if !mln_engine.selection_selects(&selection, &feature.geometry_tile_feature) {
			continue
		}
		sort_key := f32(0.0)
		if sort_features_by_key {
			feature_context := mln_style.Evaluation_Context {
				zoom      = zoom,
				feature   = &feature.geometry_tile_feature,
				canonical = &canonical,
				world     = world,
			}
			sort_key = mln_style.evaluated_evaluate(sort_key_property, &feature_context)
		}
		append(&features, Circle_Feature{i = i, sort_key = sort_key})
	}
	if sort_features_by_key {
		sort_by_sort_key(features[:], proc(f: ^Circle_Feature) -> f32 {return f.sort_key})
	}

	return {features = features}, nil
}

// `ok` is false where the tile has no circle to draw. Takes ownership of `self`
// on every path. The bucket's memory is from `context.allocator`; the error
// lives in temp memory.
@(private = "file")
circle_layout_build :: proc(
	self: Circle_Layout,
	cx: ^mln_engine.Build_Cx(mln_style.Circle),
) -> (
	bucket: Circle_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	self := self
	defer circle_layout_destroy(&self)
	if len(self.features) == 0 {
		return {}, false, nil
	}
	source_layer := mln_engine.build_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&source_layer)
	built := circle_bucket_default()
	defer if !ok {
		circle_bucket_destroy(&built)
	}
	mln_engine.layer_binders_destroy(&built.paint_property_binders)
	built.paint_property_binders = mln_engine.build_cx_binders(cx, &circle_binders_type)

	has_rows := false
	for &layer in built.paint_property_binders.layers {
		has_rows ||= layer.binders.interleaved_vertex_buffer.stride != 0
	}
	rows := 0
	for circle_feature in self.features {
		circle_layout_build_feature(&built, cx, &source_layer, circle_feature, &rows if has_rows else nil) or_return
	}

	if len(built.segments) == 0 {
		return {}, false, nil
	}
	return built, true, nil
}

// Adds the points of `circle_feature`, a feature of `source_layer`, to `bucket`,
// and where it has any, its paint values as one more of the `rows`, which are
// counted; nil where no layer's paint has rows. The error lives in temp memory.
@(private = "file")
circle_layout_build_feature :: proc(
	bucket: ^Circle_Bucket,
	cx: ^mln_engine.Build_Cx(mln_style.Circle),
	source_layer: ^mln_engine.Tile_Layer,
	circle_feature: Circle_Feature,
	rows: ^int,
) -> mln_style.Error {
	i := circle_feature.i
	feature, feature_err := mln_engine.tile_layer_feature(source_layer, i)
	if feature_err != nil {
		return mln_engine.error_from_tile_error(feature_err)
	}
	defer mln_engine.tile_data_feature_destroy(&feature)
	// The geometry decodes into temp memory: given back after each feature, but
	// for an error, which lives there.
	temp: runtime.Arena_Temp
	if context.allocator != context.temp_allocator {
		temp = runtime.default_temp_allocator_temp_begin()
	}
	geometry, geometry_err := mln_engine.tile_data_feature_geometry(&feature)
	if geometry_err != nil {
		if temp.arena != nil {
			runtime.arena_temp_ignore(temp)
		}
		return mln_engine.error_from_tile_error(geometry_err)
	}
	defer runtime.default_temp_allocator_temp_end(temp)

	// A map of many tiles leaves the points outside the tile to the
	// tiles they're in, so that a circle that several tiles hold in
	// their buffers draws once. A tile image draws them all, so that
	// circles from a neighbouring tile aren't cut off at its edge.
	in_tile :: proc(p: [2]i16) -> bool {
		x, y := i32(p.x), i32(p.y)
		return x >= 0 && x < mln_style.EXTENT && y >= 0 && y < mln_style.EXTENT
	}
	mode := cx.parameters.mode
	vertices := mln_engine.geometry_list_values(&bucket.vertices)
	first := len(vertices)
	for ring in geometry.rings {
		for p in ring {
			if mode == .Tile || in_tile(p) {
				append(vertices, Circle_Layout_Vertex{pos = p})
			}
		}
	}
	if added := len(vertices) - first; added > 0 {
		sort_key := circle_feature.sort_key
		last: ^Circle_Segment
		if count := len(bucket.segments); count != 0 {
			last = &bucket.segments[count - 1]
		}
		if last != nil &&
		   int(last.first_instance) + int(last.instance_count) == first &&
		   support.total_cmp(last.sort_key, sort_key) == .Equal {
			last.instance_count += u32(added)
		} else {
			append(
				&bucket.segments,
				Circle_Segment{first_instance = u32(first), instance_count = u32(added), sort_key = sort_key},
			)
		}
	}
	if rows != nil && len(vertices) > first {
		features := mln_engine.geometry_list_values(&bucket.features)
		for _ in first ..< len(vertices) {
			append(features, mln_engine.Feature_Row_Vertex{row = u32(rows^)})
		}
		rows^ += 1
		mln_engine.build_cx_populate(
			cx,
			&bucket.paint_property_binders,
			&circle_binders_type,
			i,
			&feature.geometry_tile_feature,
			rows^,
			nil,
			nil,
		)
	}

	mln_engine.build_cx_index(cx, i, geometry)
	return nil
}
