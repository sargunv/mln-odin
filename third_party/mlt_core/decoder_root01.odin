package mln_third_party_mlt_core

// Parser for tag `0x01` (v1) layer bodies.

import "base:intrinsics"
import "core:strings"

import "mln:support"

// Parse the body of a v1 layer, reserving decoded memory against the parser's
// budget.
//
// The layer borrows `input`: valid until the tile bytes are freed. Returns
// memory from `allocator`; free it with `layer01_destroy`.
@(private)
layer01_from_bytes :: proc(
	input: []u8,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	layer: Layer01,
	err: Mlt_Error,
) {
	bytes := layer_bytes_of_body(len(input))
	rest := input
	layer_name: string
	rest, layer_name = parse_string(rest) or_return
	if len(layer_name) == 0 {
		return {}, Mlt_Error_Missing_Layer_Name{}
	}
	extent_value: u32
	rest, extent_value = parse_varint(u32, rest) or_return
	extent := extent_make(extent_value) or_return
	column_count: u32
	rest, column_count = parse_varint(u32, rest) or_return

	// Each column requires at least 1 byte (column type)
	if len(rest) < int(column_count) {
		return {}, Mlt_Error_Buffer_Underflow{column_count, len(rest)}
	}

	col_info: [dynamic]Column
	prop_count: u32
	rest, col_info, prop_count = parse_columns_meta(rest, column_count, parser_, allocator) or_return
	defer {
		support.destroy_list(&col_info, column_destroy)
	}

	properties := make([dynamic]Property, 0, int(prop_count), allocator)
	id_column: Maybe(Id)
	geometry: Maybe(Geometry)
	defer if err != nil {
		for &property in properties {
			lazy_parsed_destroy(&property, raw_property_destroy, parsed_property_destroy)
		}
		delete(properties)
		if id, ok := &id_column.?; ok {
			lazy_parsed_destroy(id, nil, parsed_id_destroy)
		}
		if g, ok := &geometry.?; ok {
			lazy_parsed_destroy(g, raw_geometry_destroy, geometry_values_destroy)
		}
	}

	for &column in col_info {
		presence: Raw_Presence
		value: Raw_Stream
		name := column.name.? or_else ""
		before := len(rest)

		switch column.typ {
		case .Id, .Opt_Id:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Int, parser_) or_return
			maybe_set_once(&id_column, Id(Raw_Id{presence = presence, value = Raw_Id_Value_Id32(value)})) or_return
		case .Long_Id, .Opt_Long_Id:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Int, parser_) or_return
			maybe_set_once(&id_column, Id(Raw_Id{presence = presence, value = Raw_Id_Value_Id64(value)})) or_return
		case .Geometry:
			rest = parse_geometry_column(rest, &geometry, parser_, allocator) or_return
		case .Bool, .Opt_Bool:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_bool_stream(rest, parser_) or_return
			append(
				&properties,
				Property(Raw_Property(Raw_Property_Bool(Raw_Scalar{name = name, presence = presence, data = value}))),
			)
		case .I32, .Opt_I32:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Int, parser_) or_return
			append(
				&properties,
				Property(Raw_Property(Raw_Property_I32(Raw_Scalar{name = name, presence = presence, data = value}))),
			)
		case .U32, .Opt_U32:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Int, parser_) or_return
			append(
				&properties,
				Property(Raw_Property(Raw_Property_U32(Raw_Scalar{name = name, presence = presence, data = value}))),
			)
		case .I64, .Opt_I64:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Int, parser_) or_return
			append(
				&properties,
				Property(Raw_Property(Raw_Property_I64(Raw_Scalar{name = name, presence = presence, data = value}))),
			)
		case .U64, .Opt_U64:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Int, parser_) or_return
			append(
				&properties,
				Property(Raw_Property(Raw_Property_U64(Raw_Scalar{name = name, presence = presence, data = value}))),
			)
		case .F32, .Opt_F32:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Float, parser_) or_return
			append(&properties, Property(Raw_Property(Raw_Property_F32(raw_floats_single(name, presence, value)))))
		case .F64, .Opt_F64:
			rest, presence = parse_optional(column.typ, rest, parser_) or_return
			rest, value = parse_stream(rest, .Float, parser_) or_return
			append(&properties, Property(Raw_Property(Raw_Property_F64(raw_floats_single(name, presence, value)))))
		case .Str, .Opt_Str:
			prop: Raw_Property
			rest, prop = parse_str_column(rest, name, column.typ, parser_) or_return
			append(&properties, Property(prop))
		case .Shared_Dict:
			prop: Raw_Property
			rest, prop = parse_shared_dict_column(rest, &column, parser_, allocator) or_return
			append(&properties, Property(prop))
		}
		spent := before - len(rest)
		if column.typ == .Geometry {
			layer_bytes_add_geometry(&bytes, spent) or_return
		} else if column_type_is_id(column.typ) {
			layer_bytes_add_ids(&bytes, spent) or_return
		} else {
			layer_bytes_add_properties(&bytes, spent) or_return
		}
	}
	if len(rest) != 0 {
		return {}, Mlt_Error_Trailing_Layer_Data(len(rest))
	}
	g, ok := geometry.?
	if !ok {
		return {}, Mlt_Error_Missing_Geometry{}
	}
	return Layer01 {
			name = layer_name,
			extent = extent,
			id = id_column,
			geometry = g,
			properties = properties,
			bytes = bytes,
		},
		nil
}

