package mln_third_party_read_fonts

// The mark-to-base, mark-to-ligature and mark-to-mark attachment subtables of
// 'GPOS', and its extension subtable.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

mark_base_pos_format1_min_byte_range :: proc(self: ^Mark_Base_Pos_Format1) -> Range(int) {
	return {0, mark_base_pos_format1_base_array_offset_byte_range(self).end}
}

mark_base_pos_format1_min_table_bytes :: proc(self: ^Mark_Base_Pos_Format1) -> []u8 {
	data, _ := font_data_slice(mark_base_pos_format1_offset_data(self), mark_base_pos_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_base_pos_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Base_Pos_Format1 {
	table_data := table_data_read(Mark_Base_Pos_Format1_Fixed_Header, data, MARK_BASE_POS_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Base_Pos_Format1_Fixed_Header :: struct {
	pos_format:           font_types.Big_Endian(u16),
	mark_coverage_offset: font_types.Big_Endian(font_types.Offset16),
	base_coverage_offset: font_types.Big_Endian(font_types.Offset16),
	mark_class_count:     font_types.Big_Endian(u16),
	mark_array_offset:    font_types.Big_Endian(font_types.Offset16),
	base_array_offset:    font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Mark_Base_Pos_Format1_Fixed_Header) <= MARK_BASE_POS_FORMAT1_MIN_SIZE)
#assert(align_of(Mark_Base_Pos_Format1_Fixed_Header) == 1)

// [Mark-to-Base Attachment Positioning Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#mark-to-base-attachment-positioning-format-1-mark-to-base-attachment-point): Mark-to-base Attachment Point
Mark_Base_Pos_Format1 :: struct {
	data: font_types.Table_Data(Mark_Base_Pos_Format1_Fixed_Header),
}

MARK_BASE_POS_FORMAT1_FORMAT :: u16(1)

MARK_BASE_POS_FORMAT1_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
mark_base_pos_format1_offset_data :: #force_inline proc(self: ^Mark_Base_Pos_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
mark_base_pos_format1_pos_format :: proc(self: ^Mark_Base_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to markCoverage table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format1_mark_coverage_offset :: proc(self: ^Mark_Base_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_coverage_offset)
}

// Attempt to resolve `mark_base_pos_format1_mark_coverage_offset`.
mark_base_pos_format1_mark_coverage :: proc(self: ^Mark_Base_Pos_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := mark_base_pos_format1_offset_data(self)
	return offset_resolve(mark_base_pos_format1_mark_coverage_offset(self), Coverage_Table, data)
}

// Offset to baseCoverage table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format1_base_coverage_offset :: proc(self: ^Mark_Base_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).base_coverage_offset)
}

// Attempt to resolve `mark_base_pos_format1_base_coverage_offset`.
mark_base_pos_format1_base_coverage :: proc(self: ^Mark_Base_Pos_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := mark_base_pos_format1_offset_data(self)
	return offset_resolve(mark_base_pos_format1_base_coverage_offset(self), Coverage_Table, data)
}

// Number of classes defined for marks
mark_base_pos_format1_mark_class_count :: proc(self: ^Mark_Base_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_class_count)
}

// Offset to MarkArray table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format1_mark_array_offset :: proc(self: ^Mark_Base_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_array_offset)
}

// Attempt to resolve `mark_base_pos_format1_mark_array_offset`.
mark_base_pos_format1_mark_array :: proc(self: ^Mark_Base_Pos_Format1) -> (value: Mark_Array, err: Read_Error) {
	data := mark_base_pos_format1_offset_data(self)
	return offset_resolve(mark_base_pos_format1_mark_array_offset(self), Mark_Array, data)
}

// Offset to BaseArray table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format1_base_array_offset :: proc(self: ^Mark_Base_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).base_array_offset)
}

// Attempt to resolve `mark_base_pos_format1_base_array_offset`.
mark_base_pos_format1_base_array :: proc(self: ^Mark_Base_Pos_Format1) -> (value: Base_Array, err: Read_Error) {
	data := mark_base_pos_format1_offset_data(self)
	args := mark_base_pos_format1_mark_class_count(self)
	return offset_resolve_with_args(mark_base_pos_format1_base_array_offset(self), Base_Array, data, args)
}

mark_base_pos_format1_pos_format_byte_range :: proc(self: ^Mark_Base_Pos_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

mark_base_pos_format1_mark_coverage_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format1) -> Range(int) {
	start := mark_base_pos_format1_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_base_pos_format1_base_coverage_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format1) -> Range(int) {
	start := mark_base_pos_format1_mark_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_base_pos_format1_mark_class_count_byte_range :: proc(self: ^Mark_Base_Pos_Format1) -> Range(int) {
	start := mark_base_pos_format1_base_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mark_base_pos_format1_mark_array_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format1) -> Range(int) {
	start := mark_base_pos_format1_mark_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_base_pos_format1_base_array_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format1) -> Range(int) {
	start := mark_base_pos_format1_mark_array_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

#assert(MARK_BASE_POS_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
mark_base_pos_format1_default :: proc() -> Mark_Base_Pos_Format1 {
	table_data, _ := font_types.table_data_make(
		Mark_Base_Pos_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

base_array_min_byte_range :: proc(self: ^Base_Array) -> Range(int) {
	return {0, base_array_base_records_byte_range(self).end}
}

base_array_min_table_bytes :: proc(self: ^Base_Array) -> []u8 {
	data, _ := font_data_slice(base_array_offset_data(self), base_array_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
base_array_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Base_Array {
	table_data := table_data_read(Base_Array_Fixed_Header, data, BASE_ARRAY_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Base_Array_Fixed_Header :: struct {
	base_count: font_types.Big_Endian(u16),
}

#assert(size_of(Base_Array_Fixed_Header) <= BASE_ARRAY_MIN_SIZE)
#assert(align_of(Base_Array_Fixed_Header) == 1)

// Part of `Mark_Base_Pos_Format1`.
Base_Array :: struct {
	data:             font_types.Table_Data(Base_Array_Fixed_Header),
	mark_class_count: u16,
}

BASE_ARRAY_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
base_array_offset_data :: #force_inline proc(self: ^Base_Array) -> Font_Data {
	return {self.data.data}
}

// Number of BaseRecords
base_array_base_count :: proc(self: ^Base_Array) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).base_count)
}

// Array of BaseRecords, in order of baseCoverage Index.
base_array_base_records :: proc(self: ^Base_Array) -> Computed_Array(Base_Record, u16) {
	range := base_array_base_records_byte_range(self)
	return computed_array_make(Base_Record, base_array_offset_data(self), range, self.mark_class_count) or_else {}
}

base_array_base_count_byte_range :: proc(self: ^Base_Array) -> Range(int) {
	return {0, size_of(u16)}
}

base_array_base_records_byte_range :: proc(self: ^Base_Array) -> Range(int) {
	base_count := base_array_base_count(self)
	start := base_array_base_count_byte_range(self).end
	item_size := compute_size(Base_Record, self.mark_class_count) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(base_count), item_size))
	return {start, end}
}

#assert(BASE_ARRAY_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
base_array_default :: proc() -> Base_Array {
	table_data, _ := font_types.table_data_make(Base_Array_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Part of `Base_Array`.
//
// Its default is the zero value.
Base_Record :: struct {
	// Array of offsets (one per mark class) to Anchor tables. Offsets
	// are from beginning of BaseArray table, ordered by class
	// (offsets may be NULL).
	base_anchor_offsets: []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)), // Borrowed: valid until the font data is freed.
}

// Array of offsets (one per mark class) to Anchor tables. Offsets
// are from beginning of BaseArray table, ordered by class
// (offsets may be NULL).
base_record_base_anchor_offsets :: proc(
	self: Base_Record,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)) {
	return self.base_anchor_offsets
}

// Array of offsets (one per mark class) to Anchor tables. Offsets
// are from beginning of BaseArray table, ordered by class
// (offsets may be NULL).
//
// `data` is the parent table's `offset_data`.
base_record_base_anchors :: proc(
	self: Base_Record,
	data: Font_Data,
) -> Array_Of_Nullable_Offsets(Anchor_Table, font_types.Offset16, struct {}) {
	return array_of_nullable_offsets_make(Anchor_Table, self.base_anchor_offsets, data)
}

// `args` is the mark class count.
// impl(ComputeSize)
base_record_compute_size :: proc($T: typeid, args: u16) -> (size: int, err: Read_Error) where T == Base_Record {
	mark_class_count := args
	return usize_saturating_mul(try_into_usize(mark_class_count), size_of(font_types.Offset16)), nil
}

// impl(FontRead)
base_record_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Base_Record {
	cursor := font_data_cursor(data)
	mark_class_count := args
	base_anchor_offsets := cursor_read_array(
		&cursor,
		font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
		try_into_usize(mark_class_count),
	) or_return
	return {base_anchor_offsets = base_anchor_offsets}, nil
}

// impl(FontReadAt)
base_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Base_Record {
	return impl_font_read_at(T, data, offset, args)
}

mark_lig_pos_format1_min_byte_range :: proc(self: ^Mark_Lig_Pos_Format1) -> Range(int) {
	return {0, mark_lig_pos_format1_ligature_array_offset_byte_range(self).end}
}

mark_lig_pos_format1_min_table_bytes :: proc(self: ^Mark_Lig_Pos_Format1) -> []u8 {
	data, _ := font_data_slice(mark_lig_pos_format1_offset_data(self), mark_lig_pos_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_lig_pos_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Lig_Pos_Format1 {
	table_data := table_data_read(Mark_Lig_Pos_Format1_Fixed_Header, data, MARK_LIG_POS_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Lig_Pos_Format1_Fixed_Header :: struct {
	pos_format:               font_types.Big_Endian(u16),
	mark_coverage_offset:     font_types.Big_Endian(font_types.Offset16),
	ligature_coverage_offset: font_types.Big_Endian(font_types.Offset16),
	mark_class_count:         font_types.Big_Endian(u16),
	mark_array_offset:        font_types.Big_Endian(font_types.Offset16),
	ligature_array_offset:    font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Mark_Lig_Pos_Format1_Fixed_Header) <= MARK_LIG_POS_FORMAT1_MIN_SIZE)
#assert(align_of(Mark_Lig_Pos_Format1_Fixed_Header) == 1)

// [Mark-to-Ligature Positioning Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#mark-to-ligature-attachment-positioning-format-1-mark-to-ligature-attachment): Mark-to-Ligature Attachment
Mark_Lig_Pos_Format1 :: struct {
	data: font_types.Table_Data(Mark_Lig_Pos_Format1_Fixed_Header),
}

MARK_LIG_POS_FORMAT1_FORMAT :: u16(1)

MARK_LIG_POS_FORMAT1_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
mark_lig_pos_format1_offset_data :: #force_inline proc(self: ^Mark_Lig_Pos_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
mark_lig_pos_format1_pos_format :: proc(self: ^Mark_Lig_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to markCoverage table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format1_mark_coverage_offset :: proc(self: ^Mark_Lig_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_coverage_offset)
}

// Attempt to resolve `mark_lig_pos_format1_mark_coverage_offset`.
mark_lig_pos_format1_mark_coverage :: proc(self: ^Mark_Lig_Pos_Format1) -> (value: Coverage_Table, err: Read_Error) {
	data := mark_lig_pos_format1_offset_data(self)
	return offset_resolve(mark_lig_pos_format1_mark_coverage_offset(self), Coverage_Table, data)
}

// Offset to ligatureCoverage table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format1_ligature_coverage_offset :: proc(self: ^Mark_Lig_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_coverage_offset)
}

// Attempt to resolve `mark_lig_pos_format1_ligature_coverage_offset`.
mark_lig_pos_format1_ligature_coverage :: proc(
	self: ^Mark_Lig_Pos_Format1,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := mark_lig_pos_format1_offset_data(self)
	return offset_resolve(mark_lig_pos_format1_ligature_coverage_offset(self), Coverage_Table, data)
}

// Number of defined mark classes
mark_lig_pos_format1_mark_class_count :: proc(self: ^Mark_Lig_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_class_count)
}

// Offset to MarkArray table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format1_mark_array_offset :: proc(self: ^Mark_Lig_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_array_offset)
}

// Attempt to resolve `mark_lig_pos_format1_mark_array_offset`.
mark_lig_pos_format1_mark_array :: proc(self: ^Mark_Lig_Pos_Format1) -> (value: Mark_Array, err: Read_Error) {
	data := mark_lig_pos_format1_offset_data(self)
	return offset_resolve(mark_lig_pos_format1_mark_array_offset(self), Mark_Array, data)
}

// Offset to LigatureArray table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format1_ligature_array_offset :: proc(self: ^Mark_Lig_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_array_offset)
}

