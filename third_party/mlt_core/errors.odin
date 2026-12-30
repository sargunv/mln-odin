package mln_third_party_mlt_core

import "base:intrinsics"
import "core:fmt"
import "core:strings"

import "mln:support"
import fast_mvt "mln:third_party/fast_mvt"
import fastpfor "mln:third_party/fastpfor"
import serde_json "mln:third_party/serde_json"

// An error decoding, parsing or encoding a tile; nil is success.
//
// Text that a variant carries is a constant, a view of the tile or in temp memory.
Mlt_Error :: union {
	Mlt_Error_Data_Width_Mismatch,
	Mlt_Error_Dict_Index_Out_Of_Bounds,
	Mlt_Error_Duplicate_Value,
	Mlt_Error_Integer_Overflow,
	Mlt_Error_Missing_Geometry,
	Mlt_Error_Invalid_Feature_Geometry,
	Mlt_Error_Missing_Layer_Name,
	Mlt_Error_Invalid_Extent,
	Mlt_Error_Missing_Property_Name,
	Mlt_Error_Duplicate_Column_Name,
	Mlt_Error_Property_Length_Mismatch,
	Mlt_Error_Unknown_Property,
	Mlt_Error_Property_Kind_Mismatch,
	Mlt_Error_Nested_Property_Value,
	Mlt_Error_Property_Value_Mismatch,
	Mlt_Error_Staged_Feature_Count_Mismatch,
	Mlt_Error_Missing_String_Stream,
	Mlt_Error_Multiple_Geometry_Columns,
	Mlt_Error_Multiple_Id_Columns,
	Mlt_Error_Non_Canonical_Var_Int,
	Mlt_Error_Not_Decoded,
	Mlt_Error_Not_Encoded,
	Mlt_Error_Parsing_Column_Type,
	Mlt_Error_Column_Length_Mismatch,
	Mlt_Error_String_Past_Corpus,
	Mlt_Error_String_Splits_Char,
	Mlt_Error_Shared_Dict_Child_Not_String,
	Mlt_Error_Parsing_Encoding_Byte,
	Mlt_Error_Eight_Bit_Needs_V2,
	Mlt_Error_Z_Needs_V2,
	Mlt_Error_Mesh_Needs_V2,
	Mlt_Error_Partial_Vertex,
	Mlt_Error_Parsing_Logical_Technique,
	Mlt_Error_Parsing_Physical_Encoding,
	Mlt_Error_Parsing_Stream_Type,
	Mlt_Error_Trailing_Layer_Data,
	Mlt_Error_Duplicate_Layer_Name,
	Mlt_Error_Unable_To_Take,
	Mlt_Error_Unexpected_Stream_Type,
	Mlt_Error_Unexpected_Stream_Type2,
	Mlt_Error_Unsupported_Logical_Encoding,
	Mlt_Error_Invalid_Logical_Encodings,
	Mlt_Error_Logical_Encoding_Not_In_Kind,
	Mlt_Error_Zero_Layer_Size,
	Mlt_Error_Bad_Encoder_Data_Combination,
	Mlt_Error_Missing_Explicit_Encoder,
	Mlt_Error_Buffer_Underflow,
	Mlt_Error_Var_Int_Overflow,
	Mlt_Error_Fast_Pfor_Decode,
	// An RLE run length that does not fit an `int`.
	i128,
	Mlt_Error_Presence_Run_Overflow,
	Mlt_Error_Presence_Coding_Byte,
	Mlt_Error_Geometry_Without_Streams,
	Mlt_Error_Invalid_Fast_Pfor_Byte_Length,
	Mlt_Error_Invalid_Pair_Stream_Size,
	Mlt_Error_Invalid_Decoding_Stream_Size,
	Mlt_Error_Ids_Missing_For_Encoding,
	Mlt_Error_Missing_Struct_Encoder_For_Struct,
	Mlt_Error_Prior_Parse_Failure,
	Mlt_Error_Malformed_Fsst,
	Mlt_Error_Invalid_Alp_Params,
	Mlt_Error_Invalid_Alp_Scale,
	Mlt_Error_Presence_Value_Count_Mismatch,
	Mlt_Error_Needs_Encoding_Before_Writing,
	Mlt_Error_Memory_Limit_Exceeded,
	Mlt_Error_Not_Implemented,
	Mlt_Error_Hilbert_Dictionary_In_V2,
	Mlt_Error_Empty_Morton_Dictionary,
	Mlt_Error_Unsupported_Property_Encoder_Combination,
	Mlt_Error_Mixed_Property_Types,
	Mlt_Error_Shared_Dict_Requires_Streams,
	Mlt_Error_Unsupported_String_Stream_Count,
	Mlt_Error_Fsst_String_Without_Offsets,
	Mlt_Error_Tried_To_Encode_Optional_Struct,
	Mlt_Error_Encoding_Instruction_Count_Mismatch,
	Mlt_Error_Unexpected_Struct_Child_Count,
	Mlt_Error_Invalid_Shared_Dict_Stream_Count,
	Mlt_Error_Unsupported_Physical_Encoding,
	Mlt_Error_Unsupported_Physical_Encoding_For_Type,
	Mlt_Error_Vertex_Morton_Not_Compatible_With_Extent,
	Mlt_Error_Invalid_Morton_Bits,
	Mlt_Error_Invalid_Morton_Shift,
	Mlt_Error_Morton_Stream_Not_Morton_Delta,
	Mlt_Error_Morton_Delta_Outside_Morton_Stream,
	Mlt_Error_Morton_Dictionary_Without_Offsets,
	Mlt_Error_Bad_Mvt_Geometry,
	Mlt_Error_Geometry_Index_Out_Of_Bounds,
	Mlt_Error_Geometry_Out_Of_Bounds,
	Mlt_Error_Geometry_Vertex_Out_Of_Bounds,
	Mlt_Error_No_Geometry_Offsets,
	Mlt_Error_No_Part_Offsets,
	Mlt_Error_No_Ring_Offsets,
	Mlt_Error_Polygon_Without_Rings,
	Mlt_Error_Unexpected_Offset_Combination,
	Mlt_Error_Ring_Lengths_Without_Part_Lengths,
	Mlt_Error_Triangle_Length_Count,
	Mlt_Error_Non_Polygon_Without_Outlines,
	Mlt_Error_Unpaired_Triangle_Streams,
	Mlt_Error_Triangle_Index_Past_Feature,
	Mlt_Error_Offsets_Past_Vertices,
	Mlt_Error_Point_Vertex_Count,
	Mlt_Error_Count_Past_Payload,
	Mlt_Error_Presence_Past_Input,
	Mlt_Error_Lengths_Not_Consumed,
	Mlt_Error_Triangle_Index_Count,
	Mlt_Error_Stream_Without_Count,
	Mlt_Error_Malformed_Predicted_Vertices,
	Mlt_Error_Parsing_Geo_Layout,
	Mlt_Error_Parsing_Layer_Header02,
	Mlt_Error_Parsing_Layer_Layout02,
	Mlt_Error_M_Values_Need_Vertex_Counts,
	Mlt_Error_Empty_M_Value_Section,
	Mlt_Error_M_Value_Implicit_Count,
	Mlt_Error_Invalid_M_Value_Scope,
	Mlt_Error_Invalid_Z_Code,
	Mlt_Error_Mesh_In_Types_Stream,
	Mlt_Error_Mesh_Layout_Mismatch,
	Mlt_Error_Uniform_Type_Outside_Layout,
	Mlt_Error_Mesh_Without_Z,
	Mlt_Error_Vertex_Dictionary_Not_Morton,
	Mlt_Error_Feature_Count_Above_I32_Max,
	Mlt_Error_Vertices_Not_Predicted,
	Mlt_Error_Mesh_Vertex_Count_Mismatch,
	Mlt_Error_Mesh_Geo_Length_Count,
	Mlt_Error_Mesh_Triangle_Outside_Run,
	Mlt_Error_Duplicate_Field_Name,
	Mlt_Error_Empty_Struct_Node,
	Mlt_Error_Nested_Too_Deep,
	Mlt_Error_Nested_Implicit_Count,
	Mlt_Error_Parsing_Bit_Width,
	Mlt_Error_Malformed_Triangles,
	Mlt_Error_Tree_Vertex_Out_Of_Bounds,
	Mlt_Error_Front_Coded_Odd_Length_Count,
	Mlt_Error_Front_Coded_Prefix_Too_Long,
	Mlt_Error_Front_Coded_Suffix_Out_Of_Bounds,
	Mlt_Error_Front_Coded_Trailing_Suffix_Bytes,
	Mlt_Error_Fast_Pfor,
	Io_Error,
	serde_json.Error,
	Mlt_Error_Try_From_Int_Error,
	Mlt_Error_Try_From_Primitive,
	Mlt_Error_Utf8,
	Mlt_Error_From_Utf8,
	Mlt_Error_Mvt,
	Mlt_Error_Mvt_Json_Value,
}

