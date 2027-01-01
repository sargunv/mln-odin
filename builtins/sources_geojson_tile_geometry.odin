package mln_builtins

import "base:runtime"
import "core:slice"
import mln_style "mln:style"
import "mln:support"

// The features that tiles are cut from: GeoJSON features put in the unit
// square, and the pieces that cutting leaves of them. A pool holds the vertices,
// lines, rings and polygons of all its features in a list each, and a feature's
// are a range of one.

// The x axis, for the procs generic over an axis.
@(private)
X :: 0
// The y axis.
@(private)
Y :: 1

// Where something's parts are in a list of its pool.
@(private)
Parts_Range :: support.Range(u32)

@(private, require_results)
parts_range :: #force_inline proc(start, end: int) -> Parts_Range {
	return {u32(start), u32(end)}
}

// `range` of a list that starts at `from`, in one that starts at `to`.
@(private = "file", require_results)
parts_range_moved :: #force_inline proc(range: Parts_Range, from, to: u32) -> Parts_Range {
	return {range.start - from + to, range.end - from + to}
}

// A projected point, and how much it matters to its line's shape. Make one with
// `vertex_make`.
@(private)
Vertex :: struct {
	xy:       [2]f64,
	// Height in meters, zero for two-dimensional sources.
	meters:   f32,
	// The first zoom that keeps this vertex, or `max(u8)` if none does.
	min_zoom: u8,
}

@(private, require_results)
vertex_make :: proc(x, y: f64, meters: f32) -> Vertex {
	return {xy = {x, y}, meters = meters, min_zoom = max(u8)}
}

// The distance between two vertices, with `height_scale` world units to a
// meter; 0 leaves their heights out.
@(private, require_results)
vertex_distance :: proc(self, other: Vertex, height_scale: f64) -> f64 {
	xy := support.hypot(other.xy.x - self.xy.x, other.xy.y - self.xy.y)
	if height_scale == 0.0 {
		return xy
	}
	return support.hypot(xy, (f64(other.meters) - f64(self.meters)) * height_scale)
}

@(private, require_results)
vertex_same_position :: proc(self, other: Vertex) -> bool {
	return self.xy == other.xy && self.meters == other.meters
}

// Vertices, each member in a list of its own. Free them with `vertices_destroy`.
@(private)
Vertices :: struct {
	coords:   [dynamic][2]f64, // Owned.
	min_zoom: [dynamic]u8, // Owned.
	// Empty for two-dimensional sources.
	meters:   [dynamic]f32, // Owned.
}

@(private, require_results)
vertices_make :: proc(allocator := context.allocator) -> Vertices {
	return {
		coords = make([dynamic][2]f64, allocator),
		min_zoom = make([dynamic]u8, allocator),
		meters = make([dynamic]f32, allocator),
	}
}

@(private)
vertices_destroy :: proc(self: ^Vertices) {
	delete(self.coords)
	delete(self.min_zoom)
	delete(self.meters)
	self^ = {}
}

@(private, require_results)
vertices_has_heights :: #force_inline proc(self: ^Vertices) -> bool {
	return len(self.meters) != 0
}

@(private, require_results)
vertices_get :: #force_inline proc(self: ^Vertices, index: int) -> Vertex {
	meters := self.meters[index] if len(self.meters) != 0 else 0.0
	return {self.coords[index], meters, self.min_zoom[index]}
}

// A list of vertices with heights has one for each, so `has_heights` is the
// same for all.
@(private)
vertices_push :: #force_inline proc(self: ^Vertices, v: Vertex, has_heights: bool) {
	append(&self.coords, v.xy)
	append(&self.min_zoom, v.min_zoom)
	if has_heights {
		append(&self.meters, v.meters)
	}
}

// Appends the vertices `range` of `src`.
@(private)
vertices_append_range :: proc(self, src: ^Vertices, range: Parts_Range) {
	append(&self.coords, ..src.coords[range.start:range.end])
	append(&self.min_zoom, ..src.min_zoom[range.start:range.end])
	if vertices_has_heights(src) {
		append(&self.meters, ..src.meters[range.start:range.end])
	}
}