// Attempt to resolve `mark_lig_pos_format1_ligature_array_offset`.
mark_lig_pos_format1_ligature_array :: proc(self: ^Mark_Lig_Pos_Format1) -> (value: Ligature_Array, err: Read_Error) {
	data := mark_lig_pos_format1_offset_data(self)
	args := mark_lig_pos_format1_mark_class_count(self)
	return offset_resolve_with_args(mark_lig_pos_format1_ligature_array_offset(self), Ligature_Array, data, args)
}

mark_lig_pos_format1_pos_format_byte_range :: proc(self: ^Mark_Lig_Pos_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

mark_lig_pos_format1_mark_coverage_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format1) -> Range(int) {
	start := mark_lig_pos_format1_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_lig_pos_format1_ligature_coverage_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format1) -> Range(int) {
	start := mark_lig_pos_format1_mark_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_lig_pos_format1_mark_class_count_byte_range :: proc(self: ^Mark_Lig_Pos_Format1) -> Range(int) {
	start := mark_lig_pos_format1_ligature_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mark_lig_pos_format1_mark_array_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format1) -> Range(int) {
	start := mark_lig_pos_format1_mark_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_lig_pos_format1_ligature_array_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format1) -> Range(int) {
	start := mark_lig_pos_format1_mark_array_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

#assert(MARK_LIG_POS_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
mark_lig_pos_format1_default :: proc() -> Mark_Lig_Pos_Format1 {
	table_data, _ := font_types.table_data_make(
		Mark_Lig_Pos_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

ligature_array_min_byte_range :: proc(self: ^Ligature_Array) -> Range(int) {
	return {0, ligature_array_ligature_attach_offsets_byte_range(self).end}
}

ligature_array_min_table_bytes :: proc(self: ^Ligature_Array) -> []u8 {
	data, _ := font_data_slice(ligature_array_offset_data(self), ligature_array_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_array_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Array {
	table_data := table_data_read(Ligature_Array_Fixed_Header, data, LIGATURE_ARRAY_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Array_Fixed_Header :: struct {
	ligature_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature_Array_Fixed_Header) <= LIGATURE_ARRAY_MIN_SIZE)
#assert(align_of(Ligature_Array_Fixed_Header) == 1)

// Part of `Mark_Lig_Pos_Format1`.
Ligature_Array :: struct {
	data:             font_types.Table_Data(Ligature_Array_Fixed_Header),
	mark_class_count: u16,
}

LIGATURE_ARRAY_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
ligature_array_offset_data :: #force_inline proc(self: ^Ligature_Array) -> Font_Data {
	return {self.data.data}
}

// Number of LigatureAttach table offsets
ligature_array_ligature_count :: proc(self: ^Ligature_Array) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_count)
}

// Array of offsets to LigatureAttach tables. Offsets are from
// beginning of LigatureArray table, ordered by ligatureCoverage
// index.
ligature_array_ligature_attach_offsets :: proc(self: ^Ligature_Array) -> []font_types.Big_Endian(font_types.Offset16) {
	range := ligature_array_ligature_attach_offsets_byte_range(self)
	data := ligature_array_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset16), range) or_else nil
}

// A dynamically resolving wrapper for `ligature_array_ligature_attach_offsets`.
ligature_array_ligature_attaches :: proc(
	self: ^Ligature_Array,
) -> Array_Of_Offsets(Ligature_Attach, font_types.Offset16, u16) {
	data := ligature_array_offset_data(self)
	offsets := ligature_array_ligature_attach_offsets(self)
	args := self.mark_class_count
	return array_of_offsets_make_with_args(Ligature_Attach, offsets, data, args)
}

ligature_array_ligature_count_byte_range :: proc(self: ^Ligature_Array) -> Range(int) {
	return {0, size_of(u16)}
}

ligature_array_ligature_attach_offsets_byte_range :: proc(self: ^Ligature_Array) -> Range(int) {
	ligature_count := ligature_array_ligature_count(self)
	start := ligature_array_ligature_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(ligature_count), size_of(font_types.Big_Endian(font_types.Offset16))),
	)
	return {start, end}
}

#assert(LIGATURE_ARRAY_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature_array_default :: proc() -> Ligature_Array {
	table_data, _ := font_types.table_data_make(Ligature_Array_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

ligature_attach_min_byte_range :: proc(self: ^Ligature_Attach) -> Range(int) {
	return {0, ligature_attach_component_records_byte_range(self).end}
}

ligature_attach_min_table_bytes :: proc(self: ^Ligature_Attach) -> []u8 {
	data, _ := font_data_slice(ligature_attach_offset_data(self), ligature_attach_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_attach_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Attach {
	table_data := table_data_read(Ligature_Attach_Fixed_Header, data, LIGATURE_ATTACH_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Attach_Fixed_Header :: struct {
	component_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature_Attach_Fixed_Header) <= LIGATURE_ATTACH_MIN_SIZE)
#assert(align_of(Ligature_Attach_Fixed_Header) == 1)

// Part of `Mark_Lig_Pos_Format1`.
Ligature_Attach :: struct {
	data:             font_types.Table_Data(Ligature_Attach_Fixed_Header),
	mark_class_count: u16,
}

LIGATURE_ATTACH_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
ligature_attach_offset_data :: #force_inline proc(self: ^Ligature_Attach) -> Font_Data {
	return {self.data.data}
}

// Number of ComponentRecords in this ligature
ligature_attach_component_count :: proc(self: ^Ligature_Attach) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).component_count)
}

// Array of Component records, ordered in writing direction.
ligature_attach_component_records :: proc(self: ^Ligature_Attach) -> Computed_Array(Component_Record, u16) {
	range := ligature_attach_component_records_byte_range(self)
	data := ligature_attach_offset_data(self)
	return computed_array_make(Component_Record, data, range, self.mark_class_count) or_else {}
}

ligature_attach_component_count_byte_range :: proc(self: ^Ligature_Attach) -> Range(int) {
	return {0, size_of(u16)}
}

ligature_attach_component_records_byte_range :: proc(self: ^Ligature_Attach) -> Range(int) {
	component_count := ligature_attach_component_count(self)
	start := ligature_attach_component_count_byte_range(self).end
	item_size := compute_size(Component_Record, self.mark_class_count) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(component_count), item_size))
	return {start, end}
}

