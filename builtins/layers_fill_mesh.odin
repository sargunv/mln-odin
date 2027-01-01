package mln_builtins

@(require) import "base:runtime" // feature: layer-fill
import "core:math/linalg"
import "core:slice"
@(require) import mln_engine "mln:engine" // feature: layer-fill
import mln_style "mln:style"
import "mln:support"

// Fill meshes: the triangles that fill polygons, and the lines that
// outline them, over the same vertices.

// The buffers of a fill bucket that its polygons' meshes go in. Stack-built: it
// owns nothing, and what it adds comes from the lists' own allocators.
@(private)
Fill_Buffers :: struct {
	vertices:  ^[dynamic]Fill_Layout_Vertex, // Borrowed: valid while the caller adds meshes.
	triangles: Indexed,
	// Outline lines, nil when no layer in the group draws outlines.
	lines:     Maybe(Indexed),
	// Of a bucket whose fills round their corners, how each vertex moves with
	// the corner distance; nil for any other bucket.
	arcs:      ^[dynamic]Fill_Arc_Vertex, // Borrowed: valid while the caller adds meshes.
}

// For each vertex in `values`, the value at the end of the outline segment
// starting at that vertex, or the vertex's own value where none does.
//
// Every vertex in a fill mesh starts at most one outline segment, so each
// line `[a, b]` in `lines` uniquely sets `ends[from] = values[to]`.
//
// `T` is plain data. Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
outline_ends :: proc(
	values: []$T,
	lines: []u16,
	segments: []Segment_Base,
	allocator := context.allocator,
) -> [dynamic]T {
	return mapped_outline_ends(values, lines, segments, proc(value: T) -> T {return value}, allocator)
}

// `outline_ends` of what `$map_` makes of each value.
@(private, require_results)
mapped_outline_ends :: proc(
	values: []$T,
	lines: []u16,
	segments: []Segment_Base,
	$map_: proc(value: T) -> $U,
	allocator := context.allocator,
) -> [dynamic]U {
	ends := make([dynamic]U, 0, len(values), allocator)
	for value in values {
		append(&ends, map_(value))
	}
	for segment in segments {
		start, end := segment.index_offset, segment.index_offset + segment.index_length
		if start < 0 || start > end || end > len(lines) {
			continue
		}
		slice_ := lines[start:end]
		for i := 0; i + 2 <= len(slice_); i += 2 {
			from := segment.vertex_offset + int(slice_[i])
			to := segment.vertex_offset + int(slice_[i + 1])
			if from < len(ends) && to < len(values) {
				ends[from] = map_(values[to])
			}
		}
	}
	return ends
}

// A bucket's vertices and their arcs, which `Indexed` copies together.
@(private)
With_Arcs :: struct {
	vertices: ^[dynamic]Fill_Layout_Vertex, // Borrowed: valid until `fill_buffers_add_rounded` returns.
	arcs:     ^[dynamic]Fill_Arc_Vertex, // Borrowed: valid until `fill_buffers_add_rounded` returns.
}

// impl(VertexBuffer)
@(private, require_results)
with_arcs_len :: proc(self: ^With_Arcs) -> int {
	return len(self.vertices)
}

// impl(VertexBuffer)
@(private)
with_arcs_push_copy :: proc(self: ^With_Arcs, source: int) {
	vertex := self.vertices[source]
	append(self.vertices, vertex)
	arc := self.arcs[source]
	append(self.arcs, arc)
}

// Adds the meshes of the polygons of `geometry`, a tile's rings. A
// `granularity` of 2 or more subdivides them on a grid of that many
// cells per axis, for the globe. Otherwise a geometry that carries
// triangles, as MLT tiles' do, is filled with them unless they point
// past its vertices or the bucket rounds corners. Borrows every argument.
@(private)
fill_buffers_add_polygons :: proc(
	self: ^Fill_Buffers,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	canonical: mln_style.Canonical_Tile_ID,
	granularity: u32,
	tessellator: ^Tessellator,
) {
	if granularity < 2 && self.arcs == nil && fill_buffers_add_carried_triangles(self, geometry) {
		return
	}
	when FEATURE_LAYER_FILL {
		// What a feature's mesh takes before it is in the buffers.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		temp := context.temp_allocator
		for &polygon in mln_style.classify_rings_borrowed(geometry) {
			// Bounds earcut's work on polygons with very many holes.
			mln_engine.limit_holes(&polygon, 500)
			if self.arcs != nil {
				if rounded, rounds := round_polygon(polygon.rings[:], temp); rounds {
					fill_buffers_add_rounded(self, &rounded, canonical, granularity, tessellator)
					continue
				}
			}
			first := len(self.vertices)
			if granularity >= 2 {
				mesh := subdivide_polygon(&polygon, canonical, granularity, self.lines != nil, tessellator, temp)
				add_tile_border_strips(&mesh, canonical, TILE_BORDER_STRIP_WIDTH)
				if len(mesh.triangles) == 0 && len(mesh.lines) == 0 {
					continue
				}
				split_shared_line_starts(&mesh.vertices, mesh.lines[:])
				fill_buffers_extend_vertices(self, mesh.vertices[:])
				indexed_add(&self.triangles, self.vertices, first, mesh.triangles[:])
				if lines, outlines := &self.lines.?; outlines {
					indexed_add(lines, self.vertices, first, mesh.lines[:])
				}
			} else {
				fill_buffers_add_rings(self, polygon.rings[:], tessellator_triangulate(tessellator, polygon.rings[:]))
			}
			fill_buffers_extend_arcs(self)
		}
	}
}

