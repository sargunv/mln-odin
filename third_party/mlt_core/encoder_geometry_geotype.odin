package mln_third_party_mlt_core

// Building `Geometry_Values` from `geo_types` geometries: offsets, winding and
// the Earcut triangles of a tessellated layer.
//
// A polygon's rings are a `[][][2]i32`, exterior first, and several polygons a
// `[][][][2]i32`; `rings` and the stager build them in temp memory.
// `Geometry_Values` stores no allocator: the push procs make each array the
// layer did not have yet with their `allocator`, and append to the others
// with the allocator each one records.
//
// Counts are converted by `u32(..)`, unchecked: every MLT stream counts its
// values in a `u32`, so no tile gets past it.

import "base:runtime"
import "core:slice"

import "mln:support"
import earcut "mln:third_party/earcut"
import geo_types "mln:third_party/geo_types"

// The type a geometry is stored as, or `ok = false` for a `Line`,
// `Geometry_Collection`, `Rect` or `Triangle`.
@(require_results)
geometry_type_try_from_geometry :: proc(geom: ^geo_types.Geometry(i32)) -> (geometry_type: Geometry_Type, ok: bool) {
	switch _ in geom {
	case geo_types.Point(i32):
		return .Point, true
	case geo_types.Multi_Point(i32):
		return .Multi_Point, true
	case geo_types.Line_String(i32):
		return .Line_String, true
	case geo_types.Multi_Line_String(i32):
		return .Multi_Line_String, true
	case geo_types.Polygon(i32):
		return .Polygon, true
	case geo_types.Multi_Polygon(i32):
		return .Multi_Polygon, true
	case geo_types.Line(i32), geo_types.Geometry_Collection(i32), geo_types.Rect(i32), geo_types.Triangle(i32):
		return {}, false
	}
	return {}, false
}

// How many coordinates `geom` stores.
@(private)
coord_count :: proc(geom: ^geo_types.Geometry(i32)) -> int {
	polygon :: proc(p: ^geo_types.Polygon(i32)) -> int {
		n := len(p.exterior.coords)
		for &r in p.interiors {
			n += len(r.coords)
		}
		return n
	}
	switch &g in geom {
	case geo_types.Point(i32):
		return 1
	case geo_types.Line(i32):
		return 2
	case geo_types.Line_String(i32):
		return len(g.coords)
	case geo_types.Polygon(i32):
		return polygon(&g)
	case geo_types.Multi_Point(i32):
		return len(g.points)
	case geo_types.Multi_Line_String(i32):
		n := 0
		for &ls in g.lines {
			n += len(ls.coords)
		}
		return n
	case geo_types.Multi_Polygon(i32):
		n := 0
		for &p in g.polygons {
			n += polygon(&p)
		}
		return n
	case geo_types.Triangle(i32):
		return 4
	case geo_types.Rect(i32):
		return 5
	case geo_types.Geometry_Collection(i32):
		n := 0
		for &member in g.geometries {
			n += coord_count(&member)
		}
		return n
	}
	return 0
}

