package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

maxp_min_byte_range :: proc(self: ^Maxp) -> Range(int) {
	return {0, maxp_num_glyphs_byte_range(self).end}
}

// `maxp`
MAXP_TAG :: font_types.Tag{'m', 'a', 'x', 'p'}

// impl(TopLevelTable)
maxp_tag :: proc($T: typeid) -> font_types.Tag where T == Maxp {
	return MAXP_TAG
}

// impl(FontRead)
maxp_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Maxp {
	table_data := table_data_read(Maxp_Fixed_Header, data, MAXP_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Maxp_Fixed_Header :: struct {
	version:    font_types.Big_Endian(font_types.Version16_Dot16),
	num_glyphs: font_types.Big_Endian(u16),
}

#assert(size_of(Maxp_Fixed_Header) <= MAXP_MIN_SIZE)
#assert(align_of(Maxp_Fixed_Header) == 1)

// [`maxp`](https://docs.microsoft.com/en-us/typography/opentype/spec/maxp)
Maxp :: struct {
	data: font_types.Table_Data(Maxp_Fixed_Header),
}

MAXP_MIN_SIZE :: size_of(font_types.Version16_Dot16) + size_of(u16)

// The table's data, from whose start its offsets count.
maxp_offset_data :: #force_inline proc(self: ^Maxp) -> Font_Data {
	return {self.data.data}
}

// The version: 0x00005000 for version 0.5, 0x00010000 for version 1.0.
maxp_version :: proc(self: ^Maxp) -> font_types.Version16_Dot16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The number of glyphs in the font.
maxp_num_glyphs :: proc(self: ^Maxp) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_glyphs)
}

// Maximum points in a non-composite glyph.
maxp_max_points :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_points_byte_range(self))
}

// Maximum contours in a non-composite glyph.
maxp_max_contours :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_contours_byte_range(self))
}

// Maximum points in a composite glyph.
maxp_max_composite_points :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_composite_points_byte_range(self))
}

// Maximum contours in a composite glyph.
maxp_max_composite_contours :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_composite_contours_byte_range(self))
}

// 1 if instructions do not use the twilight zone (Z0), or 2 if
// instructions do use Z0; should be set to 2 in most cases.
maxp_max_zones :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_zones_byte_range(self))
}

// Maximum points used in Z0.
maxp_max_twilight_points :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_twilight_points_byte_range(self))
}

// Number of Storage Area locations.
maxp_max_storage :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_storage_byte_range(self))
}

// Number of FDEFs, equal to the highest function number + 1.
maxp_max_function_defs :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_function_defs_byte_range(self))
}

// Number of IDEFs.
maxp_max_instruction_defs :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_instruction_defs_byte_range(self))
}

// Maximum stack depth across Font Program ('fpgm' table), CVT
// Program ('prep' table) and all glyph instructions (in the
// 'glyf' table).
maxp_max_stack_elements :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_stack_elements_byte_range(self))
}

// Maximum byte count for glyph instructions.
maxp_max_size_of_instructions :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_size_of_instructions_byte_range(self))
}

// Maximum number of components referenced at “top level” for
// any composite glyph.
maxp_max_component_elements :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_component_elements_byte_range(self))
}

// Maximum levels of recursion; 1 for simple components.
maxp_max_component_depth :: proc(self: ^Maxp) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_offset_data(self), u16, maxp_max_component_depth_byte_range(self))
}

maxp_version_byte_range :: proc(self: ^Maxp) -> Range(int) {
	return {0, size_of(font_types.Version16_Dot16)}
}

maxp_num_glyphs_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

maxp_max_points_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_num_glyphs_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_contours_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_points_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_composite_points_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_contours_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_composite_contours_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_composite_points_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_zones_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_composite_contours_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_twilight_points_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_zones_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_storage_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_twilight_points_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_function_defs_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_storage_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_instruction_defs_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_function_defs_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_stack_elements_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_instruction_defs_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_size_of_instructions_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_stack_elements_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_component_elements_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_size_of_instructions_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

maxp_max_component_depth_byte_range :: proc(self: ^Maxp) -> Range(int) {
	start := maxp_max_component_elements_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_version(self), 1, 0) else start
	return {start, end}
}

#assert(MAXP_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

maxp_extended_min_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	return {0, maxp_extended_num_glyphs_byte_range(self).end}
}

