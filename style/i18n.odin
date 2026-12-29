package mln_style

import "mln:support"
import unicode_properties "mln:third_party/unicode_properties"

// The block tables cover the Basic Multilingual Plane: a character beyond it
// is in none of them.

// Whether `codepoint` is in `first..=last`.
@(private = "file")
is_in_range :: proc(chr: rune, first: u32, last: u32) -> bool {
	return first <= u32(chr) && u32(chr) <= last
}

// The following table comes from
// <http://www.unicode.org/Public/12.0.0/ucd/Blocks.txt>. Keep it synchronized
// with <http://www.unicode.org/Public/UCD/latest/ucd/Blocks.txt>. One proc per
// block.

// U+0080..=U+00FF.
@(private = "file")
is_in_latin1_supplement :: proc(chr: rune) -> bool {
	return 0x0080 <= u32(chr) && u32(chr) <= 0x00FF
}

// U+0600..=U+06FF.
@(private = "file")
is_in_arabic :: proc(chr: rune) -> bool {
	return 0x0600 <= u32(chr) && u32(chr) <= 0x06FF
}

// U+0750..=U+077F.
@(private = "file")
is_in_arabic_supplement :: proc(chr: rune) -> bool {
	return 0x0750 <= u32(chr) && u32(chr) <= 0x077F
}

// U+08A0..=U+08FF.
@(private = "file")
is_in_arabic_extended_a :: proc(chr: rune) -> bool {
	return 0x08A0 <= u32(chr) && u32(chr) <= 0x08FF
}

// U+1100..=U+11FF.
@(private = "file")
is_in_hangul_jamo :: proc(chr: rune) -> bool {
	return 0x1100 <= u32(chr) && u32(chr) <= 0x11FF
}

// U+1400..=U+167F.
@(private = "file")
is_in_unified_canadian_aboriginal_syllabics :: proc(chr: rune) -> bool {
	return 0x1400 <= u32(chr) && u32(chr) <= 0x167F
}

// U+18B0..=U+18FF.
@(private = "file")
is_in_unified_canadian_aboriginal_syllabics_extended :: proc(chr: rune) -> bool {
	return 0x18B0 <= u32(chr) && u32(chr) <= 0x18FF
}

// U+2000..=U+206F.
@(private = "file")
is_in_general_punctuation :: proc(chr: rune) -> bool {
	return 0x2000 <= u32(chr) && u32(chr) <= 0x206F
}

// U+2100..=U+214F.
@(private = "file")
is_in_letterlike_symbols :: proc(chr: rune) -> bool {
	return 0x2100 <= u32(chr) && u32(chr) <= 0x214F
}

// U+2150..=U+218F.
@(private = "file")
is_in_number_forms :: proc(chr: rune) -> bool {
	return 0x2150 <= u32(chr) && u32(chr) <= 0x218F
}

// U+2300..=U+23FF.
@(private = "file")
is_in_miscellaneous_technical :: proc(chr: rune) -> bool {
	return 0x2300 <= u32(chr) && u32(chr) <= 0x23FF
}

// U+2400..=U+243F.
@(private = "file")
is_in_control_pictures :: proc(chr: rune) -> bool {
	return 0x2400 <= u32(chr) && u32(chr) <= 0x243F
}

// U+2440..=U+245F.
@(private = "file")
is_in_optical_character_recognition :: proc(chr: rune) -> bool {
	return 0x2440 <= u32(chr) && u32(chr) <= 0x245F
}

// U+2460..=U+24FF.
@(private = "file")
is_in_enclosed_alphanumerics :: proc(chr: rune) -> bool {
	return 0x2460 <= u32(chr) && u32(chr) <= 0x24FF
}

// U+25A0..=U+25FF.
@(private = "file")
is_in_geometric_shapes :: proc(chr: rune) -> bool {
	return 0x25A0 <= u32(chr) && u32(chr) <= 0x25FF
}

// U+2B00..=U+2BFF.
@(private = "file")
is_in_miscellaneous_symbols_and_arrows :: proc(chr: rune) -> bool {
	return 0x2B00 <= u32(chr) && u32(chr) <= 0x2BFF
}

// U+2E80..=U+2EFF.
@(private = "file")
is_in_cjk_radicals_supplement :: proc(chr: rune) -> bool {
	return 0x2E80 <= u32(chr) && u32(chr) <= 0x2EFF
}

// U+2F00..=U+2FDF.
@(private = "file")
is_in_kangxi_radicals :: proc(chr: rune) -> bool {
	return 0x2F00 <= u32(chr) && u32(chr) <= 0x2FDF
}

