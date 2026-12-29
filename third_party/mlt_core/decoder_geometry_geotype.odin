package mln_third_party_mlt_core

// Whether this is a mesh, which only a v2 layer holds.
//
// Always false: this build has no v2 layers.
@(require_results)
geometry_type_is_mesh :: proc(self: Geometry_Type) -> bool {
	return false
}

@(require_results)
geometry_type_is_polygon :: proc(self: Geometry_Type) -> bool {
	return self == .Polygon || self == .Multi_Polygon
}

@(require_results)
geometry_type_is_linestring :: proc(self: Geometry_Type) -> bool {
	return self == .Line_String || self == .Multi_Line_String
}

@(require_results)
geometry_type_is_multi :: proc(self: Geometry_Type) -> bool {
	return self == .Multi_Point || self == .Multi_Line_String || self == .Multi_Polygon
}

@(require_results)
geometry_values_feature_count :: proc(self: ^Geometry_Values) -> int {
	return len(self.vector_types)
}

// Whether the layer stores its polygons' triangles and no outlines to walk.
@(private)
geometry_values_triangles_only :: proc(self: ^Geometry_Values) -> bool {
	return self.layout == .Tessellated && self.part_offsets == nil
}

// Cumulative offsets into `part_offsets` for multi-geometry types.
// `nil` when no multi-geometry features are present.
//
// Borrowed: valid until `self` is destroyed.
@(require_results)
geometry_values_geometry_offsets :: proc(self: ^Geometry_Values) -> []u32 {
	if v, ok := self.geometry_offsets.?; ok {
		return v[:]
	}
	return nil
}

// Cumulative offsets into `ring_offsets` (or directly into `vertices`
// for `Line_String` layers without rings).
// `nil` for pure `Point` layers.
//
// Borrowed: valid until `self` is destroyed.
@(require_results)
geometry_values_part_offsets :: proc(self: ^Geometry_Values) -> []u32 {
	if v, ok := self.part_offsets.?; ok {
		return v[:]
	}
	return nil
}

// Cumulative offsets into the vertex buffer (counting whole vertices).
// `nil` when no ring-level indirection is needed.
//
// Borrowed: valid until `self` is destroyed.
@(require_results)
geometry_values_ring_offsets :: proc(self: ^Geometry_Values) -> []u32 {
	if v, ok := self.ring_offsets.?; ok {
		return v[:]
	}
	return nil
}

// Triangle index buffer, three indices per triangle: the Earcut triangles of each polygon, or
// the triangles of each mesh, as `layout` says.
// Each index names a vertex of the whole layer, so the buffer can go to a GPU as is.
// `nil` for a `Geometry_Layout.Plain` layer.
//
// Borrowed: valid until `self` is destroyed.
@(require_results)
geometry_values_index_buffer :: proc(self: ^Geometry_Values) -> []u32 {
	if v, ok := self.index_buffer.?; ok {
		return v[:]
	}
	return nil
}

// Cumulative triangle counts, starting at `0`, one run per feature: feature `f` has
// triangles `triangle_offsets[f] ..< triangle_offsets[f + 1]` of the index buffer.
// A feature that is neither a polygon nor a mesh has an empty run.
// `nil` for a `Geometry_Layout.Plain` layer.
//
// Borrowed: valid until `self` is destroyed.
@(require_results)
geometry_values_triangle_offsets :: proc(self: ^Geometry_Values) -> []u32 {
	if v, ok := self.triangle_offsets.?; ok {
		return v[:]
	}
	return nil
}

// Replace each feature's triangle indices with `shift(feature, index, start,
// end)`, `start ..< end` being the feature's vertices.
@(private = "file")
geometry_values_rebase_indices :: proc(
	self: ^Geometry_Values,
	$shift: proc(feature: int, index: u32, start: int, end: int) -> (u32, Mlt_Error),
) -> (
	err: Mlt_Error,
) {
	indices, ok := self.index_buffer.?
	if !ok {
		return nil
	}
	// The buffer leaves `self`, and is freed on failure.
	self.index_buffer = nil
	defer if err != nil {
		delete(indices)
	}
	offsets := []u32{0}
	if triangle_offsets, has_offsets := self.triangle_offsets.?; has_offsets {
		offsets = triangle_offsets[:]
	}
	if len(offsets) != len(self.vector_types) + 1 {
		return Mlt_Error_Geometry_Index_Out_Of_Bounds(max(len(offsets) - 1, 0))
	}
	for feature in 0 ..< len(self.vector_types) {
		if offsets[feature] == offsets[feature + 1] {
			continue
		}
		start, end := geometry_values_vertex_range(self, feature) or_return
		from, to := int(offsets[feature]) * 3, int(offsets[feature + 1]) * 3
		if from > to || to > len(indices) {
			return Mlt_Error_Geometry_Index_Out_Of_Bounds(to)
		}
		for &idx in indices[from:to] {
			idx = shift(feature, idx, start, end) or_return
		}
	}
	self.index_buffer = indices
	return nil
}