// Run the Earcut algorithm on the polygon with these `rings`, exterior first, append triangle
// indices (shifted by `vertex_offset`) into `index_buf`, and return `(num_triangles, num_vertices)`.
//
// `num_vertices` is how many vertices MLT stores for the polygon, which is where the next one starts.
// A ring whose points all lie on a line is left out of the cut, since it holds no triangle and `earcut` can loop forever on one.
// Indices are mapped back past it.
@(private = "file")
earcut_into :: proc(
	rings: [][][2]i32,
	vertex_offset: u32,
	index_buf: ^[dynamic]u32,
) -> (
	num_triangles: u32,
	num_vertices: u32,
) {
	stored := 0
	for ring in rings {
		stored += stored_len(ring)
	}
	num_vertices = u32(stored)
	if len(rings) == 0 {
		return 0, num_vertices
	}
	exterior := closed(rings[0], context.temp_allocator)
	if !has_area(&exterior) {
		return 0, num_vertices
	}

	// Where each ring earcut sees starts among the vertices MLT stores.
	holes := make([dynamic]geo_types.Line_String(i32), 0, len(rings) - 1, context.temp_allocator)
	stored_starts := make([dynamic]int, 0, len(rings), context.temp_allocator)
	append(&stored_starts, 0)
	stored_start := stored_len(rings[0])
	for ring in rings[1:] {
		hole := closed(ring, context.temp_allocator)
		if has_area(&hole) {
			append(&holes, hole)
			append(&stored_starts, stored_start)
		}
		stored_start += stored_len(ring)
	}
	// Earcut numbers the kept rings' vertices back to back, one per coordinate but the closing one.
	vertices := make([dynamic][2]f64, context.temp_allocator)
	earcut_starts := make([dynamic]int, 0, len(stored_starts), context.temp_allocator)
	for i in 0 ..< 1 + len(holes) {
		ring := &exterior if i == 0 else &holes[i - 1]
		append(&earcut_starts, len(vertices))
		open := ring.coords[:len(ring.coords) - 1]
		for c in open {
			append(&vertices, ([2]f64)(c))
		}
	}
	hole_indices := make([]u32, len(earcut_starts) - 1, context.temp_allocator)
	for start, i in earcut_starts[1:] {
		hole_indices[i] = u32(start)
	}
	triangle_indices := make([dynamic]u32, context.temp_allocator)
	e := earcut.earcut_make(context.temp_allocator)
	earcut.earcut_earcut(&e, vertices[:], hole_indices, &triangle_indices)
	earcut.earcut_destroy(&e)
	num_triangles = u32(len(triangle_indices) / 3)

	for index in triangle_indices {
		i := int(index)
		// The last ring that starts at or before `i`.
		past, _ := support.binary_search_by(earcut_starts[:], i, proc(start, i: int) -> slice.Ordering {
			return .Less if start <= i else .Greater
		})
		ring := past - 1
		stored_index := stored_starts[ring] + (i - earcut_starts[ring])
		append(index_buf, u32(stored_index) + vertex_offset)
	}

	return num_triangles, num_vertices
}

// The ring as a closed `geo` ring, whether or not the caller closed it.
//
// Returns memory from `allocator`.
@(private = "file")
closed :: proc(ring: [][2]i32, allocator: runtime.Allocator) -> geo_types.Line_String(i32) {
	r := geo_types.line_string_from_iter(ring, allocator)
	geo_types.line_string_close(&r)
	return r
}

// Whether a closed ring encloses any area, which one whose points all lie on a line does not.
//
// A signed area would not do, since the lobes of a self-intersecting ring can cancel to `0`.
@(private = "file")
has_area :: proc(ring: ^geo_types.Line_String(i32)) -> bool {
	coords := ring.coords[:]
	if len(coords) < 4 {
		return false
	}
	origin := coords[0]
	cross :: proc(origin, a, b: [2]i32) -> i64 {
		return(
			(i64(a.x) - i64(origin.x)) * (i64(b.y) - i64(origin.y)) -
			(i64(a.y) - i64(origin.y)) * (i64(b.x) - i64(origin.x)) \
		)
	}
	for other in coords {
		if other == origin {
			continue
		}
		for c in coords {
			if cross(origin, other, c) != 0 {
				return true
			}
		}
		return false
	}
	return false
}

// Returns an empty `Geometry_Values` of the `Geometry_Layout.Tessellated` layout.
//
// Its polygon push procs compute and store the Earcut triangles of each polygon
// as it is added. Use the zero value when tessellation is not required.
//
// Returns memory from `allocator`; free it with `geometry_values_destroy`.
@(require_results)
geometry_values_make_tessellated :: proc(allocator := context.allocator) -> Geometry_Values {
	triangle_offsets := make([dynamic]u32, 0, 1, allocator)
	append(&triangle_offsets, 0)
	return Geometry_Values{triangle_offsets = triangle_offsets, layout = .Tessellated}
}

// Reserve room for `geoms` more geometries, holding `coords` coordinates between them.
@(private)
geometry_values_reserve :: proc(self: ^Geometry_Values, geoms: int, coords: int, allocator := context.allocator) {
	if self.vector_types == nil {
		self.vector_types = make([dynamic]Geometry_Type, allocator)
	}
	reserve(&self.vector_types, len(self.vector_types) + geoms)
	if coords > 0 {
		vertices := get_or_insert_dynamic(&self.vertices, allocator)
		reserve(vertices, len(vertices) + coords * 2)
	}
}