// Adds a vertex at each of `points`.
@(private = "file")
fill_buffers_extend_vertices :: proc(self: ^Fill_Buffers, points: [][2]i16) {
	for p in points {
		append(self.vertices, Fill_Layout_Vertex{a1 = p})
	}
}

// Gives the vertices added since the arcs last were arcs that don't move,
// in a bucket that rounds corners.
@(private = "file")
fill_buffers_extend_arcs :: proc(self: ^Fill_Buffers) {
	if self.arcs == nil {
		return
	}
	len_ := len(self.vertices)
	// Grows by doubling, as this runs once per polygon: `resize` alone grows to
	// just the length.
	if len_ > cap(self.arcs) {
		reserve(self.arcs, max(len_, 2 * cap(self.arcs)))
	}
	resize(self.arcs, len_)
}

// Adds the mesh of `rounded`, the polygon of the tile `canonical` with
// its corners rounded, subdivided as `fill_buffers_add_polygons`
// subdivides with `granularity`. Takes temp memory, as `rounded` is in.
@(private = "file")
fill_buffers_add_rounded :: proc(
	self: ^Fill_Buffers,
	rounded: ^Rounded_Polygon,
	canonical: mln_style.Canonical_Tile_ID,
	granularity: u32,
	tessellator: ^Tessellator,
) {
	when FEATURE_LAYER_FILL {
		temp := context.temp_allocator
		core := rounded.core.indices[:]
		core_points := make([][2]f64, len(core), temp)
		for i, k in core {
			core_points[k] = moving_at_max(&rounded.vertices[i])
		}
		core_triangles := tessellator_triangulate_flat(tessellator, core_points, rounded.core.ends[:])
		triangles := make([dynamic][3]u32, 0, len(core_triangles) + len(rounded.corners), temp)
		for t in core_triangles {
			append(&triangles, [3]u32{core[t[0]], core[t[1]], core[t[2]]})
		}
		append(&triangles, ..rounded.corners[:])

		needs_outlines := self.lines != nil
		lines := make([dynamic][2]u32, temp)
		vertices := &rounded.vertices
		subdivided_vertices: [dynamic]Moving
		if granularity < 2 {
			if needs_outlines {
				reserve(&lines, len(rounded.outlines.indices))
				for _, ring in rounded.outlines.ends {
					outline := rounded_ring(rounded.outlines, ring)
					for i, k in outline {
						append(&lines, [2]u32{i, outline[(k + 1) % len(outline)]})
					}
				}
			}
		} else {
			subdivided_vertices, triangles = subdivide_rounded(rounded, triangles[:], canonical, granularity, temp)
			vertices = &subdivided_vertices
			if needs_outlines {
				add_subdivided_outlines(rounded, granularity, vertices, &lines)
				if canonical.z == 0 {
					inside :: proc(vertex: ^Moving) -> bool {
						x := moving_at_max(vertex).x
						return x >= 0.0 && x <= f64(mln_style.EXTENT)
					}
					kept := 0
					for line in lines {
						if inside(&vertices[line[0]]) && inside(&vertices[line[1]]) {
							lines[kept] = line
							kept += 1
						}
					}
					resize(&lines, kept)
				}
			}
		}
		if len(triangles) == 0 && len(lines) == 0 {
			return
		}
		split_shared_line_starts(vertices, lines[:])

		fill_buffers_extend_arcs(self)
		if self.arcs == nil {
			return
		}
		first := len(self.vertices)
		for &vertex in vertices {
			pos, arc := moving_vertex(&vertex)
			append(self.vertices, pos)
			append(self.arcs, arc)
		}
		buffer := With_Arcs {
			vertices = self.vertices,
			arcs     = self.arcs,
		}
		indexed_add(&self.triangles, &buffer, first, triangles[:])
		if line_indexes, outlines := &self.lines.?; outlines {
			indexed_add(line_indexes, &buffer, first, lines[:])
		}
	}
}

