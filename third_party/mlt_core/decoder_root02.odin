package mln_third_party_mlt_core

// Parser for tag `0x02` (v2) layer bodies.
//
// Produces the same in-memory representation as the v1 parser - a lazy `Layer01` over raw
// column containers - by synthesizing per-stream metadata (stream role, value count) from the
// envelope context instead of reading it from the wire. All downstream decoding is shared
// with v1.
//
// A v2 layer body is laid out as:
//
// ```text
// [varint name_len] [name bytes]
// [u8 layer_header]                 m-value flag | uniform geometry type | extent code,
//                                   see Layer_Header02
// [varint feature_count]
// [u8 layer_layout]                 shared presence count | geometry layout, see Layer_Layout
// [shared presence bitfields]       ceil(feature_count/8) raw bytes each,
//                                   one per shared presence count
// -- geometry section
// [types stream]                    count = feature_count, only when the header byte
//                                   names no uniform geometry type
// [length streams per layout]       explicit counts
// [vertex stream]                   explicit count
// -- counted columns
// [varint column_count]             ids + scalars only (geometry excluded), or when
//                                   the header byte says an m-value section follows,
//                                   a Morton code with column_count on the even bits
//                                   and the non-zero m_value_count on the odd bits
// per column:
//   [u8 column_type]                presence nibble | data type nibble,
//                                   see Column_Type02
//   [varint name_len] [name]        only when the data type is not an id
//   [presence bitfield]             ceil(feature_count/8) raw bytes, only when
//                                   the column carries its own; a shared
//                                   nibble reads one of the layer's instead
//   [data stream]                   count = feature_count or presence popcount
// -- m-value section, only when the header byte says so
// per m-value column:
//   [u8 column_type]                as for a counted column, but never an id
//                                   nor a shared dictionary
//   [u8 scope]                      only in a Meshes layer: 0 vertex, 1 triangle
//   [varint name_len] [name]
//   [presence bitfield]             as for a counted column, over features
//   [data stream]                   one value per vertex (or triangle, in decoded
//                                   order) of every present feature, counted in
//                                   its own header
// ```

import "core:strings"

// Check that the header byte and the layout byte agree: m-values need a layout with vertex
// counts, a uniform type needs a layout with its topology, and the uniform type `.Mesh` goes
// with the `.Meshes` layout and nothing else.
@(private)
check_header_layout :: proc(header: Layer_Header02, geometry: Geo_Layout) -> Mlt_Error {
	if header.m_values && !geo_layout_allows_m_values(geometry) {
		return Mlt_Error_M_Values_Need_Vertex_Counts(geo_layout_names[geometry])
	}
	type, uniform := header.uniform_type.?
	mesh_type := uniform && geometry_type_is_mesh(type)
	if mesh_type != (geometry == .Meshes) {
		return Mlt_Error_Mesh_Layout_Mismatch{type = header.uniform_type, layout = geo_layout_names[geometry]}
	}
	if !uniform || mesh_type || geometry == .Tess_Polygons {
		return nil
	}
	missing: bool
	if geometry_type_is_multi(type) {
		missing = !geo_layout_has_geo_lengths(geometry)
	} else if geometry_type_is_polygon(type) {
		missing = !geo_layout_has_ring_lengths(geometry)
	} else if geometry_type_is_linestring(type) {
		missing = !geo_layout_has_part_lengths(geometry)
	}
	if missing {
		return Mlt_Error_Uniform_Type_Outside_Layout{type = type, layout = geo_layout_names[geometry]}
	}
	return nil
}

// Check that a geometry section's vertex stream matches its layout: a dictionary holds Morton
// codes, any other layout predicted vertices, and a `.Meshes` layer `(x, y, z)` ones.
@(private)
check_vertex_layout :: proc(layout: Geo_Layout, meta: Stream_Meta) -> Mlt_Error {
	vertex, is_vertex := meta.encoding.logical.(Vertex_Logical)
	morton, predicted, xyz: bool
	if is_vertex {
		#partial switch _ in vertex {
		case Morton:
			morton = true
		case Vertex_Logical_Predicted:
			predicted = true
		case Vertex_Logical_Predicted_Xyz:
			xyz = true
		}
	}
	if layout == .Meshes && !xyz {
		return Mlt_Error_Mesh_Without_Z{}
	}
	if geo_layout_is_dict(layout) {
		if !morton {
			return Mlt_Error_Vertex_Dictionary_Not_Morton(geo_layout_names[layout])
		}
		return nil
	}
	if !predicted && !xyz {
		return Mlt_Error_Vertices_Not_Predicted(geo_layout_names[layout])
	}
	return nil
}

