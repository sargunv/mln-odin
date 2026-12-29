package mln_third_party_harfrust

import "core:strings"
import font_types "mln:third_party/font_types"

// A text script identified by an ISO 15924 tag. It may hold any tag, not only
// those of the constants below, but not the null tag.
Script :: distinct font_types.Tag

// Converts an ISO 15924 script tag to a corresponding `Script`; `ok` is
// false for the null tag.
script_from_iso15924_tag :: proc(tag: font_types.Tag) -> (script: Script, ok: bool) {
	tag := u32(transmute(u32be)([4]u8)(tag))

	if tag == 0 {
		return {}, false
	}

	// Be lenient, adjust case (one capital letter followed by three small letters).
	tag = (tag & 0xDFDF_DFDF) | 0x0020_2020

	if tag & 0xE0E0_E0E0 != 0x4060_6060 {
		return SCRIPT_UNKNOWN, true
	}

	t := transmute([4]u8)u32be(tag)
	switch string(t[:]) {
	// Script variants from https://unicode.org/iso15924/
	case "Aran":
		return SCRIPT_ARABIC, true
	case "Cyrs":
		return SCRIPT_CYRILLIC, true
	case "Geok":
		return SCRIPT_GEORGIAN, true
	case "Hans", "Hant":
		return SCRIPT_HAN, true
	case "Jamo":
		return SCRIPT_HANGUL, true
	case "Latf", "Latg":
		return SCRIPT_LATIN, true
	case "Syre", "Syrj", "Syrn":
		return SCRIPT_SYRIAC, true
	case:
		return Script(font_types.Tag(t)), true
	}
}

// Returns the script's tag.
script_tag :: #force_inline proc(self: Script) -> font_types.Tag {
	return font_types.Tag(self)
}

// Writes `Script(Tag(..))`.
script_debug_format :: proc(b: ^strings.Builder, self: Script) {
	strings.write_string(b, "Script(")
	font_types.tag_debug_format(b, font_types.Tag(self))
	strings.write_string(b, ")")
}