// U+2FF0..=U+2FFF.
@(private = "file")
is_in_ideographic_description_characters :: proc(chr: rune) -> bool {
	return 0x2FF0 <= u32(chr) && u32(chr) <= 0x2FFF
}

// U+3000..=U+303F.
@(private = "file")
is_in_cjk_symbols_and_punctuation :: proc(chr: rune) -> bool {
	return 0x3000 <= u32(chr) && u32(chr) <= 0x303F
}

// U+3040..=U+309F.
@(private = "file")
is_in_hiragana :: proc(chr: rune) -> bool {
	return 0x3040 <= u32(chr) && u32(chr) <= 0x309F
}

// U+30A0..=U+30FF.
@(private = "file")
is_in_katakana :: proc(chr: rune) -> bool {
	return 0x30A0 <= u32(chr) && u32(chr) <= 0x30FF
}

// U+3100..=U+312F.
@(private = "file")
is_in_bopomofo :: proc(chr: rune) -> bool {
	return 0x3100 <= u32(chr) && u32(chr) <= 0x312F
}

// U+3130..=U+318F.
@(private = "file")
is_in_hangul_compatibility_jamo :: proc(chr: rune) -> bool {
	return 0x3130 <= u32(chr) && u32(chr) <= 0x318F
}

// U+3190..=U+319F.
@(private = "file")
is_in_kanbun :: proc(chr: rune) -> bool {
	return 0x3190 <= u32(chr) && u32(chr) <= 0x319F
}

// U+31A0..=U+31BF.
@(private = "file")
is_in_bopomofo_extended :: proc(chr: rune) -> bool {
	return 0x31A0 <= u32(chr) && u32(chr) <= 0x31BF
}

// U+31C0..=U+31EF.
@(private = "file")
is_in_cjk_strokes :: proc(chr: rune) -> bool {
	return 0x31C0 <= u32(chr) && u32(chr) <= 0x31EF
}

// U+31F0..=U+31FF.
@(private = "file")
is_in_katakana_phonetic_extensions :: proc(chr: rune) -> bool {
	return 0x31F0 <= u32(chr) && u32(chr) <= 0x31FF
}

// U+3200..=U+32FF.
@(private = "file")
is_in_enclosed_cjk_letters_and_months :: proc(chr: rune) -> bool {
	return 0x3200 <= u32(chr) && u32(chr) <= 0x32FF
}

// U+3300..=U+33FF.
@(private = "file")
is_in_cjk_compatibility :: proc(chr: rune) -> bool {
	return 0x3300 <= u32(chr) && u32(chr) <= 0x33FF
}

// U+3400..=U+4DBF.
@(private = "file")
is_in_cjk_unified_ideographs_extension_a :: proc(chr: rune) -> bool {
	return 0x3400 <= u32(chr) && u32(chr) <= 0x4DBF
}

// U+4DC0..=U+4DFF.
@(private = "file")
is_in_yijing_hexagram_symbols :: proc(chr: rune) -> bool {
	return 0x4DC0 <= u32(chr) && u32(chr) <= 0x4DFF
}

// U+4E00..=U+9FFF.
@(private = "file")
is_in_cjk_unified_ideographs :: proc(chr: rune) -> bool {
	return 0x4E00 <= u32(chr) && u32(chr) <= 0x9FFF
}

// U+A000..=U+A48F.
@(private = "file")
is_in_yi_syllables :: proc(chr: rune) -> bool {
	return 0xA000 <= u32(chr) && u32(chr) <= 0xA48F
}

// U+A490..=U+A4CF.
@(private = "file")
is_in_yi_radicals :: proc(chr: rune) -> bool {
	return 0xA490 <= u32(chr) && u32(chr) <= 0xA4CF
}

// U+A960..=U+A97F.
@(private = "file")
is_in_hangul_jamo_extended_a :: proc(chr: rune) -> bool {
	return 0xA960 <= u32(chr) && u32(chr) <= 0xA97F
}

// U+AC00..=U+D7AF.
@(private = "file")
is_in_hangul_syllables :: proc(chr: rune) -> bool {
	return 0xAC00 <= u32(chr) && u32(chr) <= 0xD7AF
}

// U+D7B0..=U+D7FF.
@(private = "file")
is_in_hangul_jamo_extended_b :: proc(chr: rune) -> bool {
	return 0xD7B0 <= u32(chr) && u32(chr) <= 0xD7FF
}

