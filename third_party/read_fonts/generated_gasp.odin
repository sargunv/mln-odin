package mln_third_party_read_fonts

import "base:intrinsics"
import "core:slice"
import "core:strings"
import font_types "mln:third_party/font_types"

gasp_min_byte_range :: proc(self: ^Gasp) -> Range(int) {
	return {0, gasp_gasp_ranges_byte_range(self).end}
}

gasp_min_table_bytes :: proc(self: ^Gasp) -> []u8 {
	data, _ := font_data_slice(gasp_offset_data(self), gasp_min_byte_range(self))
	return data.bytes
}

GASP_TAG :: font_types.Tag{'g', 'a', 's', 'p'}

// impl(TopLevelTable)
gasp_tag :: proc($T: typeid) -> font_types.Tag where T == Gasp {
	return GASP_TAG
}

// impl(FontRead)
gasp_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Gasp {
	table_data := table_data_read(Gasp_Fixed_Header, data, GASP_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Gasp_Fixed_Header :: struct {
	version:    font_types.Big_Endian(u16),
	num_ranges: font_types.Big_Endian(u16),
}

#assert(size_of(Gasp_Fixed_Header) <= GASP_MIN_SIZE)
#assert(align_of(Gasp_Fixed_Header) == 1)

// [gasp](https://learn.microsoft.com/en-us/typography/opentype/spec/gasp#gasp-table-formats)
Gasp :: struct {
	data: font_types.Table_Data(Gasp_Fixed_Header),
}

GASP_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
gasp_offset_data :: #force_inline proc(self: ^Gasp) -> Font_Data {
	return {self.data.data}
}

// Version number (set to 1)
gasp_version :: proc(self: ^Gasp) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of records to follow
gasp_num_ranges :: proc(self: ^Gasp) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_ranges)
}

// Sorted by ppem
gasp_gasp_ranges :: proc(self: ^Gasp) -> []Gasp_Range {
	range := gasp_gasp_ranges_byte_range(self)
	return font_data_read_array(gasp_offset_data(self), Gasp_Range, range) or_else nil
}

gasp_version_byte_range :: proc(self: ^Gasp) -> Range(int) {
	return {0, size_of(u16)}
}

gasp_num_ranges_byte_range :: proc(self: ^Gasp) -> Range(int) {
	start := gasp_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

gasp_gasp_ranges_byte_range :: proc(self: ^Gasp) -> Range(int) {
	num_ranges := gasp_num_ranges(self)
	start := gasp_num_ranges_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_ranges), size_of(Gasp_Range)))
	return {start, end}
}

#assert(GASP_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A range of sizes and the rasterizer behavior used for them.
Gasp_Range :: struct {
	// Upper limit of range, in PPEM
	range_max_ppem:      font_types.Big_Endian(u16),
	// Flags describing desired rasterizer behavior. `Big_Endian`'s procs
	// cannot read this type (see `gasp_range_behavior_from_raw`): use
	// `gasp_range_range_gasp_behavior`.
	range_gasp_behavior: font_types.Big_Endian(Gasp_Range_Behavior),
}

#assert(size_of(Gasp_Range) == size_of(u16) + size_of(Gasp_Range_Behavior))
#assert(align_of(Gasp_Range) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Gasp_Range))

// Upper limit of range, in PPEM
gasp_range_range_max_ppem :: proc(self: Gasp_Range) -> u16 {
	return font_types.big_endian_get(self.range_max_ppem)
}

// Flags describing desired rasterizer behavior.
gasp_range_range_gasp_behavior :: proc(self: Gasp_Range) -> Gasp_Range_Behavior {
	return gasp_range_behavior_from_raw(Gasp_Range_Behavior, self.range_gasp_behavior.raw)
}

// Orders by the upper limit, then by the bits of the behavior.
gasp_range_cmp :: proc(a, b: Gasp_Range) -> slice.Ordering {
	if o := font_types.big_endian_cmp(a.range_max_ppem, b.range_max_ppem); o != .Equal {
		return o
	}
	return slice.cmp(transmute(u16)gasp_range_range_gasp_behavior(a), transmute(u16)gasp_range_range_gasp_behavior(b))
}

// Flags describing a gasp range's desired rasterizer behavior.
//
// A value read from a font holds only the defined bits (`gasp_range_behavior_from_bits_truncate`).
Gasp_Range_Behavior :: bit_set[Gasp_Range_Behavior_Flag;u16]
#assert(size_of(Gasp_Range_Behavior) == size_of(u16))

// The flags of `Gasp_Range_Behavior`, at their bit positions.
Gasp_Range_Behavior_Flag :: enum u16 {
	// Use gridfitting
	Gasp_Gridfit             = 0,
	// Use grayscale rendering
	Gasp_Dogray              = 1,
	// Use gridfitting with ClearType symmetric smoothing Only
	// supported in version 1 'gasp'
	Gasp_Symmetric_Gridfit   = 2,
	// Use smoothing along multiple axes with ClearType® Only
	// supported in version 1 'gasp'
	Gasp_Symmetric_Smoothing = 3,
}

GASP_RANGE_BEHAVIOR_ALL :: Gasp_Range_Behavior {
	.Gasp_Gridfit,
	.Gasp_Dogray,
	.Gasp_Symmetric_Gridfit,
	.Gasp_Symmetric_Smoothing,
}

// The defined flags of `bits_`; its other bits are dropped.
gasp_range_behavior_from_bits_truncate :: proc "contextless" (bits_: u16) -> Gasp_Range_Behavior {
	return transmute(Gasp_Range_Behavior)(bits_ & transmute(u16)GASP_RANGE_BEHAVIOR_ALL)
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
gasp_range_behavior_debug_format :: proc(b: ^strings.Builder, self: Gasp_Range_Behavior) {
	@(static, rodata)
	members := [?]Gasp_Range_Behavior_Member {
		{"GASP_GRIDFIT", Gasp_Range_Behavior{.Gasp_Gridfit}},
		{"GASP_DOGRAY", Gasp_Range_Behavior{.Gasp_Dogray}},
		{"GASP_SYMMETRIC_GRIDFIT", Gasp_Range_Behavior{.Gasp_Symmetric_Gridfit}},
		{"GASP_SYMMETRIC_SMOOTHING", Gasp_Range_Behavior{.Gasp_Symmetric_Smoothing}},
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
Gasp_Range_Behavior_Member :: struct {
	name:  string,
	value: Gasp_Range_Behavior,
}

// The big-endian bytes of the `u16`. font_types' `scalar_to_raw` and
// `scalar_from_raw` groups, which its generic reads call, cannot list a type of
// this package.
gasp_range_behavior_to_raw :: proc(self: Gasp_Range_Behavior) -> [2]u8 {
	return font_types.u16_to_raw(transmute(u16)self)
}

gasp_range_behavior_from_raw :: proc($T: typeid, raw: [2]u8) -> T where T == Gasp_Range_Behavior {
	t := font_types.u16_from_raw(u16, raw)
	return gasp_range_behavior_from_bits_truncate(t)
}
