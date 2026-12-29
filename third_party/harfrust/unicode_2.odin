package mln_third_party_harfrust

// The Unicode properties and canonical (de)composition. Their types and
// constants and `unicode_script` are in unicode.odin, the tables in
// unicode_ucd_table.odin and unicode_emoji_table.odin.

import "core:slice"

// Return one step of canonical decomposition, if one exists.
@(private)
unicode_decompose :: #force_inline proc(codepoint: u32) -> (decomposed: Decomposed, ok: bool) {
	a, b := decompose_impl(codepoint) or_return
	if b == 0 {
		return a, true
	}
	return Decomposed_Pair{a, b}, true
}

@(private)
general_category_is_mark :: proc(self: General_Category) -> bool {
	switch self {
	case GENERAL_CATEGORY_SPACING_MARK, GENERAL_CATEGORY_ENCLOSING_MARK, GENERAL_CATEGORY_NON_SPACING_MARK:
		return true
	}
	return false
}

@(private)
general_category_is_letter :: proc(self: General_Category) -> bool {
	switch self {
	case GENERAL_CATEGORY_LOWERCASE_LETTER,
	     GENERAL_CATEGORY_MODIFIER_LETTER,
	     GENERAL_CATEGORY_OTHER_LETTER,
	     GENERAL_CATEGORY_TITLECASE_LETTER,
	     GENERAL_CATEGORY_UPPERCASE_LETTER:
		return true
	}
	return false
}

@(private)
general_category_flag :: #force_inline proc "contextless" (self: General_Category) -> u32 {
	return 1 << u32(self)
}

@(private)
general_category_flag_unsafe :: #force_inline proc "contextless" (self: General_Category) -> u32 {
	return general_category_flag(self) if self < 32 else 0
}

// `start` must be less than `end`.
@(private)
general_category_in_range_inclusive :: #force_inline proc "contextless" (
	self: General_Category,
	start: General_Category,
	end: General_Category,
) -> bool {
	assert_contextless(start < end)
	range_mask := (u32(1) << (u32(end) + 1)) - (u32(1) << u32(start))
	return general_category_flag_unsafe(self) & range_mask != 0
}

// odinfmt: disable
@(private, rodata)
modified_combining_class := [256]u8 {
	COMBINING_CLASS_NOT_REORDERED,
	COMBINING_CLASS_OVERLAY,
	2, 3, 4, 5, 6,
	COMBINING_CLASS_NUKTA,
	COMBINING_CLASS_KANA_VOICING,
	COMBINING_CLASS_VIRAMA,

	// Hebrew
	MODIFIED_COMBINING_CLASS_CCC10,
	MODIFIED_COMBINING_CLASS_CCC11,
	MODIFIED_COMBINING_CLASS_CCC12,
	MODIFIED_COMBINING_CLASS_CCC13,
	MODIFIED_COMBINING_CLASS_CCC14,
	MODIFIED_COMBINING_CLASS_CCC15,
	MODIFIED_COMBINING_CLASS_CCC16,
	MODIFIED_COMBINING_CLASS_CCC17,
	MODIFIED_COMBINING_CLASS_CCC18,
	MODIFIED_COMBINING_CLASS_CCC19,
	MODIFIED_COMBINING_CLASS_CCC20,
	MODIFIED_COMBINING_CLASS_CCC21,
	MODIFIED_COMBINING_CLASS_CCC22,
	MODIFIED_COMBINING_CLASS_CCC23,
	MODIFIED_COMBINING_CLASS_CCC24,
	MODIFIED_COMBINING_CLASS_CCC25,
	MODIFIED_COMBINING_CLASS_CCC26,

	// Arabic
	MODIFIED_COMBINING_CLASS_CCC27,
	MODIFIED_COMBINING_CLASS_CCC28,
	MODIFIED_COMBINING_CLASS_CCC29,
	MODIFIED_COMBINING_CLASS_CCC30,
	MODIFIED_COMBINING_CLASS_CCC31,
	MODIFIED_COMBINING_CLASS_CCC32,
	MODIFIED_COMBINING_CLASS_CCC33,
	MODIFIED_COMBINING_CLASS_CCC34,
	MODIFIED_COMBINING_CLASS_CCC35,

	// Syriac
	MODIFIED_COMBINING_CLASS_CCC36,

	37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55,
	56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74,
	75, 76, 77, 78, 79, 80, 81, 82, 83,

	// Telugu
	MODIFIED_COMBINING_CLASS_CCC84,
	85, 86, 87, 88, 89, 90,
	MODIFIED_COMBINING_CLASS_CCC91,
	92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102,

	// Thai
	MODIFIED_COMBINING_CLASS_CCC103,
	104, 105, 106,
	MODIFIED_COMBINING_CLASS_CCC107,
	108, 109, 110, 111, 112, 113, 114, 115, 116, 117,

	// Lao
	MODIFIED_COMBINING_CLASS_CCC118,
	119, 120, 121,
	MODIFIED_COMBINING_CLASS_CCC122,
	123, 124, 125, 126, 127, 128,

	// Tibetan
	MODIFIED_COMBINING_CLASS_CCC129,
	MODIFIED_COMBINING_CLASS_CCC130,
	131,
	MODIFIED_COMBINING_CLASS_CCC132,
	133, 134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148,
	149, 150, 151, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164,
	165, 166, 167, 168, 169, 170, 171, 172, 173, 174, 175, 176, 177, 178, 179, 180,
	181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 191, 192, 193, 194, 195, 196,
	197, 198, 199,

	COMBINING_CLASS_ATTACHED_BELOW_LEFT,
	201,
	COMBINING_CLASS_ATTACHED_BELOW,
	203, 204, 205, 206, 207, 208, 209, 210, 211, 212, 213,
	COMBINING_CLASS_ATTACHED_ABOVE,
	215,
	COMBINING_CLASS_ATTACHED_ABOVE_RIGHT,
	217,
	COMBINING_CLASS_BELOW_LEFT,
	219,
	COMBINING_CLASS_BELOW,
	221,
	COMBINING_CLASS_BELOW_RIGHT,
	223,
	COMBINING_CLASS_LEFT,
	225,
	COMBINING_CLASS_RIGHT,
	227,
	COMBINING_CLASS_ABOVE_LEFT,
	229,
	COMBINING_CLASS_ABOVE,
	231,
	COMBINING_CLASS_ABOVE_RIGHT,
	COMBINING_CLASS_DOUBLE_BELOW,
	COMBINING_CLASS_DOUBLE_ABOVE,
	235, 236, 237, 238, 239,
	COMBINING_CLASS_IOTA_SUBSCRIPT,
	241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253, 254,
	COMBINING_CLASS_INVALID,
}
// odinfmt: enable