// Turn v1's per-feature triangle indices into the layer-wide ones this type holds.
@(private)
geometry_values_rebase_indices_to_layer :: proc(self: ^Geometry_Values) -> Mlt_Error {
	return geometry_values_rebase_indices(
		self,
		proc(feature: int, index: u32, start: int, end: int) -> (u32, Mlt_Error) {
			count := max(end - start, 0)
			if int(index) >= count {
				return 0, Mlt_Error_Triangle_Index_Past_Feature{feature = feature, index = index, count = count}
			}
			shifted := start + int(index)
			return maybe_or_overflow(u32(shifted), shifted <= int(max(u32)))
		},
	)
}

// Turn the layer-wide triangle indices this type holds into v1's per-feature ones.
@(private)
geometry_values_rebase_indices_to_feature :: proc(self: ^Geometry_Values) -> Mlt_Error {
	return geometry_values_rebase_indices(self, proc(_: int, index: u32, start: int, _: int) -> (u32, Mlt_Error) {
		return maybe_or_overflow(index - u32(start), start <= int(index))
	})
}

// Flat vertex buffer in tile coordinates: `[x0, y0, x1, y1, ...]`.
//
// Borrowed: valid until `self` is destroyed.
@(require_results)
geometry_values_vertices :: proc(self: ^Geometry_Values) -> []i32 {
	if v, ok := self.vertices.?; ok {
		return v[:]
	}
	return nil
}

// How many words of `geometry_values_vertices` each vertex takes.
//
// Always 2: only a v2 layer has z coordinates.
@(require_results)
geometry_values_stride :: proc(self: ^Geometry_Values) -> int {
	return 2
}

// The range of the layer's vertex sequence that feature `index` owns, `start
// ..< end`.
//
// The sequence is every vertex of every feature in feature order, which is
// what the vertex buffer holds and what an m-value column runs over.
// A ring's closing vertex is not stored, so it is not in the range either.
geometry_values_vertex_range :: proc(self: ^Geometry_Values, index: int) -> (start: int, end: int, err: Mlt_Error) {
	entry :: proc(level: []u32, idx: int, field: string, index: int) -> (int, Mlt_Error) {
		if idx < 0 || idx >= len(level) {
			return 0, Mlt_Error_Geometry_Out_Of_Bounds{index = index, field = field, idx = idx, len = len(level)}
		}
		return int(level[idx]), nil
	}
	// Every level addresses a contiguous run of the level below it, so descending
	// a range through them lands on the vertices without caring which shape it is.
	range_start, range_end: int
	if geoms, ok := self.geometry_offsets.?; ok {
		range_start = entry(geoms[:], index, "geometry_offsets", index) or_return
		range_end = entry(geoms[:], index + 1, "geometry_offsets", index) or_return
	} else {
		range_start, range_end = index, index + 1
	}
	Level :: struct {
		level: Maybe([dynamic]u32),
		field: string,
	}
	for l in ([2]Level{{self.part_offsets, "part_offsets"}, {self.ring_offsets, "ring_offsets"}}) {
		if level, ok := l.level.?; ok {
			level_start := entry(level[:], range_start, l.field, index) or_return
			level_end := entry(level[:], range_end, l.field, index) or_return
			range_start, range_end = level_start, level_end
		}
	}
	return range_start, range_end, nil
}

// How many vertices feature `index` owns, see `geometry_values_vertex_range`.
geometry_values_vertex_count :: proc(self: ^Geometry_Values, index: int) -> (count: int, err: Mlt_Error) {
	start, end := geometry_values_vertex_range(self, index) or_return
	return end - start if end > start else 0, nil
}