// Cannot decode the first type as the second.
Mlt_Error_Data_Width_Mismatch :: struct {
	from: string,
	to:   string,
}

// A dictionary index (`index`) past the dictionary's length (`length`).
Mlt_Error_Dict_Index_Out_Of_Bounds :: struct {
	index:  u32,
	length: int,
}

// A duplicate value where a unique one is required.
Mlt_Error_Duplicate_Value :: struct {}

// Integer overflow.
Mlt_Error_Integer_Overflow :: struct {}

// The feature table has no geometry column.
Mlt_Error_Missing_Geometry :: struct {}

// A feature of this geometry type has the shape `shape` describes.
Mlt_Error_Invalid_Feature_Geometry :: struct {
	type:   Geometry_Type,
	reason: string, // "needs exactly one point", as it reads in the message.
}

// The layer has no name.
Mlt_Error_Missing_Layer_Name :: struct {}

// An extent of zero.
Mlt_Error_Invalid_Extent :: distinct u32

// A property column has no name.
Mlt_Error_Missing_Property_Name :: struct {}

// A column name repeats another column's.
Mlt_Error_Duplicate_Column_Name :: struct {
	name:     string,
	role:     Column_Role,
	taken_by: Column_Role,
}

// A feature's property count differs from its layer's.
Mlt_Error_Property_Length_Mismatch :: struct {
	expected: int,
	actual:   int,
}

// A property index past the layer's columns.
Mlt_Error_Unknown_Property :: struct {
	index: int,
	count: int,
}

// A property value of another kind than its column's.
Mlt_Error_Property_Kind_Mismatch :: struct {
	index:    int,
	expected: Prop_Kind,
	actual:   Prop_Kind,
}

// A property holding a nested array or object.
Mlt_Error_Nested_Property_Value :: struct {
	name: string,
}

// A property value that does not fit its column's kind.
Mlt_Error_Property_Value_Mismatch :: struct {
	name:  string,
	value: string,
	kind:  Prop_Kind,
}

// A staged column's feature count differs from its layer's.
Mlt_Error_Staged_Feature_Count_Mismatch :: struct {
	column:   string,
	expected: int,
	actual:   int,
}

// A string column lacks the stream named.
Mlt_Error_Missing_String_Stream :: distinct string

// More than one geometry column.
Mlt_Error_Multiple_Geometry_Columns :: struct {}

// More than one ID column.
Mlt_Error_Multiple_Id_Columns :: struct {}

// A varint that uses more bytes than necessary.
Mlt_Error_Non_Canonical_Var_Int :: struct {}

// The named value is not decoded.
Mlt_Error_Not_Decoded :: distinct string

// Decoded data is not in encoded form.
Mlt_Error_Not_Encoded :: struct {}

// An unknown column type code.
Mlt_Error_Parsing_Column_Type :: distinct u8

// A column whose value count is not its layer's feature count.
Mlt_Error_Column_Length_Mismatch :: struct {
	name:     string,
	count:    int,
	features: int,
}

// A string that ends past its corpus of `len` bytes.
Mlt_Error_String_Past_Corpus :: struct {
	index: int,
	end:   u32,
	len:   int,
}

// A string that ends inside a character of its corpus.
Mlt_Error_String_Splits_Char :: struct {
	index: int,
	end:   u32,
}

// A shared dictionary child of this type, which is not a string column's.
Mlt_Error_Shared_Dict_Child_Not_String :: distinct Column_Type

// An unknown v2 stream encoding byte.
Mlt_Error_Parsing_Encoding_Byte :: distinct u8

// An 8-bit integer column, named, that a v1 layer cannot hold.
Mlt_Error_Eight_Bit_Needs_V2 :: distinct string

// Writing as v1 a layer, named, with z coordinates.
Mlt_Error_Z_Needs_V2 :: distinct string

// Writing as v1 a layer, named, of meshes.
Mlt_Error_Mesh_Needs_V2 :: distinct string

// A vertex stream of `words` words that does not hold whole vertices of `per_vertex`
// words.
Mlt_Error_Partial_Vertex :: struct {
	words:      u32,
	per_vertex: u32,
}

// An unknown logical technique code.
Mlt_Error_Parsing_Logical_Technique :: distinct u8

// An unknown physical encoding code.
Mlt_Error_Parsing_Physical_Encoding :: distinct u8

// An unknown stream type code.
Mlt_Error_Parsing_Stream_Type :: distinct u8

// Bytes after the expected end of a layer.
Mlt_Error_Trailing_Layer_Data :: distinct int

// Two v2 layers of one name.
Mlt_Error_Duplicate_Layer_Name :: distinct string

// The input ends before the byte count needed.
Mlt_Error_Unable_To_Take :: distinct u32

// A stream of an unexpected type.
Mlt_Error_Unexpected_Stream_Type :: distinct Stream_Type

// A stream of an unexpected type: the type, what was expected and the stream's
// name, both as the message shows them.
Mlt_Error_Unexpected_Stream_Type2 :: struct {
	actual:   Stream_Type,
	expected: string,
	stream:   string,
}

// A logical encoding a stream's use does not support.
Mlt_Error_Unsupported_Logical_Encoding :: struct {
	encoding: Logical_Encoding,
	used_for: string,
}

