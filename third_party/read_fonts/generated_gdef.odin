package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

gdef_min_byte_range :: proc(self: ^Gdef) -> Range(int) {
	return {0, gdef_mark_attach_class_def_offset_byte_range(self).end}
}

gdef_min_table_bytes :: proc(self: ^Gdef) -> []u8 {
	data, _ := font_data_slice(gdef_offset_data(self), gdef_min_byte_range(self))
	return data.bytes
}

GDEF_TAG :: font_types.Tag{'G', 'D', 'E', 'F'}

// impl(TopLevelTable)
gdef_tag :: proc($T: typeid) -> font_types.Tag where T == Gdef {
	return GDEF_TAG
}

// impl(FontRead)
gdef_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Gdef {
	table_data := table_data_read(Gdef_Fixed_Header, data, GDEF_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Gdef_Fixed_Header :: struct {
	version:                      font_types.Big_Endian(font_types.Major_Minor),
	glyph_class_def_offset:       font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	attach_list_offset:           font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	lig_caret_list_offset:        font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	mark_attach_class_def_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
}

#assert(size_of(Gdef_Fixed_Header) <= GDEF_MIN_SIZE)
#assert(align_of(Gdef_Fixed_Header) == 1)

// [GDEF](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#gdef-header) 1.0
Gdef :: struct {
	data: font_types.Table_Data(Gdef_Fixed_Header),
}

GDEF_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
gdef_offset_data :: #force_inline proc(self: ^Gdef) -> Font_Data {
	return {self.data.data}
}

// The major/minor version of the GDEF table
gdef_version :: proc(self: ^Gdef) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Offset to class definition table for glyph type, from beginning
// of GDEF header (may be NULL)
gdef_glyph_class_def_offset :: proc(self: ^Gdef) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_class_def_offset)
}

// Offset to attachment point list table, from beginning of GDEF
// header (may be NULL)
gdef_attach_list_offset :: proc(self: ^Gdef) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).attach_list_offset)
}

// Offset to ligature caret list table, from beginning of GDEF
// header (may be NULL)
gdef_lig_caret_list_offset :: proc(self: ^Gdef) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lig_caret_list_offset)
}

// Offset to class definition table for mark attachment type, from
// beginning of GDEF header (may be NULL)
gdef_mark_attach_class_def_offset :: proc(self: ^Gdef) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_attach_class_def_offset)
}

// Offset to the table of mark glyph set definitions, from
// beginning of GDEF header (may be NULL)
gdef_mark_glyph_sets_def_offset :: proc(self: ^Gdef) -> (offset: font_types.Nullable(font_types.Offset16), ok: bool) {
	return font_data_read_optional(
		gdef_offset_data(self),
		font_types.Nullable(font_types.Offset16),
		gdef_mark_glyph_sets_def_offset_byte_range(self),
	)
}

// Offset to the Item Variation Store table, from beginning of
// GDEF header (may be NULL)
gdef_item_var_store_offset :: proc(self: ^Gdef) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gdef_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gdef_item_var_store_offset_byte_range(self),
	)
}

// Attempt to resolve `gdef_item_var_store_offset`.
//
// `ok` is false when the offset is absent or null.
gdef_item_var_store :: proc(self: ^Gdef) -> (value: Item_Variation_Store, err: Read_Error, ok: bool) {
	data := gdef_offset_data(self)
	offset := gdef_item_var_store_offset(self) or_return
	return nullable_resolve(offset, Item_Variation_Store, data)
}

// 32-bit offset taking precedence over glyph_class_def_offset when nonzero.
gdef_glyph_class_def2_offset :: proc(self: ^Gdef) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gdef_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gdef_glyph_class_def2_offset_byte_range(self),
	)
}

// Attempt to resolve `gdef_glyph_class_def2_offset`.
//
// `ok` is false when the offset is absent or null.
gdef_glyph_class_def2 :: proc(self: ^Gdef) -> (value: Class_Def, err: Read_Error, ok: bool) {
	data := gdef_offset_data(self)
	offset := gdef_glyph_class_def2_offset(self) or_return
	return nullable_resolve(offset, Class_Def, data)
}

