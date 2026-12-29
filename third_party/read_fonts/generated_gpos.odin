package mln_third_party_read_fonts

// The 'GPOS' header, its lookups, value formats and anchors, and single, pair
// and cursive positioning. The mark attachment and extension subtables are in
// generated_gpos_2.odin.

import "base:intrinsics"
import "core:strings"
import font_types "mln:third_party/font_types"

gpos_min_byte_range :: proc(self: ^Gpos) -> Range(int) {
	return {0, gpos_lookup_list_offset_byte_range(self).end}
}

gpos_min_table_bytes :: proc(self: ^Gpos) -> []u8 {
	data, _ := font_data_slice(gpos_offset_data(self), gpos_min_byte_range(self))
	return data.bytes
}

GPOS_TAG :: font_types.Tag{'G', 'P', 'O', 'S'}

// impl(TopLevelTable)
gpos_tag :: proc($T: typeid) -> font_types.Tag where T == Gpos {
	return GPOS_TAG
}

// impl(FontRead)
gpos_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Gpos {
	table_data := table_data_read(Gpos_Fixed_Header, data, GPOS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Gpos_Fixed_Header :: struct {
	version:             font_types.Big_Endian(font_types.Major_Minor),
	script_list_offset:  font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	feature_list_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	lookup_list_offset:  font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
}

#assert(size_of(Gpos_Fixed_Header) <= GPOS_MIN_SIZE)
#assert(align_of(Gpos_Fixed_Header) == 1)

// [Class Definition Table Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#class-definition-table-format-1)
// [GPOS Version 1.0](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#gpos-header)
Gpos :: struct {
	data: font_types.Table_Data(Gpos_Fixed_Header),
}

GPOS_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
gpos_offset_data :: #force_inline proc(self: ^Gpos) -> Font_Data {
	return {self.data.data}
}

// The major and minor version of the GPOS table, as a tuple (u16, u16)
gpos_version :: proc(self: ^Gpos) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Offset to ScriptList table, from beginning of GPOS table
gpos_script_list_offset :: proc(self: ^Gpos) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).script_list_offset)
}

// Offset to FeatureList table, from beginning of GPOS table
gpos_feature_list_offset :: proc(self: ^Gpos) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).feature_list_offset)
}

// Offset to LookupList table, from beginning of GPOS table
gpos_lookup_list_offset :: proc(self: ^Gpos) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lookup_list_offset)
}

gpos_feature_variations_offset :: proc(self: ^Gpos) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gpos_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gpos_feature_variations_offset_byte_range(self),
	)
}

// Attempt to resolve `gpos_feature_variations_offset`.
//
// `ok` is false when the offset is absent or null.
gpos_feature_variations :: proc(self: ^Gpos) -> (value: Feature_Variations, err: Read_Error, ok: bool) {
	data := gpos_offset_data(self)
	offset := gpos_feature_variations_offset(self) or_return
	return nullable_resolve(offset, Feature_Variations, data)
}

// 32-bit offset to ScriptList, taking precedence when nonzero.
gpos_script_list2_offset :: proc(self: ^Gpos) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gpos_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gpos_script_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gpos_script_list2_offset`.
//
// `ok` is false when the offset is absent or null.
gpos_script_list2 :: proc(self: ^Gpos) -> (value: Script_List, err: Read_Error, ok: bool) {
	data := gpos_offset_data(self)
	offset := gpos_script_list2_offset(self) or_return
	return nullable_resolve(offset, Script_List, data)
}

// 32-bit offset to FeatureList, taking precedence when nonzero.
gpos_feature_list2_offset :: proc(self: ^Gpos) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gpos_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gpos_feature_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gpos_feature_list2_offset`.
//
// `ok` is false when the offset is absent or null.
gpos_feature_list2 :: proc(self: ^Gpos) -> (value: Feature_List, err: Read_Error, ok: bool) {
	data := gpos_offset_data(self)
	offset := gpos_feature_list2_offset(self) or_return
	return nullable_resolve(offset, Feature_List, data)
}

