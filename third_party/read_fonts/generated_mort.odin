package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

mort_min_byte_range :: proc(self: ^Mort) -> Range(int) {
	return {0, mort_chains_byte_range(self).end}
}

mort_min_table_bytes :: proc(self: ^Mort) -> []u8 {
	data, _ := font_data_slice(mort_offset_data(self), mort_min_byte_range(self))
	return data.bytes
}

// `mort`
MORT_TAG :: font_types.Tag{'m', 'o', 'r', 't'}

// impl(TopLevelTable)
mort_tag :: proc($T: typeid) -> font_types.Tag where T == Mort {
	return MORT_TAG
}

// impl(FontRead)
mort_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Mort {
	table_data := table_data_read(Mort_Fixed_Header, data, MORT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mort_Fixed_Header :: struct {
	version:  font_types.Big_Endian(u16),
	unused:   font_types.Big_Endian(u16),
	n_chains: font_types.Big_Endian(u32),
}

#assert(size_of(Mort_Fixed_Header) <= MORT_MIN_SIZE)
#assert(align_of(Mort_Fixed_Header) == 1)

// The [mort (Glyph Metamorphosis)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6mort.html) table.
Mort :: struct {
	data: font_types.Table_Data(Mort_Fixed_Header),
}

MORT_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
mort_offset_data :: #force_inline proc(self: ^Mort) -> Font_Data {
	return {self.data.data}
}

// Version number of the glyph metamorphosis table.
mort_version :: proc(self: ^Mort) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of metamorphosis chains contained in this table.
mort_n_chains :: proc(self: ^Mort) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_chains)
}

mort_chains :: proc(self: ^Mort) -> Var_Len_Array(Mort_Chain) {
	range := mort_chains_byte_range(self)
	d, ok := font_data_split_off(mort_offset_data(self), range.start)
	if !ok {
		return {}
	}
	return font_read_read(Var_Len_Array(Mort_Chain), d) or_else {}
}

mort_version_byte_range :: proc(self: ^Mort) -> Range(int) {
	return {0, size_of(u16)}
}

mort_unused_byte_range :: proc(self: ^Mort) -> Range(int) {
	start := mort_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mort_n_chains_byte_range :: proc(self: ^Mort) -> Range(int) {
	start := mort_unused_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

mort_chains_byte_range :: proc(self: ^Mort) -> Range(int) {
	n_chains := mort_n_chains(self)
	start := mort_n_chains_byte_range(self).end
	data, _ := font_data_split_off(mort_offset_data(self), start)
	total := var_size_total_len_for_count(Mort_Chain, data, try_into_usize(n_chains)) or_else 0
	end := usize_saturating_add(start, total)
	return {start, end}
}

#assert(MORT_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
mort_default :: proc() -> Mort {
	table_data, _ := font_types.table_data_make(Mort_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

mort_chain_min_byte_range :: proc(self: ^Mort_Chain) -> Range(int) {
	return {0, mort_chain_subtables_byte_range(self).end}
}

mort_chain_min_table_bytes :: proc(self: ^Mort_Chain) -> []u8 {
	data, _ := font_data_slice(mort_chain_offset_data(self), mort_chain_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
mort_chain_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mort_Chain {
	table_data := table_data_read(Mort_Chain_Fixed_Header, data, MORT_CHAIN_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mort_Chain_Fixed_Header :: struct {
	default_flags:     font_types.Big_Endian(u32),
	chain_length:      font_types.Big_Endian(u32),
	n_feature_entries: font_types.Big_Endian(u16),
	n_subtables:       font_types.Big_Endian(u16),
}

#assert(size_of(Mort_Chain_Fixed_Header) <= MORT_CHAIN_MIN_SIZE)
#assert(align_of(Mort_Chain_Fixed_Header) == 1)

// A chain in a `mort` table.
Mort_Chain :: struct {
	data: font_types.Table_Data(Mort_Chain_Fixed_Header),
}

MORT_CHAIN_MIN_SIZE :: size_of(u32) + size_of(u32) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
mort_chain_offset_data :: #force_inline proc(self: ^Mort_Chain) -> Font_Data {
	return {self.data.data}
}

// The default specification for subtables.
mort_chain_default_flags :: proc(self: ^Mort_Chain) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).default_flags)
}

// Total byte count, including this header.
mort_chain_chain_length :: proc(self: ^Mort_Chain) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).chain_length)
}

// Number of feature subtable entries.
mort_chain_n_feature_entries :: proc(self: ^Mort_Chain) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_feature_entries)
}

