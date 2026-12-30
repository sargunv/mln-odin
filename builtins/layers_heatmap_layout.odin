package mln_builtins

import "base:runtime"

import mln_engine "mln:engine"
import mln_style "mln:style"

// Free it with `heatmap_layout_destroy`.
@(private)
Heatmap_Layout :: struct {
	// The indices of the features the filter accepted, in order.
	features: [dynamic]int, // Owned.
}

@(private)
heatmap_layout_destroy :: proc(self: ^Heatmap_Layout) {
	delete(self.features)
	self^ = {}
}

// Not written after start.
@(private)
heatmap_layout_type := mln_engine.Layout_Type(Heatmap_Layout, mln_style.Heatmap, Heatmap_Bucket) {
	style       = &mln_style.heatmap_style_layer_type,
	bucket_type = &heatmap_bucket_type,
	new         = heatmap_layout_make,
	build       = heatmap_layout_build,
	destroy     = heatmap_layout_destroy,
}

// The layout's memory is from `context.allocator`; the error lives in temp
// memory.
@(private = "file")
heatmap_layout_make :: proc(
	cx: ^mln_engine.Layout_Cx(mln_style.Heatmap),
) -> (
	layout: Heatmap_Layout,
	err: mln_style.Error,
) {
	tile_layer := mln_engine.layout_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&tile_layer)
	context_ := mln_engine.layout_cx_filter_context(cx)
	selection := mln_engine.layout_cx_select(cx, &tile_layer, context_)
	defer mln_engine.selection_destroy(&selection)
	features := mln_engine.selection_indexes(&selection, &tile_layer) or_return
	return {features = features}, nil
}

// Takes ownership of `self` on every path. The bucket's memory is from
// `context.allocator`; `ok` is false for one with nothing to draw. The
// error lives in temp memory.
@(private = "file")
heatmap_layout_build :: proc(
	self: Heatmap_Layout,
	cx: ^mln_engine.Build_Cx(mln_style.Heatmap),
) -> (
	bucket: Heatmap_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	self := self
	defer heatmap_layout_destroy(&self)
	source_layer := mln_engine.build_cx_source_layer(cx) or_return
	defer mln_engine.tile_layer_destroy(&source_layer)
	built := heatmap_bucket_default()
	defer heatmap_bucket_destroy(&built)
	mln_engine.layer_binders_destroy(&built.paint_property_binders)
	built.paint_property_binders = mln_engine.build_cx_binders(cx, &heatmap_binders_type)

	mode: mln_style.Heatmap_Geometry_Mode_Type
	if layers := cx.layers; len(layers) != 0 {
		constant := mln_style.property_value_as_constant(&layers[0].style.layout.heatmap_geometry_mode)
		if constant != nil {
			mode = constant^
		}
	}
	tile := &cx.parameters.tile_id.canonical
	grid := cx.parameters.subdivision_granularity
	groups := Shape_Groups {
		mode       = mode,
		// A standalone tile has no neighbours to supply the heat from
		// outside its bounds. Keep the source buffer in that case.
		clip       = cx.parameters.mode != .Tile,
		south_edge = tile.z < 64 && u64(tile.y) + 1 == u64(1) << tile.z,
		terrain    = grid.terrain,
		line       = max(
			mln_style.subdivision_granularity_expression_granularity_for_zoom_level(grid.line, tile.z),
			grid.terrain,
		),
		fill       = max(
			mln_style.subdivision_granularity_expression_granularity_for_zoom_level(grid.fill, tile.z),
			grid.terrain,
		),
	}
	defer shape_groups_destroy(&groups)
	for &layer in built.paint_property_binders.layers {
		groups.indexed ||= layer.binders.interleaved_vertex_buffer.stride != 0
	}

	for i in self.features {
		if feature_err := heatmap_layout_build_feature(&built, &groups, cx, &source_layer, i); feature_err != nil {
			return {}, false, feature_err
		}
	}
	for group in ([?]^Maybe(Shape_Bucket){&groups.fills, &groups.edges, &groups.folds, &groups.lines}) {
		if shapes, made := &group.?; made && !mln_engine.geometry_list_is_empty(&shapes.instances) {
			append(&built.shapes, shapes^)
			group^ = nil
		}
	}
	if len(built.segments) == 0 && len(built.shapes) == 0 {
		return {}, false, nil
	}
	bucket, built = built, {}
	return bucket, true, nil
}

// How a layout's shapes split and clip, and the groups of shapes that its
// bucket gets. Free it with `shape_groups_destroy`.
@(private = "file")
Shape_Groups :: struct {
	mode:       mln_style.Heatmap_Geometry_Mode_Type,
	clip:       bool,
	// Whether the tile is in the bottom row, which has no tile below to draw
	// segments on y == EXTENT.
	south_edge: bool,
	terrain:    u32,
	line:       u32,
	fill:       u32,
	// Whether a layer's paint differs by feature.
	indexed:    bool,
	// How many features have a row in the paint of the points, lines and polygons.
	points:     int,
	line_rows:  int,
	polygons:   int,
	lines:      Maybe(Shape_Bucket), // Owned.
	fills:      Maybe(Shape_Bucket), // Owned.
	edges:      Maybe(Shape_Bucket), // Owned.
	folds:      Maybe(Shape_Bucket), // Owned.
}