// A pairing of logical techniques the wire does not allow.
Mlt_Error_Invalid_Logical_Encodings :: struct {
	primary:   Logical_Technique,
	secondary: Logical_Technique,
}

// A logical encoding that a stream of the value kind does not have.
Mlt_Error_Logical_Encoding_Not_In_Kind :: struct {
	encoding: Logical_Combination,
	kind:     Value_Kind,
}

// A layer of size zero.
Mlt_Error_Zero_Layer_Size :: struct {}

// The encoder used to optimise data is incompatible.
Mlt_Error_Bad_Encoder_Data_Combination :: struct {}

// `staged_layer_encode_explicit` without an explicit encoder.
Mlt_Error_Missing_Explicit_Encoder :: struct {}

// Needed `needed` bytes, but only `remaining` remain.
Mlt_Error_Buffer_Underflow :: struct {
	needed:    u32,
	remaining: int,
}

// A varint that does not fit in this many bits.
Mlt_Error_Var_Int_Overflow :: distinct u32

// FastPFor decoded `actual` values where `expected` were expected.
Mlt_Error_Fast_Pfor_Decode :: struct {
	expected: u32,
	actual:   int,
}

// Presence runs that overflow the features they cover.
Mlt_Error_Presence_Run_Overflow :: distinct u32

// An unknown presence coding byte.
Mlt_Error_Presence_Coding_Byte :: distinct u8

// A geometry column with no streams.
Mlt_Error_Geometry_Without_Streams :: struct {}

// FastPFor data whose byte length is not a multiple of 4.
Mlt_Error_Invalid_Fast_Pfor_Byte_Length :: distinct int

// A vec2 delta stream that is empty or of odd size.
Mlt_Error_Invalid_Pair_Stream_Size :: distinct int

// A decoded stream of size `actual` where `expected` was expected.
Mlt_Error_Invalid_Decoding_Stream_Size :: struct {
	actual:   int,
	expected: int,
}

// IDs missing for encoding.
Mlt_Error_Ids_Missing_For_Encoding :: struct {}

// A struct without its struct encoder.
Mlt_Error_Missing_Struct_Encoder_For_Struct :: struct {}

// A previous decode or parsing attempt failed.
Mlt_Error_Prior_Parse_Failure :: struct {}

// FSST-compressed data that is malformed, and how.
Mlt_Error_Malformed_Fsst :: distinct string

// Invalid Framed, Exception-Free ALP parameters `e` and `f`.
Mlt_Error_Invalid_Alp_Params :: struct {
	e: u8,
	f: u8,
}

// An invalid Framed, Exception-Free ALP scale byte.
Mlt_Error_Invalid_Alp_Scale :: distinct u8

// A presence stream whose set bits (`set_bits`) differ from the values given
// (`values`).
Mlt_Error_Presence_Value_Count_Mismatch :: struct {
	set_bits: int,
	values:   int,
}

// Writing before encoding.
Mlt_Error_Needs_Encoding_Before_Writing :: struct {}

// A charge past the memory budget.
Mlt_Error_Memory_Limit_Exceeded :: struct {
	limit:     u32,
	used:      u32,
	requested: u32,
}

// Something not implemented, named.
Mlt_Error_Not_Implemented :: distinct string

// A Hilbert vertex dictionary in v2.
Mlt_Error_Hilbert_Dictionary_In_V2 :: struct {}

// A Morton vertex dictionary without a vertex.
Mlt_Error_Empty_Morton_Dictionary :: struct {}

// A property value and encoder that do not combine.
Mlt_Error_Unsupported_Property_Encoder_Combination :: struct {
	property: string,
	encoder:  string,
}

// Mixed property types in a column (its index and name).
Mlt_Error_Mixed_Property_Types :: struct {
	column: int,
	name:   string,
}

// A shared dictionary with fewer than 2 streams.
Mlt_Error_Shared_Dict_Requires_Streams :: distinct int

// A string column of an unsupported stream count.
Mlt_Error_Unsupported_String_Stream_Count :: distinct int

// A v1 FSST string column without its `Offset/String` stream.
Mlt_Error_Fsst_String_Without_Offsets :: struct {}

// An optional struct.
Mlt_Error_Tried_To_Encode_Optional_Struct :: struct {}

// A count of encoding instructions other than the properties'.
Mlt_Error_Encoding_Instruction_Count_Mismatch :: struct {
	input_len:  int,
	config_len: int,
}

// Struct child data streams with other than 1 value.
Mlt_Error_Unexpected_Struct_Child_Count :: distinct u32

// A shared dictionary of an unexpected stream count. (`expected + 1` is
// allowed for the legacy Java encoder bug.)
Mlt_Error_Invalid_Shared_Dict_Stream_Count :: struct {
	actual:   u32,
	expected: u32,
}

// An unsupported physical encoding, named.
Mlt_Error_Unsupported_Physical_Encoding :: distinct string

// A physical encoding unsupported for the type named.
Mlt_Error_Unsupported_Physical_Encoding_For_Type :: struct {
	encoding: Physical_Encoding,
	type:     string,
}

// An extent too large for a Morton-coded vertex dictionary.
Mlt_Error_Vertex_Morton_Not_Compatible_With_Extent :: struct {
	extent:        u32,
	required_bits: u32,
}

// A Morton stream of more than 16 bits.
Mlt_Error_Invalid_Morton_Bits :: distinct u32

// A Morton stream that shifts by more than 2^31 - 1.
Mlt_Error_Invalid_Morton_Shift :: distinct u32

// A `Data(Morton)` stream whose logical encoding is not `MortonDelta`.
Mlt_Error_Morton_Stream_Not_Morton_Delta :: distinct Logical_Encoding

// `MortonDelta` codes in a stream of another type than `Data(Morton)`.
Mlt_Error_Morton_Delta_Outside_Morton_Stream :: distinct Stream_Type

// A Morton vertex dictionary without the offsets that index it.
Mlt_Error_Morton_Dictionary_Without_Offsets :: struct {}

// An MVT geometry error.
Mlt_Error_Bad_Mvt_Geometry :: distinct string

// A geometry index out of bounds.
Mlt_Error_Geometry_Index_Out_Of_Bounds :: distinct int

// A geometry's offset array index out of bounds.
Mlt_Error_Geometry_Out_Of_Bounds :: struct {
	index: int,
	field: string,
	idx:   int,
	len:   int,
}

// A geometry's vertex out of bounds.
Mlt_Error_Geometry_Vertex_Out_Of_Bounds :: struct {
	index:  int,
	vertex: int,
	count:  int,
}

// A geometry of this type without geometry offsets.
Mlt_Error_No_Geometry_Offsets :: struct {
	index: int,
	type:  Geometry_Type,
}

// A geometry of this type without part offsets.
Mlt_Error_No_Part_Offsets :: struct {
	index: int,
	type:  Geometry_Type,
}

// A geometry of this type without ring offsets.
Mlt_Error_No_Ring_Offsets :: struct {
	index: int,
	type:  Geometry_Type,
}

// The index of a geometry whose polygon has no rings.
Mlt_Error_Polygon_Without_Rings :: distinct int