// The number of subtables in the chain.
mort_chain_n_subtables :: proc(self: ^Mort_Chain) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_subtables)
}

// Feature entries for this chain.
mort_chain_features :: proc(self: ^Mort_Chain) -> []Mort_Feature {
	range := mort_chain_features_byte_range(self)
	return font_data_read_array(mort_chain_offset_data(self), Mort_Feature, range) or_else nil
}

// Array of chain subtables.
mort_chain_subtables :: proc(self: ^Mort_Chain) -> Var_Len_Array(Mort_Subtable) {
	range := mort_chain_subtables_byte_range(self)
	d, ok := font_data_split_off(mort_chain_offset_data(self), range.start)
	if !ok {
		return {}
	}
	return font_read_read(Var_Len_Array(Mort_Subtable), d) or_else {}
}

mort_chain_default_flags_byte_range :: proc(self: ^Mort_Chain) -> Range(int) {
	return {0, size_of(u32)}
}

mort_chain_chain_length_byte_range :: proc(self: ^Mort_Chain) -> Range(int) {
	start := mort_chain_default_flags_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

mort_chain_n_feature_entries_byte_range :: proc(self: ^Mort_Chain) -> Range(int) {
	start := mort_chain_chain_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mort_chain_n_subtables_byte_range :: proc(self: ^Mort_Chain) -> Range(int) {
	start := mort_chain_n_feature_entries_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mort_chain_features_byte_range :: proc(self: ^Mort_Chain) -> Range(int) {
	n_feature_entries := mort_chain_n_feature_entries(self)
	start := mort_chain_n_subtables_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_feature_entries), size_of(Mort_Feature)))
	return {start, end}
}

mort_chain_subtables_byte_range :: proc(self: ^Mort_Chain) -> Range(int) {
	n_subtables := mort_chain_n_subtables(self)
	start := mort_chain_features_byte_range(self).end
	data, _ := font_data_split_off(mort_chain_offset_data(self), start)
	total := var_size_total_len_for_count(Mort_Subtable, data, try_into_usize(n_subtables)) or_else 0
	end := usize_saturating_add(start, total)
	return {start, end}
}

#assert(MORT_CHAIN_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
mort_chain_default :: proc() -> Mort_Chain {
	table_data, _ := font_types.table_data_make(Mort_Chain_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Used to compute the sub-feature flags for a list of requested features and settings.
Mort_Feature :: struct {
	// The type of feature.
	feature_type:     font_types.Big_Endian(u16),
	// The feature's setting (aka selector).
	feature_settings: font_types.Big_Endian(u16),
	// Flags for the settings that this feature and setting enables.
	enable_flags:     font_types.Big_Endian(u32),
	// Complement of flags for the settings that this feature and setting disable.
	disable_flags:    font_types.Big_Endian(u32),
}

#assert(size_of(Mort_Feature) == size_of(u16) + size_of(u16) + size_of(u32) + size_of(u32))
#assert(align_of(Mort_Feature) == 1)

// The type of feature.
mort_feature_feature_type :: proc(self: Mort_Feature) -> u16 {
	return font_types.big_endian_get(self.feature_type)
}

// The feature's setting (aka selector).
mort_feature_feature_settings :: proc(self: Mort_Feature) -> u16 {
	return font_types.big_endian_get(self.feature_settings)
}

// Flags for the settings that this feature and setting enables.
mort_feature_enable_flags :: proc(self: Mort_Feature) -> u32 {
	return font_types.big_endian_get(self.enable_flags)
}

// Complement of flags for the settings that this feature and setting disable.
mort_feature_disable_flags :: proc(self: Mort_Feature) -> u32 {
	return font_types.big_endian_get(self.disable_flags)
}

mort_subtable_min_byte_range :: proc(self: ^Mort_Subtable) -> Range(int) {
	return {0, mort_subtable_data_byte_range(self).end}
}

// impl(FontRead)
mort_subtable_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Mort_Subtable {
	table_data := table_data_read(Mort_Subtable_Fixed_Header, data, MORT_SUBTABLE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Mort_Subtable_Fixed_Header :: struct {
	length:            font_types.Big_Endian(u16),
	coverage:          font_types.Big_Endian(u16),
	sub_feature_flags: font_types.Big_Endian(u32),
}

#assert(size_of(Mort_Subtable_Fixed_Header) <= MORT_SUBTABLE_MIN_SIZE)
#assert(align_of(Mort_Subtable_Fixed_Header) == 1)

// A subtable in a `mort` chain.
Mort_Subtable :: struct {
	data: font_types.Table_Data(Mort_Subtable_Fixed_Header),
}

MORT_SUBTABLE_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
mort_subtable_offset_data :: #force_inline proc(self: ^Mort_Subtable) -> Font_Data {
	return {self.data.data}
}

// Total subtable length, including this header.
mort_subtable_length :: proc(self: ^Mort_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).length)
}

// Coverage flags and subtable type.
mort_subtable_coverage :: proc(self: ^Mort_Subtable) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).coverage)
}