#assert(LIGATURE_ATTACH_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature_attach_default :: proc() -> Ligature_Attach {
	table_data, _ := font_types.table_data_make(Ligature_Attach_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Part of `Mark_Lig_Pos_Format1`.
//
// Its default is the zero value.
Component_Record :: struct {
	// Array of offsets (one per class) to Anchor tables. Offsets are
	// from beginning of LigatureAttach table, ordered by class
	// (offsets may be NULL).
	ligature_anchor_offsets: []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)), // Borrowed: valid until the font data is freed.
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of LigatureAttach table, ordered by class
// (offsets may be NULL).
component_record_ligature_anchor_offsets :: proc(
	self: Component_Record,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)) {
	return self.ligature_anchor_offsets
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of LigatureAttach table, ordered by class
// (offsets may be NULL).
//
// `data` is the parent table's `offset_data`.
component_record_ligature_anchors :: proc(
	self: Component_Record,
	data: Font_Data,
) -> Array_Of_Nullable_Offsets(Anchor_Table, font_types.Offset16, struct {}) {
	return array_of_nullable_offsets_make(Anchor_Table, self.ligature_anchor_offsets, data)
}

// `args` is the mark class count.
// impl(ComputeSize)
component_record_compute_size :: proc(
	$T: typeid,
	args: u16,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Component_Record {
	mark_class_count := args
	return usize_saturating_mul(try_into_usize(mark_class_count), size_of(font_types.Offset16)), nil
}

// impl(FontRead)
component_record_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Component_Record {
	cursor := font_data_cursor(data)
	mark_class_count := args
	ligature_anchor_offsets := cursor_read_array(
		&cursor,
		font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
		try_into_usize(mark_class_count),
	) or_return
	return {ligature_anchor_offsets = ligature_anchor_offsets}, nil
}

// impl(FontReadAt)
component_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Component_Record {
	return impl_font_read_at(T, data, offset, args)
}

component_record_read :: proc(data: Font_Data, mark_class_count: u16) -> (value: Component_Record, err: Read_Error) {
	return component_record_read_with_args(Component_Record, data, mark_class_count)
}

mark_mark_pos_format1_min_byte_range :: proc(self: ^Mark_Mark_Pos_Format1) -> Range(int) {
	return {0, mark_mark_pos_format1_mark2_array_offset_byte_range(self).end}
}

mark_mark_pos_format1_min_table_bytes :: proc(self: ^Mark_Mark_Pos_Format1) -> []u8 {
	data, _ := font_data_slice(mark_mark_pos_format1_offset_data(self), mark_mark_pos_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_mark_pos_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Mark_Pos_Format1 {
	table_data := table_data_read(Mark_Mark_Pos_Format1_Fixed_Header, data, MARK_MARK_POS_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Mark_Pos_Format1_Fixed_Header :: struct {
	pos_format:            font_types.Big_Endian(u16),
	mark1_coverage_offset: font_types.Big_Endian(font_types.Offset16),
	mark2_coverage_offset: font_types.Big_Endian(font_types.Offset16),
	mark_class_count:      font_types.Big_Endian(u16),
	mark1_array_offset:    font_types.Big_Endian(font_types.Offset16),
	mark2_array_offset:    font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Mark_Mark_Pos_Format1_Fixed_Header) <= MARK_MARK_POS_FORMAT1_MIN_SIZE)
#assert(align_of(Mark_Mark_Pos_Format1_Fixed_Header) == 1)

// [Mark-to-Mark Attachment Positioning Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#mark-to-mark-attachment-positioning-format-1-mark-to-mark-attachment): Mark-to-Mark Attachment
Mark_Mark_Pos_Format1 :: struct {
	data: font_types.Table_Data(Mark_Mark_Pos_Format1_Fixed_Header),
}

MARK_MARK_POS_FORMAT1_FORMAT :: u16(1)

MARK_MARK_POS_FORMAT1_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
mark_mark_pos_format1_offset_data :: #force_inline proc(self: ^Mark_Mark_Pos_Format1) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
mark_mark_pos_format1_pos_format :: proc(self: ^Mark_Mark_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Combining Mark Coverage table, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format1_mark1_coverage_offset :: proc(self: ^Mark_Mark_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark1_coverage_offset)
}

// Attempt to resolve `mark_mark_pos_format1_mark1_coverage_offset`.
mark_mark_pos_format1_mark1_coverage :: proc(
	self: ^Mark_Mark_Pos_Format1,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := mark_mark_pos_format1_offset_data(self)
	return offset_resolve(mark_mark_pos_format1_mark1_coverage_offset(self), Coverage_Table, data)
}

// Offset to Base Mark Coverage table, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format1_mark2_coverage_offset :: proc(self: ^Mark_Mark_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark2_coverage_offset)
}

// Attempt to resolve `mark_mark_pos_format1_mark2_coverage_offset`.
mark_mark_pos_format1_mark2_coverage :: proc(
	self: ^Mark_Mark_Pos_Format1,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := mark_mark_pos_format1_offset_data(self)
	return offset_resolve(mark_mark_pos_format1_mark2_coverage_offset(self), Coverage_Table, data)
}

// Number of Combining Mark classes defined
mark_mark_pos_format1_mark_class_count :: proc(self: ^Mark_Mark_Pos_Format1) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_class_count)
}

// Offset to MarkArray table for mark1, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format1_mark1_array_offset :: proc(self: ^Mark_Mark_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark1_array_offset)
}

// Attempt to resolve `mark_mark_pos_format1_mark1_array_offset`.
mark_mark_pos_format1_mark1_array :: proc(self: ^Mark_Mark_Pos_Format1) -> (value: Mark_Array, err: Read_Error) {
	data := mark_mark_pos_format1_offset_data(self)
	return offset_resolve(mark_mark_pos_format1_mark1_array_offset(self), Mark_Array, data)
}

// Offset to Mark2Array table for mark2, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format1_mark2_array_offset :: proc(self: ^Mark_Mark_Pos_Format1) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark2_array_offset)
}

// Attempt to resolve `mark_mark_pos_format1_mark2_array_offset`.
mark_mark_pos_format1_mark2_array :: proc(self: ^Mark_Mark_Pos_Format1) -> (value: Mark2_Array, err: Read_Error) {
	data := mark_mark_pos_format1_offset_data(self)
	args := mark_mark_pos_format1_mark_class_count(self)
	return offset_resolve_with_args(mark_mark_pos_format1_mark2_array_offset(self), Mark2_Array, data, args)
}

mark_mark_pos_format1_pos_format_byte_range :: proc(self: ^Mark_Mark_Pos_Format1) -> Range(int) {
	return {0, size_of(u16)}
}

