package mln_third_party_read_fonts

// `Aat_Lookup` is the lookup table of Apple's layout tables; `Layout_Lookup` is
// that of 'GSUB' and 'GPOS'.

import font_types "mln:third_party/font_types"

// Lookup tables provide a way of looking up information about a glyph index.
// The different cmap subtable formats.
Aat_Lookup :: union #no_nil {
	Lookup0,
	Lookup2,
	Lookup4,
	Lookup6,
	Lookup8,
	Lookup10,
}

// Return the `Font_Data` used to resolve offsets for this table.
aat_lookup_offset_data :: proc(self: ^Aat_Lookup) -> Font_Data {
	switch &item in self^ {
	case Lookup0:
		return lookup0_offset_data(&item)
	case Lookup2:
		return lookup2_offset_data(&item)
	case Lookup4:
		return lookup4_offset_data(&item)
	case Lookup6:
		return lookup6_offset_data(&item)
	case Lookup8:
		return lookup8_offset_data(&item)
	case Lookup10:
		return lookup10_offset_data(&item)
	}
	return {}
}

// Format number is set to 0.
aat_lookup_format :: proc(self: ^Aat_Lookup) -> u16 {
	switch &item in self^ {
	case Lookup0:
		return lookup0_format(&item)
	case Lookup2:
		return lookup2_format(&item)
	case Lookup4:
		return lookup4_format(&item)
	case Lookup6:
		return lookup6_format(&item)
	case Lookup8:
		return lookup8_format(&item)
	case Lookup10:
		return lookup10_format(&item)
	}
	return 0
}