@(private)
u32_space_fallback :: proc(self: Codepoint) -> Space_Fallback_Space_Code {
	// All GC=Zs chars that can use a fallback.
	switch self {
	case 0x0020:
		return SPACE_FALLBACK_SPACE // SPACE
	case 0x00A0:
		return SPACE_FALLBACK_SPACE // NO-BREAK SPACE
	case 0x2000:
		return SPACE_FALLBACK_SPACE_EM_2 // EN QUAD
	case 0x2001:
		return SPACE_FALLBACK_SPACE_EM // EM QUAD
	case 0x2002:
		return SPACE_FALLBACK_SPACE_EM_2 // EN SPACE
	case 0x2003:
		return SPACE_FALLBACK_SPACE_EM // EM SPACE
	case 0x2004:
		return SPACE_FALLBACK_SPACE_EM_3 // THREE-PER-EM SPACE
	case 0x2005:
		return SPACE_FALLBACK_SPACE_EM_4 // FOUR-PER-EM SPACE
	case 0x2006:
		return SPACE_FALLBACK_SPACE_EM_6 // SIX-PER-EM SPACE
	case 0x2007:
		return SPACE_FALLBACK_SPACE_FIGURE // FIGURE SPACE
	case 0x2008:
		return SPACE_FALLBACK_SPACE_PUNCTUATION // PUNCTUATION SPACE
	case 0x2009:
		return SPACE_FALLBACK_SPACE_EM_5 // THIN SPACE
	case 0x200A:
		return SPACE_FALLBACK_SPACE_EM_16 // HAIR SPACE
	case 0x202F:
		return SPACE_FALLBACK_SPACE_NARROW // NARROW NO-BREAK SPACE
	case 0x205F:
		return SPACE_FALLBACK_SPACE_4_EM_18 // MEDIUM MATHEMATICAL SPACE
	case 0x3000:
		return SPACE_FALLBACK_SPACE_EM // IDEOGRAPHIC SPACE
	case:
		return SPACE_FALLBACK_NOT_SPACE // OGHAM SPACE MARK
	}
}

@(private)
u32_modified_combining_class :: proc(u: Codepoint) -> u8 {
	// Reorder SAKOT to ensure it comes after any tone marks.
	if u == 0x1A60 {
		return 254
	}

	// Reorder PADMA to ensure it comes after any vowel marks.
	if u == 0x0FC6 {
		return 254
	}

	// Reorder TSA -PHRU to reorder before U+0F74
	if u == 0x0F39 {
		return 127
	}

	return modified_combining_class[combining_class_for(u)]
}

