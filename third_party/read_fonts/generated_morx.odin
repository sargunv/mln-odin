package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

morx_min_byte_range :: proc(self: ^Morx) -> Range(int) {
	return {0, morx_chains_byte_range(self).end}
}

morx_min_table_bytes :: proc(self: ^Morx) -> []u8 {
	data, _ := font_data_slice(morx_offset_data(self), morx_min_byte_range(self))
	return data.bytes
}

// `morx`
MORX_TAG :: font_types.Tag{'m', 'o', 'r', 'x'}

// impl(TopLevelTable)
morx_tag :: proc($T: typeid) -> font_types.Tag where T == Morx {
	return MORX_TAG
}

// impl(FontRead)
morx_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Morx {
	table_data := table_data_read(Morx_Fixed_Header, data, MORX_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Morx_Fixed_Header :: struct {
	version:  font_types.Big_Endian(u16),
	unused:   font_types.Big_Endian(u16),
	n_chains: font_types.Big_Endian(u32),
}

#assert(size_of(Morx_Fixed_Header) <= MORX_MIN_SIZE)
#assert(align_of(Morx_Fixed_Header) == 1)

// The [morx (Extended Glyph Metamorphosis)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6morx.html) table.
Morx :: struct {
	data: font_types.Table_Data(Morx_Fixed_Header),
}

MORX_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
morx_offset_data :: #force_inline proc(self: ^Morx) -> Font_Data {
	return {self.data.data}
}

// Version number of the extended glyph metamorphosis table (either 2 or 3).
morx_version :: proc(self: ^Morx) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of metamorphosis chains contained in this table.
morx_n_chains :: proc(self: ^Morx) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_chains)
}

morx_chains :: proc(self: ^Morx) -> Var_Len_Array(Morx_Chain) {
	range := morx_chains_byte_range(self)
	d, ok := font_data_split_off(morx_offset_data(self), range.start)
	if !ok {
		return {}
	}
	return font_read_read(Var_Len_Array(Morx_Chain), d) or_else {}
}

morx_version_byte_range :: proc(self: ^Morx) -> Range(int) {
	return {0, size_of(u16)}
}

morx_unused_byte_range :: proc(self: ^Morx) -> Range(int) {
	start := morx_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

morx_n_chains_byte_range :: proc(self: ^Morx) -> Range(int) {
	start := morx_unused_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

morx_chains_byte_range :: proc(self: ^Morx) -> Range(int) {
	n_chains := morx_n_chains(self)
	start := morx_n_chains_byte_range(self).end
	data, _ := font_data_split_off(morx_offset_data(self), start)
	total := var_size_total_len_for_count(Morx_Chain, data, try_into_usize(n_chains)) or_else 0
	end := usize_saturating_add(start, total)
	return {start, end}
}

#assert(MORX_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
morx_default :: proc() -> Morx {
	table_data, _ := font_types.table_data_make(Morx_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

morx_chain_min_byte_range :: proc(self: ^Morx_Chain) -> Range(int) {
	return {0, morx_chain_subtables_byte_range(self).end}
}

morx_chain_min_table_bytes :: proc(self: ^Morx_Chain) -> []u8 {
	data, _ := font_data_slice(morx_chain_offset_data(self), morx_chain_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
morx_chain_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Morx_Chain {
	table_data := table_data_read(Morx_Chain_Fixed_Header, data, MORX_CHAIN_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Morx_Chain_Fixed_Header :: struct {
	default_flags:     font_types.Big_Endian(u32),
	chain_length:      font_types.Big_Endian(u32),
	n_feature_entries: font_types.Big_Endian(u32),
	n_subtables:       font_types.Big_Endian(u32),
}

#assert(size_of(Morx_Chain_Fixed_Header) <= MORX_CHAIN_MIN_SIZE)
#assert(align_of(Morx_Chain_Fixed_Header) == 1)

// A chain in a `morx` table.
Morx_Chain :: struct {
	data: font_types.Table_Data(Morx_Chain_Fixed_Header),
}

MORX_CHAIN_MIN_SIZE :: size_of(u32) + size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
morx_chain_offset_data :: #force_inline proc(self: ^Morx_Chain) -> Font_Data {
	return {self.data.data}
}

// The default specification for subtables.
morx_chain_default_flags :: proc(self: ^Morx_Chain) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).default_flags)
}

// Total byte count, including this header; must be a multiple of 4.
morx_chain_chain_length :: proc(self: ^Morx_Chain) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chain_length)
}

// Number of feature subtable entries.
morx_chain_n_feature_entries :: proc(self: ^Morx_Chain) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_feature_entries)
}