// 32-bit offset taking precedence over attach_list_offset when nonzero.
gdef_attach_list2_offset :: proc(self: ^Gdef) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gdef_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gdef_attach_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gdef_attach_list2_offset`.
//
// `ok` is false when the offset is absent or null.
gdef_attach_list2 :: proc(self: ^Gdef) -> (value: Attach_List, err: Read_Error, ok: bool) {
	data := gdef_offset_data(self)
	offset := gdef_attach_list2_offset(self) or_return
	return nullable_resolve(offset, Attach_List, data)
}

// 32-bit offset taking precedence over lig_caret_list_offset when nonzero.
gdef_lig_caret_list2_offset :: proc(self: ^Gdef) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gdef_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gdef_lig_caret_list2_offset_byte_range(self),
	)
}

// Attempt to resolve `gdef_lig_caret_list2_offset`.
//
// `ok` is false when the offset is absent or null.
gdef_lig_caret_list2 :: proc(self: ^Gdef) -> (value: Lig_Caret_List2, err: Read_Error, ok: bool) {
	data := gdef_offset_data(self)
	offset := gdef_lig_caret_list2_offset(self) or_return
	return nullable_resolve(offset, Lig_Caret_List2, data)
}

// 32-bit offset taking precedence over mark_attach_class_def_offset when nonzero.
gdef_mark_attach_class_def2_offset :: proc(
	self: ^Gdef,
) -> (
	offset: font_types.Nullable(font_types.Offset32),
	ok: bool,
) {
	return font_data_read_optional(
		gdef_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gdef_mark_attach_class_def2_offset_byte_range(self),
	)
}

// Attempt to resolve `gdef_mark_attach_class_def2_offset`.
//
// `ok` is false when the offset is absent or null.
gdef_mark_attach_class_def2 :: proc(self: ^Gdef) -> (value: Class_Def, err: Read_Error, ok: bool) {
	data := gdef_offset_data(self)
	offset := gdef_mark_attach_class_def2_offset(self) or_return
	return nullable_resolve(offset, Class_Def, data)
}

// 32-bit offset taking precedence over mark_glyph_sets_def_offset when nonzero.
gdef_mark_glyph_sets_def2_offset :: proc(self: ^Gdef) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		gdef_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		gdef_mark_glyph_sets_def2_offset_byte_range(self),
	)
}

// Attempt to resolve `gdef_mark_glyph_sets_def2_offset`.
//
// `ok` is false when the offset is absent or null.
gdef_mark_glyph_sets_def2 :: proc(self: ^Gdef) -> (value: Mark_Glyph_Sets, err: Read_Error, ok: bool) {
	data := gdef_offset_data(self)
	offset := gdef_mark_glyph_sets_def2_offset(self) or_return
	return nullable_resolve(offset, Mark_Glyph_Sets, data)
}

gdef_version_byte_range :: proc(self: ^Gdef) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

gdef_glyph_class_def_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gdef_attach_list_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_glyph_class_def_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gdef_lig_caret_list_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_attach_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gdef_mark_attach_class_def_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_lig_caret_list_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

gdef_mark_glyph_sets_def_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_mark_attach_class_def_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset16)) if font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 2) else start
	return {start, end}
}

gdef_item_var_store_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_mark_glyph_sets_def_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 3) else start
	return {start, end}
}

gdef_glyph_class_def2_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_item_var_store_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 4) else start
	return {start, end}
}

gdef_attach_list2_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_glyph_class_def2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 4) else start
	return {start, end}
}

gdef_lig_caret_list2_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_attach_list2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 4) else start
	return {start, end}
}

gdef_mark_attach_class_def2_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_lig_caret_list2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 4) else start
	return {start, end}
}

gdef_mark_glyph_sets_def2_offset_byte_range :: proc(self: ^Gdef) -> Range(int) {
	start := gdef_mark_attach_class_def2_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.major_minor_compatible_tuple2(gdef_version(self), 1, 4) else start
	return {start, end}
}

#assert(GDEF_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Used in the [Glyph Class Definition Table](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#glyph-class-definition-table)
// derive(Debug)
Glyph_Class_Def :: enum u16 {
	Base = 1,
	Ligature = 2,
	Mark = 3,
	Component = 4,
	// A value that the format doesn't define.
	Unknown,
}

// `.Unknown` for a value that the format doesn't define.
glyph_class_def_make :: proc "contextless" (raw: u16) -> Glyph_Class_Def {
	switch raw {
	case 1:
		return .Base
	case 2:
		return .Ligature
	case 3:
		return .Mark
	case 4:
		return .Component
	case:
		return .Unknown
	}
}

attach_list_min_byte_range :: proc(self: ^Attach_List) -> Range(int) {
	return {0, attach_list_attach_point_offsets_byte_range(self).end}
}

attach_list_min_table_bytes :: proc(self: ^Attach_List) -> []u8 {
	data, _ := font_data_slice(attach_list_offset_data(self), attach_list_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
attach_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Attach_List {
	table_data := table_data_read(Attach_List_Fixed_Header, data, ATTACH_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Attach_List_Fixed_Header :: struct {
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	glyph_count:     font_types.Big_Endian(u16),
}

#assert(size_of(Attach_List_Fixed_Header) <= ATTACH_LIST_MIN_SIZE)
#assert(align_of(Attach_List_Fixed_Header) == 1)

// [Attachment Point List Table](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#attachment-point-list-table)
Attach_List :: struct {
	data: font_types.Table_Data(Attach_List_Fixed_Header),
}

ATTACH_LIST_MIN_SIZE :: size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
attach_list_offset_data :: #force_inline proc(self: ^Attach_List) -> Font_Data {
	return {self.data.data}
}

// Offset to Coverage table - from beginning of AttachList table
attach_list_coverage_offset :: proc(self: ^Attach_List) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `attach_list_coverage_offset`.
attach_list_coverage :: proc(self: ^Attach_List) -> (value: Coverage_Table, err: Read_Error) {
	data := attach_list_offset_data(self)
	return offset_resolve(attach_list_coverage_offset(self), Coverage_Table, data)
}

// Number of glyphs with attachment points
attach_list_glyph_count :: proc(self: ^Attach_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// Array of offsets to AttachPoint tables-from beginning of
// AttachList table-in Coverage Index order
attach_list_attach_point_offsets :: proc(self: ^Attach_List) -> []font_types.Big_Endian(font_types.Offset16) {
	range := attach_list_attach_point_offsets_byte_range(self)
	data := attach_list_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `attach_list_attach_point_offsets`.
attach_list_attach_points :: proc(
	self: ^Attach_List,
) -> Array_Of_Offsets(Attach_Point, font_types.Offset16, struct {}) {
	data := attach_list_offset_data(self)
	offsets := attach_list_attach_point_offsets(self)
	return array_of_offsets_make(Attach_Point, offsets, data)
}

attach_list_coverage_offset_byte_range :: proc(self: ^Attach_List) -> Range(int) {
	return {0, size_of(font_types.Offset16)}
}

attach_list_glyph_count_byte_range :: proc(self: ^Attach_List) -> Range(int) {
	start := attach_list_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

attach_list_attach_point_offsets_byte_range :: proc(self: ^Attach_List) -> Range(int) {
	glyph_count := attach_list_glyph_count(self)
	start := attach_list_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(ATTACH_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

attach_point_min_byte_range :: proc(self: ^Attach_Point) -> Range(int) {
	return {0, attach_point_point_indices_byte_range(self).end}
}

// impl(FontRead)
attach_point_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Attach_Point {
	table_data := table_data_read(Attach_Point_Fixed_Header, data, ATTACH_POINT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Attach_Point_Fixed_Header :: struct {
	point_count: font_types.Big_Endian(u16),
}

#assert(size_of(Attach_Point_Fixed_Header) <= ATTACH_POINT_MIN_SIZE)
#assert(align_of(Attach_Point_Fixed_Header) == 1)

// Part of `Attach_List`.
Attach_Point :: struct {
	data: font_types.Table_Data(Attach_Point_Fixed_Header),
}

ATTACH_POINT_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
attach_point_offset_data :: #force_inline proc(self: ^Attach_Point) -> Font_Data {
	return {self.data.data}
}

// Number of attachment points on this glyph
attach_point_point_count :: proc(self: ^Attach_Point) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).point_count)
}

// Array of contour point indices -in increasing numerical order
attach_point_point_indices :: proc(self: ^Attach_Point) -> []font_types.Big_Endian(u16) {
	range := attach_point_point_indices_byte_range(self)
	return font_data_read_array(attach_point_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

attach_point_point_count_byte_range :: proc(self: ^Attach_Point) -> Range(int) {
	return {0, size_of(u16)}
}

attach_point_point_indices_byte_range :: proc(self: ^Attach_Point) -> Range(int) {
	point_count := attach_point_point_count(self)
	start := attach_point_point_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(point_count), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

#assert(ATTACH_POINT_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
lig_caret_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lig_Caret_List {
	table_data := table_data_read(Lig_Caret_List_Fixed_Header, data, LIG_CARET_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lig_Caret_List_Fixed_Header :: struct {
	coverage_offset: font_types.Big_Endian(font_types.Offset16),
	lig_glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Lig_Caret_List_Fixed_Header) <= LIG_CARET_LIST_MIN_SIZE)
#assert(align_of(Lig_Caret_List_Fixed_Header) == 1)

// [Ligature Caret List Table](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#ligature-caret-list-table)
Lig_Caret_List :: struct {
	data: font_types.Table_Data(Lig_Caret_List_Fixed_Header),
}

LIG_CARET_LIST_MIN_SIZE :: size_of(font_types.Offset16) + size_of(u16)

// The table's data, from whose start its offsets count.
lig_caret_list_offset_data :: #force_inline proc(self: ^Lig_Caret_List) -> Font_Data {
	return {self.data.data}
}

// Offset to Coverage table - from beginning of LigCaretList table
lig_caret_list_coverage_offset :: proc(self: ^Lig_Caret_List) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `lig_caret_list_coverage_offset`.
lig_caret_list_coverage :: proc(self: ^Lig_Caret_List) -> (value: Coverage_Table, err: Read_Error) {
	data := lig_caret_list_offset_data(self)
	return offset_resolve(lig_caret_list_coverage_offset(self), Coverage_Table, data)
}

// Number of ligature glyphs
lig_caret_list_lig_glyph_count :: proc(self: ^Lig_Caret_List) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lig_glyph_count)
}

// Array of offsets to LigGlyph tables, from beginning of
// LigCaretList table —in Coverage Index order
lig_caret_list_lig_glyph_offsets :: proc(self: ^Lig_Caret_List) -> []font_types.Big_Endian(font_types.Offset16) {
	range := lig_caret_list_lig_glyph_offsets_byte_range(self)
	data := lig_caret_list_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `lig_caret_list_lig_glyph_offsets`.
lig_caret_list_lig_glyphs :: proc(
	self: ^Lig_Caret_List,
) -> Array_Of_Offsets(Lig_Glyph, font_types.Offset16, struct {}) {
	data := lig_caret_list_offset_data(self)
	offsets := lig_caret_list_lig_glyph_offsets(self)
	return array_of_offsets_make(Lig_Glyph, offsets, data)
}

lig_caret_list_coverage_offset_byte_range :: proc(self: ^Lig_Caret_List) -> Range(int) {
	return {0, size_of(font_types.Offset16)}
}

lig_caret_list_lig_glyph_count_byte_range :: proc(self: ^Lig_Caret_List) -> Range(int) {
	start := lig_caret_list_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lig_caret_list_lig_glyph_offsets_byte_range :: proc(self: ^Lig_Caret_List) -> Range(int) {
	lig_glyph_count := lig_caret_list_lig_glyph_count(self)
	start := lig_caret_list_lig_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(lig_glyph_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(LIG_CARET_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

lig_glyph_min_byte_range :: proc(self: ^Lig_Glyph) -> Range(int) {
	return {0, lig_glyph_caret_value_offsets_byte_range(self).end}
}

// impl(FontRead)
lig_glyph_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lig_Glyph {
	table_data := table_data_read(Lig_Glyph_Fixed_Header, data, LIG_GLYPH_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lig_Glyph_Fixed_Header :: struct {
	caret_count: font_types.Big_Endian(u16),
}

#assert(size_of(Lig_Glyph_Fixed_Header) <= LIG_GLYPH_MIN_SIZE)
#assert(align_of(Lig_Glyph_Fixed_Header) == 1)

// [Ligature Glyph Table](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#ligature-glyph-table)
Lig_Glyph :: struct {
	data: font_types.Table_Data(Lig_Glyph_Fixed_Header),
}

LIG_GLYPH_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
lig_glyph_offset_data :: #force_inline proc(self: ^Lig_Glyph) -> Font_Data {
	return {self.data.data}
}

// Number of CaretValue tables for this ligature (components - 1)
lig_glyph_caret_count :: proc(self: ^Lig_Glyph) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_count)
}

// Array of offsets to CaretValue tables, from beginning of
// LigGlyph table — in increasing coordinate order
lig_glyph_caret_value_offsets :: proc(self: ^Lig_Glyph) -> []font_types.Big_Endian(font_types.Offset16) {
	range := lig_glyph_caret_value_offsets_byte_range(self)
	data := lig_glyph_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `lig_glyph_caret_value_offsets`.
lig_glyph_caret_values :: proc(self: ^Lig_Glyph) -> Array_Of_Offsets(Caret_Value, font_types.Offset16, struct {}) {
	data := lig_glyph_offset_data(self)
	offsets := lig_glyph_caret_value_offsets(self)
	return array_of_offsets_make(Caret_Value, offsets, data)
}

lig_glyph_caret_count_byte_range :: proc(self: ^Lig_Glyph) -> Range(int) {
	return {0, size_of(u16)}
}

lig_glyph_caret_value_offsets_byte_range :: proc(self: ^Lig_Glyph) -> Range(int) {
	caret_count := lig_glyph_caret_count(self)
	start := lig_glyph_caret_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(caret_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(LIG_GLYPH_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// [Caret Value Tables](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#caret-value-tables)
Caret_Value :: union #no_nil {
	Caret_Value_Format1,
	Caret_Value_Format2,
	Caret_Value_Format3,
}

// Format identifier: format = 1
caret_value_caret_value_format :: proc(self: ^Caret_Value) -> u16 {
	switch &item in self {
	case Caret_Value_Format1:
		return caret_value_format1_caret_value_format(&item)
	case Caret_Value_Format2:
		return caret_value_format2_caret_value_format(&item)
	case Caret_Value_Format3:
		return caret_value_format3_caret_value_format(&item)
	}
	return 0
}

// impl(FontRead)
caret_value_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Caret_Value {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case CARET_VALUE_FORMAT1_FORMAT:
		table := font_read_read(Caret_Value_Format1, data) or_return
		return table, nil
	case CARET_VALUE_FORMAT2_FORMAT:
		table := font_read_read(Caret_Value_Format2, data) or_return
		return table, nil
	case CARET_VALUE_FORMAT3_FORMAT:
		table := font_read_read(Caret_Value_Format3, data) or_return
		return table, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

caret_value_min_byte_range :: proc(self: ^Caret_Value) -> Range(int) {
	switch &item in self {
	case Caret_Value_Format1:
		return caret_value_format1_min_byte_range(&item)
	case Caret_Value_Format2:
		return caret_value_format2_min_byte_range(&item)
	case Caret_Value_Format3:
		return caret_value_format3_min_byte_range(&item)
	}
	return {}
}

caret_value_format1_min_byte_range :: proc(self: ^Caret_Value_Format1) -> Range(int) {
	return {0, caret_value_format1_coordinate_byte_range(self).end}
}

// impl(FontRead)
caret_value_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Caret_Value_Format1 {
	table_data := table_data_read(Caret_Value_Format1_Fixed_Header, data, CARET_VALUE_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Caret_Value_Format1_Fixed_Header :: struct {
	caret_value_format: font_types.Big_Endian(u16),
	coordinate:         font_types.Big_Endian(i16),
}

#assert(size_of(Caret_Value_Format1_Fixed_Header) <= CARET_VALUE_FORMAT1_MIN_SIZE)
#assert(align_of(Caret_Value_Format1_Fixed_Header) == 1)

// [CaretValue Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#caretvalue-format-1)
Caret_Value_Format1 :: struct {
	data: font_types.Table_Data(Caret_Value_Format1_Fixed_Header),
}

CARET_VALUE_FORMAT1_FORMAT :: u16(1)

CARET_VALUE_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(i16)

// Format identifier: format = 1
caret_value_format1_caret_value_format :: proc(self: ^Caret_Value_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_value_format)
}

// X or Y value, in design units
caret_value_format1_coordinate :: proc(self: ^Caret_Value_Format1) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coordinate)
}

caret_value_format1_caret_value_format_byte_range :: proc(self: ^Caret_Value_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

caret_value_format1_coordinate_byte_range :: proc(self: ^Caret_Value_Format1) -> Range(int) {
	start := caret_value_format1_caret_value_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

#assert(CARET_VALUE_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

caret_value_format2_min_byte_range :: proc(self: ^Caret_Value_Format2) -> Range(int) {
	return {0, caret_value_format2_caret_value_point_index_byte_range(self).end}
}

// impl(FontRead)
caret_value_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Caret_Value_Format2 {
	table_data := table_data_read(Caret_Value_Format2_Fixed_Header, data, CARET_VALUE_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Caret_Value_Format2_Fixed_Header :: struct {
	caret_value_format:      font_types.Big_Endian(u16),
	caret_value_point_index: font_types.Big_Endian(u16),
}

#assert(size_of(Caret_Value_Format2_Fixed_Header) <= CARET_VALUE_FORMAT2_MIN_SIZE)
#assert(align_of(Caret_Value_Format2_Fixed_Header) == 1)

// [CaretValue Format 2](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#caretvalue-format-2)
Caret_Value_Format2 :: struct {
	data: font_types.Table_Data(Caret_Value_Format2_Fixed_Header),
}

CARET_VALUE_FORMAT2_FORMAT :: u16(2)

CARET_VALUE_FORMAT2_MIN_SIZE :: size_of(u16) + size_of(u16)

// Format identifier: format = 2
caret_value_format2_caret_value_format :: proc(self: ^Caret_Value_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_value_format)
}

// Contour point index on glyph
caret_value_format2_caret_value_point_index :: proc(self: ^Caret_Value_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_value_point_index)
}

caret_value_format2_caret_value_format_byte_range :: proc(self: ^Caret_Value_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

caret_value_format2_caret_value_point_index_byte_range :: proc(self: ^Caret_Value_Format2) -> Range(int) {
	start := caret_value_format2_caret_value_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(CARET_VALUE_FORMAT2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

caret_value_format3_min_byte_range :: proc(self: ^Caret_Value_Format3) -> Range(int) {
	return {0, caret_value_format3_device_offset_byte_range(self).end}
}

// impl(FontRead)
caret_value_format3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Caret_Value_Format3 {
	table_data := table_data_read(Caret_Value_Format3_Fixed_Header, data, CARET_VALUE_FORMAT3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Caret_Value_Format3_Fixed_Header :: struct {
	caret_value_format: font_types.Big_Endian(u16),
	coordinate:         font_types.Big_Endian(i16),
	device_offset:      font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Caret_Value_Format3_Fixed_Header) <= CARET_VALUE_FORMAT3_MIN_SIZE)
#assert(align_of(Caret_Value_Format3_Fixed_Header) == 1)

// [CaretValue Format 3](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#caretvalue-format-3)
Caret_Value_Format3 :: struct {
	data: font_types.Table_Data(Caret_Value_Format3_Fixed_Header),
}

CARET_VALUE_FORMAT3_FORMAT :: u16(3)

CARET_VALUE_FORMAT3_MIN_SIZE :: size_of(u16) + size_of(i16) + size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
caret_value_format3_offset_data :: #force_inline proc(self: ^Caret_Value_Format3) -> Font_Data {
	return {self.data.data}
}

// Format identifier-format = 3
caret_value_format3_caret_value_format :: proc(self: ^Caret_Value_Format3) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).caret_value_format)
}

// X or Y value, in design units
caret_value_format3_coordinate :: proc(self: ^Caret_Value_Format3) -> i16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coordinate)
}

// Offset to Device table (non-variable font) / Variation Index
// table (variable font) for X or Y value-from beginning of
// CaretValue table
caret_value_format3_device_offset :: proc(self: ^Caret_Value_Format3) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).device_offset)
}

// Attempt to resolve `caret_value_format3_device_offset`.
caret_value_format3_device :: proc(self: ^Caret_Value_Format3) -> (value: Device_Or_Variation_Index, err: Read_Error) {
	data := caret_value_format3_offset_data(self)
	return offset_resolve(caret_value_format3_device_offset(self), Device_Or_Variation_Index, data)
}

caret_value_format3_caret_value_format_byte_range :: proc(self: ^Caret_Value_Format3) -> Range(int) {
	return {0, size_of(u16)}
}

caret_value_format3_coordinate_byte_range :: proc(self: ^Caret_Value_Format3) -> Range(int) {
	start := caret_value_format3_caret_value_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(i16))}
}

caret_value_format3_device_offset_byte_range :: proc(self: ^Caret_Value_Format3) -> Range(int) {
	start := caret_value_format3_coordinate_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

#assert(CARET_VALUE_FORMAT3_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

mark_glyph_sets_min_byte_range :: proc(self: ^Mark_Glyph_Sets) -> Range(int) {
	return {0, mark_glyph_sets_coverage_offsets_byte_range(self).end}
}

mark_glyph_sets_min_table_bytes :: proc(self: ^Mark_Glyph_Sets) -> []u8 {
	data, _ := font_data_slice(mark_glyph_sets_offset_data(self), mark_glyph_sets_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_glyph_sets_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Glyph_Sets {
	table_data := table_data_read(Mark_Glyph_Sets_Fixed_Header, data, MARK_GLYPH_SETS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Glyph_Sets_Fixed_Header :: struct {
	format:               font_types.Big_Endian(u16),
	mark_glyph_set_count: font_types.Big_Endian(u16),
}

#assert(size_of(Mark_Glyph_Sets_Fixed_Header) <= MARK_GLYPH_SETS_MIN_SIZE)
#assert(align_of(Mark_Glyph_Sets_Fixed_Header) == 1)

// [Mark Glyph Sets Table](https://docs.microsoft.com/en-us/typography/opentype/spec/gdef#mark-glyph-sets-table)
Mark_Glyph_Sets :: struct {
	data: font_types.Table_Data(Mark_Glyph_Sets_Fixed_Header),
}

MARK_GLYPH_SETS_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
mark_glyph_sets_offset_data :: #force_inline proc(self: ^Mark_Glyph_Sets) -> Font_Data {
	return {self.data.data}
}

// Format identifier == 1
mark_glyph_sets_format :: proc(self: ^Mark_Glyph_Sets) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Number of mark glyph sets defined
mark_glyph_sets_mark_glyph_set_count :: proc(self: ^Mark_Glyph_Sets) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_glyph_set_count)
}

// Array of offsets to mark glyph set coverage tables, from the
// start of the MarkGlyphSets table.
mark_glyph_sets_coverage_offsets :: proc(self: ^Mark_Glyph_Sets) -> []font_types.Big_Endian(font_types.Offset32) {
	range := mark_glyph_sets_coverage_offsets_byte_range(self)
	data := mark_glyph_sets_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `mark_glyph_sets_coverage_offsets`.
mark_glyph_sets_coverages :: proc(
	self: ^Mark_Glyph_Sets,
) -> Array_Of_Offsets(Coverage_Table, font_types.Offset32, struct {}) {
	data := mark_glyph_sets_offset_data(self)
	offsets := mark_glyph_sets_coverage_offsets(self)
	return array_of_offsets_make(Coverage_Table, offsets, data)
}

mark_glyph_sets_format_byte_range :: proc(self: ^Mark_Glyph_Sets) -> Range(int) {
	return {0, size_of(u16)}
}

mark_glyph_sets_mark_glyph_set_count_byte_range :: proc(self: ^Mark_Glyph_Sets) -> Range(int) {
	start := mark_glyph_sets_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mark_glyph_sets_coverage_offsets_byte_range :: proc(self: ^Mark_Glyph_Sets) -> Range(int) {
	mark_glyph_set_count := mark_glyph_sets_mark_glyph_set_count(self)
	start := mark_glyph_sets_mark_glyph_set_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(mark_glyph_set_count),
			size_of(font_types.Big_Endian(font_types.Offset32)),
		),
	)
	return {start, end}
}

#assert(MARK_GLYPH_SETS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
lig_caret_list2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lig_Caret_List2 {
	table_data := table_data_read(Lig_Caret_List2_Fixed_Header, data, LIG_CARET_LIST2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lig_Caret_List2_Fixed_Header :: struct {
	coverage_offset: font_types.Big_Endian(font_types.Offset32),
	lig_glyph_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Lig_Caret_List2_Fixed_Header) <= LIG_CARET_LIST2_MIN_SIZE)
#assert(align_of(Lig_Caret_List2_Fixed_Header) == 1)

// LigCaretList2 (ISO/IEC 14496-22:2026).
Lig_Caret_List2 :: struct {
	data: font_types.Table_Data(Lig_Caret_List2_Fixed_Header),
}

LIG_CARET_LIST2_MIN_SIZE :: size_of(font_types.Offset32) + size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
lig_caret_list2_offset_data :: #force_inline proc(self: ^Lig_Caret_List2) -> Font_Data {
	return {self.data.data}
}

// Offset to Coverage table - from beginning of LigCaretList2 table
lig_caret_list2_coverage_offset :: proc(self: ^Lig_Caret_List2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage_offset)
}

// Attempt to resolve `lig_caret_list2_coverage_offset`.
lig_caret_list2_coverage :: proc(self: ^Lig_Caret_List2) -> (value: Coverage_Table, err: Read_Error) {
	data := lig_caret_list2_offset_data(self)
	return offset_resolve(lig_caret_list2_coverage_offset(self), Coverage_Table, data)
}

// Number of ligature glyphs
lig_caret_list2_lig_glyph_count :: proc(self: ^Lig_Caret_List2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).lig_glyph_count)
}

// Array of offsets to LigGlyph tables, from beginning of
// LigCaretList2 table —in Coverage Index order
lig_caret_list2_lig_glyph_offsets :: proc(self: ^Lig_Caret_List2) -> []font_types.Big_Endian(font_types.Offset24) {
	range := lig_caret_list2_lig_glyph_offsets_byte_range(self)
	data := lig_caret_list2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `lig_caret_list2_lig_glyph_offsets`.
lig_caret_list2_lig_glyphs :: proc(
	self: ^Lig_Caret_List2,
) -> Array_Of_Offsets(Lig_Glyph, font_types.Offset24, struct {}) {
	data := lig_caret_list2_offset_data(self)
	offsets := lig_caret_list2_lig_glyph_offsets(self)
	return array_of_offsets_make(Lig_Glyph, offsets, data)
}

lig_caret_list2_coverage_offset_byte_range :: proc(self: ^Lig_Caret_List2) -> Range(int) {
	return {0, size_of(font_types.Offset32)}
}

lig_caret_list2_lig_glyph_count_byte_range :: proc(self: ^Lig_Caret_List2) -> Range(int) {
	start := lig_caret_list2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uint24))}
}

lig_caret_list2_lig_glyph_offsets_byte_range :: proc(self: ^Lig_Caret_List2) -> Range(int) {
	lig_glyph_count := lig_caret_list2_lig_glyph_count(self)
	start := lig_caret_list2_lig_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(lig_glyph_count)),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

#assert(LIG_CARET_LIST2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