// An unexpected offset combination for this geometry type.
Mlt_Error_Unexpected_Offset_Combination :: struct {
	index: int,
	type:  Geometry_Type,
}

// Ring lengths without part lengths.
Mlt_Error_Ring_Lengths_Without_Part_Lengths :: struct {}

// A count of triangle lengths other than one per polygon or mesh feature.
Mlt_Error_Triangle_Length_Count :: struct {
	lengths:  int,
	features: int,
}

// A geometry of this type, which needs outlines, in a triangles-only layer.
Mlt_Error_Non_Polygon_Without_Outlines :: struct {
	index: int,
	type:  Geometry_Type,
}

// Triangle counts without a triangle index, or the reverse.
Mlt_Error_Unpaired_Triangle_Streams :: struct {}

// A triangle index past the vertices of its feature.
Mlt_Error_Triangle_Index_Past_Feature :: struct {
	feature: int,
	index:   u32,
	count:   int,
}

// Geometry offsets that do not end at the layer's last vertex.
Mlt_Error_Offsets_Past_Vertices :: struct {
	end:   int,
	count: int,
}

// A layer of points without offsets whose vertex count is not its feature count.
Mlt_Error_Point_Vertex_Count :: struct {
	features: int,
	count:    int,
}

// A stream that declares more values than its payload can hold.
Mlt_Error_Count_Past_Payload :: struct {
	count: u32,
	bytes: int,
}

// More byte-RLE presence bits than the bytes left can hold.
Mlt_Error_Presence_Past_Input :: struct {
	count: u32,
	bytes: int,
}

// A length stream of which the geometry reads only `used` lengths.
Mlt_Error_Lengths_Not_Consumed :: struct {
	used: int,
	len:  int,
}

// An index stream that does not hold three indices per triangle.
Mlt_Error_Triangle_Index_Count :: struct {
	triangles: u32,
	indices:   int,
}

// A v2 stream whose encoding byte (`byte`) carries no value count, where nothing in its
// context implies one.
Mlt_Error_Stream_Without_Count :: struct {
	stream_type: Stream_Type,
	byte:        u8,
}

// A predicted vertex stream that is malformed, and how.
Mlt_Error_Malformed_Predicted_Vertices :: distinct string

// An unknown v2 geometry layout code.
Mlt_Error_Parsing_Geo_Layout :: distinct u8

// An unknown v2 layer header byte.
Mlt_Error_Parsing_Layer_Header02 :: distinct u8

// An unknown v2 layer layout byte.
Mlt_Error_Parsing_Layer_Layout02 :: distinct u8

// M-values in a layer whose geometry layout, named, gives no per-feature vertex count.
Mlt_Error_M_Values_Need_Vertex_Counts :: distinct string

// A layer header that claims an m-value section of no columns.
Mlt_Error_Empty_M_Value_Section :: struct {}

// An m-value column whose leading stream writes no count.
Mlt_Error_M_Value_Implicit_Count :: struct {
	name: string,
	byte: u8,
}

// A reserved m-value scope byte.
Mlt_Error_Invalid_M_Value_Scope :: distinct u8

// A z axis byte with a bit above bit 3.
Mlt_Error_Invalid_Z_Code :: distinct u8

// A types stream that names a mesh for the feature of this index.
Mlt_Error_Mesh_In_Types_Stream :: distinct int

// A uniform geometry type, or none, that does not go with the geometry layout named.
Mlt_Error_Mesh_Layout_Mismatch :: struct {
	type:   Maybe(Geometry_Type),
	layout: string,
}

// A uniform geometry type that needs topology the layout named does not have.
Mlt_Error_Uniform_Type_Outside_Layout :: struct {
	type:   Geometry_Type,
	layout: string,
}

// A mesh layer without z coordinates.
Mlt_Error_Mesh_Without_Z :: struct {}

// A vertex dictionary, of the layout named, that is not Morton coded.
Mlt_Error_Vertex_Dictionary_Not_Morton :: distinct string

// A feature count above 2^31 - 1.
Mlt_Error_Feature_Count_Above_I32_Max :: distinct u32

// Vertices, of the layout named, that are not predicted.
Mlt_Error_Vertices_Not_Predicted :: distinct string

// Geometry lengths of a Meshes layer that do not sum to its vertices.
Mlt_Error_Mesh_Vertex_Count_Mismatch :: struct {
	expected: int,
	actual:   int,
}

// A Meshes layer without one geometry length per feature.
Mlt_Error_Mesh_Geo_Length_Count :: struct {
	expected: int,
	actual:   int,
}

// A triangle that names a vertex outside its feature's run.
Mlt_Error_Mesh_Triangle_Outside_Run :: struct {
	feature: int,
	vertex:  u32,
	start:   int,
	end:     int,
}

// A field name repeated in a struct node.
Mlt_Error_Duplicate_Field_Name :: distinct string

// A struct node without a field.
Mlt_Error_Empty_Struct_Node :: struct {}

// A nested column of this many levels, more than the format allows.
Mlt_Error_Nested_Too_Deep :: distinct int

// A nested node whose leading stream writes no count.
Mlt_Error_Nested_Implicit_Count :: struct {
	name: string,
	byte: u8,
}

// A bit-packed stream of a width outside 1 to 32.
Mlt_Error_Parsing_Bit_Width :: distinct u32

// Triangle trees that are malformed, and how.
Mlt_Error_Malformed_Triangles :: distinct string

// A triangle tree that names a vertex past the layer's.
Mlt_Error_Tree_Vertex_Out_Of_Bounds :: struct {
	vertex: u32,
	count:  int,
}

// A front-coded lengths stream of an odd number of values.
Mlt_Error_Front_Coded_Odd_Length_Count :: distinct int

// A front-coded entry that shares more than its predecessor holds.
Mlt_Error_Front_Coded_Prefix_Too_Long :: struct {
	index:     int,
	shared:    int,
	available: int,
}

// A front-coded entry whose suffix ends past the blob.
Mlt_Error_Front_Coded_Suffix_Out_Of_Bounds :: struct {
	index:     int,
	needed:    int,
	available: int,
}

// Suffix bytes after the last front-coded entry.
Mlt_Error_Front_Coded_Trailing_Suffix_Bytes :: distinct int

Mlt_Error_Fast_Pfor :: distinct fastpfor.Fast_PFor_Error

// An integer conversion out of range.
Mlt_Error_Try_From_Int_Error :: struct {
	// The value was below the target type's minimum, not above its maximum.
	too_small: bool,
}

// A byte that no `Geometry_Type` has.
Mlt_Error_Try_From_Primitive :: distinct u8

Mlt_Error_Utf8 :: distinct support.Utf8_Error

Mlt_Error_From_Utf8 :: distinct support.Utf8_Error

Mlt_Error_Mvt :: distinct fast_mvt.Mvt_Error

// Never `.None`.
Mlt_Error_Mvt_Json_Value :: distinct fast_mvt.Mvt_Json_Value_Error

// The message is a constant or in temp memory.
Io_Error :: struct {
	kind:    Io_Error_Kind,
	message: string,
}

