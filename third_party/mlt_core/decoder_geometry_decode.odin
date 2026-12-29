package mln_third_party_mlt_core

import "base:intrinsics"

// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_geometry_types :: proc(
	types: Geo_Types,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	vector_types: [dynamic]Geometry_Type,
	err: Mlt_Error,
) {
	values := raw_stream_decode_ints(u32, Raw_Stream(types), dec, allocator) or_return
	defer delete(values)
	result := make([dynamic]Geometry_Type, 0, len(values), allocator)
	defer if err != nil {
		delete(result)
	}
	for v in values {
		value := try_from_int(u8(v), v <= u32(max(u8))) or_return
		append(&result, geometry_type_try_from_u8(value) or_return)
	}
	return result, nil
}

// Turn one triangle count per polygon feature into offsets, starting at `0`.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_triangle_offsets :: proc(
	lengths: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	triangle_offsets: [dynamic]u32,
	err: Mlt_Error,
) {
	alloc_size, size_overflow := intrinsics.overflow_add(len(lengths), 1)
	maybe_or_overflow(alloc_size, !size_overflow) or_return
	offsets := decoder_alloc(u32, dec, alloc_size, allocator) or_return
	append(&offsets, 0)
	total := u32(0)
	for len_ in lengths {
		sum, overflow := intrinsics.overflow_add(total, len_)
		if overflow {
			delete(offsets)
			return nil, Mlt_Error_Integer_Overflow{}
		}
		total = sum
		append(&offsets, total)
	}
	return offsets, nil
}

// Parse encoded geometry from bytes (expects varint stream count + streams).
// Reserves decoded memory against the parser's budget.
//
// Borrowed: the streams' data and `rest` are views of `input`. Returns memory
// from `allocator`; free with `raw_geometry_destroy`.
@(private)
raw_geometry_from_bytes :: proc(
	input: []u8,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	geometry: Raw_Geometry,
	err: Mlt_Error,
) {
	stream_count: u32
	rest, stream_count = parse_varint(u32, input) or_return
	if stream_count == 0 {
		return rest,
			Raw_Geometry {
				types = Geo_Types(
					Raw_Stream {
						meta = Stream_Meta {
							stream_type = Dictionary_Type.None,
							encoding = int_encoding_none(.Int),
							num_values = 0,
						},
						data = nil,
					},
				),
				index_base = .Feature,
				items = make([dynamic]Raw_Stream, allocator),
			},
			nil
	}

	meta: Raw_Stream
	rest, meta = parse_stream(rest, .Int, parser_) or_return
	items: [dynamic]Raw_Stream
	rest, items = parse_multiple_streams(rest, int(stream_count) - 1, .Int, parser_, allocator) or_return
	return rest, Raw_Geometry{types = Geo_Types(meta), index_base = .Feature, items = items}, nil
}