// The number of subtables in the chain.
morx_chain_n_subtables :: proc(self: ^Morx_Chain) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_subtables)
}

// Feature entries for this chain.
morx_chain_features :: proc(self: ^Morx_Chain) -> []Morx_Feature {
	range := morx_chain_features_byte_range(self)
	return font_data_read_array(morx_chain_offset_data(self), Morx_Feature, range) or_else nil
}

// Array of chain subtables.
morx_chain_subtables :: proc(self: ^Morx_Chain) -> Var_Len_Array(Morx_Subtable) {
	range := morx_chain_subtables_byte_range(self)
	d, ok := font_data_split_off(morx_chain_offset_data(self), range.start)
	if !ok {
		return {}
	}
	return font_read_read(Var_Len_Array(Morx_Subtable), d) or_else {}
}

morx_chain_default_flags_byte_range :: proc(self: ^Morx_Chain) -> Range(int) {
	return {0, size_of(u32)}
}

morx_chain_chain_length_byte_range :: proc(self: ^Morx_Chain) -> Range(int) {
	start := morx_chain_default_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

morx_chain_n_feature_entries_byte_range :: proc(self: ^Morx_Chain) -> Range(int) {
	start := morx_chain_chain_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

morx_chain_n_subtables_byte_range :: proc(self: ^Morx_Chain) -> Range(int) {
	start := morx_chain_n_feature_entries_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

morx_chain_features_byte_range :: proc(self: ^Morx_Chain) -> Range(int) {
	n_feature_entries := morx_chain_n_feature_entries(self)
	start := morx_chain_n_subtables_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_feature_entries), size_of(Morx_Feature)))
	return {start, end}
}

morx_chain_subtables_byte_range :: proc(self: ^Morx_Chain) -> Range(int) {
	n_subtables := morx_chain_n_subtables(self)
	start := morx_chain_features_byte_range(self).end
	data, _ := font_data_split_off(morx_chain_offset_data(self), start)
	total := var_size_total_len_for_count(Morx_Subtable, data, try_into_usize(n_subtables)) or_else 0
	end := usize_saturating_add(start, total)
	return {start, end}
}

#assert(MORX_CHAIN_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
morx_chain_default :: proc() -> Morx_Chain {
	table_data, _ := font_types.table_data_make(Morx_Chain_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Used to compute the sub-feature flags for a list of requested features and settings.
Morx_Feature :: struct {
	// The type of feature.
	feature_type:     font_types.Big_Endian(u16),
	// The feature's setting (aka selector).
	feature_settings: font_types.Big_Endian(u16),
	// Flags for the settings that this feature and setting enables.
	enable_flags:     font_types.Big_Endian(u32),
	// Complement of flags for the settings that this feature and setting disable.
	disable_flags:    font_types.Big_Endian(u32),
}

#assert(size_of(Morx_Feature) == size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32))
#assert(align_of(Morx_Feature) == 1)

// The type of feature.
morx_feature_feature_type :: proc(self: Morx_Feature) -> u16 {
	return font_types.big_endian_get(self.feature_type)
}

// The feature's setting (aka selector).
morx_feature_feature_settings :: proc(self: Morx_Feature) -> u16 {
	return font_types.big_endian_get(self.feature_settings)
}

// Flags for the settings that this feature and setting enables.
morx_feature_enable_flags :: proc(self: Morx_Feature) -> u32 {
	return font_types.big_endian_get(self.enable_flags)
}

// Complement of flags for the settings that this feature and setting disable.
morx_feature_disable_flags :: proc(self: Morx_Feature) -> u32 {
	return font_types.big_endian_get(self.disable_flags)
}

morx_subtable_min_byte_range :: proc(self: ^Morx_Subtable) -> Range(int) {
	return {0, morx_subtable_data_byte_range(self).end}
}

// impl(FontRead)
morx_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Morx_Subtable {
	table_data := table_data_read(Morx_Subtable_Fixed_Header, data, MORX_SUBTABLE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Morx_Subtable_Fixed_Header :: struct {
	length:            font_types.Big_Endian(u32),
	coverage:          font_types.Big_Endian(u32),
	sub_feature_flags: font_types.Big_Endian(u32),
}

#assert(size_of(Morx_Subtable_Fixed_Header) <= MORX_SUBTABLE_MIN_SIZE)
#assert(align_of(Morx_Subtable_Fixed_Header) == 1)

// A subtable in a `morx` chain.
Morx_Subtable :: struct {
	data: font_types.Table_Data(Morx_Subtable_Fixed_Header),
}

MORX_SUBTABLE_MIN_SIZE :: size_of(u32) + size_of(u32) + size_of(u32)

// The table's data, from whose start its offsets count.
morx_subtable_offset_data :: #force_inline proc(self: ^Morx_Subtable) -> Font_Data {
	return {self.data.data}
}

// Total subtable length, including this header.
morx_subtable_length :: proc(self: ^Morx_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).length)
}

// Coverage flags and subtable type.
morx_subtable_coverage :: proc(self: ^Morx_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage)
}