// The 32-bit mask identifying which subtable this is.
mort_subtable_sub_feature_flags :: proc(self: ^Mort_Subtable) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).sub_feature_flags)
}

// Data for the specific subtable type.
mort_subtable_data :: proc(self: ^Mort_Subtable) -> []u8 {
	range := mort_subtable_data_byte_range(self)
	return font_data_read_array(mort_subtable_offset_data(self), u8, range) or_else nil
}

mort_subtable_length_byte_range :: proc(self: ^Mort_Subtable) -> Range(int) {
	return {0, size_of(u16)}
}

mort_subtable_coverage_byte_range :: proc(self: ^Mort_Subtable) -> Range(int) {
	start := mort_subtable_length_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

mort_subtable_sub_feature_flags_byte_range :: proc(self: ^Mort_Subtable) -> Range(int) {
	start := mort_subtable_coverage_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

mort_subtable_data_byte_range :: proc(self: ^Mort_Subtable) -> Range(int) {
	start := mort_subtable_sub_feature_flags_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_sub(len(mort_subtable_offset_data(self).bytes), start) / size_of(u8) * size_of(u8),
	)
	return {start, end}
}

#assert(MORT_SUBTABLE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
mort_subtable_default :: proc() -> Mort_Subtable {
	table_data, _ := font_types.table_data_make(Mort_Subtable_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// Entry payload in a contextual subtable state machine.
Mort_Contextual_Entry_Data :: struct {
	// Signed word offset of the substitution array for the marked glyph (0 for none).
	mark_offset:    font_types.Big_Endian(i16),
	// Signed word offset of the substitution array for the current glyph (0 for none).
	current_offset: font_types.Big_Endian(i16),
}

#assert(size_of(Mort_Contextual_Entry_Data) == size_of(i16) + size_of(i16))
#assert(align_of(Mort_Contextual_Entry_Data) == 1)

// Signed word offset of the substitution array for the marked glyph (0 for none).
mort_contextual_entry_data_mark_offset :: proc(self: Mort_Contextual_Entry_Data) -> i16 {
	return font_types.big_endian_get(self.mark_offset)
}

// Signed word offset of the substitution array for the current glyph (0 for none).
mort_contextual_entry_data_current_offset :: proc(self: Mort_Contextual_Entry_Data) -> i16 {
	return font_types.big_endian_get(self.current_offset)
}

// Entry payload in an insertion subtable state machine.
Mort_Insertion_Entry_Data :: struct {
	// Zero-based index into the insertion glyph table (0xFFFF for none).
	current_insert_index: font_types.Big_Endian(u16),
	// Zero-based index into the insertion glyph table (0xFFFF for none).
	marked_insert_index:  font_types.Big_Endian(u16),
}

#assert(size_of(Mort_Insertion_Entry_Data) == size_of(u16) + size_of(u16))
#assert(align_of(Mort_Insertion_Entry_Data) == 1)

// Zero-based index into the insertion glyph table (0xFFFF for none).
mort_insertion_entry_data_current_insert_index :: proc(self: Mort_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.current_insert_index)
}

// Zero-based index into the insertion glyph table (0xFFFF for none).
mort_insertion_entry_data_marked_insert_index :: proc(self: Mort_Insertion_Entry_Data) -> u16 {
	return font_types.big_endian_get(self.marked_insert_index)
}