// `MAXP`
MAXP_EXTENDED_TAG :: font_types.Tag{'M', 'A', 'X', 'P'}

// impl(TopLevelTable)
maxp_extended_tag :: proc($T: typeid) -> font_types.Tag where T == Maxp_Extended {
	return MAXP_EXTENDED_TAG
}

// impl(FontRead)
maxp_extended_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Maxp_Extended {
	table_data := table_data_read(Maxp_Extended_Fixed_Header, data, MAXP_EXTENDED_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Maxp_Extended_Fixed_Header :: struct {
	version:    font_types.Big_Endian(font_types.Version16_Dot16),
	num_glyphs: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Maxp_Extended_Fixed_Header) <= MAXP_EXTENDED_MIN_SIZE)
#assert(align_of(Maxp_Extended_Fixed_Header) == 1)

// MAXP maximum profile table (ISO/IEC 14496-22:2026, 5.1.12).
Maxp_Extended :: struct {
	data: font_types.Table_Data(Maxp_Extended_Fixed_Header),
}

MAXP_EXTENDED_MIN_SIZE :: size_of(font_types.Version16_Dot16) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
maxp_extended_offset_data :: #force_inline proc(self: ^Maxp_Extended) -> Font_Data {
	return {self.data.data}
}

maxp_extended_version :: proc(self: ^Maxp_Extended) -> font_types.Version16_Dot16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The number of glyphs in the font.
maxp_extended_num_glyphs :: proc(self: ^Maxp_Extended) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_glyphs)
}

// Maximum points in a non-composite glyph.
maxp_extended_max_points :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_extended_offset_data(self), u16, maxp_extended_max_points_byte_range(self))
}

// Maximum contours in a non-composite glyph.
maxp_extended_max_contours :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_extended_offset_data(self), u16, maxp_extended_max_contours_byte_range(self))
}

// Maximum points in a composite glyph.
maxp_extended_max_composite_points :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_composite_points_byte_range(self),
	)
}

// Maximum contours in a composite glyph.
maxp_extended_max_composite_contours :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_composite_contours_byte_range(self),
	)
}

// Number of zones used by instructions.
maxp_extended_max_zones :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_extended_offset_data(self), u16, maxp_extended_max_zones_byte_range(self))
}

// Maximum points in the twilight zone.
maxp_extended_max_twilight_points :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_twilight_points_byte_range(self),
	)
}

// Number of storage locations.
maxp_extended_max_storage :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(maxp_extended_offset_data(self), u16, maxp_extended_max_storage_byte_range(self))
}

// Number of function definitions.
maxp_extended_max_function_defs :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_function_defs_byte_range(self),
	)
}

// Number of instruction definitions.
maxp_extended_max_instruction_defs :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_instruction_defs_byte_range(self),
	)
}

// Maximum interpreter stack depth.
maxp_extended_max_stack_elements :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_stack_elements_byte_range(self),
	)
}

// Maximum glyph instruction byte count.
maxp_extended_max_size_of_instructions :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_size_of_instructions_byte_range(self),
	)
}

// Maximum top-level component count.
maxp_extended_max_component_elements :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_component_elements_byte_range(self),
	)
}

// Maximum component recursion depth.
maxp_extended_max_component_depth :: proc(self: ^Maxp_Extended) -> (value: u16, ok: bool) {
	return font_data_read_optional(
		maxp_extended_offset_data(self),
		u16,
		maxp_extended_max_component_depth_byte_range(self),
	)
}

maxp_extended_version_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	return {0, size_of(font_types.Version16_Dot16)}
}

maxp_extended_num_glyphs_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

maxp_extended_max_points_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_num_glyphs_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_contours_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_points_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_composite_points_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_contours_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_composite_contours_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_composite_points_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_zones_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_composite_contours_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_twilight_points_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_zones_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_storage_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_twilight_points_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_function_defs_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_storage_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_instruction_defs_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_function_defs_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_stack_elements_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_instruction_defs_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_size_of_instructions_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_stack_elements_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_component_elements_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_size_of_instructions_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

maxp_extended_max_component_depth_byte_range :: proc(self: ^Maxp_Extended) -> Range(int) {
	start := maxp_extended_max_component_elements_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(u16)) if font_types.version16_dot16_compatible_tuple2(maxp_extended_version(self), 1, 0) else start
	return {start, end}
}

#assert(MAXP_EXTENDED_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