// How many vertices the layer holds so far, which is where the next feature starts.
@(private = "file")
geometry_values_stored_vertex_count :: proc(self: ^Geometry_Values) -> u32 {
	return u32(len(self.vertices.? or_else {}) / geometry_values_stride(self))
}

// Tessellate the polygons of one feature, whose vertices start at `first_vertex`,
// into `self.index_buffer` and `self.triangle_offsets`.
//
// Each polygon's indices are shifted past the vertices of the ones before it,
// so every index names a vertex of the whole layer.
@(private = "file")
geometry_values_tessellate_polygons :: proc(
	self: ^Geometry_Values,
	polygons: [][][][2]i32,
	first_vertex: u32,
	allocator: runtime.Allocator,
) {
	offsets, ok := &self.triangle_offsets.?
	if !ok || self.layout != .Tessellated {
		return
	}
	// A tessellated layer's offsets always start at 0.
	total := offsets[len(offsets) - 1] if len(offsets) > 0 else 0
	vertex_offset := first_vertex
	index_buffer := get_or_insert_dynamic(&self.index_buffer, allocator)
	for rings in polygons {
		num_triangles, num_verts := earcut_into(rings, vertex_offset, index_buffer)
		total += num_triangles
		vertex_offset += num_verts
	}
	append(offsets, total)
}

// Give a feature that is not a polygon the empty triangle run each feature of a
// `Geometry_Layout.Tessellated` layer has.
@(private = "file")
geometry_values_skip_tessellation :: proc(self: ^Geometry_Values) {
	offsets, ok := &self.triangle_offsets.?
	if ok && self.layout == .Tessellated {
		// A tessellated layer's offsets always start at 0.
		append(offsets, offsets[len(offsets) - 1] if len(offsets) > 0 else 0)
	}
}

// Adds `geom` to the layer's vertex and offset arrays.
//
// Takes ownership of `self` and returns it. New arrays come from `allocator`.
@(require_results)
geometry_values_with_geom :: proc(
	self: Geometry_Values,
	geom: ^geo_types.Geometry(i32),
	allocator := context.allocator,
) -> Geometry_Values {
	self := self
	geometry_values_push_geom(&self, geom, allocator)
	return self
}

// Adds `geom` to the layer's vertex and offset arrays.
//
// New arrays come from `allocator`.
geometry_values_push_geom :: proc(
	self: ^Geometry_Values,
	geom: ^geo_types.Geometry(i32),
	allocator := context.allocator,
) {
	stager := geometry_stager_make(self, allocator)
	defer geometry_stager_destroy(&stager)
	geometry_stager_geom(&stager, geom)
}

// The `x` and `y` of the vertex pushed last, or `ok = false` before the first
// one.
@(private)
geometry_values_last_vertex :: proc(self: ^Geometry_Values) -> (vertex: [2]i32, ok: bool) {
	vertices := self.vertices.? or_return
	stride := geometry_values_stride(self)
	// The end of the last whole vertex.
	whole := len(vertices) / stride * stride
	if whole == 0 {
		return {}, false
	}
	chunk := vertices[whole - stride:whole]
	if len(chunk) < 2 {
		return {}, false
	}
	return [2]i32{chunk[0], chunk[1]}, true
}

// New arrays come from `allocator`.
@(private)
geometry_values_push_point :: proc(self: ^Geometry_Values, coord: [2]i32, allocator := context.allocator) {
	push_vector_type(self, .Point, allocator)
	geometry_values_skip_tessellation(self)
	verts := get_or_insert_dynamic(&self.vertices, allocator)
	append(verts, coord.x, coord.y)
}