// 32-bit offset to LookupList2, taking precedence when nonzero.
gpos_lookup_list2_offset :: proc(self: ^Gpos) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gpos_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gpos_lookup_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gpos_lookup_list2_offset`.
//
// `ok` is false when the offset is absent or null.
gpos_lookup_list2 :: proc(self: ^Gpos) -> (value: Position_Lookup_List2, err: Read_Error, ok: bool) {
	data := gpos_offset_data(self)
	offset := gpos_lookup_list2_offset(self) or_return
	return nullable_resolve(offset, Position_Lookup_List2, data)
}

gpos_version_byte_range :: proc(self: ^Gpos) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

gpos_script_list_offset_byte_range :: proc(self: ^Gpos) -> Range(int) {
	start := gpos_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gpos_feature_list_offset_byte_range :: proc(self: ^Gpos) -> Range(int) {
	start := gpos_script_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gpos_lookup_list_offset_byte_range :: proc(self: ^Gpos) -> Range(int) {
	start := gpos_feature_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gpos_feature_variations_offset_byte_range :: proc(self: ^Gpos) -> Range(int) {
	start := gpos_lookup_list_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gpos_version(self), 1, 1) else start
	return {start, end}
}

gpos_script_list2_offset_byte_range :: proc(self: ^Gpos) -> Range(int) {
	start := gpos_feature_variations_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gpos_version(self), 1, 2) else start
	return {start, end}
}

gpos_feature_list2_offset_byte_range :: proc(self: ^Gpos) -> Range(int) {
	start := gpos_script_list2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gpos_version(self), 1, 2) else start
	return {start, end}
}

gpos_lookup_list2_offset_byte_range :: proc(self: ^Gpos) -> Range(int) {
	start := gpos_feature_list2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gpos_version(self), 1, 2) else start
	return {start, end}
}

#assert(GPOS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A [GPOS Lookup](https://learn.microsoft.com/en-us/typography/opentype/spec/gpos#gsubLookupTypeEnum) subtable.
//
// The variants are distinct `Layout_Lookup`s, one per lookup type. A
// `Layout_Lookup` doesn't know the type of its subtables:
// `layout_lookup_subtables` takes it.
Position_Lookup :: union #no_nil {
	Position_Lookup_Single,
	Position_Lookup_Pair,
	Position_Lookup_Cursive,
	Position_Lookup_Mark_To_Base,
	Position_Lookup_Mark_To_Lig,
	Position_Lookup_Mark_To_Mark,
	Position_Lookup_Contextual,
	Position_Lookup_Chain_Contextual,
	Position_Lookup_Extension,
}

// A lookup of `Single_Pos` subtables.
Position_Lookup_Single :: distinct Layout_Lookup
// A lookup of `Pair_Pos` subtables.
Position_Lookup_Pair :: distinct Layout_Lookup
// A lookup of `Cursive_Pos` subtables.
Position_Lookup_Cursive :: distinct Layout_Lookup
// A lookup of `Mark_Base_Pos` subtables.
Position_Lookup_Mark_To_Base :: distinct Layout_Lookup
// A lookup of `Mark_Lig_Pos` subtables.
Position_Lookup_Mark_To_Lig :: distinct Layout_Lookup
// A lookup of `Mark_Mark_Pos` subtables.
Position_Lookup_Mark_To_Mark :: distinct Layout_Lookup
// A lookup of `Position_Sequence_Context` subtables.
Position_Lookup_Contextual :: distinct Layout_Lookup
// A lookup of `Position_Chain_Context` subtables.
Position_Lookup_Chain_Contextual :: distinct Layout_Lookup
// A lookup of `Gpos_Extension_Subtable` subtables.
Position_Lookup_Extension :: distinct Layout_Lookup

// impl(FontRead)
position_lookup_read_with_args :: proc(
	$T: typeid,
	bytes_: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Position_Lookup {
	discriminant := layout_lookup_read_discriminant(bytes_) or_return
	switch discriminant {
	case 1:
		return Position_Lookup_Single(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 2:
		return Position_Lookup_Pair(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 3:
		return Position_Lookup_Cursive(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 4:
		return Position_Lookup_Mark_To_Base(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 5:
		return Position_Lookup_Mark_To_Lig(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 6:
		return Position_Lookup_Mark_To_Mark(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 7:
		return Position_Lookup_Contextual(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 8:
		return Position_Lookup_Chain_Contextual(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case 9:
		return Position_Lookup_Extension(font_read_read(Layout_Lookup, bytes_) or_return), nil
	case:
		return {}, Read_Error_Invalid_Format(i64(discriminant))
	}
}

// Return the inner table, removing the specific generics.
//
// This lets us return a single concrete type we can call methods on.
@(private)
position_lookup_of_unit_type :: proc(self: ^Position_Lookup) -> Layout_Lookup {
	switch inner in self {
	case Position_Lookup_Single:
		return Layout_Lookup(inner)
	case Position_Lookup_Pair:
		return Layout_Lookup(inner)
	case Position_Lookup_Cursive:
		return Layout_Lookup(inner)
	case Position_Lookup_Mark_To_Base:
		return Layout_Lookup(inner)
	case Position_Lookup_Mark_To_Lig:
		return Layout_Lookup(inner)
	case Position_Lookup_Mark_To_Mark:
		return Layout_Lookup(inner)
	case Position_Lookup_Contextual:
		return Layout_Lookup(inner)
	case Position_Lookup_Chain_Contextual:
		return Layout_Lookup(inner)
	case Position_Lookup_Extension:
		return Layout_Lookup(inner)
	}
	return {}
}

// One flag of `Value_Format`, at its bit position.
Value_Format_Flag :: enum u16 {
	// Includes horizontal adjustment for placement
	X_Placement        = 0,
	// Includes vertical adjustment for placement
	Y_Placement        = 1,
	// Includes horizontal adjustment for advance
	X_Advance          = 2,
	// Includes vertical adjustment for advance
	Y_Advance          = 3,
	// Includes Device table (non-variable font) / VariationIndex
	// table (variable font) for horizontal placement
	X_Placement_Device = 4,
	// Includes Device table (non-variable font) / VariationIndex
	// table (variable font) for vertical placement
	Y_Placement_Device = 5,
	// Includes Device table (non-variable font) / VariationIndex
	// table (variable font) for horizontal advance
	X_Advance_Device   = 6,
	// Includes Device table (non-variable font) / VariationIndex
	// table (variable font) for vertical advance
	Y_Advance_Device   = 7,
}

// The fields that a `Value_Record` has.
Value_Format :: bit_set[Value_Format_Flag;u16]

#assert(size_of(Value_Format) == size_of(u16))

// Returns the set containing all flags.
VALUE_FORMAT_ALL :: Value_Format {
	.X_Placement,
	.Y_Placement,
	.X_Advance,
	.Y_Advance,
	.X_Placement_Device,
	.Y_Placement_Device,
	.X_Advance_Device,
	.Y_Advance_Device,
}

// Convert from underlying bit representation, unless that
// representation contains bits that do not correspond to a flag.
value_format_from_bits :: proc "contextless" (bits_: u16) -> (format: Value_Format, ok: bool) {
	if (bits_ & ~transmute(u16)VALUE_FORMAT_ALL) == 0 {
		return transmute(Value_Format)bits_, true
	}
	return {}, false
}

// The defined flags of `bits_`; its other bits are dropped.
value_format_from_bits_truncate :: #force_inline proc "contextless" (bits_: u16) -> Value_Format {
	return transmute(Value_Format)(bits_ & transmute(u16)VALUE_FORMAT_ALL)
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
value_format_debug_format :: proc(b: ^strings.Builder, self: Value_Format) {
	Member :: struct {
		name:  string,
		value: Value_Format,
	}
	members := [?]Member {
		{"X_PLACEMENT", {.X_Placement}},
		{"Y_PLACEMENT", {.Y_Placement}},
		{"X_ADVANCE", {.X_Advance}},
		{"Y_ADVANCE", {.Y_Advance}},
		{"X_PLACEMENT_DEVICE", {.X_Placement_Device}},
		{"Y_PLACEMENT_DEVICE", {.Y_Placement_Device}},
		{"X_ADVANCE_DEVICE", {.X_Advance_Device}},
		{"Y_ADVANCE_DEVICE", {.Y_Advance_Device}},
	}
	first := true
	for member in members {
		if self >= member.value {
			if !first {
				strings.write_string(b, " | ")
			}
			first = false
			strings.write_string(b, member.name)
		}
	}
	if first {
		strings.write_string(b, "(empty)")
	}
}

value_format_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == Value_Format {
	return value_format_from_bits_truncate(font_types.u16_from_raw(u16, raw))
}

// [Anchor Tables](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#anchor-tables)
// position one glyph with respect to another.
Anchor_Table :: union #no_nil {
	Anchor_Format1,
	Anchor_Format2,
	Anchor_Format3,
}

// Format identifier, = 1
anchor_table_anchor_format :: proc(self: ^Anchor_Table) -> u16 {
	switch &item in self {
	case Anchor_Format1:
		return anchor_format1_anchor_format(&item)
	case Anchor_Format2:
		return anchor_format2_anchor_format(&item)
	case Anchor_Format3:
		return anchor_format3_anchor_format(&item)
	}
	return 0
}

// Horizontal value, in design units
anchor_table_x_coordinate :: proc(self: ^Anchor_Table) -> i16 {
	switch &item in self {
	case Anchor_Format1:
		return anchor_format1_x_coordinate(&item)
	case Anchor_Format2:
		return anchor_format2_x_coordinate(&item)
	case Anchor_Format3:
		return anchor_format3_x_coordinate(&item)
	}
	return 0
}

// Vertical value, in design units
anchor_table_y_coordinate :: proc(self: ^Anchor_Table) -> i16 {
	switch &item in self {
	case Anchor_Format1:
		return anchor_format1_y_coordinate(&item)
	case Anchor_Format2:
		return anchor_format2_y_coordinate(&item)
	case Anchor_Format3:
		return anchor_format3_y_coordinate(&item)
	}
	return 0
}

// impl(FontRead)
anchor_table_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Anchor_Table {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case ANCHOR_FORMAT1_FORMAT:
		return font_read_read(Anchor_Format1, data) or_return, nil
	case ANCHOR_FORMAT2_FORMAT:
		return font_read_read(Anchor_Format2, data) or_return, nil
	case ANCHOR_FORMAT3_FORMAT:
		return font_read_read(Anchor_Format3, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

anchor_table_min_byte_range :: proc(self: ^Anchor_Table) -> Range(int) {
	switch &item in self {
	case Anchor_Format1:
		return anchor_format1_min_byte_range(&item)
	case Anchor_Format2:
		return anchor_format2_min_byte_range(&item)
	case Anchor_Format3:
		return anchor_format3_min_byte_range(&item)
	}
	return {}
}

anchor_format1_min_byte_range :: proc(self: ^Anchor_Format1) -> Range(int) {
	return {0, anchor_format1_y_coordinate_byte_range(self).end}
}

// impl(FontRead)
anchor_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Anchor_Format1 {
	table_data := table_data_read(Anchor_Format1_Fixed_Header, data, ANCHOR_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Anchor_Format1_Fixed_Header :: struct {
	anchor_format: font_types.Big_Endian(u16),
	x_coordinate:  font_types.Big_Endian(i16),
	y_coordinate:  font_types.Big_Endian(i16),
}

#assert(size_of(Anchor_Format1_Fixed_Header) <= ANCHOR_FORMAT1_MIN_SIZE)
#assert(align_of(Anchor_Format1_Fixed_Header) == 1)

// [Anchor Table Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#anchor-table-format-1-design-units): Design Units
Anchor_Format1 :: struct {
	data: font_types.Table_Data(Anchor_Format1_Fixed_Header),
}

ANCHOR_FORMAT1_FORMAT :: u16(1)

ANCHOR_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(i16) + size_of(i16)

// Format identifier, = 1
anchor_format1_anchor_format :: proc(self: ^Anchor_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).anchor_format)
}

// Horizontal value, in design units
anchor_format1_x_coordinate :: proc(self: ^Anchor_Format1) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_coordinate)
}

// Vertical value, in design units
anchor_format1_y_coordinate :: proc(self: ^Anchor_Format1) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_coordinate)
}

anchor_format1_anchor_format_byte_range :: proc(self: ^Anchor_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

anchor_format1_x_coordinate_byte_range :: proc(self: ^Anchor_Format1) -> Range(int) {
	start := anchor_format1_anchor_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

anchor_format1_y_coordinate_byte_range :: proc(self: ^Anchor_Format1) -> Range(int) {
	start := anchor_format1_x_coordinate_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

#assert(ANCHOR_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

anchor_format2_min_byte_range :: proc(self: ^Anchor_Format2) -> Range(int) {
	return {0, anchor_format2_anchor_point_byte_range(self).end}
}

// impl(FontRead)
anchor_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Anchor_Format2 {
	table_data := table_data_read(Anchor_Format2_Fixed_Header, data, ANCHOR_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Anchor_Format2_Fixed_Header :: struct {
	anchor_format: font_types.Big_Endian(u16),
	x_coordinate:  font_types.Big_Endian(i16),
	y_coordinate:  font_types.Big_Endian(i16),
	anchor_point:  font_types.Big_Endian(u16),
}

#assert(size_of(Anchor_Format2_Fixed_Header) <= ANCHOR_FORMAT2_MIN_SIZE)
#assert(align_of(Anchor_Format2_Fixed_Header) == 1)

// [Anchor Table Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#anchor-table-format-2-design-units-plus-contour-point): Design Units Plus Contour Point
Anchor_Format2 :: struct {
	data: font_types.Table_Data(Anchor_Format2_Fixed_Header),
}

ANCHOR_FORMAT2_FORMAT :: u16(2)

ANCHOR_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(i16) + size_of(i16) + size_of(u16)

// Format identifier, = 2
anchor_format2_anchor_format :: proc(self: ^Anchor_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).anchor_format)
}

// Horizontal value, in design units
anchor_format2_x_coordinate :: proc(self: ^Anchor_Format2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_coordinate)
}

// Vertical value, in design units
anchor_format2_y_coordinate :: proc(self: ^Anchor_Format2) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_coordinate)
}

// Index to glyph contour point
anchor_format2_anchor_point :: proc(self: ^Anchor_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).anchor_point)
}

anchor_format2_anchor_format_byte_range :: proc(self: ^Anchor_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

anchor_format2_x_coordinate_byte_range :: proc(self: ^Anchor_Format2) -> Range(int) {
	start := anchor_format2_anchor_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

anchor_format2_y_coordinate_byte_range :: proc(self: ^Anchor_Format2) -> Range(int) {
	start := anchor_format2_x_coordinate_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

anchor_format2_anchor_point_byte_range :: proc(self: ^Anchor_Format2) -> Range(int) {
	start := anchor_format2_y_coordinate_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(ANCHOR_FORMAT2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

anchor_format3_min_byte_range :: proc(self: ^Anchor_Format3) -> Range(int) {
	return {0, anchor_format3_y_device_offset_byte_range(self).end}
}

// impl(FontRead)
anchor_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Anchor_Format3 {
	table_data := table_data_read(Anchor_Format3_Fixed_Header, data, ANCHOR_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Anchor_Format3_Fixed_Header :: struct {
	anchor_format:   font_types.Big_Endian(u16),
	x_coordinate:    font_types.Big_Endian(i16),
	y_coordinate:    font_types.Big_Endian(i16),
	x_device_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	y_device_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
}

#assert(size_of(Anchor_Format3_Fixed_Header) <= ANCHOR_FORMAT3_MIN_SIZE)
#assert(align_of(Anchor_Format3_Fixed_Header) == 1)

// [Anchor Table Format 3](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#anchor-table-format-3-design-units-plus-device-or-variationindex-tables): Design Units Plus Device or VariationIndex Tables
Anchor_Format3 :: struct {
	data: font_types.Table_Data(Anchor_Format3_Fixed_Header),
}

ANCHOR_FORMAT3_FORMAT :: u16(3)

ANCHOR_FORMAT3_MIN_SIZE ::
	size_of(u16) + size_of(i16) + size_of(i16) + size_of(font_types.Offset16) + size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
anchor_format3_offset_data :: #force_inline proc(self: ^Anchor_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier, = 3
anchor_format3_anchor_format :: proc(self: ^Anchor_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).anchor_format)
}

// Horizontal value, in design units
anchor_format3_x_coordinate :: proc(self: ^Anchor_Format3) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_coordinate)
}

// Vertical value, in design units
anchor_format3_y_coordinate :: proc(self: ^Anchor_Format3) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_coordinate)
}

// Offset to Device table (non-variable font) / VariationIndex
// table (variable font) for X coordinate, from beginning of
// Anchor table (may be NULL)
anchor_format3_x_device_offset :: proc(self: ^Anchor_Format3) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_device_offset)
}

// Attempt to resolve `anchor_format3_x_device_offset`.
//
// `ok` is false for a null offset.
anchor_format3_x_device :: proc(
	self: ^Anchor_Format3,
) -> (
	value: Device_Or_Variation_Index,
	err: Read_Error,
	ok: bool,
) {
	data := anchor_format3_offset_data(self)
	return nullable_resolve(anchor_format3_x_device_offset(self), Device_Or_Variation_Index, data)
}

// Offset to Device table (non-variable font) / VariationIndex
// table (variable font) for Y coordinate, from beginning of
// Anchor table (may be NULL)
anchor_format3_y_device_offset :: proc(self: ^Anchor_Format3) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_device_offset)
}

// Attempt to resolve `anchor_format3_y_device_offset`.
//
// `ok` is false for a null offset.
anchor_format3_y_device :: proc(
	self: ^Anchor_Format3,
) -> (
	value: Device_Or_Variation_Index,
	err: Read_Error,
	ok: bool,
) {
	data := anchor_format3_offset_data(self)
	return nullable_resolve(anchor_format3_y_device_offset(self), Device_Or_Variation_Index, data)
}

anchor_format3_anchor_format_byte_range :: proc(self: ^Anchor_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

anchor_format3_x_coordinate_byte_range :: proc(self: ^Anchor_Format3) -> Range(int) {
	start := anchor_format3_anchor_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

anchor_format3_y_coordinate_byte_range :: proc(self: ^Anchor_Format3) -> Range(int) {
	start := anchor_format3_x_coordinate_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

anchor_format3_x_device_offset_byte_range :: proc(self: ^Anchor_Format3) -> Range(int) {
	start := anchor_format3_y_coordinate_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

anchor_format3_y_device_offset_byte_range :: proc(self: ^Anchor_Format3) -> Range(int) {
	start := anchor_format3_x_device_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

#assert(ANCHOR_FORMAT3_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

mark_array_min_byte_range :: proc(self: ^Mark_Array) -> Range(int) {
	return {0, mark_array_mark_records_byte_range(self).end}
}

mark_array_min_table_bytes :: proc(self: ^Mark_Array) -> []u8 {
	data, _ := font_data_slice(mark_array_offset_data(self), mark_array_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_array_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Array {
	table_data := table_data_read(Mark_Array_Fixed_Header, data, MARK_ARRAY_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Array_Fixed_Header :: struct {
	mark_count: font_types.Big_Endian(u16),
}

#assert(size_of(Mark_Array_Fixed_Header) <= MARK_ARRAY_MIN_SIZE)
#assert(align_of(Mark_Array_Fixed_Header) == 1)

// [Mark Array Table](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#mark-array-table)
Mark_Array :: struct {
	data: font_types.Table_Data(Mark_Array_Fixed_Header),
}

MARK_ARRAY_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
mark_array_offset_data :: #force_inline proc(self: ^Mark_Array) -> Font_Data {
	return {self.data.data}
}

// Number of MarkRecords
mark_array_mark_count :: proc(self: ^Mark_Array) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_count)
}

// Array of MarkRecords, ordered by corresponding glyphs in the
// associated mark Coverage table.
mark_array_mark_records :: proc(self: ^Mark_Array) -> []Mark_Record {
	range := mark_array_mark_records_byte_range(self)
	return font_data_read_array(mark_array_offset_data(self), Mark_Record, range) or_else nil
}

mark_array_mark_count_byte_range :: proc(self: ^Mark_Array) -> Range(int) {
	return {0, size_of(u16)}
}

mark_array_mark_records_byte_range :: proc(self: ^Mark_Array) -> Range(int) {
	mark_count := mark_array_mark_count(self)
	start := mark_array_mark_count_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(mark_count), size_of(Mark_Record)))
	return {start, end}
}

#assert(MARK_ARRAY_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Part of `Mark_Array`.
Mark_Record :: struct {
	// Class defined for the associated mark.
	mark_class:         font_types.Big_Endian(u16),
	// Offset to Anchor table, from beginning of MarkArray table.
	mark_anchor_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Mark_Record) == size_of(u16) + size_of(font_types.Offset16))
#assert(align_of(Mark_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Mark_Record))

// Class defined for the associated mark.
mark_record_mark_class :: proc(self: Mark_Record) -> u16 {
	return font_types.big_endian_get(self.mark_class)
}

// Offset to Anchor table, from beginning of MarkArray table.
mark_record_mark_anchor_offset :: proc(self: Mark_Record) -> font_types.Offset16 {
	return font_types.big_endian_get(self.mark_anchor_offset)
}

// Offset to Anchor table, from beginning of MarkArray table.
//
// `data` is the parent table's `offset_data`.
mark_record_mark_anchor :: proc(self: Mark_Record, data: Font_Data) -> (value: Anchor_Table, err: Read_Error) {
	return offset_resolve(mark_record_mark_anchor_offset(self), Anchor_Table, data)
}

// [Lookup Type 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#lookup-type-1-single-adjustment-positioning-subtable): Single Adjustment Positioning Subtable
//
// Its default is `single_pos_default`, a format 1 table, not the zero value.
Single_Pos :: union #no_nil {
	Single_Pos_Format1,
	Single_Pos_Format2,
	Single_Pos_Format3,
	Single_Pos_Format4,
}

single_pos_default :: proc() -> Single_Pos {
	return single_pos_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
single_pos_offset_data :: proc(self: ^Single_Pos) -> Font_Data {
	switch &item in self {
	case Single_Pos_Format1:
		return single_pos_format1_offset_data(&item)
	case Single_Pos_Format2:
		return single_pos_format2_offset_data(&item)
	case Single_Pos_Format3:
		return single_pos_format3_offset_data(&item)
	case Single_Pos_Format4:
		return single_pos_format4_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
single_pos_pos_format :: proc(self: ^Single_Pos) -> u16 {
	switch &item in self {
	case Single_Pos_Format1:
		return single_pos_format1_pos_format(&item)
	case Single_Pos_Format2:
		return single_pos_format2_pos_format(&item)
	case Single_Pos_Format3:
		return single_pos_format3_pos_format(&item)
	case Single_Pos_Format4:
		return single_pos_format4_pos_format(&item)
	}
	return 0
}

// Defines the types of data in the ValueRecord.
single_pos_value_format :: proc(self: ^Single_Pos) -> Value_Format {
	switch &item in self {
	case Single_Pos_Format1:
		return single_pos_format1_value_format(&item)
	case Single_Pos_Format2:
		return single_pos_format2_value_format(&item)
	case Single_Pos_Format3:
		return single_pos_format3_value_format(&item)
	case Single_Pos_Format4:
		return single_pos_format4_value_format(&item)
	}
	return {}
}

// impl(FontRead)
single_pos_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Pos {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case SINGLE_POS_FORMAT1_FORMAT:
		return font_read_read(Single_Pos_Format1, data) or_return, nil
	case SINGLE_POS_FORMAT2_FORMAT:
		return font_read_read(Single_Pos_Format2, data) or_return, nil
	case SINGLE_POS_FORMAT3_FORMAT:
		return font_read_read(Single_Pos_Format3, data) or_return, nil
	case SINGLE_POS_FORMAT4_FORMAT:
		return font_read_read(Single_Pos_Format4, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

single_pos_min_byte_range :: proc(self: ^Single_Pos) -> Range(int) {
	switch &item in self {
	case Single_Pos_Format1:
		return single_pos_format1_min_byte_range(&item)
	case Single_Pos_Format2:
		return single_pos_format2_min_byte_range(&item)
	case Single_Pos_Format3:
		return single_pos_format3_min_byte_range(&item)
	case Single_Pos_Format4:
		return single_pos_format4_min_byte_range(&item)
	}
	return {}
}

single_pos_min_table_bytes :: proc(self: ^Single_Pos) -> []u8 {
	switch &item in self {
	case Single_Pos_Format1:
		return single_pos_format1_min_table_bytes(&item)
	case Single_Pos_Format2:
		return single_pos_format2_min_table_bytes(&item)
	case Single_Pos_Format3:
		return single_pos_format3_min_table_bytes(&item)
	case Single_Pos_Format4:
		return single_pos_format4_min_table_bytes(&item)
	}
	return nil
}

single_pos_format1_min_byte_range :: proc(self: ^Single_Pos_Format1) -> Range(int) {
	return {0, single_pos_format1_value_record_byte_range(self).end}
}

single_pos_format1_min_table_bytes :: proc(self: ^Single_Pos_Format1) -> []u8 {
	data, _ := font_data_slice(single_pos_format1_offset_data(self), single_pos_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_pos_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Pos_Format1 {
	table_data := table_data_read(Single_Pos_Format1_Fixed_Header, data, SINGLE_POS_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Pos_Format1_Fixed_Header :: struct {
	pos_format:      font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	value_format:    font_types.Big_Endian(Value_Format),
}

#assert(size_of(Single_Pos_Format1_Fixed_Header) <= SINGLE_POS_FORMAT1_MIN_SIZE)
#assert(align_of(Single_Pos_Format1_Fixed_Header) == 1)

// [Single Adjustment Positioning Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#single-adjustment-positioning-format-1-single-positioning-value): Single Positioning Value
Single_Pos_Format1 :: struct {
	data: font_types.Table_Data(Single_Pos_Format1_Fixed_Header),
}

SINGLE_POS_FORMAT1_FORMAT :: u16(1)

SINGLE_POS_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(Value_Format)

// The table's data, from whose start its offsets count.
single_pos_format1_offset_data :: #force_inline proc(self: ^Single_Pos_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
single_pos_format1_pos_format :: proc(self: ^Single_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of SinglePos subtable.
single_pos_format1_coverage_offset :: proc(self: ^Single_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_pos_format1_coverage_offset`.
single_pos_format1_coverage :: proc(self: ^Single_Pos_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := single_pos_format1_offset_data(self)
	return offset_resolve(single_pos_format1_coverage_offset(self), Coverage_Table, data)
}

