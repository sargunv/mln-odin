package mln_third_party_read_fonts

// Detection of fonts that need their TrueType instructions to draw correct
// contours.
//
// These are often called "tricky" fonts. They are recognized by family
// name or by the checksums of the `cvt`, `fpgm` and `prep` tables. The
// lists of names and checksums come from FreeType.

import font_types "mln:third_party/font_types"

// Returns `true` if the font needs its instructions to draw correct
// contours.
//
// Only fonts with TrueType outlines qualify, so a font with neither a
// `glyf` nor a `GLYF` table returns `false`.
//
// This reads the family name and the hinting tables. A caller that checks
// more than once should cache the result, as
// the model's `font_is_hint_reliant` does.
//
// `font` is any table provider.
is_hint_reliant :: proc(font: ^$P) -> bool {
	if _, glyf_err := table_provider_glyf(font); glyf_err != nil {
		if _, glyf_extended_err := table_provider_glyf_extended(font); glyf_extended_err != nil {
			return false
		}
	}
	return is_hint_reliant_name(font) || matches_hint_reliant_id_list(font_id_from_font(font))
}

// Returns `true` if the family name that FreeType reports for the font is
// on the list.
@(private = "file")
is_hint_reliant_name :: proc(font: ^$P) -> bool {
	name, name_err := table_provider_name(font)
	if name_err != nil {
		return false
	}
	// With the OS/2 WWS bit set the typographic family comes first, and
	// without it the WWS family does.
	//
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/sfnt/sfobjs.c#L1045>
	os2, os2_err := table_provider_os2(font)
	wws := os2_err == nil && .Wws in os2_fs_selection(&os2)
	ids := [?]font_types.Name_Id {
		font_types.NAME_ID_WWS_FAMILY_NAME,
		font_types.NAME_ID_TYPOGRAPHIC_FAMILY_NAME,
		font_types.NAME_ID_FAMILY_NAME,
	}
	for id in ids[1 if wws else 0:] {
		family := ascii_name_read(&name, id) or_continue
		text := make([dynamic]u8, 0, len(family.data), context.temp_allocator)
		it := ascii_name_bytes(family)
		for char in ascii_name_bytes_next(&it) {
			append(&text, char)
		}
		return matches_hint_reliant_name_list(text[:])
	}
	return false
}

// A name decoded to ASCII the same way as FreeType.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/sfnt/sfobjs.c#L136>
@(private = "file")
Ascii_Name :: struct {
	data:  []u8, // Borrowed: valid until the font data is freed.
	utf16: bool,
}

// Reads the record that FreeType chooses for `id`.
//
// A Windows record is used if it is English or if there is no Macintosh
// record. Otherwise, a Macintosh English or Roman record is used. A
// Unicode record is used if there is neither.
@(private = "file")
ascii_name_read :: proc(name: ^Name, id: font_types.Name_Id) -> (ascii: Ascii_Name, ok: bool) {
	apple_english, apple_roman, windows, unicode: ^Name_Record
	windows_is_english := false
	records := name_name_record(name)
	for &record in records {
		if !(name_record_name_id(record) == id && name_record_length(record) > 0) {
			continue
		}
		switch platform := name_record_platform_id(record); {
		case platform == 0 || platform == 2:
			unicode = &record
		case platform == 1 && name_record_language_id(record) == 0:
			apple_english = &record
		case platform == 1 && name_record_encoding_id(record) == 0:
			apple_roman = &record
		case platform == 3:
			english := name_record_language_id(record) & 0x3ff == 0x009
			encoding := name_record_encoding_id(record)
			if (windows == nil || english) && (encoding == 0 || encoding == 1 || encoding == 10) {
				windows = &record
				windows_is_english = english
			}
		}
	}
	apple := apple_english if apple_english != nil else apple_roman
	record: ^Name_Record
	utf16: bool
	if windows != nil && (apple == nil || windows_is_english) {
		record, utf16 = windows, true
	} else if apple != nil {
		record, utf16 = apple, false
	} else if unicode != nil {
		record, utf16 = unicode, true
	} else {
		return {}, false
	}
	start := int(name_record_string_offset(record^))
	string_data := name_string_data(name).bytes
	end := start + int(name_record_length(record^))
	if end > len(string_data) {
		return {}, false
	}
	return {data = string_data[start:end], utf16 = utf16}, true
}

// Iterates over the characters that `ascii_name_bytes` describes.
@(private = "file")
Ascii_Name_Bytes_Iter :: struct {
	data: []u8, // Borrowed: valid until the font data is freed.
	step: int,
	done: bool,
}

// Returns the name's characters up to the first NUL, with `?` in place
// of each character outside the range 32 to 127.
@(private = "file")
ascii_name_bytes :: proc "contextless" (self: Ascii_Name) -> Ascii_Name_Bytes_Iter {
	return {data = self.data, step = 2 if self.utf16 else 1}
}