// impl(FontRead)
aat_lookup_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Aat_Lookup {
	format := font_data_read_at(data, u16, 0) or_return
	switch format {
	case LOOKUP0_FORMAT:
		lookup := font_read_read(Lookup0, data) or_return
		return lookup, nil
	case LOOKUP2_FORMAT:
		lookup := font_read_read(Lookup2, data) or_return
		return lookup, nil
	case LOOKUP4_FORMAT:
		lookup := font_read_read(Lookup4, data) or_return
		return lookup, nil
	case LOOKUP6_FORMAT:
		lookup := font_read_read(Lookup6, data) or_return
		return lookup, nil
	case LOOKUP8_FORMAT:
		lookup := font_read_read(Lookup8, data) or_return
		return lookup, nil
	case LOOKUP10_FORMAT:
		lookup := font_read_read(Lookup10, data) or_return
		return lookup, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

aat_lookup_min_byte_range :: proc(self: ^Aat_Lookup) -> Range(int) {
	switch &item in self^ {
	case Lookup0:
		return lookup0_min_byte_range(&item)
	case Lookup2:
		return lookup2_min_byte_range(&item)
	case Lookup4:
		return lookup4_min_byte_range(&item)
	case Lookup6:
		return lookup6_min_byte_range(&item)
	case Lookup8:
		return lookup8_min_byte_range(&item)
	case Lookup10:
		return lookup10_min_byte_range(&item)
	}
	return {}
}

aat_lookup_min_table_bytes :: proc(self: ^Aat_Lookup) -> []u8 {
	switch &item in self^ {
	case Lookup0:
		return lookup0_min_table_bytes(&item)
	case Lookup2:
		return lookup2_min_table_bytes(&item)
	case Lookup4:
		return lookup4_min_table_bytes(&item)
	case Lookup6:
		return lookup6_min_table_bytes(&item)
	case Lookup8:
		return lookup8_min_table_bytes(&item)
	case Lookup10:
		return lookup10_min_table_bytes(&item)
	}
	return nil
}

LOOKUP0_FORMAT :: u16(0)

lookup0_min_byte_range :: proc(self: ^Lookup0) -> Range(int) {
	return {0, lookup0_values_data_byte_range(self).end}
}

lookup0_min_table_bytes :: proc(self: ^Lookup0) -> []u8 {
	data, _ := font_data_slice(lookup0_offset_data(self), lookup0_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup0_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup0 {
	table_data := table_data_read(Lookup0_Fixed_Header, data, LOOKUP0_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup0_Fixed_Header :: struct {
	format: font_types.Big_Endian(u16),
}

#assert(size_of(Lookup0_Fixed_Header) <= LOOKUP0_MIN_SIZE)
#assert(align_of(Lookup0_Fixed_Header) == 1)

// Simple array format. The lookup data is an array of lookup values, indexed
// by glyph index.
Lookup0 :: struct {
	data: font_types.Table_Data(Lookup0_Fixed_Header),
}

LOOKUP0_MIN_SIZE :: size_of(u16)

// The table's data, from whose start its offsets count.
lookup0_offset_data :: #force_inline proc(self: ^Lookup0) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 0.
lookup0_format :: proc(self: ^Lookup0) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Values, indexed by glyph index.
lookup0_values_data :: proc(self: ^Lookup0) -> []u8 {
	range := lookup0_values_data_byte_range(self)
	return font_data_read_array(lookup0_offset_data(self), u8, range) or_else nil
}

lookup0_format_byte_range :: proc(self: ^Lookup0) -> Range(int) {
	return {0, size_of(u16)}
}

lookup0_values_data_byte_range :: proc(self: ^Lookup0) -> Range(int) {
	start := lookup0_format_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(lookup0_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(LOOKUP0_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

LOOKUP2_FORMAT :: u16(2)

lookup2_min_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	return {0, lookup2_segments_data_byte_range(self).end}
}

lookup2_min_table_bytes :: proc(self: ^Lookup2) -> []u8 {
	data, _ := font_data_slice(lookup2_offset_data(self), lookup2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup2 {
	table_data := table_data_read(Lookup2_Fixed_Header, data, LOOKUP2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup2_Fixed_Header :: struct {
	format:         font_types.Big_Endian(u16),
	unit_size:      font_types.Big_Endian(u16),
	n_units:        font_types.Big_Endian(u16),
	search_range:   font_types.Big_Endian(u16),
	entry_selector: font_types.Big_Endian(u16),
	range_shift:    font_types.Big_Endian(u16),
}

#assert(size_of(Lookup2_Fixed_Header) <= LOOKUP2_MIN_SIZE)
#assert(align_of(Lookup2_Fixed_Header) == 1)

// Segment single format. Each non-overlapping segment has a single lookup
// value that applies to all glyphs in the segment. A segment is defined as
// a contiguous range of glyph indexes.
Lookup2 :: struct {
	data: font_types.Table_Data(Lookup2_Fixed_Header),
}

LOOKUP2_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
lookup2_offset_data :: #force_inline proc(self: ^Lookup2) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 2.
lookup2_format :: proc(self: ^Lookup2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Size of a lookup unit for this search in bytes.
lookup2_unit_size :: proc(self: ^Lookup2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).unit_size)
}

// Number of units of the preceding size to be searched.
lookup2_n_units :: proc(self: ^Lookup2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_units)
}

// The value of unitSize times the largest power of 2 that is less than or equal to the value of nUnits.
lookup2_search_range :: proc(self: ^Lookup2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).search_range)
}

// The log base 2 of the largest power of 2 less than or equal to the value of nUnits.
lookup2_entry_selector :: proc(self: ^Lookup2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_selector)
}

// The value of unitSize times the difference of the value of nUnits minus the largest power of 2 less than or equal to the value of nUnits.
lookup2_range_shift :: proc(self: ^Lookup2) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_shift)
}

// Segments.
lookup2_segments_data :: proc(self: ^Lookup2) -> []u8 {
	range := lookup2_segments_data_byte_range(self)
	return font_data_read_array(lookup2_offset_data(self), u8, range) or_else nil
}

lookup2_format_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	return {0, size_of(u16)}
}

lookup2_unit_size_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	start := lookup2_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup2_n_units_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	start := lookup2_unit_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup2_search_range_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	start := lookup2_n_units_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup2_entry_selector_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	start := lookup2_search_range_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup2_range_shift_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	start := lookup2_entry_selector_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup2_segments_data_byte_range :: proc(self: ^Lookup2) -> Range(int) {
	unit_size := lookup2_unit_size(self)
	n_units := lookup2_n_units(self)
	start := lookup2_range_shift_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_add_multiply(unit_size, 0, n_units), size_of(u8)),
	)
	return {start, end}
}

LOOKUP4_FORMAT :: u16(4)

lookup4_min_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	return {0, lookup4_segments_byte_range(self).end}
}

lookup4_min_table_bytes :: proc(self: ^Lookup4) -> []u8 {
	data, _ := font_data_slice(lookup4_offset_data(self), lookup4_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup4_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup4 {
	table_data := table_data_read(Lookup4_Fixed_Header, data, LOOKUP4_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup4_Fixed_Header :: struct {
	format:         font_types.Big_Endian(u16),
	unit_size:      font_types.Big_Endian(u16),
	n_units:        font_types.Big_Endian(u16),
	search_range:   font_types.Big_Endian(u16),
	entry_selector: font_types.Big_Endian(u16),
	range_shift:    font_types.Big_Endian(u16),
}

#assert(size_of(Lookup4_Fixed_Header) <= LOOKUP4_MIN_SIZE)
#assert(align_of(Lookup4_Fixed_Header) == 1)

// Segment array format. A segment mapping is performed (as with Format 2),
// but instead of a single lookup value for all the glyphs in the segment,
// each glyph in the segment gets its own separate lookup value.
Lookup4 :: struct {
	data: font_types.Table_Data(Lookup4_Fixed_Header),
}

LOOKUP4_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
lookup4_offset_data :: #force_inline proc(self: ^Lookup4) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 4.
lookup4_format :: proc(self: ^Lookup4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Size of a lookup unit for this search in bytes.
lookup4_unit_size :: proc(self: ^Lookup4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).unit_size)
}

// Number of units of the preceding size to be searched.
lookup4_n_units :: proc(self: ^Lookup4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_units)
}

// The value of unitSize times the largest power of 2 that is less than or equal to the value of nUnits.
lookup4_search_range :: proc(self: ^Lookup4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).search_range)
}

// The log base 2 of the largest power of 2 less than or equal to the value of nUnits.
lookup4_entry_selector :: proc(self: ^Lookup4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_selector)
}