// Default_Ignorable codepoints:
//
// Note: While U+115F, U+1160, U+3164 and U+FFA0 are Default_Ignorable,
// we do NOT want to hide them, as the way Uniscribe has implemented them
// is with regular spacing glyphs, and that's the way fonts are made to work.
// As such, we make exceptions for those four.
// Also ignoring U+1BCA0..1BCA3. https://github.com/harfbuzz/harfbuzz/issues/503
//
// Unicode 14.0:
// $ grep '; Default_Ignorable_Code_Point ' DerivedCoreProperties.txt | sed 's/;.*#/#/'
// 00AD          # Cf       SOFT HYPHEN
// 034F          # Mn       COMBINING GRAPHEME JOINER
// 061C          # Cf       ARABIC LETTER MARK
// 115F..1160    # Lo   [2] HANGUL CHOSEONG FILLER..HANGUL JUNGSEONG FILLER
// 17B4..17B5    # Mn   [2] KHMER VOWEL INHERENT AQ..KHMER VOWEL INHERENT AA
// 180B..180D    # Mn   [3] MONGOLIAN FREE VARIATION SELECTOR ONE..MONGOLIAN FREE VARIATION SELECTOR THREE
// 180E          # Cf       MONGOLIAN VOWEL SEPARATOR
// 180F          # Mn       MONGOLIAN FREE VARIATION SELECTOR FOUR
// 200B..200F    # Cf   [5] ZERO WIDTH SPACE..RIGHT-TO-LEFT MARK
// 202A..202E    # Cf   [5] LEFT-TO-RIGHT EMBEDDING..RIGHT-TO-LEFT OVERRIDE
// 2060..2064    # Cf   [5] WORD JOINER..INVISIBLE PLUS
// 2065          # Cn       <reserved-2065>
// 2066..206F    # Cf  [10] LEFT-TO-RIGHT ISOLATE..NOMINAL DIGIT SHAPES
// 3164          # Lo       HANGUL FILLER
// FE00..FE0F    # Mn  [16] VARIATION SELECTOR-1..VARIATION SELECTOR-16
// FEFF          # Cf       ZERO WIDTH NO-BREAK SPACE
// FFA0          # Lo       HALFWIDTH HANGUL FILLER
// FFF0..FFF8    # Cn   [9] <reserved-FFF0>..<reserved-FFF8>
// 1BCA0..1BCA3  # Cf   [4] SHORTHAND FORMAT LETTER OVERLAP..SHORTHAND FORMAT UP STEP
// 1D173..1D17A  # Cf   [8] MUSICAL SYMBOL BEGIN BEAM..MUSICAL SYMBOL END PHRASE
// E0000         # Cn       <reserved-E0000>
// E0001         # Cf       LANGUAGE TAG
// E0002..E001F  # Cn  [30] <reserved-E0002>..<reserved-E001F>
// E0020..E007F  # Cf  [96] TAG SPACE..CANCEL TAG
// E0080..E00FF  # Cn [128] <reserved-E0080>..<reserved-E00FF>
// E0100..E01EF  # Mn [240] VARIATION SELECTOR-17..VARIATION SELECTOR-256
// E01F0..E0FFF  # Cn [3600] <reserved-E01F0>..<reserved-E0FFF>
@(private)
u32_is_default_ignorable :: proc(ch: Codepoint) -> bool {
	switch ch >> 16 {
	case 0x00:
		// BMP, by page
		switch ch >> 8 {
		case 0x00:
			return ch == 0x00AD
		case 0x03:
			return ch == 0x034F
		case 0x06:
			return ch == 0x061C
		case 0x17:
			return 0x17B4 <= ch && ch <= 0x17B5
		case 0x18:
			return 0x180B <= ch && ch <= 0x180F
		case 0x20:
			return (0x200B <= ch && ch <= 0x200F) || (0x202A <= ch && ch <= 0x202E) || (0x2060 <= ch && ch <= 0x206F)
		case 0xFE:
			return (0xFE00 <= ch && ch <= 0xFE0F) || ch == 0xFEFF
		case 0xFF:
			return 0xFFF0 <= ch && ch <= 0xFFF8
		}
	case 0x01:
		return 0x1D173 <= ch && ch <= 0x1D17A
	case 0x0E:
		return 0xE0000 <= ch && ch <= 0xE0FFF
	}
	return false
}