// Returns memory from `allocator` (the children array, whose items borrow
// `input`); free it with `delete`.
@(private = "file")
parse_shared_dict_children :: proc(
	input: []u8,
	column: ^Column,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	children: [dynamic]Raw_Shared_Dict_Item,
	err: Mlt_Error,
) {
	rest = input
	children = make([dynamic]Raw_Shared_Dict_Item, 0, len(column.children), allocator)
	defer if err != nil {
		delete(children)
		children = nil
	}
	for &child in column.children {
		stream_count: u32
		rest, stream_count = parse_varint(u32, rest) or_return
		presence: Raw_Presence
		rest, presence = parse_optional(child.typ, rest, parser_) or_return
		optional_stream_count := u32(1) if raw_presence_is_optional(&presence) else 0
		data_count, underflow := intrinsics.overflow_sub(stream_count, optional_stream_count)
		if !underflow && data_count != 1 {
			return nil, children, Mlt_Error_Unexpected_Struct_Child_Count(data_count)
		}
		data: Raw_Stream
		rest, data = parse_stream(rest, .Int, parser_) or_return
		append(&children, Raw_Shared_Dict_Item{name = child.name.? or_else "", presence = presence, data = data})
	}
	return rest, children, nil
}

@(private = "file")
parse_optional :: proc(
	typ: Column_Type,
	input: []u8,
	parser_: ^Parser,
) -> (
	rest: []u8,
	presence: Raw_Presence,
	err: Mlt_Error,
) {
	if column_type_is_optional(typ) {
		optional: Raw_Stream
		rest, optional = parse_bool_stream(input, parser_) or_return
		return rest, optional, nil
	}
	return input, Raw_Presence_All_Present{}, nil
}

// Stores the geometry column in `geometry`; its streams array comes from
// `allocator`.
@(private = "file")
parse_geometry_column :: proc(
	input: []u8,
	geometry: ^Maybe(Geometry),
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	err: Mlt_Error,
) {
	stream_count: u32
	rest, stream_count = parse_varint(u32, input) or_return
	if stream_count == 0 {
		return nil, Mlt_Error_Geometry_Without_Streams{}
	}
	// Each stream requires at least 1 byte (physical stream type)
	stream_count_capa := int(stream_count)
	if len(rest) < stream_count_capa {
		return nil, Mlt_Error_Buffer_Underflow{stream_count, len(rest)}
	}
	// metadata
	meta: Raw_Stream
	rest, meta = parse_stream(rest, .Int, parser_) or_return
	// geometry items
	items: [dynamic]Raw_Stream
	rest, items = parse_multiple_streams(rest, stream_count_capa - 1, .Int, parser_, allocator) or_return
	destroy_geometry :: proc(g: ^Geometry) {
		lazy_parsed_destroy(g, raw_geometry_destroy, geometry_values_destroy)
	}
	maybe_set_once(
		geometry,
		Geometry(Raw_Geometry{types = Geo_Types(meta), index_base = .Feature, items = items}),
		destroy_geometry,
	) or_return
	return rest, nil
}