Io_Error_Kind :: enum u8 {
	Not_Found,
	Other,
}

// Writes the error's message.
io_error_format :: proc(b: ^strings.Builder, e: Io_Error) {
	strings.write_string(b, e.message)
}

// The I/O error that `value` holds, else an `.Other` one with the message of
// `value`, in temp memory.
io_error_from_mlt_error :: proc(value: Mlt_Error) -> Io_Error {
	if e, ok := value.(Io_Error); ok {
		return e
	}
	b := strings.builder_make(context.temp_allocator)
	mlt_error_format(&b, value)
	return {.Other, strings.to_string(b)}
}

// Conversions of other packages' errors. nil stays nil.

mlt_error_from_fast_pfor_error :: proc(err: fastpfor.Fast_PFor_Error) -> Mlt_Error {
	if err == nil {
		return nil
	}
	return Mlt_Error_Fast_Pfor(err)
}

mlt_error_from_mvt_error :: proc(err: fast_mvt.Mvt_Error) -> Mlt_Error {
	if err == nil {
		return nil
	}
	return Mlt_Error_Mvt(err)
}

// `.None` is nil.
mlt_error_from_mvt_json_value_error :: proc(err: fast_mvt.Mvt_Json_Value_Error) -> Mlt_Error {
	if err == .None {
		return nil
	}
	return Mlt_Error_Mvt_Json_Value(err)
}

