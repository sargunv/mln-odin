package mln_third_party_read_fonts

// CFF version 1.
//
// The raw tables are in generated_cff.odin.

import font_types "mln:third_party/font_types"

// The [Compact Font Format](https://learn.microsoft.com/en-us/typography/opentype/spec/cff) table.
//
// It borrows the font data.
Cff :: struct {
	header:       Cff_Header,
	names:        V1_Index,
	top_dicts:    V1_Index,
	strings:      V1_Index,
	global_subrs: V1_Index,
}

cff_offset_data :: proc(self: ^Cff) -> Font_Data {
	return cff_header_offset_data(&self.header)
}

// Returns the PostScript name for the font in the font set at the given index;
// `ok` is false if there is none. The name borrows the font data.
cff_name :: proc(self: ^Cff, index: int) -> (name: []u8, ok: bool) {
	return v1_index_get(&self.names, index)
}

// Returns the associated string for the given identifier; `ok` is false if the
// font has none.
//
// If the identifier does not represent a standard string, the result is looked
// up in the string index. The string is static data or borrows the font data.
cff_string :: proc(self: ^Cff, id: Sid) -> (str: []u8, ok: bool) {
	name, ix, is_standard := sid_resolve_standard(id)
	if is_standard {
		return name, true
	}
	return v1_index_get(&self.strings, ix)
}

// Returns the character set associated with the top dict at the given index;
// `ok` is false for a CID-keyed font, and for one whose charset can't be read.
//
// See "Charsets" at
// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=21>
cff_charset :: proc(self: ^Cff, top_dict_index: int) -> (charset: Charset, ok: bool) {
	top_dicts := self.top_dicts
	top_dict := v1_index_get(&top_dicts, top_dict_index) or_return
	offset_data := cff_offset_data(self)
	charset_offset: Maybe(int)
	num_glyphs: Maybe(u32)
	it := entries(top_dict, nil)
	for entry, entry_err in entries_iter_next(&it) {
		if entry_err != .None {
			continue
		}
		#partial switch offset in entry {
		case Entry_Charset:
			charset_offset = int(offset)
		case Entry_Charstrings_Offset:
			charstrings_data := font_data_split_off(offset_data, int(offset)) or_return
			charstrings, err := font_read_read(V1_Index, charstrings_data)
			if err != nil {
				return
			}
			num_glyphs = u32(v1_index_count(&charstrings))
		// The ROS operator signifies a CID-keyed font and the charset
		// maps to CIDs rather than SIDs which we don't parse for
		// glyph names.
		// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=28>
		case Entry_Ros:
			return
		}
	}
	offset := charset_offset.? or_return
	count := num_glyphs.? or_return
	return charset_make(offset_data, offset, count)
}

// The `CFF ` table's tag.
CFF_TAG :: font_types.Tag{'C', 'F', 'F', ' '}

// impl(TopLevelTable)
cff_tag :: proc($T: typeid) -> font_types.Tag where T == Cff {
	return CFF_TAG
}

// `data` past the INDEX at its start. Fails with `Read_Error_Out_Of_Bounds` if
// the INDEX does not end within it.
@(private = "file")
split_after_index :: proc(data: Font_Data, index: ^V1_Index) -> (rest: Font_Data, err: Read_Error) {
	size := require_in_bounds(v1_index_size_in_bytes(index)) or_return
	return require_in_bounds(font_data_split_off(data, size))
}

// impl(FontRead)
cff_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Cff {
	header := font_read_read(Cff_Header, data) or_return
	// The rest of the table after each INDEX.
	rest := Font_Data{cff_header_trailing_data(&header)}
	names := font_read_read(V1_Index, rest) or_return
	rest = split_after_index(rest, &names) or_return
	top_dicts := font_read_read(V1_Index, rest) or_return
	rest = split_after_index(rest, &top_dicts) or_return
	strings_ := font_read_read(V1_Index, rest) or_return
	rest = split_after_index(rest, &strings_) or_return
	global_subrs := font_read_read(V1_Index, rest) or_return
	return Cff{header = header, names = names, top_dicts = top_dicts, strings = strings_, global_subrs = global_subrs},
		nil
}