@(private = "file")
parse_str_column :: proc(
	input: []u8,
	name: string,
	typ: Column_Type,
	parser_: ^Parser,
) -> (
	rest: []u8,
	prop: Raw_Property,
	err: Mlt_Error,
) {
	stream_count_u32: u32
	rest, stream_count_u32 = parse_varint(u32, input) or_return
	stream_count := int(stream_count_u32)
	presence: Raw_Presence
	rest, presence = parse_optional(typ, rest, parser_) or_return
	if raw_presence_is_optional(&presence) {
		if stream_count == 0 {
			return nil, {}, Mlt_Error_Unsupported_String_Stream_Count(stream_count)
		}
		stream_count -= 1
	}
	// The first `stream_count` slots are filled.
	str_streams: [5]Raw_Stream
	if stream_count > len(str_streams) {
		return nil, {}, Mlt_Error_Unsupported_String_Stream_Count(stream_count)
	}
	for &slot in str_streams[:stream_count] {
		rest, slot = parse_stream(rest, .Int, parser_) or_return
	}
	encoding: Raw_Strings_Encoding
	s := &str_streams
	switch stream_count {
	case 2:
		lengths, data := s[0], s[1]
		if d, ok := data.meta.stream_type.(Dictionary_Type); !ok || d != .None {
			return nil, {}, Mlt_Error_Unexpected_Stream_Type2{data.meta.stream_type, "StreamType::Data(DictionaryType::None)", "data"}
		}
		if l, ok := lengths.meta.stream_type.(Length_Type); !ok || l != .Var_Binary {
			return nil, {}, Mlt_Error_Unexpected_Stream_Type2{lengths.meta.stream_type, "StreamType::Length(LengthType::VarBinary)", "lengths"}
		}
		encoding = Raw_Strings_Encoding_Plain {
			plain_data = raw_plain_data_make(lengths, data) or_return,
			blob       = .Plain,
		}
	case 3:
		lengths, offsets, data := s[0], s[1], s[2]
		if d, ok := data.meta.stream_type.(Dictionary_Type); !ok || d != .Single {
			return nil, {}, Mlt_Error_Unexpected_Stream_Type2{data.meta.stream_type, "StreamType::Data(DictionaryType::Single)", "data"}
		}
		if l, ok := lengths.meta.stream_type.(Length_Type); !ok || l != .Dictionary {
			return nil, {}, Mlt_Error_Unexpected_Stream_Type2{lengths.meta.stream_type, "StreamType::Length(LengthType::Dictionary)", "lengths"}
		}
		plain := raw_plain_data_make(lengths, data) or_return
		encoding = raw_strings_encoding_dictionary(plain, offsets, .Plain) or_return
	case 4:
		// v1 has no FSST layout without `Offset/String`.
		return nil, {}, Mlt_Error_Fsst_String_Without_Offsets{}
	case 5:
		encoding = raw_strings_encoding_fsst_dictionary(
			raw_fsst_data_make(s[0], s[1], s[2], s[3]) or_return,
			s[4],
			.Plain,
		) or_return
	case:
		return nil, {}, Mlt_Error_Unsupported_String_Stream_Count(stream_count)
	}
	return rest, Raw_Strings{name = name, presence = presence, encoding = encoding}, nil
}

// Returns memory from `allocator` (the children array); free the property
// with `raw_property_destroy`.
@(private = "file")
parse_shared_dict_column :: proc(
	input: []u8,
	column: ^Column,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	prop: Raw_Property,
	err: Mlt_Error,
) {
	rest = input
	// Read header streams until we hit the dictionary DATA(Single|Shared) stream.
	stream_count: u32
	rest, stream_count = parse_varint(u32, rest) or_return
	// The first `streams_taken` slots are filled.
	dict_streams: [5]Raw_Stream
	streams_taken := 0
	for streams_taken < int(stream_count) {
		stream: Raw_Stream
		rest, stream = parse_stream(rest, .Int, parser_) or_return
		dict_streams[streams_taken] = stream
		streams_taken += 1
		if data, ok := stream.meta.stream_type.(Dictionary_Type); ok && (data == .Single || data == .Shared) {
			break
		}
		if streams_taken >= len(dict_streams) {
			return nil, {}, Mlt_Error_Unsupported_String_Stream_Count(streams_taken + 1)
		}
	}
	children: [dynamic]Raw_Shared_Dict_Item
	rest, children = parse_shared_dict_children(rest, column, parser_, allocator) or_return
	defer if err != nil {
		delete(children)
	}

	// Validate stream_count: must equal dict_streams + children + optional_children.
	children_n := maybe_or_overflow(u32(len(children)), len(children) <= int(max(u32))) or_return
	optional_count := 0
	for &c in children {
		if raw_presence_is_optional(&c.presence) {
			optional_count += 1
		}
	}
	optional_n := maybe_or_overflow(u32(optional_count), optional_count <= int(max(u32))) or_return
	dict_n := maybe_or_overflow(u32(streams_taken), streams_taken <= int(max(u32))) or_return
	expected := checked_sum3(dict_n, children_n, optional_n) or_return
	// Java's encoder had a bug (fixed) that overcounted by 1: dict + 2*N + 1.
	// Accept that value too so that files produced by older Java encoders still parse.
	legacy, legacy_overflow := intrinsics.overflow_add(expected, 1)
	java_legacy := maybe_or_overflow(legacy, !legacy_overflow) or_return
	if stream_count != expected && stream_count != java_legacy {
		return nil, {}, Mlt_Error_Invalid_Shared_Dict_Stream_Count{actual = stream_count, expected = expected}
	}

	name := column.name.? or_else ""
	encoding: Raw_Shared_Dict_Encoding
	s := &dict_streams
	switch streams_taken {
	case 2:
		encoding = raw_plain_data_make(s[0], s[1]) or_return
	case 4:
		encoding = raw_fsst_data_make(s[0], s[1], s[2], s[3]) or_return
	case:
		return nil, {}, Mlt_Error_Shared_Dict_Requires_Streams(streams_taken)
	}
	return rest, Raw_Shared_Dict{dict = .Plain, name = name, encoding = encoding, children = children}, nil
}