// The value of unitSize times the difference of the value of nUnits minus the largest power of 2 less than or equal to the value of nUnits.
lookup4_range_shift :: proc(self: ^Lookup4) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_shift)
}

// Segments.
lookup4_segments :: proc(self: ^Lookup4) -> []Lookup_Segment4 {
	range := lookup4_segments_byte_range(self)
	return font_data_read_array(lookup4_offset_data(self), Lookup_Segment4, range) or_else nil
}

lookup4_format_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	return {0, size_of(u16)}
}

lookup4_unit_size_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	start := lookup4_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup4_n_units_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	start := lookup4_unit_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup4_search_range_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	start := lookup4_n_units_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup4_entry_selector_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	start := lookup4_search_range_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup4_range_shift_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	start := lookup4_entry_selector_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup4_segments_byte_range :: proc(self: ^Lookup4) -> Range(int) {
	n_units := lookup4_n_units(self)
	start := lookup4_range_shift_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_units), size_of(Lookup_Segment4)))
	return {start, end}
}

// Lookup segment for format 4.
Lookup_Segment4 :: struct {
	// Last glyph index in this segment.
	last_glyph:   font_types.Big_Endian(u16),
	// First glyph index in this segment.
	first_glyph:  font_types.Big_Endian(u16),
	// A 16-bit offset from the start of the table to the data.
	value_offset: font_types.Big_Endian(u16),
}

#assert(size_of(Lookup_Segment4) == size_of(u16) + size_of(u16) + size_of(u16))
#assert(align_of(Lookup_Segment4) == 1)

// Last glyph index in this segment.
lookup_segment4_last_glyph :: proc(self: Lookup_Segment4) -> u16 {
	return font_types.big_endian_get(self.last_glyph)
}

// First glyph index in this segment.
lookup_segment4_first_glyph :: proc(self: Lookup_Segment4) -> u16 {
	return font_types.big_endian_get(self.first_glyph)
}

// A 16-bit offset from the start of the table to the data.
lookup_segment4_value_offset :: proc(self: Lookup_Segment4) -> u16 {
	return font_types.big_endian_get(self.value_offset)
}

LOOKUP6_FORMAT :: u16(6)

lookup6_min_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	return {0, lookup6_entries_data_byte_range(self).end}
}