// New arrays come from `allocator`.
@(private)
geometry_values_push_linestring :: proc(self: ^Geometry_Values, line: [][2]i32, allocator := context.allocator) {
	push_vector_type(self, .Line_String, allocator)
	geometry_values_skip_tessellation(self)

	verts := get_or_insert_dynamic(&self.vertices, allocator)
	// If ring_offsets exists (i.e., there's a Polygon in the layer),
	// add LineString vertex count to ring_offsets instead of part_offsets.
	// This matches Java's behavior where LineString adds to numRings when containsPolygon.
	offsets, has_rings := &self.ring_offsets.?
	if !has_rings {
		offsets = get_or_insert_dynamic(&self.part_offsets, allocator)
	}

	push_linestrings({line}, verts, offsets)
}

// Add a polygon given as its rings, exterior first, each already wound and open or closed.
//
// New arrays come from `allocator`.
@(private)
geometry_values_push_wound_polygon :: proc(self: ^Geometry_Values, rings: [][][2]i32, allocator := context.allocator) {
	// Only on the very first polygon: if LineStrings were pushed before us,
	// their vertex offsets are sitting in part_offsets. Move them to
	// ring_offsets now, before we set up ring_offsets for polygon use.
	// On subsequent polygons ring_offsets is already initialized and
	// part_offsets holds polygon ring-range data - leave both alone.
	push_vector_type(self, .Polygon, allocator)
	geometry_values_init_polygon_offsets(self, allocator)
	first_vertex := geometry_values_stored_vertex_count(self)

	verts := get_or_insert_dynamic(&self.vertices, allocator)
	ring_offsets := get_or_insert_dynamic(&self.ring_offsets, allocator)
	parts := get_or_insert_dynamic(&self.part_offsets, allocator)

	push_polygon_rings(rings, verts, ring_offsets, parts)
	geometry_values_tessellate_polygons(self, {rings}, first_vertex, allocator)
}

// Initialize offset arrays for polygon storage. On the first polygon,
// moves any `Line_String` vertex offsets from `part_offsets` to `ring_offsets`.
@(private = "file")
geometry_values_init_polygon_offsets :: proc(self: ^Geometry_Values, allocator: runtime.Allocator) {
	if self.ring_offsets == nil {
		self.ring_offsets = self.part_offsets
		self.part_offsets = nil
	}
	init_offsets(get_or_insert_dynamic(&self.ring_offsets, allocator))
	init_offsets(get_or_insert_dynamic(&self.part_offsets, allocator))
}

// New arrays come from `allocator`.
@(private)
geometry_values_push_multi_point :: proc(self: ^Geometry_Values, points: [][2]i32, allocator := context.allocator) {
	push_vector_type(self, .Multi_Point, allocator)
	geometry_values_skip_tessellation(self)

	verts := get_or_insert_dynamic(&self.vertices, allocator)
	for point in points {
		append(verts, point.x, point.y)
	}

	geometry_values_push_geometry_count(self, u32(len(points)), allocator)
}

// New arrays come from `allocator`.
@(private)
geometry_values_push_multi_linestring :: proc(
	self: ^Geometry_Values,
	lines: [][][2]i32,
	allocator := context.allocator,
) {
	push_vector_type(self, .Multi_Line_String, allocator)
	geometry_values_skip_tessellation(self)
	count := u32(len(lines))

	// An empty multi contributes no part, so it must not bring a part level into
	// existence either: the offset arrays a layer has must be ones it fills.
	if count > 0 {
		verts := get_or_insert_dynamic(&self.vertices, allocator)
		// When a Polygon is present (ring_offsets exists), LineString vertex counts
		// go to ring_offsets instead of part_offsets. This matches Java's behavior.
		offsets, has_rings := &self.ring_offsets.?
		if !has_rings {
			offsets = get_or_insert_dynamic(&self.part_offsets, allocator)
		}

		push_linestrings(lines, verts, offsets)
	}

	geometry_values_push_geometry_count(self, count, allocator)
}