// Adds the mesh of `geometry` with the triangles it carries, over all
// its rings, and the outline of each ring with an area, unless the
// triangles point past its vertices. Returns whether it did.
@(private = "file", require_results)
fill_buffers_add_carried_triangles :: proc(
	self: ^Fill_Buffers,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
) -> bool {
	indices := mln_style.tile_feature_geometry_collection_triangles(geometry)
	if len(indices) % 3 != 0 {
		return false
	}
	vertex_count := 0
	for ring in geometry.rings {
		vertex_count += len(ring)
	}
	if len(indices) == 0 {
		return false
	}
	for i in indices {
		if int(i) >= vertex_count {
			return false
		}
	}
	// The rings that earcut would outline: classify_rings drops those
	// without an area, unless there is only one.
	single := len(geometry.rings) <= 1
	fill_buffers_add_rings(self, geometry.rings[:], slice.reinterpret([][3]u32, indices), skip_without_area = !single)
	return true
}

// Adds the mesh of `rings`, filled with `triangles` and outlined around each
// ring, or, with `skip_without_area`, around each that has an area.
@(private = "file")
fill_buffers_add_rings :: proc(
	self: ^Fill_Buffers,
	rings: []mln_style.Geometry_Coordinates,
	triangles: [][3]u32,
	skip_without_area := false,
) {
	first := len(self.vertices)
	for ring in rings {
		fill_buffers_extend_vertices(self, ring[:])
	}
	indexed_add(&self.triangles, self.vertices, first, triangles)
	line_indexes, outlines := &self.lines.?
	if !outlines {
		return
	}
	// A ring has at most as many lines as vertices.
	lines := make([dynamic][2]u32, 0, len(self.vertices) - first, context.temp_allocator)
	start, end: u32
	for ring in rings {
		start, end = end, end + u32(len(ring))
		if skip_without_area && mln_style.signed_area(ring[:]) == 0.0 {
			continue
		}
		for i in start + 1 ..< end {
			append(&lines, [2]u32{i - 1, i})
		}
		// The line that closes a ring that doesn't repeat its first point.
		if len(ring) != 0 && ring[0] != ring[len(ring) - 1] {
			append(&lines, [2]u32{end - 1, start})
		}
	}
	indexed_add(line_indexes, self.vertices, first, lines[:])
}

// Ensures every outline segment starts at its own vertex by duplicating any
// vertex that begins a second line (for example, where a subdivided hole
// touches an outer ring), so `outline_ends` can map each vertex to at most
// one segment end.
//
// `V` is plain data.
@(private = "file")
split_shared_line_starts :: proc(vertices: ^[dynamic]$V, lines: [][2]u32) {
	if len(lines) == 0 {
		return
	}
	started := make([]u64, support.div_ceil(len(vertices), 64), context.temp_allocator)
	for &line in lines {
		i := int(line[0])
		if i >= len(vertices) {
			continue
		}
		vertex := vertices[i]
		word := i >> 6
		mask := u64(1) << uint(i & 63)
		if started[word] & mask != 0 {
			line[0] = u32(len(vertices))
			append(vertices, vertex)
		} else {
			started[word] |= mask
		}
	}
}

// The vertices and `triangles` of `rounded`, triangulated with its
// vertices at their corners' greatest distances, subdivided on the tile
// `canonical`'s grid of `granularity` cells per axis, with tile border
// strips.
//
// A vertex that subdivision adds moves with the triangle it lies in,
// interpolated from its vertices, which move with one corner or not at
// all: each piece of a triangle moves as the triangle does, and so stays
// inside it at every distance.
//
// Returns memory from `allocator`; free each list with `delete`.
@(private, require_results)
subdivide_rounded :: proc(
	rounded: ^Rounded_Polygon,
	triangles: [][3]u32,
	canonical: mln_style.Canonical_Tile_ID,
	granularity: u32,
	allocator := context.allocator,
) -> (
	vertices: [dynamic]Moving,
	subdivided: [dynamic][3]u32,
) {
	points := make([dynamic][2]i16, 0, len(rounded.vertices), allocator)
	defer delete(points)
	for &v in rounded.vertices {
		append(&points, mesh_tile_point(moving_at_max(&v)))
	}
	mesh, sources := subdivide_triangles(points[:], triangles, canonical, granularity, allocator)
	defer subdivided_polygon_destroy(&mesh)
	defer delete(sources)
	vertices = make([dynamic]Moving, 0, len(mesh.vertices), allocator)
	for i in 0 ..< min(len(mesh.vertices), len(sources)) {
		// The polygon's own vertices come first, each its own.
		if i < len(rounded.vertices) {
			append(&vertices, rounded.vertices[i])
			continue
		}
		p := ([2]f64)(mesh.vertices[i])
		vertex := moving_fixed(p)
		if source := int(sources[i]); source < len(triangles) {
			triangle := triangles[source]
			corners := [3][2]f64 {
				([2]f64)(points[triangle[0]]),
				([2]f64)(points[triangle[1]]),
				([2]f64)(points[triangle[2]]),
			}
			if w, ok := weights(p, corners); ok {
				mixed, together := moving_mix(
					{
						{w[0], &rounded.vertices[triangle[0]]},
						{w[1], &rounded.vertices[triangle[1]]},
						{w[2], &rounded.vertices[triangle[2]]},
					},
				)
				if together {
					vertex = mixed
				}
			}
		}
		append(&vertices, vertex)
	}
	add_tile_border_strips(&mesh, canonical, TILE_BORDER_STRIP_WIDTH)
	for p in mesh.vertices[len(vertices):] {
		append(&vertices, moving_fixed(([2]f64)(p)))
	}
	subdivided = mesh.triangles
	mesh.triangles = {}
	return vertices, subdivided
}