// Reject a column name used twice, a shared dictionary child being named by its column's name followed by its own.
//
// A child's full name is charged to the parser's budget before it is built, since a long column name repeats in every child.
@(private = "file")
reject_repeated_names :: proc(columns: []Column, parser_: ^Parser) -> Mlt_Error {
	names: map[string]struct{}
	names.allocator = context.temp_allocator
	insert_name :: proc(names: ^map[string]struct{}, name: string) -> Mlt_Error {
		if name in names {
			return Mlt_Error_Duplicate_Column_Name{name = name, role = .Property, taken_by = .Property}
		}
		names[name] = {}
		return nil
	}
	for &column in columns {
		name := column.name.? or_continue
		if column.typ != .Shared_Dict {
			insert_name(&names, name) or_return
			continue
		}
		for &child in column.children {
			full := name
			if own := child.name.? or_else ""; own != "" {
				size := len(name) + len(own)
				parser_reserve(parser_, maybe_or_overflow(u32(size), size <= int(max(u32))) or_return) or_return
				full = strings.concatenate({name, own}, context.temp_allocator)
			}
			insert_name(&names, full) or_return
		}
	}
	return nil
}

// The column definitions, then how many of them are properties.
//
// Returns memory from `allocator`; free each column with `column_destroy`
// and the array with `delete`.
@(private = "file")
parse_columns_meta :: proc(
	input: []u8,
	column_count: u32,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	col_info: [dynamic]Column,
	prop_count: u32,
	err: Mlt_Error,
) {
	rest = input
	col_info = make([dynamic]Column, 0, int(column_count), allocator)
	defer if err != nil {
		support.destroy_list(&col_info, column_destroy)
	}
	geometries: u32 = 0
	ids: u32 = 0
	for _ in 0 ..< column_count {
		typ: Column
		rest, typ = column_from_bytes(rest, parser_, allocator) or_return
		#partial switch typ.typ {
		case .Geometry:
			geometries += 1
		case .Id, .Opt_Id, .Long_Id, .Opt_Long_Id:
			ids += 1
		case .Shared_Dict:
			// Yes, we need to parse children right here; otherwise this messes up the next column
			defer if err != nil {
				column_destroy(&typ)
			}
			child_column_count: u32
			rest, child_column_count = parse_varint(u32, rest) or_return

			// Each column requires at least 1 byte (a column type without a
			// name)
			if len(rest) < int(child_column_count) {
				return nil, col_info, 0, Mlt_Error_Buffer_Underflow{child_column_count, len(rest)}
			}
			reserve(&typ.children, int(child_column_count))
			for _ in 0 ..< child_column_count {
				child: Column
				rest, child = column_from_bytes(rest, parser_, allocator) or_return
				append(&typ.children, child)
				if child.typ != .Str && child.typ != .Opt_Str {
					return nil, col_info, 0, Mlt_Error_Shared_Dict_Child_Not_String(child.typ)
				}
			}
		}
		append(&col_info, typ)
	}
	if geometries > 1 {
		return nil, col_info, 0, Mlt_Error_Multiple_Geometry_Columns{}
	}
	if ids > 1 {
		return nil, col_info, 0, Mlt_Error_Multiple_Id_Columns{}
	}
	reject_repeated_names(col_info[:], parser_) or_return

	return rest, col_info, column_count - geometries - ids, nil
}
