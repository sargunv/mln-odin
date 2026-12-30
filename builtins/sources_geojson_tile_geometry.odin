package mln_builtins

import "base:runtime"
import "core:slice"
import mln_style "mln:style"
import "mln:support"

// The features that tiles are cut from: GeoJSON features put in the unit
// square, and the pieces that cutting leaves of them.
//
// A list here is freed with `delete`, through the allocator it records.

// The x axis, for the procs generic over an axis.
@(private)
X :: 0
// The y axis.
@(private)
Y :: 1

// A projected point, and how much it matters to its line's shape. Make one with
// `vertex_make`.
@(private)
Vertex :: struct {
	x:        f64,
	y:        f64,
	// Height in meters, zero for two-dimensional sources.
	meters:   f32,
	// The first zoom that keeps this vertex, or `max(u8)` if none does.
	min_zoom: u8,
}

@(private, require_results)
vertex_make :: proc(x, y: f64, meters: f32) -> Vertex {
	return {x = x, y = y, meters = meters, min_zoom = max(u8)}
}

// The distance between two vertices, with `height_scale` world units to a
// meter; 0 leaves their heights out.
@(private, require_results)
vertex_distance :: proc(self, other: Vertex, height_scale: f64) -> f64 {
	xy := support.hypot(other.x - self.x, other.y - self.y)
	if height_scale == 0.0 {
		return xy
	}
	return support.hypot(xy, (f64(other.meters) - f64(self.meters)) * height_scale)
}

// The coordinate on `AXIS`.
@(private, require_results)
vertex_get :: proc($AXIS: int, self: Vertex) -> f64 {
	when AXIS == X {
		return self.x
	} else {
		return self.y
	}
}

@(private, require_results)
vertex_coord :: proc(self: Vertex) -> [2]f64 {
	return {self.x, self.y}
}

@(private, require_results)
vertex_same_position :: proc(self, other: Vertex) -> bool {
	return self.x == other.x && self.y == other.y && self.meters == other.meters
}

// A line, or a piece of one that cutting left.
//
// Free it with `line_destroy`.
@(private)
Line :: struct {
	points:       [dynamic]Vertex, // Owned.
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

// Returns memory from `allocator`; free it with `line_destroy`.
@(private, require_results)
line_clone :: proc(self: ^Line, allocator := context.allocator) -> Line {
	return {
		points = slice.clone_to_dynamic(self.points[:], allocator),
		height_scale = self.height_scale,
		length = self.length,
		start = self.start,
		end = self.end,
		offset = self.offset,
	}
}

@(private)
line_destroy :: proc(self: ^Line) {
	delete(self.points)
	self^ = {}
}

// A polygon's ring, or what cutting left of one.
//
// Free it with `ring_destroy`.
@(private)
Ring :: struct {
	points: [dynamic]Vertex, // Owned.
	// The area of the whole ring.
	area:   f64,
}

// Returns memory from `allocator`; free it with `ring_destroy`.
@(private, require_results)
ring_clone :: proc(self: ^Ring, allocator := context.allocator) -> Ring {
	return {points = slice.clone_to_dynamic(self.points[:], allocator), area = self.area}
}

@(private)
ring_destroy :: proc(self: ^Ring) {
	delete(self.points)
	self^ = {}
}

@(private = "file", require_results)
rings_clone :: proc(rings: []Ring, allocator: runtime.Allocator) -> [dynamic]Ring {
	cloned := make([dynamic]Ring, 0, len(rings), allocator)
	for &ring in rings {
		append(&cloned, ring_clone(&ring, allocator))
	}
	return cloned
}

@(private = "file")
rings_destroy :: proc(rings: ^[dynamic]Ring) {
	support.destroy_all(rings[:], ring_destroy)
	delete(rings^)
	rings^ = nil
}

// A polygon, or what cutting left of one.
//
// Free it with `polygon_destroy`.
@(private)
Polygon :: struct {
	// The rings, the outer one first.
	rings: [dynamic]Ring, // Owned.
	// Whether the rings are what cutting left of the polygon's.
	cut:   bool,
	// The polygon before it was cut, which its parts in each tile share;
	// nil if it was too large to keep whole.
	whole: ^Whole, // Strong.
}

// Copies the rings and shares the whole polygon. Returns memory from
// `allocator`; free it with `polygon_destroy`.
@(private, require_results)
polygon_clone :: proc(self: ^Polygon, allocator := context.allocator) -> Polygon {
	return {rings = rings_clone(self.rings[:], allocator), cut = self.cut, whole = support.arc_clone(self.whole)}
}

@(private)
polygon_destroy :: proc(self: ^Polygon) {
	rings_destroy(&self.rings)
	support.arc_release(self.whole)
	self^ = {}
}

// A polygon before it was cut.
//
// A shared one is a strong `^Whole` (`support.arc_create(whole, whole_destroy,
// allocator)`); one held by value has a zero header. Crosses threads.
@(private)
Whole :: struct {
	using arc: support.Arc,
	rings:     [dynamic]Ring, // Owned.
	// The outer ring's bounds.
	bbox:      Bbox,
}

// A copy to hold by value, whose header is zero. Returns memory from
// `allocator`; free it with `whole_destroy`.
@(private, require_results)
whole_clone :: proc(self: ^Whole, allocator := context.allocator) -> Whole {
	return {rings = rings_clone(self.rings[:], allocator), bbox = self.bbox}
}

@(private)
whole_destroy :: proc(self: ^Whole) {
	rings_destroy(&self.rings)
}

// Whether a polygon of bounds `bbox` is less than `size` across, both
// ways.
@(private, require_results)
whole_is_under :: proc(bbox: Bbox, size: f64) -> bool {
	return bbox.max.x - bbox.min.x < size && bbox.max.y - bbox.min.y < size
}

// A list that holds one item without a block of its own, as most geometries
// have one part.
//
// The zero value is empty. `parts_push` adds an item and `parts_slice` lists
// them. The items move with the list while there's one, so don't keep a pointer
// to one, or a slice of them, across a move of the list. Free it with
// `parts_destroy` once the items are destroyed or moved out.
@(private)
Parts :: struct($T: typeid) {
	storage: struct #raw_union {
		one:  T,
		many: [dynamic]T, // Owned.
	},
	state:   Parts_State,
}