// The weights of the `corners` of a triangle that sum to `p`, or none
// for a triangle without an area. Subdivision rounds the vertices it adds
// to whole units, so `p` takes the weights of the nearest point on an edge
// that it lies within a unit of: the triangles of an arc can be thin
// enough that the rounding would otherwise throw their weights far off.
@(private = "file", require_results)
weights :: proc(p: [2]f64, corners: [3][2]f64) -> (at: [3]f64, ok: bool) {
	ON_EDGE :: f64(1.0)

	area := linalg.cross(corners[1] - corners[0], corners[2] - corners[0])
	if area == 0.0 {
		return {}, false
	}
	corners := corners
	nearest_distance, nearest_t := ON_EDGE, 0.0
	nearest_edge := -1
	for k in 0 ..< 3 {
		a, b := corners[(k + 1) % 3], corners[(k + 2) % 3]
		edge := b - a
		length_squared := linalg.length2(edge)
		if !(length_squared > 0.0) {
			continue
		}
		t := support.clamp_nan(linalg.dot(p - a, edge) / length_squared, 0.0, 1.0)
		// The first of the nearest.
		if distance := linalg.length(a + edge * t - p); distance < nearest_distance {
			nearest_distance, nearest_edge, nearest_t = distance, k, t
		}
	}
	if nearest_edge >= 0 {
		result: [3]f64
		result[(nearest_edge + 1) % 3] = 1.0 - nearest_t
		result[(nearest_edge + 2) % 3] = nearest_t
		return result, true
	}
	result: [3]f64
	for &weight, k in result {
		from, to := corners[(k + 1) % 3], corners[(k + 2) % 3]
		weight = support.max_num(linalg.cross(to - from, p - from) / area, 0.0)
	}
	sum := result[0] + result[1] + result[2]
	if !(sum > 0.0) {
		return {}, false
	}
	return result / sum, true
}

// Appends to `vertices` the outlines of `rounded`, subdivided on a grid of
// `granularity` cells per axis, and to `lines` the lines between them. A
// vertex that subdivision adds moves with the ends of its line.
@(private = "file")
add_subdivided_outlines :: proc(
	rounded: ^Rounded_Polygon,
	granularity: u32,
	vertices: ^[dynamic]Moving,
	lines: ^[dynamic][2]u32,
) {
	for _, ring in rounded.outlines.ends {
		outline := rounded_ring(rounded.outlines, ring)
		ring_first := u32(len(vertices))
		for i, k in outline {
			a, b := &rounded.vertices[i], &rounded.vertices[outline[(k + 1) % len(outline)]]
			append(vertices, a^)
			pa, pb := moving_at_max(a), moving_at_max(b)
			edge := pb - pa
			crossings := subdivide_vertex_line({mesh_tile_point(pa), mesh_tile_point(pb)}, granularity, false)
			defer delete(crossings)
			for j in 1 ..< len(crossings) - 1 {
				p := ([2]f64)(crossings[j])
				t := support.clamp_nan(linalg.dot(p - pa, edge) / linalg.length2(edge), 0.0, 1.0)
				append(vertices, moving_mix({{1.0 - t, a}, {t, b}}) or_else moving_fixed(p))
			}
		}
		ring_end := u32(len(vertices))
		for i in ring_first ..< ring_end {
			append(lines, [2]u32{i, ring_first if i + 1 == ring_end else i + 1})
		}
	}
}

// `p` rounded to a tile coordinate.
@(private, require_results)
mesh_tile_point :: proc(p: [2]f64) -> [2]i16 {
	return {support.saturating_cast(i16, support.round(p.x)), support.saturating_cast(i16, support.round(p.y))}
}