// U+E000..=U+F8FF.
@(private = "file")
is_in_private_use_area :: proc(chr: rune) -> bool {
	return 0xE000 <= u32(chr) && u32(chr) <= 0xF8FF
}

// U+F900..=U+FAFF.
@(private = "file")
is_in_cjk_compatibility_ideographs :: proc(chr: rune) -> bool {
	return 0xF900 <= u32(chr) && u32(chr) <= 0xFAFF
}

// U+FB50..=U+FDFF.
@(private = "file")
is_in_arabic_presentation_forms_a :: proc(chr: rune) -> bool {
	return 0xFB50 <= u32(chr) && u32(chr) <= 0xFDFF
}

// U+FE10..=U+FE1F.
@(private = "file")
is_in_vertical_forms :: proc(chr: rune) -> bool {
	return 0xFE10 <= u32(chr) && u32(chr) <= 0xFE1F
}

// U+FE30..=U+FE4F.
@(private = "file")
is_in_cjk_compatibility_forms :: proc(chr: rune) -> bool {
	return 0xFE30 <= u32(chr) && u32(chr) <= 0xFE4F
}

// U+FE50..=U+FE6F.
@(private = "file")
is_in_small_form_variants :: proc(chr: rune) -> bool {
	return 0xFE50 <= u32(chr) && u32(chr) <= 0xFE6F
}

// U+FE70..=U+FEFF.
@(private = "file")
is_in_arabic_presentation_forms_b :: proc(chr: rune) -> bool {
	return 0xFE70 <= u32(chr) && u32(chr) <= 0xFEFF
}

// U+FF00..=U+FFEF.
@(private = "file")
is_in_halfwidth_and_fullwidth_forms :: proc(chr: rune) -> bool {
	return 0xFF00 <= u32(chr) && u32(chr) <= 0xFFEF
}

// An entry of `vertical_punctuation`: a punctuation character and its
// vertical form.
@(private)
Vertical_Punctuation_Entry :: struct {
	horizontal: rune,
	vertical:   rune,
}