mark_mark_pos_format1_mark1_coverage_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format1) -> Range(int) {
	start := mark_mark_pos_format1_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_mark_pos_format1_mark2_coverage_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format1) -> Range(int) {
	start := mark_mark_pos_format1_mark1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_mark_pos_format1_mark_class_count_byte_range :: proc(self: ^Mark_Mark_Pos_Format1) -> Range(int) {
	start := mark_mark_pos_format1_mark2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mark_mark_pos_format1_mark1_array_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format1) -> Range(int) {
	start := mark_mark_pos_format1_mark_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

mark_mark_pos_format1_mark2_array_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format1) -> Range(int) {
	start := mark_mark_pos_format1_mark1_array_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

#assert(MARK_MARK_POS_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
mark_mark_pos_format1_default :: proc() -> Mark_Mark_Pos_Format1 {
	table_data, _ := font_types.table_data_make(
		Mark_Mark_Pos_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

mark2_array_min_byte_range :: proc(self: ^Mark2_Array) -> Range(int) {
	return {0, mark2_array_mark2_records_byte_range(self).end}
}

mark2_array_min_table_bytes :: proc(self: ^Mark2_Array) -> []u8 {
	data, _ := font_data_slice(mark2_array_offset_data(self), mark2_array_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark2_array_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark2_Array {
	table_data := table_data_read(Mark2_Array_Fixed_Header, data, MARK2_ARRAY_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Mark2_Array_Fixed_Header :: struct {
	mark2_count: font_types.Big_Endian(u16),
}

#assert(size_of(Mark2_Array_Fixed_Header) <= MARK2_ARRAY_MIN_SIZE)
#assert(align_of(Mark2_Array_Fixed_Header) == 1)

// Part of `Mark_Mark_Pos_Format1`.
Mark2_Array :: struct {
	data:             font_types.Table_Data(Mark2_Array_Fixed_Header),
	mark_class_count: u16,
}

MARK2_ARRAY_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
mark2_array_offset_data :: #force_inline proc(self: ^Mark2_Array) -> Font_Data {
	return {self.data.data}
}

// Number of Mark2 records
mark2_array_mark2_count :: proc(self: ^Mark2_Array) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark2_count)
}

// Array of Mark2Records, in Coverage order.
mark2_array_mark2_records :: proc(self: ^Mark2_Array) -> Computed_Array(Mark2_Record, u16) {
	range := mark2_array_mark2_records_byte_range(self)
	return computed_array_make(Mark2_Record, mark2_array_offset_data(self), range, self.mark_class_count) or_else {}
}

mark2_array_mark2_count_byte_range :: proc(self: ^Mark2_Array) -> Range(int) {
	return {0, size_of(u16)}
}

mark2_array_mark2_records_byte_range :: proc(self: ^Mark2_Array) -> Range(int) {
	mark2_count := mark2_array_mark2_count(self)
	start := mark2_array_mark2_count_byte_range(self).end
	item_size := compute_size(Mark2_Record, self.mark_class_count) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(mark2_count), item_size))
	return {start, end}
}

#assert(MARK2_ARRAY_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
mark2_array_default :: proc() -> Mark2_Array {
	table_data, _ := font_types.table_data_make(Mark2_Array_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Part of `Mark_Mark_Pos_Format1`.
//
// Its default is the zero value.
Mark2_Record :: struct {
	// Array of offsets (one per class) to Anchor tables. Offsets are
	// from beginning of Mark2Array table, in class order (offsets may
	// be NULL).
	mark2_anchor_offsets: []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)), // Borrowed: valid until the font data is freed.
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of Mark2Array table, in class order (offsets may
// be NULL).
mark2_record_mark2_anchor_offsets :: proc(
	self: Mark2_Record,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset16)) {
	return self.mark2_anchor_offsets
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of Mark2Array table, in class order (offsets may
// be NULL).
//
// `data` is the parent table's `offset_data`.
mark2_record_mark2_anchors :: proc(
	self: Mark2_Record,
	data: Font_Data,
) -> Array_Of_Nullable_Offsets(Anchor_Table, font_types.Offset16, struct {}) {
	return array_of_nullable_offsets_make(Anchor_Table, self.mark2_anchor_offsets, data)
}

// `args` is the mark class count.
// impl(ComputeSize)
mark2_record_compute_size :: proc($T: typeid, args: u16) -> (size: int, err: Read_Error) where T == Mark2_Record {
	mark_class_count := args
	return usize_saturating_mul(try_into_usize(mark_class_count), size_of(font_types.Offset16)), nil
}

// impl(FontRead)
mark2_record_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark2_Record {
	cursor := font_data_cursor(data)
	mark_class_count := args
	mark2_anchor_offsets := cursor_read_array(
		&cursor,
		font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
		try_into_usize(mark_class_count),
	) or_return
	return {mark2_anchor_offsets = mark2_anchor_offsets}, nil
}

// impl(FontReadAt)
mark2_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark2_Record {
	return impl_font_read_at(T, data, offset, args)
}

// The extension lookup type, the table's second field.
extension_pos_format1_read_discriminant :: proc(data: Font_Data) -> (value: u16, err: Read_Error) {
	return font_data_read_at(data, u16, size_of(u16))
}

extension_pos_format1_min_byte_range :: proc(self: ^Extension_Pos_Format1($T)) -> Range(int) {
	return {0, extension_pos_format1_extension_offset_byte_range(self).end}
}

extension_pos_format1_min_table_bytes :: proc(self: ^Extension_Pos_Format1($T)) -> []u8 {
	data, _ := font_data_slice(extension_pos_format1_offset_data(self), extension_pos_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
extension_pos_format1_read_with_args :: proc(
	$T: typeid/Extension_Pos_Format1($U),
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) {
	table_data := table_data_read(Extension_Pos_Format1_Fixed_Header, data, EXTENSION_POS_FORMAT1_MIN_SIZE) or_return
	return T{data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Extension_Pos_Format1_Fixed_Header :: struct {
	pos_format:            font_types.Big_Endian(u16),
	extension_lookup_type: font_types.Big_Endian(u16),
	extension_offset:      font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Extension_Pos_Format1_Fixed_Header) <= EXTENSION_POS_FORMAT1_MIN_SIZE)
#assert(align_of(Extension_Pos_Format1_Fixed_Header) == 1)

// [Extension Positioning Subtable Format 1](https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#extension-positioning-subtable-format-1)
//
// `T` is the type of the extension subtable (`struct {}` where it isn't known
// yet). No field has it: the `extension_lookup_extension` group and
// `Subtables(T, Ext)` find the subtable's type by it. Its default is
// `extension_pos_format1_default(T)`, a format 1 table, not the zero value.
Extension_Pos_Format1 :: struct($T: typeid) {
	data: font_types.Table_Data(Extension_Pos_Format1_Fixed_Header),
}

EXTENSION_POS_FORMAT1_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
extension_pos_format1_offset_data :: #force_inline proc(self: ^Extension_Pos_Format1($T)) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 1
extension_pos_format1_pos_format :: proc(self: ^Extension_Pos_Format1($T)) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Lookup type of subtable referenced by extensionOffset (i.e. the
// extension subtable).
extension_pos_format1_extension_lookup_type :: proc(self: ^Extension_Pos_Format1($T)) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).extension_lookup_type)
}

// Offset to the extension subtable, of lookup type
// extensionLookupType, relative to the start of the
// ExtensionPosFormat1 subtable.
extension_pos_format1_extension_offset :: proc(self: ^Extension_Pos_Format1($T)) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).extension_offset)
}

// Attempt to resolve `extension_pos_format1_extension_offset`.
// impl(ExtensionLookup)
extension_pos_format1_extension :: proc(self: ^Extension_Pos_Format1($T)) -> (value: T, err: Read_Error) {
	data := extension_pos_format1_offset_data(self)
	return offset_resolve(extension_pos_format1_extension_offset(self), T, data)
}

extension_pos_format1_pos_format_byte_range :: proc(self: ^Extension_Pos_Format1($T)) -> Range(int) {
	return {0, size_of(u16)}
}

extension_pos_format1_extension_lookup_type_byte_range :: proc(self: ^Extension_Pos_Format1($T)) -> Range(int) {
	start := extension_pos_format1_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

extension_pos_format1_extension_offset_byte_range :: proc(self: ^Extension_Pos_Format1($T)) -> Range(int) {
	start := extension_pos_format1_extension_lookup_type_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

#assert(EXTENSION_POS_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data whose extension subtable is a
// `T`.
extension_pos_format1_default :: proc($T: typeid) -> Extension_Pos_Format1(T) {
	table_data, _ := font_types.table_data_make(
		Extension_Pos_Format1_Fixed_Header,
		font_data_default_format_1_u16_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

// A [GPOS Extension Positioning](https://learn.microsoft.com/en-us/typography/opentype/spec/gpos#lookuptype-9-extension-positioning) subtable
//
// Its default is `gpos_extension_subtable_default()`, not the zero value.
Gpos_Extension_Subtable :: union #no_nil {
	Extension_Pos_Format1(Single_Pos),
	Extension_Pos_Format1(Pair_Pos),
	Extension_Pos_Format1(Cursive_Pos),
	Extension_Pos_Format1(Mark_Base_Pos),
	Extension_Pos_Format1(Mark_Lig_Pos),
	Extension_Pos_Format1(Mark_Mark_Pos),
	Extension_Pos_Format1(Position_Sequence_Context),
	Extension_Pos_Format1(Position_Chain_Context),
}

gpos_extension_subtable_default :: proc() -> Gpos_Extension_Subtable {
	return extension_pos_format1_default(Single_Pos)
}

// impl(FontRead)
gpos_extension_subtable_read_with_args :: proc(
	$T: typeid,
	bytes_: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Gpos_Extension_Subtable {
	discriminant := extension_pos_format1_read_discriminant(bytes_) or_return
	switch discriminant {
	case 1:
		return font_read_read(Extension_Pos_Format1(Single_Pos), bytes_) or_return, nil
	case 2:
		return font_read_read(Extension_Pos_Format1(Pair_Pos), bytes_) or_return, nil
	case 3:
		return font_read_read(Extension_Pos_Format1(Cursive_Pos), bytes_) or_return, nil
	case 4:
		return font_read_read(Extension_Pos_Format1(Mark_Base_Pos), bytes_) or_return, nil
	case 5:
		return font_read_read(Extension_Pos_Format1(Mark_Lig_Pos), bytes_) or_return, nil
	case 6:
		return font_read_read(Extension_Pos_Format1(Mark_Mark_Pos), bytes_) or_return, nil
	case 7:
		return font_read_read(Extension_Pos_Format1(Position_Sequence_Context), bytes_) or_return, nil
	case 8:
		return font_read_read(Extension_Pos_Format1(Position_Chain_Context), bytes_) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(discriminant))
	}
}

// ---- The 24-bit formats, and the mark attachment unions ----

mark_base_pos_format2_min_byte_range :: proc(self: ^Mark_Base_Pos_Format2) -> Range(int) {
	return {0, mark_base_pos_format2_base_array_offset_byte_range(self).end}
}

mark_base_pos_format2_min_table_bytes :: proc(self: ^Mark_Base_Pos_Format2) -> []u8 {
	data, _ := font_data_slice(mark_base_pos_format2_offset_data(self), mark_base_pos_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_base_pos_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Base_Pos_Format2 {
	table_data := table_data_read(Mark_Base_Pos_Format2_Fixed_Header, data, MARK_BASE_POS_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Base_Pos_Format2_Fixed_Header :: struct {
	pos_format:           font_types.Big_Endian(u16),
	mark_coverage_offset: font_types.Big_Endian(font_types.Offset32),
	base_coverage_offset: font_types.Big_Endian(font_types.Offset32),
	mark_class_count:     font_types.Big_Endian(u16),
	mark_array_offset:    font_types.Big_Endian(font_types.Offset32),
	base_array_offset:    font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Mark_Base_Pos_Format2_Fixed_Header) <= MARK_BASE_POS_FORMAT2_MIN_SIZE)
#assert(align_of(Mark_Base_Pos_Format2_Fixed_Header) == 1)

// MarkBasePosFormat2 (ISO/IEC 14496-22:2026).
Mark_Base_Pos_Format2 :: struct {
	data: font_types.Table_Data(Mark_Base_Pos_Format2_Fixed_Header),
}

MARK_BASE_POS_FORMAT2_FORMAT :: u16(2)

MARK_BASE_POS_FORMAT2_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
mark_base_pos_format2_offset_data :: #force_inline proc(self: ^Mark_Base_Pos_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
mark_base_pos_format2_pos_format :: proc(self: ^Mark_Base_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to markCoverage table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format2_mark_coverage_offset :: proc(self: ^Mark_Base_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_coverage_offset)
}

// Attempt to resolve `mark_base_pos_format2_mark_coverage_offset`.
mark_base_pos_format2_mark_coverage :: proc(self: ^Mark_Base_Pos_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := mark_base_pos_format2_offset_data(self)
	return offset_resolve(mark_base_pos_format2_mark_coverage_offset(self), Coverage_Table, data)
}

// Offset to baseCoverage table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format2_base_coverage_offset :: proc(self: ^Mark_Base_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).base_coverage_offset)
}

// Attempt to resolve `mark_base_pos_format2_base_coverage_offset`.
mark_base_pos_format2_base_coverage :: proc(self: ^Mark_Base_Pos_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := mark_base_pos_format2_offset_data(self)
	return offset_resolve(mark_base_pos_format2_base_coverage_offset(self), Coverage_Table, data)
}

// Number of classes defined for marks
mark_base_pos_format2_mark_class_count :: proc(self: ^Mark_Base_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_class_count)
}

// Offset to MarkArray table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format2_mark_array_offset :: proc(self: ^Mark_Base_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_array_offset)
}

// Attempt to resolve `mark_base_pos_format2_mark_array_offset`.
mark_base_pos_format2_mark_array :: proc(self: ^Mark_Base_Pos_Format2) -> (value: Mark_Array2, err: Read_Error) {
	data := mark_base_pos_format2_offset_data(self)
	return offset_resolve(mark_base_pos_format2_mark_array_offset(self), Mark_Array2, data)
}

// Offset to BaseArray table, from beginning of MarkBasePos
// subtable.
mark_base_pos_format2_base_array_offset :: proc(self: ^Mark_Base_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).base_array_offset)
}

// Attempt to resolve `mark_base_pos_format2_base_array_offset`.
mark_base_pos_format2_base_array :: proc(self: ^Mark_Base_Pos_Format2) -> (value: Base_Array2, err: Read_Error) {
	data := mark_base_pos_format2_offset_data(self)
	args := mark_base_pos_format2_mark_class_count(self)
	return offset_resolve_with_args(mark_base_pos_format2_base_array_offset(self), Base_Array2, data, args)
}

mark_base_pos_format2_pos_format_byte_range :: proc(self: ^Mark_Base_Pos_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

mark_base_pos_format2_mark_coverage_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format2) -> Range(int) {
	start := mark_base_pos_format2_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_base_pos_format2_base_coverage_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format2) -> Range(int) {
	start := mark_base_pos_format2_mark_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_base_pos_format2_mark_class_count_byte_range :: proc(self: ^Mark_Base_Pos_Format2) -> Range(int) {
	start := mark_base_pos_format2_base_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mark_base_pos_format2_mark_array_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format2) -> Range(int) {
	start := mark_base_pos_format2_mark_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_base_pos_format2_base_array_offset_byte_range :: proc(self: ^Mark_Base_Pos_Format2) -> Range(int) {
	start := mark_base_pos_format2_mark_array_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

base_array2_min_byte_range :: proc(self: ^Base_Array2) -> Range(int) {
	return {0, base_array2_base_records_byte_range(self).end}
}

base_array2_min_table_bytes :: proc(self: ^Base_Array2) -> []u8 {
	data, _ := font_data_slice(base_array2_offset_data(self), base_array2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
base_array2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Base_Array2 {
	table_data := table_data_read(Base_Array2_Fixed_Header, data, BASE_ARRAY2_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Base_Array2_Fixed_Header :: struct {
	base_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Base_Array2_Fixed_Header) <= BASE_ARRAY2_MIN_SIZE)
#assert(align_of(Base_Array2_Fixed_Header) == 1)

// BaseArray2 (ISO/IEC 14496-22:2026).
Base_Array2 :: struct {
	data:             font_types.Table_Data(Base_Array2_Fixed_Header),
	mark_class_count: u16,
}

BASE_ARRAY2_MIN_SIZE :: size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
base_array2_offset_data :: #force_inline proc(self: ^Base_Array2) -> Font_Data {
	return {self.data.data}
}

// Number of BaseRecords
base_array2_base_count :: proc(self: ^Base_Array2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).base_count)
}

// Array of BaseRecords, in order of baseCoverage Index.
base_array2_base_records :: proc(self: ^Base_Array2) -> Computed_Array(Base_Record2, u16) {
	range := base_array2_base_records_byte_range(self)
	return computed_array_make(Base_Record2, base_array2_offset_data(self), range, self.mark_class_count) or_else {}
}

base_array2_base_count_byte_range :: proc(self: ^Base_Array2) -> Range(int) {
	return {0, size_of(font_types.Uint24)}
}

base_array2_base_records_byte_range :: proc(self: ^Base_Array2) -> Range(int) {
	base_count := base_array2_base_count(self)
	start := base_array2_base_count_byte_range(self).end
	item_size := compute_size(Base_Record2, self.mark_class_count) or_else 0
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(font_types.uint24_to_u32(base_count)), item_size),
	)
	return {start, end}
}

#assert(BASE_ARRAY2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
base_array2_default :: proc() -> Base_Array2 {
	table_data, _ := font_types.table_data_make(Base_Array2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// BaseRecord2 (ISO/IEC 14496-22:2026).
//
// Its default is the zero value.
Base_Record2 :: struct {
	// Array of offsets (one per mark class) to Anchor tables. Offsets
	// are from beginning of BaseArray table, ordered by class
	// (offsets may be NULL).
	base_anchor_offsets: []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)), // Borrowed: valid until the font data is freed.
}

// Array of offsets (one per mark class) to Anchor tables. Offsets
// are from beginning of BaseArray table, ordered by class
// (offsets may be NULL).
base_record2_base_anchor_offsets :: proc(
	self: Base_Record2,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)) {
	return self.base_anchor_offsets
}

// Array of offsets (one per mark class) to Anchor tables. Offsets
// are from beginning of BaseArray table, ordered by class
// (offsets may be NULL).
//
// `data` is the parent table's `offset_data`.
base_record2_base_anchors :: proc(
	self: Base_Record2,
	data: Font_Data,
) -> Array_Of_Nullable_Offsets(Anchor_Table, font_types.Offset24, struct {}) {
	return array_of_nullable_offsets_make(Anchor_Table, self.base_anchor_offsets, data)
}

// `args` is the mark class count.
// impl(ComputeSize)
base_record2_compute_size :: proc($T: typeid, args: u16) -> (size: int, err: Read_Error) where T == Base_Record2 {
	mark_class_count := args
	return usize_saturating_mul(try_into_usize(mark_class_count), size_of(font_types.Offset24)), nil
}

// impl(FontRead)
base_record2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Base_Record2 {
	cursor := font_data_cursor(data)
	mark_class_count := args
	base_anchor_offsets := cursor_read_array(
		&cursor,
		font_types.Big_Endian(font_types.Nullable(font_types.Offset24)),
		try_into_usize(mark_class_count),
	) or_return
	return {base_anchor_offsets = base_anchor_offsets}, nil
}

// impl(FontReadAt)
base_record2_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Base_Record2 {
	return impl_font_read_at(T, data, offset, args)
}

mark_lig_pos_format2_min_byte_range :: proc(self: ^Mark_Lig_Pos_Format2) -> Range(int) {
	return {0, mark_lig_pos_format2_ligature_array_offset_byte_range(self).end}
}

mark_lig_pos_format2_min_table_bytes :: proc(self: ^Mark_Lig_Pos_Format2) -> []u8 {
	data, _ := font_data_slice(mark_lig_pos_format2_offset_data(self), mark_lig_pos_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_lig_pos_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Lig_Pos_Format2 {
	table_data := table_data_read(Mark_Lig_Pos_Format2_Fixed_Header, data, MARK_LIG_POS_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Lig_Pos_Format2_Fixed_Header :: struct {
	pos_format:               font_types.Big_Endian(u16),
	mark_coverage_offset:     font_types.Big_Endian(font_types.Offset32),
	ligature_coverage_offset: font_types.Big_Endian(font_types.Offset32),
	mark_class_count:         font_types.Big_Endian(u16),
	mark_array_offset:        font_types.Big_Endian(font_types.Offset32),
	ligature_array_offset:    font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Mark_Lig_Pos_Format2_Fixed_Header) <= MARK_LIG_POS_FORMAT2_MIN_SIZE)
#assert(align_of(Mark_Lig_Pos_Format2_Fixed_Header) == 1)

// MarkLigPosFormat2 (ISO/IEC 14496-22:2026).
Mark_Lig_Pos_Format2 :: struct {
	data: font_types.Table_Data(Mark_Lig_Pos_Format2_Fixed_Header),
}

MARK_LIG_POS_FORMAT2_FORMAT :: u16(2)

MARK_LIG_POS_FORMAT2_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
mark_lig_pos_format2_offset_data :: #force_inline proc(self: ^Mark_Lig_Pos_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
mark_lig_pos_format2_pos_format :: proc(self: ^Mark_Lig_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to markCoverage table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format2_mark_coverage_offset :: proc(self: ^Mark_Lig_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_coverage_offset)
}

// Attempt to resolve `mark_lig_pos_format2_mark_coverage_offset`.
mark_lig_pos_format2_mark_coverage :: proc(self: ^Mark_Lig_Pos_Format2) -> (value: Coverage_Table, err: Read_Error) {
	data := mark_lig_pos_format2_offset_data(self)
	return offset_resolve(mark_lig_pos_format2_mark_coverage_offset(self), Coverage_Table, data)
}

// Offset to ligatureCoverage table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format2_ligature_coverage_offset :: proc(self: ^Mark_Lig_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_coverage_offset)
}

// Attempt to resolve `mark_lig_pos_format2_ligature_coverage_offset`.
mark_lig_pos_format2_ligature_coverage :: proc(
	self: ^Mark_Lig_Pos_Format2,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := mark_lig_pos_format2_offset_data(self)
	return offset_resolve(mark_lig_pos_format2_ligature_coverage_offset(self), Coverage_Table, data)
}

// Number of defined mark classes
mark_lig_pos_format2_mark_class_count :: proc(self: ^Mark_Lig_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_class_count)
}

// Offset to MarkArray table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format2_mark_array_offset :: proc(self: ^Mark_Lig_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_array_offset)
}

// Attempt to resolve `mark_lig_pos_format2_mark_array_offset`.
mark_lig_pos_format2_mark_array :: proc(self: ^Mark_Lig_Pos_Format2) -> (value: Mark_Array2, err: Read_Error) {
	data := mark_lig_pos_format2_offset_data(self)
	return offset_resolve(mark_lig_pos_format2_mark_array_offset(self), Mark_Array2, data)
}

// Offset to LigatureArray table, from beginning of MarkLigPos
// subtable.
mark_lig_pos_format2_ligature_array_offset :: proc(self: ^Mark_Lig_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_array_offset)
}

// Attempt to resolve `mark_lig_pos_format2_ligature_array_offset`.
mark_lig_pos_format2_ligature_array :: proc(self: ^Mark_Lig_Pos_Format2) -> (value: Ligature_Array2, err: Read_Error) {
	data := mark_lig_pos_format2_offset_data(self)
	args := mark_lig_pos_format2_mark_class_count(self)
	return offset_resolve_with_args(mark_lig_pos_format2_ligature_array_offset(self), Ligature_Array2, data, args)
}

mark_lig_pos_format2_pos_format_byte_range :: proc(self: ^Mark_Lig_Pos_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

mark_lig_pos_format2_mark_coverage_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format2) -> Range(int) {
	start := mark_lig_pos_format2_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_lig_pos_format2_ligature_coverage_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format2) -> Range(int) {
	start := mark_lig_pos_format2_mark_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_lig_pos_format2_mark_class_count_byte_range :: proc(self: ^Mark_Lig_Pos_Format2) -> Range(int) {
	start := mark_lig_pos_format2_ligature_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mark_lig_pos_format2_mark_array_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format2) -> Range(int) {
	start := mark_lig_pos_format2_mark_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_lig_pos_format2_ligature_array_offset_byte_range :: proc(self: ^Mark_Lig_Pos_Format2) -> Range(int) {
	start := mark_lig_pos_format2_mark_array_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

ligature_array2_min_byte_range :: proc(self: ^Ligature_Array2) -> Range(int) {
	return {0, ligature_array2_ligature_attach_offsets_byte_range(self).end}
}

ligature_array2_min_table_bytes :: proc(self: ^Ligature_Array2) -> []u8 {
	data, _ := font_data_slice(ligature_array2_offset_data(self), ligature_array2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_array2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Array2 {
	table_data := table_data_read(Ligature_Array2_Fixed_Header, data, LIGATURE_ARRAY2_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Array2_Fixed_Header :: struct {
	ligature_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Ligature_Array2_Fixed_Header) <= LIGATURE_ARRAY2_MIN_SIZE)
#assert(align_of(Ligature_Array2_Fixed_Header) == 1)

// LigatureArray2 (ISO/IEC 14496-22:2026).
Ligature_Array2 :: struct {
	data:             font_types.Table_Data(Ligature_Array2_Fixed_Header),
	mark_class_count: u16,
}

LIGATURE_ARRAY2_MIN_SIZE :: size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
ligature_array2_offset_data :: #force_inline proc(self: ^Ligature_Array2) -> Font_Data {
	return {self.data.data}
}

// Number of LigatureAttach table offsets
ligature_array2_ligature_count :: proc(self: ^Ligature_Array2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).ligature_count)
}

// Array of offsets to LigatureAttach tables. Offsets are from
// beginning of LigatureArray2 table, ordered by ligatureCoverage
// index.
ligature_array2_ligature_attach_offsets :: proc(
	self: ^Ligature_Array2,
) -> []font_types.Big_Endian(font_types.Offset24) {
	range := ligature_array2_ligature_attach_offsets_byte_range(self)
	data := ligature_array2_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset24), range) or_else nil
}

// A dynamically resolving wrapper for `ligature_array2_ligature_attach_offsets`.
ligature_array2_ligature_attaches :: proc(
	self: ^Ligature_Array2,
) -> Array_Of_Offsets(Ligature_Attach2, font_types.Offset24, u16) {
	data := ligature_array2_offset_data(self)
	offsets := ligature_array2_ligature_attach_offsets(self)
	args := self.mark_class_count
	return array_of_offsets_make_with_args(Ligature_Attach2, offsets, data, args)
}

ligature_array2_ligature_count_byte_range :: proc(self: ^Ligature_Array2) -> Range(int) {
	return {0, size_of(font_types.Uint24)}
}

ligature_array2_ligature_attach_offsets_byte_range :: proc(self: ^Ligature_Array2) -> Range(int) {
	ligature_count := ligature_array2_ligature_count(self)
	start := ligature_array2_ligature_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(
			try_into_usize(font_types.uint24_to_u32(ligature_count)),
			size_of(font_types.Big_Endian(font_types.Offset24)),
		),
	)
	return {start, end}
}

#assert(LIGATURE_ARRAY2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature_array2_default :: proc() -> Ligature_Array2 {
	table_data, _ := font_types.table_data_make(Ligature_Array2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

ligature_attach2_min_byte_range :: proc(self: ^Ligature_Attach2) -> Range(int) {
	return {0, ligature_attach2_component_records_byte_range(self).end}
}

ligature_attach2_min_table_bytes :: proc(self: ^Ligature_Attach2) -> []u8 {
	data, _ := font_data_slice(ligature_attach2_offset_data(self), ligature_attach2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
ligature_attach2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Ligature_Attach2 {
	table_data := table_data_read(Ligature_Attach2_Fixed_Header, data, LIGATURE_ATTACH2_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Ligature_Attach2_Fixed_Header :: struct {
	component_count: font_types.Big_Endian(u16),
}

#assert(size_of(Ligature_Attach2_Fixed_Header) <= LIGATURE_ATTACH2_MIN_SIZE)
#assert(align_of(Ligature_Attach2_Fixed_Header) == 1)

// LigatureAttach2 (ISO/IEC 14496-22:2026).
Ligature_Attach2 :: struct {
	data:             font_types.Table_Data(Ligature_Attach2_Fixed_Header),
	mark_class_count: u16,
}

LIGATURE_ATTACH2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
ligature_attach2_offset_data :: #force_inline proc(self: ^Ligature_Attach2) -> Font_Data {
	return {self.data.data}
}

// Number of ComponentRecords in this ligature
ligature_attach2_component_count :: proc(self: ^Ligature_Attach2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).component_count)
}

// Array of Component records, ordered in writing direction.
ligature_attach2_component_records :: proc(self: ^Ligature_Attach2) -> Computed_Array(Component_Record2, u16) {
	range := ligature_attach2_component_records_byte_range(self)
	data := ligature_attach2_offset_data(self)
	return computed_array_make(Component_Record2, data, range, self.mark_class_count) or_else {}
}

ligature_attach2_component_count_byte_range :: proc(self: ^Ligature_Attach2) -> Range(int) {
	return {0, size_of(u16)}
}

ligature_attach2_component_records_byte_range :: proc(self: ^Ligature_Attach2) -> Range(int) {
	component_count := ligature_attach2_component_count(self)
	start := ligature_attach2_component_count_byte_range(self).end
	item_size := compute_size(Component_Record2, self.mark_class_count) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(component_count), item_size))
	return {start, end}
}

#assert(LIGATURE_ATTACH2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
ligature_attach2_default :: proc() -> Ligature_Attach2 {
	table_data, _ := font_types.table_data_make(Ligature_Attach2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// ComponentRecord2 (ISO/IEC 14496-22:2026).
//
// Its default is the zero value.
Component_Record2 :: struct {
	// Array of offsets (one per class) to Anchor tables. Offsets are
	// from beginning of LigatureAttach table, ordered by class
	// (offsets may be NULL).
	ligature_anchor_offsets: []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)), // Borrowed: valid until the font data is freed.
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of LigatureAttach table, ordered by class
// (offsets may be NULL).
component_record2_ligature_anchor_offsets :: proc(
	self: Component_Record2,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)) {
	return self.ligature_anchor_offsets
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of LigatureAttach table, ordered by class
// (offsets may be NULL).
//
// `data` is the parent table's `offset_data`.
component_record2_ligature_anchors :: proc(
	self: Component_Record2,
	data: Font_Data,
) -> Array_Of_Nullable_Offsets(Anchor_Table, font_types.Offset24, struct {}) {
	return array_of_nullable_offsets_make(Anchor_Table, self.ligature_anchor_offsets, data)
}

// `args` is the mark class count.
// impl(ComputeSize)
component_record2_compute_size :: proc(
	$T: typeid,
	args: u16,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Component_Record2 {
	mark_class_count := args
	return usize_saturating_mul(try_into_usize(mark_class_count), size_of(font_types.Offset24)), nil
}

// impl(FontRead)
component_record2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Component_Record2 {
	cursor := font_data_cursor(data)
	mark_class_count := args
	ligature_anchor_offsets := cursor_read_array(
		&cursor,
		font_types.Big_Endian(font_types.Nullable(font_types.Offset24)),
		try_into_usize(mark_class_count),
	) or_return
	return {ligature_anchor_offsets = ligature_anchor_offsets}, nil
}

// impl(FontReadAt)
component_record2_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Component_Record2 {
	return impl_font_read_at(T, data, offset, args)
}

component_record2_read :: proc(data: Font_Data, mark_class_count: u16) -> (value: Component_Record2, err: Read_Error) {
	return component_record2_read_with_args(Component_Record2, data, mark_class_count)
}

mark_mark_pos_format2_min_byte_range :: proc(self: ^Mark_Mark_Pos_Format2) -> Range(int) {
	return {0, mark_mark_pos_format2_mark2_array_offset_byte_range(self).end}
}

mark_mark_pos_format2_min_table_bytes :: proc(self: ^Mark_Mark_Pos_Format2) -> []u8 {
	data, _ := font_data_slice(mark_mark_pos_format2_offset_data(self), mark_mark_pos_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_mark_pos_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Mark_Pos_Format2 {
	table_data := table_data_read(Mark_Mark_Pos_Format2_Fixed_Header, data, MARK_MARK_POS_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Mark_Pos_Format2_Fixed_Header :: struct {
	pos_format:            font_types.Big_Endian(u16),
	mark1_coverage_offset: font_types.Big_Endian(font_types.Offset32),
	mark2_coverage_offset: font_types.Big_Endian(font_types.Offset32),
	mark_class_count:      font_types.Big_Endian(u16),
	mark1_array_offset:    font_types.Big_Endian(font_types.Offset32),
	mark2_array_offset:    font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Mark_Mark_Pos_Format2_Fixed_Header) <= MARK_MARK_POS_FORMAT2_MIN_SIZE)
#assert(align_of(Mark_Mark_Pos_Format2_Fixed_Header) == 1)

// MarkMarkPosFormat2 (ISO/IEC 14496-22:2026).
Mark_Mark_Pos_Format2 :: struct {
	data: font_types.Table_Data(Mark_Mark_Pos_Format2_Fixed_Header),
}

MARK_MARK_POS_FORMAT2_FORMAT :: u16(2)

MARK_MARK_POS_FORMAT2_MIN_SIZE ::
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32) +
	size_of(u16) +
	size_of(font_types.Offset32) +
	size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
mark_mark_pos_format2_offset_data :: #force_inline proc(self: ^Mark_Mark_Pos_Format2) -> Font_Data {
	return {self.data.data}
}

// Format identifier: format = 2
mark_mark_pos_format2_pos_format :: proc(self: ^Mark_Mark_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).pos_format)
}

// Offset to Combining Mark Coverage table, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format2_mark1_coverage_offset :: proc(self: ^Mark_Mark_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark1_coverage_offset)
}

// Attempt to resolve `mark_mark_pos_format2_mark1_coverage_offset`.
mark_mark_pos_format2_mark1_coverage :: proc(
	self: ^Mark_Mark_Pos_Format2,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := mark_mark_pos_format2_offset_data(self)
	return offset_resolve(mark_mark_pos_format2_mark1_coverage_offset(self), Coverage_Table, data)
}

// Offset to Base Mark Coverage table, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format2_mark2_coverage_offset :: proc(self: ^Mark_Mark_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark2_coverage_offset)
}

// Attempt to resolve `mark_mark_pos_format2_mark2_coverage_offset`.
mark_mark_pos_format2_mark2_coverage :: proc(
	self: ^Mark_Mark_Pos_Format2,
) -> (
	value: Coverage_Table,
	err: Read_Error,
) {
	data := mark_mark_pos_format2_offset_data(self)
	return offset_resolve(mark_mark_pos_format2_mark2_coverage_offset(self), Coverage_Table, data)
}

// Number of Combining Mark classes defined
mark_mark_pos_format2_mark_class_count :: proc(self: ^Mark_Mark_Pos_Format2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_class_count)
}

// Offset to MarkArray table for mark1, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format2_mark1_array_offset :: proc(self: ^Mark_Mark_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark1_array_offset)
}

// Attempt to resolve `mark_mark_pos_format2_mark1_array_offset`.
mark_mark_pos_format2_mark1_array :: proc(self: ^Mark_Mark_Pos_Format2) -> (value: Mark_Array2, err: Read_Error) {
	data := mark_mark_pos_format2_offset_data(self)
	return offset_resolve(mark_mark_pos_format2_mark1_array_offset(self), Mark_Array2, data)
}

// Offset to Mark2Array table for mark2, from beginning of
// MarkMarkPos subtable.
mark_mark_pos_format2_mark2_array_offset :: proc(self: ^Mark_Mark_Pos_Format2) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark2_array_offset)
}

