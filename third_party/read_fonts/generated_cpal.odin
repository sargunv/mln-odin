package mln_third_party_read_fonts

import "base:intrinsics"
import "core:slice"
import "core:strings"
import font_types "mln:third_party/font_types"

cpal_min_byte_range :: proc(self: ^Cpal) -> Range(int) {
	return {0, cpal_color_record_indices_byte_range(self).end}
}

cpal_min_table_bytes :: proc(self: ^Cpal) -> []u8 {
	data, _ := font_data_slice(cpal_offset_data(self), cpal_min_byte_range(self))
	return data.bytes
}

CPAL_TAG :: font_types.Tag{'C', 'P', 'A', 'L'}

// impl(TopLevelTable)
cpal_tag :: proc($T: typeid) -> font_types.Tag where T == Cpal {
	return CPAL_TAG
}

// impl(FontRead)
cpal_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Cpal {
	table_data := table_data_read(Cpal_Fixed_Header, data, CPAL_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Cpal_Fixed_Header :: struct {
	version:                    font_types.Big_Endian(u16),
	num_palette_entries:        font_types.Big_Endian(u16),
	num_palettes:               font_types.Big_Endian(u16),
	num_color_records:          font_types.Big_Endian(u16),
	color_records_array_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
}

#assert(size_of(Cpal_Fixed_Header) <= CPAL_MIN_SIZE)
#assert(align_of(Cpal_Fixed_Header) == 1)

// [CPAL (Color Palette Table)](https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#palette-table-header) table
Cpal :: struct {
	data: font_types.Table_Data(Cpal_Fixed_Header),
}

CPAL_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
cpal_offset_data :: #force_inline proc(self: ^Cpal) -> Font_Data {
	return {self.data.data}
}

// Table version number (=0).
cpal_version :: proc(self: ^Cpal) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of palette entries in each palette.
cpal_num_palette_entries :: proc(self: ^Cpal) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_palette_entries)
}

// Number of palettes in the table.
cpal_num_palettes :: proc(self: ^Cpal) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_palettes)
}

// Total number of color records, combined for all palettes.
cpal_num_color_records :: proc(self: ^Cpal) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_color_records)
}

// Offset from the beginning of CPAL table to the first
// ColorRecord.
cpal_color_records_array_offset :: proc(self: ^Cpal) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).color_records_array_offset)
}

// Attempt to resolve `cpal_color_records_array_offset`.
//
// `ok` is false for a null offset.
cpal_color_records_array :: proc(self: ^Cpal) -> (value: []Color_Record, err: Read_Error, ok: bool) {
	data := cpal_offset_data(self)
	args := cpal_num_color_records(self)
	return nullable_resolve_with_args(cpal_color_records_array_offset(self), []Color_Record, data, args)
}

// Index of each palette’s first color record in the combined
// color record array.
cpal_color_record_indices :: proc(self: ^Cpal) -> []font_types.Big_Endian(u16) {
	range := cpal_color_record_indices_byte_range(self)
	return font_data_read_array(cpal_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// Offset from the beginning of CPAL table to the [Palette Types Array][].
//
// This is an array of 32-bit flag fields that describe properties of each palette.
//
// [Palette Types Array]: https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#palette-type-array
cpal_palette_types_array_offset :: proc(self: ^Cpal) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		cpal_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		cpal_palette_types_array_offset_byte_range(self),
	)
}

// Attempt to resolve `cpal_palette_types_array_offset`.
//
// `ok` is false when the offset is absent or null.
cpal_palette_types_array :: proc(
	self: ^Cpal,
) -> (
	value: []font_types.Big_Endian(Palette_Type),
	err: Read_Error,
	ok: bool,
) {
	data := cpal_offset_data(self)
	args := cpal_num_palettes(self)
	offset := cpal_palette_types_array_offset(self) or_return
	return nullable_resolve_with_args(offset, []font_types.Big_Endian(Palette_Type), data, args)
}