// Makes room for `count` vertices in all.
@(private)
vertices_reserve :: proc(self: ^Vertices, count: int, has_heights: bool) {
	reserve(&self.coords, count)
	reserve(&self.min_zoom, count)
	if has_heights {
		reserve(&self.meters, count)
	}
}

// Leaves the first `count` vertices.
@(private)
vertices_truncate :: proc(self: ^Vertices, count: int) {
	resize(&self.coords, count)
	resize(&self.min_zoom, count)
	if vertices_has_heights(self) {
		resize(&self.meters, count)
	}
}

// A line, or a piece of one that cutting left.
@(private)
Line :: struct {
	// In the pool's vertices.
	points:       Parts_Range,
	bbox:         Bbox,
	// World units per meter, held constant across pieces of a line.
	height_scale: f64,
	// The length of the whole line.
	length:       f64,
	// How far along the whole line this piece starts and ends. Cutting
	// tracks them only with line metrics.
	start:        f64,
	end:          f64,
	// Length change per unit of offset at the start of this piece.
	offset:       f64,
}

// A polygon's ring, or what cutting left of one.
@(private)
Ring :: struct {
	// In the vertices of the pool or the `Whole`.
	points: Parts_Range,
	// The area of the whole ring.
	area:   f64,
}

// A polygon, or what cutting left of one.
@(private)
Polygon :: struct {
	// In the pool's rings, the outer one first.
	rings: Parts_Range,
	// The bounds of all its rings.
	bbox:  Bbox,
	// Whether the rings are what cutting left of the polygon's.
	cut:   bool,
	// The polygon before it was cut, which its parts in each tile share;
	// nil if it was too large to keep whole.
	whole: ^Whole, // Strong.
}

// A polygon before it was cut. Lives only behind its refcount. Crosses threads.
@(private)
Whole :: struct {
	using arc: support.Arc,
	vertices:  Vertices, // Owned.
	rings:     []Ring, // Owned, from the allocator of `vertices`.
	// The outer ring's bounds.
	bbox:      Bbox,
}

@(private = "file")
whole_destroy :: proc(self: ^Whole) {
	delete(self.rings, self.vertices.coords.allocator)
	vertices_destroy(&self.vertices)
}

// A copy of the rings of `src` at `rings`, whose outer one `bbox` bounds. Returns
// memory from `allocator`; free it with `support.arc_release`.
@(private, require_results)
whole_create :: proc(src: ^Feature_Pool, rings: Parts_Range, bbox: Bbox, allocator: runtime.Allocator) -> ^Whole {
	whole := Whole {
		vertices = vertices_make(allocator),
		rings    = slice.clone(src.rings[rings.start:rings.end], allocator),
		bbox     = bbox,
	}
	span := rings_vertices(whole.rings)
	vertices_reserve(&whole.vertices, int(span.end - span.start), vertices_has_heights(&src.vertices))
	vertices_append_range(&whole.vertices, &src.vertices, span)
	for &ring in whole.rings {
		ring.points = parts_range_moved(ring.points, span.start, 0)
	}
	return support.arc_create(whole, whole_destroy, allocator)
}

@(private = "file", require_results)
whole_clone :: proc(self: ^Whole) -> ^Whole {
	allocator := self.arc.allocator
	vertices := vertices_make(allocator)
	vertices_append_range(&vertices, &self.vertices, parts_range(0, len(self.vertices.coords)))
	whole := Whole {
		vertices = vertices,
		rings    = slice.clone(self.rings, allocator),
		bbox     = self.bbox,
	}
	return support.arc_create(whole, whole_destroy, allocator)
}

// Whether a polygon of bounds `bbox` is less than `size` across, both
// ways.
@(private, require_results)
whole_is_under :: proc(bbox: Bbox, size: f64) -> bool {
	return bbox.max.x - bbox.min.x < size && bbox.max.y - bbox.min.y < size
}

