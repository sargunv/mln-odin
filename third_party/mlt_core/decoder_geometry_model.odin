package mln_third_party_mlt_core

import "core:mem"
import "core:slice"

// Geometry column representation of a lazily decoded layer: either raw bytes
// or decoded, in a `Lazy_Parsed` union. A decoded layer holds `Geometry_Values`
// directly (no union wrapper).
Geometry :: Lazy_Parsed(Raw_Geometry, Geometry_Values)

// Raw geometry data as read directly from the tile (borrows from input bytes)
Raw_Geometry :: struct {
	types:      Geo_Types,
	index_base: Index_Base,
	// Owned array; the streams borrow the tile bytes.
	items:      [dynamic]Raw_Stream,
}

// Frees the stream array.
raw_geometry_destroy :: proc(self: ^Raw_Geometry) {
	delete(self.items)
	self^ = {}
}

// Which vertex a section's triangle index `0` names.
@(private)
Index_Base :: enum u8 {
	// The first vertex of the index's own feature, as v1 stores it.
	Feature,
}

// Where a geometry section's per-feature `Geometry_Type`s come from.
//
// They are the leading stream of the section, one value per feature.
Geo_Types :: distinct Raw_Stream

// Parsed (decoded) geometry data
//
// Every array is owned by the allocator it was made with.
Geometry_Values :: struct {
	vector_types:     [dynamic]Geometry_Type,
	geometry_offsets: Maybe([dynamic]u32),
	part_offsets:     Maybe([dynamic]u32),
	ring_offsets:     Maybe([dynamic]u32),
	index_buffer:     Maybe([dynamic]u32),
	triangle_offsets: Maybe([dynamic]u32),
	vertices:         Maybe([dynamic]i32),
	// What the triangle columns hold, kept even when the layer holds zero features.
	layout:           Geometry_Layout,
}

// Frees every array.
geometry_values_destroy :: proc(self: ^Geometry_Values) {
	delete(self.vector_types)
	if v, ok := self.geometry_offsets.?; ok {
		delete(v)
	}
	if v, ok := self.part_offsets.?; ok {
		delete(v)
	}
	if v, ok := self.ring_offsets.?; ok {
		delete(v)
	}
	if v, ok := self.index_buffer.?; ok {
		delete(v)
	}
	if v, ok := self.triangle_offsets.?; ok {
		delete(v)
	}
	if v, ok := self.vertices.?; ok {
		delete(v)
	}
	self^ = {}
}

// A deep copy.
//
// Returns memory from `allocator`; free it with `geometry_values_destroy`.
@(require_results)
geometry_values_clone :: proc(self: ^Geometry_Values, allocator := context.allocator) -> Geometry_Values {
	clone_opt :: proc(v: Maybe([dynamic]$T), allocator: mem.Allocator) -> Maybe([dynamic]T) {
		if values, ok := v.?; ok {
			return slice.clone_to_dynamic(values[:], allocator)
		}
		return nil
	}
	return Geometry_Values {
		vector_types = slice.clone_to_dynamic(self.vector_types[:], allocator),
		geometry_offsets = clone_opt(self.geometry_offsets, allocator),
		part_offsets = clone_opt(self.part_offsets, allocator),
		ring_offsets = clone_opt(self.ring_offsets, allocator),
		index_buffer = clone_opt(self.index_buffer, allocator),
		triangle_offsets = clone_opt(self.triangle_offsets, allocator),
		vertices = clone_opt(self.vertices, allocator),
		layout = self.layout,
	}
}

// What a layer's triangle columns hold, which tells apart the two uses of
// `Geometry_Values.index_buffer` and `Geometry_Values.triangle_offsets`.
// derive(Debug)
Geometry_Layout :: enum u8 {
	// No triangles: only outlines.
	Plain,
	// The triangles of each polygon feature, with or without its outlines.
	Tessellated,
}

// Types of geometries supported in MLT
// derive(Debug)
Geometry_Type :: enum u8 {
	// The values are the wire's codes, and offsets are decoded by their order.
	Point,
	Line_String,
	Polygon,
	Multi_Point,
	Multi_Line_String,
	Multi_Polygon,
}

// The type that `value` is the wire code of, or `Mlt_Error_Try_From_Primitive`.
geometry_type_try_from_u8 :: proc(value: u8) -> (geometry_type: Geometry_Type, err: Mlt_Error) {
	if value > u8(max(Geometry_Type)) {
		return {}, Mlt_Error_Try_From_Primitive(value)
	}
	return Geometry_Type(value), nil
}