// Since Unicode 1.1.
SCRIPT_COMMON :: Script{'Z', 'y', 'y', 'y'}
SCRIPT_INHERITED :: Script{'Z', 'i', 'n', 'h'}
SCRIPT_ARABIC :: Script{'A', 'r', 'a', 'b'}
SCRIPT_ARMENIAN :: Script{'A', 'r', 'm', 'n'}
SCRIPT_BENGALI :: Script{'B', 'e', 'n', 'g'}
SCRIPT_CYRILLIC :: Script{'C', 'y', 'r', 'l'}
SCRIPT_DEVANAGARI :: Script{'D', 'e', 'v', 'a'}
SCRIPT_GEORGIAN :: Script{'G', 'e', 'o', 'r'}
SCRIPT_GREEK :: Script{'G', 'r', 'e', 'k'}
SCRIPT_GUJARATI :: Script{'G', 'u', 'j', 'r'}
SCRIPT_GURMUKHI :: Script{'G', 'u', 'r', 'u'}
SCRIPT_HANGUL :: Script{'H', 'a', 'n', 'g'}
SCRIPT_HAN :: Script{'H', 'a', 'n', 'i'}
SCRIPT_HEBREW :: Script{'H', 'e', 'b', 'r'}
SCRIPT_HIRAGANA :: Script{'H', 'i', 'r', 'a'}
SCRIPT_KANNADA :: Script{'K', 'n', 'd', 'a'}
SCRIPT_KATAKANA :: Script{'K', 'a', 'n', 'a'}
SCRIPT_LAO :: Script{'L', 'a', 'o', 'o'}
SCRIPT_LATIN :: Script{'L', 'a', 't', 'n'}
SCRIPT_MALAYALAM :: Script{'M', 'l', 'y', 'm'}
SCRIPT_ORIYA :: Script{'O', 'r', 'y', 'a'}
SCRIPT_TAMIL :: Script{'T', 'a', 'm', 'l'}
SCRIPT_TELUGU :: Script{'T', 'e', 'l', 'u'}
SCRIPT_THAI :: Script{'T', 'h', 'a', 'i'}
// Since 2.0
SCRIPT_TIBETAN :: Script{'T', 'i', 'b', 't'}
// Since 3.0
SCRIPT_BOPOMOFO :: Script{'B', 'o', 'p', 'o'}
SCRIPT_BRAILLE :: Script{'B', 'r', 'a', 'i'}
SCRIPT_CANADIAN_SYLLABICS :: Script{'C', 'a', 'n', 's'}
SCRIPT_CHEROKEE :: Script{'C', 'h', 'e', 'r'}
SCRIPT_ETHIOPIC :: Script{'E', 't', 'h', 'i'}
SCRIPT_KHMER :: Script{'K', 'h', 'm', 'r'}
SCRIPT_MONGOLIAN :: Script{'M', 'o', 'n', 'g'}
SCRIPT_MYANMAR :: Script{'M', 'y', 'm', 'r'}
SCRIPT_OGHAM :: Script{'O', 'g', 'a', 'm'}
SCRIPT_RUNIC :: Script{'R', 'u', 'n', 'r'}
SCRIPT_SINHALA :: Script{'S', 'i', 'n', 'h'}
SCRIPT_SYRIAC :: Script{'S', 'y', 'r', 'c'}
SCRIPT_THAANA :: Script{'T', 'h', 'a', 'a'}
SCRIPT_YI :: Script{'Y', 'i', 'i', 'i'}
// Since 3.1
SCRIPT_DESERET :: Script{'D', 's', 'r', 't'}
SCRIPT_GOTHIC :: Script{'G', 'o', 't', 'h'}
SCRIPT_OLD_ITALIC :: Script{'I', 't', 'a', 'l'}
// Since 3.2
SCRIPT_BUHID :: Script{'B', 'u', 'h', 'd'}
SCRIPT_HANUNOO :: Script{'H', 'a', 'n', 'o'}
SCRIPT_TAGALOG :: Script{'T', 'g', 'l', 'g'}
SCRIPT_TAGBANWA :: Script{'T', 'a', 'g', 'b'}
// Since 4.0
SCRIPT_CYPRIOT :: Script{'C', 'p', 'r', 't'}
SCRIPT_LIMBU :: Script{'L', 'i', 'm', 'b'}
SCRIPT_LINEAR_B :: Script{'L', 'i', 'n', 'b'}
SCRIPT_OSMANYA :: Script{'O', 's', 'm', 'a'}
SCRIPT_SHAVIAN :: Script{'S', 'h', 'a', 'w'}
SCRIPT_TAI_LE :: Script{'T', 'a', 'l', 'e'}
SCRIPT_UGARITIC :: Script{'U', 'g', 'a', 'r'}
// Since 4.1
SCRIPT_BUGINESE :: Script{'B', 'u', 'g', 'i'}
SCRIPT_COPTIC :: Script{'C', 'o', 'p', 't'}
SCRIPT_GLAGOLITIC :: Script{'G', 'l', 'a', 'g'}
SCRIPT_KHAROSHTHI :: Script{'K', 'h', 'a', 'r'}
SCRIPT_NEW_TAI_LUE :: Script{'T', 'a', 'l', 'u'}
SCRIPT_OLD_PERSIAN :: Script{'X', 'p', 'e', 'o'}
SCRIPT_SYLOTI_NAGRI :: Script{'S', 'y', 'l', 'o'}
SCRIPT_TIFINAGH :: Script{'T', 'f', 'n', 'g'}
// Since 5.0
SCRIPT_UNKNOWN :: Script{'Z', 'z', 'z', 'z'} // Script can be Unknown, but not Invalid.
SCRIPT_BALINESE :: Script{'B', 'a', 'l', 'i'}
SCRIPT_CUNEIFORM :: Script{'X', 's', 'u', 'x'}
SCRIPT_NKO :: Script{'N', 'k', 'o', 'o'}
SCRIPT_PHAGS_PA :: Script{'P', 'h', 'a', 'g'}
SCRIPT_PHOENICIAN :: Script{'P', 'h', 'n', 'x'}
// Since 5.1
SCRIPT_CARIAN :: Script{'C', 'a', 'r', 'i'}
SCRIPT_CHAM :: Script{'C', 'h', 'a', 'm'}
SCRIPT_KAYAH_LI :: Script{'K', 'a', 'l', 'i'}
SCRIPT_LEPCHA :: Script{'L', 'e', 'p', 'c'}
SCRIPT_LYCIAN :: Script{'L', 'y', 'c', 'i'}
SCRIPT_LYDIAN :: Script{'L', 'y', 'd', 'i'}
SCRIPT_OL_CHIKI :: Script{'O', 'l', 'c', 'k'}
SCRIPT_REJANG :: Script{'R', 'j', 'n', 'g'}
SCRIPT_SAURASHTRA :: Script{'S', 'a', 'u', 'r'}
SCRIPT_SUNDANESE :: Script{'S', 'u', 'n', 'd'}
SCRIPT_VAI :: Script{'V', 'a', 'i', 'i'}
// Since 5.2
SCRIPT_AVESTAN :: Script{'A', 'v', 's', 't'}
SCRIPT_BAMUM :: Script{'B', 'a', 'm', 'u'}
SCRIPT_EGYPTIAN_HIEROGLYPHS :: Script{'E', 'g', 'y', 'p'}
SCRIPT_IMPERIAL_ARAMAIC :: Script{'A', 'r', 'm', 'i'}
SCRIPT_INSCRIPTIONAL_PAHLAVI :: Script{'P', 'h', 'l', 'i'}
SCRIPT_INSCRIPTIONAL_PARTHIAN :: Script{'P', 'r', 't', 'i'}
SCRIPT_JAVANESE :: Script{'J', 'a', 'v', 'a'}
SCRIPT_KAITHI :: Script{'K', 't', 'h', 'i'}
SCRIPT_LISU :: Script{'L', 'i', 's', 'u'}
SCRIPT_MEETEI_MAYEK :: Script{'M', 't', 'e', 'i'}
SCRIPT_OLD_SOUTH_ARABIAN :: Script{'S', 'a', 'r', 'b'}
SCRIPT_OLD_TURKIC :: Script{'O', 'r', 'k', 'h'}
SCRIPT_SAMARITAN :: Script{'S', 'a', 'm', 'r'}
SCRIPT_TAI_THAM :: Script{'L', 'a', 'n', 'a'}
SCRIPT_TAI_VIET :: Script{'T', 'a', 'v', 't'}
// Since 6.0
SCRIPT_BATAK :: Script{'B', 'a', 't', 'k'}
SCRIPT_BRAHMI :: Script{'B', 'r', 'a', 'h'}
SCRIPT_MANDAIC :: Script{'M', 'a', 'n', 'd'}
// Since 6.1
SCRIPT_CHAKMA :: Script{'C', 'a', 'k', 'm'}
SCRIPT_MEROITIC_CURSIVE :: Script{'M', 'e', 'r', 'c'}
SCRIPT_MEROITIC_HIEROGLYPHS :: Script{'M', 'e', 'r', 'o'}
SCRIPT_MIAO :: Script{'P', 'l', 'r', 'd'}
SCRIPT_SHARADA :: Script{'S', 'h', 'r', 'd'}
SCRIPT_SORA_SOMPENG :: Script{'S', 'o', 'r', 'a'}
SCRIPT_TAKRI :: Script{'T', 'a', 'k', 'r'}
// Since 7.0
SCRIPT_BASSA_VAH :: Script{'B', 'a', 's', 's'}
SCRIPT_CAUCASIAN_ALBANIAN :: Script{'A', 'g', 'h', 'b'}
SCRIPT_DUPLOYAN :: Script{'D', 'u', 'p', 'l'}
SCRIPT_ELBASAN :: Script{'E', 'l', 'b', 'a'}
SCRIPT_GRANTHA :: Script{'G', 'r', 'a', 'n'}
SCRIPT_KHOJKI :: Script{'K', 'h', 'o', 'j'}
SCRIPT_KHUDAWADI :: Script{'S', 'i', 'n', 'd'}
SCRIPT_LINEAR_A :: Script{'L', 'i', 'n', 'a'}
SCRIPT_MAHAJANI :: Script{'M', 'a', 'h', 'j'}
SCRIPT_MANICHAEAN :: Script{'M', 'a', 'n', 'i'}
SCRIPT_MENDE_KIKAKUI :: Script{'M', 'e', 'n', 'd'}
SCRIPT_MODI :: Script{'M', 'o', 'd', 'i'}
SCRIPT_MRO :: Script{'M', 'r', 'o', 'o'}
SCRIPT_NABATAEAN :: Script{'N', 'b', 'a', 't'}
SCRIPT_OLD_NORTH_ARABIAN :: Script{'N', 'a', 'r', 'b'}
SCRIPT_OLD_PERMIC :: Script{'P', 'e', 'r', 'm'}
SCRIPT_PAHAWH_HMONG :: Script{'H', 'm', 'n', 'g'}
SCRIPT_PALMYRENE :: Script{'P', 'a', 'l', 'm'}
SCRIPT_PAU_CIN_HAU :: Script{'P', 'a', 'u', 'c'}
SCRIPT_PSALTER_PAHLAVI :: Script{'P', 'h', 'l', 'p'}
SCRIPT_SIDDHAM :: Script{'S', 'i', 'd', 'd'}
SCRIPT_TIRHUTA :: Script{'T', 'i', 'r', 'h'}
SCRIPT_WARANG_CITI :: Script{'W', 'a', 'r', 'a'}
// Since 8.0
SCRIPT_AHOM :: Script{'A', 'h', 'o', 'm'}
SCRIPT_ANATOLIAN_HIEROGLYPHS :: Script{'H', 'l', 'u', 'w'}
SCRIPT_HATRAN :: Script{'H', 'a', 't', 'r'}
SCRIPT_MULTANI :: Script{'M', 'u', 'l', 't'}
SCRIPT_OLD_HUNGARIAN :: Script{'H', 'u', 'n', 'g'}
SCRIPT_SIGNWRITING :: Script{'S', 'g', 'n', 'w'}
// Since 9.0
SCRIPT_ADLAM :: Script{'A', 'd', 'l', 'm'}
SCRIPT_BHAIKSUKI :: Script{'B', 'h', 'k', 's'}
SCRIPT_MARCHEN :: Script{'M', 'a', 'r', 'c'}
SCRIPT_OSAGE :: Script{'O', 's', 'g', 'e'}
SCRIPT_TANGUT :: Script{'T', 'a', 'n', 'g'}
SCRIPT_NEWA :: Script{'N', 'e', 'w', 'a'}
// Since 10.0
SCRIPT_MASARAM_GONDI :: Script{'G', 'o', 'n', 'm'}
SCRIPT_NUSHU :: Script{'N', 's', 'h', 'u'}
SCRIPT_SOYOMBO :: Script{'S', 'o', 'y', 'o'}
SCRIPT_ZANABAZAR_SQUARE :: Script{'Z', 'a', 'n', 'b'}
// Since 11.0
SCRIPT_DOGRA :: Script{'D', 'o', 'g', 'r'}
SCRIPT_GUNJALA_GONDI :: Script{'G', 'o', 'n', 'g'}
SCRIPT_HANIFI_ROHINGYA :: Script{'R', 'o', 'h', 'g'}
SCRIPT_MAKASAR :: Script{'M', 'a', 'k', 'a'}
SCRIPT_MEDEFAIDRIN :: Script{'M', 'e', 'd', 'f'}
SCRIPT_OLD_SOGDIAN :: Script{'S', 'o', 'g', 'o'}
SCRIPT_SOGDIAN :: Script{'S', 'o', 'g', 'd'}
// Since 12.0
SCRIPT_ELYMAIC :: Script{'E', 'l', 'y', 'm'}
SCRIPT_NANDINAGARI :: Script{'N', 'a', 'n', 'd'}
SCRIPT_NYIAKENG_PUACHUE_HMONG :: Script{'H', 'm', 'n', 'p'}
SCRIPT_WANCHO :: Script{'W', 'c', 'h', 'o'}
// Since 13.0
SCRIPT_CHORASMIAN :: Script{'C', 'h', 'r', 's'}
SCRIPT_DIVES_AKURU :: Script{'D', 'i', 'a', 'k'}
SCRIPT_KHITAN_SMALL_SCRIPT :: Script{'K', 'i', 't', 's'}
SCRIPT_YEZIDI :: Script{'Y', 'e', 'z', 'i'}
// Since 14.0
SCRIPT_CYPRO_MINOAN :: Script{'C', 'p', 'm', 'n'}
SCRIPT_OLD_UYGHUR :: Script{'O', 'u', 'g', 'r'}
SCRIPT_TANGSA :: Script{'T', 'n', 's', 'a'}
SCRIPT_TOTO :: Script{'T', 'o', 't', 'o'}
SCRIPT_VITHKUQI :: Script{'V', 'i', 't', 'h'}
// Since 15.0
SCRIPT_KAWI :: Script{'K', 'a', 'w', 'i'}
SCRIPT_NAG_MUNDARI :: Script{'N', 'a', 'g', 'm'}
// Since 16.0
SCRIPT_GARAY :: Script{'G', 'a', 'r', 'a'}
SCRIPT_GURUNG_KHEMA :: Script{'G', 'u', 'k', 'h'}
SCRIPT_KIRAT_RAI :: Script{'K', 'r', 'a', 'i'}
SCRIPT_OL_ONAL :: Script{'O', 'n', 'a', 'o'}
SCRIPT_SUNUWAR :: Script{'S', 'u', 'n', 'u'}
SCRIPT_TODHRI :: Script{'T', 'o', 'd', 'r'}
SCRIPT_TULU_TIGALARI :: Script{'T', 'u', 't', 'g'}
// Since 17.0
SCRIPT_BERIA_ERFE :: Script{'B', 'e', 'r', 'f'}
SCRIPT_SIDETIC :: Script{'S', 'i', 'd', 't'}
SCRIPT_TAI_YO :: Script{'T', 'a', 'y', 'o'}
SCRIPT_TOLONG_SIKI :: Script{'T', 'o', 'l', 's'}
// Since 18.0
SCRIPT_JURCHEN :: Script{'J', 'u', 'r', 'c'}
SCRIPT_PROTO_CUNEIFORM :: Script{'P', 'c', 'u', 'n'}
SCRIPT_SEAL :: Script{'S', 'e', 'a', 'l'}
SCRIPT_MATH :: Script{'Z', 'm', 't', 'h'}
// https://github.com/harfbuzz/harfbuzz/issues/1162
SCRIPT_MYANMAR_ZAWGYI :: Script{'Q', 'a', 'a', 'g'}