lookup6_min_table_bytes :: proc(self: ^Lookup6) -> []u8 {
	data, _ := font_data_slice(lookup6_offset_data(self), lookup6_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup6_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup6 {
	table_data := table_data_read(Lookup6_Fixed_Header, data, LOOKUP6_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup6_Fixed_Header :: struct {
	format:         font_types.Big_Endian(u16),
	unit_size:      font_types.Big_Endian(u16),
	n_units:        font_types.Big_Endian(u16),
	search_range:   font_types.Big_Endian(u16),
	entry_selector: font_types.Big_Endian(u16),
	range_shift:    font_types.Big_Endian(u16),
}

#assert(size_of(Lookup6_Fixed_Header) <= LOOKUP6_MIN_SIZE)
#assert(align_of(Lookup6_Fixed_Header) == 1)

// Single table format. The lookup data is a sorted list of
// <glyph index,lookup value> pairs.
Lookup6 :: struct {
	data: font_types.Table_Data(Lookup6_Fixed_Header),
}

LOOKUP6_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
lookup6_offset_data :: #force_inline proc(self: ^Lookup6) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 6.
lookup6_format :: proc(self: ^Lookup6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Size of a lookup unit for this search in bytes.
lookup6_unit_size :: proc(self: ^Lookup6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).unit_size)
}

// Number of units of the preceding size to be searched.
lookup6_n_units :: proc(self: ^Lookup6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_units)
}

// The value of unitSize times the largest power of 2 that is less than or equal to the value of nUnits.
lookup6_search_range :: proc(self: ^Lookup6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).search_range)
}

// The log base 2 of the largest power of 2 less than or equal to the value of nUnits.
lookup6_entry_selector :: proc(self: ^Lookup6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_selector)
}

// The value of unitSize times the difference of the value of nUnits minus the largest power of 2 less than or equal to the value of nUnits.
lookup6_range_shift :: proc(self: ^Lookup6) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).range_shift)
}

// Values, indexed by glyph index.
lookup6_entries_data :: proc(self: ^Lookup6) -> []u8 {
	range := lookup6_entries_data_byte_range(self)
	return font_data_read_array(lookup6_offset_data(self), u8, range) or_else nil
}

lookup6_format_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	return {0, size_of(u16)}
}

lookup6_unit_size_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	start := lookup6_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup6_n_units_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	start := lookup6_unit_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup6_search_range_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	start := lookup6_n_units_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup6_entry_selector_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	start := lookup6_search_range_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup6_range_shift_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	start := lookup6_entry_selector_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup6_entries_data_byte_range :: proc(self: ^Lookup6) -> Range(int) {
	unit_size := lookup6_unit_size(self)
	n_units := lookup6_n_units(self)
	start := lookup6_range_shift_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_add_multiply(unit_size, 0, n_units), size_of(u8)),
	)
	return {start, end}
}

LOOKUP8_FORMAT :: u16(8)

lookup8_min_byte_range :: proc(self: ^Lookup8) -> Range(int) {
	return {0, lookup8_value_array_byte_range(self).end}
}

lookup8_min_table_bytes :: proc(self: ^Lookup8) -> []u8 {
	data, _ := font_data_slice(lookup8_offset_data(self), lookup8_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup8_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup8 {
	table_data := table_data_read(Lookup8_Fixed_Header, data, LOOKUP8_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup8_Fixed_Header :: struct {
	format:      font_types.Big_Endian(u16),
	first_glyph: font_types.Big_Endian(u16),
	glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Lookup8_Fixed_Header) <= LOOKUP8_MIN_SIZE)
#assert(align_of(Lookup8_Fixed_Header) == 1)

// Trimmed array format. The lookup data is a simple trimmed array
// indexed by glyph index.
Lookup8 :: struct {
	data: font_types.Table_Data(Lookup8_Fixed_Header),
}

LOOKUP8_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
lookup8_offset_data :: #force_inline proc(self: ^Lookup8) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 8.
lookup8_format :: proc(self: ^Lookup8) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// First glyph index included in the trimmed array.
lookup8_first_glyph :: proc(self: ^Lookup8) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).first_glyph)
}