@(private = "file")
ascii_name_bytes_next :: proc "contextless" (it: ^Ascii_Name_Bytes_Iter) -> (byte_: u8, ok: bool) {
	if it.done || len(it.data) < it.step {
		return 0, false
	}
	unit := it.data[:it.step]
	it.data = it.data[it.step:]
	code: u32 = 0
	for b in unit {
		code = code << 8 | u32(b)
	}
	if code == 0 {
		it.done = true
		return 0, false
	}
	if code >= 32 && code <= 127 {
		return u8(code), true
	}
	return '?', true
}

// Returns `true` if `name` contains a family name that FreeType knows to
// rely on hinting.
//
// The random tag of a font embedded in a PDF is skipped. Matching follows
// FreeType's `strstr` search.
//
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/truetype/ttobjs.c#L153>
@(private)
matches_hint_reliant_name_list :: proc "contextless" (name: []u8) -> bool {
	// The tag is six capitals and a plus, in a name of at least eight.
	tagged := len(name) >= 8 && name[6] == '+'
	if tagged {
		for char in name[:6] {
			if char < 'A' || char > 'Z' {
				tagged = false
				break
			}
		}
	}
	// The trailing bytes, enough to hold the longest name on the list.
	window: [MAX_HINT_RELIANT_NAME_LEN]u8
	for char, i in name[7 if tagged else 0:] {
		copy(window[:], window[1:])
		window[MAX_HINT_RELIANT_NAME_LEN - 1] = char
		for tricky in hint_reliant_names {
			if len(tricky) <= i + 1 && string(window[MAX_HINT_RELIANT_NAME_LEN - len(tricky):]) == tricky {
				return true
			}
		}
	}
	return false
}

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/truetype/ttobjs.c#L180>
@(private, rodata)
hint_reliant_names := [?]string {
	"cpop", // dftt-p7.ttf; version 1.00, 1992 [DLJGyShoMedium]
	"DFGirl-W6-WIN-BF", // dftt-h6.ttf; version 1.00, 1993
	"DFGothic-EB", // DynaLab Inc. 1992-1995
	"DFGyoSho-Lt", // DynaLab Inc. 1992-1995
	"DFHei", // DynaLab Inc. 1992-1995 [DFHei-Bd-WIN-HK-BF]
	// covers "DFHei-Md-HK-BF", maybe DynaLab Inc.
	"DFHSGothic-W5", // DynaLab Inc. 1992-1995
	"DFHSMincho-W3", // DynaLab Inc. 1992-1995
	"DFHSMincho-W7", // DynaLab Inc. 1992-1995
	"DFKaiSho-SB", // dfkaisb.ttf
	"DFKaiShu", // covers "DFKaiShu-Md-HK-BF", maybe DynaLab Inc.
	"DFKai-SB", // kaiu.ttf; version 3.00, 1998 [DFKaiShu-SB-Estd-BF]
	"DFMing", // DynaLab Inc. 1992-1995 [DFMing-Md-WIN-HK-BF]
	// covers "DFMing-Bd-HK-BF", maybe DynaLab Inc.
	"DLC", // dftt-m7.ttf; version 1.00, 1993 [DLCMingBold]
	// dftt-f5.ttf; version 1.00, 1993 [DLCFongSung]
	// covers following
	// "DLCHayMedium", dftt-b5.ttf; version 1.00, 1993
	// "DLCHayBold",   dftt-b7.ttf; version 1.00, 1993
	// "DLCKaiMedium", dftt-k5.ttf; version 1.00, 1992
	// "DLCLiShu",     dftt-l5.ttf; version 1.00, 1992
	// "DLCRoundBold", dftt-r7.ttf; version 1.00, 1993
	"HuaTianKaiTi?", // htkt2.ttf
	"HuaTianSongTi?", // htst3.ttf
	"Ming(for ISO10646)", // hkscsiic.ttf; version 0.12, 2007 [Ming]
	// iicore.ttf; version 0.07, 2007 [Ming]
	"MingLiU", // mingliu.ttf
	// mingliu.ttc; version 3.21, 2001
	"MingMedium", // dftt-m5.ttf; version 1.00, 1993 [DLCMingMedium]
	"PMingLiU", // mingliu.ttc; version 3.21, 2001
	"MingLi43", // mingli.ttf; version 1.00, 1992
}

@(private)
MAX_HINT_RELIANT_NAME_LEN :: 18

@(private)
Table_Id :: struct {
	checksum: u32,
	len:      u32,
}

