package mln_third_party_read_fonts

// The [name (Naming)](https://docs.microsoft.com/en-us/typography/opentype/spec/name) table

import "core:slice"
import "core:strings"

import "mln:support"

// The FontData containing the encoded name strings.
name_string_data :: proc(self: ^Name) -> Font_Data {
	return font_data_split_off(name_offset_data(self), int(name_storage_offset(self))) or_else {}
}

// Return a type that can decode the string data for this name entry.
//
// The `data` argument should be the name table's data section, which can
// be retrieved via `name_string_data`.
name_record_string :: proc(self: Name_Record, data: Font_Data) -> (value: Name_String, err: Read_Error) {
	start := offset_non_null(name_record_string_offset(self)) or_else 0
	end := start + int(name_record_length(self))
	if end > len(data.bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	encoding := encoding_make(name_record_platform_id(self), name_record_encoding_id(self))
	return {data = data.bytes[start:end], encoding = encoding}, nil
}

// reference from fonttools:
// https://github.com/fonttools/fonttools/blob/c2119229cfb02cdb7c5a63374ef29d3d514259e8/Lib/fontTools/ttLib/tables/_n_a_m_e.py#L509
name_record_is_unicode :: proc(self: Name_Record) -> bool {
	if name_record_platform_id(self) == 0 {
		return true
	}
	return name_record_platform_id(self) == 3 && slice.contains([]u16{0, 1, 10}, name_record_encoding_id(self))
}

// Return a type that can decode the string data for this name entry.
lang_tag_record_lang_tag :: proc(self: Lang_Tag_Record, data: Font_Data) -> (value: Name_String, err: Read_Error) {
	start := offset_non_null(lang_tag_record_lang_tag_offset(self)) or_else 0
	end := start + int(lang_tag_record_length(self))
	if end > len(data.bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return {data = data.bytes[start:end], encoding = .Utf16_Be}, nil
}

//-- all this is from pinot https://github.com/dfrg/pinot/blob/eff5239018ca50290fb890a84da3dd51505da364/src/name.rs
// Entry for a name in the naming table.
//
// This provides an iterator over characters (`name_string_chars`).
Name_String :: struct {
	data:     []u8, // Borrowed: valid until the font data is freed.
	encoding: Encoding,
}

// An iterator over the `rune`s in this name.
name_string_chars :: proc(self: Name_String) -> Char_Iter {
	return {data = self.data, encoding = self.encoding}
}

// Writes the decoded characters.
name_string_format :: proc(b: ^strings.Builder, self: Name_String) {
	it := name_string_chars(self)
	for c in char_iter_next(&it) {
		strings.write_rune(b, c)
	}
}

// Writes the decoded characters in double quotes.
name_string_debug_format :: proc(b: ^strings.Builder, self: Name_String) {
	strings.write_byte(b, '"')
	name_string_format(b, self)
	strings.write_byte(b, '"')
}

// An iterator over the chars of a name record.
Char_Iter :: struct {
	data:     []u8, // Borrowed: valid until the font data is freed.
	encoding: Encoding,
	pos:      int,
}

@(private = "file")
char_iter_bump_u16 :: proc(self: ^Char_Iter) -> (value: u16, ok: bool) {
	if self.pos + 2 > len(self.data) {
		return 0, false
	}
	x := self.data[self.pos:self.pos + 2]
	result := u16(x[0]) << 8 | u16(x[1])
	self.pos += 2
	return result, true
}

@(private = "file")
char_iter_bump_u8 :: proc(self: ^Char_Iter) -> (value: u8, ok: bool) {
	if self.pos >= len(self.data) {
		return 0, false
	}
	result := self.data[self.pos]
	self.pos += 1
	return result, true
}

// The next character, or `ok = false` at the end (and for an unknown encoding).
// A malformed sequence yields U+FFFD REPLACEMENT CHARACTER.
char_iter_next :: proc(self: ^Char_Iter) -> (c_: rune, ok: bool) {
	if self.pos >= len(self.data) {
		return 0, false
	}
	rep :: rune(0xFFFD)
	raw_c: u32
	switch self.encoding {
	case .Utf16_Be:
		c1 := u32(char_iter_bump_u16(self) or_return)
		if 0xD800 <= c1 && c1 < 0xDC00 {
			c2, has_c2 := char_iter_bump_u16(self)
			if !has_c2 {
				return rep, true
			}
			if !(0xDC00 <= c2 && c2 <= 0xDFFF) {
				// c1 is an unpaired high surrogate; rewind so c2 is
				// decoded on its own rather than folded into a bogus
				// scalar.
				self.pos -= 2
				return rep, true
			}
			raw_c = ((c1 & 0x3FF) << 10) + (u32(c2) & 0x3FF) + 0x10000
		} else {
			raw_c = c1
		}
	case .Mac_Roman:
		raw_c = u32(mac_roman_mapping_decode({}, char_iter_bump_u8(self) or_return))
	case .Unknown:
		return 0, false
	}
	if raw_c > 0x10FFFF || (0xD800 <= raw_c && raw_c <= 0xDFFF) {
		return rep, true
	}
	return rune(raw_c), true
}

// The encoding used by the name table.
Encoding :: enum u8 {
	Utf16_Be,
	Mac_Roman,
	Unknown,
}

// Determine the coding from the platform and encoding id.
encoding_make :: proc(platform_id: u16, encoding_id: u16) -> Encoding {
	switch {
	case platform_id == 0:
		return .Utf16_Be
	case platform_id == 1 && encoding_id == 0:
		return .Mac_Roman
	case platform_id == 3 && (encoding_id == 0 || encoding_id == 1 || encoding_id == 10):
		return .Utf16_Be
	}
	return .Unknown
}

// A helper for encoding and decoding Mac OS Roman encoded strings.
Mac_Roman_Mapping :: struct {}

@(private = "file")
MAC_ROMAN_MAPPING_START_REMAP :: u8(128)

// Convert from a mac-roman encoded byte to a `rune`
mac_roman_mapping_decode :: proc(self: Mac_Roman_Mapping, raw: u8) -> rune {
	if raw < MAC_ROMAN_MAPPING_START_REMAP {
		return rune(raw)
	}
	idx := raw - MAC_ROMAN_MAPPING_START_REMAP
	return rune(mac_roman_decode[idx])
}

// convert from a rune to a mac-roman encoded byte, if the rune is in the mac-roman charset.
mac_roman_mapping_encode :: proc(self: Mac_Roman_Mapping, c_: rune) -> (value: u8, ok: bool) {
	raw_c32 := u32(c_)
	if raw_c32 > u32(max(u16)) {
		return 0, false
	}
	raw_c := u16(raw_c32)
	if raw_c < u16(MAC_ROMAN_MAPPING_START_REMAP) {
		return u8(raw_c), true
	}
	idx := support.binary_search_by(
		mac_roman_encode[:],
		raw_c,
		proc(entry: Mac_Roman_Encode_Entry, key: u16) -> slice.Ordering {
			return slice.cmp(entry.codepoint, key)
		},
	) or_return
	return mac_roman_encode[idx].byte, true
}

// A lookup table for the Mac Roman encoding. This matches the values `128..=255`
// to specific Unicode values.
@(private = "file", rodata)
mac_roman_decode := [128]u16 {
	196,
	197,
	199,
	201,
	209,
	214,
	220,
	225,
	224,
	226,
	228,
	227,
	229,
	231,
	233,
	232,
	234,
	235,
	237,
	236,
	238,
	239,
	241,
	243,
	242,
	244,
	246,
	245,
	250,
	249,
	251,
	252,
	8224,
	176,
	162,
	163,
	167,
	8226,
	182,
	223,
	174,
	169,
	8482,
	180,
	168,
	8800,
	198,
	216,
	8734,
	177,
	8804,
	8805,
	165,
	181,
	8706,
	8721,
	8719,
	960,
	8747,
	170,
	186,
	937,
	230,
	248,
	191,
	161,
	172,
	8730,
	402,
	8776,
	8710,
	171,
	187,
	8230,
	160,
	192,
	195,
	213,
	338,
	339,
	8211,
	8212,
	8220,
	8221,
	8216,
	8217,
	247,
	9674,
	255,
	376,
	8260,
	8364,
	8249,
	8250,
	64257,
	64258,
	8225,
	183,
	8218,
	8222,
	8240,
	194,
	202,
	193,
	203,
	200,
	205,
	206,
	207,
	204,
	211,
	212,
	63743,
	210,
	218,
	219,
	217,
	305,
	710,
	732,
	175,
	728,
	729,
	730,
	184,
	733,
	731,
	711,
}

// An entry of `mac_roman_encode`: a Unicode value and its Mac Roman byte.
@(private)
Mac_Roman_Encode_Entry :: struct {
	codepoint: u16,
	byte:      u8,
}

// A lookup pairing (sorted) Unicode values to Mac Roman values
@(private = "file", rodata)
mac_roman_encode := [128]Mac_Roman_Encode_Entry {
	{160, 202},
	{161, 193},
	{162, 162},
	{163, 163},
	{165, 180},
	{167, 164},
	{168, 172},
	{169, 169},
	{170, 187},
	{171, 199},
	{172, 194},
	{174, 168},
	{175, 248},
	{176, 161},
	{177, 177},
	{180, 171},
	{181, 181},
	{182, 166},
	{183, 225},
	{184, 252},
	{186, 188},
	{187, 200},
	{191, 192},
	{192, 203},
	{193, 231},
	{194, 229},
	{195, 204},
	{196, 128},
	{197, 129},
	{198, 174},
	{199, 130},
	{200, 233},
	{201, 131},
	{202, 230},
	{203, 232},
	{204, 237},
	{205, 234},
	{206, 235},
	{207, 236},
	{209, 132},
	{210, 241},
	{211, 238},
	{212, 239},
	{213, 205},
	{214, 133},
	{216, 175},
	{217, 244},
	{218, 242},
	{219, 243},
	{220, 134},
	{223, 167},
	{224, 136},
	{225, 135},
	{226, 137},
	{227, 139},
	{228, 138},
	{229, 140},
	{230, 190},
	{231, 141},
	{232, 143},
	{233, 142},
	{234, 144},
	{235, 145},
	{236, 147},
	{237, 146},
	{238, 148},
	{239, 149},
	{241, 150},
	{242, 152},
	{243, 151},
	{244, 153},
	{245, 155},
	{246, 154},
	{247, 214},
	{248, 191},
	{249, 157},
	{250, 156},
	{251, 158},
	{252, 159},
	{255, 216},
	{305, 245},
	{338, 206},
	{339, 207},
	{376, 217},
	{402, 196},
	{710, 246},
	{711, 255},
	{728, 249},
	{729, 250},
	{730, 251},
	{731, 254},
	{732, 247},
	{733, 253},
	{937, 189},
	{960, 185},
	{8211, 208},
	{8212, 209},
	{8216, 212},
	{8217, 213},
	{8218, 226},
	{8220, 210},
	{8221, 211},
	{8222, 227},
	{8224, 160},
	{8225, 224},
	{8226, 165},
	{8230, 201},
	{8240, 228},
	{8249, 220},
	{8250, 221},
	{8260, 218},
	{8364, 219},
	{8482, 170},
	{8706, 182},
	{8710, 198},
	{8719, 184},
	{8721, 183},
	{8730, 195},
	{8734, 176},
	{8747, 186},
	{8776, 197},
	{8800, 173},
	{8804, 178},
	{8805, 179},
	{9674, 215},
	{63743, 240},
	{64257, 222},
	{64258, 223},
}