// Total number of glyphs (equivalent to the last glyph minus the value
// of firstGlyph plus 1).
lookup8_glyph_count :: proc(self: ^Lookup8) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// The lookup values (indexed by the glyph index minus the value of
// firstGlyph). Entries in the value array must be two bytes.
lookup8_value_array :: proc(self: ^Lookup8) -> []font_types.Big_Endian(u16) {
	range := lookup8_value_array_byte_range(self)
	return font_data_read_array(lookup8_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

lookup8_format_byte_range :: proc(self: ^Lookup8) -> Range(int) {
	return {0, size_of(u16)}
}

lookup8_first_glyph_byte_range :: proc(self: ^Lookup8) -> Range(int) {
	start := lookup8_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup8_glyph_count_byte_range :: proc(self: ^Lookup8) -> Range(int) {
	start := lookup8_first_glyph_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup8_value_array_byte_range :: proc(self: ^Lookup8) -> Range(int) {
	glyph_count := lookup8_glyph_count(self)
	start := lookup8_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(glyph_count), size_of(font_types.Big_Endian(u16))),
	)
	return {start, end}
}

LOOKUP10_FORMAT :: u16(10)

lookup10_min_byte_range :: proc(self: ^Lookup10) -> Range(int) {
	return {0, lookup10_values_data_byte_range(self).end}
}

lookup10_min_table_bytes :: proc(self: ^Lookup10) -> []u8 {
	data, _ := font_data_slice(lookup10_offset_data(self), lookup10_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
lookup10_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Lookup10 {
	table_data := table_data_read(Lookup10_Fixed_Header, data, LOOKUP10_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Lookup10_Fixed_Header :: struct {
	format:      font_types.Big_Endian(u16),
	unit_size:   font_types.Big_Endian(u16),
	first_glyph: font_types.Big_Endian(u16),
	glyph_count: font_types.Big_Endian(u16),
}

#assert(size_of(Lookup10_Fixed_Header) <= LOOKUP10_MIN_SIZE)
#assert(align_of(Lookup10_Fixed_Header) == 1)

// Trimmed array format. The lookup data is a simple trimmed array
// indexed by glyph index.
Lookup10 :: struct {
	data: font_types.Table_Data(Lookup10_Fixed_Header),
}

LOOKUP10_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
lookup10_offset_data :: #force_inline proc(self: ^Lookup10) -> Font_Data {
	return {self.data.data}
}

// Format number is set to 10.
lookup10_format :: proc(self: ^Lookup10) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Size of a lookup unit for this lookup table in bytes. Allowed values
// are 1, 2, 4, and 8.
lookup10_unit_size :: proc(self: ^Lookup10) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).unit_size)
}

// First glyph index included in the trimmed array.
lookup10_first_glyph :: proc(self: ^Lookup10) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).first_glyph)
}

// Total number of glyphs (equivalent to the last glyph minus the value
// of firstGlyph plus 1).
lookup10_glyph_count :: proc(self: ^Lookup10) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_count)
}

// The lookup values (indexed by the glyph index minus the value of
// firstGlyph).
lookup10_values_data :: proc(self: ^Lookup10) -> []u8 {
	range := lookup10_values_data_byte_range(self)
	return font_data_read_array(lookup10_offset_data(self), u8, range) or_else nil
}

lookup10_format_byte_range :: proc(self: ^Lookup10) -> Range(int) {
	return {0, size_of(u16)}
}

lookup10_unit_size_byte_range :: proc(self: ^Lookup10) -> Range(int) {
	start := lookup10_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup10_first_glyph_byte_range :: proc(self: ^Lookup10) -> Range(int) {
	start := lookup10_unit_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup10_glyph_count_byte_range :: proc(self: ^Lookup10) -> Range(int) {
	start := lookup10_first_glyph_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

lookup10_values_data_byte_range :: proc(self: ^Lookup10) -> Range(int) {
	glyph_count := lookup10_glyph_count(self)
	unit_size := lookup10_unit_size(self)
	start := lookup10_glyph_count_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(transforms_add_multiply(glyph_count, 0, unit_size), size_of(u8)),
	)
	return {start, end}
}

// impl(FontRead)
state_header_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	State_Header {
	table_data := table_data_read(State_Header_Fixed_Header, data, STATE_HEADER_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
State_Header_Fixed_Header :: struct {
	state_size:         font_types.Big_Endian(u16),
	class_table_offset: font_types.Big_Endian(font_types.Offset16),
	state_array_offset: font_types.Big_Endian(font_types.Offset16),
	entry_table_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(State_Header_Fixed_Header) <= STATE_HEADER_MIN_SIZE)
#assert(align_of(State_Header_Fixed_Header) == 1)

// Header for a state table.
State_Header :: struct {
	data: font_types.Table_Data(State_Header_Fixed_Header),
}

STATE_HEADER_MIN_SIZE ::
	size_of(u16) + size_of(font_types.Offset16) + size_of(font_types.Offset16) + size_of(font_types.Offset16)

// The table's data, from whose start its offsets count.
state_header_offset_data :: #force_inline proc(self: ^State_Header) -> Font_Data {
	return {self.data.data}
}

// Size of a state, in bytes. The size is limited to 8 bits, although the
// field is 16 bits for alignment.
state_header_state_size :: proc(self: ^State_Header) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).state_size)
}

