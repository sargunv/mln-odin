package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

// impl(FontRead)
ot_kern_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ot_Kern {
	table_data := table_data_read(Ot_Kern_Fixed_Header, data, OT_KERN_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ot_Kern_Fixed_Header :: struct {
	version:  font_types.Big_Endian(u16),
	n_tables: font_types.Big_Endian(u16),
}

#assert(size_of(Ot_Kern_Fixed_Header) <= OT_KERN_MIN_SIZE)
#assert(align_of(Ot_Kern_Fixed_Header) == 1)

// The OpenType [kerning](https://learn.microsoft.com/en-us/typography/opentype/spec/kern) table.
Ot_Kern :: struct {
	data: font_types.Table_Data(Ot_Kern_Fixed_Header),
}

OT_KERN_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
ot_kern_offset_data :: #force_inline proc(self: ^Ot_Kern) -> Font_Data {
	return {self.data.data}
}

// Table version number—set to 0.
ot_kern_version :: proc(self: ^Ot_Kern) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of subtables in the kerning table.
ot_kern_n_tables :: proc(self: ^Ot_Kern) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_tables)
}

// Data for subtables, immediately following the header.
ot_kern_subtable_data :: proc(self: ^Ot_Kern) -> []u8 {
	range := ot_kern_subtable_data_byte_range(self)
	return font_data_read_array(ot_kern_offset_data(self), u8, range) or_else nil
}

ot_kern_version_byte_range :: proc(self: ^Ot_Kern) -> Range(int) {
	return {0, size_of(u16)}
}