// What the storage of a `Parts` holds.
@(private)
Parts_State :: enum u8 {
	// Nothing.
	Empty,
	// `one`.
	One,
	// `many`, of any length.
	Many,
}

// An empty list, with a block from `allocator` if `capacity` is more than the
// one item it holds without. Free it with `parts_destroy`.
@(private, require_results)
parts_make :: proc($T: typeid, capacity: int, allocator: runtime.Allocator) -> (parts: Parts(T)) {
	if capacity > 1 {
		parts.storage.many = make([dynamic]T, 0, capacity, allocator)
		parts.state = .Many
	}
	return
}

@(private, require_results)
parts_of_one :: proc(item: $T) -> (parts: Parts(T)) {
	parts.storage.one = item
	parts.state = .One
	return
}

// The block that a second item needs comes from `allocator`.
@(private)
parts_push :: proc(self: ^Parts($T), item: T, allocator: runtime.Allocator) {
	switch self.state {
	case .Empty:
		self.storage.one = item
		self.state = .One
	case .One:
		many := make([dynamic]T, 0, 4, allocator)
		append(&many, self.storage.one, item)
		self.storage.many = many
		self.state = .Many
	case .Many:
		append(&self.storage.many, item)
	}
}

// The items. Borrowed: valid while the list lives where it is, unchanged.
@(private, require_results)
parts_slice :: proc "contextless" (self: ^Parts($T)) -> []T {
	switch self.state {
	case .Empty:
	case .One:
		return ([^]T)(&self.storage.one)[:1]
	case .Many:
		return self.storage.many[:]
	}
	return nil
}

// Frees the block, if there is one, but not what the items own, and leaves the
// empty list.
@(private)
parts_destroy :: proc(self: ^Parts($T)) {
	if self.state == .Many {
		delete(self.storage.many)
	}
	self^ = {}
}

// A feature's geometry: one or more points, lines or polygons.
//
// Free it with `geometry_destroy`.
@(private)
Geometry :: union #no_nil {
	Geometry_Points,
	Geometry_Lines,
	Geometry_Polygons,
}

// Owned.
@(private)
Geometry_Points :: Parts(Vertex)

// Owned.
@(private)
Geometry_Lines :: Parts(Line)

// Owned.
@(private)
Geometry_Polygons :: Parts(Polygon)

