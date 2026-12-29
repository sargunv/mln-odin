package mln_third_party_mlt_core

// Rebuilding a geometry section's dense offset levels from the length streams it stores.

import "base:intrinsics"

// Advance `offset` by `count` and extend `buffer` with the consecutive values
// `old_offset + 1, old_offset + 2, …, new_offset`.
@(private = "file")
push_consecutive_offsets :: proc(buffer: ^[dynamic]u32, offset: ^u32, count: int) -> Mlt_Error {
	if count > 0 {
		count32 := maybe_or_overflow(u32(count), count <= int(max(u32))) or_return
		sum, overflow := intrinsics.overflow_add(offset^, count32)
		offset^ = maybe_or_overflow(sum, !overflow) or_return
		// Counting up from the first value keeps a range that ends at
		// `max(u32)` finite.
		first := offset^ - count32 + 1
		for k in 0 ..< count32 {
			append(buffer, first + k)
		}
	}
	return nil
}

// Reject a length stream that holds lengths the geometry types never read.
@(private = "file")
lengths_consumed :: #force_inline proc(used: int, lengths: []u32) -> Mlt_Error {
	if used == len(lengths) {
		return nil
	}
	return Mlt_Error_Lengths_Not_Consumed{used = used, len = len(lengths)}
}

// The offsets of a section's top level, from its length stream. A geometry type
// up to `buffer_id` has no length on the wire and counts as 1. The other levels
// have a proc each rather than one generic one, which saves branches.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_root_length_stream :: proc(
	geometry_types: []Geometry_Type,
	root_length_stream: []u32,
	buffer_id: Geometry_Type,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	offsets: [dynamic]u32,
	err: Mlt_Error,
) {
	alloc_size, size_overflow := intrinsics.overflow_add(len(geometry_types), 1)
	maybe_or_overflow(alloc_size, !size_overflow) or_return
	root_buffer_offsets := decoder_alloc(u32, dec, alloc_size, allocator) or_return
	defer if err != nil {
		delete(root_buffer_offsets)
	}

	append(&root_buffer_offsets, 0)
	offset := u32(0)
	root_length_counter := 0
	for geom_type in geometry_types {
		increment := u32(1)
		if geom_type > buffer_id {
			if root_length_counter >= len(root_length_stream) {
				return nil, Mlt_Error_Geometry_Index_Out_Of_Bounds(root_length_counter)
			}
			increment = root_length_stream[root_length_counter]
			root_length_counter += 1
		}
		sum, overflow := intrinsics.overflow_add(offset, increment)
		if overflow {
			return nil, Mlt_Error_Integer_Overflow{}
		}
		offset = sum
		append(&root_buffer_offsets, offset)
	}
	lengths_consumed(root_length_counter, root_length_stream) or_return

	decoder_adjust_alloc(dec, root_buffer_offsets[:], alloc_size) or_return
	return root_buffer_offsets, nil
}

// The offsets of the level below the top, for a section without rings, so
// without polygons.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_level1_without_ring_buffer_length_stream :: proc(
	geometry_types: []Geometry_Type,
	root_offset_buffer: []u32,
	level1_length_buffer: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	offsets: [dynamic]u32,
	err: Mlt_Error,
) {
	// `root_offset_buffer` is never empty: decode_root_length_stream starts it
	// with a 0.
	alloc_size, size_overflow := intrinsics.overflow_add(int(root_offset_buffer[len(root_offset_buffer) - 1]), 1)
	maybe_or_overflow(alloc_size, !size_overflow) or_return
	level1_buffer_offsets := decoder_alloc(u32, dec, alloc_size, allocator) or_return
	defer if err != nil {
		delete(level1_buffer_offsets)
	}
	append(&level1_buffer_offsets, 0)
	offset := u32(0)
	level1_length_counter := 0

	for i in 0 ..< min(len(geometry_types), len(root_offset_buffer) - 1) {
		geometry_type := geometry_types[i]
		w := root_offset_buffer[i:i + 2]
		diff, sub_overflow := intrinsics.overflow_sub(w[1], w[0])
		if sub_overflow {
			return nil, Mlt_Error_Integer_Overflow{}
		}
		num_geometries := int(diff)

		if geometry_type_is_linestring(geometry_type) {
			// For MultiLineString and LineString a value in the
			// `level1_length_buffer` exists
			for _ in 0 ..< num_geometries {
				if level1_length_counter >= len(level1_length_buffer) {
					return nil, Mlt_Error_Geometry_Index_Out_Of_Bounds(level1_length_counter)
				}
				val := level1_length_buffer[level1_length_counter]
				sum, overflow := intrinsics.overflow_add(offset, val)
				if overflow {
					return nil, Mlt_Error_Integer_Overflow{}
				}
				offset = sum
				append(&level1_buffer_offsets, offset)
				level1_length_counter += 1
			}
		} else {
			// For MultiPoint and Point no value in `level1_length_buffer`
			// exists
			push_consecutive_offsets(&level1_buffer_offsets, &offset, num_geometries) or_return
		}
	}
	lengths_consumed(level1_length_counter, level1_length_buffer) or_return

	decoder_adjust_alloc(dec, level1_buffer_offsets[:], alloc_size) or_return
	return level1_buffer_offsets, nil
}

// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_level1_length_stream :: proc(
	geometry_types: []Geometry_Type,
	root_offset_buffer: []u32,
	level1_length_buffer: []u32,
	is_line_string_present: bool,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	offsets: [dynamic]u32,
	err: Mlt_Error,
) {
	// `root_offset_buffer` is never empty: decode_root_length_stream starts it
	// with a 0.
	alloc_size, size_overflow := intrinsics.overflow_add(int(root_offset_buffer[len(root_offset_buffer) - 1]), 1)
	maybe_or_overflow(alloc_size, !size_overflow) or_return
	level1_buffer_offsets := decoder_alloc(u32, dec, alloc_size, allocator) or_return
	defer if err != nil {
		delete(level1_buffer_offsets)
	}
	append(&level1_buffer_offsets, 0)
	offset := u32(0)
	level1_length_buffer_counter := 0

	for i in 0 ..< min(len(geometry_types), len(root_offset_buffer) - 1) {
		geometry_type := geometry_types[i]
		w := root_offset_buffer[i:i + 2]
		diff, sub_overflow := intrinsics.overflow_sub(w[1], w[0])
		if sub_overflow {
			return nil, Mlt_Error_Integer_Overflow{}
		}
		num_geometries := int(diff)

		if geometry_type_is_polygon(geometry_type) ||
		   (is_line_string_present && geometry_type_is_linestring(geometry_type)) {
			// For MultiPolygon, Polygon and in some cases for MultiLineString
			// and LineString a value in the `level1_length_buffer` exists
			for _ in 0 ..< num_geometries {
				if level1_length_buffer_counter >= len(level1_length_buffer) {
					return nil, Mlt_Error_Geometry_Index_Out_Of_Bounds(level1_length_buffer_counter)
				}
				val := level1_length_buffer[level1_length_buffer_counter]
				sum, overflow := intrinsics.overflow_add(offset, val)
				if overflow {
					return nil, Mlt_Error_Integer_Overflow{}
				}
				offset = sum
				append(&level1_buffer_offsets, offset)
				level1_length_buffer_counter += 1
			}
		} else {
			// For MultiPoint and Point and in some cases for MultiLineString
			// and LineString no value in the `level1_length_buffer` exists
			push_consecutive_offsets(&level1_buffer_offsets, &offset, num_geometries) or_return
		}
	}
	lengths_consumed(level1_length_buffer_counter, level1_length_buffer) or_return

	decoder_adjust_alloc(dec, level1_buffer_offsets[:], alloc_size) or_return
	return level1_buffer_offsets, nil
}

// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_level2_length_stream :: proc(
	geometry_types: []Geometry_Type,
	root_offset_buffer: []u32,
	level1_offset_buffer: []u32,
	level2_length_buffer: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	offsets: [dynamic]u32,
	err: Mlt_Error,
) {
	// `level1_offset_buffer` is never empty: the procs that make it start it
	// with a 0.
	last := level1_offset_buffer[len(level1_offset_buffer) - 1]
	alloc_size, size_overflow := intrinsics.overflow_add(int(last), 1)
	maybe_or_overflow(alloc_size, !size_overflow) or_return
	level2_buffer_offsets := decoder_alloc(u32, dec, alloc_size, allocator) or_return
	defer if err != nil {
		delete(level2_buffer_offsets)
	}
	append(&level2_buffer_offsets, 0)
	previous_offset := u32(0)
	level1_tail := level1_offset_buffer
	level2_pos := 0

	for i in 0 ..< min(len(geometry_types), len(root_offset_buffer) - 1) {
		geometry_type := geometry_types[i]
		w := root_offset_buffer[i:i + 2]
		diff, sub_overflow := intrinsics.overflow_sub(w[1], w[0])
		if sub_overflow {
			return nil, Mlt_Error_Integer_Overflow{}
		}
		num_geometries := int(diff)

		if geometry_type != .Point && geometry_type != .Multi_Point {
			// For MultiPolygon, MultiLineString, Polygon and LineString a value
			// in `level2_length_buffer` exists
			for _ in 0 ..< num_geometries {
				if len(level1_tail) < 2 {
					return nil, Mlt_Error_Integer_Overflow{}
				}
				base, next := level1_tail[0], level1_tail[1]
				parts, parts_overflow := intrinsics.overflow_sub(next, base)
				if parts_overflow {
					return nil, Mlt_Error_Integer_Overflow{}
				}
				num_parts := int(parts)
				level1_tail = level1_tail[1:]
				for _ in 0 ..< num_parts {
					if level2_pos >= len(level2_length_buffer) {
						return nil, Mlt_Error_Geometry_Index_Out_Of_Bounds(level2_pos)
					}
					val := level2_length_buffer[level2_pos]
					sum, overflow := intrinsics.overflow_add(previous_offset, val)
					if overflow {
						return nil, Mlt_Error_Integer_Overflow{}
					}
					previous_offset = sum
					level2_pos += 1
					append(&level2_buffer_offsets, previous_offset)
				}
			}
		} else {
			// For MultiPoint and Point no value in `level2_length_buffer`
			// exists
			push_consecutive_offsets(&level2_buffer_offsets, &previous_offset, num_geometries) or_return
			if num_geometries > len(level1_tail) {
				return nil, Mlt_Error_Integer_Overflow{}
			}
			level1_tail = level1_tail[num_geometries:]
		}
	}
	lengths_consumed(level2_pos, level2_length_buffer) or_return

	decoder_adjust_alloc(dec, level2_buffer_offsets[:], alloc_size) or_return
	return level2_buffer_offsets, nil
}

