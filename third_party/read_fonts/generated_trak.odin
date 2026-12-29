package mln_third_party_read_fonts

import font_types "mln:third_party/font_types"

trak_min_byte_range :: proc(self: ^Trak) -> Range(int) {
	return {0, trak_reserved_byte_range(self).end}
}

trak_min_table_bytes :: proc(self: ^Trak) -> []u8 {
	data, _ := font_data_slice(trak_offset_data(self), trak_min_byte_range(self))
	return data.bytes
}

// `trak`
TRAK_TAG :: font_types.Tag{'t', 'r', 'a', 'k'}

// impl(TopLevelTable)
trak_tag :: proc($T: typeid) -> font_types.Tag where T == Trak {
	return TRAK_TAG
}

// impl(FontRead)
trak_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Trak {
	table_data := table_data_read(Trak_Fixed_Header, data, TRAK_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Trak_Fixed_Header :: struct {
	version:      font_types.Big_Endian(font_types.Major_Minor),
	format:       font_types.Big_Endian(u16),
	horiz_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	vert_offset:  font_types.Big_Endian(font_types.Nullable(font_types.Offset16)),
	reserved:     font_types.Big_Endian(u16),
}

#assert(size_of(Trak_Fixed_Header) <= TRAK_MIN_SIZE)
#assert(align_of(Trak_Fixed_Header) == 1)

// The [tracking (trak)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6trak.html) table.
Trak :: struct {
	data: font_types.Table_Data(Trak_Fixed_Header),
}

TRAK_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(u16) +
	size_of(font_types.Offset16) +
	size_of(font_types.Offset16) +
	size_of(u16)

// The table's data, from whose start its offsets count.
trak_offset_data :: #force_inline proc(self: ^Trak) -> Font_Data {
	return {self.data.data}
}

// Version number of the tracking table (0x00010000 for the current version).
trak_version :: proc(self: ^Trak) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Format of the tracking table (set to 0).
trak_format :: proc(self: ^Trak) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).format)
}

// Offset from start of tracking table to TrackData for horizontal text (or 0 if none).
trak_horiz_offset :: proc(self: ^Trak) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).horiz_offset)
}

// Attempt to resolve `horiz_offset`.
trak_horiz :: proc(self: ^Trak) -> (value: Track_Data, err: Read_Error, ok: bool) {
	data := trak_offset_data(self)
	return nullable_resolve(trak_horiz_offset(self), Track_Data, data)
}

// Offset from start of tracking table to TrackData for vertical text (or 0 if none).
trak_vert_offset :: proc(self: ^Trak) -> font_types.Nullable(font_types.Offset16) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).vert_offset)
}

// Attempt to resolve `vert_offset`.
trak_vert :: proc(self: ^Trak) -> (value: Track_Data, err: Read_Error, ok: bool) {
	data := trak_offset_data(self)
	return nullable_resolve(trak_vert_offset(self), Track_Data, data)
}

trak_version_byte_range :: proc(self: ^Trak) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

trak_format_byte_range :: proc(self: ^Trak) -> Range(int) {
	start := trak_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

trak_horiz_offset_byte_range :: proc(self: ^Trak) -> Range(int) {
	start := trak_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

trak_vert_offset_byte_range :: proc(self: ^Trak) -> Range(int) {
	start := trak_horiz_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

trak_reserved_byte_range :: proc(self: ^Trak) -> Range(int) {
	start := trak_vert_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(TRAK_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

track_data_min_byte_range :: proc(self: ^Track_Data) -> Range(int) {
	return {0, track_data_track_table_byte_range(self).end}
}

// impl(FontRead)
track_data_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Track_Data {
	table_data := table_data_read(Track_Data_Fixed_Header, data, TRACK_DATA_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Track_Data_Fixed_Header :: struct {
	n_tracks:          font_types.Big_Endian(u16),
	n_sizes:           font_types.Big_Endian(u16),
	size_table_offset: font_types.Big_Endian(u32),
}

#assert(size_of(Track_Data_Fixed_Header) <= TRACK_DATA_MIN_SIZE)
#assert(align_of(Track_Data_Fixed_Header) == 1)

// The tracking data table.
Track_Data :: struct {
	data: font_types.Table_Data(Track_Data_Fixed_Header),
}

TRACK_DATA_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u32)

// The table's data, from whose start its offsets count.
track_data_offset_data :: #force_inline proc(self: ^Track_Data) -> Font_Data {
	return {self.data.data}
}

// Number of separate tracks included in this table.
track_data_n_tracks :: proc(self: ^Track_Data) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_tracks)
}

// Number of point sizes included in this table.
track_data_n_sizes :: proc(self: ^Track_Data) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).n_sizes)
}

// Offset from the start of the tracking table to the start of the size subtable.
track_data_size_table_offset :: proc(self: ^Track_Data) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).size_table_offset)
}

// Array of TrackTableEntry records.
track_data_track_table :: proc(self: ^Track_Data) -> []Track_Table_Entry {
	range := track_data_track_table_byte_range(self)
	return font_data_read_array(track_data_offset_data(self), Track_Table_Entry, range) or_else nil
}

track_data_n_tracks_byte_range :: proc(self: ^Track_Data) -> Range(int) {
	return {0, size_of(u16)}
}

track_data_n_sizes_byte_range :: proc(self: ^Track_Data) -> Range(int) {
	start := track_data_n_tracks_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

track_data_size_table_offset_byte_range :: proc(self: ^Track_Data) -> Range(int) {
	start := track_data_n_sizes_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

track_data_track_table_byte_range :: proc(self: ^Track_Data) -> Range(int) {
	n_tracks := track_data_n_tracks(self)
	start := track_data_size_table_offset_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(n_tracks), size_of(Track_Table_Entry)))
	return {start, end}
}

#assert(TRACK_DATA_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Single entry in a tracking table.
Track_Table_Entry :: struct {
	// Track value for this record.
	track:      font_types.Big_Endian(font_types.Fixed),
	// The 'name' table index for this track (a short word or phrase like "loose" or "very tight"). NameIndex has a value greater than 255 and less than 32768.
	name_index: font_types.Big_Endian(font_types.Name_Id),
	// Offset from the start of the tracking table to per-size tracking values for this track.
	offset:     font_types.Big_Endian(u16),
}

#assert(size_of(Track_Table_Entry) == size_of(font_types.Fixed) + size_of(font_types.Name_Id) + size_of(u16))
#assert(align_of(Track_Table_Entry) == 1)

// Track value for this record.
track_table_entry_track :: proc(self: Track_Table_Entry) -> font_types.Fixed {
	return font_types.big_endian_get(self.track)
}

// The 'name' table index for this track (a short word or phrase like "loose" or "very tight"). NameIndex has a value greater than 255 and less than 32768.
track_table_entry_name_index :: proc(self: Track_Table_Entry) -> font_types.Name_Id {
	return font_types.big_endian_get(self.name_index)
}

// Offset from the start of the tracking table to per-size tracking values for this track.
track_table_entry_offset :: proc(self: Track_Table_Entry) -> u16 {
	return font_types.big_endian_get(self.offset)
}