// Offset from the beginning of CPAL table to the [Palette Labels Array][].
//
// This is an array of 'name' table IDs (typically in the font-specific name
// ID range) that specify user interface strings associated with  each palette.
// Use 0xFFFF if no name ID is provided for a palette.
//
// [Palette Labels Array]: https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#palette-labels-array
cpal_palette_labels_array_offset :: proc(self: ^Cpal) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		cpal_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		cpal_palette_labels_array_offset_byte_range(self),
	)
}

// Attempt to resolve `cpal_palette_labels_array_offset`.
//
// `ok` is false when the offset is absent or null.
cpal_palette_labels_array :: proc(
	self: ^Cpal,
) -> (
	value: []font_types.Big_Endian(font_types.Name_Id),
	err: Read_Error,
	ok: bool,
) {
	data := cpal_offset_data(self)
	args := cpal_num_palettes(self)
	offset := cpal_palette_labels_array_offset(self) or_return
	return nullable_resolve_with_args(offset, []font_types.Big_Endian(font_types.Name_Id), data, args)
}

// Offset from the beginning of CPAL table to the [Palette Entry Labels Array][].
//
// This is an array of 'name' table IDs (typically in the font-specific name
// ID range) that specify user interface strings associated with  each palette
// entry, e.g. “Outline”, “Fill”. This set of palette entry labels applies
// to all palettes in the font. Use  0xFFFF if no name ID is provided for a
// palette entry.
//
// [Palette Entry Labels Array]: https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#palette-entry-label-array
cpal_palette_entry_labels_array_offset :: proc(
	self: ^Cpal,
) -> (
	offset: font_types.Nullable(font_types.Offset32),
	ok: bool,
) {
	return font_data_read_optional(
		cpal_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		cpal_palette_entry_labels_array_offset_byte_range(self),
	)
}

// Attempt to resolve `cpal_palette_entry_labels_array_offset`.
//
// `ok` is false when the offset is absent or null.
cpal_palette_entry_labels_array :: proc(
	self: ^Cpal,
) -> (
	value: []font_types.Big_Endian(font_types.Name_Id),
	err: Read_Error,
	ok: bool,
) {
	data := cpal_offset_data(self)
	args := cpal_num_palette_entries(self)
	offset := cpal_palette_entry_labels_array_offset(self) or_return
	return nullable_resolve_with_args(offset, []font_types.Big_Endian(font_types.Name_Id), data, args)
}

cpal_version_byte_range :: proc(self: ^Cpal) -> Range(int) {
	return {0, size_of(u16)}
}