// The identity of a table's bytes; the zero value for nil.
@(private)
table_id_from_data :: proc "contextless" (data: []u8) -> Table_Id {
	if data == nil {
		return {}
	}
	return {
		// Note: FreeType always just computes the checksum
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/truetype/ttobjs.c#L281>
		checksum = compute_checksum(data),
		len      = u32(len(data)),
	}
}

// Creates the identity of a control value table.
//
// The checksum sums the entries the same way that
// `compute_checksum` sums bytes. Two
// big-endian entries form a word, and a trailing entry is padded.
//
// The zero value for nil.
@(private)
table_id_from_cvt :: proc(cvt: []font_types.Big_Endian(i16)) -> Table_Id {
	if cvt == nil {
		return {}
	}
	checksum: u32 = 0
	for i := 0; i < len(cvt); i += 2 {
		high := u32(u16(font_types.big_endian_get(cvt[i])))
		low: u32 = 0
		if i + 1 < len(cvt) {
			low = u32(u16(font_types.big_endian_get(cvt[i + 1])))
		}
		checksum += (high << 16) | low
	}
	return {checksum = checksum, len = u32(len(cvt) * 2)}
}

@(private = "file")
Font_Id :: struct {
	cvt:  Table_Id,
	fpgm: Table_Id,
	prep: Table_Id,
}

@(private = "file")
font_id_from_font :: proc(font: ^$P) -> Font_Id {
	// A table that can't be read is nil, as a missing one is.
	cvt, _ := table_provider_cvt(font)
	fpgm, _ := table_provider_fpgm(font)
	prep, _ := table_provider_prep(font)
	return {cvt = table_id_from_cvt(cvt), fpgm = table_id_from_data(fpgm), prep = table_id_from_data(prep)}
}