@(private)
u32_is_variation_selector :: proc(self: Codepoint) -> bool {
	// U+180B..180D, U+180F MONGOLIAN FREE VARIATION SELECTORs are handled in the
	// Arabic shaper. No need to match them here.
	return (0x0FE00 <= self && self <= 0x0FE0F) || // VARIATION SELECTOR - 1..16
		(0xE0100 <= self && self <= 0xE01EF) // VARIATION SELECTOR - 17..256
}

@(private)
u32_vertical :: proc(self: Codepoint) -> (vertical: Codepoint, ok: bool) {
	switch self >> 8 {
	case 0x20:
		switch self {
		case 0x2013:
			return 0xfe32, true // EN DASH
		case 0x2014:
			return 0xfe31, true // EM DASH
		case 0x2025:
			return 0xfe30, true // TWO DOT LEADER
		case 0x2026:
			return 0xfe19, true // HORIZONTAL ELLIPSIS
		}
	case 0x30:
		switch self {
		case 0x3001:
			return 0xfe11, true // IDEOGRAPHIC COMMA
		case 0x3002:
			return 0xfe12, true // IDEOGRAPHIC FULL STOP
		case 0x3008:
			return 0xfe3f, true // LEFT ANGLE BRACKET
		case 0x3009:
			return 0xfe40, true // RIGHT ANGLE BRACKET
		case 0x300a:
			return 0xfe3d, true // LEFT DOUBLE ANGLE BRACKET
		case 0x300b:
			return 0xfe3e, true // RIGHT DOUBLE ANGLE BRACKET
		case 0x300c:
			return 0xfe41, true // LEFT CORNER BRACKET
		case 0x300d:
			return 0xfe42, true // RIGHT CORNER BRACKET
		case 0x300e:
			return 0xfe43, true // LEFT WHITE CORNER BRACKET
		case 0x300f:
			return 0xfe44, true // RIGHT WHITE CORNER BRACKET
		case 0x3010:
			return 0xfe3b, true // LEFT BLACK LENTICULAR BRACKET
		case 0x3011:
			return 0xfe3c, true // RIGHT BLACK LENTICULAR BRACKET
		case 0x3014:
			return 0xfe39, true // LEFT TORTOISE SHELL BRACKET
		case 0x3015:
			return 0xfe3a, true // RIGHT TORTOISE SHELL BRACKET
		case 0x3016:
			return 0xfe17, true // LEFT WHITE LENTICULAR BRACKET
		case 0x3017:
			return 0xfe18, true // RIGHT WHITE LENTICULAR BRACKET
		}
	case 0xfe:
		switch self {
		case 0xfe4f:
			return 0xfe34, true // WAVY LOW LINE
		}
	case 0xff:
		switch self {
		case 0xff01:
			return 0xfe15, true // FULLWIDTH EXCLAMATION MARK
		case 0xff08:
			return 0xfe35, true // FULLWIDTH LEFT PARENTHESIS
		case 0xff09:
			return 0xfe36, true // FULLWIDTH RIGHT PARENTHESIS
		case 0xff0c:
			return 0xfe10, true // FULLWIDTH COMMA
		case 0xff1a:
			return 0xfe13, true // FULLWIDTH COLON
		case 0xff1b:
			return 0xfe14, true // FULLWIDTH SEMICOLON
		case 0xff1f:
			return 0xfe16, true // FULLWIDTH QUESTION MARK
		case 0xff3b:
			return 0xfe47, true // FULLWIDTH LEFT SQUARE BRACKET
		case 0xff3d:
			return 0xfe48, true // FULLWIDTH RIGHT SQUARE BRACKET
		case 0xff3f:
			return 0xfe33, true // FULLWIDTH LOW LINE
		case 0xff5b:
			return 0xfe37, true // FULLWIDTH LEFT CURLY BRACKET
		case 0xff5d:
			return 0xfe38, true // FULLWIDTH RIGHT CURLY BRACKET
		}
	}
	return 0, false
}

@(private)
script_for :: proc(cp: u32) -> Script {
	return ucd_sc_map[ucd_sc(int(cp))]
}

@(private)
general_category_for :: proc(cp: u32) -> General_Category {
	return General_Category(ucd_gc(int(cp)))
}

@(private)
combining_class_for :: proc(cp: u32) -> u8 {
	return ucd_ccc(int(cp))
}

@(private)
mirroring_for :: proc(cp: u32) -> (mirrored: Codepoint, ok: bool) {
	delta := ucd_bmg(int(cp))
	if delta == 0 {
		return 0, false
	}
	return u32(i32(cp) + delta), true
}