// The vertical form of each punctuation character, sorted by key.
@(private, rodata)
vertical_punctuation := [83]Vertical_Punctuation_Entry {
	{'\u0021', '\ufe15'}, // ! ︕
	{'\u0023', '\uff03'}, // # ＃
	{'\u0024', '\uff04'}, // $ ＄
	{'\u0025', '\uff05'}, // % ％
	{'\u0026', '\uff06'}, // & ＆
	{'\u0028', '\ufe35'}, // ( ︵
	{'\u0029', '\ufe36'}, // ) ︶
	{'\u002a', '\uff0a'}, // * ＊
	{'\u002b', '\uff0b'}, // + ＋
	{'\u002c', '\ufe10'}, // , ︐
	{'\u002d', '\ufe32'}, // - ︲
	{'\u002e', '\u30fb'}, // . ・
	{'\u002f', '\uff0f'}, // / ／
	{'\u003a', '\ufe13'}, // : ︓
	{'\u003b', '\ufe14'}, // ; ︔
	{'\u003c', '\ufe3f'}, // < ︿
	{'\u003d', '\uff1d'}, // = ＝
	{'\u003e', '\ufe40'}, // > ﹀
	{'\u003f', '\ufe16'}, // ? ︖
	{'\u0040', '\uff20'}, // @ ＠
	{'\u005b', '\ufe47'}, // [ ﹇
	{'\u005c', '\uff3c'}, // \ ＼
	{'\u005d', '\ufe48'}, // ] ﹈
	{'\u005e', '\uff3e'}, // ^ ＾
	{'\u005f', '\ufe33'}, // _ ︳
	{'\u0060', '\uff40'}, // ` ｀
	{'\u007b', '\ufe37'}, // { ︷
	{'\u007c', '\u2015'}, // | ―
	{'\u007d', '\ufe38'}, // } ︸
	{'\u007e', '\uff5e'}, // ~ ～
	{'\u00a2', '\uffe0'}, // ¢ ￠
	{'\u00a3', '\uffe1'}, // £ ￡
	{'\u00a5', '\uffe5'}, // ¥ ￥
	{'\u00a6', '\uffe4'}, // ¦ ￤
	{'\u00ac', '\uffe2'}, // ¬ ￢
	{'\u00af', '\uffe3'}, // ¯ ￣
	{'\u2013', '\ufe32'}, // – ︲
	{'\u2014', '\ufe31'}, // — ︱
	{'\u2018', '\ufe43'}, // ‘ ﹃
	{'\u2019', '\ufe44'}, // ’ ﹄
	{'\u201c', '\ufe41'}, // “ ﹁
	{'\u201d', '\ufe42'}, // ” ﹂
	{'\u2026', '\ufe19'}, // … ︙
	{'\u2027', '\u30fb'}, // ‧ ・
	{'\u20a9', '\uffe6'}, // ₩ ￦
	{'\u3001', '\ufe11'}, // 、 ︑
	{'\u3002', '\ufe12'}, // 。 ︒
	{'\u3008', '\ufe3f'}, // 〈 ︿
	{'\u3009', '\ufe40'}, // 〉 ﹀
	{'\u300a', '\ufe3d'}, // 《 ︽
	{'\u300b', '\ufe3e'}, // 》 ︾
	{'\u300c', '\ufe41'}, // 「 ﹁
	{'\u300d', '\ufe42'}, // 」 ﹂
	{'\u300e', '\ufe43'}, // 『 ﹃
	{'\u300f', '\ufe44'}, // 』 ﹄
	{'\u3010', '\ufe3b'}, // 【 ︻
	{'\u3011', '\ufe3c'}, // 】 ︼
	{'\u3014', '\ufe39'}, // 〔 ︹
	{'\u3015', '\ufe3a'}, // 〕 ︺
	{'\u3016', '\ufe17'}, // 〖 ︗
	{'\u3017', '\ufe18'}, // 〗 ︘
	{'\uff01', '\ufe15'}, // ！ ︕
	{'\uff08', '\ufe35'}, // （ ︵
	{'\uff09', '\ufe36'}, // ） ︶
	{'\uff0c', '\ufe10'}, // ， ︐
	{'\uff0d', '\ufe32'}, // － ︲
	{'\uff0e', '\u30fb'}, // ． ・
	{'\uff1a', '\ufe13'}, // ： ︓
	{'\uff1b', '\ufe14'}, // ； ︔
	{'\uff1c', '\ufe3f'}, // ＜ ︿
	{'\uff1e', '\ufe40'}, // ＞ ﹀
	{'\uff1f', '\ufe16'}, // ？ ︖
	{'\uff3b', '\ufe47'}, // ［ ﹇
	{'\uff3d', '\ufe48'}, // ］ ﹈
	{'\uff3f', '\ufe33'}, // ＿ ︳
	{'\uff5b', '\ufe37'}, // ｛ ︷
	{'\uff5c', '\u2015'}, // ｜ ―
	{'\uff5d', '\ufe38'}, // ｝ ︸
	{'\uff5f', '\ufe35'}, // ｟ ︵
	{'\uff60', '\ufe36'}, // ｠ ︶
	{'\uff61', '\ufe12'}, // ｡ ︒
	{'\uff62', '\ufe41'}, // ｢ ﹁
	{'\uff63', '\ufe42'}, // ｣ ﹂
}

@(private = "file")
vertical_punctuation_contains :: proc(chr: rune) -> bool {
	_, ok := verticalize_punctuation(chr)
	return ok
}

// Whether letter spacing applies to `chr` (it doesn't to Arabic).
@(private, require_results)
char_allows_letter_spacing :: proc(chr: rune) -> bool {
	return !is_char_in_complex_shaping_script(chr)
}

// Returns whether the given string can be displayed with letter-spacing.
// False for Arabic scripts, where letter-spacing will break ligatures.
@(require_results)
allows_letter_spacing :: proc(string_: []rune) -> bool {
	for c in string_ {
		char_allows_letter_spacing(c) or_return
	}
	return true
}

