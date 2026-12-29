package mln_third_party_read_fonts

// The [loca (Index to Location)][loca] table
//
// [loca]: https://docs.microsoft.com/en-us/typography/opentype/spec/loca

import font_types "mln:third_party/font_types"

// The [loca] table, in its short or its long format. It borrows the font data.
//
// [loca]: https://docs.microsoft.com/en-us/typography/opentype/spec/loca
Loca :: union #no_nil {
	[]font_types.Big_Endian(u16),
	[]font_types.Big_Endian(u32),
}

LOCA_TAG :: font_types.Tag{'l', 'o', 'c', 'a'}

// impl(TopLevelTable)
loca_tag :: proc($T: typeid) -> font_types.Tag where T == Loca {
	return LOCA_TAG
}

loca_read :: proc(data: Font_Data, is_long: bool) -> (loca: Loca, err: Read_Error) {
	return font_read_read_with_args(Loca, data, is_long)
}

loca_len :: proc(self: ^Loca) -> int {
	switch data in self {
	case []font_types.Big_Endian(u16):
		return usize_saturating_sub(len(data), 1)
	case []font_types.Big_Endian(u32):
		return usize_saturating_sub(len(data), 1)
	}
	return 0
}

loca_is_empty :: proc(self: ^Loca) -> bool {
	return loca_len(self) == 0
}

loca_all_offsets_are_ascending :: proc(self: ^Loca) -> bool {
	switch data in self {
	case []font_types.Big_Endian(u16):
		for i := 0; i + 1 < len(data); i += 1 {
			if font_types.big_endian_get(data[i]) > font_types.big_endian_get(data[i + 1]) {
				return false
			}
		}
	case []font_types.Big_Endian(u32):
		for i := 0; i + 1 < len(data); i += 1 {
			if font_types.big_endian_get(data[i]) > font_types.big_endian_get(data[i + 1]) {
				return false
			}
		}
	}
	return true
}

// Attempt to return the offset for a given glyph id.
loca_get_raw :: proc(self: ^Loca, idx: int) -> (offset: u32, ok: bool) {
	switch data in self {
	case []font_types.Big_Endian(u16):
		if idx < 0 || idx >= len(data) {
			return
		}
		return u32(font_types.big_endian_get(data[idx])) * 2, true
	case []font_types.Big_Endian(u32):
		if idx < 0 || idx >= len(data) {
			return
		}
		return font_types.big_endian_get(data[idx]), true
	}
	return
}

// What this table says about a glyph, or `ok = false` if it says nothing
// readable.
loca_get :: proc(self: ^Loca, gid: font_types.Glyph_Id, glyf: ^Glyf) -> (glyph: Loca_Glyph, ok: bool) {
	idx := int(gid)
	start := loca_get_raw(self, idx) or_return
	end := loca_get_raw(self, idx + 1) or_return
	if start == end {
		return Loca_Glyph_Empty{}, true
	}
	data := font_data_slice(glyf_offset_data(glyf), Range(int){int(start), int(end)}) or_return
	read, err := font_read_read(Glyph, data)
	if err != nil {
		return
	}
	return read, true
}

// The outline for a glyph, `nil` where the glyph is empty, and an error where
// this table says nothing readable about it.
//
// Prefer `loca_get`, which names the empty glyph instead of spelling it as an
// inner `nil`. This reports every unreadable glyph as
// `Read_Error_Out_Of_Bounds`, whatever the reason.
loca_get_glyf :: proc(self: ^Loca, gid: font_types.Glyph_Id, glyf: ^Glyf) -> (glyph: Maybe(Glyph), err: Read_Error) {
	found := require_in_bounds(loca_get(self, gid, glyf)) or_return
	return loca_glyph_into_glyph(found), nil
}

// What a glyph's entry in the `loca` table leads to.
//
// A glyph with no contours — a space, say — is described by an empty range,
// and finding one is a success. It is separate from the glyph being
// unreadable, which `loca_get` reports by answering `ok = false`.
Loca_Glyph :: union #no_nil {
	// The glyph has no outline.
	Loca_Glyph_Empty,
	// The glyph's outline.
	Glyph,
}

Loca_Glyph_Empty :: struct {}

// The outline, or `nil` where the glyph is empty.
loca_glyph_glyph :: proc(self: ^Loca_Glyph) -> ^Glyph {
	glyph, _ := &self.(Glyph)
	return glyph
}

// The outline by value, or `nil` where the glyph is empty.
loca_glyph_into_glyph :: proc(self: Loca_Glyph) -> Maybe(Glyph) {
	if glyph, ok := self.(Glyph); ok {
		return glyph
	}
	return nil
}

// impl(FontRead)
loca_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	is_long: bool,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Loca {
	range := Range(int){0, len(data.bytes)}
	if is_long {
		return font_data_read_array(data, font_types.Big_Endian(u32), range) or_return, nil
	}
	return font_data_read_array(data, font_types.Big_Endian(u16), range) or_return, nil
}