// Frees the groups that the bucket didn't take.
@(private = "file")
shape_groups_destroy :: proc(self: ^Shape_Groups) {
	for group in ([?]^Maybe(Shape_Bucket){&self.lines, &self.fills, &self.edges, &self.folds}) {
		if shapes, made := &group.?; made {
			shape_bucket_destroy(shapes)
		}
	}
	self^ = {}
}

// The shapes of `group`, which it makes, of `shape`, if there are none.
// Borrowed: valid while `group` is.
@(private = "file", require_results)
shape_group :: proc(group: ^Maybe(Shape_Bucket), shape: Shape) -> ^Shape_Bucket {
	if group^ == nil {
		group^ = shape_bucket_make(shape)
	}
	shapes, _ := &group.?
	return shapes
}

// Replaces `binders`, those of no layer, with those of the layers of `cx`.
@(private = "file")
make_binders :: proc(
	binders: ^mln_engine.Layer_Binders(Heatmap_Binders),
	cx: ^mln_engine.Build_Cx(mln_style.Heatmap),
) {
	mln_engine.layer_binders_destroy(binders)
	binders^ = mln_engine.build_cx_binders(cx, &heatmap_binders_type)
}

// Gives the vertices or instances after those of `features`, `count` in all, the
// row `row`. Whether there were any.
@(private = "file")
add_row :: proc(
	features: ^mln_engine.Geometry_List(mln_engine.Feature_Row_Vertex),
	count: int,
	row: int,
) -> (
	added: bool,
) {
	values := mln_engine.geometry_list_values(features)
	for len(values) < count {
		append(values, mln_engine.Feature_Row_Vertex{row = u32(row)})
		added = true
	}
	return added
}

// Adds the heat of the feature at `i` of `source_layer` to `bucket` and
// `groups`. The error lives in temp memory.
@(private = "file")
heatmap_layout_build_feature :: proc(
	bucket: ^Heatmap_Bucket,
	groups: ^Shape_Groups,
	cx: ^mln_engine.Build_Cx(mln_style.Heatmap),
	source_layer: ^mln_engine.Tile_Layer,
	i: int,
) -> mln_style.Error {
	data_feature, feature_err := mln_engine.tile_layer_feature(source_layer, i)
	if feature_err != nil {
		return mln_engine.error_from_tile_error(feature_err)
	}
	defer mln_engine.tile_data_feature_destroy(&data_feature)
	// The geometry decodes into temp memory: given back after each feature, but
	// for an error, which lives there.
	temp: runtime.Arena_Temp
	if context.allocator != context.temp_allocator {
		temp = runtime.default_temp_allocator_temp_begin()
	}
	geometry, geometry_err := mln_engine.tile_data_feature_geometry(&data_feature)
	if geometry_err != nil {
		if temp.arena != nil {
			runtime.arena_temp_ignore(temp)
		}
		return mln_engine.error_from_tile_error(geometry_err)
	}
	defer runtime.default_temp_allocator_temp_end(temp)
	feature := &data_feature.geometry_tile_feature
	kind := mln_style.geometry_tile_feature_feature_type(feature)
	if groups.mode == .Point || kind == .Point {
		heatmap_bucket_add_points(bucket, geometry)
		vertices := mln_engine.geometry_list_len(&bucket.vertices)
		if groups.indexed && add_row(&bucket.features, vertices, groups.points) {
			groups.points += 1
			populate(cx, &bucket.paint_property_binders, i, feature, groups.points)
		}
	} else if groups.mode == .Polygon && kind == .Polygon {
		if groups.fills == nil {
			make_binders(&bucket.polygons, cx)
		}
		fills := shape_group(&groups.fills, .Fill)
		edges := shape_group(&groups.edges, .Boundary)
		folds := shape_group(&groups.folds, .Fold) if groups.terrain > 1 else nil
		shape_bucket_add_polygons(fills, edges, folds, geometry, groups.fill, groups.clip)
		added := false
		if groups.indexed {
			for group in ([?]^Shape_Bucket{fills, edges, folds}) {
				if group != nil {
					instances := mln_engine.geometry_list_len(&group.instances)
					added = add_row(&group.features, instances, groups.polygons) || added
				}
			}
		}
		if added {
			groups.polygons += 1
			populate(cx, &bucket.polygons, i, feature, groups.polygons)
		}
	} else {
		if groups.lines == nil {
			make_binders(&bucket.lines, cx)
		}
		lines := shape_group(&groups.lines, .Line)
		shape_bucket_add_lines(lines, geometry, kind == .Polygon, groups.line, groups.clip, groups.south_edge)
		instances := mln_engine.geometry_list_len(&lines.instances)
		if groups.indexed && add_row(&lines.features, instances, groups.line_rows) {
			groups.line_rows += 1
			populate(cx, &bucket.lines, i, feature, groups.line_rows)
		}
	}
	mln_engine.build_cx_index(cx, i, geometry)
	return nil
}

// Writes the paint values of `feature`, the feature at `i`, as the last of the
// `rows` rows of `binders`.
@(private = "file")
populate :: proc(
	cx: ^mln_engine.Build_Cx(mln_style.Heatmap),
	binders: ^mln_engine.Layer_Binders(Heatmap_Binders),
	i: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	rows: int,
) {
	mln_engine.build_cx_populate(cx, binders, &heatmap_binders_type, i, feature, rows, nil, nil)
}