// Parse the body of a v2 layer (the bytes after the `tag = 2` byte), reserving decoded
// memory against the parser's budget.
//
// The layer borrows `input`: valid until the tile bytes are freed. Returns memory from
// `allocator`; free it with `layer01_destroy`.
@(private)
layer02_from_bytes :: proc(
	input: []u8,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	layer: Layer02,
	err: Mlt_Error,
) {
	l := &layer.layer
	l.bytes = layer_bytes_of_body(len(input))
	l.properties = make([dynamic]Property, allocator)
	l.geometry = Lazy_Parsed_Parsing_Failed{}
	defer if err != nil {
		layer01_destroy(l)
	}

	rest := input
	rest, l.name = parse_string(rest) or_return
	if len(l.name) == 0 {
		return layer, Mlt_Error_Missing_Layer_Name{}
	}
	header_byte, layout_byte: u8
	rest, header_byte = parse_u8(rest) or_return
	header := layer_header02_parse(header_byte)
	l.extent = extent_make(header.extent) or_return
	cols: Layer_Cols
	rest, cols.feature_count = parse_varint(u32, rest) or_return
	if cols.feature_count > u32(max(i32)) {
		return layer, Mlt_Error_Feature_Count_Above_I32_Max(cols.feature_count)
	}
	rest, layout_byte = parse_u8(rest) or_return
	layout := layer_layout_parse(layout_byte) or_return
	check_header_layout(header, layout.geometry) or_return

	rest = parse_shared_presence(rest, layout, &cols, parser_) or_return

	before := len(rest)
	geometry: Raw_Geometry
	rest, geometry = parse_geometry(
		rest,
		header.uniform_type,
		layout.geometry,
		cols.feature_count,
		parser_,
		allocator,
	) or_return
	l.geometry = geometry
	layer_bytes_add_geometry(&l.bytes, before - len(rest)) or_return

	column_count, m_value_count: u32
	rest, column_count, m_value_count = parse_column_counts(rest, header.m_values) or_return
	// Each column requires at least 1 byte (column type).
	if len(rest) < int(column_count) {
		return layer, Mlt_Error_Buffer_Underflow{column_count, len(rest)}
	}
	reserve(&l.properties, int(column_count))

	// A layer has one namespace of column names, so every name is kept with the kind that holds it.
	names: map[string]Column_Role
	names.allocator = context.temp_allocator

	for _ in 0 ..< column_count {
		before = len(rest)
		type_byte: u8
		rest, type_byte = parse_u8(rest) or_return
		if type_byte & DATA_TYPE_MASK == SHARED_DICT02 {
			kind := shared_dict_kind_parse(type_byte) or_return
			dict: Raw_Shared_Dict
			rest, dict = parse_shared_dict02(rest, kind, &cols, parser_, allocator) or_return
			append(&l.properties, Property(Raw_Property(dict)))
			for child in dict.children {
				// A long column name repeats in every child, so a full name is charged before
				// it is built.
				size := len(dict.name) + len(child.name)
				parser_reserve(parser_, maybe_or_overflow(u32(size), size <= int(max(u32))) or_return) or_return
				full := strings.concatenate({dict.name, child.name}, context.temp_allocator)
				take_column_name(&names, full, .Property) or_return
			}
			layer_bytes_add_properties(&l.bytes, before - len(rest)) or_return
			continue
		}
		type := column_type02_parse(type_byte, cols.shared_count) or_return
		name: string
		presence: Raw_Presence
		count: u32
		rest, name, presence, count = parse_column_header(rest, type, &cols, parser_) or_return
		switch {
		case data_type02_is_id(type.data):
			data: Raw_Stream
			rest, data = parse_stream02(rest, stream_ctx02_property(type.data), count, parser_) or_return
			value: Raw_Id_Value = Raw_Id_Value_Id32(data)
			if type.data == .Long_Id {
				value = Raw_Id_Value_Id64(data)
			}
			maybe_set_once(&l.id, Id(Raw_Id{presence = presence, value = value})) or_return
			layer_bytes_add_ids(&l.bytes, before - len(rest)) or_return
		case data_type02_is_interior(type.data):
			take_column_name(&names, name, .Nested) or_return
			rest = parse_nested(rest, name, type.data, count, parser_) or_return
			layer_bytes_add_properties(&l.bytes, before - len(rest)) or_return
		case:
			take_column_name(&names, name, .Property) or_return
			property: Raw_Property
			rest, property = parse_column_values(rest, type.data, name, presence, count, parser_) or_return
			append(&l.properties, Property(property))
			layer_bytes_add_properties(&l.bytes, before - len(rest)) or_return
		}
	}

	if header.m_values {
		before = len(rest)
		rest = parse_m_values(rest, m_value_count, layout.geometry == .Meshes, &cols, &names, parser_) or_return
		layer_bytes_add_properties(&l.bytes, before - len(rest)) or_return
	}

	if len(rest) != 0 {
		return layer, Mlt_Error_Trailing_Layer_Data(len(rest))
	}
	return layer, nil
}

