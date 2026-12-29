package mln_third_party_mlt_core
import "mln:support"

// Column model and parsing specific to tag `0x01` (v1) layers.

// Bit 0 of the column type byte: the column has a presence stream.
@(private)
OPTIONAL_FLAG :: u8(0b0000_0001)

// Representation of an MLT feature table layer during decoding, its columns
// stored lazily: each may be raw or decoded. Use `layer01_decode_all` to
// transition to `Parsed_Layer01`.
Layer01 :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:       string,
	extent:     Extent,
	id:         Maybe(Id),
	geometry:   Geometry,
	properties: [dynamic]Property,
	bytes:      Layer_Bytes,
}

// A `Layer01` whose columns are all decoded: the fields `id`, `geometry`, and
// `properties` hold the parsed types directly, allowing infallible readonly
// access.
Parsed_Layer01 :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:       string,
	extent:     Extent,
	id:         Maybe(Parsed_Id),
	geometry:   Geometry_Values,
	properties: [dynamic]Parsed_Property,
	bytes:      Layer_Bytes,
}

// Frees every column.
layer01_destroy :: proc(self: ^Layer01) {
	if id, ok := &self.id.?; ok {
		lazy_parsed_destroy(id, nil, parsed_id_destroy)
	}
	lazy_parsed_destroy(&self.geometry, raw_geometry_destroy, geometry_values_destroy)
	for &property in self.properties {
		lazy_parsed_destroy(&property, raw_property_destroy, parsed_property_destroy)
	}
	delete(self.properties)
	self^ = {}
}

// Frees every column.
parsed_layer01_destroy :: proc(self: ^Parsed_Layer01) {
	if id, ok := &self.id.?; ok {
		parsed_id_destroy(id)
	}
	geometry_values_destroy(&self.geometry)
	support.destroy_list(&self.properties, parsed_property_destroy)
	self^ = {}
}

// The layer's feature id column, or nil when the layer has none.
//
// Columnar: one entry per feature, with absent ids marked by its presence.
@(require_results)
parsed_layer01_id :: proc(self: ^Parsed_Layer01) -> ^Parsed_Id {
	if id, ok := &self.id.?; ok {
		return id
	}
	return nil
}

// Column definition
@(private)
Column :: struct {
	typ:      Column_Type,
	// Borrowed: valid until the tile bytes are freed.
	name:     Maybe(string),
	children: [dynamic]Column,
}

// Frees the children.
@(private)
column_destroy :: proc(self: ^Column) {
	support.destroy_list(&self.children, column_destroy)
	self^ = {}
}

// Column data type, as stored in the tile.
// derive(Debug)
Column_Type :: enum u8 {
	Id          = 0b0000_0000,
	Opt_Id      = 0b0000_0001,
	Long_Id     = 0b0000_0010,
	Opt_Long_Id = 0b0000_0011,
	Geometry    = 0b0000_0100,
	Bool        = 0b0000_1010,
	Opt_Bool    = 0b0000_1011,
	I32         = 0b0001_0000,
	Opt_I32     = 0b0001_0001,
	U32         = 0b0001_0010,
	Opt_U32     = 0b0001_0011,
	I64         = 0b0001_0100,
	Opt_I64     = 0b0001_0101,
	U64         = 0b0001_0110,
	Opt_U64     = 0b0001_0111,
	F32         = 0b0001_1000,
	Opt_F32     = 0b0001_1001,
	F64         = 0b0001_1010,
	Opt_F64     = 0b0001_1011,
	Str         = 0b0001_1100,
	Opt_Str     = 0b0001_1101,
	Shared_Dict = 0b0001_1110,
}

// The value that `value` is the wire code of, or `ok = false`.
@(require_results)
column_type_try_from_u8 :: proc(value: u8) -> (column_type: Column_Type, ok: bool) {
	for t in Column_Type {
		if u8(t) == value {
			return t, true
		}
	}
	return
}

// Parse a single column definition
//
// Returns memory from `allocator`; free it with `column_destroy`.
@(private)
column_from_bytes :: proc(
	input: []u8,
	_parser: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	column: Column,
	err: Mlt_Error,
) {
	typ: Column_Type
	rest, typ = column_type_from_bytes(input) or_return
	name: Maybe(string)
	if column_type_has_name(typ) {
		after_name, value := parse_string(rest) or_return
		rest = after_name
		name = value
	}

	return rest, Column{typ = typ, name = name, children = make([dynamic]Column, allocator)}, nil
}

// Parse a column type from u8
@(private)
column_type_from_bytes :: proc(input: []u8) -> (rest: []u8, column_type: Column_Type, err: Mlt_Error) {
	value: u8
	rest, value = parse_u8(input) or_return
	ok: bool
	column_type, ok = column_type_try_from_u8(value)
	if !ok {
		return nil, {}, Mlt_Error_Parsing_Column_Type(value)
	}
	return rest, column_type, nil
}

// Appends the type byte to `writer`.
@(private)
column_type_write_to :: proc(self: Column_Type, writer: ^[dynamic]u8) {
	append(writer, u8(self))
}

// Returns true if the column definition includes a name field in the serialized format.
// Note: ID and Geometry columns use implicit naming and do not include a name field.
@(private, require_results)
column_type_has_name :: proc(self: Column_Type) -> bool {
	#partial switch self {
	case .Id, .Opt_Id, .Long_Id, .Opt_Long_Id, .Geometry:
		return false
	}
	return true
}

// Check if the column holds the feature ids.
@(private, require_results)
column_type_is_id :: proc(self: Column_Type) -> bool {
	#partial switch self {
	case .Id, .Opt_Id, .Long_Id, .Opt_Long_Id:
		return true
	}
	return false
}

// Check if the column type has a presence stream
@(private, require_results)
column_type_is_optional :: proc(self: Column_Type) -> bool {
	return u8(self) & OPTIONAL_FLAG != 0
}
