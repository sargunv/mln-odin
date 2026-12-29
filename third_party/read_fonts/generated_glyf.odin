package mln_third_party_read_fonts

import "core:strings"
import font_types "mln:third_party/font_types"

GLYF_TAG :: font_types.Tag{'g', 'l', 'y', 'f'}

// impl(TopLevelTable)
glyf_tag :: proc($T: typeid) -> font_types.Tag where T == Glyf {
	return GLYF_TAG
}

// impl(FontRead)
glyf_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Glyf {
	table_data := table_data_read(Glyf_Fixed_Header, data, GLYF_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Glyf_Fixed_Header :: struct {}

#assert(size_of(Glyf_Fixed_Header) <= GLYF_MIN_SIZE)
#assert(align_of(Glyf_Fixed_Header) == 1)

// The [glyf (Glyph Data)](https://docs.microsoft.com/en-us/typography/opentype/spec/glyf) table
Glyf :: struct {
	data: font_types.Table_Data(Glyf_Fixed_Header),
}

GLYF_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
glyf_offset_data :: #force_inline proc(self: ^Glyf) -> Font_Data {
	return {self.data.data}
}

#assert(GLYF_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

simple_glyph_min_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	return {0, simple_glyph_glyph_data_byte_range(self).end}
}

simple_glyph_min_table_bytes :: proc(self: ^Simple_Glyph) -> []u8 {
	data, _ := font_data_slice(simple_glyph_offset_data(self), simple_glyph_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
simple_glyph_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Simple_Glyph {
	table_data := table_data_read(Simple_Glyph_Fixed_Header, data, SIMPLE_GLYPH_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Simple_Glyph_Fixed_Header :: struct {
	number_of_contours: font_types.Big_Endian(i16),
	x_min:              font_types.Big_Endian(i16),
	y_min:              font_types.Big_Endian(i16),
	x_max:              font_types.Big_Endian(i16),
	y_max:              font_types.Big_Endian(i16),
}

#assert(size_of(Simple_Glyph_Fixed_Header) <= SIMPLE_GLYPH_MIN_SIZE)
#assert(align_of(Simple_Glyph_Fixed_Header) == 1)

// The [Glyph Header](https://docs.microsoft.com/en-us/typography/opentype/spec/glyf#glyph-headers)
Simple_Glyph :: struct {
	data: font_types.Table_Data(Simple_Glyph_Fixed_Header),
}

SIMPLE_GLYPH_MIN_SIZE :: size_of(i16) + size_of(i16) + size_of(i16) + size_of(i16) + size_of(i16) + size_of(u16)

// The table's data, from whose start its offsets count.
simple_glyph_offset_data :: #force_inline proc(self: ^Simple_Glyph) -> Font_Data {
	return {self.data.data}
}

// If the number of contours is greater than or equal to zero,
// this is a simple glyph. If negative, this is a composite glyph
// — the value -1 should be used for composite glyphs.
simple_glyph_number_of_contours :: proc(self: ^Simple_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).number_of_contours)
}

// Minimum x for coordinate data.
simple_glyph_x_min :: proc(self: ^Simple_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_min)
}

// Minimum y for coordinate data.
simple_glyph_y_min :: proc(self: ^Simple_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_min)
}

// Maximum x for coordinate data.
simple_glyph_x_max :: proc(self: ^Simple_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_max)
}

// Maximum y for coordinate data.
simple_glyph_y_max :: proc(self: ^Simple_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_max)
}

