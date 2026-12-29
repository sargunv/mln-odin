#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import "mln:support/testkit"

// A coordinate a doubled `i16` can't hold, such as the edge of a
// GeoJSON source's largest buffer at 16384, doubles from the nearest
// one it can, on its own side of the tile.
@(test)
layers__segments__tests__a_coordinate_doubles_from_the_nearest_one_an_i16_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, doubled(0), 0)
	testing.expect_value(t, doubled(100), 200)
	testing.expect_value(t, doubled(-100), -200)
	testing.expect_value(t, doubled(16_383), 32_766)
	testing.expect_value(t, doubled(16_384), 32_766)
	testing.expect_value(t, doubled(max(i16)), 32_766)
	testing.expect_value(t, doubled(-16_384), min(i16))
	testing.expect_value(t, doubled(min(i16)), min(i16))
}

// The primitives a draw of every segment fetches, as vertex values. The caller
// frees them.
drawn :: proc(
	t: ^testing.T,
	$N: int,
	vertices: []u32,
	indexes: []u16,
	segments: []Segment_Base,
	allocator := context.allocator,
) -> [][N]u32 {
	primitives := make([dynamic][N]u32, allocator)
	for segment in segments {
		testing.expect(t, segment.vertex_length <= MAX_SEGMENT_VERTICES)
		testing.expect(t, segment.index_length > 0)
		testing.expect(t, segment.vertex_offset + segment.vertex_length <= len(vertices))
		drawn_indexes := indexes[segment.index_offset:segment.index_offset + segment.index_length]
		for at := 0; at + N <= len(drawn_indexes); at += N {
			primitive: [N]u32
			for &corner, k in primitive {
				i := int(drawn_indexes[at + k])
				testing.expect(t, i < segment.vertex_length)
				corner = vertices[segment.vertex_offset + i]
			}
			append(&primitives, primitive)
		}
	}
	return primitives[:]
}

// Adds a mesh of `count` vertices, numbered on from `len(vertices)`, and
// appends the primitives it should draw to `expected`.
add_mesh :: proc(
	vertices: ^[dynamic]u32,
	indexed: ^Indexed,
	count: u32,
	primitives: [][$N]u32,
	expected: ^[dynamic][N]u32,
) {
	first := len(vertices)
	for value in u32(first) ..< u32(first) + count {
		append(vertices, value)
	}
	indexed_add(indexed, vertices, first, primitives)
	for primitive in primitives {
		append(expected, primitive + u32(first))
	}
}

// A strip of triangles over `count` vertices. The caller frees it.
strip :: proc(count: u32, allocator := context.allocator) -> [dynamic][3]u32 {
	triangles := make([dynamic][3]u32, allocator)
	for i in 2 ..< count {
		append(&triangles, [3]u32{i - 2, i - 1, i})
	}
	return triangles
}

// The lists that each test indexes a mesh of `N`-corner primitives into, with
// those that it should draw.
Lists :: struct($N: int) {
	vertices: [dynamic]u32, // Owned.
	indexes:  [dynamic]u16, // Owned.
	segments: [dynamic]Segment_Base, // Owned.
	expected: [dynamic][N]u32, // Owned.
}

lists_destroy :: proc(self: ^Lists($N)) {
	delete(self.vertices)
	delete(self.indexes)
	delete(self.segments)
	delete(self.expected)
}

// Checks that the segments draw the expected primitives.
expect_drawn :: proc(t: ^testing.T, self: ^Lists($N), loc := #caller_location) {
	primitives := drawn(t, N, self.vertices[:], self.indexes[:], self.segments[:])
	defer delete(primitives, context.allocator)
	testing.expect(t, slice.equal(primitives, self.expected[:]), "the segments draw other primitives", loc = loc)
}

@(test)
layers__segments__tests__meshes_share_a_segment_while_they_fit :: proc(t: ^testing.T) {
	testkit.begin(t)
	lists: Lists(3)
	defer lists_destroy(&lists)
	indexed := Indexed {
		indexes  = &lists.indexes,
		segments = &lists.segments,
	}
	for count in ([]u32{40_000, 20_000, 10_000}) {
		triangles := strip(count)
		defer delete(triangles)
		add_mesh(&lists.vertices, &indexed, count, triangles[:], &lists.expected)
	}
	testing.expect_value(t, len(lists.segments), 2)
	expect_drawn(t, &lists)
}

@(test)
layers__segments__tests__a_mesh_continues_a_segment_only_where_it_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	lists: Lists(3)
	defer lists_destroy(&lists)
	indexed := Indexed {
		indexes  = &lists.indexes,
		segments = &lists.segments,
	}
	add_mesh(&lists.vertices, &indexed, 3, [][3]u32{{0, 1, 2}}, &lists.expected)
	// Vertices that the segments don't draw, such as another index
	// buffer's.
	append(&lists.vertices, 100, 101)
	add_mesh(&lists.vertices, &indexed, 3, [][3]u32{{0, 1, 2}}, &lists.expected)
	testing.expect_value(t, len(lists.segments), 2)
	expect_drawn(t, &lists)
}

