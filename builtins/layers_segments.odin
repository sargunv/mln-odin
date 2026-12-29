package mln_builtins

import mln_engine "mln:engine"
import "mln:support"

// The built-in layers' index buffers, drawn in segments: a segment's
// 16-bit indices address at most `MAX_SEGMENT_VERTICES` vertices from
// its first.
//
// A vertex buffer that `Indexed` indexes, and copies vertices of when it
// spreads a mesh over segments, implements the proc groups
// `vertex_buffer_len(self) -> int` and `vertex_buffer_push_copy(self, source:
// int)`, which appends a copy of the vertex at `source`. An implementation
// takes a pointer, as `dynamic_len` does.

// A range of a mesh's vertices and indexes that one draw call draws,
// within the 16-bit indexes of one segment, and its instances.
// derive(Wire)
@(private)
Segment_Base :: struct {
	vertex_offset:  int,
	index_offset:   int,
	vertex_length:  int,
	index_length:   int,
	base_instance:  int,
	instance_count: int,
	sort_key:       f32,
}

// An empty segment from the vertex at `vertex_offset` and the index at
// `index_offset`.
@(private, require_results)
segment_base_make :: proc(vertex_offset, index_offset: int) -> Segment_Base {
	return segment_base_with_lengths(vertex_offset, index_offset, 0, 0)
}

// The segment of `vertex_length` vertices and `index_length` indexes from
// those offsets.
@(private, require_results)
segment_base_with_lengths :: proc(vertex_offset, index_offset, vertex_length, index_length: int) -> Segment_Base {
	return {
		vertex_offset = vertex_offset,
		index_offset = index_offset,
		vertex_length = vertex_length,
		index_length = index_length,
		instance_count = 1,
	}
}

// The draw call that draws the segment.
@(private, require_results)
segment_base_range :: proc(self: ^Segment_Base) -> mln_engine.Draw_Range {
	return {
		first_index = u32(self.index_offset),
		index_count = u32(self.index_length),
		base_vertex = i32(self.vertex_offset),
		first_instance = u32(self.base_instance),
		instance_count = u32(self.instance_count),
	}
}

// The most vertices a segment holds, since they are addressed by 16-bit
// indices.
@(private)
MAX_SEGMENT_VERTICES :: int(max(u16))

// `coordinate` doubled, for a vertex that keeps a flag in its low bit,
// from the nearest tile coordinate that this holds, -16384 to 16383.
@(private, require_results)
doubled :: proc(coordinate: i16) -> i16 {
	return clamp(coordinate, min(i16) / 2, max(i16) / 2) * 2
}

// The last of `segments` where it ends at the vertex `first` and has
// `sort_key`, so that a mesh from there can continue it, else nil. The caller
// checks the room that is left. Borrowed: valid until `segments` changes.
@(private = "file", require_results)
segments_last_from :: proc(segments: ^[dynamic]Segment_Base, sort_key: f32, first: int) -> ^Segment_Base {
	if len(segments) == 0 {
		return nil
	}
	last := &segments[len(segments) - 1]
	if last.vertex_offset + last.vertex_length != first || support.total_cmp(last.sort_key, sort_key) != .Equal {
		return nil
	}
	return last
}

// Adds the quads that circles and heatmap points are drawn as, one for
// each of `points`, into `vertices` and `segments` of `sort_key` for the
// shared quad indexes (`mln_engine.resources_quad_indexes`).
// `vertex` makes each corner from the point doubled, with the corner's
// right and bottom sides in the low bits, ordered `[TL, TR, BL, BR]` to
// match the shared indexes of a quad (`[0, 2, 1, 1, 2, 3]`).
//
// `V` is plain data.
@(private)
add_point_quads :: proc(
	vertices: ^[dynamic]$V,
	segments: ^[dynamic]Segment_Base,
	sort_key: f32,
	points: [][2]i16,
	$vertex: proc(a1: [2]i16) -> V,
) {
	// Matches the shared quad indexes, which hold `max(u16) / 4` quads.
	MAX_QUAD_SEGMENT_VERTICES :: (MAX_SEGMENT_VERTICES / 4) * 4
	for p in points {
		x, y := doubled(p.x), doubled(p.y)
		first := len(vertices)
		append(vertices, vertex({x, y}), vertex({x | 1, y}), vertex({x, y | 1}), vertex({x | 1, y | 1}))
		segment := segments_last_from(segments, sort_key, first)
		if segment == nil || segment.vertex_length + 4 > MAX_QUAD_SEGMENT_VERTICES {
			next := segment_base_make(first, 0)
			next.sort_key = sort_key
			append(segments, next)
			segment = &segments[len(segments) - 1]
		}
		segment.vertex_length += 4
		segment.index_length += 6
	}
}

// The number of vertices in a plain vertex buffer.
// impl(VertexBuffer)
@(private, require_results)
dynamic_len :: proc(self: ^[dynamic]$V) -> int {
	return len(self)
}

// Appends a copy of the vertex at `source`. `V` is plain data.
// impl(VertexBuffer)
@(private)
dynamic_push_copy :: proc(self: ^[dynamic]$V, source: int) {
	vertex := self[source]
	append(self, vertex)
}