// Array of point indices for the last point of each contour,
// in increasing numeric order
simple_glyph_end_pts_of_contours :: proc(self: ^Simple_Glyph) -> []font_types.Big_Endian(u16) {
	range := simple_glyph_end_pts_of_contours_byte_range(self)
	return font_data_read_array(simple_glyph_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

// Total number of bytes for instructions. If instructionLength is
// zero, no instructions are present for this glyph, and this
// field is followed directly by the flags field.
simple_glyph_instruction_length :: proc(self: ^Simple_Glyph) -> u16 {
	range := simple_glyph_instruction_length_byte_range(self)
	return font_data_read_at(simple_glyph_offset_data(self), u16, range.start) or_else 0
}

// Array of instruction byte code for the glyph.
simple_glyph_instructions :: proc(self: ^Simple_Glyph) -> []u8 {
	range := simple_glyph_instructions_byte_range(self)
	return font_data_read_array(simple_glyph_offset_data(self), u8, range) or_else nil
}

// the raw data for flags & x/y coordinates
simple_glyph_glyph_data :: proc(self: ^Simple_Glyph) -> []u8 {
	range := simple_glyph_glyph_data_byte_range(self)
	return font_data_read_array(simple_glyph_offset_data(self), u8, range) or_else nil
}

simple_glyph_number_of_contours_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	return {0, size_of(i16)}
}

simple_glyph_x_min_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	start := simple_glyph_number_of_contours_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

simple_glyph_y_min_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	start := simple_glyph_x_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

simple_glyph_x_max_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	start := simple_glyph_y_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

simple_glyph_y_max_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	start := simple_glyph_x_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

simple_glyph_end_pts_of_contours_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	number_of_contours := simple_glyph_number_of_contours(self)
	start := simple_glyph_y_max_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(number_of_contours), size_of(u16)))
	return {start, end}
}

simple_glyph_instruction_length_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	start := simple_glyph_end_pts_of_contours_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

simple_glyph_instructions_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	instruction_length := simple_glyph_instruction_length(self)
	start := simple_glyph_instruction_length_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(instruction_length), size_of(u8)))
	return {start, end}
}

