package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:math"
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion
import mln_wire "mln:wire"

// The vertices and indices are `mln_engine.Geometry_List`s, which a worker fills
// and the bucket's upload moves into the context's stores, which its draws read.

// derive(PaintPropertyBinders(mln_style.Fill_Extrusion_Paint_Properties(.Possibly_Evaluated), rows))
@(private)
Fill_Extrusion_Binders :: struct {
	features:                   mln_engine.Row_Features,
	interleaved_vertex_buffer:  mln_engine.Interleaved_Vertex_Buffer,
	fill_extrusion_color:       Fill_Extrusion_Color_Binder `attributes:"color"`,
	fill_extrusion_roof_color:  mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"roof_color"`,
	fill_extrusion_pattern:     mln_engine.Cross_Faded_Paint_Property_Binder(
		mln_style.Expression_Image,
	) `attributes:"pattern_from,pattern_to,pattern_pixel_ratio"`,
	fill_extrusion_base:        mln_engine.Paint_Property_Binder(f32) `attributes:"base"`,
	fill_extrusion_height:      mln_engine.Paint_Property_Binder(f32) `attributes:"height"`,
	fill_extrusion_opacity:     mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	fill_extrusion_roof_height: mln_engine.Paint_Property_Binder(f32) `attributes:"roof_height"`,
}

// `rows_layout` of the fields as the shaders name them. Patterned extrusions
// read an atlas rectangle and pixel ratio in place of the wall and roof colors.
// Both passes share the other fields.
@(private, require_results)
fill_extrusion_binders_row_layout :: proc(self: ^Fill_Extrusion_Binders, pattern: bool) -> u32 {
	color := Row_Field{&self.fill_extrusion_color.paint_property_binder_base, 0}
	roof := Row_Field{&self.fill_extrusion_roof_color.paint_property_binder_base, 0}
	if pattern {
		color = {&self.fill_extrusion_pattern.paint_property_binder_base, 0}
		roof = {&self.fill_extrusion_pattern.paint_property_binder_base, 2}
	}
	return rows_layout(
		&self.interleaved_vertex_buffer,
		fill_extrusion_binders_source_rows(self),
		[?]Row_Field {
			{&self.fill_extrusion_base.paint_property_binder_base, 0},
			{&self.fill_extrusion_height.paint_property_binder_base, 0},
			{&self.fill_extrusion_opacity.paint_property_binder_base, 0},
			{&self.fill_extrusion_roof_height.paint_property_binder_base, 0},
			color,
			roof,
		},
	)
}

// A vertex of the roof, and the wall instance from it to the next vertex of
// its ring.
@(private)
Fill_Extrusion_Layout_Vertex :: struct {
	a1: [2]i16,
	a2: [2]u16,
}
#assert(size_of(Fill_Extrusion_Layout_Vertex) == 8)
#assert(offset_of(Fill_Extrusion_Layout_Vertex, a1) == 0)
#assert(offset_of(Fill_Extrusion_Layout_Vertex, a2) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Extrusion_Layout_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
fill_extrusion_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Fill_Extrusion_Layout_Vertex, a1))},
	{name = "decimals_ed", format = .U_Short2, offset = u32(offset_of(Fill_Extrusion_Layout_Vertex, a2))},
}

// A `Fill_Extrusion_Layout_Vertex` with its feature's row. Pulled walls have
// three storage bindings, for vertices, paint rows and terrain heights, so the
// row's index is in the vertex buffer.
@(private)
Extrusion_Row_Vertex :: struct {
	pos:         [2]i16,
	decimals_ed: [2]u16,
	feature:     u32,
}
#assert(size_of(Extrusion_Row_Vertex) == 12)
#assert(offset_of(Extrusion_Row_Vertex, decimals_ed) == 4)
#assert(offset_of(Extrusion_Row_Vertex, feature) == 8)
#assert(!intrinsics.type_struct_has_implicit_padding(Extrusion_Row_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
extrusion_row_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Extrusion_Row_Vertex, pos))},
	{name = "decimals_ed", format = .U_Short2, offset = u32(offset_of(Extrusion_Row_Vertex, decimals_ed))},
	{name = "feature", format = .U_Int, offset = u32(offset_of(Extrusion_Row_Vertex, feature))},
}

// A `Fill_Extrusion_Wall_Vertex` with its feature's row.
@(private)
Wall_Row_Vertex :: struct {
	corner: Fill_Extrusion_Static_Vertex,
	vertex: Extrusion_Row_Vertex,
}
#assert(size_of(Wall_Row_Vertex) == 16)
#assert(offset_of(Wall_Row_Vertex, vertex) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Wall_Row_Vertex))

// A vertex of a mesh of flat roofs and walls (`build_unified_quad_mesh`).
@(private)
Extrusion_Unified_Vertex :: struct {
	pos:      [2]i16,
	// 0 for a roof's vertex. For a wall's, the lowest bit says whether it is
	// at the wall's top, the next is set, the third says whether the x of the
	// normal there is negative, and the others hold its y over the sum of the
	// magnitudes of both, from -1 to 1 in 4095ths, above 4095
	// (`pack_wall_normal_bottom`). Then the row of the feature, 0 in a bucket
	// without rows.
	normal_t: [2]u16,
}
#assert(size_of(Extrusion_Unified_Vertex) == 8)
#assert(offset_of(Extrusion_Unified_Vertex, normal_t) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Extrusion_Unified_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
extrusion_unified_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Extrusion_Unified_Vertex, pos))},
	{name = "normal_t", format = .U_Short2, offset = u32(offset_of(Extrusion_Unified_Vertex, normal_t))},
}

// What a vertex of a bucket with roofs that aren't flat has besides its
// `Fill_Extrusion_Layout_Vertex`: where it is on its polygon's roof.
@(private)
Fill_Extrusion_Roof_Vertex :: struct {
	// How far up the roof the vertex is, in 65535ths, then how high the
	// roof is at its shape's pitch, in `ROOF_HEIGHT_STEPS` of a meter:
	// its height where the style sets none, and 0 for a flat roof, which
	// has no height. Then, of a vertex of the roof's surface, the slope
	// there at that height, east and south, in `ROOF_SLOPE_STEPS` from
	// `ROOF_SLOPE_ZERO`; of a vertex of the outline, how far up the roof
	// the next one is, where its wall ends.
	a1: [4]u16,
}
#assert(size_of(Fill_Extrusion_Roof_Vertex) == 8)
#assert(offset_of(Fill_Extrusion_Roof_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Extrusion_Roof_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
fill_extrusion_roof_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "roof", format = .U_Short4, offset = u32(offset_of(Fill_Extrusion_Roof_Vertex, a1))},
}

// The steps of a meter that a roof vertex holds its roof's height in, and
// those of a slope of 1 that it holds its slope in, from the value of no
// slope. The shaders read them so.
@(private = "file")
ROOF_HEIGHT_STEPS :: f64(16.0)
@(private = "file")
ROOF_SLOPE_STEPS :: f64(1024.0)
@(private = "file")
ROOF_SLOPE_ZERO :: f64(32768.0)

// `fraction` of the way up a roof, in 65535ths.
@(private = "file", require_results)
fill_extrusion_roof_vertex_steps :: proc(fraction: f32) -> u16 {
	return support.saturating_cast(u16, support.round(support.clamp_nan(fraction, 0.0, 1.0) * f32(max(u16))))
}

// A vertex of the surface of a roof that is `height` steps high at its
// pitch, `fraction` of the way up it, where it slopes by `slope` at
// that height.
@(private = "file", require_results)
fill_extrusion_roof_vertex_surface :: proc(fraction: f32, height: u16, slope: [2]f64) -> Fill_Extrusion_Roof_Vertex {
	steps :: proc(slope: f64) -> u16 {
		step := support.clamp_nan(support.round(slope * ROOF_SLOPE_STEPS + ROOF_SLOPE_ZERO), 0.0, f64(max(u16)))
		return support.saturating_cast(u16, step)
	}
	return {a1 = {fill_extrusion_roof_vertex_steps(fraction), height, steps(slope.x), steps(slope.y)}}
}

// A vertex of the outline of such a roof, whose wall rises `fraction`
// of the way up it there and `next` at its other end.
@(private = "file", require_results)
fill_extrusion_roof_vertex_outline :: proc(fraction: f32, height: u16, next: f32) -> Fill_Extrusion_Roof_Vertex {
	return {a1 = {fill_extrusion_roof_vertex_steps(fraction), height, fill_extrusion_roof_vertex_steps(next), 0}}
}

// How a feature's roofs are laid out. Stack-built; never stored.
@(private)
Roof_Style :: struct {
	shape:       mln_style.Fill_Extrusion_Roof_Shape_Type,
	// The bearing that the main slope faces, in degrees clockwise from
	// north, or `mln_style.NO_NUMBER` to orient the roof by `orientation`.
	direction:   f32,
	// How the roof ridge is oriented relative to the footprint when
	// `direction` is `mln_style.NO_NUMBER`.
	orientation: mln_style.Fill_Extrusion_Roof_Orientation_Type,
	// The world the tile is of, which says where north is and how long a
	// meter is.
	world:       ^mln_style.World_Mapping, // Borrowed: valid while the tile is laid out.
}

// A flat roof. Not written after start.
@(private)
roof_style_flat := Roof_Style {
	shape       = .Flat,
	direction   = mln_style.NO_NUMBER,
	orientation = .Along,
	world       = &mln_style.mercator,
}

// The polygons that the roofs of `feature` are laid out over, in place
// of the tile's parts of them: whole, if the roofs aren't flat and the
// tile holds them so; nil otherwise. Each tile that holds a part of a polygon
// then lays out the same roof over it, and draws all of its extrusion. A
// flat roof is the same over each part.
//
// Borrowed from `feature`, or in temp memory.
@(private, require_results)
roof_style_footprints :: proc(
	self: ^Roof_Style,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> ^mln_style.Tile_Feature_Geometry_Collection {
	if self.shape == .Flat {
		return nil
	}
	return mln_style.geometry_tile_feature_whole_polygons(feature)
}

// The point an extrusion of `polygon` stands on over terrain: the floored
// mean of the vertices of its rings, holes too, each ring's closing vertex
// left out.
//
// A ring `R` is a slice or `[dynamic]` of `[2]i16`.
@(private, require_results)
polygon_centroid :: proc(
	polygon: []$R,
) -> [2]i16 where intrinsics.type_is_slice(R) ||
	intrinsics.type_is_dynamic_array(R) {
	sum: [2]i64
	count: i64
	for &points in polygon {
		ring := points[:]
		closed := len(ring) > 1 && ring[0] == ring[len(ring) - 1]
		for p in ring[:len(ring) - int(closed)] {
			sum += ([2]i64)(p)
			count += 1
		}
	}
	count = max(count, 1)
	// A mean of tile coordinates, so it fits an i16.
	return {i16(support.div_euclid(sum.x, count)), i16(support.div_euclid(sum.y, count))}
}

// A corner of the wall quad every instance draws: x picks the instance's
// vertex (0) or the next one (1), y the base (0) or the top (1).
@(private)
Fill_Extrusion_Static_Vertex :: [2]i16

// A corner of a wall drawn without instancing, and the outline vertex the
// wall starts at. A wall reads the next outline vertex four corners
// further on.
@(private)
Fill_Extrusion_Wall_Vertex :: struct {
	corner: Fill_Extrusion_Static_Vertex,
	vertex: Fill_Extrusion_Layout_Vertex,
}
#assert(size_of(Fill_Extrusion_Wall_Vertex) == 12)
#assert(offset_of(Fill_Extrusion_Wall_Vertex, corner) == 0)
#assert(offset_of(Fill_Extrusion_Wall_Vertex, vertex) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Extrusion_Wall_Vertex))

// The most vertices of a mesh that one range of `build_unified_pulled_indices`
// addresses, whose last index is then 65534.
@(private)
MAX_UNIFIED_PULLED_VERTICES :: (MAX_SEGMENT_VERTICES + 1) / PULLED_INDEX_STRIDE

// The indices that a bucket vertex has in a pulled draw (`PULLED_INDEX_STRIDE`
// times its place in the draw's range, and a slot): the slots 0 to 3 are the
// corners of its wall's quad and slot 4 is its roof's vertex. Side by side they
// leave no gap between the least and the greatest index of a draw, over all of
// which some mobile GPUs run the vertex stage.
@(private)
PULLED_INDEX_STRIDE :: 5

// The bit of a pulled draw's first instance that says that its indices are
// those of roof vertices alone, one each, for the polygons that one range with
// walls can't address.
@(private)
PULLED_ROOF_WIDE_BIT :: u32(1) << 30

// What the draws of walls and of flat roofs read of a bucket's vertex: where it
// is, the first word of its `decimals_ed` and the row of its feature, 0 in a
// bucket without rows.
@(private = "file")
Outline_Vertex :: struct {
	pos:     [2]i16,
	word:    u16,
	feature: u32,
}

@(private = "file")
outline_vertex :: proc {
	layout_outline_vertex,
	row_outline_vertex,
}

@(private = "file", require_results)
layout_outline_vertex :: proc "contextless" (vertex: Fill_Extrusion_Layout_Vertex) -> Outline_Vertex {
	return {pos = vertex.a1, word = vertex.a2[0]}
}

@(private = "file", require_results)
row_outline_vertex :: proc "contextless" (vertex: Extrusion_Row_Vertex) -> Outline_Vertex {
	return {pos = vertex.pos, word = vertex.decimals_ed[0], feature = vertex.feature}
}

// Whether the wall from the vertex `i` to the next one is drawn. The lowest bit
// of a vertex's word marks one without a wall, which ends a ring or lies on an
// edge that the tile's boundary clipped; the last vertex has none, and one
// without a length has no normal.
//
// `V` is a type of `outline_vertex`.
@(private = "file", require_results)
starts_wall :: proc(vertices: []$V, i: int) -> bool {
	if i + 1 >= len(vertices) {
		return false
	}
	from := outline_vertex(vertices[i])
	return from.word & 1 == 0 && from.pos != outline_vertex(vertices[i + 1]).pos
}

// The triangles of a quad whose corners are in the order of the static quad's,
// wound counter-clockwise as the shared quad indexes are.
@(private = "file")
QUAD_INDICES :: [6]u16{0, 2, 1, 1, 2, 3}

// Appends the triangles of a quad whose corners are the vertices from `base`.
@(private = "file")
append_quad :: proc(indices: ^[dynamic]u16, base: u16) {
	quad := QUAD_INDICES + base
	append(indices, ..quad[:])
}

// The vertices of a bucket whose walls' quads a derived buffer holds.
@(private)
Kept_Vertices :: struct {
	// A bit for each vertex: whether it is kept.
	bits:  []u64,
	// The number of those that are.
	count: int,
}

@(private = "file", require_results)
keeps_bit :: proc "contextless" (words: []u64, i: int) -> bool {
	return i >> 6 < len(words) && words[i >> 6] & (1 << uint(i & 63)) != 0
}

// The roof vertices of the quads of `wall_quad_vertices`: each of `roofs` that
// is kept, for each corner of its wall. Returns memory from `allocator`; free it
// with `delete`.
@(private, require_results)
wall_quad_roofs :: proc(
	roofs: []Fill_Extrusion_Roof_Vertex,
	kept: Kept_Vertices,
	allocator := context.allocator,
) -> [dynamic]Fill_Extrusion_Roof_Vertex {
	quads := make([dynamic]Fill_Extrusion_Roof_Vertex, 0, 4 * kept.count, allocator)
	for roof, i in roofs {
		if keeps_bit(kept.bits, i) {
			append(&quads, roof, roof, roof, roof)
		}
	}
	return quads
}

// The quads of the walls of `vertices`: each kept vertex with each corner of the
// static quad, in its order. The quad of the wall from a vertex is its four
// corners, and the next four are the next vertex's, which is kept too. Returns
// memory from `allocator`; free it with `delete`.
@(private, require_results)
wall_quad_vertices :: proc(
	vertices: []Fill_Extrusion_Layout_Vertex,
	kept: Kept_Vertices,
	allocator := context.allocator,
) -> [dynamic]Fill_Extrusion_Wall_Vertex {
	corners := fill_extrusion_vertices()
	defer delete(corners, context.allocator)
	quads := make([dynamic]Fill_Extrusion_Wall_Vertex, 0, len(corners) * kept.count, allocator)
	for vertex, i in vertices {
		if keeps_bit(kept.bits, i) {
			for corner in corners {
				append(&quads, Fill_Extrusion_Wall_Vertex{corner = corner, vertex = vertex})
			}
		}
	}
	return quads
}

// `wall_quad_vertices` of `vertices` with their features' rows. Returns memory
// from `allocator`; free it with `delete`.
@(private, require_results)
wall_quad_row_vertices :: proc(
	vertices: []Extrusion_Row_Vertex,
	kept: Kept_Vertices,
	allocator := context.allocator,
) -> [dynamic]Wall_Row_Vertex {
	corners := fill_extrusion_vertices()
	defer delete(corners, context.allocator)
	quads := make([dynamic]Wall_Row_Vertex, 0, len(corners) * kept.count, allocator)
	for vertex, i in vertices {
		if keeps_bit(kept.bits, i) {
			for corner in corners {
				append(&quads, Wall_Row_Vertex{corner = corner, vertex = vertex})
			}
		}
	}
	return quads
}

// The triangles of the quads of `wall_quad_vertices`, and their segments, for
// the walls of `vertices` that are drawn. Only the vertices that such a wall
// starts or ends at are kept: the bits of `keep` say which (`keeps_bit`), and
// `kept` how many. Returns memory from `allocator`; free each with `delete`.
@(private, require_results)
build_wall_indices :: proc(
	vertices: []$V,
	allocator := context.allocator,
) -> (
	indices: [dynamic]u16,
	segments: [dynamic]Segment_Base,
	keep: [dynamic]u64,
	kept: int,
) {
	SEGMENT_QUADS :: MAX_SEGMENT_VERTICES / 4
	indices = make([dynamic]u16, allocator)
	segments = make([dynamic]Segment_Base, allocator)
	keep = make([dynamic]u64, (len(vertices) + 63) / 64, allocator)
	// The first quad of the segment that the walls go in.
	first := 0
	previous_starts := false
	for i in 0 ..< len(vertices) {
		starts := starts_wall(vertices, i)
		if starts || previous_starts {
			keep[i >> 6] |= 1 << uint(i & 63)
			quad := kept
			kept += 1
			if starts {
				if len(segments) == 0 || quad - first >= SEGMENT_QUADS {
					first = quad
					append(&segments, segment_base_make(4 * quad, len(indices)))
				}
				segment := &segments[len(segments) - 1]
				append_quad(&indices, u16(4 * (quad - first)))
				segment.vertex_length = 4 * (quad - first + 1)
				segment.index_length += 6
			}
		}
		previous_starts = starts
	}
	return
}

// The normal at a wall's end from its outline vertex's word, as the shaders'
// `wall_normal` reads it: the one the walls there share, or else `own`.
@(private = "file", require_results)
unpack_wall_normal :: proc(word: u16, own: [2]f32) -> [2]f32 {
	if word & 2 == 0 {
		return own
	}
	angle := f32(word >> 2) * (math.TAU / 16384.0) - math.PI
	return {math.cos(angle), math.sin(angle)}
}

// The word of a wall's bottom vertex in the `normal_t` of an
// `Extrusion_Unified_Vertex`, of the unit vector `normal`. The word of the top
// vertex above it has the lowest bit too.
@(private, require_results)
pack_wall_normal_bottom :: proc(normal: [2]f32) -> u16 {
	sum := max(abs(normal.x) + abs(normal.y), 1e-6)
	p := clamp(normal.y / sum, -1.0, 1.0)
	q := u16(clamp(int(support.round_ties_even(f64(p * 4095.0))) + 4095, 0, 8190))
	return q << 3 | u16(normal.x < 0.0) << 2 | 2
}

// The triangles of a bucket's roofs in order, each by the places of its
// vertices in the bucket.
@(private = "file")
Roof_Triangles :: struct {
	indices:  []u16, // Borrowed: valid while the caller reads the triangles.
	segments: []Segment_Base, // Borrowed: valid while the caller reads the triangles.
	// The segment and the index in it that the next triangle is at.
	segment:  int,
	at:       int,
}

// The next triangle of the polygon of the vertices from `start` to before
// `end`. The polygons are asked for in order.
@(private = "file", require_results)
roof_triangles_next :: proc(self: ^Roof_Triangles, start, end: int) -> (triangle: [3]int, ok: bool) {
	for self.segment < len(self.segments) {
		segment := &self.segments[self.segment]
		if self.at + 3 > segment.index_length {
			self.segment += 1
			self.at = 0
			continue
		}
		at := self.indices[segment.index_offset + self.at:][:3]
		offset := segment.vertex_offset
		triangle = {offset + int(at[0]), offset + int(at[1]), offset + int(at[2])}
		first := min(triangle[0], triangle[1], triangle[2])
		if first >= end {
			break
		}
		self.at += 3
		if first >= start && max(triangle[0], triangle[1], triangle[2]) < end {
			return triangle, true
		}
	}
	return {}, false
}

// The indices and ranges of pulled draws of flat roofs and their walls
// (`programs_fill_extrusion_pulled`), of the polygons of `centroids`, whose
// vertices are `vertices` and whose roofs are `triangles` in `segments`. A
// draw's first instance is the vertex that its range starts at, from which
// `PULLED_INDEX_STRIDE` counts. The roofs of a polygon too large for a range are
// in ranges of their own (`PULLED_ROOF_WIDE_BIT`), after all others. Returns
// memory from `allocator`; free both with `delete`.
@(private, require_results)
build_unified_pulled_indices :: proc(
	vertices: []$V,
	triangles: []u16,
	segments: []Segment_Base,
	centroids: []Fill_Extrusion_Bucket_Centroid,
	allocator := context.allocator,
) -> (
	indices: [dynamic]u16,
	ranges: [dynamic]mln_engine.Draw_Range,
) {
	// Ends the range of the indices from `first_index` to before `end_index`,
	// unless it is empty.
	end_range :: proc(ranges: ^[dynamic]mln_engine.Draw_Range, first_index: int, end_index: int, first_instance: u32) {
		if count := end_index - first_index; count > 0 {
			append(
				ranges,
				mln_engine.Draw_Range {
					first_index = u32(first_index),
					index_count = u32(count),
					first_instance = first_instance,
					instance_count = 1,
				},
			)
		}
	}
	// Writes the walls that start from `start` to before `end` to `indices` at
	// `at`, and returns where the next index goes.
	write_walls :: proc(indices: []u16, at: int, vertices: []$V, start, end: int) -> int {
		at := at
		for i in start ..< end {
			if starts_wall(vertices, i) {
				quad := QUAD_INDICES + u16(PULLED_INDEX_STRIDE * (i - start))
				at += copy(indices[at:], quad[:])
			}
		}
		return at
	}

	roof_indices := 0
	for segment in segments {
		roof_indices += segment.index_length
	}
	indices = make([dynamic]u16, roof_indices + len(QUAD_INDICES) * max(len(vertices) - 1, 0), allocator)
	// The number of `indices` so far.
	at := 0
	ranges = make([dynamic]mln_engine.Draw_Range, allocator)
	wide := make([dynamic]mln_engine.Draw_Range, context.temp_allocator)
	roofs := Roof_Triangles {
		indices  = triangles,
		segments = segments,
	}
	// The range that polygons go in: its vertices, and its first index. It has
	// its roofs already, and gets its walls where it ends.
	chunk_start, chunk_end, chunk_index := 0, 0, 0
	start := 0
	for polygon in centroids {
		count := int(polygon.vertex_count)
		end := min(start + count, len(vertices))
		defer start = end
		if end - chunk_start > MAX_UNIFIED_PULLED_VERTICES {
			at = write_walls(indices[:], at, vertices, chunk_start, chunk_end)
			end_range(&ranges, chunk_index, at, u32(chunk_start))
			chunk_start, chunk_index = start, at
		}
		chunk_end = end
		if count <= MAX_UNIFIED_PULLED_VERTICES {
			for triangle in roof_triangles_next(&roofs, start, end) {
				for vertex, i in triangle {
					indices[at + i] = u16(PULLED_INDEX_STRIDE * (vertex - chunk_start) + 4)
				}
				at += len(triangle)
			}
			continue
		}

		if count <= MAX_SEGMENT_VERTICES {
			for triangle in roof_triangles_next(&roofs, start, end) {
				for vertex, i in triangle {
					indices[at + i] = u16(vertex - start)
				}
				at += len(triangle)
			}
			end_range(&wide, chunk_index, at, PULLED_ROOF_WIDE_BIT | u32(start))
		} else {
			// `indexed_add` spreads such a polygon over segments of its own.
			for segment in segments {
				if segment.vertex_offset >= start && segment.vertex_offset + segment.vertex_length <= end {
					first_index := at
					at += copy(indices[at:], triangles[segment.index_offset:][:segment.index_length])
					end_range(&wide, first_index, at, PULLED_ROOF_WIDE_BIT | u32(segment.vertex_offset))
				}
			}
		}
		for first := start; first < end; first += MAX_UNIFIED_PULLED_VERTICES {
			first_index := at
			at = write_walls(indices[:], at, vertices, first, min(first + MAX_UNIFIED_PULLED_VERTICES, end))
			end_range(&ranges, first_index, at, u32(first))
		}
		chunk_start, chunk_index = end, at
	}
	at = write_walls(indices[:], at, vertices, chunk_start, chunk_end)
	end_range(&ranges, chunk_index, at, u32(chunk_start))
	append(&ranges, ..wide[:])
	resize(&indices, at)
	return
}

// Flat roofs and their walls in one mesh of vertices of their own.
// `unified_mesh_destroy` frees it, unless its lists go elsewhere.
@(private)
Unified_Mesh :: struct {
	vertices:  [dynamic]Extrusion_Unified_Vertex, // Owned.
	indices:   [dynamic]u16, // Owned.
	segments:  [dynamic]Segment_Base, // Owned.
	// The centroids of the polygons that have a vertex, with their numbers of
	// `vertices`, in their order.
	centroids: [dynamic]Fill_Extrusion_Bucket_Centroid, // Owned.
	// Where each of `vertices` is, or nothing where the caller needs none.
	positions: [dynamic][2]i16, // Owned.
}

@(private)
unified_mesh_destroy :: proc(self: ^Unified_Mesh) {
	delete(self.vertices)
	delete(self.indices)
	delete(self.segments)
	delete(self.centroids)
	delete(self.positions)
	self^ = {}
}

// The mesh of `programs_fill_extrusion_unified`, of the polygons of `centroids`,
// whose vertices are `vertices` and whose roofs are `triangles` in `segments`.
// It has the vertices that a roof's triangle reads, and four for each wall that
// is drawn, whose features' rows must fit 16 bits. `keep_positions` keeps the
// vertices' places too. Returns memory from `allocator`; free it with
// `unified_mesh_destroy`.
@(private, require_results)
build_unified_quad_mesh :: proc(
	vertices: []$V,
	triangles: []u16,
	segments: []Segment_Base,
	centroids: []Fill_Extrusion_Bucket_Centroid,
	keep_positions: bool,
	allocator := context.allocator,
) -> Unified_Mesh {
	// The segment for `count` more vertices, from the last one on.
	segment_for :: proc(mesh: ^Unified_Mesh, count: int) -> ^Segment_Base {
		if len(mesh.segments) != 0 {
			last := &mesh.segments[len(mesh.segments) - 1]
			if last.vertex_offset + last.vertex_length == len(mesh.vertices) &&
			   last.vertex_length + count <= MAX_SEGMENT_VERTICES {
				return last
			}
		}
		append(&mesh.segments, segment_base_make(len(mesh.vertices), len(mesh.indices)))
		return &mesh.segments[len(mesh.segments) - 1]
	}
	append_vertex :: proc(mesh: ^Unified_Mesh, pos: [2]i16, normal_t: u16, feature: u32, keep_positions: bool) {
		append(&mesh.vertices, Extrusion_Unified_Vertex{pos = pos, normal_t = {normal_t, u16(feature)}})
		if keep_positions {
			append(&mesh.positions, pos)
		}
	}
	append_wall :: proc(mesh: ^Unified_Mesh, segment: ^Segment_Base, from, to: Outline_Vertex, keep_positions: bool) {
		edge := [2]f32{f32(to.pos.x) - f32(from.pos.x), f32(to.pos.y) - f32(from.pos.y)}
		inverse := 1.0 / math.sqrt(edge.x * edge.x + edge.y * edge.y)
		own := [2]f32{-edge.y * inverse, edge.x * inverse}
		from_normal := pack_wall_normal_bottom(unpack_wall_normal(from.word, own))
		to_normal := pack_wall_normal_bottom(unpack_wall_normal(to.word, own))
		append_quad(&mesh.indices, u16(segment.vertex_length))
		// The order of the static quad's corners.
		append_vertex(mesh, to.pos, to_normal, from.feature, keep_positions)
		append_vertex(mesh, to.pos, to_normal | 1, from.feature, keep_positions)
		append_vertex(mesh, from.pos, from_normal, from.feature, keep_positions)
		append_vertex(mesh, from.pos, from_normal | 1, from.feature, keep_positions)
		segment.vertex_length += 4
		segment.index_length += 6
	}

	roof_indices, walls := 0, 0
	for segment in segments {
		roof_indices += segment.index_length
	}
	for i in 0 ..< len(vertices) {
		walls += int(starts_wall(vertices, i))
	}
	capacity := max(len(vertices) - len(centroids), 0) + 4 * walls
	mesh := Unified_Mesh {
		vertices  = make([dynamic]Extrusion_Unified_Vertex, 0, capacity, allocator),
		indices   = make([dynamic]u16, 0, roof_indices + 6 * walls, allocator),
		segments  = make([dynamic]Segment_Base, allocator),
		centroids = make([dynamic]Fill_Extrusion_Bucket_Centroid, 0, len(centroids), allocator),
		positions = make([dynamic][2]i16, 0, capacity if keep_positions else 0, allocator),
	}
	// Where each of `vertices` is in its segment of the mesh, plus one: 0 for one
	// that no triangle has read.
	placed := make([]u32, len(vertices), allocator)
	defer delete(placed, allocator)
	roofs := Roof_Triangles {
		indices  = triangles,
		segments = segments,
	}
	start := 0
	for polygon in centroids {
		count := int(polygon.vertex_count)
		end := min(start + count, len(vertices))
		defer start = end
		before := len(mesh.vertices)
		// A roof vertex and a wall's quad for each of its vertices.
		if most := 5 * count; most <= MAX_SEGMENT_VERTICES {
			segment := segment_for(&mesh, most)
			for triangle in roof_triangles_next(&roofs, start, end) {
				for i in triangle {
					if placed[i] == 0 {
						vertex := outline_vertex(vertices[i])
						append_vertex(&mesh, vertex.pos, 0, vertex.feature, keep_positions)
						segment.vertex_length += 1
						placed[i] = u32(segment.vertex_length)
					}
					append(&mesh.indices, u16(placed[i] - 1))
				}
				segment.index_length += 3
			}
			for i in start ..< end - 1 {
				if starts_wall(vertices, i) {
					from, to := outline_vertex(vertices[i]), outline_vertex(vertices[i + 1])
					append_wall(&mesh, segment, from, to, keep_positions)
				}
			}
		} else {
			primitives := make([dynamic][3]u32, allocator)
			defer delete(primitives)
			for triangle in roof_triangles_next(&roofs, start, end) {
				append(
					&primitives,
					[3]u32{u32(triangle[0] - start), u32(triangle[1] - start), u32(triangle[2] - start)},
				)
			}
			if len(primitives) != 0 {
				for vertex in vertices[start:end] {
					vertex := outline_vertex(vertex)
					append_vertex(&mesh, vertex.pos, 0, vertex.feature, keep_positions)
				}
				indexed := Indexed {
					indexes  = &mesh.indices,
					segments = &mesh.segments,
				}
				indexed_add(&indexed, &mesh.vertices, before, primitives[:])
				// The copies are a roof's vertices, for which the ground at their
				// own place doesn't matter.
				for keep_positions && len(mesh.positions) < len(mesh.vertices) {
					append(&mesh.positions, polygon.point)
				}
			}
			for i in start ..< end - 1 {
				if starts_wall(vertices, i) {
					from, to := outline_vertex(vertices[i]), outline_vertex(vertices[i + 1])
					append_wall(&mesh, segment_for(&mesh, 4), from, to, keep_positions)
				}
			}
		}
		if added := len(mesh.vertices) - before; added > 0 {
			append(&mesh.centroids, Fill_Extrusion_Bucket_Centroid{polygon.point, u32(added)})
		}
	}
	// A polygon without a roof or a wall may have left one without indices.
	kept := 0
	for segment in mesh.segments {
		if segment.index_length > 0 {
			mesh.segments[kept] = segment
			kept += 1
		}
	}
	resize(&mesh.segments, kept)
	// A roof with holes or clipped edges reads fewer vertices than the bucket has.
	if cap(mesh.vertices) - len(mesh.vertices) > len(mesh.vertices) / 16 {
		shrink(&mesh.vertices)
	}
	if cap(mesh.positions) - len(mesh.positions) > len(mesh.positions) / 16 {
		shrink(&mesh.positions)
	}
	return mesh
}

// A polygon's centroid, and the number of vertices it laid out.
@(private)
Fill_Extrusion_Bucket_Centroid :: struct {
	point:        [2]i16,
	vertex_count: u32,
}

// The least x and y, then the greatest, as the engine's point bounds are.
@(private)
Fill_Extrusion_Bucket_Position_Bounds :: [2][2]i16

// Free it with `fill_extrusion_bucket_destroy`. `fill_extrusion_bucket_write`
// and `fill_extrusion_bucket_read` are written by hand: they need the binders'
// table.
@(private)
Fill_Extrusion_Bucket :: struct {
	layout:                  mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated), // Owned, from `allocator`.
	// The tile units in a meter on the ground at the tile's center
	// (`tile_units_per_ground_meter`), the scale that the layer's
	// distances in meters take across the tile.
	units_per_meter:         f64,
	vertices:                mln_engine.Geometry_List(Fill_Extrusion_Layout_Vertex), // Owned.
	// The vertices with their features' rows, of a bucket whose paint differs by
	// feature: `fill_extrusion_bucket_finish` makes them in place of `vertices`.
	row_vertices:            mln_engine.Geometry_List(Extrusion_Row_Vertex), // Owned.
	// Exclusive end of each feature's vertices, used only during layout; nil
	// where no layer's paint differs by feature. Doesn't cross the wire.
	row_ends:                Maybe([dynamic]int), // Owned.
	// Where each of `vertices` is on its roof, in a bucket with a roof that
	// isn't flat: empty in any other, whose draws are those of flat roofs.
	roofs:                   mln_engine.Geometry_List(Fill_Extrusion_Roof_Vertex), // Owned.
	// Each polygon's centroid (`polygon_centroid`), which its extrusion
	// stands on over terrain, with the number of `vertices` it laid out,
	// in their order.
	centroids:               [dynamic]Fill_Extrusion_Bucket_Centroid, // Owned.
	// Whether any layer sharing this bucket may darken its walls near the
	// ground, so upload retains vertex positions for terrain sampling.
	keep_positions:          bool,
	// Whether any layer sharing this bucket draws without a pattern, which draws
	// flat roofs and their walls in one mesh.
	has_plain_layer:         bool,
	// Whether any layer sharing this bucket draws a pattern, which draws roofs
	// and walls apart.
	has_pattern_layer:       bool,
	// Whether any layer sharing this bucket may darken the ground near walls,
	// which reads `vertices` even where the extrusions themselves don't.
	keep_outline_for_ground: bool,
	// Positions kept at upload when `keep_positions` is set and a draw reads
	// `vertices`, so wall occlusion can follow changes to the terrain. Doesn't
	// cross the wire.
	positions:               [dynamic][2]i16, // Owned.
	// Inclusive `{min, max}` bounds of the vertices, for culling shadow casters
	// and sampling the ground, computed once at upload. Doesn't cross the wire.
	position_bounds:         Fill_Extrusion_Bucket_Position_Bounds,
	triangles:               mln_engine.Geometry_List(u16), // Owned.
	triangle_segments:       [dynamic]Segment_Base, // Owned.
	// The triangles of the walls that draw as quads apart from their roofs
	// (`build_wall_indices`), their segments, and the vertices that the quads
	// are of: made at upload. Don't cross the wire.
	wall_indices:            mln_engine.Geometry_List(u16), // Owned.
	wall_segments:           [dynamic]Segment_Base, // Owned.
	wall_keep:               [dynamic]u64, // Owned.
	// The indices and ranges of flat roofs and their walls in one mesh, of
	// `vertices` where the device pulls them (`build_unified_pulled_indices`)
	// and else of `unified_vertices` (`build_unified_quad_mesh`): made at
	// upload. Don't cross the wire.
	unified_indices:         mln_engine.Geometry_List(u16), // Owned.
	unified_ranges:          [dynamic]mln_engine.Draw_Range, // Owned.
	unified_vertices:        mln_engine.Geometry_List(Extrusion_Unified_Vertex), // Owned.
	// `centroids` and `positions` of `unified_vertices`.
	unified_centroids:       [dynamic]Fill_Extrusion_Bucket_Centroid, // Owned.
	unified_positions:       [dynamic][2]i16, // Owned.
	// Whether the bucket has more feature rows than a unified vertex can name,
	// so that its flat roofs and walls draw apart too. Known at upload; doesn't
	// cross the wire.
	unified_row_overflow:    bool,
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	paint_property_binders:  mln_engine.Layer_Binders(Fill_Extrusion_Binders), // Owned.
	allocator:               runtime.Allocator, // the layout's
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `fill_extrusion_bucket_destroy`.
@(private, require_results)
fill_extrusion_bucket_clone :: proc(
	self: ^Fill_Extrusion_Bucket,
	allocator := context.allocator,
) -> Fill_Extrusion_Bucket {
	row_ends: Maybe([dynamic]int)
	if ends, ok := self.row_ends.?; ok {
		row_ends = slice.clone_to_dynamic(ends[:], allocator)
	}
	return {
		layout = mln_style.fill_extrusion_layout_properties_clone(&self.layout, allocator),
		units_per_meter = self.units_per_meter,
		vertices = mln_engine.geometry_list_clone(&self.vertices, allocator),
		row_vertices = mln_engine.geometry_list_clone(&self.row_vertices, allocator),
		row_ends = row_ends,
		roofs = mln_engine.geometry_list_clone(&self.roofs, allocator),
		centroids = slice.clone_to_dynamic(self.centroids[:], allocator),
		keep_positions = self.keep_positions,
		has_plain_layer = self.has_plain_layer,
		has_pattern_layer = self.has_pattern_layer,
		keep_outline_for_ground = self.keep_outline_for_ground,
		positions = slice.clone_to_dynamic(self.positions[:], allocator),
		position_bounds = self.position_bounds,
		triangles = mln_engine.geometry_list_clone(&self.triangles, allocator),
		triangle_segments = slice.clone_to_dynamic(self.triangle_segments[:], allocator),
		wall_indices = mln_engine.geometry_list_clone(&self.wall_indices, allocator),
		wall_segments = slice.clone_to_dynamic(self.wall_segments[:], allocator),
		wall_keep = slice.clone_to_dynamic(self.wall_keep[:], allocator),
		unified_indices = mln_engine.geometry_list_clone(&self.unified_indices, allocator),
		unified_ranges = slice.clone_to_dynamic(self.unified_ranges[:], allocator),
		unified_vertices = mln_engine.geometry_list_clone(&self.unified_vertices, allocator),
		unified_centroids = slice.clone_to_dynamic(self.unified_centroids[:], allocator),
		unified_positions = slice.clone_to_dynamic(self.unified_positions[:], allocator),
		unified_row_overflow = self.unified_row_overflow,
		subdivision_granularity = self.subdivision_granularity,
		paint_property_binders = mln_engine.layer_binders_clone(
			&self.paint_property_binders,
			fill_extrusion_binders_type.clone,
			allocator,
		),
		allocator = allocator,
	}
}

@(private)
fill_extrusion_bucket_destroy :: proc(self: ^Fill_Extrusion_Bucket) {
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	mln_style.fill_extrusion_layout_properties_destroy(&self.layout, allocator)
	mln_engine.geometry_list_destroy(&self.vertices)
	mln_engine.geometry_list_destroy(&self.row_vertices)
	if ends, ok := self.row_ends.?; ok {
		delete(ends)
	}
	mln_engine.geometry_list_destroy(&self.roofs)
	delete(self.centroids)
	delete(self.positions)
	mln_engine.geometry_list_destroy(&self.triangles)
	delete(self.triangle_segments)
	mln_engine.geometry_list_destroy(&self.wall_indices)
	delete(self.wall_segments)
	delete(self.wall_keep)
	mln_engine.geometry_list_destroy(&self.unified_indices)
	delete(self.unified_ranges)
	mln_engine.geometry_list_destroy(&self.unified_vertices)
	delete(self.unified_centroids)
	delete(self.unified_positions)
	mln_engine.layer_binders_destroy(&self.paint_property_binders)
	self^ = {}
}

// Writes the fields in order but `row_ends` and those made at upload:
// `positions`, `position_bounds`, and those of the walls' quads and the unified
// meshes.
@(private = "file")
fill_extrusion_bucket_write :: proc(self: ^Fill_Extrusion_Bucket, w: ^mln_wire.Writer) {
	mln_style.fill_extrusion_layout_properties_write(&self.layout, w)
	mln_wire.f64_write(&self.units_per_meter, w)
	mln_engine.geometry_list_write(&self.vertices, w)
	mln_engine.geometry_list_write(&self.row_vertices, w)
	mln_engine.geometry_list_write(&self.roofs, w)
	mln_wire.write_varint(w, u64(len(self.centroids)))
	for &centroid in self.centroids {
		mln_wire.i16_write(&centroid.point[0], w)
		mln_wire.i16_write(&centroid.point[1], w)
		mln_wire.u32_write(&centroid.vertex_count, w)
	}
	mln_wire.bool_write(&self.keep_positions, w)
	mln_wire.bool_write(&self.has_plain_layer, w)
	mln_wire.bool_write(&self.has_pattern_layer, w)
	mln_wire.bool_write(&self.keep_outline_for_ground, w)
	mln_engine.geometry_list_write(&self.triangles, w)
	// Written out, since `mln_wire`'s procs for lists don't know this package's
	// types.
	mln_wire.write_varint(w, u64(len(self.triangle_segments)))
	for &segment in self.triangle_segments {
		segment_base_write(&segment, w)
	}
	mln_style.subdivision_granularity_setting_write(&self.subdivision_granularity, w)
	mln_engine.layer_binders_write(&self.paint_property_binders, w, &fill_extrusion_binders_type)
}

// Reads what `fill_extrusion_bucket_write` wrote, into memory from
// `context.allocator`. Free it with `fill_extrusion_bucket_destroy`.
@(private = "file")
fill_extrusion_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Fill_Extrusion_Bucket, ok: bool) {
	read: {
		value.allocator = context.allocator
		value.layout = mln_style.fill_extrusion_layout_properties_read(type_of(value.layout), r) or_break read
		value.units_per_meter = mln_wire.f64_read(f64, r) or_break read
		value.vertices = mln_engine.geometry_list_read(type_of(value.vertices), r) or_break read
		value.row_vertices = mln_engine.geometry_list_read(type_of(value.row_vertices), r) or_break read
		value.roofs = mln_engine.geometry_list_read(type_of(value.roofs), r) or_break read
		centroid_count := mln_wire.reader_length_of(r, Fill_Extrusion_Bucket_Centroid) or_break read
		value.centroids = make([dynamic]Fill_Extrusion_Bucket_Centroid, centroid_count)
		for &centroid in value.centroids {
			centroid.point[0] = mln_wire.i16_read(i16, r) or_break read
			centroid.point[1] = mln_wire.i16_read(i16, r) or_break read
			centroid.vertex_count = mln_wire.u32_read(u32, r) or_break read
		}
		value.keep_positions = mln_wire.bool_read(bool, r) or_break read
		value.has_plain_layer = mln_wire.bool_read(bool, r) or_break read
		value.has_pattern_layer = mln_wire.bool_read(bool, r) or_break read
		value.keep_outline_for_ground = mln_wire.bool_read(bool, r) or_break read
		value.positions = make([dynamic][2]i16)
		value.triangles = mln_engine.geometry_list_read(type_of(value.triangles), r) or_break read
		segment_count := mln_wire.reader_length_of(r, Segment_Base) or_break read
		value.triangle_segments = make([dynamic]Segment_Base, segment_count)
		for &segment in value.triangle_segments {
			segment = segment_base_read(Segment_Base, r) or_break read
		}
		value.wall_indices = mln_engine.geometry_list_default(u16)
		value.wall_segments = make([dynamic]Segment_Base)
		value.wall_keep = make([dynamic]u64)
		value.unified_indices = mln_engine.geometry_list_default(u16)
		value.unified_ranges = make([dynamic]mln_engine.Draw_Range)
		value.unified_vertices = mln_engine.geometry_list_default(Extrusion_Unified_Vertex)
		value.unified_centroids = make([dynamic]Fill_Extrusion_Bucket_Centroid)
		value.unified_positions = make([dynamic][2]i16)
		value.subdivision_granularity = mln_style.subdivision_granularity_setting_read(
			mln_style.Subdivision_Granularity_Setting,
			r,
		) or_break read
		value.paint_property_binders = mln_engine.layer_binders_read(r, &fill_extrusion_binders_type) or_break read
		return value, true
	}
	fill_extrusion_bucket_destroy(&value)
	return {}, false
}

// The direction of the normal each vertex of `ring` gives the walls on
// either side of it, for lighting that blends across a rounded corner. Where
// the ring turns by under 35°, the walls share a wall's own normal if it is
// at least twice as long as the other, and otherwise the sum of both walls'
// normals weighted by their lengths. At a sharper turn, or next to an edge
// that `has_wall` rejects, each wall keeps its own (nil). A closed ring's
// first and last vertex join its last and first wall.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
shared_wall_normals :: proc(
	ring: [][2]i16,
	$has_wall: proc(a, b: [2]i16) -> bool,
	allocator := context.allocator,
) -> []Maybe([2]f64) {
	n := len(ring)
	// The normal of the wall from vertex i to vertex i + 1, as long as it.
	perps := make([dynamic]Maybe([2]f64), 0, max(n - 1, 0))
	defer delete(perps)
	for i in 1 ..< n {
		a, b := ring[i - 1], ring[i]
		perp: Maybe([2]f64)
		if has_wall(a, b) {
			perp = [2]f64{-(f64(b.y) - f64(a.y)), f64(b.x) - f64(a.x)}
		}
		append(&perps, perp)
	}
	closed := n > 2 && ring[0] == ring[n - 1]
	normals := make([dynamic]Maybe([2]f64), 0, n, allocator)
	for i in 0 ..< n {
		incoming, outgoing: Maybe([2]f64)
		if i > 0 {
			incoming = perps[i - 1]
		} else if closed {
			incoming = perps[n - 2]
		}
		if i + 1 < n {
			outgoing = perps[i]
		} else if closed {
			outgoing = perps[0]
		}
		a, has_a := incoming.?
		b, has_b := outgoing.?
		normal: Maybe([2]f64)
		if has_a && has_b {
			len_a, len_b := support.hypot(a.x, a.y), support.hypot(b.x, b.y)
			if linalg.dot(a, b) < math.cos(mln_style.deg2rad(35.0)) * len_a * len_b {
				normal = nil
			} else if len_a >= 2.0 * len_b {
				normal = a
			} else if len_b >= 2.0 * len_a {
				normal = b
			} else {
				normal = a + b
			}
		}
		append(&normals, normal)
	}
	return normals[:]
}

// The distance from `a` to `b`, cast to `u16` through a wider integer,
// keeping the low bits.
@(private = "file", require_results)
dist_u16 :: proc(a, b: [2]f64) -> u16 {
	return u16(support.saturating_cast(i64, linalg.distance(a, b)))
}

// A bucket with no features of the layers of `paint_property_binders`,
// laid out as `layout` says and split as `subdivision_granularity`
// says, in a tile with `units_per_meter` tile units in a meter on the
// ground (`tile_units_per_ground_meter`).
//
// Takes ownership of `layout`, whose memory is from `allocator`, and of
// `paint_property_binders`. Returns memory from `allocator`; free it with
// `fill_extrusion_bucket_destroy`.
@(private, require_results)
fill_extrusion_bucket_make :: proc(
	layout: mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	paint_property_binders: mln_engine.Layer_Binders(Fill_Extrusion_Binders),
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	units_per_meter: f64,
	allocator := context.allocator,
) -> Fill_Extrusion_Bucket {
	row_ends: Maybe([dynamic]int)
	for &layer in paint_property_binders.layers {
		if layer.binders.interleaved_vertex_buffer.stride != 0 {
			row_ends = make([dynamic]int, allocator)
			break
		}
	}
	return {
		layout = layout,
		units_per_meter = units_per_meter,
		vertices = mln_engine.geometry_list_default(Fill_Extrusion_Layout_Vertex, allocator),
		row_vertices = mln_engine.geometry_list_default(Extrusion_Row_Vertex, allocator),
		row_ends = row_ends,
		roofs = mln_engine.geometry_list_default(Fill_Extrusion_Roof_Vertex, allocator),
		centroids = make([dynamic]Fill_Extrusion_Bucket_Centroid, allocator),
		has_plain_layer = true,
		positions = make([dynamic][2]i16, allocator),
		triangles = mln_engine.geometry_list_default(u16, allocator),
		triangle_segments = make([dynamic]Segment_Base, allocator),
		wall_indices = mln_engine.geometry_list_default(u16, allocator),
		wall_segments = make([dynamic]Segment_Base, allocator),
		wall_keep = make([dynamic]u64, allocator),
		unified_indices = mln_engine.geometry_list_default(u16, allocator),
		unified_ranges = make([dynamic]mln_engine.Draw_Range, allocator),
		unified_vertices = mln_engine.geometry_list_default(Extrusion_Unified_Vertex, allocator),
		unified_centroids = make([dynamic]Fill_Extrusion_Bucket_Centroid, allocator),
		unified_positions = make([dynamic][2]i16, allocator),
		subdivision_granularity = subdivision_granularity,
		paint_property_binders = paint_property_binders,
		allocator = allocator,
	}
}

// A vertex at `p`, whose wall to the next vertex is drawn unless
// `is_discarded`. Its walls share `shared_normal`, if any, where they
// meet.
@(private, require_results)
fill_extrusion_bucket_layout_vertex :: proc(
	p: [2]i16,
	edge_distance: u16,
	is_discarded: bool,
	shared_normal: Maybe([2]f64),
) -> Fill_Extrusion_Layout_Vertex {
	// The shared normal's angle from -π, in 2^14ths of a turn, above a
	// bit that says there is one.
	normal: u16
	if n, ok := shared_normal.?; ok {
		turn := support.atan2(n.y, n.x) / mln_engine.M2PI + 0.5
		normal = ((support.saturating_cast(u16, support.round(turn * 16384.0)) % 16384) << 2) | 2
	}
	return {
		a1 = p,
		// The edge distance, which fill-extrusion patterns wrap along.
		a2 = {normal | u16(is_discarded), edge_distance},
	}
}

@(private, require_results)
fill_extrusion_bucket_light_color :: proc(light: ^mln_engine.Evaluated_Light) -> [3]f32 {
	color := mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&light.color))
	return color.rgb
}

@(private, require_results)
fill_extrusion_bucket_light_intensity :: proc(light: ^mln_engine.Evaluated_Light) -> f32 {
	return mln_style.evaluated_uniform(&light.intensity)
}

// Whether the bucket has anything to draw.
@(private, require_results)
fill_extrusion_bucket_has_data :: proc(self: ^Fill_Extrusion_Bucket) -> bool {
	return len(self.triangle_segments) != 0
}

// Whether a roof of the bucket isn't flat, which its draws then read
// `roofs` for.
@(private, require_results)
fill_extrusion_bucket_has_pitched_roofs :: proc(self: ^Fill_Extrusion_Bucket) -> bool {
	return !mln_engine.geometry_list_is_empty(&self.roofs)
}

// Whether the quads of the walls that draw apart from their roofs have those of
// the vertex `i`.
@(private, require_results)
fill_extrusion_bucket_keeps_wall_quad :: proc(self: ^Fill_Extrusion_Bucket, i: int) -> bool {
	return keeps_bit(self.wall_keep[:], i)
}

// How the roofs of `feature` are laid out, as the bucket's layout says
// for it in the tile of `cx`, whose world the result borrows.
@(private = "file", require_results)
fill_extrusion_bucket_roof_style :: proc(
	self: ^Fill_Extrusion_Bucket,
	cx: ^mln_engine.Build_Cx(mln_style.Fill_Extrusion),
	feature: ^mln_style.Geometry_Tile_Feature,
) -> Roof_Style {
	// Every roof of most layers is flat.
	if shape, ok := self.layout.fill_extrusion_roof_shape.(mln_style.Fill_Extrusion_Roof_Shape_Type);
	   ok && shape == .Flat {
		return roof_style_flat
	}
	context_ := mln_style.Evaluation_Context {
		zoom      = f64(cx.parameters.tile_id.overscaled_z),
		feature   = feature,
		canonical = &cx.parameters.tile_id.canonical,
		world     = &cx.parameters.world,
	}
	shape := mln_style.evaluated_evaluate(&self.layout.fill_extrusion_roof_shape, &context_)
	if shape == .Flat {
		return roof_style_flat
	}
	direction := mln_style.evaluated_evaluate(&self.layout.fill_extrusion_roof_direction, &context_)
	orientation := mln_style.evaluated_evaluate(&self.layout.fill_extrusion_roof_orientation, &context_)
	return {shape = shape, direction = direction, orientation = orientation, world = &cx.parameters.world}
}

// What names the roofs' files, which exist only with their feature, and below what
// names the files of the layer type. The rest of this file is outside, for
// derive_gen's markers.
when FEATURE_FILL_EXTRUSION_ROOF {
	// The roof over `polygon`, an outer ring and its holes whose centroid
	// is `centroid`, in the tile `canonical`, built in `tessellator`'s
	// scratch, which the result borrows. `ok` is false for a flat roof, and for a polygon
	// that no other can be laid out over, which is flat too.
	@(private, require_results)
	roof_style_lay_out :: proc(
		self: ^Roof_Style,
		polygon: []mln_style.Geometry_Coordinates,
		canonical: mln_style.Canonical_Tile_ID,
		centroid: [2]i16,
		tessellator: ^Tessellator,
	) -> (
		laid_out: Laid_Out_Roof,
		ok: bool,
	) {
		if self.shape == .Flat {
			return {}, false
		}
		canonical := canonical
		// A meter east and a meter north at the polygon, in tile units.
		per_meter := mercator_tile_units_per_meter(canonical)
		east, north := [2]f64{1, 0} * per_meter, [2]f64{0, -1} * per_meter
		if frame, framed := mln_style.world_mapping_tile_ground_frame(self.world, &canonical, ([2]f64)(centroid));
		   framed {
			east, north = frame.east, frame.north
		}
		direction: Direction
		switch self.orientation {
		case .Along:
			direction = Direction_Along{}
		case .Across:
			direction = Direction_Across{}
		}
		if self.direction > mln_style.NO_NUMBER {
			sin, cos := support.sin_cos(math.to_radians(f64(self.direction)))
			if facing, faces := glam.d_vec2_try_normalize(east * sin + north * cos); faces {
				direction = Direction_Facing(facing)
			}
		}
		roof := roof_build(polygon, self.shape, direction, tessellator)
		if roof == nil {
			return {}, false
		}
		// The roof's triangles index its outline's vertices and its own in
		// one segment: a roof spread over several would draw from copies of
		// them, and a copy of an outline vertex draws a wall.
		if roof_vertex_count(roof) > MAX_SEGMENT_VERTICES {
			return {}, false
		}
		units_per_meter := math.sqrt(linalg.length(east) * linalg.length(north))
		height := roof.run / units_per_meter * support.tan(math.to_radians(default_pitch(self.shape)))
		pitch_height_steps := support.saturating_cast(
			u16,
			support.clamp_nan(support.round(height * ROOF_HEIGHT_STEPS), 1.0, f64(max(u16))),
		)
		return {roof = roof, pitch_height_steps = pitch_height_steps, units_per_meter = units_per_meter}, true
	}

	// A polygon's roof, laid out in its tile. Stack-built; never stored.
	@(private)
	Laid_Out_Roof :: struct {
		roof:               ^Roof, // Borrowed: valid until the next roof built with the same tessellator.
		// How high the roof is at its shape's pitch, in `ROOF_HEIGHT_STEPS`
		// of a meter, as its vertices hold it: its height where the style sets
		// none.
		pitch_height_steps: u16,
		// The tile units in a meter at the polygon.
		units_per_meter:    f64,
	}

	// How high the roof is at its shape's pitch, in meters.
	@(private, require_results)
	laid_out_roof_pitch_height :: proc(self: ^Laid_Out_Roof) -> f64 {
		return f64(self.pitch_height_steps) / ROOF_HEIGHT_STEPS
	}
}

when FEATURE_LAYER_FILL_EXTRUSION {
	// A roof vertex of its own, which draws no wall.
	@(private = "file", require_results)
	roof_vertex :: proc(p: [2]i16) -> Fill_Extrusion_Layout_Vertex {
		return fill_extrusion_bucket_layout_vertex(p, 0, true, nil)
	}

	// `triangles` with the `skip` vertices before theirs in the mesh counted.
	// Returns memory from `allocator`; free it with `delete`.
	@(private = "file", require_results)
	skipping :: proc(triangles: [][3]u32, skip: u32, allocator := context.allocator) -> [][3]u32 {
		mesh := make([][3]u32, len(triangles), allocator)
		for triangle, i in triangles {
			mesh[i] = triangle + skip
		}
		return mesh
	}

	// Lengthens `roofs` to `len_` with zero values. Its buffer grows to twice
	// its capacity at least: `resize` allocates exactly `len_`, so that a
	// polygon at a time would copy it for each.
	@(private = "file")
	grow_roofs :: proc(roofs: ^[dynamic]Fill_Extrusion_Roof_Vertex, len_: int) {
		if len_ > cap(roofs) {
			reserve(roofs, max(len_, 2 * cap(roofs)))
		}
		resize(roofs, len_)
	}

	// Appends the outline of `polygon`: each vertex of a ring is a wall
	// instance up to the next one, the last vertex ends the ring. Edges on
	// the lines the tile was clipped at have no walls, and neither do rings
	// in the tile's buffer, which the neighbouring tile draws. With rounded
	// corners, the walls of an arc share their normals.
	//
	// A ring `R` is a slice or `[dynamic]` of `[2]i16`.
	@(private = "file")
	fill_extrusion_bucket_add_outline :: proc(
		self: ^Fill_Extrusion_Bucket,
		polygon: []$R,
		rounded: bool,
	) where intrinsics.type_is_slice(R) ||
		intrinsics.type_is_dynamic_array(R) {
		vertices := mln_engine.geometry_list_values(&self.vertices)
		for &points in polygon {
			ring := points[:]
			outside := is_entirely_outside(ring)
			normals: []Maybe([2]f64) // Nothing if not `rounded`.
			defer delete(normals, context.allocator)
			if rounded {
				normals = shared_wall_normals(ring, proc(a, b: [2]i16) -> bool {
					return a != b && !is_boundary_edge(a, b)
				})
			}
			edge_distance := 0
			for p, i in ring {
				last := i + 1 == len(ring)
				next := p if last else ring[i + 1]
				is_discarded := outside || last || is_boundary_edge(p, next)

				shared_normal := normals[i] if rounded else nil
				append(
					vertices,
					fill_extrusion_bucket_layout_vertex(p, u16(edge_distance), is_discarded, shared_normal),
				)

				// Walls that aren't drawn don't move the pattern along.
				if !is_discarded {
					dist := int(dist_u16(([2]f64)(p), ([2]f64)(next)))
					if edge_distance + dist > int(max(u16)) {
						edge_distance = 0
					}

					edge_distance += dist
				}
			}
		}
	}

	// Adds the walls and the roof of one polygon, an outer ring and its holes.
	// The roof's vertices are the outline's, unless it is the globe's
	// subdivided `roof` (nil: none), which has vertices of its own.
	//
	// A ring `R` is a slice or `[dynamic]` of `[2]i16`.
	@(private = "file")
	fill_extrusion_bucket_add_polygon :: proc(
		self: ^Fill_Extrusion_Bucket,
		polygon: []$R,
		rounded: bool,
		roof: ^Subdivided_Polygon,
		tessellator: ^Tessellator,
	) where intrinsics.type_is_slice(R) ||
		intrinsics.type_is_dynamic_array(R) {
		first := mln_engine.geometry_list_len(&self.vertices)
		fill_extrusion_bucket_add_outline(self, polygon, rounded)
		vertices := mln_engine.geometry_list_values(&self.vertices)
		triangles := Indexed {
			indexes  = mln_engine.geometry_list_values(&self.triangles),
			segments = &self.triangle_segments,
		}
		if roof != nil {
			roof_first := len(vertices)
			for p in roof.vertices {
				append(vertices, roof_vertex(p))
			}
			// The roof's mesh starts at the outline when both fit in a
			// segment, so that the next polygon's roof, after its own
			// outline, continues the segment rather than starting one: a
			// segment is a draw.
			mesh_first := first if len(vertices) - first <= MAX_SEGMENT_VERTICES else roof_first
			mesh := skipping(roof.triangles[:], u32(roof_first - mesh_first))
			defer delete(mesh)
			indexed_add(&triangles, vertices, mesh_first, mesh)
		} else {
			// A roof too large for a segment copies the vertices it
			// spreads over several, and copies of the outline's would
			// draw walls: it gets vertices of its own.
			roof_first := first
			if len(vertices) - first > MAX_SEGMENT_VERTICES {
				roof_first = len(vertices)
				for &ring in polygon {
					for p in ring {
						append(vertices, roof_vertex(p))
					}
				}
			}
			// Counter-clockwise. The triangles are the tessellator's scratch, which
			// this is the one reader of.
			mesh := tessellator_triangulate(tessellator, polygon)
			for &triangle in mesh {
				triangle = triangle.xzy
			}
			indexed_add(&triangles, vertices, roof_first, mesh)
		}
	}

	// Adds the extrusions of the polygons of `geometry`, a feature's in
	// the tile `canonical`, under the roofs of `style`. Borrows every argument.
	@(private)
	fill_extrusion_bucket_add_geometry :: proc(
		self: ^Fill_Extrusion_Bucket,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		canonical: mln_style.Canonical_Tile_ID,
		style: ^Roof_Style,
		tessellator: ^Tessellator,
	) {
		flat := style.shape == .Flat
		distance := f64(mln_style.evaluated_uniform(&self.layout.fill_extrusion_rounded_corner_distance))
		rounded := flat && distance > 0.0
		polygons := mln_style.classify_rings(geometry)
		defer {
			support.destroy_all(polygons[:], mln_style.tile_feature_geometry_collection_destroy)
			delete(polygons, context.allocator)
		}
		for &polygon in polygons {
			// Optimize polygons with many interior rings for earcut
			// tessellation.
			mln_engine.limit_holes(&polygon, 500)
			centroid := polygon_centroid(polygon.rings[:])

			if rounded {
				rounded_polygon := round_polygon_corners(&polygon, distance * self.units_per_meter)
				mln_style.tile_feature_geometry_collection_destroy(&polygon)
				polygon = rounded_polygon
			}

			// The neighbouring tile draws a polygon that lies in this tile's
			// buffer.
			if len(polygon.rings) == 0 || is_entirely_outside(polygon.rings[0][:]) {
				continue
			}

			granularity := mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
				self.subdivision_granularity.fill,
				canonical.z,
			)
			first := mln_engine.geometry_list_len(&self.vertices)
			pitched := false
			when FEATURE_FILL_EXTRUSION_ROOF {
				pitched =
					!flat && fill_extrusion_bucket_add_pitched(self, &polygon, canonical, style, centroid, tessellator)
			}
			if pitched {
				// Its vertices are in.
			} else if granularity >= 2 {
				// On the globe the walls follow subdivided rings and the roof
				// is a subdivided mesh of its own.
				subdivided_rings := make([dynamic]mln_style.Geometry_Coordinates, 0, len(polygon.rings))
				defer {
					for ring in subdivided_rings {
						delete(ring)
					}
					delete(subdivided_rings)
				}
				for ring in polygon.rings {
					append(&subdivided_rings, subdivide_vertex_line(ring[:], granularity, true))
				}
				roof := subdivide_polygon(&polygon, canonical, granularity, false, tessellator)
				defer subdivided_polygon_destroy(&roof)
				fill_extrusion_bucket_add_polygon(self, subdivided_rings[:], rounded, &roof, tessellator)
			} else {
				fill_extrusion_bucket_add_polygon(self, polygon.rings[:], rounded, nil, tessellator)
			}
			// A flat roof's vertices in a bucket with roofs that aren't.
			if fill_extrusion_bucket_has_pitched_roofs(self) {
				grow_roofs(mln_engine.geometry_list_values(&self.roofs), mln_engine.geometry_list_len(&self.vertices))
			}
			append(
				&self.centroids,
				Fill_Extrusion_Bucket_Centroid{centroid, u32(mln_engine.geometry_list_len(&self.vertices) - first)},
			)
		}
	}
}

when FEATURE_FILL_EXTRUSION_ROOF {
	// Adds the walls and the roof of `polygon`, an outer ring and its holes
	// whose centroid is `centroid`, under the roof of `style`, which isn't
	// flat. Adds nothing and returns `false` for a polygon that such a roof
	// can't be laid out over, which is flat. On the globe, the roof and the
	// walls under it aren't split on the tile's grid as a flat one's are:
	// a building is too small to bend with the globe.
	@(private = "file", require_results)
	fill_extrusion_bucket_add_pitched :: proc(
		self: ^Fill_Extrusion_Bucket,
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		canonical: mln_style.Canonical_Tile_ID,
		style: ^Roof_Style,
		centroid: [2]i16,
		tessellator: ^Tessellator,
	) -> bool {
		laid_out := roof_style_lay_out(style, polygon.rings[:], canonical, centroid, tessellator) or_return
		// A vertex holds its slope as the roof's rise over a tile unit at
		// the height its pitch gives it.
		height := laid_out.pitch_height_steps
		height_units := laid_out_roof_pitch_height(&laid_out) * laid_out.units_per_meter
		built := laid_out.roof

		first := mln_engine.geometry_list_len(&self.vertices)
		// The vertices before this roof are those of flat roofs.
		roofs := mln_engine.geometry_list_values(&self.roofs)
		grow_roofs(roofs, first)
		fill_extrusion_bucket_add_outline(self, built.outline[:], false)
		rings := roof_rings(built)
		for _, rises in roof_rings_next(&rings) {
			for rise, i in rises {
				next := rises[i + 1] if i + 1 < len(rises) else rise
				append(roofs, fill_extrusion_roof_vertex_outline(rise, height, next))
			}
		}

		vertices := mln_engine.geometry_list_values(&self.vertices)
		surface_first := len(vertices)
		// A flattened fan would cover recesses. At zero height draw the
		// triangulated footprint from the outline instead. Pitched walls have no
		// shared normal, leaving bits 2–4 of the first of `a2` for the flat cap,
		// the bulb and the underside respectively.
		onion := len(built.downward) > 0
		if onion {
			for &vertex in vertices[first:surface_first] {
				vertex.a2[0] |= 4
			}
			for vertex, i in built.vertices {
				append(
					vertices,
					Fill_Extrusion_Layout_Vertex{a1 = vertex.at, a2 = {1 | 8 | u16(built.downward[i]) << 4, 0}},
				)
			}
		} else {
			for vertex in built.vertices {
				append(vertices, roof_vertex(vertex.at))
			}
		}
		for vertex in built.vertices {
			gradient := ([2]f64)(vertex.gradient)
			append(roofs, fill_extrusion_roof_vertex_surface(vertex.fraction, height, gradient * height_units))
		}
		mesh := make([dynamic][3]u32, 0, len(built.triangles) + len(built.flat_cap))
		defer delete(mesh)
		for triangle in built.triangles {
			append(&mesh, triangle + u32(surface_first - first))
		}
		append(&mesh, ..built.flat_cap[:])
		triangles := Indexed {
			indexes  = mln_engine.geometry_list_values(&self.triangles),
			segments = &self.triangle_segments,
		}
		indexed_add(&triangles, vertices, first, mesh[:])
		return true
	}
}

@(private, rodata)
fill_extrusion_bucket_type := mln_engine.Bucket_Type(Fill_Extrusion_Bucket) {
	upload = fill_extrusion_bucket_upload,
	max_elevation = fill_extrusion_bucket_max_elevation,
	min_elevation = fill_extrusion_bucket_min_elevation,
	clone = proc(self: ^Fill_Extrusion_Bucket) -> Fill_Extrusion_Bucket {
		return fill_extrusion_bucket_clone(self)
	},
	destroy = fill_extrusion_bucket_destroy,
	write = fill_extrusion_bucket_write,
	read = fill_extrusion_bucket_read,
}

// Names the vectors that the draws of the bucket's layers read on the device
// (`walls_of` in layers_fill_extrusion_layer.odin), after making those that it
// has only there, and frees the vertices and triangles that none reads.
@(private = "file")
fill_extrusion_bucket_upload :: proc(self: ^Fill_Extrusion_Bucket, up: ^mln_engine.Upload) {
	if mln_engine.upload_caps(up) != nil {
		if mln_engine.geometry_list_is_empty(&self.row_vertices) {
			upload_outline(
				self,
				up,
				&self.vertices,
				proc(
					vertices: []Fill_Extrusion_Layout_Vertex,
					kept: Kept_Vertices,
				) -> [dynamic]Fill_Extrusion_Wall_Vertex {
					return wall_quad_vertices(vertices, kept)
				},
			)
		} else {
			upload_outline(
				self,
				up,
				&self.row_vertices,
				proc(vertices: []Extrusion_Row_Vertex, kept: Kept_Vertices) -> [dynamic]Wall_Row_Vertex {
					return wall_quad_row_vertices(vertices, kept)
				},
			)
		}
	}
	mln_engine.upload_rows(up, &self.paint_property_binders, &fill_extrusion_binders_type)
}

// `fill_extrusion_bucket_upload` of all but the rows of paint, for a device:
// `list` is the bucket's vertices, with or without their features' rows, and
// `make_quads` the proc that makes their walls' quads.
@(private = "file")
upload_outline :: proc(
	self: ^Fill_Extrusion_Bucket,
	up: ^mln_engine.Upload,
	list: ^mln_engine.Geometry_List($V),
	make_quads: proc(vertices: []V, kept: Kept_Vertices) -> [dynamic]$Q,
) {
	// Frees what `list` holds, which no draw reads.
	free_list :: proc(list: ^mln_engine.Geometry_List($T), allocator: runtime.Allocator) {
		mln_engine.geometry_list_destroy(list)
		list^ = mln_engine.geometry_list_default(T, allocator)
	}

	caps := mln_engine.upload_caps(up)
	allocator := self.wall_segments.allocator
	pitched := fill_extrusion_bucket_has_pitched_roofs(self)
	vertices := mln_engine.geometry_list_data(list)
	// A bucket that was uploaded has its meshes.
	makes := len(vertices) != 0 && !mln_engine.geometry_list_is_moved(&self.unified_indices)
	if makes && !caps.binds_vertex_buffers {
		// The features' rows ascend.
		self.unified_row_overflow = outline_vertex(vertices[len(vertices) - 1]).feature > u32(max(u16))
	}
	in_one := !pitched && self.has_plain_layer && !self.unified_row_overflow
	pulled := in_one && caps.binds_vertex_buffers
	meshed := in_one && !caps.binds_vertex_buffers
	apart := pitched || self.has_pattern_layer || self.unified_row_overflow

	if makes && in_one {
		triangles, segments := mln_engine.geometry_list_data(&self.triangles), self.triangle_segments[:]
		indices: [dynamic]u16
		delete(self.unified_ranges)
		if pulled {
			indices, self.unified_ranges = build_unified_pulled_indices(
				vertices,
				triangles,
				segments,
				self.centroids[:],
				allocator,
			)
		} else {
			mesh := build_unified_quad_mesh(
				vertices,
				triangles,
				segments,
				self.centroids[:],
				self.keep_positions,
				allocator,
			)
			defer delete(mesh.segments)
			indices = mesh.indices
			self.unified_ranges = make([dynamic]mln_engine.Draw_Range, 0, len(mesh.segments), allocator)
			for &segment in mesh.segments {
				append(&self.unified_ranges, segment_base_range(&segment))
			}
			mln_engine.geometry_list_destroy(&self.unified_vertices)
			self.unified_vertices = mln_engine.geometry_list_make(mesh.vertices)
			delete(self.unified_centroids)
			self.unified_centroids = mesh.centroids
			delete(self.unified_positions)
			self.unified_positions = mesh.positions
		}
		mln_engine.geometry_list_destroy(&self.unified_indices)
		self.unified_indices = mln_engine.geometry_list_make(indices)
	}
	if makes && apart && !layer_instanced_walls(caps) {
		mln_engine.geometry_list_destroy(&self.wall_indices)
		delete(self.wall_segments)
		delete(self.wall_keep)
		indices: [dynamic]u16
		kept: Kept_Vertices
		indices, self.wall_segments, self.wall_keep, kept.count = build_wall_indices(vertices, allocator)
		self.wall_indices = mln_engine.geometry_list_make(indices)
		kept.bits = self.wall_keep[:]
		if kept.count != 0 {
			mln_engine.upload_derive(up, list, make_quads, kept)
			if pitched {
				mln_engine.upload_derive(
					up,
					&self.roofs,
					proc(
						roofs: []Fill_Extrusion_Roof_Vertex,
						kept: Kept_Vertices,
					) -> [dynamic]Fill_Extrusion_Roof_Vertex {
						return wall_quad_roofs(roofs, kept)
					},
					kept,
				)
			}
		}
	}
	if makes {
		keep := self.keep_positions && (pulled || apart)
		clear(&self.positions)
		if keep {
			reserve(&self.positions, len(vertices))
		}
		min_, max_: [2]i16 = max(i16), min(i16)
		for vertex in vertices {
			pos := outline_vertex(vertex).pos
			min_, max_ = linalg.min(min_, pos), linalg.max(max_, pos)
			if keep {
				append(&self.positions, pos)
			}
		}
		self.position_bounds = {min_, max_}
	}

	if pulled || apart || self.keep_outline_for_ground {
		mln_engine.upload_list(up, list)
	} else {
		free_list(list, allocator)
	}
	if pitched {
		mln_engine.upload_list(up, &self.roofs)
	}
	if apart {
		mln_engine.upload_indexes(up, &self.triangles)
	} else {
		free_list(&self.triangles, allocator)
	}
	if len(self.wall_segments) != 0 {
		mln_engine.upload_indexes(up, &self.wall_indices)
	}
	if meshed {
		mln_engine.upload_list(up, &self.unified_vertices)
	}
	if len(self.unified_ranges) != 0 {
		mln_engine.upload_indexes(up, &self.unified_indices)
	}
}

// Pairs the vertices with their features' rows, once every feature is added.
@(private)
fill_extrusion_bucket_finish :: proc(self: ^Fill_Extrusion_Bucket) {
	ends, has_rows := self.row_ends.?
	if !has_rows {
		return
	}
	defer delete(ends)
	self.row_ends = nil
	rows_interleave(
		&self.vertices,
		&self.row_vertices,
		ends[:],
		proc(vertex: Fill_Extrusion_Layout_Vertex, feature: u32) -> Extrusion_Row_Vertex {
			return {pos = vertex.a1, decimals_ed = vertex.a2, feature = feature}
		},
	)
}

// The tallest extrusion's roof elevation: `max(height, base)` across
// layers, matching the shader clamp `height >= base`.
@(private = "file")
fill_extrusion_bucket_max_elevation :: proc(self: ^Fill_Extrusion_Bucket) -> f32 {
	tallest: f32
	for &layer in self.paint_property_binders.layers {
		binders := &layer.binders
		if height, ok := mln_engine.paint_property_binder_max(&binders.fill_extrusion_height).?; ok {
			tallest = support.max_num(tallest, height)
		}
		if base, ok := mln_engine.paint_property_binder_max(&binders.fill_extrusion_base).?; ok {
			tallest = support.max_num(tallest, base)
		}
	}
	return tallest
}

// The lowest data-driven base of `layer_id` in this bucket (0 or
// negative), used to extend the far plane below ground. Because shaders
// clamp `height >= base`, `base` is always the lowest drawn vertex.
@(private = "file")
fill_extrusion_bucket_min_elevation :: proc(self: ^Fill_Extrusion_Bucket, layer_id: string) -> f32 {
	binders := mln_engine.layer_binders_get(&self.paint_property_binders, layer_id)
	if binders == nil {
		return 0.0
	}
	value := mln_engine.paint_property_binder_data_min(&binders.fill_extrusion_base).? or_else 0.0
	return value if value < 0.0 else 0.0
}

// The pattern layout of fill-extrusion layers, which have no sort key: a marker,
// never a value (`Pattern_Layout`).
@(private)
Fill_Extrusion_Layout_Spec :: struct {
	type:   mln_style.Fill_Extrusion,
	bucket: Fill_Extrusion_Bucket,
	layout: mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
}

// The layout of the fill extrusion layer type. Not written after start.
@(private)
fill_extrusion_pattern_layout_type := pattern_layout_type(
	Fill_Extrusion_Layout_Spec,
	&mln_style.fill_extrusion_style_layer_type,
	&fill_extrusion_bucket_type,
)

// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_evaluate_layout :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
	parameters: ^mln_style.Property_Evaluation_Parameters,
) -> mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated) where S ==
	Fill_Extrusion_Layout_Spec {
	return mln_style.fill_extrusion_layout_properties_evaluate(&layer.style.layout, parameters)
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_pattern_property :: proc(
	$S: typeid,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
) -> ^mln_style.Evaluated(mln_style.Expression_Image) where S ==
	Fill_Extrusion_Layout_Spec {
	return &layer.paint.fill_extrusion_pattern
}

// Only polygons have an area to extrude.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_draws :: proc(
	$S: typeid,
	feature: ^mln_style.Geometry_Tile_Feature,
) -> bool where S ==
	Fill_Extrusion_Layout_Spec {
	return mln_style.geometry_tile_feature_feature_type(feature) == .Polygon
}

// Fill extrusions have no sort key.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_sorted :: proc(
	$S: typeid,
	leader: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
) -> bool where S ==
	Fill_Extrusion_Layout_Spec {
	return false
}

// Fill extrusions have no sort key.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_sort_key :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	feature: ^mln_style.Geometry_Tile_Feature,
	zoom: f64,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> f32 where S ==
	Fill_Extrusion_Layout_Spec {
	return 0.0
}

// Clones `layout`, which the bucket keeps.
// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_create_bucket :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	cx: ^mln_engine.Build_Cx(mln_style.Fill_Extrusion),
) -> Fill_Extrusion_Bucket where S ==
	Fill_Extrusion_Layout_Spec {
	units_per_meter := tile_units_per_ground_meter(&cx.parameters.world, cx.parameters.tile_id.canonical)
	bucket := fill_extrusion_bucket_make(
		mln_style.fill_extrusion_layout_properties_clone(layout),
		mln_engine.build_cx_binders(cx, &fill_extrusion_binders_type),
		cx.parameters.subdivision_granularity,
		units_per_meter,
	)
	bucket.has_plain_layer = false
	for layer in cx.layers {
		bucket.keep_positions ||= mln_style.occludes_walls(layer.style)
		bucket.keep_outline_for_ground ||= mln_style.occludes_ground(layer.style)
		if mln_style.has_pattern(layer.style) {
			bucket.has_pattern_layer = true
		} else {
			bucket.has_plain_layer = true
		}
	}
	return bucket
}

// impl(PatternLayoutSpec)
@(private)
fill_extrusion_layout_spec_add_feature :: proc(
	$S: typeid,
	bucket: ^Fill_Extrusion_Bucket,
	cx: ^mln_engine.Build_Cx(mln_style.Fill_Extrusion),
	index: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	patterns: ^mln_engine.Pattern_Layer_Map,
	tessellator: ^Tessellator,
) where S ==
	Fill_Extrusion_Layout_Spec {
	first := mln_engine.geometry_list_len(&bucket.vertices)
	when FEATURE_LAYER_FILL_EXTRUSION {
		roof := fill_extrusion_bucket_roof_style(bucket, cx, feature)
		whole := roof_style_footprints(&roof, feature)
		fill_extrusion_bucket_add_geometry(
			bucket,
			whole if whole != nil else geometry,
			cx.parameters.tile_id.canonical,
			&roof,
			tessellator,
		)
	}
	end := mln_engine.geometry_list_len(&bucket.vertices)
	overhangs := false
	when FEATURE_LAYER_FILL_EXTRUSION {
		overhangs = roof.shape == .Onion
	}
	if overhangs {
		// A line of sight can hit the bulge without reaching a wall.
		positions := make(mln_style.Geometry_Coordinates, 0, end - first, context.temp_allocator)
		for vertex in mln_engine.geometry_list_data(&bucket.vertices)[first:end] {
			append(&positions, vertex.a1)
		}
		drawn := mln_style.Tile_Feature_Geometry_Collection {
			rings = make([dynamic]mln_style.Geometry_Coordinates, 0, 1, context.temp_allocator),
		}
		append(&drawn.rings, positions)
		mln_engine.build_cx_index(cx, index, &drawn)
	} else {
		mln_engine.build_cx_index(cx, index, geometry)
	}
	ends, has_rows := &bucket.row_ends.?
	if !has_rows || end == first {
		return
	}
	row := len(ends)
	append(ends, end)
	mln_engine.build_cx_populate(
		cx,
		&bucket.paint_property_binders,
		&fill_extrusion_binders_type,
		index,
		feature,
		row + 1,
		nil,
		patterns,
	)
	for &layer in bucket.paint_property_binders.layers {
		if fill_extrusion_color_binder_elevation(&layer.binders.fill_extrusion_color) != nil {
			add_elevation_colors(bucket.paint_property_binders.layers[:], cx, feature, row)
			break
		}
	}
}

// impl(PatternLayoutSpec)
@(private, require_results)
fill_extrusion_layout_spec_finish :: proc(
	$S: typeid,
	bucket: ^Fill_Extrusion_Bucket,
) -> bool where S ==
	Fill_Extrusion_Layout_Spec {
	fill_extrusion_bucket_finish(bucket)
	return fill_extrusion_bucket_has_data(bucket)
}

// Does nothing.
// impl(PatternLayoutSpec)
@(private)
fill_extrusion_layout_spec_record_sdf_pattern :: proc(
	$S: typeid,
	bucket: ^Fill_Extrusion_Bucket,
	layer_id: string,
	sdf: bool,
) where S ==
	Fill_Extrusion_Layout_Spec {

}

// impl(PatternLayoutSpec)
@(private)
fill_extrusion_layout_spec_destroy_layout :: proc(
	$S: typeid,
	layout: ^mln_style.Fill_Extrusion_Layout_Properties(.Possibly_Evaluated),
	allocator := context.allocator,
) where S ==
	Fill_Extrusion_Layout_Spec {
	mln_style.fill_extrusion_layout_properties_destroy(layout, allocator)
}