ot_kern_n_tables_byte_range :: proc(self: ^Ot_Kern) -> Range(int) {
	start := ot_kern_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

ot_kern_subtable_data_byte_range :: proc(self: ^Ot_Kern) -> Range(int) {
	start := ot_kern_n_tables_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(ot_kern_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(OT_KERN_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
aat_kern_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Aat_Kern {
	table_data := table_data_read(Aat_Kern_Fixed_Header, data, AAT_KERN_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Aat_Kern_Fixed_Header :: struct {
	version:  font_types.Big_Endian(font_types.Major_Minor),
	n_tables: font_types.Big_Endian(u32),
}

#assert(size_of(Aat_Kern_Fixed_Header) <= AAT_KERN_MIN_SIZE)
#assert(align_of(Aat_Kern_Fixed_Header) == 1)

// The Apple Advanced Typography [kerning](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6kern.html) table.
Aat_Kern :: struct {
	data: font_types.Table_Data(Aat_Kern_Fixed_Header),
}

AAT_KERN_MIN_SIZE :: size_of(font_types.Major_Minor) + size_of(u32)

// The table's data, from whose start its offsets count.
aat_kern_offset_data :: #force_inline proc(self: ^Aat_Kern) -> Font_Data {
	return {self.data.data}
}

// The version number of the kerning table (0x00010000 for the current version).
aat_kern_version :: proc(self: ^Aat_Kern) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The number of subtables included in the kerning table.
aat_kern_n_tables :: proc(self: ^Aat_Kern) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_tables)
}

// Data for subtables, immediately following the header.
aat_kern_subtable_data :: proc(self: ^Aat_Kern) -> []u8 {
	range := aat_kern_subtable_data_byte_range(self)
	return font_data_read_array(aat_kern_offset_data(self), u8, range) or_else nil
}

aat_kern_version_byte_range :: proc(self: ^Aat_Kern) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

aat_kern_n_tables_byte_range :: proc(self: ^Aat_Kern) -> Range(int) {
	start := aat_kern_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

aat_kern_subtable_data_byte_range :: proc(self: ^Aat_Kern) -> Range(int) {
	start := aat_kern_n_tables_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(aat_kern_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(AAT_KERN_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
ot_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ot_Subtable {
	table_data := table_data_read(Ot_Subtable_Fixed_Header, data, OT_SUBTABLE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Ot_Subtable_Fixed_Header :: struct {
	version:  font_types.Big_Endian(u16),
	length:   font_types.Big_Endian(u16),
	coverage: font_types.Big_Endian(u16),
}

#assert(size_of(Ot_Subtable_Fixed_Header) <= OT_SUBTABLE_MIN_SIZE)
#assert(align_of(Ot_Subtable_Fixed_Header) == 1)

// A subtable in an OT `kern` table.
Ot_Subtable :: struct {
	data: font_types.Table_Data(Ot_Subtable_Fixed_Header),
}

OT_SUBTABLE_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
ot_subtable_offset_data :: #force_inline proc(self: ^Ot_Subtable) -> Font_Data {
	return {self.data.data}
}

// Kern subtable version number-- set to 0.
ot_subtable_version :: proc(self: ^Ot_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// The length of this subtable in bytes, including this header.
ot_subtable_length :: proc(self: ^Ot_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).length)
}

// Circumstances under which this table is used.
ot_subtable_coverage :: proc(self: ^Ot_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage)
}

// Subtable specific data.
ot_subtable_data :: proc(self: ^Ot_Subtable) -> []u8 {
	range := ot_subtable_data_byte_range(self)
	return font_data_read_array(ot_subtable_offset_data(self), u8, range) or_else nil
}

ot_subtable_version_byte_range :: proc(self: ^Ot_Subtable) -> Range(int) {
	return {0, size_of(u16)}
}

ot_subtable_length_byte_range :: proc(self: ^Ot_Subtable) -> Range(int) {
	start := ot_subtable_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

ot_subtable_coverage_byte_range :: proc(self: ^Ot_Subtable) -> Range(int) {
	start := ot_subtable_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

ot_subtable_data_byte_range :: proc(self: ^Ot_Subtable) -> Range(int) {
	start := ot_subtable_coverage_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(ot_subtable_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(OT_SUBTABLE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
aat_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Aat_Subtable {
	table_data := table_data_read(Aat_Subtable_Fixed_Header, data, AAT_SUBTABLE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Aat_Subtable_Fixed_Header :: struct {
	length:      font_types.Big_Endian(u32),
	coverage:    font_types.Big_Endian(u16),
	tuple_index: font_types.Big_Endian(u16),
}

#assert(size_of(Aat_Subtable_Fixed_Header) <= AAT_SUBTABLE_MIN_SIZE)
#assert(align_of(Aat_Subtable_Fixed_Header) == 1)

// A subtable in an AAT `kern` table.
Aat_Subtable :: struct {
	data: font_types.Table_Data(Aat_Subtable_Fixed_Header),
}

AAT_SUBTABLE_MIN_SIZE :: size_of(u32) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
aat_subtable_offset_data :: #force_inline proc(self: ^Aat_Subtable) -> Font_Data {
	return {self.data.data}
}

// The length of this subtable in bytes, including this header.
aat_subtable_length :: proc(self: ^Aat_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).length)
}

// Circumstances under which this table is used.
aat_subtable_coverage :: proc(self: ^Aat_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage)
}

// The tuple index (used for variations fonts). This value specifies which tuple this subtable covers.
aat_subtable_tuple_index :: proc(self: ^Aat_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).tuple_index)
}

// Subtable specific data.
aat_subtable_data :: proc(self: ^Aat_Subtable) -> []u8 {
	range := aat_subtable_data_byte_range(self)
	return font_data_read_array(aat_subtable_offset_data(self), u8, range) or_else nil
}

aat_subtable_length_byte_range :: proc(self: ^Aat_Subtable) -> Range(int) {
	return {0, size_of(u32)}
}

aat_subtable_coverage_byte_range :: proc(self: ^Aat_Subtable) -> Range(int) {
	start := aat_subtable_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

aat_subtable_tuple_index_byte_range :: proc(self: ^Aat_Subtable) -> Range(int) {
	start := aat_subtable_coverage_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

aat_subtable_data_byte_range :: proc(self: ^Aat_Subtable) -> Range(int) {
	start := aat_subtable_tuple_index_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(aat_subtable_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(AAT_SUBTABLE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
kern_subtable0_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Kern_Subtable0 {
	table_data := table_data_read(Kern_Subtable0_Fixed_Header, data, KERN_SUBTABLE0_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Kern_Subtable0_Fixed_Header :: struct {
	n_pairs:        font_types.Big_Endian(u16),
	search_range:   font_types.Big_Endian(u16),
	entry_selector: font_types.Big_Endian(u16),
	range_shift:    font_types.Big_Endian(u16),
}

#assert(size_of(Kern_Subtable0_Fixed_Header) <= KERN_SUBTABLE0_MIN_SIZE)
#assert(align_of(Kern_Subtable0_Fixed_Header) == 1)

// The type 0 `kern` subtable.
Kern_Subtable0 :: struct {
	data: font_types.Table_Data(Kern_Subtable0_Fixed_Header),
}

KERN_SUBTABLE0_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
kern_subtable0_offset_data :: #force_inline proc(self: ^Kern_Subtable0) -> Font_Data {
	return {self.data.data}
}

// The number of kerning pairs in this subtable.
kern_subtable0_n_pairs :: proc(self: ^Kern_Subtable0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_pairs)
}

// The largest power of two less than or equal to the value of nPairs, multiplied by the size in bytes of an entry in the subtable.
kern_subtable0_search_range :: proc(self: ^Kern_Subtable0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).search_range)
}

// This is calculated as log2 of the largest power of two less than or equal to the value of nPairs. This value indicates how many iterations of the search loop have to be made. For example, in a list of eight items, there would be three iterations of the loop.
kern_subtable0_entry_selector :: proc(self: ^Kern_Subtable0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_selector)
}

// The value of nPairs minus the largest power of two less than or equal to nPairs. This is multiplied by the size in bytes of an entry in the table.
kern_subtable0_range_shift :: proc(self: ^Kern_Subtable0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_shift)
}

// Kerning records.
kern_subtable0_pairs :: proc(self: ^Kern_Subtable0) -> []Subtable0_Pair {
	range := kern_subtable0_pairs_byte_range(self)
	return font_data_read_array(kern_subtable0_offset_data(self), Subtable0_Pair, range) or_else nil
}

kern_subtable0_n_pairs_byte_range :: proc(self: ^Kern_Subtable0) -> Range(int) {
	return {0, size_of(u16)}
}

kern_subtable0_search_range_byte_range :: proc(self: ^Kern_Subtable0) -> Range(int) {
	start := kern_subtable0_n_pairs_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

kern_subtable0_entry_selector_byte_range :: proc(self: ^Kern_Subtable0) -> Range(int) {
	start := kern_subtable0_search_range_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

kern_subtable0_range_shift_byte_range :: proc(self: ^Kern_Subtable0) -> Range(int) {
	start := kern_subtable0_entry_selector_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

kern_subtable0_pairs_byte_range :: proc(self: ^Kern_Subtable0) -> Range(int) {
	n_pairs := kern_subtable0_n_pairs(self)
	start := kern_subtable0_range_shift_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_pairs), size_of(Subtable0_Pair)))
	return {start, end}
}

#assert(KERN_SUBTABLE0_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
subtable2_class_table_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Subtable2_Class_Table {
	table_data := table_data_read(Subtable2_Class_Table_Fixed_Header, data, SUBTABLE2_CLASS_TABLE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Subtable2_Class_Table_Fixed_Header :: struct {
	first_glyph: font_types.Big_Endian(font_types.Glyph_Id16),
	n_glyphs:    font_types.Big_Endian(u16),
}

#assert(size_of(Subtable2_Class_Table_Fixed_Header) <= SUBTABLE2_CLASS_TABLE_MIN_SIZE)
#assert(align_of(Subtable2_Class_Table_Fixed_Header) == 1)

// Class table for the type 2 `kern` subtable.
Subtable2_Class_Table :: struct {
	data: font_types.Table_Data(Subtable2_Class_Table_Fixed_Header),
}

SUBTABLE2_CLASS_TABLE_MIN_SIZE :: size_of(font_types.Glyph_Id16) + size_of(u16)

// The table's data, from whose start its offsets count.
subtable2_class_table_offset_data :: #force_inline proc(self: ^Subtable2_Class_Table) -> Font_Data {
	return {self.data.data}
}

// First glyph in class range.
subtable2_class_table_first_glyph :: proc(self: ^Subtable2_Class_Table) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).first_glyph)
}

// Number of glyph in class range.
subtable2_class_table_n_glyphs :: proc(self: ^Subtable2_Class_Table) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_glyphs)
}

// The offsets array for all of the glyphs in the range.
subtable2_class_table_offsets :: proc(self: ^Subtable2_Class_Table) -> []font_types.Big_Endian(u16) {
	range := subtable2_class_table_offsets_byte_range(self)
	return font_data_read_array(subtable2_class_table_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

subtable2_class_table_first_glyph_byte_range :: proc(self: ^Subtable2_Class_Table) -> Range(int) {
	return {0, size_of(font_types.Glyph_Id16)}
}

subtable2_class_table_n_glyphs_byte_range :: proc(self: ^Subtable2_Class_Table) -> Range(int) {
	start := subtable2_class_table_first_glyph_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

subtable2_class_table_offsets_byte_range :: proc(self: ^Subtable2_Class_Table) -> Range(int) {
	n_glyphs := subtable2_class_table_n_glyphs(self)
	start := subtable2_class_table_n_glyphs_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_glyphs), size_of(u16)))
	return {start, end}
}

#assert(SUBTABLE2_CLASS_TABLE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
subtable3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Subtable3 {
	table_data := table_data_read(Subtable3_Fixed_Header, data, SUBTABLE3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Subtable3_Fixed_Header :: struct {
	glyph_count:       font_types.Big_Endian(u16),
	kern_value_count:  u8,
	left_class_count:  u8,
	right_class_count: u8,
	flags:             u8,
}

#assert(size_of(Subtable3_Fixed_Header) <= SUBTABLE3_MIN_SIZE)
#assert(align_of(Subtable3_Fixed_Header) == 1)

// The type 3 'kern' subtable.
Subtable3 :: struct {
	data: font_types.Table_Data(Subtable3_Fixed_Header),
}

SUBTABLE3_MIN_SIZE :: size_of(u16) + size_of(u8) + size_of(u8) + size_of(u8) + size_of(u8)

// The table's data, from whose start its offsets count.
subtable3_offset_data :: #force_inline proc(self: ^Subtable3) -> Font_Data {
	return {self.data.data}
}

// The number of glyphs in this font.
subtable3_glyph_count :: proc(self: ^Subtable3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// The number of kerning values.
subtable3_kern_value_count :: proc(self: ^Subtable3) -> u8 {
	return font_types.table_data_header(self.data).kern_value_count
}

// The number of left-hand classes.
subtable3_left_class_count :: proc(self: ^Subtable3) -> u8 {
	return font_types.table_data_header(self.data).left_class_count
}

// The number of right-hand classes.
subtable3_right_class_count :: proc(self: ^Subtable3) -> u8 {
	return font_types.table_data_header(self.data).right_class_count
}

// Set to zero (reserved for future use).
subtable3_flags :: proc(self: ^Subtable3) -> u8 {
	return font_types.table_data_header(self.data).flags
}

// The kerning values.
subtable3_kern_value :: proc(self: ^Subtable3) -> []font_types.Big_Endian(i16) {
	range := subtable3_kern_value_byte_range(self)
	return font_data_read_array(subtable3_offset_data(self), font_types.Big_Endian(i16), range) or_else nil
}

// The left-hand classes.
subtable3_left_class :: proc(self: ^Subtable3) -> []u8 {
	range := subtable3_left_class_byte_range(self)
	return font_data_read_array(subtable3_offset_data(self), u8, range) or_else nil
}

// The right-hand classes.
subtable3_right_class :: proc(self: ^Subtable3) -> []u8 {
	range := subtable3_right_class_byte_range(self)
	return font_data_read_array(subtable3_offset_data(self), u8, range) or_else nil
}

// The indices into the kernValue array.
subtable3_kern_index :: proc(self: ^Subtable3) -> []u8 {
	range := subtable3_kern_index_byte_range(self)
	return font_data_read_array(subtable3_offset_data(self), u8, range) or_else nil
}

subtable3_glyph_count_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	return {0, size_of(u16)}
}

subtable3_kern_value_count_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	start := subtable3_glyph_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

subtable3_left_class_count_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	start := subtable3_kern_value_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

subtable3_right_class_count_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	start := subtable3_left_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

subtable3_flags_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	start := subtable3_right_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

subtable3_kern_value_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	kern_value_count := subtable3_kern_value_count(self)
	start := subtable3_flags_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(kern_value_count), size_of(i16)))
	return {start, end}
}

subtable3_left_class_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	glyph_count := subtable3_glyph_count(self)
	start := subtable3_kern_value_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(glyph_count), size_of(u8)))
	return {start, end}
}

subtable3_right_class_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	glyph_count := subtable3_glyph_count(self)
	start := subtable3_left_class_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(glyph_count), size_of(u8)))
	return {start, end}
}

subtable3_kern_index_byte_range :: proc(self: ^Subtable3) -> Range(int) {
	left_class_count := subtable3_left_class_count(self)
	right_class_count := subtable3_right_class_count(self)
	start := subtable3_right_class_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_add_multiply(left_class_count, 0, right_class_count), size_of(u8)),
	)
	return {start, end}
}

#assert(SUBTABLE3_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