simple_glyph_glyph_data_byte_range :: proc(self: ^Simple_Glyph) -> Range(int) {
	start := simple_glyph_instructions_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(simple_glyph_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(SIMPLE_GLYPH_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A flag of `Simple_Glyph_Flags`, at its bit position.
Simple_Glyph_Flag :: enum u8 {
	// Bit 0: If set, the point is on the curve; otherwise, it is off
	// the curve.
	On_Curve_Point                       = 0,
	// Bit 1: If set, the corresponding x-coordinate is 1 byte long,
	// and the sign is determined by the
	// X_IS_SAME_OR_POSITIVE_X_SHORT_VECTOR flag. If not set, its
	// interpretation depends on the
	// X_IS_SAME_OR_POSITIVE_X_SHORT_VECTOR flag: If that other flag
	// is set, the x-coordinate is the same as the previous
	// x-coordinate, and no element is added to the xCoordinates
	// array. If both flags are not set, the corresponding element in
	// the xCoordinates array is two bytes and interpreted as a signed
	// integer. See the description of the
	// X_IS_SAME_OR_POSITIVE_X_SHORT_VECTOR flag for additional
	// information.
	X_Short_Vector                       = 1,
	// Bit 2: If set, the corresponding y-coordinate is 1 byte long,
	// and the sign is determined by the
	// Y_IS_SAME_OR_POSITIVE_Y_SHORT_VECTOR flag. If not set, its
	// interpretation depends on the
	// Y_IS_SAME_OR_POSITIVE_Y_SHORT_VECTOR flag: If that other flag
	// is set, the y-coordinate is the same as the previous
	// y-coordinate, and no element is added to the yCoordinates
	// array. If both flags are not set, the corresponding element in
	// the yCoordinates array is two bytes and interpreted as a signed
	// integer. See the description of the
	// Y_IS_SAME_OR_POSITIVE_Y_SHORT_VECTOR flag for additional
	// information.
	Y_Short_Vector                       = 2,
	// Bit 3: If set, the next byte (read as unsigned) specifies the
	// number of additional times this flag byte is to be repeated in
	// the logical flags array — that is, the number of additional
	// logical flag entries inserted after this entry. (In the
	// expanded logical array, this bit is ignored.) In this way, the
	// number of flags listed can be smaller than the number of points
	// in the glyph description.
	Repeat_Flag                          = 3,
	// Bit 4: This flag has two meanings, depending on how the
	// X_SHORT_VECTOR flag is set. If X_SHORT_VECTOR is set, this bit
	// describes the sign of the value, with 1 equalling positive and
	// 0 negative. If X_SHORT_VECTOR is not set and this bit is set,
	// then the current x-coordinate is the same as the previous
	// x-coordinate. If X_SHORT_VECTOR is not set and this bit is also
	// not set, the current x-coordinate is a signed 16-bit delta
	// vector.
	X_Is_Same_Or_Positive_X_Short_Vector = 4,
	// Bit 5: This flag has two meanings, depending on how the
	// Y_SHORT_VECTOR flag is set. If Y_SHORT_VECTOR is set, this bit
	// describes the sign of the value, with 1 equalling positive and
	// 0 negative. If Y_SHORT_VECTOR is not set and this bit is set,
	// then the current y-coordinate is the same as the previous
	// y-coordinate. If Y_SHORT_VECTOR is not set and this bit is also
	// not set, the current y-coordinate is a signed 16-bit delta
	// vector.
	Y_Is_Same_Or_Positive_Y_Short_Vector = 5,
	// Bit 6: If set, contours in the glyph description may overlap.
	// Use of this flag is not required in OpenType — that is, it is
	// valid to have contours overlap without having this flag set. It
	// may affect behaviors in some platforms, however. (See the
	// discussion of “Overlapping contours” in Apple’s
	// specification for details regarding behavior in Apple
	// platforms.) When used, it must be set on the first flag byte
	// for the glyph. See additional details below.
	Overlap_Simple                       = 6,
	// Bit 7: Off-curve point belongs to a cubic-Bezier segment in GLYF
	// (ISO/IEC 14496-22:2026, 5.2.8).
	Cubic                                = 7,
}

// Flags used in `Simple_Glyph`.
Simple_Glyph_Flags :: bit_set[Simple_Glyph_Flag;u8]

// The set containing all flags.
SIMPLE_GLYPH_FLAGS_ALL :: Simple_Glyph_Flags {
	.On_Curve_Point,
	.X_Short_Vector,
	.Y_Short_Vector,
	.Repeat_Flag,
	.X_Is_Same_Or_Positive_X_Short_Vector,
	.Y_Is_Same_Or_Positive_Y_Short_Vector,
	.Overlap_Simple,
	.Cubic,
}

// Convert from underlying bit representation, unless that
// representation contains bits that do not correspond to a flag.
simple_glyph_flags_from_bits :: #force_inline proc "contextless" (bits_: u8) -> (flags: Simple_Glyph_Flags, ok: bool) {
	if (bits_ & ~transmute(u8)SIMPLE_GLYPH_FLAGS_ALL) == 0 {
		return transmute(Simple_Glyph_Flags)bits_, true
	}
	return {}, false
}

// The defined flags of `bits_`; its other bits are dropped.
simple_glyph_flags_from_bits_truncate :: #force_inline proc "contextless" (bits_: u8) -> Simple_Glyph_Flags {
	return transmute(Simple_Glyph_Flags)(bits_ & transmute(u8)SIMPLE_GLYPH_FLAGS_ALL)
}

@(private = "file", rodata)
simple_glyph_flags_members := [?]Simple_Glyph_Flags_Members_Entry {
	{"ON_CURVE_POINT", {.On_Curve_Point}},
	{"X_SHORT_VECTOR", {.X_Short_Vector}},
	{"Y_SHORT_VECTOR", {.Y_Short_Vector}},
	{"REPEAT_FLAG", {.Repeat_Flag}},
	{"X_IS_SAME_OR_POSITIVE_X_SHORT_VECTOR", {.X_Is_Same_Or_Positive_X_Short_Vector}},
	{"Y_IS_SAME_OR_POSITIVE_Y_SHORT_VECTOR", {.Y_Is_Same_Or_Positive_Y_Short_Vector}},
	{"OVERLAP_SIMPLE", {.Overlap_Simple}},
	{"CUBIC", {.Cubic}},
}

@(private = "file")
Simple_Glyph_Flags_Members_Entry :: struct {
	name:  string,
	value: Simple_Glyph_Flags,
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
simple_glyph_flags_debug_format :: proc(b: ^strings.Builder, self: Simple_Glyph_Flags) {
	first := true
	for member in simple_glyph_flags_members {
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

composite_glyph_min_byte_range :: proc(self: ^Composite_Glyph) -> Range(int) {
	return {0, composite_glyph_component_data_byte_range(self).end}
}

composite_glyph_min_table_bytes :: proc(self: ^Composite_Glyph) -> []u8 {
	data, _ := font_data_slice(composite_glyph_offset_data(self), composite_glyph_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
composite_glyph_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Composite_Glyph {
	table_data := table_data_read(Composite_Glyph_Fixed_Header, data, COMPOSITE_GLYPH_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Composite_Glyph_Fixed_Header :: struct {
	number_of_contours: font_types.Big_Endian(i16),
	x_min:              font_types.Big_Endian(i16),
	y_min:              font_types.Big_Endian(i16),
	x_max:              font_types.Big_Endian(i16),
	y_max:              font_types.Big_Endian(i16),
}

#assert(size_of(Composite_Glyph_Fixed_Header) <= COMPOSITE_GLYPH_MIN_SIZE)
#assert(align_of(Composite_Glyph_Fixed_Header) == 1)

// [CompositeGlyph](https://docs.microsoft.com/en-us/typography/opentype/spec/glyf#glyph-headers)
Composite_Glyph :: struct {
	data: font_types.Table_Data(Composite_Glyph_Fixed_Header),
}

COMPOSITE_GLYPH_MIN_SIZE :: size_of(i16) + size_of(i16) + size_of(i16) + size_of(i16) + size_of(i16)

// The table's data, from whose start its offsets count.
composite_glyph_offset_data :: #force_inline proc(self: ^Composite_Glyph) -> Font_Data {
	return {self.data.data}
}

// If the number of contours is greater than or equal to zero,
// this is a simple glyph. If negative, this is a composite glyph
// — the value -1 should be used for composite glyphs.
composite_glyph_number_of_contours :: proc(self: ^Composite_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).number_of_contours)
}

// Minimum x for coordinate data.
composite_glyph_x_min :: proc(self: ^Composite_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_min)
}

// Minimum y for coordinate data.
composite_glyph_y_min :: proc(self: ^Composite_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_min)
}

// Maximum x for coordinate data.
composite_glyph_x_max :: proc(self: ^Composite_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_max)
}

// Maximum y for coordinate data.
composite_glyph_y_max :: proc(self: ^Composite_Glyph) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_max)
}