cpal_num_palette_entries_byte_range :: proc(self: ^Cpal) -> Range(int) {
	start := cpal_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cpal_num_palettes_byte_range :: proc(self: ^Cpal) -> Range(int) {
	start := cpal_num_palette_entries_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cpal_num_color_records_byte_range :: proc(self: ^Cpal) -> Range(int) {
	start := cpal_num_palettes_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

cpal_color_records_array_offset_byte_range :: proc(self: ^Cpal) -> Range(int) {
	start := cpal_num_color_records_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

cpal_color_record_indices_byte_range :: proc(self: ^Cpal) -> Range(int) {
	num_palettes := cpal_num_palettes(self)
	start := cpal_color_records_array_offset_byte_range(self).end
	return {start, usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_palettes), size_of(u16)))}
}

cpal_palette_types_array_offset_byte_range :: proc(self: ^Cpal) -> Range(int) {
	start := cpal_color_record_indices_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(cpal_version(self), 1) else start
	return {start, end}
}

cpal_palette_labels_array_offset_byte_range :: proc(self: ^Cpal) -> Range(int) {
	start := cpal_palette_types_array_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(cpal_version(self), 1) else start
	return {start, end}
}

cpal_palette_entry_labels_array_offset_byte_range :: proc(self: ^Cpal) -> Range(int) {
	start := cpal_palette_labels_array_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(cpal_version(self), 1) else start
	return {start, end}
}

#assert(CPAL_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Flags describing the backgrounds for which a palette is suitable.
//
// These flags help applications select a palette for the intended background.
// Both flags may be set when a palette is suitable for both light and dark
// backgrounds. All other bits are reserved and must be zero.
//
// Palette type information is optional and is available in CPAL version 1.
// See the [CPAL palette type specification](https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#palette-type-array).
//
// A value read from a font holds only the defined bits (`palette_type_from_bits_truncate`).
Palette_Type :: bit_set[Palette_Type_Flag;u32]
#assert(size_of(Palette_Type) == size_of(u32))

// The flags of `Palette_Type`, at their bit positions.
Palette_Type_Flag :: enum u32 {
	// The palette is suitable for displaying text on a light background, such as white.
	Usable_With_Light_Background = 0,
	// The palette is suitable for displaying text on a dark background, such as black.
	Usable_With_Dark_Background  = 1,
}

PALETTE_TYPE_ALL :: Palette_Type{.Usable_With_Light_Background, .Usable_With_Dark_Background}

// The defined flags of `bits_`; its other bits are dropped.
palette_type_from_bits_truncate :: proc "contextless" (bits_: u32) -> Palette_Type {
	return transmute(Palette_Type)(bits_ & transmute(u32)PALETTE_TYPE_ALL)
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
palette_type_debug_format :: proc(b: ^strings.Builder, self: Palette_Type) {
	@(static, rodata)
	members := [?]Palette_Type_Member {
		{"USABLE_WITH_LIGHT_BACKGROUND", Palette_Type{.Usable_With_Light_Background}},
		{"USABLE_WITH_DARK_BACKGROUND", Palette_Type{.Usable_With_Dark_Background}},
	}
	first := true
	for member in members {
		if member.value <= self {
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

@(private = "file")
Palette_Type_Member :: struct {
	name:  string,
	value: Palette_Type,
}

// The big-endian bytes of the `u32`. font_types' `scalar_to_raw` and
// `scalar_from_raw` groups, which its generic reads call, cannot list a type of
// this package.
palette_type_to_raw :: proc(self: Palette_Type) -> [4]u8 {
	return font_types.u32_to_raw(transmute(u32)self)
}

palette_type_from_raw :: proc($T: typeid, raw: [4]u8) -> T where T == Palette_Type {
	t := font_types.u32_from_raw(u32, raw)
	return palette_type_from_bits_truncate(t)
}

// A palette color stored as four 8-bit components.
//
// The RGB components use the non-linear sRGB encoding and are not premultiplied
// by alpha. Alpha represents opacity on a linear scale: 0 is fully transparent
// and 255 is fully opaque.
//
// See the [CPAL color record specification](https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#palette-entries-and-color-records).
//
// Order with `color_record_cmp`.
Color_Record :: struct {
	// Blue component in non-linear sRGB, from 0 to 255.
	blue:  u8,
	// Green component in non-linear sRGB, from 0 to 255.
	green: u8,
	// Red component in non-linear sRGB, from 0 to 255.
	red:   u8,
	// Opacity, from 0 (fully transparent) to 255 (fully opaque).
	//
	// This may be combined with additional opacity specified by the paint
	// using this color, such as the alpha value in a COLR paint table.
	alpha: u8,
}

#assert(size_of(Color_Record) == size_of(u8) + size_of(u8) + size_of(u8) + size_of(u8))
#assert(align_of(Color_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Color_Record))

// Compares the fields in declaration order.
color_record_cmp :: proc(a, b: Color_Record) -> slice.Ordering {
	if o := slice.cmp(a.blue, b.blue); o != .Equal {
		return o
	}
	if o := slice.cmp(a.green, b.green); o != .Equal {
		return o
	}
	if o := slice.cmp(a.red, b.red); o != .Equal {
		return o
	}
	return slice.cmp(a.alpha, b.alpha)
}