// Decode into `Geometry_Values`, charging `dec` before each array is allocated:
// every stream carries `num_values` in its metadata.
//
// Takes ownership of `self`. Returns memory from `allocator`; free with
// `geometry_values_destroy`.
// impl(Decode)
@(private)
raw_geometry_decode :: proc(
	self: Raw_Geometry,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	values: Geometry_Values,
	err: Mlt_Error,
) {
	self := self
	// The streams borrow the tile, so this frees only their array.
	defer raw_geometry_destroy(&self)

	vector_types := decode_geometry_types(self.types, dec, allocator) or_return
	geometry_offsets: Maybe([dynamic]u32)
	part_offsets: Maybe([dynamic]u32)
	ring_offsets: Maybe([dynamic]u32)
	vertex_offsets: Maybe([dynamic]u32)
	index_buffer: Maybe([dynamic]u32)
	triangles: Maybe([dynamic]u32)
	vertex_stream: Maybe(Raw_Stream)
	vertices: Maybe([dynamic]i32)
	// The result takes its arrays out of these locals; what they still own when
	// the proc returns is freed here.
	defer {
		delete(vector_types)
		delete_maybe_u32s(&geometry_offsets)
		delete_maybe_u32s(&part_offsets)
		delete_maybe_u32s(&ring_offsets)
		delete_maybe_u32s(&vertex_offsets)
		delete_maybe_u32s(&index_buffer)
		delete_maybe_u32s(&triangles)
		if v, ok := vertices.?; ok {
			delete(v)
		}
	}

	for stream in self.items {
		switch v in stream.meta.stream_type {
		case Stream_Type_Present:
		case Dictionary_Type:
			switch v {
			case .Vertex, .Morton:
				maybe_set_once(&vertex_stream, stream) or_return
			case .None, .Single, .Shared, .Fsst:
				return {}, Mlt_Error_Unexpected_Stream_Type(stream.meta.stream_type)
			}
		case Offset_Type:
			target: ^Maybe([dynamic]u32)
			switch v {
			case .Vertex:
				target = &vertex_offsets
			case .Index:
				target = &index_buffer
			case .String, .Key:
				return {}, Mlt_Error_Unexpected_Stream_Type(stream.meta.stream_type)
			}
			decoded := raw_stream_decode_ints(u32, stream, dec, allocator) or_return
			maybe_set_once(target, decoded, delete_u32s) or_return
		case Length_Type:
			target: ^Maybe([dynamic]u32)
			switch v {
			case .Geometries:
				target = &geometry_offsets
			case .Parts:
				target = &part_offsets
			case .Rings:
				target = &ring_offsets
			case .Triangles:
				target = &triangles
			case .Var_Binary, .Symbol, .Dictionary:
				return {}, Mlt_Error_Unexpected_Stream_Type(stream.meta.stream_type)
			}
			decoded := raw_stream_decode_ints(u32, stream, dec, allocator) or_return
			maybe_set_once(target, decoded, delete_u32s) or_return
		}
	}

	layout: Geometry_Layout = .Tessellated if index_buffer != nil else .Plain
	if layout == .Tessellated && part_offsets == nil {
		if self.index_base == .Feature {
			return {}, Mlt_Error_Not_Implemented("v1 triangles without outline topology")
		}
		for geom_type, index in vector_types {
			if !geometry_type_is_polygon(geom_type) {
				return {}, Mlt_Error_Non_Polygon_Without_Outlines{index, geom_type}
			}
		}
	}

	lengths := Levels {
		geometries = geometry_offsets,
		parts      = part_offsets,
		rings      = ring_offsets,
	}
	// `decode_topology` takes the three length arrays, and frees them on failure.
	geometry_offsets, part_offsets, ring_offsets = nil, nil, nil
	levels := decode_topology(vector_types[:], lengths, dec, allocator) or_return
	geometry_offsets, part_offsets, ring_offsets = levels.geometries, levels.parts, levels.rings
	if stream, ok := vertex_stream.?; ok {
		vertices = raw_stream_decode_ints(i32, stream, dec, allocator) or_return
	}
	triangle_offsets: Maybe([dynamic]u32)
	defer delete_maybe_u32s(&triangle_offsets)
	if triangle_lengths, ok := triangles.?; ok {
		triangle_offsets = decode_triangle_offsets(triangle_lengths[:], dec, allocator) or_return
	}

	// Expand vertex dictionary:
	// If a vertex offset stream was present,
	// - `vertices` holds only the unique dictionary entries and
	// - `vertex_offsets` holds per-vertex indices into it.
	//
	// Expand them into a single flat (x, y) or (x, y, z) sequence so that
	// `Geometry_Values` always represents fully decoded data, regardless of the
	// encoding that was used.
	stride := 2
	offsets, has_offsets := vertex_offsets.?
	dict, has_dict := vertices.?
	if has_offsets && has_dict {
		words, words_overflow := intrinsics.overflow_mul(len(offsets), stride)
		decoder_consume_items(i32, dec, max(int) if words_overflow else words) or_return
		// `i < dict_vertex_count` keeps the slice below inside `dict`.
		dict_vertex_count := len(dict) / stride
		expanded := make([dynamic]i32, 0, len(offsets) * stride, allocator)
		for idx in offsets {
			i := int(idx)
			if i >= dict_vertex_count {
				delete(expanded)
				return {}, Mlt_Error_Dict_Index_Out_Of_Bounds{idx, dict_vertex_count}
			}
			append(&expanded, ..dict[i * stride:(i + 1) * stride])
		}
		delete(dict)
		vertices = expanded
	}

	values = Geometry_Values {
		vector_types     = vector_types,
		geometry_offsets = geometry_offsets,
		part_offsets     = part_offsets,
		ring_offsets     = ring_offsets,
		index_buffer     = index_buffer,
		triangle_offsets = triangle_offsets,
		vertices         = vertices,
		layout           = layout,
	}
	// The result owns the arrays now.
	vector_types = nil
	geometry_offsets, part_offsets, ring_offsets, index_buffer, triangle_offsets, vertices =
		nil, nil, nil, nil, nil, nil
	if self.index_base == .Feature {
		if rebase_err := geometry_values_rebase_indices_to_layer(&values); rebase_err != nil {
			geometry_values_destroy(&values)
			return {}, rebase_err
		}
	}
	return values, nil
}

// For `maybe_set_once`.
@(private = "file")
delete_u32s :: proc(values: ^[dynamic]u32) {
	delete(values^)
}

// Frees the array and leaves nil.
@(private = "file")
delete_maybe_u32s :: proc(values: ^Maybe([dynamic]u32)) {
	if v, ok := values.?; ok {
		delete(v)
	}
	values^ = nil
}
