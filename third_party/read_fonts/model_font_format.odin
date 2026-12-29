package mln_third_party_read_fonts

// Font format detection.

import "core:strings"

// Format for a blob of font data.
Format :: union #no_nil {
	// An [SFNT](https://en.wikipedia.org/wiki/SFNT)-based font, which includes
	// TrueType and OpenType fonts.
	//
	// This is the most common format for fonts.
	//
	// The field contains the number of available fonts. This is always 1 for
	// .ttf and .otf files and usually greater than 1 for .ttc and .otc files.
	Format_Sfnt,
	// An ordinary or CID-keyed Type 1 font.
	Format_Type1,
	// A standalone CFF font.
	//
	// The field contains the number of available fonts.
	Format_Cff,
}

Format_Sfnt :: distinct u32
Format_Type1 :: struct {}
Format_Cff :: distinct u32

// Returns the format of the font data in the given buffer.
format_make :: proc(data: []u8) -> (format: Format, ok: bool) {
	if file, err := file_make(data); err == nil {
		switch &f in file {
		case Collection:
			return Format_Sfnt(collection_len(&f)), true
		case Font_Ref:
			return Format_Sfnt(1), true
		}
	}
	if check_type1(data) {
		return Format_Type1{}, true
	}
	if cff, err := font_read_read(Cff, (Font_Data{data})); err == nil {
		return Format_Cff(v1_index_count(&cff.top_dicts)), true
	}
	return
}

// Returns true if this is an SFNT-based font.
format_is_sfnt :: proc(self: Format) -> bool {
	_, ok := self.(Format_Sfnt)
	return ok
}

// Returns the number of available fonts.
format_num_fonts :: proc(self: Format) -> u32 {
	switch n in self {
	case Format_Sfnt:
		return u32(n)
	case Format_Cff:
		return u32(n)
	case Format_Type1:
		return 1
	}
	return 1
}

// Writes `Sfnt(1)`, `Type1` or `Cff(2)`.
format_debug_format :: proc(b: ^strings.Builder, self: Format) {
	switch n in self {
	case Format_Sfnt:
		strings.write_string(b, "Sfnt(")
		strings.write_u64(b, u64(n))
		strings.write_byte(b, ')')
	case Format_Type1:
		strings.write_string(b, "Type1")
	case Format_Cff:
		strings.write_string(b, "Cff(")
		strings.write_u64(b, u64(n))
		strings.write_byte(b, ')')
	}
}

@(private = "file")
check_type1 :: proc(data: []u8) -> bool {
	check :: proc(data: []u8) -> bool {
		return(
			strings.has_prefix(string(data), "%!PS-AdobeFont") ||
			strings.has_prefix(string(data), "%!FontType") ||
			strings.has_prefix(string(data), "%!PS-Adobe-3.0 Resource-CIDFont") \
		)
	}
	// The text follows a six byte segment header in a PFB file.
	return check(data) || (len(data) >= 6 && check(data[6:]))
}