// Byte offset from the beginning of the state table to the class subtable.
state_header_class_table_offset :: proc(self: ^State_Header) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_table_offset)
}

// Attempt to resolve `class_table_offset`.
state_header_class_table :: proc(self: ^State_Header) -> (value: Class_Subtable, err: Read_Error) {
	data := state_header_offset_data(self)
	return offset_resolve(state_header_class_table_offset(self), Class_Subtable, data)
}

// Byte offset from the beginning of the state table to the state array.
state_header_state_array_offset :: proc(self: ^State_Header) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).state_array_offset)
}

// Attempt to resolve `state_array_offset`.
state_header_state_array :: proc(self: ^State_Header) -> (value: Raw_Bytes, err: Read_Error) {
	data := state_header_offset_data(self)
	return offset_resolve(state_header_state_array_offset(self), Raw_Bytes, data)
}

// Byte offset from the beginning of the state table to the entry subtable.
state_header_entry_table_offset :: proc(self: ^State_Header) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_table_offset)
}

// Attempt to resolve `entry_table_offset`.
state_header_entry_table :: proc(self: ^State_Header) -> (value: Raw_Bytes, err: Read_Error) {
	data := state_header_offset_data(self)
	return offset_resolve(state_header_entry_table_offset(self), Raw_Bytes, data)
}

#assert(STATE_HEADER_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
class_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Class_Subtable {
	table_data := table_data_read(Class_Subtable_Fixed_Header, data, CLASS_SUBTABLE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Class_Subtable_Fixed_Header :: struct {
	first_glyph: font_types.Big_Endian(u16),
	n_glyphs:    font_types.Big_Endian(u16),
}

#assert(size_of(Class_Subtable_Fixed_Header) <= CLASS_SUBTABLE_MIN_SIZE)
#assert(align_of(Class_Subtable_Fixed_Header) == 1)

// Maps the glyph indexes of your font into classes.
Class_Subtable :: struct {
	data: font_types.Table_Data(Class_Subtable_Fixed_Header),
}

CLASS_SUBTABLE_MIN_SIZE :: size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
class_subtable_offset_data :: #force_inline proc(self: ^Class_Subtable) -> Font_Data {
	return {self.data.data}
}

// Glyph index of the first glyph in the class table.
class_subtable_first_glyph :: proc(self: ^Class_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).first_glyph)
}

// Number of glyphs in class table.
class_subtable_n_glyphs :: proc(self: ^Class_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_glyphs)
}

// The class codes (indexed by glyph index minus firstGlyph). Class codes
// range from 0 to the value of stateSize minus 1.
class_subtable_class_array :: proc(self: ^Class_Subtable) -> []u8 {
	range := class_subtable_class_array_byte_range(self)
	return font_data_read_array(class_subtable_offset_data(self), u8, range) or_else nil
}

class_subtable_first_glyph_byte_range :: proc(self: ^Class_Subtable) -> Range(int) {
	return {0, size_of(u16)}
}

class_subtable_n_glyphs_byte_range :: proc(self: ^Class_Subtable) -> Range(int) {
	start := class_subtable_first_glyph_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

class_subtable_class_array_byte_range :: proc(self: ^Class_Subtable) -> Range(int) {
	n_glyphs := class_subtable_n_glyphs(self)
	start := class_subtable_n_glyphs_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_glyphs), size_of(u8)))
	return {start, end}
}