// Returns memory from `allocator`; free it with `geometry_destroy`.
@(private, require_results)
geometry_clone :: proc(self: ^Geometry, allocator := context.allocator) -> Geometry {
	switch &parts in self {
	case Geometry_Points:
		points := parts_make(Vertex, len(parts_slice(&parts)), allocator)
		for point in parts_slice(&parts) {
			parts_push(&points, point, allocator)
		}
		return points
	case Geometry_Lines:
		lines := parts_make(Line, len(parts_slice(&parts)), allocator)
		for &line_ in parts_slice(&parts) {
			parts_push(&lines, line_clone(&line_, allocator), allocator)
		}
		return lines
	case Geometry_Polygons:
		polygons := parts_make(Polygon, len(parts_slice(&parts)), allocator)
		for &polygon in parts_slice(&parts) {
			parts_push(&polygons, polygon_clone(&polygon, allocator), allocator)
		}
		return polygons
	}
	return {}
}

// Frees the room that the lists of points, lines and rings keep for more.
@(private)
geometry_shrink :: proc(self: ^Geometry) {
	shrink_list :: proc(list: ^[dynamic]$T) {
		if cap(list) > len(list) {
			shrink(list)
		}
	}
	switch &parts in self {
	case Geometry_Points:
		if parts.state == .Many {
			shrink_list(&parts.storage.many)
		}
	case Geometry_Lines:
		if parts.state == .Many {
			shrink_list(&parts.storage.many)
		}
		for &line_ in parts_slice(&parts) {
			shrink_list(&line_.points)
		}
	case Geometry_Polygons:
		if parts.state == .Many {
			shrink_list(&parts.storage.many)
		}
		for &polygon in parts_slice(&parts) {
			shrink_list(&polygon.rings)
			for &ring in polygon.rings {
				shrink_list(&ring.points)
			}
		}
	}
}

@(private)
geometry_destroy :: proc(self: ^Geometry) {
	switch &parts in self {
	case Geometry_Points:
		parts_destroy(&parts)
	case Geometry_Lines:
		for &line_ in parts_slice(&parts) {
			line_destroy(&line_)
		}
		parts_destroy(&parts)
	case Geometry_Polygons:
		for &polygon in parts_slice(&parts) {
			polygon_destroy(&polygon)
		}
		parts_destroy(&parts)
	}
	self^ = Geometry_Points{}
}

// The cursor of `geometry_vertices`.
@(private)
Geometry_Vertices_Iter :: struct {
	geometry: ^Geometry, // Borrowed: valid while the cursor is used.
	// The point among the points, the line or the polygon it is at.
	part:     int,
	// The ring of the polygon it is at.
	ring:     int,
	// The next vertex of the line or the ring it is at.
	index:    int,
}

// The vertices, but those of a polygon before it was cut:
// `it := geometry_vertices(&g); for v in geometry_vertices_next(&it) {..}`.
@(private, require_results)
geometry_vertices :: proc(self: ^Geometry) -> Geometry_Vertices_Iter {
	return {geometry = self}
}