// Attempt to resolve `mark_mark_pos_format2_mark2_array_offset`.
mark_mark_pos_format2_mark2_array :: proc(self: ^Mark_Mark_Pos_Format2) -> (value: Mark2_Array2, err: Read_Error) {
	data := mark_mark_pos_format2_offset_data(self)
	args := mark_mark_pos_format2_mark_class_count(self)
	return offset_resolve_with_args(mark_mark_pos_format2_mark2_array_offset(self), Mark2_Array2, data, args)
}

mark_mark_pos_format2_pos_format_byte_range :: proc(self: ^Mark_Mark_Pos_Format2) -> Range(int) {
	return {0, size_of(u16)}
}

mark_mark_pos_format2_mark1_coverage_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format2) -> Range(int) {
	start := mark_mark_pos_format2_pos_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_mark_pos_format2_mark2_coverage_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format2) -> Range(int) {
	start := mark_mark_pos_format2_mark1_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_mark_pos_format2_mark_class_count_byte_range :: proc(self: ^Mark_Mark_Pos_Format2) -> Range(int) {
	start := mark_mark_pos_format2_mark2_coverage_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mark_mark_pos_format2_mark1_array_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format2) -> Range(int) {
	start := mark_mark_pos_format2_mark_class_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark_mark_pos_format2_mark2_array_offset_byte_range :: proc(self: ^Mark_Mark_Pos_Format2) -> Range(int) {
	start := mark_mark_pos_format2_mark1_array_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

mark2_array2_min_byte_range :: proc(self: ^Mark2_Array2) -> Range(int) {
	return {0, mark2_array2_mark2_records_byte_range(self).end}
}

mark2_array2_min_table_bytes :: proc(self: ^Mark2_Array2) -> []u8 {
	data, _ := font_data_slice(mark2_array2_offset_data(self), mark2_array2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark2_array2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark2_Array2 {
	table_data := table_data_read(Mark2_Array2_Fixed_Header, data, MARK2_ARRAY2_MIN_SIZE) or_return
	return {data = table_data, mark_class_count = args}, nil
}

// The fields at the start of the table, which are read directly.
Mark2_Array2_Fixed_Header :: struct {
	mark2_count: font_types.Big_Endian(u16),
}

#assert(size_of(Mark2_Array2_Fixed_Header) <= MARK2_ARRAY2_MIN_SIZE)
#assert(align_of(Mark2_Array2_Fixed_Header) == 1)

// Mark2Array2 (ISO/IEC 14496-22:2026).
Mark2_Array2 :: struct {
	data:             font_types.Table_Data(Mark2_Array2_Fixed_Header),
	mark_class_count: u16,
}

MARK2_ARRAY2_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
mark2_array2_offset_data :: #force_inline proc(self: ^Mark2_Array2) -> Font_Data {
	return {self.data.data}
}

// Number of Mark2 records
mark2_array2_mark2_count :: proc(self: ^Mark2_Array2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark2_count)
}

// Array of Mark2Records, in Coverage order.
mark2_array2_mark2_records :: proc(self: ^Mark2_Array2) -> Computed_Array(Mark2_Record2, u16) {
	range := mark2_array2_mark2_records_byte_range(self)
	return computed_array_make(Mark2_Record2, mark2_array2_offset_data(self), range, self.mark_class_count) or_else {}
}

mark2_array2_mark2_count_byte_range :: proc(self: ^Mark2_Array2) -> Range(int) {
	return {0, size_of(u16)}
}

mark2_array2_mark2_records_byte_range :: proc(self: ^Mark2_Array2) -> Range(int) {
	mark2_count := mark2_array2_mark2_count(self)
	start := mark2_array2_mark2_count_byte_range(self).end
	item_size := compute_size(Mark2_Record2, self.mark_class_count) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(mark2_count), item_size))
	return {start, end}
}

#assert(MARK2_ARRAY2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
mark2_array2_default :: proc() -> Mark2_Array2 {
	table_data, _ := font_types.table_data_make(Mark2_Array2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Mark2Record2 (ISO/IEC 14496-22:2026).
//
// Its default is the zero value.
Mark2_Record2 :: struct {
	// Array of offsets (one per class) to Anchor tables. Offsets are
	// from beginning of Mark2Array table, in class order (offsets may
	// be NULL).
	mark2_anchor_offsets: []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)), // Borrowed: valid until the font data is freed.
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of Mark2Array table, in class order (offsets may
// be NULL).
mark2_record2_mark2_anchor_offsets :: proc(
	self: Mark2_Record2,
) -> []font_types.Big_Endian(font_types.Nullable(font_types.Offset24)) {
	return self.mark2_anchor_offsets
}

// Array of offsets (one per class) to Anchor tables. Offsets are
// from beginning of Mark2Array table, in class order (offsets may
// be NULL).
//
// `data` is the parent table's `offset_data`.
mark2_record2_mark2_anchors :: proc(
	self: Mark2_Record2,
	data: Font_Data,
) -> Array_Of_Nullable_Offsets(Anchor_Table, font_types.Offset24, struct {}) {
	return array_of_nullable_offsets_make(Anchor_Table, self.mark2_anchor_offsets, data)
}

// `args` is the mark class count.
// impl(ComputeSize)
mark2_record2_compute_size :: proc($T: typeid, args: u16) -> (size: int, err: Read_Error) where T == Mark2_Record2 {
	mark_class_count := args
	return usize_saturating_mul(try_into_usize(mark_class_count), size_of(font_types.Offset24)), nil
}

// impl(FontRead)
mark2_record2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark2_Record2 {
	cursor := font_data_cursor(data)
	mark_class_count := args
	mark2_anchor_offsets := cursor_read_array(
		&cursor,
		font_types.Big_Endian(font_types.Nullable(font_types.Offset24)),
		try_into_usize(mark_class_count),
	) or_return
	return {mark2_anchor_offsets = mark2_anchor_offsets}, nil
}

// impl(FontReadAt)
mark2_record2_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: u16,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark2_Record2 {
	return impl_font_read_at(T, data, offset, args)
}

mark_array2_min_byte_range :: proc(self: ^Mark_Array2) -> Range(int) {
	return {0, mark_array2_mark_records_byte_range(self).end}
}

mark_array2_min_table_bytes :: proc(self: ^Mark_Array2) -> []u8 {
	data, _ := font_data_slice(mark_array2_offset_data(self), mark_array2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mark_array2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Array2 {
	table_data := table_data_read(Mark_Array2_Fixed_Header, data, MARK_ARRAY2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mark_Array2_Fixed_Header :: struct {
	mark_count: font_types.Big_Endian(font_types.Uint24),
}

#assert(size_of(Mark_Array2_Fixed_Header) <= MARK_ARRAY2_MIN_SIZE)
#assert(align_of(Mark_Array2_Fixed_Header) == 1)

// MarkArray2 (ISO/IEC 14496-22:2026).
Mark_Array2 :: struct {
	data: font_types.Table_Data(Mark_Array2_Fixed_Header),
}

MARK_ARRAY2_MIN_SIZE :: size_of(font_types.Uint24)

// The table's data, from whose start its offsets count.
mark_array2_offset_data :: #force_inline proc(self: ^Mark_Array2) -> Font_Data {
	return {self.data.data}
}

// Number of MarkRecords
mark_array2_mark_count :: proc(self: ^Mark_Array2) -> font_types.Uint24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).mark_count)
}

// Array of MarkRecords, ordered by corresponding glyphs in the
// associated mark Coverage table.
mark_array2_mark_records :: proc(self: ^Mark_Array2) -> []Mark_Record2 {
	range := mark_array2_mark_records_byte_range(self)
	return font_data_read_array(mark_array2_offset_data(self), Mark_Record2, range) or_else nil
}

mark_array2_mark_count_byte_range :: proc(self: ^Mark_Array2) -> Range(int) {
	return {0, size_of(font_types.Uint24)}
}

mark_array2_mark_records_byte_range :: proc(self: ^Mark_Array2) -> Range(int) {
	mark_count := mark_array2_mark_count(self)
	start := mark_array2_mark_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(font_types.uint24_to_u32(mark_count)), size_of(Mark_Record2)),
	)
	return {start, end}
}

#assert(MARK_ARRAY2_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
mark_array2_default :: proc() -> Mark_Array2 {
	table_data, _ := font_types.table_data_make(Mark_Array2_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// MarkRecord2 (ISO/IEC 14496-22:2026).
Mark_Record2 :: struct {
	// Class defined for the associated mark.
	mark_class:         font_types.Big_Endian(u16),
	// Offset to Anchor table, from beginning of MarkArray table.
	mark_anchor_offset: font_types.Big_Endian(font_types.Offset24),
}

#assert(size_of(Mark_Record2) == size_of(u16) + size_of(font_types.Offset24))
#assert(align_of(Mark_Record2) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Mark_Record2))

// Class defined for the associated mark.
mark_record2_mark_class :: proc(self: Mark_Record2) -> u16 {
	return font_types.big_endian_get(self.mark_class)
}

// Offset to Anchor table, from beginning of MarkArray table.
mark_record2_mark_anchor_offset :: proc(self: Mark_Record2) -> font_types.Offset24 {
	return font_types.big_endian_get(self.mark_anchor_offset)
}

// Offset to Anchor table, from beginning of MarkArray table.
//
// `data` is the parent table's `offset_data`.
mark_record2_mark_anchor :: proc(self: Mark_Record2, data: Font_Data) -> (value: Anchor_Table, err: Read_Error) {
	return offset_resolve(mark_record2_mark_anchor_offset(self), Anchor_Table, data)
}

// MarkBasePos (ISO/IEC 14496-22:2026).
//
// Its default is `mark_base_pos_default`, a format 1 table, not the zero value.
Mark_Base_Pos :: union #no_nil {
	Mark_Base_Pos_Format1,
	Mark_Base_Pos_Format2,
}

mark_base_pos_default :: proc() -> Mark_Base_Pos {
	return mark_base_pos_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
mark_base_pos_offset_data :: proc(self: ^Mark_Base_Pos) -> Font_Data {
	switch &item in self {
	case Mark_Base_Pos_Format1:
		return mark_base_pos_format1_offset_data(&item)
	case Mark_Base_Pos_Format2:
		return mark_base_pos_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
mark_base_pos_pos_format :: proc(self: ^Mark_Base_Pos) -> u16 {
	switch &item in self {
	case Mark_Base_Pos_Format1:
		return mark_base_pos_format1_pos_format(&item)
	case Mark_Base_Pos_Format2:
		return mark_base_pos_format2_pos_format(&item)
	}
	return 0
}

// Number of classes defined for marks
mark_base_pos_mark_class_count :: proc(self: ^Mark_Base_Pos) -> u16 {
	switch &item in self {
	case Mark_Base_Pos_Format1:
		return mark_base_pos_format1_mark_class_count(&item)
	case Mark_Base_Pos_Format2:
		return mark_base_pos_format2_mark_class_count(&item)
	}
	return 0
}

// impl(FontRead)
mark_base_pos_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Base_Pos {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case MARK_BASE_POS_FORMAT1_FORMAT:
		return font_read_read(Mark_Base_Pos_Format1, data) or_return, nil
	case MARK_BASE_POS_FORMAT2_FORMAT:
		return font_read_read(Mark_Base_Pos_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

mark_base_pos_min_byte_range :: proc(self: ^Mark_Base_Pos) -> Range(int) {
	switch &item in self {
	case Mark_Base_Pos_Format1:
		return mark_base_pos_format1_min_byte_range(&item)
	case Mark_Base_Pos_Format2:
		return mark_base_pos_format2_min_byte_range(&item)
	}
	return {}
}

mark_base_pos_min_table_bytes :: proc(self: ^Mark_Base_Pos) -> []u8 {
	switch &item in self {
	case Mark_Base_Pos_Format1:
		return mark_base_pos_format1_min_table_bytes(&item)
	case Mark_Base_Pos_Format2:
		return mark_base_pos_format2_min_table_bytes(&item)
	}
	return nil
}

// MarkLigPos (ISO/IEC 14496-22:2026).
//
// Its default is `mark_lig_pos_default`, a format 1 table, not the zero value.
Mark_Lig_Pos :: union #no_nil {
	Mark_Lig_Pos_Format1,
	Mark_Lig_Pos_Format2,
}

mark_lig_pos_default :: proc() -> Mark_Lig_Pos {
	return mark_lig_pos_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
mark_lig_pos_offset_data :: proc(self: ^Mark_Lig_Pos) -> Font_Data {
	switch &item in self {
	case Mark_Lig_Pos_Format1:
		return mark_lig_pos_format1_offset_data(&item)
	case Mark_Lig_Pos_Format2:
		return mark_lig_pos_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
mark_lig_pos_pos_format :: proc(self: ^Mark_Lig_Pos) -> u16 {
	switch &item in self {
	case Mark_Lig_Pos_Format1:
		return mark_lig_pos_format1_pos_format(&item)
	case Mark_Lig_Pos_Format2:
		return mark_lig_pos_format2_pos_format(&item)
	}
	return 0
}

// Number of defined mark classes
mark_lig_pos_mark_class_count :: proc(self: ^Mark_Lig_Pos) -> u16 {
	switch &item in self {
	case Mark_Lig_Pos_Format1:
		return mark_lig_pos_format1_mark_class_count(&item)
	case Mark_Lig_Pos_Format2:
		return mark_lig_pos_format2_mark_class_count(&item)
	}
	return 0
}

// impl(FontRead)
mark_lig_pos_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Lig_Pos {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case MARK_LIG_POS_FORMAT1_FORMAT:
		return font_read_read(Mark_Lig_Pos_Format1, data) or_return, nil
	case MARK_LIG_POS_FORMAT2_FORMAT:
		return font_read_read(Mark_Lig_Pos_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

mark_lig_pos_min_byte_range :: proc(self: ^Mark_Lig_Pos) -> Range(int) {
	switch &item in self {
	case Mark_Lig_Pos_Format1:
		return mark_lig_pos_format1_min_byte_range(&item)
	case Mark_Lig_Pos_Format2:
		return mark_lig_pos_format2_min_byte_range(&item)
	}
	return {}
}

mark_lig_pos_min_table_bytes :: proc(self: ^Mark_Lig_Pos) -> []u8 {
	switch &item in self {
	case Mark_Lig_Pos_Format1:
		return mark_lig_pos_format1_min_table_bytes(&item)
	case Mark_Lig_Pos_Format2:
		return mark_lig_pos_format2_min_table_bytes(&item)
	}
	return nil
}

// MarkMarkPos (ISO/IEC 14496-22:2026).
//
// Its default is `mark_mark_pos_default`, a format 1 table, not the zero value.
Mark_Mark_Pos :: union #no_nil {
	Mark_Mark_Pos_Format1,
	Mark_Mark_Pos_Format2,
}

mark_mark_pos_default :: proc() -> Mark_Mark_Pos {
	return mark_mark_pos_format1_default()
}

// Return the `Font_Data` used to resolve offsets for this table.
mark_mark_pos_offset_data :: proc(self: ^Mark_Mark_Pos) -> Font_Data {
	switch &item in self {
	case Mark_Mark_Pos_Format1:
		return mark_mark_pos_format1_offset_data(&item)
	case Mark_Mark_Pos_Format2:
		return mark_mark_pos_format2_offset_data(&item)
	}
	return {}
}

// Format identifier: format = 1
mark_mark_pos_pos_format :: proc(self: ^Mark_Mark_Pos) -> u16 {
	switch &item in self {
	case Mark_Mark_Pos_Format1:
		return mark_mark_pos_format1_pos_format(&item)
	case Mark_Mark_Pos_Format2:
		return mark_mark_pos_format2_pos_format(&item)
	}
	return 0
}

// Number of Combining Mark classes defined
mark_mark_pos_mark_class_count :: proc(self: ^Mark_Mark_Pos) -> u16 {
	switch &item in self {
	case Mark_Mark_Pos_Format1:
		return mark_mark_pos_format1_mark_class_count(&item)
	case Mark_Mark_Pos_Format2:
		return mark_mark_pos_format2_mark_class_count(&item)
	}
	return 0
}

// impl(FontRead)
mark_mark_pos_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mark_Mark_Pos {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case MARK_MARK_POS_FORMAT1_FORMAT:
		return font_read_read(Mark_Mark_Pos_Format1, data) or_return, nil
	case MARK_MARK_POS_FORMAT2_FORMAT:
		return font_read_read(Mark_Mark_Pos_Format2, data) or_return, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

mark_mark_pos_min_byte_range :: proc(self: ^Mark_Mark_Pos) -> Range(int) {
	switch &item in self {
	case Mark_Mark_Pos_Format1:
		return mark_mark_pos_format1_min_byte_range(&item)
	case Mark_Mark_Pos_Format2:
		return mark_mark_pos_format2_min_byte_range(&item)
	}
	return {}
}

mark_mark_pos_min_table_bytes :: proc(self: ^Mark_Mark_Pos) -> []u8 {
	switch &item in self {
	case Mark_Mark_Pos_Format1:
		return mark_mark_pos_format1_min_table_bytes(&item)
	case Mark_Mark_Pos_Format2:
		return mark_mark_pos_format2_min_table_bytes(&item)
	}
	return nil
}

// ---- The subtables of a lookup ----

// The subtables from a GPOS lookup.
//
// This type is a convenience that removes the need to dig into the
// `Position_Lookup` union in order to access subtables, and it also abstracts
// away the distinction between extension and non-extension lookups.
Position_Subtables :: union #no_nil {
	Position_Subtables_Single,
	Position_Subtables_Pair,
	Position_Subtables_Cursive,
	Position_Subtables_Mark_To_Base,
	Position_Subtables_Mark_To_Lig,
	Position_Subtables_Mark_To_Mark,
	Position_Subtables_Contextual,
	Position_Subtables_Chain_Contextual,
	Position_Subtables_Empty_Extension,
}

Position_Subtables_Single :: Subtables(Single_Pos, Extension_Pos_Format1(Single_Pos))

Position_Subtables_Pair :: Subtables(Pair_Pos, Extension_Pos_Format1(Pair_Pos))

Position_Subtables_Cursive :: Subtables(Cursive_Pos, Extension_Pos_Format1(Cursive_Pos))

Position_Subtables_Mark_To_Base :: Subtables(Mark_Base_Pos, Extension_Pos_Format1(Mark_Base_Pos))

Position_Subtables_Mark_To_Lig :: Subtables(Mark_Lig_Pos, Extension_Pos_Format1(Mark_Lig_Pos))

Position_Subtables_Mark_To_Mark :: Subtables(Mark_Mark_Pos, Extension_Pos_Format1(Mark_Mark_Pos))

Position_Subtables_Contextual :: Subtables(Position_Sequence_Context, Extension_Pos_Format1(Position_Sequence_Context))

Position_Subtables_Chain_Contextual :: Subtables(Position_Chain_Context, Extension_Pos_Format1(Position_Chain_Context))

// An extension lookup did not have any subtables
Position_Subtables_Empty_Extension :: struct {}

// Return the subtables for this lookup.
//
// This method handles both extension and non-extension lookups, and saves
// the caller needing to dig into the `Position_Lookup` union itself.
position_lookup_subtables :: proc(self: ^Position_Lookup) -> (value: Position_Subtables, err: Read_Error) {
	raw_lookup := position_lookup_of_unit_type(self)
	offsets := layout_lookup_subtable_offsets(&raw_lookup)
	data := layout_lookup_offset_data(&raw_lookup)
	switch other := layout_lookup_lookup_type(&raw_lookup); other {
	case 1:
		return subtables_make(Single_Pos, Extension_Pos_Format1(Single_Pos), offsets, data), nil
	case 2:
		return subtables_make(Pair_Pos, Extension_Pos_Format1(Pair_Pos), offsets, data), nil
	case 3:
		return subtables_make(Cursive_Pos, Extension_Pos_Format1(Cursive_Pos), offsets, data), nil
	case 4:
		return subtables_make(Mark_Base_Pos, Extension_Pos_Format1(Mark_Base_Pos), offsets, data), nil
	case 5:
		return subtables_make(Mark_Lig_Pos, Extension_Pos_Format1(Mark_Lig_Pos), offsets, data), nil
	case 6:
		return subtables_make(Mark_Mark_Pos, Extension_Pos_Format1(Mark_Mark_Pos), offsets, data), nil
	case 7:
		return subtables_make(
				Position_Sequence_Context,
				Extension_Pos_Format1(Position_Sequence_Context),
				offsets,
				data,
			),
			nil
	case 8:
		return subtables_make(Position_Chain_Context, Extension_Pos_Format1(Position_Chain_Context), offsets, data),
			nil
	case 9:
		// look through subtable offsets to try and find a lookup type.
		// this is robust in the case where the first subtable offset is
		// malformed, but a later one is okay.
		lookup_type: u16
		found := false
		for off in offsets {
			ext, ext_err := offset_resolve(font_types.big_endian_get(off), Extension_Pos_Format1(struct {}), data)
			if ext_err == nil {
				lookup_type = extension_pos_format1_extension_lookup_type(&ext)
				found = true
				break
			}
		}
		if !found {
			return Position_Subtables_Empty_Extension{}, nil
		}

		switch lookup_type {
		case 1:
			return subtables_make_extension(Single_Pos, Extension_Pos_Format1(Single_Pos), offsets, data), nil
		case 2:
			return subtables_make_extension(Pair_Pos, Extension_Pos_Format1(Pair_Pos), offsets, data), nil
		case 3:
			return subtables_make_extension(Cursive_Pos, Extension_Pos_Format1(Cursive_Pos), offsets, data), nil
		case 4:
			return subtables_make_extension(Mark_Base_Pos, Extension_Pos_Format1(Mark_Base_Pos), offsets, data), nil
		case 5:
			return subtables_make_extension(Mark_Lig_Pos, Extension_Pos_Format1(Mark_Lig_Pos), offsets, data), nil
		case 6:
			return subtables_make_extension(Mark_Mark_Pos, Extension_Pos_Format1(Mark_Mark_Pos), offsets, data), nil
		case 7:
			return subtables_make_extension(
					Position_Sequence_Context,
					Extension_Pos_Format1(Position_Sequence_Context),
					offsets,
					data,
				),
				nil
		case 8:
			return subtables_make_extension(
					Position_Chain_Context,
					Extension_Pos_Format1(Position_Chain_Context),
					offsets,
					data,
				),
				nil
		case:
			return {}, Read_Error_Invalid_Format(i64(lookup_type))
		}
	case:
		return {}, Read_Error_Invalid_Format(i64(other))
	}
}
