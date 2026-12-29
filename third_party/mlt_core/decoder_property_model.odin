package mln_third_party_mlt_core

import "core:mem"

// Property column representation of a lazily decoded layer: either raw bytes
// or decoded, in a `Lazy_Parsed` union. A decoded layer holds
// `Parsed_Property` directly (no union wrapper).
Property :: Lazy_Parsed(Raw_Property, Parsed_Property)

// Raw scalar column (bool, integer, or float) as read directly from the tile.
Raw_Scalar :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:     string,
	presence: Raw_Presence,
	data:     Raw_Stream,
}

// Raw float column as read directly from the tile.
// Its encoding says how to read its one data stream.
Raw_Floats :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:     string,
	presence: Raw_Presence,
	encoding: Raw_Floats_Encoding,
}

// A column stored as one data stream.
@(private, require_results)
raw_floats_single :: proc(name: string, presence: Raw_Presence, data: Raw_Stream) -> Raw_Floats {
	return Raw_Floats{name = name, presence = presence, encoding = Raw_Floats_Encoding(data)}
}

// Raw encoding payload for a float column.
//
// One data stream, whose own logical encoding says how to read it.
Raw_Floats_Encoding :: distinct Raw_Stream

// Raw string column as read directly from the tile.
Raw_Strings :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:     string,
	presence: Raw_Presence,
	encoding: Raw_Strings_Encoding,
}

// Raw encoding payload for a string column (plain, dictionary, or FSST variants).
//
// The streams are in the order of the wire.
Raw_Strings_Encoding :: union #no_nil {
	// Plain: length stream + data stream
	Raw_Plain_Data,
	// Dictionary: lengths + offsets + dictionary data
	Raw_Strings_Encoding_Dictionary,
	// FSST plain (4 streams): symbol lengths, symbol table, value lengths,
	// compressed corpus. No offsets.
	Raw_Fsst_Data,
	// FSST dictionary (5 streams): symbol lengths, symbol table, value lengths, compressed corpus, offsets.
	Raw_Strings_Encoding_Fsst_Dictionary,
}

Raw_Strings_Encoding_Dictionary :: struct {
	plain_data: Raw_Plain_Data,
	offsets:    Raw_Stream,
	dict:       Dict_Layout,
}

Raw_Strings_Encoding_Fsst_Dictionary :: struct {
	fsst_data: Raw_Fsst_Data,
	offsets:   Raw_Stream,
	dict:      Dict_Layout,
}

// How a dictionary's entries sit in its blob.
Dict_Layout :: enum u8 {
	// Entries back to back, the lengths stream holding one length each.
	Plain,
}

// Raw encoding payload for a `Shared_Dict` column.
//
// Unlike `Raw_Strings_Encoding`, shared dictionaries do NOT have their own
// offset stream. Instead, each child column has its own offset stream that
// references the shared dictionary. This is why neither variant here has
// offsets.
Raw_Shared_Dict_Encoding :: union #no_nil {
	// Plain shared dict (2 streams): lengths + data.
	Raw_Plain_Data,
	// FSST plain shared dict (4 streams): symbol lengths, symbol table,
	// lengths, corpus.
	Raw_Fsst_Data,
}

// Raw shared-dictionary column as read directly from the tile.
Raw_Shared_Dict :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:     string,
	encoding: Raw_Shared_Dict_Encoding,
	dict:     Dict_Layout,
	// Owned array; the items borrow the tile bytes.
	children: [dynamic]Raw_Shared_Dict_Item,
}

// Raw property data as read directly from the tile.
Raw_Property :: union #no_nil {
	Raw_Property_Bool,
	Raw_Property_I8,
	Raw_Property_U8,
	Raw_Property_I32,
	Raw_Property_U32,
	Raw_Property_I64,
	Raw_Property_U64,
	Raw_Property_F32,
	Raw_Property_F64,
	Raw_Strings,
	Raw_Shared_Dict,
}

Raw_Property_Bool :: distinct Raw_Scalar
Raw_Property_I8 :: distinct Raw_Scalar
Raw_Property_U8 :: distinct Raw_Scalar
Raw_Property_I32 :: distinct Raw_Scalar
Raw_Property_U32 :: distinct Raw_Scalar
Raw_Property_I64 :: distinct Raw_Scalar
Raw_Property_U64 :: distinct Raw_Scalar
Raw_Property_F32 :: distinct Raw_Floats
Raw_Property_F64 :: distinct Raw_Floats

// Frees what the column owns: a shared dictionary's child array.
raw_property_destroy :: proc(self: ^Raw_Property) {
	if dict, ok := &self.(Raw_Shared_Dict); ok {
		delete(dict.children)
	}
	self^ = {}
}

// Parsed property values in a typed union form.
Parsed_Property :: union #no_nil {
	Parsed_Scalar(bool),
	Parsed_Scalar(i8),
	Parsed_Scalar(u8),
	Parsed_Scalar(i32),
	Parsed_Scalar(u32),
	Parsed_Scalar(i64),
	Parsed_Scalar(u64),
	Parsed_Scalar(f32),
	Parsed_Scalar(f64),
	Parsed_Strings,
	Parsed_Shared_Dict,
}