@(test)
layers__segments__tests__a_mesh_continues_a_segment_only_of_its_sort_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	lists: Lists(3)
	defer lists_destroy(&lists)
	indexed := Indexed {
		indexes  = &lists.indexes,
		segments = &lists.segments,
	}
	offsets: [3]int
	for sort_key, i in ([3]f32{1.0, 1.0, 2.0}) {
		first := len(lists.vertices)
		append(&lists.vertices, 0, 0, 0)
		offsets[i] = indexed_add_keyed(&indexed, &lists.vertices, first, sort_key, [][3]u32{{0, 1, 2}})
	}
	testing.expect_value(t, offsets, [3]int{0, 3, 0})
	if !testing.expect_value(t, len(lists.segments), 2) {
		return
	}
	testing.expect_value(t, lists.segments[0].sort_key, 1.0)
	testing.expect_value(t, lists.segments[0].vertex_length, 6)
	testing.expect_value(t, lists.segments[1].sort_key, 2.0)
	testing.expect_value(t, lists.segments[1].vertex_length, 3)
}

@(test)
layers__segments__tests__a_mesh_without_primitives_adds_no_segment :: proc(t: ^testing.T) {
	testkit.begin(t)
	lists: Lists(2)
	defer lists_destroy(&lists)
	indexed := Indexed {
		indexes  = &lists.indexes,
		segments = &lists.segments,
	}
	add_mesh(&lists.vertices, &indexed, 3, [][2]u32{}, &lists.expected)
	testing.expect_value(t, len(lists.segments), 0)
}

@(test)
layers__segments__tests__a_mesh_larger_than_a_segment_is_spread_over_several :: proc(t: ^testing.T) {
	testkit.begin(t)
	for count in ([]u32{70_000, 200_000}) {
		lists: Lists(3)
		defer lists_destroy(&lists)
		indexed := Indexed {
			indexes  = &lists.indexes,
			segments = &lists.segments,
		}
		add_mesh(&lists.vertices, &indexed, 3, [][3]u32{{0, 1, 2}}, &lists.expected)
		// A strip, and triangles that reach back to its start.
		primitives := strip(count)
		defer delete(primitives)
		for i := u32(1); i < count; i += 9_999 {
			append(&primitives, [3]u32{0, i - 1, i})
		}
		add_mesh(&lists.vertices, &indexed, count, primitives[:], &lists.expected)
		add_mesh(&lists.vertices, &indexed, 3, [][3]u32{{0, 1, 2}}, &lists.expected)
		expect_drawn(t, &lists)
		// The first of the large mesh's segments draws its vertices in
		// place.
		testing.expect_value(t, lists.segments[1].vertex_offset, 3)
		testing.expect_value(t, lists.segments[1].vertex_length, MAX_SEGMENT_VERTICES)
	}
}

@(test)
layers__segments__tests__a_large_mesh_whose_first_primitive_reaches_past_a_segment_starts_with_copies :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lists: Lists(3)
	defer lists_destroy(&lists)
	indexed := Indexed {
		indexes  = &lists.indexes,
		segments = &lists.segments,
	}
	add_mesh(&lists.vertices, &indexed, 70_000, [][3]u32{{0, 69_998, 69_999}, {0, 1, 2}}, &lists.expected)
	expect_drawn(t, &lists)
}

@(test)
layers__segments__tests__lines_of_a_large_mesh_copy_the_vertices_they_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	lists: Lists(2)
	defer lists_destroy(&lists)
	indexed := Indexed {
		indexes  = &lists.indexes,
		segments = &lists.segments,
	}
	ring := make([dynamic][2]u32)
	defer delete(ring)
	for i in u32(0) ..< 100_000 {
		append(&ring, [2]u32{i, (i + 1) % 100_000})
	}
	add_mesh(&lists.vertices, &indexed, 100_000, ring[:], &lists.expected)
	expect_drawn(t, &lists)
}

@(test)
layers__segments__tests__point_quads_match_shared_quad_indexes_and_split_by_limit_and_sort_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertices := make([dynamic][2]i16)
	defer delete(vertices)
	segments := make([dynamic]Segment_Base)
	defer delete(segments)
	max_quads := MAX_SEGMENT_VERTICES / 4
	points := make([][2]i16, max_quads + 2)
	defer delete(points)
	slice.fill(points, [2]i16{10, 20})
	vertex :: proc(a1: [2]i16) -> [2]i16 {return a1}
	add_point_quads(&vertices, &segments, 1.0, points, vertex)
	add_point_quads(&vertices, &segments, 2.0, [][2]i16{{30, 40}}, vertex)

	// Corner order is [TL, TR, BL, BR] so shared quad indices [0, 2, 1, 1, 2, 3]
	// cover the full quad without overlap.
	testing.expect(t, slice.equal(vertices[0:4], [][2]i16{{20, 40}, {21, 40}, {20, 41}, {21, 41}}))
	if !testing.expect_value(t, len(segments), 3) {
		return
	}
	testing.expect_value(t, segments[0].vertex_offset, 0)
	testing.expect_value(t, segments[0].vertex_length, max_quads * 4)
	testing.expect_value(t, segments[0].index_offset, 0)
	testing.expect_value(t, segments[0].index_length, max_quads * 6)
	testing.expect_value(t, segments[1].vertex_offset, max_quads * 4)
	testing.expect_value(t, segments[1].vertex_length, 8)
	testing.expect_value(t, segments[1].index_offset, 0)
	testing.expect_value(t, segments[1].index_length, 12)
	testing.expect_value(t, segments[2].vertex_offset, max_quads * 4 + 8)
	testing.expect_value(t, segments[2].vertex_length, 4)
	testing.expect_value(t, segments[2].index_offset, 0)
	testing.expect_value(t, segments[2].index_length, 6)
	testing.expect_value(t, segments[2].sort_key, 2.0)
}