// Conservative set of characters expected to have relatively fixed sizes
// and advances.
@(require_results)
allows_fixed_width_glyph_generation :: proc(chr: rune) -> bool {
	// Ranges in the BMP alone: glyph PBFs, and so the glyphs generated in
	// their place, cover only the BMP.
	// Bopomofo tone marks.
	if is_in_range(chr, 0x02EA, 0x02EB) {
		return true
	}
	// Hangul Jamo.
	return is_in_hangul_jamo(chr) ||
		// CJK Radicals Supplement, Kangxi Radicals.
		is_in_cjk_radicals_supplement(chr) ||
		is_in_kangxi_radicals(chr) ||
		// CJK Symbols and Punctuation, Hiragana, Katakana.
		is_in_cjk_symbols_and_punctuation(chr) ||
		is_in_hiragana(chr) ||
		is_in_katakana(chr) ||
		// Bopomofo.
		is_in_range(chr, 0x3105, 0x312F) ||
		// Hangul Compatibility Jamo.
		is_in_range(chr, 0x3131, 0x318E) ||
		// Bopomofo Extended through CJK Unified Ideographs Extension A.
		is_in_bopomofo_extended(chr) ||
		is_in_cjk_strokes(chr) ||
		is_in_katakana_phonetic_extensions(chr) ||
		is_in_enclosed_cjk_letters_and_months(chr) ||
		is_in_cjk_compatibility(chr) ||
		is_in_cjk_unified_ideographs_extension_a(chr) ||
		// CJK Unified Ideographs and Yi Syllables.
		is_in_cjk_unified_ideographs(chr) ||
		is_in_range(chr, 0xA000, 0xA48C) ||
		// Yi Radicals.
		is_in_range(chr, 0xA490, 0xA4C6) ||
		// Hangul Jamo Extended-A.
		is_in_range(chr, 0xA960, 0xA97C) ||
		// Hangul Syllables and Hangul Jamo Extended-B.
		is_in_hangul_syllables(chr) ||
		is_in_range(chr, 0xD7B0, 0xD7C6) ||
		// Hangul Jamo Extended-B.
		is_in_range(chr, 0xD7CB, 0xD7FB) ||
		// CJK Compatibility Ideographs.
		is_in_range(chr, 0xF900, 0xFA6D) ||
		// CJK Compatibility Ideographs.
		is_in_range(chr, 0xFA70, 0xFAD9) ||
		// Vertical Forms.
		is_in_vertical_forms(chr) ||
		// CJK Compatibility Forms.
		is_in_cjk_compatibility_forms(chr) ||
		// Halfwidth and Fullwidth Forms.
		is_in_halfwidth_and_fullwidth_forms(chr)
}

// Returns whether the whole 256-codepoint glyph range that starts at
// `range_start` can be generated locally. Use this for range-level decisions
// because some ranges are mixed. Code points past U+FFFF wrap around, and
// surrogates can't be generated.
@(require_results)
glyph_range_is_entirely_locally_generated :: proc(range_start: u16) -> bool {
	// Some ranges (notably 0xFF00, where Halfwidth/Fullwidth Forms ends at
	// 0xFFEF and the Specials block continues to 0xFFFD) mix locally-rendered
	// and non-local codepoints, so it is not safe to infer the whole range
	// from the first codepoint alone.
	GLYPHS_PER_RANGE :: u32(256)
	for offset in 0 ..< GLYPHS_PER_RANGE {
		codepoint := u32(range_start) + offset
		// A surrogate is no character.
		if 0xD800 <= codepoint && codepoint <= 0xDFFF {
			return false
		}
		allows_fixed_width_glyph_generation(rune(codepoint)) or_return
	}
	return true
}

// The following logic comes from
// <http://www.unicode.org/Public/12.0.0/ucd/VerticalOrientation.txt>.
// Keep it synchronized with
// <http://www.unicode.org/Public/UCD/latest/ucd/VerticalOrientation.txt>.
// The data file denotes with “U” or “Tu” any codepoint that may be drawn
// upright in vertical text but does not distinguish between upright and
// “neutral” characters.

