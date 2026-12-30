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
	stream: Raw_Stream
	switch from in types {
	case Geo_Types_Uniform:
		vector_types = decoder_alloc(Geometry_Type, dec, int(from.feature_count), allocator) or_return
		for _ in 0 ..< from.feature_count {
			append(&vector_types, from.geometry_type)
		}
		return vector_types, nil
	case Raw_Stream:
		stream = from
	}
	values := raw_stream_decode_ints(u32, stream, dec, allocator) or_return
	defer delete(values)
	result := make([dynamic]Geometry_Type, 0, len(values), allocator)
	defer if err != nil {
		delete(result)
	}
	for v, index in values {
		value := try_from_int(u8(v), v <= u32(max(u8))) or_return
		geometry_type := geometry_type_try_from_u8(value) or_return
		if geometry_type_is_mesh(geometry_type) {
			return nil, Mlt_Error_Mesh_In_Types_Stream(index)
		}
		append(&result, geometry_type)
	}
	return result, nil
}

// Turn the triangle lengths into one triangle run per feature, starting at `0`.
//
// Each polygon or mesh feature takes the next length, and any other feature an empty run,
// so a layer whose lengths do not match those features is rejected.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_triangle_offsets :: proc(
	types: []Geometry_Type,
	lengths: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	triangle_offsets: [dynamic]u32,
	err: Mlt_Error,
) {
	alloc_size, size_overflow := intrinsics.overflow_add(len(types), 1)
	maybe_or_overflow(alloc_size, !size_overflow) or_return
	offsets := decoder_alloc(u32, dec, alloc_size, allocator) or_return
	defer if err != nil {
		delete(offsets)
	}
	append(&offsets, 0)
	total := u32(0)
	used := 0
	for geometry_type in types {
		if geometry_type_is_polygon(geometry_type) || geometry_type_is_mesh(geometry_type) {
			if used < len(lengths) {
				sum, overflow := intrinsics.overflow_add(total, lengths[used])
				if overflow {
					return nil, Mlt_Error_Integer_Overflow{}
				}
				total = sum
			}
			used += 1
		}
		append(&offsets, total)
	}
	if used != len(lengths) {
		return nil, Mlt_Error_Triangle_Length_Count{lengths = len(lengths), features = used}
	}
	return offsets, nil
}

// Check a `.Meshes` section: one run of `(x, y, z)` vertices per feature, which ends as `runs`
// says, and triangles that name only vertices of their own feature's run.
@(private = "file")
check_meshes :: proc(runs, triangle_offsets, indices: []u32, vertices: []i32) -> Mlt_Error {
	zero := [1]u32{0}
	runs, triangle_offsets := runs, triangle_offsets
	if len(runs) == 0 {
		runs = zero[:]
	}
	if len(triangle_offsets) == 0 {
		triangle_offsets = zero[:]
	}
	expected, actual := int(runs[len(runs) - 1]), len(vertices) / 3
	if expected != actual {
		return Mlt_Error_Mesh_Vertex_Count_Mismatch{expected = expected, actual = actual}
	}
	if len(triangle_offsets) != len(runs) {
		return Mlt_Error_Malformed_Triangles("a Meshes layer needs one triangle length per feature")
	}
	for feature in 0 ..< len(runs) - 1 {
		start, end := int(runs[feature]), int(runs[feature + 1])
		from, to := int(triangle_offsets[feature]) * 3, int(triangle_offsets[feature + 1]) * 3
		if from > to || to > len(indices) {
			return Mlt_Error_Malformed_Triangles("triangle lengths do not sum to the symbol count")
		}
		for vertex in indices[from:to] {
			if int(vertex) < start || int(vertex) >= end {
				return Mlt_Error_Mesh_Triangle_Outside_Run {
					feature = feature,
					vertex = vertex,
					start = start,
					end = end,
				}
			}
		}
	}
	return nil
}