// Add polygons, each given as its rings like `geometry_values_push_wound_polygon`.
//
// New arrays come from `allocator`.
@(private)
geometry_values_push_wound_multi_polygon :: proc(
	self: ^Geometry_Values,
	polygons: [][][][2]i32,
	allocator := context.allocator,
) {
	push_vector_type(self, .Multi_Polygon, allocator)
	first_vertex := geometry_values_stored_vertex_count(self)
	count := u32(len(polygons))

	// An empty multi contributes no part and no ring, so it must not bring those
	// levels into existence either: the offset arrays a layer has must be ones it
	// fills. A `POLYGON EMPTY` still pushes its zero-length ring, since a non-multi
	// Polygon always contributes exactly its ring count.
	if count > 0 {
		geometry_values_init_polygon_offsets(self, allocator)

		verts := get_or_insert_dynamic(&self.vertices, allocator)
		ring_offsets := get_or_insert_dynamic(&self.ring_offsets, allocator)
		parts := get_or_insert_dynamic(&self.part_offsets, allocator)

		for rings in polygons {
			push_polygon_rings(rings, verts, ring_offsets, parts)
		}
	}

	geometry_values_push_geometry_count(self, count, allocator)
	geometry_values_tessellate_polygons(self, polygons, first_vertex, allocator)
}

// Initialize and update `geometry_offsets` with a sub-geometry count.
@(private = "file")
geometry_values_push_geometry_count :: proc(self: ^Geometry_Values, count: u32, allocator: runtime.Allocator) {
	g := get_or_insert_dynamic(&self.geometry_offsets, allocator)
	init_offsets(g)
	append(g, g[len(g) - 1] + count)
}

// The rings of a polygon, exterior first: views of its rings, in a slice
// from `allocator`.
@(private)
rings :: proc(polygon: ^geo_types.Polygon(i32), allocator := context.temp_allocator) -> [][][2]i32 {
	interiors := polygon.interiors[:]
	out := make([][][2]i32, 1 + len(interiors), allocator)
	out[0] = polygon.exterior.coords[:]
	for &ring, i in interiors {
		out[1 + i] = ring.coords[:]
	}
	return out
}

// The rings of a polygon wound as MVT winds them: counter-clockwise exterior, clockwise holes.
//
// A reversed ring keeps its first vertex, and its closing one if it had one.
//
// A ring that keeps its winding is the input ring itself; a reversed one, and
// the slice of rings, come from `allocator`.
@(private)
wound :: proc(rings: [][][2]i32, allocator: runtime.Allocator) -> [][][2]i32 {
	out := make([][][2]i32, len(rings), allocator)
	for ring, i in rings {
		if !needs_reversal(ring, i == 0) {
			out[i] = ring
			continue
		}
		stored := stored_len(ring)
		out[i] = make([][2]i32, len(ring), allocator)
		for j in 0 ..< stored {
			out[i][j] = ring[reversed_position(j, stored)]
		}
		copy(out[i][stored:], ring[stored:])
	}
	return out
}

// The source position of the vertex stored at `i` in a reversed ring of `len` stored vertices, which keeps its first vertex.
@(private)
reversed_position :: proc(i: int, len_: int) -> int {
	return 0 if i == 0 else len_ - i
}

// The layer with its polygon rings wound as the encoder stores them.
//
// Returns memory from `allocator`; free it with `tile_layer_destroy`.
@(require_results)
wound_layer :: proc(layer: ^Tile_Layer, allocator := context.allocator) -> Tile_Layer {
	out := tile_layer_clone(layer, allocator)
	for &feature in out.features {
		wound := wound_geometry(&feature.geometry, feature.allocator)
		geo_types.geometry_destroy(&feature.geometry)
		feature.geometry = wound
	}
	return out
}