// Returns true if the given Unicode codepoint identifies a character with
// upright orientation.
//
// A character has upright orientation if it is drawn upright (unrotated)
// whether the line is oriented horizontally or vertically, even if both
// adjacent characters can be rotated. For example, a Chinese character is
// always drawn upright. An uprightly oriented character causes an adjacent
// “neutral” character to be drawn upright as well.
@(require_results)
has_upright_vertical_orientation :: proc(chr: rune) -> bool {
	// ˪ ˫
	if chr == '\u02EA' || chr == '\u02EB' {
		return true
	}

	// Return early for characters outside all ranges whose characters remain
	// upright in vertical writing mode.
	if chr < '\u1100' {
		return false
	}

	if is_in_bopomofo(chr) || is_in_bopomofo_extended(chr) {
		return true
	}
	if is_in_cjk_compatibility_forms(chr) && !is_in_range(chr, 0xFE49, 0xFE4F) {
		return true
	}
	if is_in_cjk_compatibility(chr) ||
	   is_in_cjk_compatibility_ideographs(chr) ||
	   is_in_cjk_radicals_supplement(chr) ||
	   is_in_cjk_strokes(chr) {
		return true
	}
	// Without 〰, U+3030.
	if is_in_cjk_symbols_and_punctuation(chr) &&
	   !is_in_range(chr, 0x3008, 0x3011) &&
	   !is_in_range(chr, 0x3014, 0x301F) &&
	   chr != '\u3030' {
		return true
	}
	if is_in_cjk_unified_ideographs(chr) ||
	   is_in_cjk_unified_ideographs_extension_a(chr) ||
	   is_in_enclosed_cjk_letters_and_months(chr) ||
	   is_in_hangul_compatibility_jamo(chr) ||
	   is_in_hangul_jamo(chr) ||
	   is_in_hangul_jamo_extended_a(chr) ||
	   is_in_hangul_jamo_extended_b(chr) ||
	   is_in_hangul_syllables(chr) ||
	   is_in_hiragana(chr) ||
	   is_in_ideographic_description_characters(chr) ||
	   is_in_kanbun(chr) ||
	   is_in_kangxi_radicals(chr) {
		return true
	}
	// Without ー.
	if is_in_katakana(chr) && chr != '\u30FC' {
		return true
	}
	if is_in_katakana_phonetic_extensions(chr) {
		return true
	}
	if is_in_halfwidth_and_fullwidth_forms(chr) {
		switch chr {
		// （ ） － ［ ］ ＿ ￣
		case '\uFF08', '\uFF09', '\uFF0D', '\uFF3B', '\uFF3D', '\uFF3F', '\uFFE3':
		case '\uFF1A' ..= '\uFF1E', '\uFF5B' ..= '\uFFDF', '\uFFE8' ..= '\uFFEF':
		case:
			return true
		}
	}
	if is_in_small_form_variants(chr) && !is_in_range(chr, 0xFE58, 0xFE5E) && !is_in_range(chr, 0xFE63, 0xFE66) {
		return true
	}
	if is_in_unified_canadian_aboriginal_syllabics(chr) ||
	   is_in_unified_canadian_aboriginal_syllabics_extended(chr) ||
	   is_in_vertical_forms(chr) ||
	   is_in_yijing_hexagram_symbols(chr) ||
	   is_in_yi_syllables(chr) ||
	   is_in_yi_radicals(chr) {
		return true
	}

	return false
}

// Returns true if the given Unicode codepoint identifies a character with
// neutral orientation.
//
// A character has neutral orientation if it may be drawn rotated or
// unrotated when the line is oriented vertically, depending on the
// orientation of the adjacent characters. For example, along a verticlly
// oriented line, the vulgar fraction ½ is drawn upright among Chinese
// characters but rotated among Latin letters. A neutrally oriented character
// does not influence whether an adjacent character is drawn upright or
// rotated.
@(private, require_results)
has_neutral_vertical_orientation :: proc(chr: rune) -> bool {
	if is_in_latin1_supplement(chr) {
		switch chr {
		// § © ® ± ¼ ½ ¾ × ÷
		case '\u00A7', '\u00A9', '\u00AE', '\u00B1', '\u00BC', '\u00BD', '\u00BE', '\u00D7', '\u00F7':
			return true
		}
	}
	if is_in_general_punctuation(chr) {
		switch chr {
		// ‖ † ‡ ‰ ‱ ※ ‼
		case '\u2016', '\u2020', '\u2021', '\u2030', '\u2031', '\u203B', '\u203C':
			return true
		// ⁂ ⁇ ⁈ ⁉ ⁑
		case '\u2042', '\u2047', '\u2048', '\u2049', '\u2051':
			return true
		}
	}
	if is_in_letterlike_symbols(chr) || is_in_number_forms(chr) {
		return true
	}
	if is_in_miscellaneous_technical(chr) {
		switch chr {
		case '\u2300' ..= '\u2307', '\u230C' ..= '\u231F', '\u2324' ..= '\u2328':
			return true
		// ⌫ ⏏
		case '\u232B', '\u23CF':
			return true
		case '\u237D' ..= '\u239A', '\u23BE' ..= '\u23CD', '\u23D1' ..= '\u23DB', '\u23E2' ..= '\u23FF':
			return true
		}
	}
	if is_in_control_pictures(chr) ||
	   is_in_optical_character_recognition(chr) ||
	   is_in_enclosed_alphanumerics(chr) ||
	   is_in_geometric_shapes(chr) {
		return true
	}
	if is_in_miscellaneous_symbols_and_arrows(chr) &&
	   (is_in_range(chr, 0x2B12, 0x2B2F) || is_in_range(chr, 0x2B50, 0x2B59) || is_in_range(chr, 0x2BB8, 0x2BEB)) {
		return true
	}
	if is_in_cjk_symbols_and_punctuation(chr) ||
	   is_in_katakana(chr) ||
	   is_in_private_use_area(chr) ||
	   is_in_cjk_compatibility_forms(chr) ||
	   is_in_small_form_variants(chr) ||
	   is_in_halfwidth_and_fullwidth_forms(chr) {
		return true
	}
	switch chr {
	// ∞ ∴ ∵
	case '\u221E', '\u2234', '\u2235':
		return true
	case '\u2700' ..= '\u2767', '\u2776' ..= '\u2793':
		return true
	// Object replacement character, replacement character.
	case '\uFFFC', '\uFFFD':
		return true
	}
	return false
}