// Add a column's name, rejecting one that another column of this layer already holds.
@(private = "file")
take_column_name :: proc(names: ^map[string]Column_Role, name: string, role: Column_Role) -> Mlt_Error {
	if taken_by, taken := names[name]; taken {
		return Mlt_Error_Duplicate_Column_Name{name = name, role = role, taken_by = taken_by}
	}
	names[name] = role
	return nil
}

// Parse a column's name and presence, the two fields every column of values starts with, and
// count its values: one per feature, or per present one.
//
// Borrowed: `name`, `presence` and `rest` are views of `input`, but for a shared bitfield.
@(private = "file")
parse_column_header :: proc(
	input: []u8,
	type: Column_Type02,
	cols: ^Layer_Cols,
	parser_: ^Parser,
) -> (
	rest: []u8,
	name: string,
	presence: Raw_Presence,
	count: u32,
	err: Mlt_Error,
) {
	rest = input
	if !data_type02_is_id(type.data) {
		rest, name = parse_string(rest) or_return
	}
	rest, presence, count = layer_cols_presence(cols, type, rest, parser_) or_return
	return rest, name, presence, count, nil
}

// Parse the data streams of a column of values, of which a counted column and an m-value
// column hold exactly the same set. `type` is neither an id nor an interior node.
//
// They differ only in `count`: a counted column's leading stream takes its count from the
// envelope, an m-value column's has to write one.
//
// The property borrows `input`, as does `rest`.
@(private)
parse_column_values :: proc(
	input: []u8,
	type: Data_Type02,
	name: string,
	presence: Raw_Presence,
	count: Count02,
	parser_: ^Parser,
) -> (
	rest: []u8,
	property: Raw_Property,
	err: Mlt_Error,
) {
	// A column nothing implies a count for is unreadable unless its leading stream
	// carries one, which is checked here, where the column can be named for it.
	if count == nil {
		_, enc_byte := parse_u8(input) or_return
		if enc_byte & HAS_EXPLICIT_COUNT == 0 {
			return nil, {}, Mlt_Error_M_Value_Implicit_Count{name = name, byte = enc_byte}
		}
	}
	if type == .Str {
		strings_: Raw_Strings
		rest, strings_ = parse_strings02(input, name, presence, count, parser_) or_return
		return rest, strings_, nil
	}
	data: Raw_Stream
	rest, data = parse_stream02(input, stream_ctx02_property(type), count, parser_) or_return
	scalar := Raw_Scalar {
		name     = name,
		presence = presence,
		data     = data,
	}
	#partial switch type {
	case .Bool:
		property = Raw_Property_Bool(scalar)
	case .I8:
		property = Raw_Property_I8(scalar)
	case .U8:
		property = Raw_Property_U8(scalar)
	case .I32:
		property = Raw_Property_I32(scalar)
	case .U32:
		property = Raw_Property_U32(scalar)
	case .I64:
		property = Raw_Property_I64(scalar)
	case .U64:
		property = Raw_Property_U64(scalar)
	case .F32:
		property = Raw_Property_F32(raw_floats_single(name, presence, data))
	case .F64:
		property = Raw_Property_F64(raw_floats_single(name, presence, data))
	}
	return rest, property, nil
}

