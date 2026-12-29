package mln_third_party_read_fonts

import "base:intrinsics"
import font_types "mln:third_party/font_types"

name_min_byte_range :: proc(self: ^Name) -> Range(int) {
	return {0, name_name_record_byte_range(self).end}
}

name_min_table_bytes :: proc(self: ^Name) -> []u8 {
	data, _ := font_data_slice(name_offset_data(self), name_min_byte_range(self))
	return data.bytes
}

// `name`
NAME_TAG :: font_types.Tag{'n', 'a', 'm', 'e'}

// impl(TopLevelTable)
name_tag :: proc($T: typeid) -> font_types.Tag where T == Name {
	return NAME_TAG
}

// impl(FontRead)
name_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Name {
	table_data := table_data_read(Name_Fixed_Header, data, NAME_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Name_Fixed_Header :: struct {
	version:        font_types.Big_Endian(u16),
	count:          font_types.Big_Endian(u16),
	storage_offset: font_types.Big_Endian(u16),
}

#assert(size_of(Name_Fixed_Header) <= NAME_MIN_SIZE)
#assert(align_of(Name_Fixed_Header) == 1)

// [Naming table version 1](https://docs.microsoft.com/en-us/typography/opentype/spec/name#naming-table-version-1)
Name :: struct {
	data: font_types.Table_Data(Name_Fixed_Header),
}

NAME_MIN_SIZE :: size_of(u16) + size_of(u16) + size_of(u16)

// The table's data, from whose start its offsets count.
name_offset_data :: #force_inline proc(self: ^Name) -> Font_Data {
	return {self.data.data}
}

// Table version number (0 or 1)
name_version :: proc(self: ^Name) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of name records.
name_count :: proc(self: ^Name) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).count)
}

// Offset to start of string storage (from start of table).
name_storage_offset :: proc(self: ^Name) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).storage_offset)
}

// The name records where count is the number of records.
name_name_record :: proc(self: ^Name) -> []Name_Record {
	range := name_name_record_byte_range(self)
	return font_data_read_array(name_offset_data(self), Name_Record, range) or_else nil
}

// Number of language-tag records.
name_lang_tag_count :: proc(self: ^Name) -> (count: u16, ok: bool) {
	return font_data_read_optional(name_offset_data(self), u16, name_lang_tag_count_byte_range(self))
}

// The language-tag records where langTagCount is the number of records.
//
// nil when the table has none, or an empty one.
name_lang_tag_record :: proc(self: ^Name) -> []Lang_Tag_Record {
	range := name_lang_tag_record_byte_range(self)
	if range_is_empty(range) {
		return nil
	}
	return font_data_read_array(name_offset_data(self), Lang_Tag_Record, range) or_else nil
}

name_version_byte_range :: proc(self: ^Name) -> Range(int) {
	return {0, size_of(u16)}
}

name_count_byte_range :: proc(self: ^Name) -> Range(int) {
	start := name_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

name_storage_offset_byte_range :: proc(self: ^Name) -> Range(int) {
	start := name_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

name_name_record_byte_range :: proc(self: ^Name) -> Range(int) {
	count := name_count(self)
	start := name_storage_offset_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(count), size_of(Name_Record)))
	return {start, end}
}

name_lang_tag_count_byte_range :: proc(self: ^Name) -> Range(int) {
	start := name_name_record_byte_range(self).end
	end := usize_saturating_add(start, size_of(u16)) if font_types.u16_compatible(name_version(self), 1) else start
	return {start, end}
}

name_lang_tag_record_byte_range :: proc(self: ^Name) -> Range(int) {
	lang_tag_count := name_lang_tag_count(self) or_else 0
	start := name_lang_tag_count_byte_range(self).end
	end :=
		usize_saturating_add(start, usize_saturating_mul(try_into_usize(lang_tag_count), size_of(Lang_Tag_Record))) if font_types.u16_compatible(name_version(self), 1) else start
	return {start, end}
}

#assert(NAME_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// Part of `Name`
Lang_Tag_Record :: struct {
	// Language-tag string length (in bytes)
	length:          font_types.Big_Endian(u16),
	// Language-tag string offset from start of storage area (in
	// bytes).
	lang_tag_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(size_of(Lang_Tag_Record) == size_of(u16) + size_of(font_types.Offset16))
#assert(align_of(Lang_Tag_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Lang_Tag_Record))

// Language-tag string length (in bytes)
lang_tag_record_length :: proc(self: Lang_Tag_Record) -> u16 {
	return font_types.big_endian_get(self.length)
}

// Language-tag string offset from start of storage area (in
// bytes).
lang_tag_record_lang_tag_offset :: proc(self: Lang_Tag_Record) -> font_types.Offset16 {
	return font_types.big_endian_get(self.lang_tag_offset)
}

//[Name Records](https://docs.microsoft.com/en-us/typography/opentype/spec/name#name-records)
Name_Record :: struct {
	// Platform ID.
	platform_id:   font_types.Big_Endian(u16),
	// Platform-specific encoding ID.
	encoding_id:   font_types.Big_Endian(u16),
	// Language ID.
	language_id:   font_types.Big_Endian(u16),
	// Name ID.
	name_id:       font_types.Big_Endian(font_types.Name_Id),
	// String length (in bytes).
	length:        font_types.Big_Endian(u16),
	// String offset from start of storage area (in bytes).
	string_offset: font_types.Big_Endian(font_types.Offset16),
}

#assert(
	size_of(Name_Record) ==
	size_of(u16) +
		size_of(u16) +
		size_of(u16) +
		size_of(font_types.Name_Id) +
		size_of(u16) +
		size_of(font_types.Offset16),
)
#assert(align_of(Name_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Name_Record))

// Platform ID.
name_record_platform_id :: proc(self: Name_Record) -> u16 {
	return font_types.big_endian_get(self.platform_id)
}

// Platform-specific encoding ID.
name_record_encoding_id :: proc(self: Name_Record) -> u16 {
	return font_types.big_endian_get(self.encoding_id)
}

// Language ID.
name_record_language_id :: proc(self: Name_Record) -> u16 {
	return font_types.big_endian_get(self.language_id)
}

// Name ID.
name_record_name_id :: proc(self: Name_Record) -> font_types.Name_Id {
	return font_types.big_endian_get(self.name_id)
}

// String length (in bytes).
name_record_length :: proc(self: Name_Record) -> u16 {
	return font_types.big_endian_get(self.length)
}

// String offset from start of storage area (in bytes).
name_record_string_offset :: proc(self: Name_Record) -> font_types.Offset16 {
	return font_types.big_endian_get(self.string_offset)
}