// Returns true if the given Unicode codepoint identifies a character with
// rotated orientation.
//
// A character has rotated orientation if it is drawn rotated when the line
// is oriented vertically, even if both adjacent characters are upright. For
// example, a Latin letter is drawn rotated along a vertical line. A rotated
// character causes an adjacent “neutral” character to be drawn rotated as
// well.
@(private, require_results)
has_rotated_vertical_orientation :: proc(chr: rune) -> bool {
	return !(has_upright_vertical_orientation(chr) || has_neutral_vertical_orientation(chr))
}

// Returns a copy of the given string with punctuation characters replaced
// with their vertical forms wherever applicable.
//
// Replaces "horizontal" with "vertical" punctuation in place. Does not re-order
// or change length of string (the sections of a formatted text depend on it). A
// NUL neighbor counts as no neighbor.
//
// Returns memory from `allocator`.
@(require_results)
verticalize_punctuation_str :: proc(input: []rune, allocator := context.allocator) -> []rune {
	// A neighbor allows the replacement unless it is rotated and has no
	// vertical form of its own. An index past either end is no neighbor.
	allows :: proc(input: []rune, neighbor: int) -> bool {
		if neighbor < 0 || neighbor >= len(input) {
			return true
		}
		c := input[neighbor]
		return c == 0 || !has_rotated_vertical_orientation(c) || vertical_punctuation_contains(c)
	}
	output := make([]rune, len(input), allocator)
	for c, i in input {
		can_replace_punctuation := allows(input, i + 1) && allows(input, i - 1)
		output[i] = (verticalize_punctuation(c) or_else c) if can_replace_punctuation else c
	}
	return output
}

// Returns the form of the given character appropriate for vertical text:
// the character’s specialized vertical form, if it has one.
@(require_results)
verticalize_punctuation :: proc(chr: rune) -> (form: rune, ok: bool) {
	index := support.binary_search_by_key(
		vertical_punctuation[:],
		chr,
		proc(entry: Vertical_Punctuation_Entry) -> rune {return entry.horizontal},
	) or_return
	return vertical_punctuation[index].vertical, true
}

// Whether `chr` is in a script that glyph PBFs can render legibly without
// OpenType shaping.
//
// Glyph PBFs hold one BMP bitmap per code point and apply no `GSUB`/`GPOS`
// rules, so this allowlists only the BMP scripts and common ranges that render
// legibly one code point at a time (plus Arabic, whose joining forms
// `mln_engine` shapes into presentation forms). Combining marks, characters
// outside the BMP, and scripts that require shaping (Indic, Sinhala, Thai,
// Lao, Tibetan, Myanmar, Khmer, Javanese, Thaana, Syriac, Mongolian, etc.)
// return `false` so that font faces or system fonts shape them instead.
@(require_results)
char_in_supported_script :: proc(chr: rune) -> bool {
	if u32(chr) > 0xFFFF || is_mark(chr) {
		return false
	}
	switch chr {
	// Basic Latin through Armenian, Hebrew, and Arabic (with Supplement
	// and Extended-A; combining marks are excluded above).
	case 0 ..= '\u06FF',
	     '\u0750' ..= '\u077F',
	     '\u08A0' ..= '\u08FF',
	     // Georgian, Ethiopic, Cherokee, Canadian Aboriginal Syllabics,
	     // Ogham, and Runic.
	     '\u10A0' ..= '\u10FF',
	     '\u1200' ..= '\u16FF',
	     '\u18B0' ..= '\u18FF',
	     // Georgian Extended, Phonetic Extensions, Latin Extended
	     // Additional, and Greek Extended.
	     '\u1C90' ..= '\u1CBF',
	     '\u1D00' ..= '\u1FFF',
	     // General Punctuation through Dingbats, Glagolitic, Latin-C,
	     // Coptic, Georgian Supplement, Tifinagh, Ethiopic Extended, CJK,
	     // Kana, Bopomofo, Yi, Lisu, Vai, Cyrillic-B, Bamum, and Latin-D.
	     '\u2000' ..= '\uA7FF',
	     // Ethiopic Extended-A, Latin Extended-E, and Cherokee Supplement.
	     '\uAB00' ..= '\uABBF',
	     // Precomposed Hangul Syllables.
	     '\uAC00' ..= '\uD7AF',
	     // Private Use Area (inline image placeholders), CJK Compatibility,
	     // Presentation Forms, Vertical Forms, Halfwidth/Fullwidth, and
	     // Specials.
	     '\uE000' ..= '\uFFFF':
		return true
	}
	return false
}