// Parse the m-value section: the vertex- or triangle-scoped columns that end a layer body.
// They are checked and budgeted, not kept.
//
// Each reads the streams a counted column of its data type reads, over the layer's vertex or
// triangle sequence rather than its features. In a Meshes layer a scope byte follows each
// type byte; in any other layer there is none and every column is vertex-scoped.
//
// Borrowed: `rest` is a view of `input`.
@(private = "file")
parse_m_values :: proc(
	input: []u8,
	count: u32,
	meshes: bool,
	cols: ^Layer_Cols,
	names: ^map[string]Column_Role,
	parser_: ^Parser,
) -> (
	rest: []u8,
	err: Mlt_Error,
) {
	rest = input
	// Each column requires at least 1 byte (column type).
	if len(rest) < int(count) {
		return nil, Mlt_Error_Buffer_Underflow{count, len(rest)}
	}
	parser_reserve(parser_, count) or_return
	for _ in 0 ..< count {
		type_byte: u8
		rest, type_byte = parse_u8(rest) or_return
		type := column_type02_parse(type_byte, cols.shared_count) or_return
		// An id belongs to a feature rather than a vertex, and the section holds no nested column.
		if data_type02_is_id(type.data) || data_type02_is_interior(type.data) {
			return nil, Mlt_Error_Parsing_Column_Type(type_byte)
		}
		if meshes {
			scope_byte: u8
			rest, scope_byte = parse_u8(rest) or_return
			m_value_scope_from_byte(scope_byte) or_return
		}
		name: string
		presence: Raw_Presence
		rest, name, presence, _ = parse_column_header(rest, type, cols, parser_) or_return
		take_column_name(names, name, .M_Value) or_return
		rest, _ = parse_column_values(rest, type.data, name, presence, nil, parser_) or_return
	}
	return rest, nil
}

// Parse a shared-dictionary column: its corpus, then the children that index into it.
//
// Each child carries its own presence nibble and offsets stream.
//
// The column borrows `input`, as does `rest`. Returns memory from `allocator` (the children
// array); free it with `delete`.
@(private = "file")
parse_shared_dict02 :: proc(
	input: []u8,
	kind: Shared_Dict_Kind,
	cols: ^Layer_Cols,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	dict: Raw_Shared_Dict,
	err: Mlt_Error,
) {
	rest, dict.name = parse_string(input) or_return
	child_count: u32
	rest, child_count = parse_varint(u32, rest) or_return
	// Each child requires at least 1 byte (column type).
	if len(rest) < int(child_count) {
		return nil, {}, Mlt_Error_Buffer_Underflow{child_count, len(rest)}
	}
	parser_reserve(parser_, child_count) or_return

	// A shared dictionary's entry count is nothing the envelope implies, so each of its corpus
	// streams carries its own. They mirror a lone string column's dictionary tail, so the blob
	// that ends them is what names front coding here too.
	lengths: Raw_Stream
	rest, lengths = parse_stream02(rest, stream_ctx02_ints(Length_Type.Dictionary), nil, parser_) or_return
	switch kind {
	case .Plain:
		dict.dict = blob_layout(rest) or_return
		data: Raw_Stream
		rest, data = parse_stream02(rest, stream_ctx02_blob(.Shared), nil, parser_) or_return
		dict.encoding = raw_plain_data_make(lengths, data) or_return
	case .Fsst:
		symbol_lengths, symbols, corpus: Raw_Stream
		rest, symbol_lengths = parse_stream02(rest, stream_ctx02_ints(Length_Type.Symbol), nil, parser_) or_return
		rest, symbols = parse_stream02(rest, stream_ctx02_blob(.Fsst), nil, parser_) or_return
		dict.dict = blob_layout(rest) or_return
		rest, corpus = parse_stream02(rest, stream_ctx02_blob(.Shared), nil, parser_) or_return
		dict.encoding = raw_fsst_data_make(symbol_lengths, symbols, lengths, corpus) or_return
	}

	dict.children = make([dynamic]Raw_Shared_Dict_Item, 0, int(child_count), allocator)
	defer if err != nil {
		delete(dict.children)
		dict = {}
	}
	for _ in 0 ..< child_count {
		child: Raw_Shared_Dict_Item
		child_byte: u8
		rest, child_byte = parse_u8(rest) or_return
		type := column_type02_parse(child_byte, cols.shared_count) or_return
		if type.data != .Str {
			return nil, dict, Mlt_Error_Parsing_Column_Type(child_byte)
		}
		count: u32
		rest, child.name, child.presence, count = parse_column_header(rest, type, cols, parser_) or_return
		rest, child.data = parse_stream02(rest, stream_ctx02_str_data(.Dict), count, parser_) or_return
		append(&dict.children, child)
	}
	return rest, dict, nil
}