@(private)
compose_impl :: proc(a: Codepoint, b: Codepoint) -> (ab: Codepoint, ok: bool) {
	// Hangul is handled algorithmically.
	if hangul, composed := compose_hangul(a, b); composed {
		return hangul, true
	}

	if (a & 0xFFFF_F800) == 0x0000 && (b & 0xFFFF_FF80) == 0x0300 {
		// If "a" is small enough and "b" is in the U+0300 range,
		// the composition data is encoded in a 32bit array sorted
		// by "a,b" pair.
		k := HB_CODEPOINT_ENCODE3_11_7_14(a, b, 0)
		index := slice.binary_search_by(ucd_dm2_u32_map[:], k, proc(probe: u32, k: u32) -> slice.Ordering {
			key := probe & HB_CODEPOINT_ENCODE3_11_7_14(0x001F_FFFF, 0x001F_FFFF, 0)
			return slice.cmp(key, k)
		}) or_return

		ab = HB_CODEPOINT_DECODE3_11_7_14_3(ucd_dm2_u32_map[index])
	} else {
		// Otherwise it is stored in a 64bit array sorted by
		// "a,b" pair.
		k := HB_CODEPOINT_ENCODE3(a, b, 0)
		index := slice.binary_search_by(ucd_dm2_u64_map[:], k, proc(probe: u64, k: u64) -> slice.Ordering {
			key := probe & HB_CODEPOINT_ENCODE3(0x001F_FFFF, 0x001F_FFFF, 0)
			return slice.cmp(key, k)
		}) or_return

		ab = HB_CODEPOINT_DECODE3_3(ucd_dm2_u64_map[index])
	}

	return ab, ab != 0
}

// `b` is 0 when `ab` decomposes to a single code point.
@(private)
decompose_impl :: proc(ab: Codepoint) -> (a: Codepoint, b: Codepoint, ok: bool) {
	if ha, hb, decomposed := decompose_hangul(ab); decomposed {
		return ha, hb, true
	}

	i := int(ucd_dm(int(ab)))

	// If no data, there's no decomposition.
	if i == 0 {
		return 0, 0, false
	}
	i -= 1

	if i < len(ucd_dm1_p0_map) {
		return u32(ucd_dm1_p0_map[i]), 0, true
	}
	i -= len(ucd_dm1_p0_map)

	if i < len(ucd_dm1_p2_map) {
		return 0x20000 | u32(ucd_dm1_p2_map[i]), 0, true
	}
	i -= len(ucd_dm1_p2_map)

	if i < len(ucd_dm2_u32_map) {
		v := ucd_dm2_u32_map[i]
		return HB_CODEPOINT_DECODE3_11_7_14_1(v), HB_CODEPOINT_DECODE3_11_7_14_2(v), true
	}
	i -= len(ucd_dm2_u32_map)

	v := ucd_dm2_u64_map[i]
	return HB_CODEPOINT_DECODE3_1(v), HB_CODEPOINT_DECODE3_2(v), true
}

@(private = "file")
S_BASE :: u32(0xAC00)
@(private = "file")
L_BASE :: u32(0x1100)
@(private = "file")
V_BASE :: u32(0x1161)
@(private = "file")
T_BASE :: u32(0x11A7)
@(private = "file")
L_COUNT :: u32(19)
@(private = "file")
V_COUNT :: u32(21)
@(private = "file")
T_COUNT :: u32(28)
@(private = "file")
N_COUNT :: V_COUNT * T_COUNT
@(private = "file")
S_COUNT :: L_COUNT * N_COUNT

@(private = "file")
compose_hangul :: proc(l: Codepoint, v: Codepoint) -> (ab: Codepoint, ok: bool) {
	if L_BASE <= l && l < (L_BASE + L_COUNT) && V_BASE <= v && v < (V_BASE + V_COUNT) {
		return S_BASE + (l - L_BASE) * N_COUNT + (v - V_BASE) * T_COUNT, true
	}
	if S_BASE <= l &&
	   l <= (S_BASE + S_COUNT - T_COUNT) &&
	   T_BASE < v &&
	   v < (T_BASE + T_COUNT) &&
	   (l - S_BASE) % T_COUNT == 0 {
		return l + (v - T_BASE), true
	}
	return 0, false
}

@(private = "file")
decompose_hangul :: proc(ab: Codepoint) -> (a: Codepoint, b: Codepoint, ok: bool) {
	si := ab - S_BASE // Wraps below S_BASE, and is too large then.
	if si >= S_COUNT {
		return 0, 0, false
	}
	if si % T_COUNT != 0 {
		// LV,T
		return S_BASE + (si / T_COUNT) * T_COUNT, T_BASE + (si % T_COUNT), true
	}
	// L,V
	return L_BASE + (si / N_COUNT), V_BASE + (si % N_COUNT) / T_COUNT, true
}