// The geometry with its polygon rings wound as the encoder stores them.
//
// Returns memory from `allocator`; free it with `geo_types.geometry_destroy`.
@(require_results)
wound_geometry :: proc(geom: ^geo_types.Geometry(i32), allocator := context.allocator) -> geo_types.Geometry(i32) {
	polygon :: proc(p: ^geo_types.Polygon(i32), allocator: runtime.Allocator) -> geo_types.Polygon(i32) {
		ws := wound(rings(p, context.temp_allocator), context.temp_allocator)
		exterior := geo_types.line_string_from_iter(ws[0], allocator)
		interiors := make([dynamic]geo_types.Line_String(i32), 0, len(ws) - 1, allocator)
		for ring in ws[1:] {
			append(&interiors, geo_types.line_string_from_iter(ring, allocator))
		}
		return geo_types.polygon_make(exterior, interiors)
	}
	switch &g in geom {
	case geo_types.Polygon(i32):
		return polygon(&g, allocator)
	case geo_types.Multi_Polygon(i32):
		polygons := make([dynamic]geo_types.Polygon(i32), 0, len(g.polygons), allocator)
		for &p in g.polygons {
			append(&polygons, polygon(&p, allocator))
		}
		return geo_types.Multi_Polygon(i32){polygons}
	case geo_types.Geometry_Collection(i32):
		members := make([dynamic]geo_types.Geometry(i32), 0, len(g.geometries), allocator)
		for &member in g.geometries {
			append(&members, wound_geometry(&member, allocator))
		}
		return geo_types.Geometry_Collection(i32){members}
	case geo_types.Point(i32),
	     geo_types.Line(i32),
	     geo_types.Line_String(i32),
	     geo_types.Multi_Point(i32),
	     geo_types.Multi_Line_String(i32),
	     geo_types.Rect(i32),
	     geo_types.Triangle(i32):
		return geo_types.geometry_clone(geom, allocator)
	}
	return geo_types.geometry_clone(geom, allocator)
}

// Whether the ring, open or closed, winds against the MVT winding of its role.
//
// The winding is the sign of the ring's area by the surveyor's formula, as MVT defines it.
// A ring of zero area has no winding.
// Reversing a ring negates its area, so a wound ring is never reversed again.
// The area is summed on `i128`, since `i32` products overflow.
@(private)
needs_reversal :: proc(ring: [][2]i32, exterior: bool) -> bool {
	stored := ring[:stored_len(ring)]
	area: i128
	for a, i in stored {
		// The next vertex, which is the first one after the last.
		b := stored[(i + 1) % len(stored)]
		area += i128(a.x) * i128(b.y) - i128(b.x) * i128(a.y)
	}
	return area < 0 if exterior else area > 0
}

// Ensure offset array starts with 0.
@(private = "file")
init_offsets :: proc(v: ^[dynamic]u32) {
	if len(v) == 0 {
		append(v, 0)
	}
}

// Push a single polygon's rings (exterior + interiors) to the offset arrays.
// MLT omits closing vertices, so we strip them if present.
@(private = "file")
push_polygon_rings :: proc(polygon: [][][2]i32, verts: ^[dynamic]i32, rings: ^[dynamic]u32, parts: ^[dynamic]u32) {
	ring_count := parts[len(parts) - 1]
	for ring in polygon {
		push_ring(ring, verts, rings)
		ring_count += 1
	}
	append(parts, ring_count)
}

// Push a ring's coordinates (stripping closing vertex) to verts and update rings offset.
@(private = "file")
push_ring :: proc(ring: [][2]i32, verts: ^[dynamic]i32, rings: ^[dynamic]u32) {
	len_ := stored_len(ring)
	for c in ring[:len_] {
		append(verts, c.x, c.y)
	}
	prev := rings[len(rings) - 1]
	append(rings, prev + u32(len_))
}

// Push linestrings to vertex buffer and offset array.
@(private = "file")
push_linestrings :: proc(lines: [][][2]i32, verts: ^[dynamic]i32, offsets: ^[dynamic]u32) {
	init_offsets(offsets)
	for ls in lines {
		for c in ls {
			append(verts, c.x, c.y)
		}
		prev := offsets[len(offsets) - 1]
		append(offsets, prev + u32(len(ls)))
	}
}

// Appends to `vector_types`, which is not made yet in the zero value of
// `Geometry_Values`.
@(private = "file")
push_vector_type :: proc(self: ^Geometry_Values, t: Geometry_Type, allocator: runtime.Allocator) {
	if self.vector_types == nil {
		self.vector_types = make([dynamic]Geometry_Type, allocator)
	}
	append(&self.vector_types, t)
}

// The array, made with `allocator` when absent.
@(private)
get_or_insert_dynamic :: proc(m: ^Maybe([dynamic]$T), allocator: runtime.Allocator) -> ^[dynamic]T {
	if m^ == nil {
		m^ = make([dynamic]T, allocator)
	}
	p, _ := &m.?
	return p
}