// Whether every character of `input` is in a supported script.
is_string_in_supported_script :: proc(input: string) -> bool {
	for c in input {
		char_in_supported_script(c) or_return
	}
	return true
}

@(require_results)
is_char_in_complex_shaping_script :: proc(chr: rune) -> bool {
	return(
		is_in_arabic(chr) ||
		is_in_arabic_supplement(chr) ||
		is_in_arabic_extended_a(chr) ||
		is_in_arabic_presentation_forms_a(chr) ||
		is_in_arabic_presentation_forms_b(chr) \
	)
}

@(require_results)
is_whitespace :: proc(chr: rune) -> bool {
	return(
		chr == '\u0020' ||
		chr == '\u0009' ||
		chr == '\u000A' ||
		chr == '\u000B' ||
		chr == '\u000C' ||
		chr == '\u000D' \
	)
}

@(require_results)
is_digit :: proc(chr: rune) -> bool {
	return unicode_properties.rune_general_category(chr) == .Decimal_Number
}

@(require_results)
is_uppercase :: proc(chr: rune) -> bool {
	return unicode_properties.rune_general_category(chr) == .Uppercase_Letter
}

// Whether `chr` is in one of Unicode's punctuation or symbol categories.
@(require_results)
is_punctuation_or_symbol :: proc(chr: rune) -> bool {
	group := unicode_properties.rune_general_category_group(chr)
	return group == .Punctuation || group == .Symbol
}

// Whether `chr` has the Unicode `Variation_Selector` property, so it selects
// a variant of the character before it.
@(require_results)
is_variation_selector :: proc(chr: rune) -> bool {
	switch chr {
	case '\u180B' ..= '\u180D', '\u180F', '\uFE00' ..= '\uFE0F', '\U000E0100' ..= '\U000E01EF':
		return true
	}
	return false
}

// Whether `chr` is Unicode whitespace that allows or forces a line break
// (every `White_Space` character except non-breaking spaces).
@(require_results)
is_breaking_whitespace :: proc(chr: rune) -> bool {
	return support.is_whitespace(chr) && chr != '\u00A0' && chr != '\u2007' && chr != '\u202F'
}

// Whether `chr` is drawn on its own rather than in a run that the device's
// fonts shape: a space, dash, slash or parenthesis that a line may break
// beside, or CJK text, which may break between any two characters or stand
// upright in vertical text. Such a character loses no shaping drawn one at a
// time.
@(require_results)
breaks_or_stands_upright :: proc(chr: rune) -> bool {
	if !char_in_supported_script(chr) {
		return false
	}
	if is_breaking_whitespace(chr) {
		return true
	}
	switch chr {
	case '&',
	     '(',
	     ')',
	     '+',
	     '-',
	     '/',
	     '\u00AD',
	     '\u00B7',
	     '\u200B',
	     '\u2010',
	     '\u2013',
	     '\u2027',
	     // CJK radicals through CJK Unified Ideographs, Yi, CJK
	     // Compatibility Ideographs, Vertical Forms, CJK Compatibility
	     // Forms, and Halfwidth and Fullwidth Forms.
	     '\u2E80' ..= '\uA4CF',
	     '\uF900' ..= '\uFAFF',
	     '\uFE10' ..= '\uFE1F',
	     '\uFE30' ..= '\uFE4F',
	     '\uFF00' ..= '\uFFEF':
		return true
	}
	return has_upright_vertical_orientation(chr)
}

// Whether `chr` is a Unicode combining mark.
@(require_results)
is_mark :: proc(chr: rune) -> bool {
	return unicode_properties.rune_general_category_group(chr) == .Mark
}

// Whether `chr` belongs with the character before it, so that the font
// that draws that one draws it too: a mark, or a joiner or non-joiner.
@(require_results)
extends_previous :: proc(chr: rune) -> bool {
	return is_mark(chr) || chr == '\u200C' || chr == '\u200D'
}