// Writes `err`'s message; nothing for nil.
mlt_error_format :: proc(b: ^strings.Builder, err: Mlt_Error) {
	switch e in err {
	case Mlt_Error_Data_Width_Mismatch:
		fmt.sbprintf(b, "cannot decode %s as %s", e.from, e.to)
	case Mlt_Error_Dict_Index_Out_Of_Bounds:
		fmt.sbprintf(b, "dictionary index %d out of bounds (len=%d)", e.index, e.length)
	case Mlt_Error_Duplicate_Value:
		strings.write_string(b, "duplicate value found where unique required")
	case Mlt_Error_Integer_Overflow:
		strings.write_string(b, "Integer overflow")
	case Mlt_Error_Missing_Geometry:
		strings.write_string(b, "missing geometry column in feature table")
	case Mlt_Error_Invalid_Feature_Geometry:
		fmt.sbprintf(b, "a %s feature %s", geometry_type_debug_names[e.type], e.reason)
	case Mlt_Error_Missing_Layer_Name:
		strings.write_string(b, "missing layer name")
	case Mlt_Error_Invalid_Extent:
		fmt.sbprintf(b, "invalid extent: %d", u32(e))
	case Mlt_Error_Missing_Property_Name:
		strings.write_string(b, "missing property name")
	case Mlt_Error_Duplicate_Column_Name:
		fmt.sbprintf(
			b,
			"duplicate column name %s: the %s column repeats the %s column",
			e.name,
			column_role_display_names[e.role],
			column_role_display_names[e.taken_by],
		)
	case Mlt_Error_Property_Length_Mismatch:
		fmt.sbprintf(b, "feature property count mismatch: expected %d, got %d", e.expected, e.actual)
	case Mlt_Error_Unknown_Property:
		fmt.sbprintf(b, "property %d does not exist: the layer has %d", e.index, e.count)
	case Mlt_Error_Property_Kind_Mismatch:
		fmt.sbprintf(
			b,
			"property %d kind mismatch: expected %s, got %s",
			e.index,
			prop_kind_debug_names[e.expected],
			prop_kind_debug_names[e.actual],
		)
	case Mlt_Error_Nested_Property_Value:
		strings.write_string(b, "property ")
		support.write_rust_debug_str(b, e.name)
		strings.write_string(b, " holds a nested array or object, which is not supported; flatten it or remove it")
	case Mlt_Error_Property_Value_Mismatch:
		strings.write_string(b, "property ")
		support.write_rust_debug_str(b, e.name)
		fmt.sbprintf(b, " value %s does not fit its %s column", e.value, prop_kind_debug_names[e.kind])
	case Mlt_Error_Staged_Feature_Count_Mismatch:
		fmt.sbprintf(b, "staged column %s feature count mismatch: expected %d, got %d", e.column, e.expected, e.actual)
	case Mlt_Error_Missing_String_Stream:
		fmt.sbprintf(b, "missing string stream: %s", string(e))
	case Mlt_Error_Multiple_Geometry_Columns:
		strings.write_string(b, "multiple geometry columns found (only one allowed)")
	case Mlt_Error_Multiple_Id_Columns:
		strings.write_string(b, "multiple ID columns found (only one allowed)")
	case Mlt_Error_Non_Canonical_Var_Int:
		strings.write_string(b, "varint uses more bytes than necessary (non-canonical encoding)")
	case Mlt_Error_Not_Decoded:
		fmt.sbprintf(b, "%s is not decoded", string(e))
	case Mlt_Error_Not_Encoded:
		strings.write_string(b, "decoded data is not in encoded form")
	case Mlt_Error_Parsing_Column_Type:
		fmt.sbprintf(b, "error parsing column type: code=%d", u8(e))
	case Mlt_Error_Column_Length_Mismatch:
		fmt.sbprintf(b, "column %s holds %d values, but the layer has %d features", e.name, e.count, e.features)
	case Mlt_Error_String_Past_Corpus:
		fmt.sbprintf(b, "string %d ends at byte %d, past the %d-byte corpus", e.index, e.end, e.len)
	case Mlt_Error_String_Splits_Char:
		fmt.sbprintf(b, "string %d ends at byte %d, inside a character", e.index, e.end)
	case Mlt_Error_Shared_Dict_Child_Not_String:
		strings.write_string(b, "a shared dictionary child of type ")
		strings.write_string(b, column_type_debug_names[Column_Type(e)])
		strings.write_string(b, " is not a string column")
	case Mlt_Error_Parsing_Encoding_Byte:
		fmt.sbprintf(b, "error parsing v2 stream encoding byte: 0x%02X", u8(e))
	case Mlt_Error_Z_Needs_V2:
		fmt.sbprintf(b, "z coordinates are a v2 feature, so layer %s cannot be written as v1", string(e))
	case Mlt_Error_Mesh_Needs_V2:
		fmt.sbprintf(b, "meshes are a v2 feature, so layer %s cannot be written as v1", string(e))
	case Mlt_Error_Eight_Bit_Needs_V2:
		fmt.sbprintf(b, "8-bit integers are a v2 feature, so column %s cannot be written as v1", string(e))
	case Mlt_Error_Partial_Vertex:
		fmt.sbprintf(b, "a vertex stream of %d words does not hold whole vertices of %d words", e.words, e.per_vertex)
	case Mlt_Error_Parsing_Logical_Technique:
		fmt.sbprintf(b, "error parsing logical technique: code=%d", u8(e))
	case Mlt_Error_Parsing_Physical_Encoding:
		fmt.sbprintf(b, "error parsing physical encoding: code=%d", u8(e))
	case Mlt_Error_Parsing_Stream_Type:
		fmt.sbprintf(b, "error parsing stream type: code=%d", u8(e))
	case Mlt_Error_Trailing_Layer_Data:
		fmt.sbprintf(b, "found %d bytes after the expected end of layer", int(e))
	case Mlt_Error_Duplicate_Layer_Name:
		fmt.sbprintf(b, "two v2 layers are named %s", string(e))
	case Mlt_Error_Unable_To_Take:
		fmt.sbprintf(b, "unexpected end of input (unable to take %d bytes)", u32(e))
	case Mlt_Error_Unexpected_Stream_Type:
		strings.write_string(b, "unexpected stream type ")
		stream_type_debug_format(b, Stream_Type(e))
	case Mlt_Error_Unexpected_Stream_Type2:
		strings.write_string(b, "unexpected stream type ")
		stream_type_debug_format(b, e.actual)
		fmt.sbprintf(b, ", expected %s for %s", e.expected, e.stream)
	case Mlt_Error_Unsupported_Logical_Encoding:
		strings.write_string(b, "unsupported logical encoding ")
		logical_encoding_debug_format(b, e.encoding)
		fmt.sbprintf(b, " for %s", e.used_for)
	case Mlt_Error_Invalid_Logical_Encodings:
		fmt.sbprintf(
			b,
			"invalid combination of logical encodings: %s + %s",
			logical_technique_debug_names[e.primary],
			logical_technique_debug_names[e.secondary],
		)
	case Mlt_Error_Logical_Encoding_Not_In_Kind:
		fmt.sbprintf(
			b,
			"logical encoding %s is not one a %s stream has",
			logical_combination_debug_names[e.encoding],
			value_kind_debug_names[e.kind],
		)
	case Mlt_Error_Zero_Layer_Size:
		strings.write_string(b, "layer has zero size")
	case Mlt_Error_Bad_Encoder_Data_Combination:
		strings.write_string(b, "The encoder used to optimise data is incompatible")
	case Mlt_Error_Missing_Explicit_Encoder:
		strings.write_string(b, "StagedLayer::encode_explicit requires Encoder.explicit to be Some(_)")
	case Mlt_Error_Buffer_Underflow:
		fmt.sbprintf(b, "buffer underflow: needed %d bytes, but only %d remain", e.needed, e.remaining)
	case Mlt_Error_Var_Int_Overflow:
		fmt.sbprintf(b, "varint does not fit in %d bits", u32(e))
	case Mlt_Error_Fast_Pfor_Decode:
		fmt.sbprintf(b, "FastPFor decode failed: expected=%d got=%d", e.expected, e.actual)
	case i128:
		fmt.sbprintf(b, "invalid RLE run length (cannot convert to usize): value=%d", e)
	case Mlt_Error_Presence_Run_Overflow:
		fmt.sbprintf(b, "presence runs overflow the %d features they cover", u32(e))
	case Mlt_Error_Presence_Coding_Byte:
		fmt.sbprintf(b, "unknown presence coding byte: 0x%02X", u8(e))
	case Mlt_Error_Geometry_Without_Streams:
		strings.write_string(b, "geometry requires at least 1 stream, got 0")
	case Mlt_Error_Invalid_Fast_Pfor_Byte_Length:
		fmt.sbprintf(b, "FastPFor data byte length expected multiple of 4, got %d", int(e))
	case Mlt_Error_Invalid_Pair_Stream_Size:
		fmt.sbprintf(b, "vec2 delta stream size expected to be non-empty and multiple of 2, got %d", int(e))
	case Mlt_Error_Invalid_Decoding_Stream_Size:
		fmt.sbprintf(b, "decodable stream size expected %d, got %d", e.expected, e.actual)
	case Mlt_Error_Ids_Missing_For_Encoding:
		strings.write_string(b, "IDs missing for encoding (expected Some IDs, got None)")
	case Mlt_Error_Missing_Struct_Encoder_For_Struct:
		strings.write_string(b, "missing struct encoder for struct")
	case Mlt_Error_Prior_Parse_Failure:
		strings.write_string(b, "previous decode/parsing attempt failed")
	case Mlt_Error_Malformed_Fsst:
		fmt.sbprintf(b, "FSST-compressed data is malformed: %s", string(e))
	case Mlt_Error_Invalid_Alp_Params:
		fmt.sbprintf(b, "invalid Framed, Exception-Free ALP parameters: e=%d, f=%d", e.e, e.f)
	case Mlt_Error_Invalid_Alp_Scale:
		fmt.sbprintf(b, "invalid Framed, Exception-Free ALP scale byte %d", u8(e))
	case Mlt_Error_Presence_Value_Count_Mismatch:
		fmt.sbprintf(b, "presence stream has %d bits set but %d values provided", e.set_bits, e.values)
	case Mlt_Error_Needs_Encoding_Before_Writing:
		strings.write_string(b, "need to encode before being able to write")
	case Mlt_Error_Memory_Limit_Exceeded:
		fmt.sbprintf(b, "memory limit exceeded: limit=%d, used=%d, requested=%d", e.limit, e.used, e.requested)
	case Mlt_Error_Not_Implemented:
		fmt.sbprintf(b, "not implemented: %s", string(e))
	case Mlt_Error_Hilbert_Dictionary_In_V2:
		strings.write_string(b, "v2 has no Hilbert vertex dictionary, only a Morton one")
	case Mlt_Error_Empty_Morton_Dictionary:
		strings.write_string(b, "a Morton vertex dictionary needs at least one vertex")
	case Mlt_Error_Unsupported_Property_Encoder_Combination:
		strings.write_string(b, "unsupported property value and encoder combination: ")
		support.write_rust_debug_str(b, e.property)
		strings.write_string(b, " + ")
		support.write_rust_debug_str(b, e.encoder)
	case Mlt_Error_Mixed_Property_Types:
		fmt.sbprintf(b, "mixed property types are not allowed in column %d (%s)", e.column, e.name)
	case Mlt_Error_Shared_Dict_Requires_Streams:
		fmt.sbprintf(b, "shared dictionary requires at least 2 streams, got %d", int(e))
	case Mlt_Error_Unsupported_String_Stream_Count:
		fmt.sbprintf(b, "unsupported string stream count (expected between 2 and 5): %d", int(e))
	case Mlt_Error_Fsst_String_Without_Offsets:
		strings.write_string(b, "v1 FSST string column of 4 streams has no `Offset/String` stream")
	case Mlt_Error_Tried_To_Encode_Optional_Struct:
		strings.write_string(b, "Structs are not allowed to be optional")
	case Mlt_Error_Encoding_Instruction_Count_Mismatch:
		fmt.sbprintf(
			b,
			"encoding instruction count mismatch: expected %d instructions for %d properties, got %d",
			e.input_len,
			e.input_len,
			e.config_len,
		)
	case Mlt_Error_Unexpected_Struct_Child_Count:
		fmt.sbprintf(b, "struct child data streams expected exactly 1 value, got %d", u32(e))
	case Mlt_Error_Invalid_Shared_Dict_Stream_Count:
		fmt.sbprintf(b, "SharedDict stream count is %d, expected %d", e.actual, e.expected)
	case Mlt_Error_Unsupported_Physical_Encoding:
		fmt.sbprintf(b, "unsupported physical encoding: %s", string(e))
	case Mlt_Error_Unsupported_Physical_Encoding_For_Type:
		strings.write_string(b, "unsupported physical encoding: ")
		physical_encoding_debug_format(b, e.encoding)
		fmt.sbprintf(b, " for %s", e.type)
	case Mlt_Error_Vertex_Morton_Not_Compatible_With_Extent:
		fmt.sbprintf(
			b,
			"Extent %d cannot be encoded to morton due to morton allowing max. 16 bits, but %d would be required",
			e.extent,
			e.required_bits,
		)
	case Mlt_Error_Invalid_Morton_Bits:
		fmt.sbprintf(b, "Morton stream uses %d bits, but at most 16 bits are supported", u32(e))
	case Mlt_Error_Invalid_Morton_Shift:
		fmt.sbprintf(b, "Morton stream shifts by %d, but the shift is at most 2^31 - 1", u32(e))
	case Mlt_Error_Morton_Stream_Not_Morton_Delta:
		strings.write_string(b, "a Data(Morton) stream holds ")
		logical_encoding_debug_format(b, Logical_Encoding(e))
		strings.write_string(b, " values, but a Morton dictionary holds MortonDelta codes")
	case Mlt_Error_Morton_Delta_Outside_Morton_Stream:
		strings.write_string(b, "MortonDelta codes belong in a Data(Morton) stream, not ")
		stream_type_debug_format(b, Stream_Type(e))
	case Mlt_Error_Morton_Dictionary_Without_Offsets:
		strings.write_string(b, "a Morton vertex dictionary needs an Offset(Vertex) stream to index it")
	case Mlt_Error_Bad_Mvt_Geometry:
		fmt.sbprintf(b, "MVT error: %s", string(e))
	case Mlt_Error_Geometry_Index_Out_Of_Bounds:
		fmt.sbprintf(b, "geometry[%d]: index out of bounds", int(e))
	case Mlt_Error_Geometry_Out_Of_Bounds:
		fmt.sbprintf(b, "geometry[%d]: %s[%d] out of bounds (len=%d)", e.index, e.field, e.idx, e.len)
	case Mlt_Error_Geometry_Vertex_Out_Of_Bounds:
		fmt.sbprintf(b, "geometry[%d]: vertex %d out of bounds (count=%d)", e.index, e.vertex, e.count)
	case Mlt_Error_No_Geometry_Offsets:
		fmt.sbprintf(b, "geometry[%d]: %s requires geometry_offsets", e.index, geometry_type_debug_names[e.type])
	case Mlt_Error_No_Part_Offsets:
		fmt.sbprintf(b, "geometry[%d]: %s requires part_offsets", e.index, geometry_type_debug_names[e.type])
	case Mlt_Error_No_Ring_Offsets:
		fmt.sbprintf(b, "geometry[%d]: %s requires ring_offsets", e.index, geometry_type_debug_names[e.type])
	case Mlt_Error_Polygon_Without_Rings:
		fmt.sbprintf(b, "geometry[%d]: polygon has no rings", int(e))
	case Mlt_Error_Unexpected_Offset_Combination:
		fmt.sbprintf(
			b,
			"geometry[%d]: unexpected offset combination for %s",
			e.index,
			geometry_type_debug_names[e.type],
		)
	case Mlt_Error_Ring_Lengths_Without_Part_Lengths:
		strings.write_string(b, "geometry: ring lengths without part lengths")
	case Mlt_Error_Triangle_Length_Count:
		fmt.sbprintf(
			b,
			"%d triangle lengths for %d polygon or mesh features, which hold one each",
			e.lengths,
			e.features,
		)
	case Mlt_Error_Non_Polygon_Without_Outlines:
		fmt.sbprintf(
			b,
			"geometry[%d]: %s requires outlines, which a triangles-only layer does not store",
			e.index,
			geometry_type_debug_names[e.type],
		)
	case Mlt_Error_Unpaired_Triangle_Streams:
		strings.write_string(b, "triangle counts and a triangle index come as a pair")
	case Mlt_Error_Triangle_Index_Past_Feature:
		fmt.sbprintf(
			b,
			"geometry[%d]: triangle index %d is past the feature's %d vertices",
			e.feature,
			e.index,
			e.count,
		)
	case Mlt_Error_Offsets_Past_Vertices:
		fmt.sbprintf(b, "the geometry offsets end at vertex %d, but the layer holds %d vertices", e.end, e.count)
	case Mlt_Error_Point_Vertex_Count:
		fmt.sbprintf(
			b,
			"%d features without offsets or triangles need %d vertices, but the layer holds %d",
			e.features,
			e.features,
			e.count,
		)
	case Mlt_Error_Count_Past_Payload:
		fmt.sbprintf(b, "a %d-byte stream cannot hold %d values", e.bytes, e.count)
	case Mlt_Error_Presence_Past_Input:
		fmt.sbprintf(b, "%d byte-RLE presence bits need more than the %d bytes left", e.count, e.bytes)
	case Mlt_Error_Lengths_Not_Consumed:
		fmt.sbprintf(b, "a length stream holds %d lengths, but the geometry reads %d of them", e.len, e.used)
	case Mlt_Error_Triangle_Index_Count:
		fmt.sbprintf(
			b,
			"%d triangles need %d indices, but the index stream holds %d",
			e.triangles,
			u64(e.triangles) * 3,
			e.indices,
		)
	case Mlt_Error_Stream_Without_Count:
		strings.write_string(b, "a v2 ")
		stream_type_debug_format(b, e.stream_type)
		fmt.sbprintf(
			b,
			" stream carries no value count, and nothing in its context implies one: encoding byte 0x%02X",
			e.byte,
		)
	case Mlt_Error_Malformed_Predicted_Vertices:
		fmt.sbprintf(b, "predicted vertex stream is malformed: %s", string(e))
	case Mlt_Error_Parsing_Geo_Layout:
		fmt.sbprintf(b, "error parsing v2 geometry layout: code=%d", u8(e))
	case Mlt_Error_Parsing_Layer_Header02:
		fmt.sbprintf(b, "error parsing v2 layer header byte: 0x%02X", u8(e))
	case Mlt_Error_Parsing_Layer_Layout02:
		fmt.sbprintf(b, "error parsing v2 layer layout byte: 0x%02X", u8(e))
	case Mlt_Error_M_Values_Need_Vertex_Counts:
		fmt.sbprintf(
			b,
			"v2 geometry layout %s gives no per-feature vertex count, so it cannot carry m-values",
			string(e),
		)
	case Mlt_Error_Empty_M_Value_Section:
		strings.write_string(b, "the v2 layer header byte claims an m-value section, but it holds no columns")
	case Mlt_Error_M_Value_Implicit_Count:
		fmt.sbprintf(
			b,
			"m-value column %s has no implied count, so its leading stream must write one: encoding byte 0x%02X",
			e.name,
			e.byte,
		)
	case Mlt_Error_Invalid_M_Value_Scope:
		fmt.sbprintf(b, "m-value scope byte %d is reserved: only 0 (vertex) and 1 (triangle) are defined", u8(e))
	case Mlt_Error_Invalid_Z_Code:
		fmt.sbprintf(b, "z byte %d sets a bit above bit 3", u8(e))
	case Mlt_Error_Mesh_In_Types_Stream:
		fmt.sbprintf(
			b,
			"a types stream names geometry type Mesh for feature %d, which only a Meshes layer's header byte may name",
			int(e),
		)
	case Mlt_Error_Mesh_Layout_Mismatch:
		strings.write_string(b, "uniform geometry type ")
		if type, ok := e.type.?; ok {
			fmt.sbprintf(b, "Some(%s)", geometry_type_debug_names[type])
		} else {
			strings.write_string(b, "None")
		}
		fmt.sbprintf(
			b,
			" cannot go with geometry layout %s: a Mesh needs the Meshes layout, which holds nothing else",
			e.layout,
		)
	case Mlt_Error_Uniform_Type_Outside_Layout:
		fmt.sbprintf(
			b,
			"uniform geometry type %s needs topology streams the %s layout does not have",
			geometry_type_debug_names[e.type],
			e.layout,
		)
	case Mlt_Error_Mesh_Without_Z:
		strings.write_string(b, "a mesh needs (x, y, z) vertices, so its layer needs a z step")
	case Mlt_Error_Vertex_Dictionary_Not_Morton:
		fmt.sbprintf(b, "the vertex stream of a %s layout must be Morton coded", string(e))
	case Mlt_Error_Feature_Count_Above_I32_Max:
		fmt.sbprintf(b, "feature count %d is above the 2^31 - 1 features a layer can hold", u32(e))
	case Mlt_Error_Vertices_Not_Predicted:
		fmt.sbprintf(b, "the vertex stream of a %s layout must be Predicted", string(e))
	case Mlt_Error_Mesh_Vertex_Count_Mismatch:
		fmt.sbprintf(
			b,
			"the geo lengths of a Meshes layer sum to %d vertices, but its vertex stream holds %d",
			e.expected,
			e.actual,
		)
	case Mlt_Error_Mesh_Geo_Length_Count:
		fmt.sbprintf(
			b,
			"a Meshes layer of %d features holds %d geo lengths, not one per feature",
			e.expected,
			e.actual,
		)
	case Mlt_Error_Mesh_Triangle_Outside_Run:
		fmt.sbprintf(
			b,
			"a triangle of mesh feature %d names vertex %d, outside the feature's run %d..%d",
			e.feature,
			e.vertex,
			e.start,
			e.end,
		)
	case Mlt_Error_Duplicate_Field_Name:
		fmt.sbprintf(b, "duplicate field name in a struct node: %s", string(e))
	case Mlt_Error_Empty_Struct_Node:
		strings.write_string(b, "a struct node holds no fields")
	case Mlt_Error_Nested_Too_Deep:
		fmt.sbprintf(b, "a nested column is %d levels deep, more than the 8 the format allows", int(e))
	case Mlt_Error_Nested_Implicit_Count:
		fmt.sbprintf(
			b,
			"nested node %s has no implied count, so its leading stream must write one: encoding byte 0x%02X",
			e.name,
			e.byte,
		)
	case Mlt_Error_Parsing_Bit_Width:
		fmt.sbprintf(b, "bit-packed stream width %d is outside 1..=32", u32(e))
	case Mlt_Error_Malformed_Triangles:
		fmt.sbprintf(b, "triangle trees are malformed: %s", string(e))
	case Mlt_Error_Tree_Vertex_Out_Of_Bounds:
		fmt.sbprintf(b, "triangle tree names vertex %d of a layer with %d vertices", e.vertex, e.count)
	case Mlt_Error_Front_Coded_Odd_Length_Count:
		fmt.sbprintf(
			b,
			"front-coded lengths stream holds a prefix and a suffix length per entry, so its %d values cannot be split in two",
			int(e),
		)
	case Mlt_Error_Front_Coded_Prefix_Too_Long:
		fmt.sbprintf(
			b,
			"front-coded entry %d shares %d bytes with a predecessor of only %d",
			e.index,
			e.shared,
			e.available,
		)
	case Mlt_Error_Front_Coded_Suffix_Out_Of_Bounds:
		fmt.sbprintf(
			b,
			"front-coded entry %d needs %d suffix bytes, but %d remain in the blob",
			e.index,
			e.needed,
			e.available,
		)
	case Mlt_Error_Front_Coded_Trailing_Suffix_Bytes:
		fmt.sbprintf(b, "front-coded dictionary leaves %d suffix bytes after its last entry", int(e))
	case Mlt_Error_Fast_Pfor:
		strings.write_string(b, "FastPFor error: ")
		fastpfor.fast_pfor_error_format(b, fastpfor.Fast_PFor_Error(e))
	case Io_Error:
		io_error_format(b, e)
	case serde_json.Error:
		strings.write_string(b, "Serde JSON error: ")
		serde_json.error_format(b, e)
	case Mlt_Error_Try_From_Int_Error:
		fmt.sbprintf(
			b,
			"integer conversion error: number too %s to fit in target type",
			"small" if e.too_small else "large",
		)
	case Mlt_Error_Try_From_Primitive:
		fmt.sbprintf(
			b,
			"num_enum conversion error: No discriminant in enum `GeometryType` matches the value `%d`",
			u8(e),
		)
	case Mlt_Error_Utf8:
		strings.write_string(b, "UTF-8 decode error: ")
		support.utf8_error_format(b, support.Utf8_Error(e))
	case Mlt_Error_From_Utf8:
		strings.write_string(b, "UTF-8 decode error: ")
		support.utf8_error_format(b, support.Utf8_Error(e))
	case Mlt_Error_Mvt:
		strings.write_string(b, "MVT error: ")
		fast_mvt.mvt_error_format(b, fast_mvt.Mvt_Error(e))
	case Mlt_Error_Mvt_Json_Value:
		strings.write_string(b, "MVT JSON value error: ")
		fast_mvt.mvt_json_value_error_format(b, fast_mvt.Mvt_Json_Value_Error(e))
	}
}

// `Mlt_Error_Integer_Overflow` unless `ok`.
maybe_or_overflow :: #force_inline proc(value: $T, ok: bool) -> (T, Mlt_Error) {
	if !ok {
		return value, Mlt_Error_Integer_Overflow{}
	}
	return value, nil
}

// `Mlt_Error_Invalid_Decoding_Stream_Size` unless `actual == expected`.
@(private)
fail_if_invalid_stream_size :: #force_inline proc(actual, expected: int) -> Mlt_Error {
	if actual == expected {
		return nil
	}
	return Mlt_Error_Invalid_Decoding_Stream_Size{actual, expected}
}

// `Mlt_Error_Try_From_Int_Error` unless `ok`, for a conversion that can only
// overflow the target's maximum.
@(private)
try_from_int :: #force_inline proc(value: $T, ok: bool) -> (T, Mlt_Error) where intrinsics.type_is_integer(T) {
	if !ok {
		return value, Mlt_Error_Try_From_Int_Error{}
	}
	return value, nil
}