// Read how a dictionary blob lays its entries out, from the encoding byte its stream begins with.
@(private = "file")
blob_layout :: proc(input: []u8) -> (layout: Dict_Layout, err: Mlt_Error) {
	_, enc_byte := parse_u8(input) or_return
	return dict_layout_from_bits(enc_byte), nil
}

// Parse a string column, whose leading stream's extension bits name the layout the rest follow.
//
// `count` is the leading stream's; the others run over the values it counted, or write a
// count of their own. The column borrows `input`, as does `rest`.
@(private)
parse_strings02 :: proc(
	input: []u8,
	name: string,
	presence: Raw_Presence,
	count: Count02,
	parser_: ^Parser,
) -> (
	rest: []u8,
	strings_: Raw_Strings,
	err: Mlt_Error,
) {
	// The layout is in the leading stream's encoding byte, which its own context is needed to read.
	_, enc_byte := parse_u8(input) or_return
	layout := str_layout_from_bits(enc_byte)
	leading: Raw_Stream
	rest, leading = parse_stream02(input, stream_ctx02_str_data(layout), count, parser_) or_return
	implied := leading.meta.num_values

	lengths := leading
	if layout == .Dict || layout == .Fsst_Dict {
		rest, lengths = parse_stream02(rest, stream_ctx02_ints(Length_Type.Dictionary), implied, parser_) or_return
	}
	symbol_lengths, symbols: Raw_Stream
	if layout == .Fsst || layout == .Fsst_Dict {
		rest, symbol_lengths = parse_stream02(rest, stream_ctx02_ints(Length_Type.Symbol), implied, parser_) or_return
		rest, symbols = parse_stream02(rest, stream_ctx02_blob(.Fsst), implied, parser_) or_return
	}
	blob := Dict_Layout.Plain
	if layout != .Fsst {
		blob = blob_layout(rest) or_return
	}
	data: Raw_Stream
	rest, data = parse_stream02(
		rest,
		stream_ctx02_blob(.None if layout == .Plain else .Single),
		implied,
		parser_,
	) or_return

	encoding: Raw_Strings_Encoding
	switch layout {
	case .Plain:
		encoding = Raw_Strings_Encoding_Plain {
			plain_data = raw_plain_data_make(lengths, data) or_return,
			blob       = blob,
		}
	case .Dict:
		encoding = raw_strings_encoding_dictionary(
			raw_plain_data_make(lengths, data) or_return,
			leading,
			blob,
		) or_return
	case .Fsst:
		encoding = raw_fsst_data_make(symbol_lengths, symbols, lengths, data) or_return
	case .Fsst_Dict:
		fsst := raw_fsst_data_make(symbol_lengths, symbols, lengths, data) or_return
		encoding = raw_strings_encoding_fsst_dictionary(fsst, leading, blob) or_return
	}
	return rest, {name = name, presence = presence, encoding = encoding}, nil
}

// What every column of a layer reads its presence bitfield and value counts against.
@(private = "file")
Layer_Cols :: struct {
	// The layer's shared presence bitfields, which columns point into by index, and how many
	// bits of each are set. Borrowed: valid until the tile bytes are freed.
	shared:        [MAX_SHARED_PRESENCE]Raw_Presence_Bits,
	shared_ones:   [MAX_SHARED_PRESENCE]u32,
	shared_count:  int,
	feature_count: u32,
}

// Resolve a column's presence nibble into the bits that describe its nulls, consuming the
// column's own bitfield only when it has one, and count its values.
//
// `type` is from `column_type02_parse` with this layer's shared count.
// Borrowed: `rest` is a view of `input`.
@(private = "file")
layer_cols_presence :: proc(
	self: ^Layer_Cols,
	type: Column_Type02,
	input: []u8,
	parser_: ^Parser,
) -> (
	rest: []u8,
	presence: Raw_Presence,
	count: u32,
	err: Mlt_Error,
) {
	switch from in type.presence {
	case Presence02_All_Present:
		return input, Raw_Presence_All_Present{}, self.feature_count, nil
	case Presence_Coding:
		bits: Raw_Presence_Bits
		rest, bits, count = parse_presence_bits(input, self.feature_count, from, parser_) or_return
		return rest, bits, count, nil
	case Presence02_Shared:
		return input, self.shared[from], self.shared_ones[from], nil
	}
	return
}