// The indexes of one kind of primitive, such as triangles or lines, over a
// vertex buffer, and the segments that draw them.
//
// Where a vertex buffer has per-vertex buffers beside it, a mesh larger than a
// segment, whose split copies vertices, must extend them after, or be indexed
// through a vertex buffer that copies them too.
//
// Stack-built: it owns nothing, and what it adds comes from the lists' own
// allocators.
@(private)
Indexed :: struct {
	indexes:  ^[dynamic]u16, // Borrowed: valid while the caller indexes a mesh.
	segments: ^[dynamic]Segment_Base, // Borrowed: valid while the caller indexes a mesh.
}

// Indexes `primitives`, each `N` indices into a mesh whose vertices are
// `vertices[first..]`, which follow every vertex the segments draw, and
// returns where the mesh's first vertex is in its segment: 0 for a mesh
// spread over several, whose first segment starts at it, and for a mesh
// without primitives, which no segment draws.
//
// A mesh that fits in a segment goes in the last one when that ends at
// `first` and has room, or else in a new one. A larger mesh is spread
// over several: the first draws the mesh's leading vertices in place,
// and each later one draws copies, appended to `vertices`, of the
// vertices its primitives use. A mesh without primitives adds no
// segment.
//
// `B` implements `vertex_buffer_len` and `vertex_buffer_push_copy`.
@(private)
indexed_add :: proc(self: ^Indexed, vertices: ^$B, first: int, primitives: [][$N]u32) -> int {
	return indexed_add_keyed(self, vertices, first, 0.0, primitives)
}

// `indexed_add` into segments of one sort key, which a draw orders
// by: a mesh continues the last segment only if it has `sort_key`.
@(private)
indexed_add_keyed :: proc(self: ^Indexed, vertices: ^$B, first: int, sort_key: f32, primitives: [][$N]u32) -> int {
	if len(primitives) == 0 {
		return 0
	}
	count := vertex_buffer_len(vertices) - first
	if count > MAX_SEGMENT_VERTICES {
		copies := indexed_add_split(self, first, count, sort_key, primitives)
		defer delete(copies, context.allocator)
		for source in copies {
			vertex_buffer_push_copy(vertices, source)
		}
		return 0
	}

	index_offset := len(self.indexes)
	// Grows to twice the capacity at least: `reserve` allocates just what it is
	// asked for, so that a mesh at a time would copy the list for each.
	if needed := index_offset + N * len(primitives); needed > cap(self.indexes) {
		reserve(self.indexes, max(needed, 2 * cap(self.indexes)))
	}
	segment := segments_last_from(self.segments, sort_key, first)
	if segment == nil || segment.vertex_length + count > MAX_SEGMENT_VERTICES {
		next := segment_base_make(first, index_offset)
		next.sort_key = sort_key
		append(self.segments, next)
		segment = &self.segments[len(self.segments) - 1]
	}
	base := segment.vertex_length
	for primitive in primitives {
		for i in primitive {
			append(self.indexes, u16(u32(base) + i))
		}
	}
	segment.vertex_length += count
	segment.index_length += len(self.indexes) - index_offset
	return base
}

// Spreads `primitives` of the `count` vertices from `first`, which end
// the vertex buffer, over segments, and returns the vertices that the
// segments after the first draw copies of, to append in order. Returns memory
// from `allocator`; free it with `delete`.
@(private = "file", require_results)
indexed_add_split :: proc(
	self: ^Indexed,
	first: int,
	count: int,
	sort_key: f32,
	primitives: [][$N]u32,
	allocator := context.allocator,
) -> []int {
	drawn :: proc(segment: ^Segment_Base, at: int) -> bool {
		return segment.vertex_offset <= at && at < segment.vertex_offset + segment.vertex_length
	}

	end := first + count
	copies := make([dynamic]int, allocator)
	// Where each mesh vertex was last put in the vertex buffer, and the
	// segment being filled; it draws the vertices in that range.
	placed := make([]int, count, allocator)
	defer delete(placed, allocator)
	for &at, i in placed {
		at = first + i
	}
	segment := segment_base_with_lengths(first, len(self.indexes), MAX_SEGMENT_VERTICES, 0)
	segment.sort_key = sort_key
	for primitive in primitives {
		missing := 0
		for i in primitive {
			if !drawn(&segment, placed[i]) {
				missing += 1
			}
		}
		if segment.vertex_length + missing > MAX_SEGMENT_VERTICES {
			full := segment
			segment = segment_base_make(end + len(copies), len(self.indexes))
			segment.sort_key = sort_key
			// The first may have drawn nothing in place.
			if full.index_length > 0 {
				append(self.segments, full)
			}
		}
		for i in primitive {
			if !drawn(&segment, placed[i]) {
				append(&copies, first + int(i))
				placed[i] = end + len(copies) - 1
				segment.vertex_length += 1
			}
			append(self.indexes, u16(placed[i] - segment.vertex_offset))
		}
		segment.index_length += N
	}
	append(self.segments, segment)
	return copies[:]
}