// A new strong reference to `whole` if it isn't nil and is under `size`, else nil.
@(private, require_results)
whole_clone_if_under :: proc(whole: ^Whole, size: f64) -> ^Whole {
	return support.arc_clone(whole) if whole != nil && whole_is_under(whole.bbox, size) else nil
}

// A box that bounds features. The empty box bounds nothing.
@(private)
Bbox :: struct {
	min: [2]f64,
	max: [2]f64,
}

@(private)
BBOX_EMPTY :: Bbox {
	min = {f64(0h7FF0_0000_0000_0000), f64(0h7FF0_0000_0000_0000)},
	max = {f64(0hFFF0_0000_0000_0000), f64(0hFFF0_0000_0000_0000)},
}

@(private)
bbox_extend :: #force_inline proc(self: ^Bbox, other: Bbox) {
	self.min.x = support.min_num(self.min.x, other.min.x)
	self.min.y = support.min_num(self.min.y, other.min.y)
	self.max.x = support.max_num(self.max.x, other.max.x)
	self.max.y = support.max_num(self.max.y, other.max.y)
}

@(private)
bbox_extend_point :: #force_inline proc(self: ^Bbox, xy: [2]f64) {
	bbox_extend(self, {xy, xy})
}

// The range on `AXIS`.
@(private, require_results)
bbox_range :: #force_inline proc($AXIS: int, self: Bbox) -> (min_, max_: f64) {
	return self.min[AXIS], self.max[AXIS]
}

// What a feature's geometry is of.
@(private)
Geometry_Kind :: enum u8 {
	Points,
	Lines,
	Polygons,
}

// A feature with at least one point.
@(private)
Feature :: struct {
	kind:        Geometry_Kind,
	// In the pool's vertices, lines or polygons, by `kind`.
	parts:       Parts_Range,
	properties:  ^mln_style.Shared_Property_Map, // Strong.
	id:          mln_style.Identifier, // Owned, from the pool's allocator.
	bbox:        Bbox,
	num_points:  u32,
	// What its vertices' heights are above; nil for a two-dimensional feature.
	height_mode: Maybe(mln_style.Height_Mode),
}

// Features, and the lists that their geometry is in. Make one with
// `feature_pool_make`, and free it with `feature_pool_destroy`.
@(private)
Feature_Pool :: struct {
	features: [dynamic]Feature, // Owned.
	vertices: Vertices, // Owned.
	lines:    [dynamic]Line, // Owned.
	rings:    [dynamic]Ring, // Owned.
	polygons: [dynamic]Polygon, // Owned.
}

// An empty pool, whose lists grow in memory from `allocator`.
@(private, require_results)
feature_pool_make :: proc(allocator := context.allocator) -> Feature_Pool {
	return {
		features = make([dynamic]Feature, allocator),
		vertices = vertices_make(allocator),
		lines = make([dynamic]Line, allocator),
		rings = make([dynamic]Ring, allocator),
		polygons = make([dynamic]Polygon, allocator),
	}
}

@(private)
feature_pool_destroy :: proc(self: ^Feature_Pool) {
	feature_pool_clear(self)
	delete(self.features)
	vertices_destroy(&self.vertices)
	delete(self.lines)
	delete(self.rings)
	delete(self.polygons)
	self^ = {}
}

// Empties the pool, whose lists keep their memory.
@(private)
feature_pool_clear :: proc(self: ^Feature_Pool) {
	for &feature in self.features {
		support.arc_release(feature.properties)
		mln_style.identifier_destroy(&feature.id, self.features.allocator)
	}
	for polygon in self.polygons {
		support.arc_release(polygon.whole)
	}
	clear(&self.features)
	vertices_truncate(&self.vertices, 0)
	clear(&self.lines)
	clear(&self.rings)
	clear(&self.polygons)
}