#assert(CLASS_SUBTABLE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
raw_bytes_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Raw_Bytes {
	table_data := table_data_read(Raw_Bytes_Fixed_Header, data, RAW_BYTES_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Raw_Bytes_Fixed_Header :: struct {}

#assert(size_of(Raw_Bytes_Fixed_Header) <= RAW_BYTES_MIN_SIZE)
#assert(align_of(Raw_Bytes_Fixed_Header) == 1)

// Used for the `state_array` and `entry_table` fields in `State_Header`.
Raw_Bytes :: struct {
	data: font_types.Table_Data(Raw_Bytes_Fixed_Header),
}

RAW_BYTES_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
raw_bytes_offset_data :: #force_inline proc(self: ^Raw_Bytes) -> Font_Data {
	return {self.data.data}
}

raw_bytes_data :: proc(self: ^Raw_Bytes) -> []u8 {
	range := raw_bytes_data_byte_range(self)
	return font_data_read_array(raw_bytes_offset_data(self), u8, range) or_else nil
}

raw_bytes_data_byte_range :: proc(self: ^Raw_Bytes) -> Range(int) {
	start := 0
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(raw_bytes_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(RAW_BYTES_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
stx_header_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Stx_Header {
	table_data := table_data_read(Stx_Header_Fixed_Header, data, STX_HEADER_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Stx_Header_Fixed_Header :: struct {
	n_classes:          font_types.Big_Endian(u32),
	class_table_offset: font_types.Big_Endian(font_types.Offset32),
	state_array_offset: font_types.Big_Endian(font_types.Offset32),
	entry_table_offset: font_types.Big_Endian(font_types.Offset32),
}

#assert(size_of(Stx_Header_Fixed_Header) <= STX_HEADER_MIN_SIZE)
#assert(align_of(Stx_Header_Fixed_Header) == 1)

// Header for an extended state table.
Stx_Header :: struct {
	data: font_types.Table_Data(Stx_Header_Fixed_Header),
}

STX_HEADER_MIN_SIZE ::
	size_of(u32) + size_of(font_types.Offset32) + size_of(font_types.Offset32) + size_of(font_types.Offset32)

// The table's data, from whose start its offsets count.
stx_header_offset_data :: #force_inline proc(self: ^Stx_Header) -> Font_Data {
	return {self.data.data}
}

// Number of classes, which is the number of 16-bit entry indices in a single line in the state array.
stx_header_n_classes :: proc(self: ^Stx_Header) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_classes)
}

// Byte offset from the beginning of the state table to the class subtable.
stx_header_class_table_offset :: proc(self: ^Stx_Header) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).class_table_offset)
}

// Attempt to resolve `class_table_offset`.
stx_header_class_table :: proc(self: ^Stx_Header) -> (value: Lookup_U16, err: Read_Error) {
	data := stx_header_offset_data(self)
	return offset_resolve(stx_header_class_table_offset(self), Lookup_U16, data)
}

// Byte offset from the beginning of the state table to the state array.
stx_header_state_array_offset :: proc(self: ^Stx_Header) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).state_array_offset)
}

// Attempt to resolve `state_array_offset`.
stx_header_state_array :: proc(self: ^Stx_Header) -> (value: Raw_Words, err: Read_Error) {
	data := stx_header_offset_data(self)
	return offset_resolve(stx_header_state_array_offset(self), Raw_Words, data)
}

// Byte offset from the beginning of the state table to the entry subtable.
stx_header_entry_table_offset :: proc(self: ^Stx_Header) -> font_types.Offset32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).entry_table_offset)
}

// Attempt to resolve `entry_table_offset`.
stx_header_entry_table :: proc(self: ^Stx_Header) -> (value: Raw_Bytes, err: Read_Error) {
	data := stx_header_offset_data(self)
	return offset_resolve(stx_header_entry_table_offset(self), Raw_Bytes, data)
}

#assert(STX_HEADER_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// impl(FontRead)
raw_words_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Raw_Words {
	table_data := table_data_read(Raw_Words_Fixed_Header, data, RAW_WORDS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Raw_Words_Fixed_Header :: struct {}

#assert(size_of(Raw_Words_Fixed_Header) <= RAW_WORDS_MIN_SIZE)
#assert(align_of(Raw_Words_Fixed_Header) == 1)

// Used for the `state_array` in `Stx_Header`.
Raw_Words :: struct {
	data: font_types.Table_Data(Raw_Words_Fixed_Header),
}

RAW_WORDS_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
raw_words_offset_data :: #force_inline proc(self: ^Raw_Words) -> Font_Data {
	return {self.data.data}
}

raw_words_data :: proc(self: ^Raw_Words) -> []font_types.Big_Endian(u16) {
	range := raw_words_data_byte_range(self)
	return font_data_read_array(raw_words_offset_data(self), font_types.Big_Endian(u16), range) or_else nil
}

raw_words_data_byte_range :: proc(self: ^Raw_Words) -> Range(int) {
	start := 0
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(raw_words_offset_data(self).bytes), start) /
		size_of(font_types.Big_Endian(u16)) *
		size_of(font_types.Big_Endian(u16)),
	)
	return {start, end}
}

#assert(RAW_WORDS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)