// The 32-bit mask identifying which subtable this is (the subtable being executed if the AND of this value and the processed defaultFlags is nonzero).
morx_subtable_sub_feature_flags :: proc(self: ^Morx_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).sub_feature_flags)
}

// Data for specific subtable.
morx_subtable_data :: proc(self: ^Morx_Subtable) -> []u8 {
	range := morx_subtable_data_byte_range(self)
	return font_data_read_array(morx_subtable_offset_data(self), u8, range) or_else nil
}

morx_subtable_length_byte_range :: proc(self: ^Morx_Subtable) -> Range(int) {
	return {0, size_of(u32)}
}

morx_subtable_coverage_byte_range :: proc(self: ^Morx_Subtable) -> Range(int) {
	start := morx_subtable_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

morx_subtable_sub_feature_flags_byte_range :: proc(self: ^Morx_Subtable) -> Range(int) {
	start := morx_subtable_coverage_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

morx_subtable_data_byte_range :: proc(self: ^Morx_Subtable) -> Range(int) {
	start := morx_subtable_sub_feature_flags_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(morx_subtable_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(MORX_SUBTABLE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
morx_subtable_default :: proc() -> Morx_Subtable {
	table_data, _ := font_types.table_data_make(Morx_Subtable_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Entry payload in a contextual subtable state machine.
Morx_Contextual_Entry_Data :: struct {
	// Index of the substitution table for the marked glyph (use 0xFFFF for
	// none).
	mark_index:    font_types.Big_Endian(u16),
	// Index of the substitution table for the current glyph (use 0xFFFF for
	// none)
	current_index: font_types.Big_Endian(u16),
}

#assert(size_of(Morx_Contextual_Entry_Data) == size_of(u16) + size_of(u16))
#assert(align_of(Morx_Contextual_Entry_Data) == 1)

// Index of the substitution table for the marked glyph (use 0xFFFF for
// none).
morx_contextual_entry_data_mark_index :: proc(self: Morx_Contextual_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.mark_index)
}

// Index of the substitution table for the current glyph (use 0xFFFF for
// none)
morx_contextual_entry_data_current_index :: proc(self: Morx_Contextual_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.current_index)
}

// Entry payload in an insertion subtable state machine.
Morx_Insertion_Entry_Data :: struct {
	// Zero-based index into the insertion glyph table. The number of glyphs
	// to be inserted is contained in the currentInsertCount field in the
	// flags (see below). A value of 0xFFFF indicates no insertion is to be done.
	current_insert_index: font_types.Big_Endian(u16),
	// Zero-based index into the insertion glyph table. The number of glyphs
	// to be inserted is contained in the markedInsertCount field in the
	// flags (see below). A value of 0xFFFF indicates no insertion is to be
	// done.
	marked_insert_index:  font_types.Big_Endian(u16),
}

#assert(size_of(Morx_Insertion_Entry_Data) == size_of(u16) + size_of(u16))
#assert(align_of(Morx_Insertion_Entry_Data) == 1)

// Zero-based index into the insertion glyph table. The number of glyphs
// to be inserted is contained in the currentInsertCount field in the
// flags (see below). A value of 0xFFFF indicates no insertion is to be done.
morx_insertion_entry_data_current_insert_index :: proc(self: Morx_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.current_insert_index)
}

// Zero-based index into the insertion glyph table. The number of glyphs
// to be inserted is contained in the markedInsertCount field in the
// flags (see below). A value of 0xFFFF indicates no insertion is to be
// done.
morx_insertion_entry_data_marked_insert_index :: proc(self: Morx_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.marked_insert_index)
}