// A copy of exactly the pool's size, which shares the properties and the whole
// polygons. Returns memory from `allocator`; free it with `feature_pool_destroy`.
@(private, require_results)
feature_pool_clone :: proc(self: ^Feature_Pool, allocator: runtime.Allocator) -> Feature_Pool {
	vertices := Vertices {
		coords   = slice.clone_to_dynamic(self.vertices.coords[:], allocator),
		min_zoom = slice.clone_to_dynamic(self.vertices.min_zoom[:], allocator),
		meters   = slice.clone_to_dynamic(self.vertices.meters[:], allocator),
	}
	pool := Feature_Pool {
		features = slice.clone_to_dynamic(self.features[:], allocator),
		vertices = vertices,
		lines    = slice.clone_to_dynamic(self.lines[:], allocator),
		rings    = slice.clone_to_dynamic(self.rings[:], allocator),
		polygons = slice.clone_to_dynamic(self.polygons[:], allocator),
	}
	for &feature in pool.features {
		feature.properties = support.arc_clone(feature.properties)
		feature.id = mln_style.identifier_clone(&feature.id, allocator)
	}
	for &polygon in pool.polygons {
		polygon.whole = support.arc_clone(polygon.whole)
	}
	return pool
}

// Frees the room that the lists keep for more.
@(private)
feature_pool_shrink :: proc(self: ^Feature_Pool) {
	shrink_list :: proc(list: ^[dynamic]$T) {
		if cap(list) > len(list) {
			shrink(list)
		}
	}
	shrink_list(&self.features)
	shrink_list(&self.vertices.coords)
	shrink_list(&self.vertices.min_zoom)
	shrink_list(&self.vertices.meters)
	shrink_list(&self.lines)
	shrink_list(&self.rings)
	shrink_list(&self.polygons)
}

// The bounds of all the features.
@(private, require_results)
feature_pool_bbox :: proc(self: ^Feature_Pool) -> Bbox {
	bbox := BBOX_EMPTY
	for feature in self.features {
		bbox_extend(&bbox, feature.bbox)
	}
	return bbox
}

// Appends the feature that `parts` of `kind` are, with the properties, the id and
// the height mode of `like`, which it shares or copies.
@(private)
feature_pool_push :: proc(
	self: ^Feature_Pool,
	like: ^Feature,
	kind: Geometry_Kind,
	parts: Parts_Range,
	bbox: Bbox,
	num_points: u32,
) {
	append(
		&self.features,
		Feature {
			kind = kind,
			parts = parts,
			properties = support.arc_clone(like.properties),
			id = mln_style.identifier_clone(&like.id, self.features.allocator),
			bbox = bbox,
			num_points = num_points,
			height_mode = like.height_mode,
		},
	)
}

// Moves every feature by `dx` along the x axis, and with it its polygons before
// they were cut: one that other pools share is copied first, into memory
// from its own allocator.
@(private)
feature_pool_shift_x :: proc(self: ^Feature_Pool, dx: f64) {
	shift_bbox :: proc(bbox: ^Bbox, dx: f64) {
		bbox.min.x += dx
		bbox.max.x += dx
	}
	for &xy in self.vertices.coords {
		xy.x += dx
	}
	for &line in self.lines {
		shift_bbox(&line.bbox, dx)
	}
	for &polygon in self.polygons {
		shift_bbox(&polygon.bbox, dx)
		if polygon.whole == nil {
			continue
		}
		whole := support.arc_make_unique(&polygon.whole, whole_clone)
		for &xy in whole.vertices.coords {
			xy.x += dx
		}
		shift_bbox(&whole.bbox, dx)
	}
	for &feature in self.features {
		shift_bbox(&feature.bbox, dx)
	}
}