// The geometry, part and ring levels of a section's topology, each present or not.
//
// Owns its arrays; free them with `levels_destroy`.
@(private)
Levels :: struct {
	geometries: Maybe([dynamic]u32), // Owned.
	parts:      Maybe([dynamic]u32), // Owned.
	rings:      Maybe([dynamic]u32), // Owned.
}

// Frees every level, leaving each `nil`.
@(private)
levels_destroy :: proc(self: ^Levels) {
	if v, ok := self.geometries.?; ok {
		delete(v)
	}
	if v, ok := self.parts.?; ok {
		delete(v)
	}
	if v, ok := self.rings.?; ok {
		delete(v)
	}
	self^ = {}
}

// Reject a feature that reaches a level the section does not store.
// A multi geometry of length 0 reaches no level below its geometry length.
@(private)
levels_check_reached :: proc(self: Levels, types: []Geometry_Type) -> Mlt_Error {
	geometries, has_geometries := self.geometries.?
	if has_geometries && self.parts != nil && self.rings != nil {
		return nil
	}
	next := 0
	for geometry_type, index in types {
		if geometry_type_is_multi(geometry_type) {
			if !has_geometries {
				return Mlt_Error_No_Geometry_Offsets{index, geometry_type}
			}
			empty := next < len(geometries) && geometries[next] == 0
			next += 1
			if empty {
				continue
			}
		}
		is_polygon := geometry_type_is_polygon(geometry_type)
		if self.parts == nil && (is_polygon || geometry_type_is_linestring(geometry_type)) {
			return Mlt_Error_No_Part_Offsets{index, geometry_type}
		}
		if self.rings == nil && is_polygon {
			return Mlt_Error_No_Ring_Offsets{index, geometry_type}
		}
	}
	return nil
}

// Rebuild the dense offset levels from the length streams a section stores.
//
// Takes ownership of `lengths`, which it frees on failure. Returns memory from
// `allocator`; free with `levels_destroy`.
@(private)
decode_topology :: proc(
	vector_types: []Geometry_Type,
	lengths: Levels,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	levels: Levels,
	err: Mlt_Error,
) {
	// The levels still to be freed on failure.
	l := lengths
	defer if err != nil {
		levels_destroy(&l)
	}
	if l.rings != nil && l.parts == nil {
		return {}, Mlt_Error_Ring_Lengths_Without_Part_Lengths{}
	}
	if offsets, ok := l.geometries.?; ok {
		l.geometries = nil
		geometry_offsets, root_err := decode_root_length_stream(vector_types, offsets[:], .Polygon, dec, allocator)
		delete(offsets)
		if root_err != nil {
			return {}, root_err
		}
		l.geometries = geometry_offsets
		if part_offsets_copy, has_parts := l.parts.?; has_parts {
			l.parts = nil
			defer delete(part_offsets_copy)
			if ring_offsets_copy, has_rings := l.rings.?; has_rings {
				l.rings = nil
				defer delete(ring_offsets_copy)
				part_offsets := decode_level1_length_stream(
					vector_types,
					geometry_offsets[:],
					part_offsets_copy[:],
					false, // isLineStringPresent
					dec,
					allocator,
				) or_return
				l.parts = part_offsets
				l.rings = decode_level2_length_stream(
					vector_types,
					geometry_offsets[:],
					part_offsets[:],
					ring_offsets_copy[:],
					dec,
					allocator,
				) or_return
			} else {
				l.parts = decode_level1_without_ring_buffer_length_stream(
					vector_types,
					geometry_offsets[:],
					part_offsets_copy[:],
					dec,
					allocator,
				) or_return
			}
		}
	} else if part_lengths, has_parts := l.parts.?; has_parts {
		l.parts = nil
		defer delete(part_lengths)
		if ring_offsets_copy, has_rings := l.rings.?; has_rings {
			l.rings = nil
			defer delete(ring_offsets_copy)
			is_line_string_present := false
			for t in vector_types {
				if geometry_type_is_linestring(t) {
					is_line_string_present = true
					break
				}
			}
			part_offsets := decode_root_length_stream(
				vector_types,
				part_lengths[:],
				.Line_String,
				dec,
				allocator,
			) or_return
			l.parts = part_offsets
			l.rings = decode_level1_length_stream(
				vector_types,
				part_offsets[:],
				ring_offsets_copy[:],
				is_line_string_present,
				dec,
				allocator,
			) or_return
		} else {
			l.parts = decode_root_length_stream(vector_types, part_lengths[:], .Point, dec, allocator) or_return
		}
	}
	return l, nil
}