// Split one presence bitfield of `count` bits off the input and count the bits it sets.
//
// Building the bits of a byte-RLE one is reserved on the parser.
// Borrowed: `bits_` and `rest` are views of `input`.
@(private = "file")
parse_presence_bits :: proc(
	input: []u8,
	count: u32,
	coding: Presence_Coding,
	parser_: ^Parser,
) -> (
	rest: []u8,
	bits_: Raw_Presence_Bits,
	ones: u32,
	err: Mlt_Error,
) {
	payload: []u8
	presence_coding_reserve(input, count, coding, &parser_.budget) or_return
	rest, payload = presence_coding_split(input, count, coding) or_return
	ones = presence_coding_popcount(payload, count, coding) or_return
	return rest, {payload = payload, count = count, coding = coding}, ones, nil
}

// Parse the layer's shared presence bitfields into `cols`: back-to-back bitfields, each
// headed by the byte naming its coding when the layout says so.
//
// Borrowed: the bitfields and `rest` are views of `input`.
@(private = "file")
parse_shared_presence :: proc(
	input: []u8,
	layout: Layer_Layout,
	cols: ^Layer_Cols,
	parser_: ^Parser,
) -> (
	rest: []u8,
	err: Mlt_Error,
) {
	rest = input
	for i in 0 ..< layout.shared_presence {
		coding := Presence_Coding.Bitmap
		if layout.shared_coded {
			value: u8
			rest, value = parse_u8(rest) or_return
			known: bool
			coding, known = shared_coding(value)
			if !known {
				return nil, Mlt_Error_Presence_Coding_Byte(value)
			}
		}
		rest, cols.shared[i], cols.shared_ones[i] = parse_presence_bits(
			rest,
			cols.feature_count,
			coding,
			parser_,
		) or_return
	}
	cols.shared_count = layout.shared_presence
	return rest, nil
}

// Parse the geometry section: the streams the layer layout declares, in its fixed order.
//
// Stream roles are assigned by position, as the `stream_type` bytes of v1 would name them,
// so decoding the `Raw_Geometry` is shared.
//
// Borrowed: the streams and `rest` are views of `input`. Returns memory from `allocator`;
// free it with `raw_geometry_destroy`.
@(private = "file")
parse_geometry :: proc(
	input: []u8,
	uniform_type: Maybe(Geometry_Type),
	layout: Geo_Layout,
	feature_count: u32,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	geometry: Raw_Geometry,
	err: Mlt_Error,
) {
	rest = input
	// A uniform layer writes no types stream: the header byte holds the one type.
	types: Geo_Types
	if geometry_type, uniform := uniform_type.?; uniform {
		types = Geo_Types_Uniform {
			geometry_type = geometry_type,
			feature_count = feature_count,
		}
	} else {
		stream: Raw_Stream
		rest, stream = parse_stream02(
			rest,
			stream_ctx02_ints(Length_Type.Var_Binary),
			feature_count,
			parser_,
		) or_return
		types = stream
	}

	contexts: [dynamic; 8]Stream_Ctx02
	if geo_layout_has_geo_lengths(layout) {
		append(&contexts, stream_ctx02_ints(Length_Type.Geometries))
	}
	if geo_layout_has_part_lengths(layout) {
		append(&contexts, stream_ctx02_ints(Length_Type.Parts))
	}
	if geo_layout_has_ring_lengths(layout) {
		append(&contexts, stream_ctx02_ints(Length_Type.Rings))
	}
	if geo_layout_is_tess(layout) {
		append(&contexts, stream_ctx02_ints(Length_Type.Triangles))
		append(&contexts, stream_ctx02_ints(Offset_Type.Tree_Symbols))
		append(&contexts, stream_ctx02_ints(Offset_Type.Tree_Cycles))
	}
	// The whole vertex sequence, or a dictionary of the distinct ones.
	append(&contexts, STREAM_CTX02_VERTICES)
	if geo_layout_is_dict(layout) {
		append(&contexts, stream_ctx02_ints(Offset_Type.Vertex))
	}

	items := make([dynamic]Raw_Stream, 0, len(contexts), allocator)
	defer if err != nil {
		delete(items)
	}
	for ctx in contexts {
		stream: Raw_Stream
		// Every stream is read against the feature count, though in practice each writes its own.
		rest, stream = parse_stream02(rest, ctx, feature_count, parser_) or_return
		if ctx.family == .Vertex {
			check_vertex_layout(layout, stream.meta) or_return
		}
		append(&items, stream)
	}
	return rest, {types = types, index_base = .Layer, items = items}, nil
}