// Moves the features of `other`, from the same allocator, to the end of `self`.
// Takes ownership of `other`.
@(private)
feature_pool_append :: proc(self: ^Feature_Pool, other: Feature_Pool) {
	other := other
	defer feature_pool_destroy(&other)
	vertices, lines := u32(len(self.vertices.coords)), u32(len(self.lines))
	rings, polygons := u32(len(self.rings)), u32(len(self.polygons))
	vertices_append_range(&self.vertices, &other.vertices, parts_range(0, len(other.vertices.coords)))
	for line in other.lines {
		append(&self.lines, line)
		moved := &self.lines[len(self.lines) - 1]
		moved.points = parts_range_moved(line.points, 0, vertices)
	}
	for ring in other.rings {
		append(&self.rings, Ring{parts_range_moved(ring.points, 0, vertices), ring.area})
	}
	for polygon in other.polygons {
		append(&self.polygons, polygon)
		moved := &self.polygons[len(self.polygons) - 1]
		moved.rings = parts_range_moved(polygon.rings, 0, rings)
	}
	for feature in other.features {
		feature := feature
		to: u32
		switch feature.kind {
		case .Points:
			to = vertices
		case .Lines:
			to = lines
		case .Polygons:
			to = polygons
		}
		feature.parts = parts_range_moved(feature.parts, 0, to)
		append(&self.features, feature)
	}
	// What the features and polygons own has moved.
	clear(&other.features)
	clear(&other.polygons)
}

// The vertices of `rings`, which are one after the other in their pool.
@(private, require_results)
rings_vertices :: proc(rings: []Ring) -> Parts_Range {
	if len(rings) == 0 {
		return {}
	}
	return {rings[0].points.start, rings[len(rings) - 1].points.end}
}

// Copies the rings of `src` at `rings`, and their vertices. Returns where they
// are now.
@(private = "file", require_results)
feature_pool_copy_rings :: proc(self, src: ^Feature_Pool, rings: Parts_Range) -> Parts_Range {
	src_rings := src.rings[rings.start:rings.end]
	span := rings_vertices(src_rings)
	vertices, start := u32(len(self.vertices.coords)), len(self.rings)
	vertices_append_range(&self.vertices, &src.vertices, span)
	for ring in src_rings {
		append(&self.rings, Ring{parts_range_moved(ring.points, span.start, vertices), ring.area})
	}
	return parts_range(start, len(self.rings))
}

// Copies the line `line` of `src` as it is.
@(private)
feature_pool_copy_line :: proc(self, src: ^Feature_Pool, line: Line) {
	line := line
	start := len(self.vertices.coords)
	vertices_append_range(&self.vertices, &src.vertices, line.points)
	line.points = parts_range(start, len(self.vertices.coords))
	append(&self.lines, line)
}

// Copies the polygon `polygon` of `src` as it is, and keeps it whole beside it as
// `whole_clone_if_under` says. Returns how many vertices it has.
@(private)
feature_pool_copy_polygon :: proc(self, src: ^Feature_Pool, polygon: Polygon, whole_under: f64) -> u32 {
	polygon := polygon
	polygon.rings = feature_pool_copy_rings(self, src, polygon.rings)
	polygon.whole = whole_clone_if_under(polygon.whole, whole_under)
	append(&self.polygons, polygon)
	span := rings_vertices(self.rings[polygon.rings.start:polygon.rings.end])
	return span.end - span.start
}

// Copies the feature `feature` of `src` as it is, with its polygons as
// `feature_pool_copy_polygon` does.
@(private)
feature_pool_copy_feature :: proc(self, src: ^Feature_Pool, feature: ^Feature, whole_under: f64) {
	parts := feature.parts
	start: int
	switch feature.kind {
	case .Points:
		start = len(self.vertices.coords)
		vertices_append_range(&self.vertices, &src.vertices, parts)
	case .Lines:
		start = len(self.lines)
		for line in src.lines[parts.start:parts.end] {
			feature_pool_copy_line(self, src, line)
		}
	case .Polygons:
		start = len(self.polygons)
		for polygon in src.polygons[parts.start:parts.end] {
			feature_pool_copy_polygon(self, src, polygon, whole_under)
		}
	}
	moved := parts_range(start, start + int(parts.end - parts.start))
	feature_pool_push(self, feature, feature.kind, moved, feature.bbox, feature.num_points)
}