// Checks for fonts that require hinting based on the length and checksum of
// the cvt, fpgm and prep tables.
//
// Roughly equivalent to <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/truetype/ttobjs.c#L309>
@(private = "file")
matches_hint_reliant_id_list :: proc "contextless" (font_id: Font_Id) -> bool {
	for id in hint_reliant_ids {
		if id == font_id {
			return true
		}
	}
	return false
}

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/truetype/ttobjs.c#L314>
@(private = "file", rodata)
hint_reliant_ids := [?]Font_Id {
	// MingLiU 1995
	{
		cvt = {checksum = 0x05BCF058, len = 0x000002E4},
		fpgm = {checksum = 0x28233BF1, len = 0x000087C4},
		prep = {checksum = 0xA344A1EA, len = 0x000001E1},
	},
	// MingLiU 1996-
	{
		cvt = {checksum = 0x05BCF058, len = 0x000002E4},
		fpgm = {checksum = 0x28233BF1, len = 0x000087C4},
		prep = {checksum = 0xA344A1EB, len = 0x000001E1},
	},
	// DFGothic-EB
	{
		cvt = {checksum = 0x12C3EBB2, len = 0x00000350},
		fpgm = {checksum = 0xB680EE64, len = 0x000087A7},
		prep = {checksum = 0xCE939563, len = 0x00000758},
	},
	// DFGyoSho-Lt
	{
		cvt = {checksum = 0x11E5EAD4, len = 0x00000350},
		fpgm = {checksum = 0xCE5956E9, len = 0x0000BC85},
		prep = {checksum = 0x8272F416, len = 0x00000045},
	},
	// DFHei-Md-HK-BF
	{
		cvt = {checksum = 0x1257EB46, len = 0x00000350},
		fpgm = {checksum = 0xF699D160, len = 0x0000715F},
		prep = {checksum = 0xD222F568, len = 0x000003BC},
	},
	// DFHSGothic-W5
	{
		cvt = {checksum = 0x1262EB4E, len = 0x00000350},
		fpgm = {checksum = 0xE86A5D64, len = 0x00007940},
		prep = {checksum = 0x7850F729, len = 0x000005FF},
	},
	// DFHSMincho-W3
	{
		cvt = {checksum = 0x122DEB0A, len = 0x00000350},
		fpgm = {checksum = 0x3D16328A, len = 0x0000859B},
		prep = {checksum = 0xA93FC33B, len = 0x000002CB},
	},
	// DFHSMincho-W7
	{
		cvt = {checksum = 0x125FEB26, len = 0x00000350},
		fpgm = {checksum = 0xA5ACC982, len = 0x00007EE1},
		prep = {checksum = 0x90999196, len = 0x0000041F},
	},
	// DFKaiShu
	{
		cvt = {checksum = 0x11E5EAD4, len = 0x00000350},
		fpgm = {checksum = 0x5A30CA3B, len = 0x00009063},
		prep = {checksum = 0x13A42602, len = 0x0000007E},
	},
	// DFKaiShu, variant
	{
		cvt = {checksum = 0x11E5EAD4, len = 0x00000350},
		fpgm = {checksum = 0xA6E78C01, len = 0x00008998},
		prep = {checksum = 0x13A42602, len = 0x0000007E},
	},
	// DFKaiShu-Md-HK-BF
	{
		cvt = {checksum = 0x11E5EAD4, len = 0x00000360},
		fpgm = {checksum = 0x9DB282B2, len = 0x0000C06E},
		prep = {checksum = 0x53E6D7CA, len = 0x00000082},
	},
	// DFMing-Bd-HK-BF
	{
		cvt = {checksum = 0x1243EB18, len = 0x00000350},
		fpgm = {checksum = 0xBA0A8C30, len = 0x000074AD},
		prep = {checksum = 0xF3D83409, len = 0x0000037B},
	},
	// DLCLiShu
	{
		cvt = {checksum = 0x07DCF546, len = 0x00000308},
		fpgm = {checksum = 0x40FE7C90, len = 0x00008E2A},
		prep = {checksum = 0x608174B5, len = 0x0000007A},
	},
	// DLCHayBold
	{
		cvt = {checksum = 0xEB891238, len = 0x00000308},
		fpgm = {checksum = 0xD2E4DCD4, len = 0x0000676F},
		prep = {checksum = 0x8EA5F293, len = 0x000003B8},
	},
	// HuaTianKaiTi
	{
		cvt = {checksum = 0xFFFBFFFC, len = 0x00000008},
		fpgm = {checksum = 0x9C9E48B8, len = 0x0000BEA2},
		prep = {checksum = 0x70020112, len = 0x00000008},
	},
	// HuaTianSongTi
	{
		cvt = {checksum = 0xFFFBFFFC, len = 0x00000008},
		fpgm = {checksum = 0x0A5A0483, len = 0x00017C39},
		prep = {checksum = 0x70020112, len = 0x00000008},
	},
	// NEC fadpop7.ttf
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x40C92555, len = 0x000000E5},
		prep = {checksum = 0xA39B58E3, len = 0x0000117C},
	},
	// NEC fadrei5.ttf
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x33C41652, len = 0x000000E5},
		prep = {checksum = 0x26D6C52A, len = 0x00000F6A},
	},
	// NEC fangot7.ttf
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x6DB1651D, len = 0x0000019D},
		prep = {checksum = 0x6C6E4B03, len = 0x00002492},
	},
	// NEC fangyo5.ttf
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x40C92555, len = 0x000000E5},
		prep = {checksum = 0xDE51FAD0, len = 0x0000117C},
	},
	// NEC fankyo5.ttf
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x85E47664, len = 0x000000E5},
		prep = {checksum = 0xA6C62831, len = 0x00001CAA},
	},
	// NEC fanrgo5.ttf
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x2D891CFD, len = 0x0000019D},
		prep = {checksum = 0xA0604633, len = 0x00001DE8},
	},
	// NEC fangot5.ttc
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x40AA774C, len = 0x000001CB},
		prep = {checksum = 0x9B5CAA96, len = 0x00001F9A},
	},
	// NEC fanmin3.ttc
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x0D3DE9CB, len = 0x00000141},
		prep = {checksum = 0xD4127766, len = 0x00002280},
	},
	// NEC FA-Gothic, 1996
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x4A692698, len = 0x000001F0},
		prep = {checksum = 0x340D4346, len = 0x00001FCA},
	},
	// NEC FA-Minchou, 1996
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0xCD34C604, len = 0x00000166},
		prep = {checksum = 0x6CF31046, len = 0x000022B0},
	},
	// NEC FA-RoundGothicB, 1996
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0x5DA75315, len = 0x0000019D},
		prep = {checksum = 0x40745A5F, len = 0x000022E0},
	},
	// NEC FA-RoundGothicM, 1996
	{
		cvt = {checksum = 0x00000000, len = 0x00000000},
		fpgm = {checksum = 0xF055FC48, len = 0x000001C2},
		prep = {checksum = 0x3900DED3, len = 0x00001E18},
	},
	// MINGLI.TTF, 1992
	{
		cvt = {checksum = 0x00170003, len = 0x00000060},
		fpgm = {checksum = 0xDBB4306E, len = 0x000058AA},
		prep = {checksum = 0xD643482A, len = 0x00000035},
	},
	// DFHei-Bd-WIN-HK-BF, issue #1087
	{
		cvt = {checksum = 0x1269EB58, len = 0x00000350},
		fpgm = {checksum = 0x5CD5957A, len = 0x00006A4E},
		prep = {checksum = 0xF758323A, len = 0x00000380},
	},
	// DFMing-Md-WIN-HK-BF, issue #1087
	{
		cvt = {checksum = 0x122FEB0B, len = 0x00000350},
		fpgm = {checksum = 0x7F10919A, len = 0x000070A9},
		prep = {checksum = 0x7CD7E7B7, len = 0x0000025C},
	},
}