// Borrowed: valid while the geometry's lists live unchanged.
@(private)
geometry_vertices_next :: proc(it: ^Geometry_Vertices_Iter) -> (v: ^Vertex, ok: bool) {
	switch &parts in it.geometry {
	case Geometry_Points:
		if vertices := parts_slice(&parts); it.part < len(vertices) {
			v = &vertices[it.part]
			it.part += 1
			return v, true
		}
	case Geometry_Lines:
		lines := parts_slice(&parts)
		for it.part < len(lines) {
			points := lines[it.part].points[:]
			if it.index < len(points) {
				v = &points[it.index]
				it.index += 1
				return v, true
			}
			it.part += 1
			it.index = 0
		}
	case Geometry_Polygons:
		polygons := parts_slice(&parts)
		for it.part < len(polygons) {
			rings := polygons[it.part].rings[:]
			for it.ring < len(rings) {
				points := rings[it.ring].points[:]
				if it.index < len(points) {
					v = &points[it.index]
					it.index += 1
					return v, true
				}
				it.ring += 1
				it.index = 0
			}
			it.part += 1
			it.ring = 0
		}
	}
	return nil, false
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
bbox_extend :: proc(self: ^Bbox, other: Bbox) {
	self.min.x = support.min_num(self.min.x, other.min.x)
	self.min.y = support.min_num(self.min.y, other.min.y)
	self.max.x = support.max_num(self.max.x, other.max.x)
	self.max.y = support.max_num(self.max.y, other.max.y)
}

// The range on `AXIS`.
@(private, require_results)
bbox_range :: proc($AXIS: int, self: Bbox) -> (min_, max_: f64) {
	when AXIS == X {
		return self.min.x, self.max.x
	} else {
		return self.min.y, self.max.y
	}
}

// A feature with at least one point.
//
// Free it with `feature_destroy`. Its geometry and id come from one allocator,
// that of the list which holds it.
@(private)
Feature :: struct {
	geometry:    Geometry, // Owned.
	properties:  ^mln_style.Shared_Property_Map, // Strong.
	id:          mln_style.Identifier, // Owned.
	bbox:        Bbox,
	num_points:  u32,
	// What its vertices' heights are above; nil for a two-dimensional feature.
	height_mode: Maybe(mln_style.Height_Mode),
}

// Extends `bbox` to `points`, and adds how many they are to `count`.
@(private = "file")
bbox_extend_all :: proc(bbox: ^Bbox, count: ^u32, points: []Vertex) {
	extended := bbox^
	for v in points {
		bbox_extend(&extended, {min = vertex_coord(v), max = vertex_coord(v)})
	}
	bbox^ = extended
	count^ += u32(len(points))
}

// The feature of `geometry`; not `ok` if it has no points. Takes ownership of
// `geometry` and `id`, which come from `allocator`, and of a strong reference
// to `properties`, on every path. Free the result with `feature_destroy`.
@(private, require_results)
feature_make :: proc(
	geometry: Geometry,
	properties: ^mln_style.Shared_Property_Map,
	id: mln_style.Identifier,
	height_mode: Maybe(mln_style.Height_Mode),
	allocator := context.allocator,
) -> (
	feature: Feature,
	ok: bool,
) {
	geometry, id := geometry, id
	bbox := BBOX_EMPTY
	num_points := u32(0)
	// Each cut passes over every vertex here, so by the list, not through
	// `geometry_vertices_next`, whose steps cost more than what they add.
	switch &parts in geometry {
	case Geometry_Points:
		bbox_extend_all(&bbox, &num_points, parts_slice(&parts))
	case Geometry_Lines:
		for &line in parts_slice(&parts) {
			bbox_extend_all(&bbox, &num_points, line.points[:])
		}
	case Geometry_Polygons:
		for &polygon in parts_slice(&parts) {
			for &ring in polygon.rings {
				bbox_extend_all(&bbox, &num_points, ring.points[:])
			}
		}
	}
	if num_points == 0 {
		geometry_destroy(&geometry)
		support.arc_release(properties)
		mln_style.identifier_destroy(&id, allocator)
		return {}, false
	}
	feature = {
		geometry    = geometry,
		properties  = properties,
		id          = id,
		bbox        = bbox,
		num_points  = num_points,
		height_mode = height_mode,
	}
	return feature, true
}

// Copies the geometry and the id and shares the properties. Returns memory from
// `allocator`; free it with `feature_destroy`.
@(private, require_results)
feature_clone :: proc(self: ^Feature, allocator := context.allocator) -> Feature {
	return {
		geometry = geometry_clone(&self.geometry, allocator),
		properties = support.arc_clone(self.properties),
		id = mln_style.identifier_clone(&self.id, allocator),
		bbox = self.bbox,
		num_points = self.num_points,
		height_mode = self.height_mode,
	}
}

// `allocator` is the one that made the id.
@(private)
feature_destroy :: proc(self: ^Feature, allocator := context.allocator) {
	geometry_destroy(&self.geometry)
	support.arc_release(self.properties)
	mln_style.identifier_destroy(&self.id, allocator)
	self^ = {}
}

// Frees each feature and the list.
@(private)
feature_list_destroy :: proc(features: ^[dynamic]Feature) {
	support.destroy_all(features[:], feature_destroy, features.allocator)
	delete(features^)
	features^ = nil
}

// Moves the feature by `dx` along the x axis, and with it its polygons before
// they were cut: one that other features share is copied first, into memory
// from its own allocator.
@(private)
feature_shift_x :: proc(self: ^Feature, dx: f64) {
	it := geometry_vertices(&self.geometry)
	for v in geometry_vertices_next(&it) {
		v.x += dx
	}
	if polygons, ok := &self.geometry.(Geometry_Polygons); ok {
		for &polygon in parts_slice(polygons) {
			if polygon.whole == nil {
				continue
			}
			whole := support.arc_make_unique(&polygon.whole, proc(src: ^Whole) -> ^Whole {
				allocator := src.arc.allocator
				return support.arc_create(whole_clone(src, allocator), whole_destroy, allocator)
			})
			for &ring in whole.rings {
				for &v in ring.points {
					v.x += dx
				}
			}
			whole.bbox.min.x += dx
			whole.bbox.max.x += dx
		}
	}
	self.bbox.min.x += dx
	self.bbox.max.x += dx
}