// Decode the vertex stream once the topology `levels` is known, since predicted vertices are
// guessed over its runs. `dictionary` says that vertex offsets name its vertices.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_vertex_stream :: proc(
	stream: Raw_Stream,
	types: []Geometry_Type,
	levels: Levels,
	dictionary: bool,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	vertices: [dynamic]i32,
	err: Mlt_Error,
) {
	when FEATURE_UNSTABLE_V2 {
		logical, _ := stream.meta.encoding.logical.(Vertex_Logical)
		_, pairs := logical.(Vertex_Logical_Predicted)
		_, triples := logical.(Vertex_Logical_Predicted_Xyz)
		if pairs || triples {
			if dictionary {
				return nil, Mlt_Error_Unsupported_Logical_Encoding{stream.meta.encoding.logical, "a vertex dictionary"}
			}
			runs := vertex_runs(types, levels, dec, allocator) or_return
			defer delete(runs)
			points: [dynamic]u32
			defer delete(points)
			header := predicted_header(stream.data) or_return
			if header.run_aligned {
				points = point_features(types, levels, dec, allocator) or_return
			}
			count := stream.meta.num_values
			if triples {
				return predicted_decode(3, stream.data, runs[:], points[:], count, dec, allocator)
			}
			return predicted_decode(2, stream.data, runs[:], points[:], count, dec, allocator)
		}
	}
	return raw_stream_decode_ints(i32, stream, dec, allocator)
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
	z_axis: Maybe(Z_Axis)
	tree_symbols: Maybe([dynamic]u32)
	tree_cycles: Maybe([dynamic]u32)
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
		delete_maybe_u32s(&tree_symbols)
		delete_maybe_u32s(&tree_cycles)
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
				if logical, is_vertex := stream.meta.encoding.logical.(Vertex_Logical); is_vertex {
					if axis, has_z := logical.(Vertex_Logical_Predicted_Xyz); has_z {
						z_axis = Z_Axis(axis)
					}
				}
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
			case .Tree_Symbols:
				target = &tree_symbols
			case .Tree_Cycles:
				target = &tree_cycles
			case .String, .Key:
				return {}, Mlt_Error_Unexpected_Stream_Type(stream.meta.stream_type)
			}
			if (v == .Tree_Symbols || v == .Tree_Cycles) && self.index_base != .Layer {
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
			case .Var_Binary, .Symbol, .Dictionary, .Nested:
				return {}, Mlt_Error_Unexpected_Stream_Type(stream.meta.stream_type)
			}
			decoded := raw_stream_decode_ints(u32, stream, dec, allocator) or_return
			maybe_set_once(target, decoded, delete_u32s) or_return
		}
	}

	if stream, ok := vertex_stream.?; ok && vertex_offsets == nil {
		if data, is_data := stream.meta.stream_type.(Dictionary_Type); is_data && data == .Morton {
			return {}, Mlt_Error_Morton_Dictionary_Without_Offsets{}
		}
	}
	uniform, _ := self.types.(Geo_Types_Uniform)
	meshes := geometry_type_is_mesh(uniform.geometry_type)
	if meshes {
		if z_axis == nil {
			return {}, Mlt_Error_Mesh_Without_Z{}
		}
		if count := len(geometry_offsets.? or_else nil); count != len(vector_types) {
			return {}, Mlt_Error_Mesh_Geo_Length_Count{expected = len(vector_types), actual = count}
		}
	}
	if (tree_symbols == nil) != (tree_cycles == nil) {
		return {}, Mlt_Error_Malformed_Triangles("tree symbols and cycles come as a pair")
	}
	if symbols, ok := tree_symbols.?; ok {
		cycles := tree_cycles.? or_else nil
		decoded := decode_trees(symbols[:], cycles[:], dec, allocator) or_return
		maybe_set_once(&index_buffer, decoded, delete_u32s) or_return
	}
	lengths := Levels {
		geometries = geometry_offsets,
		parts      = part_offsets,
		rings      = ring_offsets,
	}
	if self.index_base == .Feature {
		levels_check_reached(lengths, vector_types[:]) or_return
	}
	if (triangles == nil) != (index_buffer == nil) {
		return {}, Mlt_Error_Unpaired_Triangle_Streams{}
	}
	layout: Geometry_Layout = .Tessellated if index_buffer != nil else .Plain
	if meshes {
		layout = .Meshes
	}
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

	// `decode_topology` takes the three length arrays, and frees them on failure.
	geometry_offsets, part_offsets, ring_offsets = nil, nil, nil
	levels := decode_topology(vector_types[:], lengths, dec, allocator) or_return
	geometry_offsets, part_offsets, ring_offsets = levels.geometries, levels.parts, levels.rings
	if stream, ok := vertex_stream.?; ok {
		vertices = decode_vertex_stream(
			stream,
			vector_types[:],
			levels,
			vertex_offsets != nil,
			dec,
			allocator,
		) or_return
	}
	triangle_offsets: Maybe([dynamic]u32)
	defer delete_maybe_u32s(&triangle_offsets)
	if triangle_lengths, ok := triangles.?; ok {
		triangle_offsets = decode_triangle_offsets(vector_types[:], triangle_lengths[:], dec, allocator) or_return
	}
	if indices, ok := index_buffer.?; ok && self.index_base == .Feature {
		if runs, has_runs := triangle_offsets.?; has_runs {
			count := runs[len(runs) - 1]
			if u64(count) * 3 != u64(len(indices)) {
				return {}, Mlt_Error_Triangle_Index_Count{triangles = count, indices = len(indices)}
			}
		}
	}

	stride := 3 if z_axis != nil else 2
	if cycles, ok := tree_cycles.?; ok {
		total := u32(0)
		if runs, has_runs := triangle_offsets.?; has_runs {
			total = runs[len(runs) - 1]
		}
		if int(total) != len(index_buffer.? or_else nil) / 3 {
			return {}, Mlt_Error_Malformed_Triangles("triangle lengths do not sum to the symbol count")
		}
		count := len(vertices.? or_else nil) / stride
		for vertex in cycles {
			if int(vertex) >= count {
				return {}, Mlt_Error_Tree_Vertex_Out_Of_Bounds{vertex = vertex, count = count}
			}
		}
	}
	if meshes {
		runs := geometry_offsets.? or_else nil
		triangle_runs := triangle_offsets.? or_else nil
		indices := index_buffer.? or_else nil
		xyz := vertices.? or_else nil
		check_meshes(runs[:], triangle_runs[:], indices[:], xyz[:]) or_return
	}

	// Expand vertex dictionary:
	// If a vertex offset stream was present,
	// - `vertices` holds only the unique dictionary entries and
	// - `vertex_offsets` holds per-vertex indices into it.
	//
	// Expand them into a single flat (x, y) or (x, y, z) sequence so that
	// `Geometry_Values` always represents fully decoded data, regardless of the
	// encoding that was used.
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

	vertex_count := len(vertices.? or_else nil) / stride
	deepest := ring_offsets
	if deepest == nil {
		deepest = part_offsets
	}
	if deepest == nil {
		deepest = geometry_offsets
	}
	if level, ok := deepest.?; ok {
		if len(level) != 0 && int(level[len(level) - 1]) != vertex_count {
			return {}, Mlt_Error_Offsets_Past_Vertices{end = int(level[len(level) - 1]), count = vertex_count}
		}
	} else if triangle_offsets == nil && vertex_count != len(vector_types) {
		return {}, Mlt_Error_Point_Vertex_Count{features = len(vector_types), count = vertex_count}
	}

	values = Geometry_Values {
		vector_types     = vector_types,
		geometry_offsets = geometry_offsets,
		part_offsets     = part_offsets,
		ring_offsets     = ring_offsets,
		index_buffer     = index_buffer,
		triangle_offsets = triangle_offsets,
		vertices         = vertices,
		z_axis           = z_axis,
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