// component flag
// glyph index of component
composite_glyph_component_data :: proc(self: ^Composite_Glyph) -> []u8 {
	range := composite_glyph_component_data_byte_range(self)
	return font_data_read_array(composite_glyph_offset_data(self), u8, range) or_else nil
}

composite_glyph_number_of_contours_byte_range :: proc(self: ^Composite_Glyph) -> Range(int) {
	return {0, size_of(i16)}
}

composite_glyph_x_min_byte_range :: proc(self: ^Composite_Glyph) -> Range(int) {
	start := composite_glyph_number_of_contours_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

composite_glyph_y_min_byte_range :: proc(self: ^Composite_Glyph) -> Range(int) {
	start := composite_glyph_x_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

composite_glyph_x_max_byte_range :: proc(self: ^Composite_Glyph) -> Range(int) {
	start := composite_glyph_y_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

composite_glyph_y_max_byte_range :: proc(self: ^Composite_Glyph) -> Range(int) {
	start := composite_glyph_x_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

composite_glyph_component_data_byte_range :: proc(self: ^Composite_Glyph) -> Range(int) {
	start := composite_glyph_y_max_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(composite_glyph_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(COMPOSITE_GLYPH_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A flag of `Composite_Glyph_Flags`, at its bit position.
Composite_Glyph_Flag :: enum u16 {
	// Bit 0: If this is set, the arguments are 16-bit (uint16 or
	// int16); otherwise, they are bytes (uint8 or int8).
	Arg_1_And_2_Are_Words     = 0,
	// Bit 1: If this is set, the arguments are signed xy values,
	// otherwise, they are unsigned point numbers.
	Args_Are_Xy_Values        = 1,
	// Bit 2: If set and ARGS_ARE_XY_VALUES is also set, the xy values
	// are rounded to the nearest grid line. Ignored if
	// ARGS_ARE_XY_VALUES is not set.
	Round_Xy_To_Grid          = 2,
	// Bit 3: This indicates that there is a simple scale for the
	// component. Otherwise, scale = 1.0.
	We_Have_A_Scale           = 3,
	// Bit 5: Indicates at least one more glyph after this one.
	More_Components           = 5,
	// Bit 6: The x direction will use a different scale from the y
	// direction.
	We_Have_An_X_And_Y_Scale  = 6,
	// Bit 7: There is a 2 by 2 transformation that will be used to
	// scale the component.
	We_Have_A_Two_By_Two      = 7,
	// Bit 8: Following the last component are instructions for the
	// composite character.
	We_Have_Instructions      = 8,
	// Bit 9: If set, this forces the aw and lsb (and rsb) for the
	// composite to be equal to those from this component glyph. This
	// works for hinted and unhinted glyphs.
	Use_My_Metrics            = 9,
	// Bit 10: If set, the components of the compound glyph overlap.
	// Use of this flag is not required in OpenType — that is, it is
	// valid to have components overlap without having this flag set.
	// It may affect behaviors in some platforms, however. (See
	// Apple’s specification for details regarding behavior in Apple
	// platforms.) When used, it must be set on the flag word for the
	// first component. See additional remarks, above, for the similar
	// OVERLAP_SIMPLE flag used in simple-glyph descriptions.
	Overlap_Compound          = 10,
	// Bit 11: The composite is designed to have the component offset
	// scaled. Ignored if ARGS_ARE_XY_VALUES is not set.
	Scaled_Component_Offset   = 11,
	// Bit 12: The composite is designed not to have the component
	// offset scaled. Ignored if ARGS_ARE_XY_VALUES is not set.
	Unscaled_Component_Offset = 12,
	// Bit 13: The component glyph identifier uses 24-bit encoding in GLYF
	// (ISO/IEC 14496-22:2026, 5.2.8).
	Gid_Is_24_Bit             = 13,
}

// Flags used in `Composite_Glyph`.
Composite_Glyph_Flags :: bit_set[Composite_Glyph_Flag;u16]

// The set containing all flags.
COMPOSITE_GLYPH_FLAGS_ALL :: Composite_Glyph_Flags {
	.Arg_1_And_2_Are_Words,
	.Args_Are_Xy_Values,
	.Round_Xy_To_Grid,
	.We_Have_A_Scale,
	.More_Components,
	.We_Have_An_X_And_Y_Scale,
	.We_Have_A_Two_By_Two,
	.We_Have_Instructions,
	.Use_My_Metrics,
	.Overlap_Compound,
	.Scaled_Component_Offset,
	.Unscaled_Component_Offset,
	.Gid_Is_24_Bit,
}

// Convert from underlying bit representation, unless that
// representation contains bits that do not correspond to a flag.
composite_glyph_flags_from_bits :: #force_inline proc "contextless" (
	bits_: u16,
) -> (
	flags: Composite_Glyph_Flags,
	ok: bool,
) {
	if (bits_ & ~transmute(u16)COMPOSITE_GLYPH_FLAGS_ALL) == 0 {
		return transmute(Composite_Glyph_Flags)bits_, true
	}
	return {}, false
}

// The defined flags of `bits_`; its other bits are dropped.
composite_glyph_flags_from_bits_truncate :: #force_inline proc "contextless" (bits_: u16) -> Composite_Glyph_Flags {
	return transmute(Composite_Glyph_Flags)(bits_ & transmute(u16)COMPOSITE_GLYPH_FLAGS_ALL)
}

@(private = "file", rodata)
composite_glyph_flags_members := [?]Composite_Glyph_Flags_Members_Entry {
	{"ARG_1_AND_2_ARE_WORDS", {.Arg_1_And_2_Are_Words}},
	{"ARGS_ARE_XY_VALUES", {.Args_Are_Xy_Values}},
	{"ROUND_XY_TO_GRID", {.Round_Xy_To_Grid}},
	{"WE_HAVE_A_SCALE", {.We_Have_A_Scale}},
	{"MORE_COMPONENTS", {.More_Components}},
	{"WE_HAVE_AN_X_AND_Y_SCALE", {.We_Have_An_X_And_Y_Scale}},
	{"WE_HAVE_A_TWO_BY_TWO", {.We_Have_A_Two_By_Two}},
	{"WE_HAVE_INSTRUCTIONS", {.We_Have_Instructions}},
	{"USE_MY_METRICS", {.Use_My_Metrics}},
	{"OVERLAP_COMPOUND", {.Overlap_Compound}},
	{"SCALED_COMPONENT_OFFSET", {.Scaled_Component_Offset}},
	{"UNSCALED_COMPONENT_OFFSET", {.Unscaled_Component_Offset}},
	{"GID_IS_24_BIT", {.Gid_Is_24_Bit}},
}

@(private = "file")
Composite_Glyph_Flags_Members_Entry :: struct {
	name:  string,
	value: Composite_Glyph_Flags,
}

// Writes the names of the flags in `self`, joined by ` | `, or `(empty)`.
composite_glyph_flags_debug_format :: proc(b: ^strings.Builder, self: Composite_Glyph_Flags) {
	first := true
	for member in composite_glyph_flags_members {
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

// Simple or composite glyph.
Glyph :: union #no_nil {
	Simple_Glyph,
	Composite_Glyph,
}

// The data of the table that `self` holds, from whose start its offsets count.
glyph_offset_data :: proc(self: ^Glyph) -> Font_Data {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_offset_data(&item)
	case Composite_Glyph:
		return composite_glyph_offset_data(&item)
	}
	return {}
}

// If the number of contours is greater than or equal to zero,
// this is a simple glyph. If negative, this is a composite glyph
// — the value -1 should be used for composite glyphs.
glyph_number_of_contours :: proc(self: ^Glyph) -> i16 {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_number_of_contours(&item)
	case Composite_Glyph:
		return composite_glyph_number_of_contours(&item)
	}
	return 0
}

// Minimum x for coordinate data.
glyph_x_min :: proc(self: ^Glyph) -> i16 {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_x_min(&item)
	case Composite_Glyph:
		return composite_glyph_x_min(&item)
	}
	return 0
}

// Minimum y for coordinate data.
glyph_y_min :: proc(self: ^Glyph) -> i16 {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_y_min(&item)
	case Composite_Glyph:
		return composite_glyph_y_min(&item)
	}
	return 0
}

// Maximum x for coordinate data.
glyph_x_max :: proc(self: ^Glyph) -> i16 {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_x_max(&item)
	case Composite_Glyph:
		return composite_glyph_x_max(&item)
	}
	return 0
}

// Maximum y for coordinate data.
glyph_y_max :: proc(self: ^Glyph) -> i16 {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_y_max(&item)
	case Composite_Glyph:
		return composite_glyph_y_max(&item)
	}
	return 0
}

// impl(FontRead)
glyph_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Glyph {
	number_of_contours := font_data_read_at(data, i16, 0) or_return
	if number_of_contours >= 0 {
		return font_read_read(Simple_Glyph, data) or_return, nil
	}
	return font_read_read(Composite_Glyph, data) or_return, nil
}

glyph_min_byte_range :: proc(self: ^Glyph) -> Range(int) {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_min_byte_range(&item)
	case Composite_Glyph:
		return composite_glyph_min_byte_range(&item)
	}
	return {}
}

glyph_min_table_bytes :: proc(self: ^Glyph) -> []u8 {
	switch &item in self {
	case Simple_Glyph:
		return simple_glyph_min_table_bytes(&item)
	case Composite_Glyph:
		return composite_glyph_min_table_bytes(&item)
	}
	return nil
}