// Defines the types of data in the ValueRecord.
single_pos_format1_value_format :: proc(self: ^Single_Pos_Format1) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format.raw)
}

// Defines positioning value(s) — applied to all glyphs in the
// Coverage table.
single_pos_format1_value_record :: proc(self: ^Single_Pos_Format1) -> Value_Record {
	range := single_pos_format1_value_record_byte_range(self)
	data := single_pos_format1_offset_data(self)
	return font_read_at_read_at(Value_Record, data, range.start, single_pos_format1_value_format(self)) or_else {}
}

single_pos_format1_pos_format_byte_range :: proc(self: ^Single_Pos_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

single_pos_format1_coverage_offset_byte_range :: proc(self: ^Single_Pos_Format1) -> Range(int) {
	start := single_pos_format1_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

single_pos_format1_value_format_byte_range :: proc(self: ^Single_Pos_Format1) -> Range(int) {
	start := single_pos_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

single_pos_format1_value_record_byte_range :: proc(self: ^Single_Pos_Format1) -> Range(int) {
	start := single_pos_format1_value_format_byte_range(self).end
	item_size := compute_size(Value_Record, single_pos_format1_value_format(self)) or_else 0
	end := usize_saturating_add(start, item_size)
	return {start, end}
}

#assert(SINGLE_POS_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
single_pos_format1_default :: proc() -> Single_Pos_Format1 {
	table_data, _ := font_types.table_data_make(
		Single_Pos_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

single_pos_format2_min_byte_range :: proc(self: ^Single_Pos_Format2) -> Range(int) {
	return {0, single_pos_format2_value_records_byte_range(self).end}
}

single_pos_format2_min_table_bytes :: proc(self: ^Single_Pos_Format2) -> []u8 {
	data, _ := font_data_slice(single_pos_format2_offset_data(self), single_pos_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_pos_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Pos_Format2 {
	table_data := table_data_read(Single_Pos_Format2_Fixed_Header, data, SINGLE_POS_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Pos_Format2_Fixed_Header :: struct {
	pos_format:      font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	value_format:    font_types.Big_Endian(Value_Format),
	value_count:     font_types.Big_Endian(u16),
}

#assert(size_of(Single_Pos_Format2_Fixed_Header) <= SINGLE_POS_FORMAT2_MIN_SIZE)
#assert(align_of(Single_Pos_Format2_Fixed_Header) == 1)

// [Single Adjustment Positioning Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#single-adjustment-positioning-format-2-array-of-positioning-values): Array of Positioning Values
Single_Pos_Format2 :: struct {
	data: font_types.Table_Data(Single_Pos_Format2_Fixed_Header),
}

SINGLE_POS_FORMAT2_FORMAT :: u16(2)

SINGLE_POS_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(Value_Format) + size_of(u16)

// The table's data, from whose start its offsets count.
single_pos_format2_offset_data :: #force_inline proc(self: ^Single_Pos_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
single_pos_format2_pos_format :: proc(self: ^Single_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of SinglePos subtable.
single_pos_format2_coverage_offset :: proc(self: ^Single_Pos_Format2) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_pos_format2_coverage_offset`.
single_pos_format2_coverage :: proc(self: ^Single_Pos_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := single_pos_format2_offset_data(self)
	return offset_resolve(single_pos_format2_coverage_offset(self), Coverage_Table, data)
}

// Defines the types of data in the ValueRecords.
single_pos_format2_value_format :: proc(self: ^Single_Pos_Format2) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format.raw)
}

// Number of ValueRecords — must equal glyphCount in the
// Coverage table.
single_pos_format2_value_count :: proc(self: ^Single_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).value_count)
}

// Array of ValueRecords — positioning values applied to glyphs.
single_pos_format2_value_records :: proc(self: ^Single_Pos_Format2) -> Computed_Array(Value_Record, Value_Format) {
	range := single_pos_format2_value_records_byte_range(self)
	data := single_pos_format2_offset_data(self)
	return computed_array_make(Value_Record, data, range, single_pos_format2_value_format(self)) or_else {}
}

single_pos_format2_pos_format_byte_range :: proc(self: ^Single_Pos_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

single_pos_format2_coverage_offset_byte_range :: proc(self: ^Single_Pos_Format2) -> Range(int) {
	start := single_pos_format2_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

single_pos_format2_value_format_byte_range :: proc(self: ^Single_Pos_Format2) -> Range(int) {
	start := single_pos_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

single_pos_format2_value_count_byte_range :: proc(self: ^Single_Pos_Format2) -> Range(int) {
	start := single_pos_format2_value_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

single_pos_format2_value_records_byte_range :: proc(self: ^Single_Pos_Format2) -> Range(int) {
	value_count := single_pos_format2_value_count(self)
	start := single_pos_format2_value_count_byte_range(self).end
	item_size := compute_size(Value_Record, single_pos_format2_value_format(self)) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(value_count), item_size))
	return {start, end}
}

#assert(SINGLE_POS_FORMAT2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// [Lookup Type 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#lookup-type-1-single-adjustment-positioning-subtable): Single Adjustment Positioning Subtable
Pair_Pos :: union #no_nil {
	Pair_Pos_Format1,
	Pair_Pos_Format2,
	Pair_Pos_Format3,
	Pair_Pos_Format4,
}

// Return the `Font_Data` used to resolve offsets for this table.
pair_pos_offset_data :: proc(self: ^Pair_Pos) -> Font_Data {
	switch &item in self {
	case Pair_Pos_Format1:
		return pair_pos_format1_offset_data(&item)
	case Pair_Pos_Format2:
		return pair_pos_format2_offset_data(&item)
	case Pair_Pos_Format3:
		return pair_pos_format3_offset_data(&item)
	case Pair_Pos_Format4:
		return pair_pos_format4_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
pair_pos_pos_format :: proc(self: ^Pair_Pos) -> u16 {
	switch &item in self {
	case Pair_Pos_Format1:
		return pair_pos_format1_pos_format(&item)
	case Pair_Pos_Format2:
		return pair_pos_format2_pos_format(&item)
	case Pair_Pos_Format3:
		return pair_pos_format3_pos_format(&item)
	case Pair_Pos_Format4:
		return pair_pos_format4_pos_format(&item)
	}
	return 0
}

// Defines the types of data in valueRecord1 — for the first
// glyph in the pair (may be zero).
pair_pos_value_format1 :: proc(self: ^Pair_Pos) -> Value_Format {
	switch &item in self {
	case Pair_Pos_Format1:
		return pair_pos_format1_value_format1(&item)
	case Pair_Pos_Format2:
		return pair_pos_format2_value_format1(&item)
	case Pair_Pos_Format3:
		return pair_pos_format3_value_format1(&item)
	case Pair_Pos_Format4:
		return pair_pos_format4_value_format1(&item)
	}
	return {}
}

// Defines the types of data in valueRecord2 — for the second
// glyph in the pair (may be zero).
pair_pos_value_format2 :: proc(self: ^Pair_Pos) -> Value_Format {
	switch &item in self {
	case Pair_Pos_Format1:
		return pair_pos_format1_value_format2(&item)
	case Pair_Pos_Format2:
		return pair_pos_format2_value_format2(&item)
	case Pair_Pos_Format3:
		return pair_pos_format3_value_format2(&item)
	case Pair_Pos_Format4:
		return pair_pos_format4_value_format2(&item)
	}
	return {}
}

// impl(FontRead)
pair_pos_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Pos {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case PAIR_POS_FORMAT1_FORMAT:
		return font_read_read(Pair_Pos_Format1, data) or_return, nil
	case PAIR_POS_FORMAT2_FORMAT:
		return font_read_read(Pair_Pos_Format2, data) or_return, nil
	case PAIR_POS_FORMAT3_FORMAT:
		return font_read_read(Pair_Pos_Format3, data) or_return, nil
	case PAIR_POS_FORMAT4_FORMAT:
		return font_read_read(Pair_Pos_Format4, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

pair_pos_min_byte_range :: proc(self: ^Pair_Pos) -> Range(int) {
	switch &item in self {
	case Pair_Pos_Format1:
		return pair_pos_format1_min_byte_range(&item)
	case Pair_Pos_Format2:
		return pair_pos_format2_min_byte_range(&item)
	case Pair_Pos_Format3:
		return pair_pos_format3_min_byte_range(&item)
	case Pair_Pos_Format4:
		return pair_pos_format4_min_byte_range(&item)
	}
	return {}
}

pair_pos_min_table_bytes :: proc(self: ^Pair_Pos) -> []u8 {
	switch &item in self {
	case Pair_Pos_Format1:
		return pair_pos_format1_min_table_bytes(&item)
	case Pair_Pos_Format2:
		return pair_pos_format2_min_table_bytes(&item)
	case Pair_Pos_Format3:
		return pair_pos_format3_min_table_bytes(&item)
	case Pair_Pos_Format4:
		return pair_pos_format4_min_table_bytes(&item)
	}
	return nil
}

pair_pos_format1_min_byte_range :: proc(self: ^Pair_Pos_Format1) -> Range(int) {
	return {0, pair_pos_format1_pair_set_offsets_byte_range(self).end}
}

pair_pos_format1_min_table_bytes :: proc(self: ^Pair_Pos_Format1) -> []u8 {
	data, _ := font_data_slice(pair_pos_format1_offset_data(self), pair_pos_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
pair_pos_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Pos_Format1 {
	table_data := table_data_read(Pair_Pos_Format1_Fixed_Header, data, PAIR_POS_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Pair_Pos_Format1_Fixed_Header :: struct {
	pos_format:      font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	value_format1:   font_types.Big_Endian(Value_Format),
	value_format2:   font_types.Big_Endian(Value_Format),
	pair_set_count:  font_types.Big_Endian(u16),
}

#assert(size_of(Pair_Pos_Format1_Fixed_Header) <= PAIR_POS_FORMAT1_MIN_SIZE)
#assert(align_of(Pair_Pos_Format1_Fixed_Header) == 1)

// [Pair Adjustment Positioning Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#pair-adjustment-positioning-format-1-adjustments-for-glyph-pairs): Adjustments for Glyph Pairs
Pair_Pos_Format1 :: struct {
	data: font_types.Table_Data(Pair_Pos_Format1_Fixed_Header),
}

PAIR_POS_FORMAT1_FORMAT :: u16(1)

PAIR_POS_FORMAT1_MIN_SIZE ::
	size_of(u16) + size_of(font_types.Offset16) + size_of(Value_Format) + size_of(Value_Format) + size_of(u16)

// The table's data, from whose start its offsets count.
pair_pos_format1_offset_data :: #force_inline proc(self: ^Pair_Pos_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
pair_pos_format1_pos_format :: proc(self: ^Pair_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of PairPos subtable.
pair_pos_format1_coverage_offset :: proc(self: ^Pair_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `pair_pos_format1_coverage_offset`.
pair_pos_format1_coverage :: proc(self: ^Pair_Pos_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := pair_pos_format1_offset_data(self)
	return offset_resolve(pair_pos_format1_coverage_offset(self), Coverage_Table, data)
}

// Defines the types of data in valueRecord1 — for the first
// glyph in the pair (may be zero).
pair_pos_format1_value_format1 :: proc(self: ^Pair_Pos_Format1) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format1.raw)
}

// Defines the types of data in valueRecord2 — for the second
// glyph in the pair (may be zero).
pair_pos_format1_value_format2 :: proc(self: ^Pair_Pos_Format1) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format2.raw)
}

// Number of PairSet tables
pair_pos_format1_pair_set_count :: proc(self: ^Pair_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pair_set_count)
}

// Array of offsets to PairSet tables. Offsets are from beginning
// of PairPos subtable, ordered by Coverage Index.
pair_pos_format1_pair_set_offsets :: proc(self: ^Pair_Pos_Format1) -> []font_types.Big_Endian(font_types.Offset16) {
	range := pair_pos_format1_pair_set_offsets_byte_range(self)
	data := pair_pos_format1_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `pair_pos_format1_pair_set_offsets`.
pair_pos_format1_pair_sets :: proc(
	self: ^Pair_Pos_Format1,
) -> Array_Of_Offsets(Pair_Set, font_types.Offset16, Pair_Set_Args) {
	data := pair_pos_format1_offset_data(self)
	offsets := pair_pos_format1_pair_set_offsets(self)
	return array_of_offsets_make_with_args(
		Pair_Set,
		offsets,
		data,
		Pair_Set_Args{pair_pos_format1_value_format1(self), pair_pos_format1_value_format2(self)},
	)
}

pair_pos_format1_pos_format_byte_range :: proc(self: ^Pair_Pos_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

pair_pos_format1_coverage_offset_byte_range :: proc(self: ^Pair_Pos_Format1) -> Range(int) {
	start := pair_pos_format1_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

pair_pos_format1_value_format1_byte_range :: proc(self: ^Pair_Pos_Format1) -> Range(int) {
	start := pair_pos_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format1_value_format2_byte_range :: proc(self: ^Pair_Pos_Format1) -> Range(int) {
	start := pair_pos_format1_value_format1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format1_pair_set_count_byte_range :: proc(self: ^Pair_Pos_Format1) -> Range(int) {
	start := pair_pos_format1_value_format2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

pair_pos_format1_pair_set_offsets_byte_range :: proc(self: ^Pair_Pos_Format1) -> Range(int) {
	pair_set_count := pair_pos_format1_pair_set_count(self)
	start := pair_pos_format1_pair_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(pair_set_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(PAIR_POS_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

pair_set_min_byte_range :: proc(self: ^Pair_Set) -> Range(int) {
	return {0, pair_set_pair_value_records_byte_range(self).end}
}

pair_set_min_table_bytes :: proc(self: ^Pair_Set) -> []u8 {
	data, _ := font_data_slice(pair_set_offset_data(self), pair_set_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
pair_set_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Pair_Set_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Set {
	table_data := table_data_read(Pair_Set_Fixed_Header, data, PAIR_SET_MIN_SIZE) or_return
	return {data = table_data, value_format1 = args.value_format1, value_format2 = args.value_format2}, nil
}

// The fields at the start of the table, which are read directly.
Pair_Set_Fixed_Header :: struct {
	pair_value_count: font_types.Big_Endian(u16),
}

#assert(size_of(Pair_Set_Fixed_Header) <= PAIR_SET_MIN_SIZE)
#assert(align_of(Pair_Set_Fixed_Header) == 1)

// Part of `Pair_Pos_Format1`.
Pair_Set :: struct {
	data:          font_types.Table_Data(Pair_Set_Fixed_Header),
	value_format1: Value_Format,
	value_format2: Value_Format,
}

PAIR_SET_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
pair_set_offset_data :: #force_inline proc(self: ^Pair_Set) -> Font_Data {
	return {self.data.data}
}

// Number of PairValueRecords
pair_set_pair_value_count :: proc(self: ^Pair_Set) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pair_value_count)
}

// Array of PairValueRecords, ordered by glyph ID of the second
// glyph.
pair_set_pair_value_records :: proc(self: ^Pair_Set) -> Computed_Array(Pair_Value_Record, Pair_Value_Record_Args) {
	range := pair_set_pair_value_records_byte_range(self)
	data := pair_set_offset_data(self)
	args := Pair_Value_Record_Args{self.value_format1, self.value_format2}
	return computed_array_make(Pair_Value_Record, data, range, args) or_else {}
}

pair_set_pair_value_count_byte_range :: proc(self: ^Pair_Set) -> Range(int) {
	return {0, size_of(u16)}
}

pair_set_pair_value_records_byte_range :: proc(self: ^Pair_Set) -> Range(int) {
	pair_value_count := pair_set_pair_value_count(self)
	start := pair_set_pair_value_count_byte_range(self).end
	item_size :=
		compute_size(Pair_Value_Record, Pair_Value_Record_Args{self.value_format1, self.value_format2}) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(pair_value_count), item_size))
	return {start, end}
}

#assert(PAIR_SET_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// What reading a `Pair_Set` needs.
Pair_Set_Args :: struct {
	value_format1: Value_Format,
	value_format2: Value_Format,
}

// Part of `Pair_Set`.
Pair_Value_Record :: struct {
	// Glyph ID of second glyph in the pair (first glyph is listed in
	// the Coverage table).
	second_glyph:  font_types.Big_Endian(font_types.Glyph_Id16),
	// Positioning data for the first glyph in the pair.
	value_record1: Value_Record,
	// Positioning data for the second glyph in the pair.
	value_record2: Value_Record,
}

// Glyph ID of second glyph in the pair (first glyph is listed in
// the Coverage table).
pair_value_record_second_glyph :: proc(self: Pair_Value_Record) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.second_glyph)
}

// What reading a `Pair_Value_Record` needs.
Pair_Value_Record_Args :: struct {
	value_format1: Value_Format,
	value_format2: Value_Format,
}

// impl(ComputeSize)
pair_value_record_compute_size :: proc(
	$T: typeid,
	args: Pair_Value_Record_Args,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Pair_Value_Record {
	result := 0
	overflow: bool
	result, overflow = intrinsics.overflow_add(result, size_of(font_types.Glyph_Id16))
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	size1 := compute_size(Value_Record, args.value_format1) or_else 0
	result, overflow = intrinsics.overflow_add(result, size1)
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	size2 := compute_size(Value_Record, args.value_format2) or_else 0
	result, overflow = intrinsics.overflow_add(result, size2)
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	return result, nil
}

// impl(FontReadAt)
pair_value_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Pair_Value_Record_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Value_Record {
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, offset)
	second_glyph := cursor_read_be(&cursor, font_types.Glyph_Id16) or_return
	value_record1 := cursor_read_at_with_args(&cursor, Value_Record, args.value_format1) or_return
	value_record2 := cursor_read_at_with_args(&cursor, Value_Record, args.value_format2) or_return
	return {second_glyph = second_glyph, value_record1 = value_record1, value_record2 = value_record2}, nil
}

pair_pos_format2_min_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	return {0, pair_pos_format2_class1_records_byte_range(self).end}
}

pair_pos_format2_min_table_bytes :: proc(self: ^Pair_Pos_Format2) -> []u8 {
	data, _ := font_data_slice(pair_pos_format2_offset_data(self), pair_pos_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
pair_pos_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Pos_Format2 {
	table_data := table_data_read(Pair_Pos_Format2_Fixed_Header, data, PAIR_POS_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Pair_Pos_Format2_Fixed_Header :: struct {
	pos_format:        font_types.Big_Endian(u16),
	coverage_offset:   font_types.Big_Endian(font_types.Offset16),
	value_format1:     font_types.Big_Endian(Value_Format),
	value_format2:     font_types.Big_Endian(Value_Format),
	class_def1_offset: font_types.Big_Endian(font_types.Offset16),
	class_def2_offset: font_types.Big_Endian(font_types.Offset16),
	class1_count:      font_types.Big_Endian(u16),
	class2_count:      font_types.Big_Endian(u16),
}

#assert(size_of(Pair_Pos_Format2_Fixed_Header) <= PAIR_POS_FORMAT2_MIN_SIZE)
#assert(align_of(Pair_Pos_Format2_Fixed_Header) == 1)

// [Pair Adjustment Positioning Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#pair-adjustment-positioning-format-2-class-pair-adjustment): Class Pair Adjustment
Pair_Pos_Format2 :: struct {
	data: font_types.Table_Data(Pair_Pos_Format2_Fixed_Header),
}

PAIR_POS_FORMAT2_FORMAT :: u16(2)

PAIR_POS_FORMAT2_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(Value_Format) +
	size_of(Value_Format) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(u16) +
	size_of(u16)

// The table's data, from whose start its offsets count.
pair_pos_format2_offset_data :: #force_inline proc(self: ^Pair_Pos_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
pair_pos_format2_pos_format :: proc(self: ^Pair_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of PairPos subtable.
pair_pos_format2_coverage_offset :: proc(self: ^Pair_Pos_Format2) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `pair_pos_format2_coverage_offset`.
pair_pos_format2_coverage :: proc(self: ^Pair_Pos_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := pair_pos_format2_offset_data(self)
	return offset_resolve(pair_pos_format2_coverage_offset(self), Coverage_Table, data)
}

// ValueRecord definition — for the first glyph of the pair (may
// be zero).
pair_pos_format2_value_format1 :: proc(self: ^Pair_Pos_Format2) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format1.raw)
}

// ValueRecord definition — for the second glyph of the pair
// (may be zero).
pair_pos_format2_value_format2 :: proc(self: ^Pair_Pos_Format2) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format2.raw)
}

// Offset to ClassDef table, from beginning of PairPos subtable
// — for the first glyph of the pair.
pair_pos_format2_class_def1_offset :: proc(self: ^Pair_Pos_Format2) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_def1_offset)
}

// Attempt to resolve `pair_pos_format2_class_def1_offset`.
pair_pos_format2_class_def1 :: proc(self: ^Pair_Pos_Format2) -> (value: Class_Def, err: Read_Error) {
	data := pair_pos_format2_offset_data(self)
	return offset_resolve(pair_pos_format2_class_def1_offset(self), Class_Def, data)
}

// Offset to ClassDef table, from beginning of PairPos subtable
// — for the second glyph of the pair.
pair_pos_format2_class_def2_offset :: proc(self: ^Pair_Pos_Format2) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_def2_offset)
}

// Attempt to resolve `pair_pos_format2_class_def2_offset`.
pair_pos_format2_class_def2 :: proc(self: ^Pair_Pos_Format2) -> (value: Class_Def, err: Read_Error) {
	data := pair_pos_format2_offset_data(self)
	return offset_resolve(pair_pos_format2_class_def2_offset(self), Class_Def, data)
}

// Number of classes in classDef1 table — includes Class 0.
pair_pos_format2_class1_count :: proc(self: ^Pair_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class1_count)
}

// Number of classes in classDef2 table — includes Class 0.
pair_pos_format2_class2_count :: proc(self: ^Pair_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class2_count)
}

// Array of Class1 records, ordered by classes in classDef1.
pair_pos_format2_class1_records :: proc(self: ^Pair_Pos_Format2) -> Computed_Array(Class1_Record, Class1_Record_Args) {
	range := pair_pos_format2_class1_records_byte_range(self)
	data := pair_pos_format2_offset_data(self)
	args := Class1_Record_Args {
		pair_pos_format2_class2_count(self),
		pair_pos_format2_value_format1(self),
		pair_pos_format2_value_format2(self),
	}
	return computed_array_make(Class1_Record, data, range, args) or_else {}
}

pair_pos_format2_pos_format_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

pair_pos_format2_coverage_offset_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	start := pair_pos_format2_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

pair_pos_format2_value_format1_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	start := pair_pos_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format2_value_format2_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	start := pair_pos_format2_value_format1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format2_class_def1_offset_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	start := pair_pos_format2_value_format2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

pair_pos_format2_class_def2_offset_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	start := pair_pos_format2_class_def1_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

pair_pos_format2_class1_count_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	start := pair_pos_format2_class_def2_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

pair_pos_format2_class2_count_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	start := pair_pos_format2_class1_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

pair_pos_format2_class1_records_byte_range :: proc(self: ^Pair_Pos_Format2) -> Range(int) {
	class1_count := pair_pos_format2_class1_count(self)
	start := pair_pos_format2_class2_count_byte_range(self).end
	item_size :=
		compute_size(
			Class1_Record,
			Class1_Record_Args {
				pair_pos_format2_class2_count(self),
				pair_pos_format2_value_format1(self),
				pair_pos_format2_value_format2(self),
			},
		) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(class1_count), item_size))
	return {start, end}
}

#assert(PAIR_POS_FORMAT2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Used in `Pair_Pos_Format2`.
Class1_Record :: struct {
	// Array of Class2 records, ordered by classes in classDef2.
	class2_records: Computed_Array(Class2_Record, Class2_Record_Args),
}

// What reading a `Class1_Record` needs.
Class1_Record_Args :: struct {
	class2_count:  u16,
	value_format1: Value_Format,
	value_format2: Value_Format,
}

// impl(ComputeSize)
class1_record_compute_size :: proc(
	$T: typeid,
	args: Class1_Record_Args,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Class1_Record {
	item_size := compute_size(Class2_Record, Class2_Record_Args{args.value_format1, args.value_format2}) or_else 0
	return usize_saturating_mul(try_into_usize(args.class2_count), item_size), nil
}

// impl(FontReadAt)
class1_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Class1_Record_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class1_Record {
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, offset)
	class2_records := cursor_read_computed_array(
		&cursor,
		Class2_Record,
		try_into_usize(args.class2_count),
		Class2_Record_Args{args.value_format1, args.value_format2},
	) or_return
	return {class2_records = class2_records}, nil
}

// Used in `Pair_Pos_Format2`.
Class2_Record :: struct {
	// Positioning for first glyph — may be NULL.
	value_record1: Value_Record,
	// Positioning for second glyph — may be NULL.
	value_record2: Value_Record,
}

// What reading a `Class2_Record` needs.
Class2_Record_Args :: struct {
	value_format1: Value_Format,
	value_format2: Value_Format,
}

// impl(ComputeSize)
class2_record_compute_size :: proc(
	$T: typeid,
	args: Class2_Record_Args,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Class2_Record {
	result := 0
	overflow: bool
	size1 := compute_size(Value_Record, args.value_format1) or_else 0
	result, overflow = intrinsics.overflow_add(result, size1)
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	size2 := compute_size(Value_Record, args.value_format2) or_else 0
	result, overflow = intrinsics.overflow_add(result, size2)
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	return result, nil
}

// impl(FontReadAt)
class2_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Class2_Record_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class2_Record {
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, offset)
	value_record1 := cursor_read_at_with_args(&cursor, Value_Record, args.value_format1) or_return
	value_record2 := cursor_read_at_with_args(&cursor, Value_Record, args.value_format2) or_return
	return {value_record1 = value_record1, value_record2 = value_record2}, nil
}

cursive_pos_format1_min_byte_range :: proc(self: ^Cursive_Pos_Format1) -> Range(int) {
	return {0, cursive_pos_format1_entry_exit_record_byte_range(self).end}
}

cursive_pos_format1_min_table_bytes :: proc(self: ^Cursive_Pos_Format1) -> []u8 {
	data, _ := font_data_slice(cursive_pos_format1_offset_data(self), cursive_pos_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
cursive_pos_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cursive_Pos_Format1 {
	table_data := table_data_read(Cursive_Pos_Format1_Fixed_Header, data, CURSIVE_POS_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cursive_Pos_Format1_Fixed_Header :: struct {
	pos_format:       font_types.Big_Endian(u16),
	coverage_offset:  font_types.Big_Endian(font_types.Offset16),
	entry_exit_count: font_types.Big_Endian(u16),
}

#assert(size_of(Cursive_Pos_Format1_Fixed_Header) <= CURSIVE_POS_FORMAT1_MIN_SIZE)
#assert(align_of(Cursive_Pos_Format1_Fixed_Header) == 1)

// [Cursive Attachment Positioning Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#cursive-attachment-positioning-format1-cursive-attachment): Cursvie attachment
Cursive_Pos_Format1 :: struct {
	data: font_types.Table_Data(Cursive_Pos_Format1_Fixed_Header),
}

CURSIVE_POS_FORMAT1_FORMAT :: u16(1)

CURSIVE_POS_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
cursive_pos_format1_offset_data :: #force_inline proc(self: ^Cursive_Pos_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
cursive_pos_format1_pos_format :: proc(self: ^Cursive_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of CursivePos subtable.
cursive_pos_format1_coverage_offset :: proc(self: ^Cursive_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `cursive_pos_format1_coverage_offset`.
cursive_pos_format1_coverage :: proc(self: ^Cursive_Pos_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := cursive_pos_format1_offset_data(self)
	return offset_resolve(cursive_pos_format1_coverage_offset(self), Coverage_Table, data)
}

// Number of EntryExit records
cursive_pos_format1_entry_exit_count :: proc(self: ^Cursive_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_exit_count)
}

// Array of EntryExit records, in Coverage index order.
cursive_pos_format1_entry_exit_record :: proc(self: ^Cursive_Pos_Format1) -> []Entry_Exit_Record {
	range := cursive_pos_format1_entry_exit_record_byte_range(self)
	return font_data_read_array(cursive_pos_format1_offset_data(self), Entry_Exit_Record, range) or_else nil
}

cursive_pos_format1_pos_format_byte_range :: proc(self: ^Cursive_Pos_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

cursive_pos_format1_coverage_offset_byte_range :: proc(self: ^Cursive_Pos_Format1) -> Range(int) {
	start := cursive_pos_format1_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

cursive_pos_format1_entry_exit_count_byte_range :: proc(self: ^Cursive_Pos_Format1) -> Range(int) {
	start := cursive_pos_format1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cursive_pos_format1_entry_exit_record_byte_range :: proc(self: ^Cursive_Pos_Format1) -> Range(int) {
	entry_exit_count := cursive_pos_format1_entry_exit_count(self)
	start := cursive_pos_format1_entry_exit_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(entry_exit_count), size_of(Entry_Exit_Record)),
	)
	return {start, end}
}

#assert(CURSIVE_POS_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Part of `Cursive_Pos_Format1`.
Entry_Exit_Record :: struct {
	// Offset to entryAnchor table, from beginning of CursivePos
	// subtable (may be NULL).
	entry_anchor_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	// Offset to exitAnchor table, from beginning of CursivePos
	// subtable (may be NULL).
	exit_anchor_offset:  font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
}

#assert(size_of(Entry_Exit_Record) == size_of(font_types.Offset16) + size_of(font_types.Offset16))
#assert(align_of(Entry_Exit_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Entry_Exit_Record))

// Offset to entryAnchor table, from beginning of CursivePos
// subtable (may be NULL).
entry_exit_record_entry_anchor_offset :: proc(self: Entry_Exit_Record) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(self.entry_anchor_offset)
}

// Offset to entryAnchor table, from beginning of CursivePos
// subtable (may be NULL).
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
entry_exit_record_entry_anchor :: proc(
	self: Entry_Exit_Record,
	data: Font_Data,
) -> (
	value: Anchor_Table,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(entry_exit_record_entry_anchor_offset(self), Anchor_Table, data)
}

// Offset to exitAnchor table, from beginning of CursivePos
// subtable (may be NULL).
entry_exit_record_exit_anchor_offset :: proc(self: Entry_Exit_Record) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(self.exit_anchor_offset)
}

// Offset to exitAnchor table, from beginning of CursivePos
// subtable (may be NULL).
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
entry_exit_record_exit_anchor :: proc(
	self: Entry_Exit_Record,
	data: Font_Data,
) -> (
	value: Anchor_Table,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(entry_exit_record_exit_anchor_offset(self), Anchor_Table, data)
}

// ---- The 24-bit formats, and `Cursive_Pos` ----

single_pos_format3_min_byte_range :: proc(self: ^Single_Pos_Format3) -> Range(int) {
	return {0, single_pos_format3_value_record_byte_range(self).end}
}

single_pos_format3_min_table_bytes :: proc(self: ^Single_Pos_Format3) -> []u8 {
	data, _ := font_data_slice(single_pos_format3_offset_data(self), single_pos_format3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_pos_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Pos_Format3 {
	table_data := table_data_read(Single_Pos_Format3_Fixed_Header, data, SINGLE_POS_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Pos_Format3_Fixed_Header :: struct {
	pos_format:      font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset32),
	value_format:    font_types.Big_Endian(Value_Format),
}

#assert(size_of(Single_Pos_Format3_Fixed_Header) <= SINGLE_POS_FORMAT3_MIN_SIZE)
#assert(align_of(Single_Pos_Format3_Fixed_Header) == 1)

// SinglePosFormat3 (ISO/IEC 14496-22:2026).
Single_Pos_Format3 :: struct {
	data: font_types.Table_Data(Single_Pos_Format3_Fixed_Header),
}

SINGLE_POS_FORMAT3_FORMAT :: u16(3)

SINGLE_POS_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(Value_Format)

// The table's data, from whose start its offsets count.
single_pos_format3_offset_data :: #force_inline proc(self: ^Single_Pos_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 3
single_pos_format3_pos_format :: proc(self: ^Single_Pos_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of SinglePos subtable.
single_pos_format3_coverage_offset :: proc(self: ^Single_Pos_Format3) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_pos_format3_coverage_offset`.
single_pos_format3_coverage :: proc(self: ^Single_Pos_Format3) -> (value: Coverage_Table, err: Read_Error) {
	data := single_pos_format3_offset_data(self)
	return offset_resolve(single_pos_format3_coverage_offset(self), Coverage_Table, data)
}

// Defines the types of data in the ValueRecord.
single_pos_format3_value_format :: proc(self: ^Single_Pos_Format3) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format.raw)
}

// Defines positioning value(s) — applied to all glyphs in the
// Coverage table.
single_pos_format3_value_record :: proc(self: ^Single_Pos_Format3) -> Value_Record {
	range := single_pos_format3_value_record_byte_range(self)
	data := single_pos_format3_offset_data(self)
	return font_read_at_read_at(Value_Record, data, range.start, single_pos_format3_value_format(self)) or_else {}
}

single_pos_format3_pos_format_byte_range :: proc(self: ^Single_Pos_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

single_pos_format3_coverage_offset_byte_range :: proc(self: ^Single_Pos_Format3) -> Range(int) {
	start := single_pos_format3_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

single_pos_format3_value_format_byte_range :: proc(self: ^Single_Pos_Format3) -> Range(int) {
	start := single_pos_format3_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

single_pos_format3_value_record_byte_range :: proc(self: ^Single_Pos_Format3) -> Range(int) {
	start := single_pos_format3_value_format_byte_range(self).end
	item_size := compute_size(Value_Record, single_pos_format3_value_format(self)) or_else 0
	end := usize_saturating_add(start, item_size)
	return {start, end}
}

#assert(SINGLE_POS_FORMAT3_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

single_pos_format4_min_byte_range :: proc(self: ^Single_Pos_Format4) -> Range(int) {
	return {0, single_pos_format4_value_records_byte_range(self).end}
}

single_pos_format4_min_table_bytes :: proc(self: ^Single_Pos_Format4) -> []u8 {
	data, _ := font_data_slice(single_pos_format4_offset_data(self), single_pos_format4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
single_pos_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Single_Pos_Format4 {
	table_data := table_data_read(Single_Pos_Format4_Fixed_Header, data, SINGLE_POS_FORMAT4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Single_Pos_Format4_Fixed_Header :: struct {
	pos_format:      font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset32),
	value_format:    font_types.Big_Endian(Value_Format),
	value_count:     font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Single_Pos_Format4_Fixed_Header) <= SINGLE_POS_FORMAT4_MIN_SIZE)
#assert(align_of(Single_Pos_Format4_Fixed_Header) == 1)

// SinglePosFormat4 (ISO/IEC 14496-22:2026).
Single_Pos_Format4 :: struct {
	data: font_types.Table_Data(Single_Pos_Format4_Fixed_Header),
}

SINGLE_POS_FORMAT4_FORMAT :: u16(4)

SINGLE_POS_FORMAT4_MIN_SIZE ::
	size_of(u16) + size_of(font_types.Offset32) + size_of(Value_Format) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
single_pos_format4_offset_data :: #force_inline proc(self: ^Single_Pos_Format4) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 4
single_pos_format4_pos_format :: proc(self: ^Single_Pos_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of SinglePos subtable.
single_pos_format4_coverage_offset :: proc(self: ^Single_Pos_Format4) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `single_pos_format4_coverage_offset`.
single_pos_format4_coverage :: proc(self: ^Single_Pos_Format4) -> (value: Coverage_Table, err: Read_Error) {
	data := single_pos_format4_offset_data(self)
	return offset_resolve(single_pos_format4_coverage_offset(self), Coverage_Table, data)
}

// Defines the types of data in the ValueRecords.
single_pos_format4_value_format :: proc(self: ^Single_Pos_Format4) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format.raw)
}

// Number of ValueRecords — must equal glyphCount in the
// Coverage table.
single_pos_format4_value_count :: proc(self: ^Single_Pos_Format4) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).value_count)
}

// Array of ValueRecords — positioning values applied to glyphs.
single_pos_format4_value_records :: proc(self: ^Single_Pos_Format4) -> Computed_Array(Value_Record, Value_Format) {
	range := single_pos_format4_value_records_byte_range(self)
	data := single_pos_format4_offset_data(self)
	return computed_array_make(Value_Record, data, range, single_pos_format4_value_format(self)) or_else {}
}

single_pos_format4_pos_format_byte_range :: proc(self: ^Single_Pos_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

single_pos_format4_coverage_offset_byte_range :: proc(self: ^Single_Pos_Format4) -> Range(int) {
	start := single_pos_format4_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

single_pos_format4_value_format_byte_range :: proc(self: ^Single_Pos_Format4) -> Range(int) {
	start := single_pos_format4_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

single_pos_format4_value_count_byte_range :: proc(self: ^Single_Pos_Format4) -> Range(int) {
	start := single_pos_format4_value_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

single_pos_format4_value_records_byte_range :: proc(self: ^Single_Pos_Format4) -> Range(int) {
	value_count := single_pos_format4_value_count(self)
	start := single_pos_format4_value_count_byte_range(self).end
	item_size := compute_size(Value_Record, single_pos_format4_value_format(self)) or_else 0
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(font_types.uint24_to_u32(value_count)), item_size),
	)
	return {start, end}
}

#assert(SINGLE_POS_FORMAT4_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

pair_pos_format3_min_byte_range :: proc(self: ^Pair_Pos_Format3) -> Range(int) {
	return {0, pair_pos_format3_pair_set_offsets_byte_range(self).end}
}

pair_pos_format3_min_table_bytes :: proc(self: ^Pair_Pos_Format3) -> []u8 {
	data, _ := font_data_slice(pair_pos_format3_offset_data(self), pair_pos_format3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
pair_pos_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Pos_Format3 {
	table_data := table_data_read(Pair_Pos_Format3_Fixed_Header, data, PAIR_POS_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Pair_Pos_Format3_Fixed_Header :: struct {
	pos_format:      font_types.Big_Endian(u16),
	coverage_offset: font_types.Big_Endian(font_types.Offset32),
	value_format1:   font_types.Big_Endian(Value_Format),
	value_format2:   font_types.Big_Endian(Value_Format),
	pair_set_count:  font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Pair_Pos_Format3_Fixed_Header) <= PAIR_POS_FORMAT3_MIN_SIZE)
#assert(align_of(Pair_Pos_Format3_Fixed_Header) == 1)

// PairPosFormat3 (ISO/IEC 14496-22:2026).
Pair_Pos_Format3 :: struct {
	data: font_types.Table_Data(Pair_Pos_Format3_Fixed_Header),
}

PAIR_POS_FORMAT3_FORMAT :: u16(3)

PAIR_POS_FORMAT3_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(Value_Format) +
	size_of(Value_Format) +
	size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
pair_pos_format3_offset_data :: #force_inline proc(self: ^Pair_Pos_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 3
pair_pos_format3_pos_format :: proc(self: ^Pair_Pos_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of PairPos subtable.
pair_pos_format3_coverage_offset :: proc(self: ^Pair_Pos_Format3) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `pair_pos_format3_coverage_offset`.
pair_pos_format3_coverage :: proc(self: ^Pair_Pos_Format3) -> (value: Coverage_Table, err: Read_Error) {
	data := pair_pos_format3_offset_data(self)
	return offset_resolve(pair_pos_format3_coverage_offset(self), Coverage_Table, data)
}

// Defines the types of data in valueRecord1 — for the first
// glyph in the pair (may be zero).
pair_pos_format3_value_format1 :: proc(self: ^Pair_Pos_Format3) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format1.raw)
}

// Defines the types of data in valueRecord2 — for the second
// glyph in the pair (may be zero).
pair_pos_format3_value_format2 :: proc(self: ^Pair_Pos_Format3) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format2.raw)
}

// Number of PairSet tables
pair_pos_format3_pair_set_count :: proc(self: ^Pair_Pos_Format3) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pair_set_count)
}

// Array of offsets to PairSet tables. Offsets are from beginning
// of PairPos subtable, ordered by Coverage Index.
pair_pos_format3_pair_set_offsets :: proc(self: ^Pair_Pos_Format3) -> []font_types.Big_Endian(font_types.Offset24) {
	range := pair_pos_format3_pair_set_offsets_byte_range(self)
	data := pair_pos_format3_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `pair_pos_format3_pair_set_offsets`.
pair_pos_format3_pair_sets :: proc(
	self: ^Pair_Pos_Format3,
) -> Array_Of_Offsets(Pair_Set2, font_types.Offset24, Pair_Set2_Args) {
	data := pair_pos_format3_offset_data(self)
	offsets := pair_pos_format3_pair_set_offsets(self)
	return array_of_offsets_make_with_args(
		Pair_Set2,
		offsets,
		data,
		Pair_Set2_Args{pair_pos_format3_value_format1(self), pair_pos_format3_value_format2(self)},
	)
}

pair_pos_format3_pos_format_byte_range :: proc(self: ^Pair_Pos_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

pair_pos_format3_coverage_offset_byte_range :: proc(self: ^Pair_Pos_Format3) -> Range(int) {
	start := pair_pos_format3_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

pair_pos_format3_value_format1_byte_range :: proc(self: ^Pair_Pos_Format3) -> Range(int) {
	start := pair_pos_format3_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format3_value_format2_byte_range :: proc(self: ^Pair_Pos_Format3) -> Range(int) {
	start := pair_pos_format3_value_format1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format3_pair_set_count_byte_range :: proc(self: ^Pair_Pos_Format3) -> Range(int) {
	start := pair_pos_format3_value_format2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

pair_pos_format3_pair_set_offsets_byte_range :: proc(self: ^Pair_Pos_Format3) -> Range(int) {
	pair_set_count := pair_pos_format3_pair_set_count(self)
	start := pair_pos_format3_pair_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(pair_set_count)),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

#assert(PAIR_POS_FORMAT3_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

pair_set2_min_byte_range :: proc(self: ^Pair_Set2) -> Range(int) {
	return {0, pair_set2_pair_value_records_byte_range(self).end}
}

pair_set2_min_table_bytes :: proc(self: ^Pair_Set2) -> []u8 {
	data, _ := font_data_slice(pair_set2_offset_data(self), pair_set2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
pair_set2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Pair_Set2_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Set2 {
	table_data := table_data_read(Pair_Set2_Fixed_Header, data, PAIR_SET2_MIN_SIZE) or_return
	return {data = table_data, value_format1 = args.value_format1, value_format2 = args.value_format2}, nil
}

// The fields at the start of the table, which are read directly.
Pair_Set2_Fixed_Header :: struct {
	pair_value_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Pair_Set2_Fixed_Header) <= PAIR_SET2_MIN_SIZE)
#assert(align_of(Pair_Set2_Fixed_Header) == 1)

// PairSet2 (ISO/IEC 14496-22:2026).
Pair_Set2 :: struct {
	data:          font_types.Table_Data(Pair_Set2_Fixed_Header),
	value_format1: Value_Format,
	value_format2: Value_Format,
}

PAIR_SET2_MIN_SIZE :: size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
pair_set2_offset_data :: #force_inline proc(self: ^Pair_Set2) -> Font_Data {
	return {self.data.data}
}

// Number of PairValueRecords
pair_set2_pair_value_count :: proc(self: ^Pair_Set2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pair_value_count)
}

// Array of PairValueRecords, ordered by glyph ID of the second
// glyph.
pair_set2_pair_value_records :: proc(self: ^Pair_Set2) -> Computed_Array(Pair_Value_Record2, Pair_Value_Record2_Args) {
	range := pair_set2_pair_value_records_byte_range(self)
	data := pair_set2_offset_data(self)
	args := Pair_Value_Record2_Args{self.value_format1, self.value_format2}
	return computed_array_make(Pair_Value_Record2, data, range, args) or_else {}
}

pair_set2_pair_value_count_byte_range :: proc(self: ^Pair_Set2) -> Range(int) {
	return {0, size_of(font_types.Uint24)}
}

pair_set2_pair_value_records_byte_range :: proc(self: ^Pair_Set2) -> Range(int) {
	pair_value_count := pair_set2_pair_value_count(self)
	start := pair_set2_pair_value_count_byte_range(self).end
	item_size :=
		compute_size(Pair_Value_Record2, Pair_Value_Record2_Args{self.value_format1, self.value_format2}) or_else 0
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(font_types.uint24_to_u32(pair_value_count)), item_size),
	)
	return {start, end}
}

#assert(PAIR_SET2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// What reading a `Pair_Set2` needs.
Pair_Set2_Args :: struct {
	value_format1: Value_Format,
	value_format2: Value_Format,
}

// Part of `Pair_Set2`.
Pair_Value_Record2 :: struct {
	// Glyph ID of second glyph in the pair (first glyph is listed in
	// the Coverage table).
	second_glyph:  font_types.Big_Endian(font_types.Glyph_Id24),
	// Positioning data for the first glyph in the pair.
	value_record1: Value_Record,
	// Positioning data for the second glyph in the pair.
	value_record2: Value_Record,
}

// Glyph ID of second glyph in the pair (first glyph is listed in
// the Coverage table).
pair_value_record2_second_glyph :: proc(self: Pair_Value_Record2) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(self.second_glyph)
}

// What reading a `Pair_Value_Record2` needs.
Pair_Value_Record2_Args :: struct {
	value_format1: Value_Format,
	value_format2: Value_Format,
}

// impl(ComputeSize)
pair_value_record2_compute_size :: proc(
	$T: typeid,
	args: Pair_Value_Record2_Args,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Pair_Value_Record2 {
	result := 0
	overflow: bool
	result, overflow = intrinsics.overflow_add(result, size_of(font_types.Glyph_Id24))
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	size1 := compute_size(Value_Record, args.value_format1) or_else 0
	result, overflow = intrinsics.overflow_add(result, size1)
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	size2 := compute_size(Value_Record, args.value_format2) or_else 0
	result, overflow = intrinsics.overflow_add(result, size2)
	if overflow {
		return 0, Read_Error_Out_Of_Bounds{}
	}
	return result, nil
}

// impl(FontReadAt)
pair_value_record2_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Pair_Value_Record2_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Value_Record2 {
	cursor := font_data_cursor(data)
	cursor_advance_by(&cursor, offset)
	second_glyph := cursor_read_be(&cursor, font_types.Glyph_Id24) or_return
	value_record1 := cursor_read_at_with_args(&cursor, Value_Record, args.value_format1) or_return
	value_record2 := cursor_read_at_with_args(&cursor, Value_Record, args.value_format2) or_return
	return {second_glyph = second_glyph, value_record1 = value_record1, value_record2 = value_record2}, nil
}

pair_pos_format4_min_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	return {0, pair_pos_format4_class1_records_byte_range(self).end}
}

pair_pos_format4_min_table_bytes :: proc(self: ^Pair_Pos_Format4) -> []u8 {
	data, _ := font_data_slice(pair_pos_format4_offset_data(self), pair_pos_format4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
pair_pos_format4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Pair_Pos_Format4 {
	table_data := table_data_read(Pair_Pos_Format4_Fixed_Header, data, PAIR_POS_FORMAT4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Pair_Pos_Format4_Fixed_Header :: struct {
	pos_format:        font_types.Big_Endian(u16),
	coverage_offset:   font_types.Big_Endian(font_types.Offset32),
	value_format1:     font_types.Big_Endian(Value_Format),
	value_format2:     font_types.Big_Endian(Value_Format),
	class_def1_offset: font_types.Big_Endian(font_types.Offset32),
	class_def2_offset: font_types.Big_Endian(font_types.Offset32),
	class1_count:      font_types.Big_Endian(u16),
	class2_count:      font_types.Big_Endian(u16),
}

#assert(size_of(Pair_Pos_Format4_Fixed_Header) <= PAIR_POS_FORMAT4_MIN_SIZE)
#assert(align_of(Pair_Pos_Format4_Fixed_Header) == 1)

// PairPosFormat4 (ISO/IEC 14496-22:2026).
Pair_Pos_Format4 :: struct {
	data: font_types.Table_Data(Pair_Pos_Format4_Fixed_Header),
}

PAIR_POS_FORMAT4_FORMAT :: u16(4)

PAIR_POS_FORMAT4_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(Value_Format) +
	size_of(Value_Format) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(u16) +
	size_of(u16)

// The table's data, from whose start its offsets count.
pair_pos_format4_offset_data :: #force_inline proc(self: ^Pair_Pos_Format4) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 4
pair_pos_format4_pos_format :: proc(self: ^Pair_Pos_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of PairPos subtable.
pair_pos_format4_coverage_offset :: proc(self: ^Pair_Pos_Format4) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `pair_pos_format4_coverage_offset`.
pair_pos_format4_coverage :: proc(self: ^Pair_Pos_Format4) -> (value: Coverage_Table, err: Read_Error) {
	data := pair_pos_format4_offset_data(self)
	return offset_resolve(pair_pos_format4_coverage_offset(self), Coverage_Table, data)
}

// ValueRecord definition — for the first glyph of the pair (may
// be zero).
pair_pos_format4_value_format1 :: proc(self: ^Pair_Pos_Format4) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format1.raw)
}

// ValueRecord definition — for the second glyph of the pair
// (may be zero).
pair_pos_format4_value_format2 :: proc(self: ^Pair_Pos_Format4) -> Value_Format {
	return value_format_from_raw(Value_Format, font_types.table_data_header(self.data).value_format2.raw)
}

// Offset to ClassDef table, from beginning of PairPos subtable
// — for the first glyph of the pair.
pair_pos_format4_class_def1_offset :: proc(self: ^Pair_Pos_Format4) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_def1_offset)
}

// Attempt to resolve `pair_pos_format4_class_def1_offset`.
pair_pos_format4_class_def1 :: proc(self: ^Pair_Pos_Format4) -> (value: Class_Def, err: Read_Error) {
	data := pair_pos_format4_offset_data(self)
	return offset_resolve(pair_pos_format4_class_def1_offset(self), Class_Def, data)
}

// Offset to ClassDef table, from beginning of PairPos subtable
// — for the second glyph of the pair.
pair_pos_format4_class_def2_offset :: proc(self: ^Pair_Pos_Format4) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_def2_offset)
}

// Attempt to resolve `pair_pos_format4_class_def2_offset`.
pair_pos_format4_class_def2 :: proc(self: ^Pair_Pos_Format4) -> (value: Class_Def, err: Read_Error) {
	data := pair_pos_format4_offset_data(self)
	return offset_resolve(pair_pos_format4_class_def2_offset(self), Class_Def, data)
}

// Number of classes in classDef1 table — includes Class 0.
pair_pos_format4_class1_count :: proc(self: ^Pair_Pos_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class1_count)
}

// Number of classes in classDef2 table — includes Class 0.
pair_pos_format4_class2_count :: proc(self: ^Pair_Pos_Format4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class2_count)
}

// Array of Class1 records, ordered by classes in classDef1.
pair_pos_format4_class1_records :: proc(self: ^Pair_Pos_Format4) -> Computed_Array(Class1_Record, Class1_Record_Args) {
	range := pair_pos_format4_class1_records_byte_range(self)
	data := pair_pos_format4_offset_data(self)
	args := Class1_Record_Args {
		pair_pos_format4_class2_count(self),
		pair_pos_format4_value_format1(self),
		pair_pos_format4_value_format2(self),
	}
	return computed_array_make(Class1_Record, data, range, args) or_else {}
}

pair_pos_format4_pos_format_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	return {0, size_of(u16)}
}

pair_pos_format4_coverage_offset_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	start := pair_pos_format4_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

pair_pos_format4_value_format1_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	start := pair_pos_format4_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format4_value_format2_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	start := pair_pos_format4_value_format1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Value_Format))}
}

pair_pos_format4_class_def1_offset_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	start := pair_pos_format4_value_format2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

pair_pos_format4_class_def2_offset_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	start := pair_pos_format4_class_def1_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

pair_pos_format4_class1_count_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	start := pair_pos_format4_class_def2_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

pair_pos_format4_class2_count_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	start := pair_pos_format4_class1_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

pair_pos_format4_class1_records_byte_range :: proc(self: ^Pair_Pos_Format4) -> Range(int) {
	class1_count := pair_pos_format4_class1_count(self)
	start := pair_pos_format4_class2_count_byte_range(self).end
	item_size :=
		compute_size(
			Class1_Record,
			Class1_Record_Args {
				pair_pos_format4_class2_count(self),
				pair_pos_format4_value_format1(self),
				pair_pos_format4_value_format2(self),
			},
		) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(class1_count), item_size))
	return {start, end}
}

#assert(PAIR_POS_FORMAT4_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

cursive_pos_format2_min_byte_range :: proc(self: ^Cursive_Pos_Format2) -> Range(int) {
	return {0, cursive_pos_format2_entry_exit_record_byte_range(self).end}
}

cursive_pos_format2_min_table_bytes :: proc(self: ^Cursive_Pos_Format2) -> []u8 {
	data, _ := font_data_slice(cursive_pos_format2_offset_data(self), cursive_pos_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
cursive_pos_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cursive_Pos_Format2 {
	table_data := table_data_read(Cursive_Pos_Format2_Fixed_Header, data, CURSIVE_POS_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cursive_Pos_Format2_Fixed_Header :: struct {
	pos_format:       font_types.Big_Endian(u16),
	coverage_offset:  font_types.Big_Endian(font_types.Offset32),
	entry_exit_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Cursive_Pos_Format2_Fixed_Header) <= CURSIVE_POS_FORMAT2_MIN_SIZE)
#assert(align_of(Cursive_Pos_Format2_Fixed_Header) == 1)

// CursivePosFormat2 (ISO/IEC 14496-22:2026).
Cursive_Pos_Format2 :: struct {
	data: font_types.Table_Data(Cursive_Pos_Format2_Fixed_Header),
}

CURSIVE_POS_FORMAT2_FORMAT :: u16(2)

CURSIVE_POS_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
cursive_pos_format2_offset_data :: #force_inline proc(self: ^Cursive_Pos_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
cursive_pos_format2_pos_format :: proc(self: ^Cursive_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Coverage table, from beginning of CursivePos subtable.
cursive_pos_format2_coverage_offset :: proc(self: ^Cursive_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `cursive_pos_format2_coverage_offset`.
cursive_pos_format2_coverage :: proc(self: ^Cursive_Pos_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := cursive_pos_format2_offset_data(self)
	return offset_resolve(cursive_pos_format2_coverage_offset(self), Coverage_Table, data)
}

// Number of EntryExit records
cursive_pos_format2_entry_exit_count :: proc(self: ^Cursive_Pos_Format2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_exit_count)
}

// Array of EntryExit records, in Coverage index order.
cursive_pos_format2_entry_exit_record :: proc(self: ^Cursive_Pos_Format2) -> []Entry_Exit_Record2 {
	range := cursive_pos_format2_entry_exit_record_byte_range(self)
	return font_data_read_array(cursive_pos_format2_offset_data(self), Entry_Exit_Record2, range) or_else nil
}

cursive_pos_format2_pos_format_byte_range :: proc(self: ^Cursive_Pos_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

cursive_pos_format2_coverage_offset_byte_range :: proc(self: ^Cursive_Pos_Format2) -> Range(int) {
	start := cursive_pos_format2_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

cursive_pos_format2_entry_exit_count_byte_range :: proc(self: ^Cursive_Pos_Format2) -> Range(int) {
	start := cursive_pos_format2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

cursive_pos_format2_entry_exit_record_byte_range :: proc(self: ^Cursive_Pos_Format2) -> Range(int) {
	entry_exit_count := cursive_pos_format2_entry_exit_count(self)
	start := cursive_pos_format2_entry_exit_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(font_types.uint24_to_u32(entry_exit_count)), size_of(Entry_Exit_Record2)),
	)
	return {start, end}
}

#assert(CURSIVE_POS_FORMAT2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// EntryExitRecord2 (ISO/IEC 14496-22:2026).
Entry_Exit_Record2 :: struct {
	// Offset to entryAnchor table, from beginning of CursivePos
	// subtable (may be NULL).
	entry_anchor_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset24)),
	// Offset to exitAnchor table, from beginning of CursivePos
	// subtable (may be NULL).
	exit_anchor_offset:  font_types.Big_Endian(font_types.Nullable(font_types.Offset24)),
}

#assert(size_of(Entry_Exit_Record2) == size_of(font_types.Offset24) + size_of(font_types.Offset24))
#assert(align_of(Entry_Exit_Record2) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Entry_Exit_Record2))

// Offset to entryAnchor table, from beginning of CursivePos
// subtable (may be NULL).
entry_exit_record2_entry_anchor_offset :: proc(self: Entry_Exit_Record2) -> font_types.Nullable(font_types.Offset24) {
	return font_types.big_endian_get(self.entry_anchor_offset)
}

// Offset to entryAnchor table, from beginning of CursivePos
// subtable (may be NULL).
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
entry_exit_record2_entry_anchor :: proc(
	self: Entry_Exit_Record2,
	data: Font_Data,
) -> (
	value: Anchor_Table,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(entry_exit_record2_entry_anchor_offset(self), Anchor_Table, data)
}

// Offset to exitAnchor table, from beginning of CursivePos
// subtable (may be NULL).
entry_exit_record2_exit_anchor_offset :: proc(self: Entry_Exit_Record2) -> font_types.Nullable(font_types.Offset24) {
	return font_types.big_endian_get(self.exit_anchor_offset)
}

// Offset to exitAnchor table, from beginning of CursivePos
// subtable (may be NULL).
//
// `data` is the parent table's `offset_data`.
//
// `ok` is false for a null offset.
entry_exit_record2_exit_anchor :: proc(
	self: Entry_Exit_Record2,
	data: Font_Data,
) -> (
	value: Anchor_Table,
	err: Read_Error,
	ok: bool,
) {
	return nullable_resolve(entry_exit_record2_exit_anchor_offset(self), Anchor_Table, data)
}

// CursivePos (ISO/IEC 14496-22:2026).
Cursive_Pos :: union #no_nil {
	Cursive_Pos_Format1,
	Cursive_Pos_Format2,
}

// Return the `Font_Data` used to resolve offsets for this table.
cursive_pos_offset_data :: proc(self: ^Cursive_Pos) -> Font_Data {
	switch &item in self {
	case Cursive_Pos_Format1:
		return cursive_pos_format1_offset_data(&item)
	case Cursive_Pos_Format2:
		return cursive_pos_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
cursive_pos_pos_format :: proc(self: ^Cursive_Pos) -> u16 {
	switch &item in self {
	case Cursive_Pos_Format1:
		return cursive_pos_format1_pos_format(&item)
	case Cursive_Pos_Format2:
		return cursive_pos_format2_pos_format(&item)
	}
	return 0
}

// impl(FontRead)
cursive_pos_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Cursive_Pos {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case CURSIVE_POS_FORMAT1_FORMAT:
		return font_read_read(Cursive_Pos_Format1, data) or_return, nil
	case CURSIVE_POS_FORMAT2_FORMAT:
		return font_read_read(Cursive_Pos_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

cursive_pos_min_byte_range :: proc(self: ^Cursive_Pos) -> Range(int) {
	switch &item in self {
	case Cursive_Pos_Format1:
		return cursive_pos_format1_min_byte_range(&item)
	case Cursive_Pos_Format2:
		return cursive_pos_format2_min_byte_range(&item)
	}
	return {}
}

cursive_pos_min_table_bytes :: proc(self: ^Cursive_Pos) -> []u8 {
	switch &item in self {
	case Cursive_Pos_Format1:
		return cursive_pos_format1_min_table_bytes(&item)
	case Cursive_Pos_Format2:
		return cursive_pos_format2_min_table_bytes(&item)
	}
	return nil
}