// Frees what the column owns.
parsed_property_destroy :: proc(self: ^Parsed_Property) {
	switch &v in self {
	case Parsed_Scalar(bool):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(i8):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(u8):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(i32):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(u32):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(i64):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(u64):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(f32):
		present_values_destroy(&v.presence)
	case Parsed_Scalar(f64):
		present_values_destroy(&v.presence)
	case Parsed_Strings:
		parsed_strings_destroy(&v)
	case Parsed_Shared_Dict:
		parsed_shared_dict_destroy(&v)
	}
}

// Decoded scalar property column (bool, integer, or float).
//
// `presence` carries which features have a value and the values themselves; the
// `Present_Values` procs take `&column.presence`.
Parsed_Scalar :: struct($T: typeid) {
	// Borrowed: valid until the tile bytes are freed.
	name:           string,
	using presence: Present_Values(T),
}

// Per-feature byte range into a shared dictionary corpus.
//
// `start` and `end` are signed byte offsets into the corpus string.
// The sentinel value `DICT_RANGE_NULL` (`-1, -1`) indicates a NULL (absent) entry.
// Equal `start` and `end` indicate an empty string.
Dict_Range :: struct {
	start: i32,
	end:   i32,
}

// Sentinel value indicating a NULL (absent) entry.
DICT_RANGE_NULL :: Dict_Range {
	start = -1,
	end   = -1,
}

// A single sub-property within a shared dictionary parsed value.
Parsed_Shared_Dict_Item :: struct {
	// The suffix name of this sub-property (appended to parent struct name).
	// Borrowed: valid until the tile bytes are freed.
	suffix: string,
	// Per-feature byte ranges into the parsed shared corpus. Non-null entries
	// indicate a present string stored as `shared_dict.data[start:end]`.
	// `DICT_RANGE_NULL` indicates a NULL value. Equal `start` and `end`
	// indicate an empty string.
	ranges: [dynamic]Dict_Range,
}

// Parsed string values for a single property.
//
// Two columns are equal when they hold the same values, whether coded or not.
Parsed_Strings :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:       string,
	// Per-feature cumulative end offsets into `data`.
	// Non-negative values indicate a present string and store its exclusive
	// end offset in `data`.
	// Negative values indicate NULL and encode the current offset as `-end-1`,
	// which is equivalent to `~end` in two's-complement form,
	// so the next item can still recover its start offset without scanning back
	// to the previous non-null value. This allows even the first item to be NULL.
	// In other words, if `lengths == [5, 5, -6, 8]`, then the strings are:
	// ```
	// data[0..5], // 0th string
	// data[5..5], // 1st string is empty
	// NULL,       // 2nd string, offset stays 5 because -6 == -5-1
	// data[5..8], // 3rd string
	// ```
	lengths:    [dynamic]i32,
	// Borrows the tile bytes unless `data_owned` is set, when `allocator` owns
	// it.
	data:       string,
	data_owned: bool,
	// For a dictionary-coded column, the entry each value names, or
	// `PARSED_STRINGS_NULL_CODE` for a null. `lengths` and `data` then hold the dictionary,
	// one present entry each, so that the values are never copied out of it.
	codes:      Maybe([dynamic]u32),
	allocator:  mem.Allocator,
}

// Frees what the column owns.
parsed_strings_destroy :: proc(self: ^Parsed_Strings) {
	delete(self.lengths)
	if self.data_owned {
		delete(self.data, self.allocator)
	}
	if codes, ok := self.codes.?; ok {
		delete(codes)
	}
	self^ = {}
}

// Parsed shared dictionary payload shared by one or more child string properties.
Parsed_Shared_Dict :: struct {
	// Borrowed: valid until the tile bytes are freed.
	prefix:     string,
	// Borrows the tile bytes unless `data_owned` is set, when `allocator` owns
	// it.
	data:       string,
	data_owned: bool,
	items:      [dynamic]Parsed_Shared_Dict_Item,
	allocator:  mem.Allocator,
}

// Frees what the column owns.
parsed_shared_dict_destroy :: proc(self: ^Parsed_Shared_Dict) {
	if self.data_owned {
		delete(self.data, self.allocator)
	}
	for item in self.items {
		delete(item.ranges)
	}
	delete(self.items)
	self^ = {}
}

// A single child field within a `Shared_Dict` raw column
Raw_Shared_Dict_Item :: struct {
	// Borrowed: valid until the tile bytes are freed.
	name:     string,
	presence: Raw_Presence,
	data:     Raw_Stream,
}

// Raw plain data (length stream + data stream) borrowed from input bytes.
Raw_Plain_Data :: struct {
	lengths: Raw_Stream,
	data:    Raw_Stream,
}

// Raw FSST-compressed data (4 streams) borrowed from input bytes.
Raw_Fsst_Data :: struct {
	symbol_lengths: Raw_Stream,
	symbol_table:   Raw_Stream,
	lengths:        Raw_Stream,
	corpus:         Raw_Stream,
}

// Raw presence/nullability data for a column.
//
// `All_Present` represents a non-optional column; the other variant encodes
// presence in a layer-format-specific way. Decode through
// `raw_presence_decode_bits` instead of switching on it.
Raw_Presence :: union #no_nil {
	// Non-optional column - every feature has a value; nothing is stored.
	Raw_Presence_All_Present,
	// Tag `0x01`: bool-RLE presence stream with a full stream header.
	Raw_Stream,
}

Raw_Presence_All_Present :: struct {}

// Whether this column carries presence data (some features may be null).
@(private, require_results)
raw_presence_is_optional :: proc(self: ^Raw_Presence) -> bool {
	_, all_present := self.(Raw_Presence_All_Present)
	return !all_present
}
