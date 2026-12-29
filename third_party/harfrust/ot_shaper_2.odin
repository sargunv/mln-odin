package mln_third_party_harfrust

// Choosing a script's shaper. The shapers' shared types and the default
// tables are ot_shaper.odin's; each script's shaper is ot_shaper_<script>.odin.

import font_types "mln:third_party/font_types"

// The shaper of a script, given the script tag that was found in the font's
// GSUB table (nil for none). Borrowed: a static table.
@(private)
categorize :: proc(script: Script, direction: Direction, gsub_script: Maybe(font_types.Tag)) -> ^Ot_Shaper {
	switch script {
	// Unicode-1.1 additions; Unicode-3.0 additions: Syriac
	case SCRIPT_ARABIC, SCRIPT_SYRIAC:
		// For Arabic script, use the Arabic shaper even if no OT script tag was found.
		// This is because we do fallback shaping for Arabic script (and not others).
		// But note that Arabic shaping is applicable only to horizontal layout; for
		// vertical text, just use the generic shaper instead.
		//
		// TODO: Does this still apply? Arabic fallback shaping was removed.
		if (gsub_script != TAG_DEFAULT_SCRIPT || script == SCRIPT_ARABIC) && direction_is_horizontal(direction) {
			return &arabic_shaper
		}

	// Unicode-1.1 additions
	case SCRIPT_THAI, SCRIPT_LAO:
		return &thai_shaper

	// Unicode-1.1 additions
	case SCRIPT_HANGUL:
		return &hangul_shaper

	// Unicode-1.1 additions
	case SCRIPT_HEBREW:
		return &hebrew_shaper

	// Unicode-1.1 additions
	case SCRIPT_BENGALI,
	     SCRIPT_DEVANAGARI,
	     SCRIPT_GUJARATI,
	     SCRIPT_GURMUKHI,
	     SCRIPT_KANNADA,
	     SCRIPT_MALAYALAM,
	     SCRIPT_ORIYA,
	     SCRIPT_TAMIL,
	     SCRIPT_TELUGU:
		// If the designer designed the font for the 'DFLT' script,
		// (or we ended up arbitrarily pick 'latn'), use the default shaper.
		// Otherwise, use the specific shaper.
		//
		// If it's indy3 tag, send to USE.
		tag, ok := gsub_script.?
		if ok && (tag == TAG_DEFAULT_SCRIPT || tag == {'l', 'a', 't', 'n'}) {
			return &default_shaper
		}
		return &universal_shaper if ok && tag[3] == '3' else &indic_shaper

	case SCRIPT_KHMER:
		return &khmer_shaper

	case SCRIPT_MYANMAR:
		// If the designer designed the font for the 'DFLT' script,
		// (or we ended up arbitrarily pick 'latn'), use the default shaper.
		// Otherwise, use the specific shaper.
		//
		// If designer designed for 'mymr' tag, also send to default
		// shaper.  That's tag used from before Myanmar shaping spec
		// was developed.  The shaping spec uses 'mym2' tag.
		tag, ok := gsub_script.?
		if ok && (tag == TAG_DEFAULT_SCRIPT || tag == {'l', 'a', 't', 'n'} || tag == {'m', 'y', 'm', 'r'}) {
			return &default_shaper
		}
		return &myanmar_shaper

	// https://github.com/harfbuzz/harfbuzz/issues/1162
	case SCRIPT_MYANMAR_ZAWGYI:
		return &myanmar_zawgyi_shaper

	// Unicode-2.0 additions
	case SCRIPT_TIBETAN,
	     // Unicode-3.0 additions
	     SCRIPT_MONGOLIAN,
	     SCRIPT_SINHALA,
	     // Unicode-3.2 additions
	     SCRIPT_BUHID,
	     SCRIPT_HANUNOO,
	     SCRIPT_TAGALOG,
	     SCRIPT_TAGBANWA,
	     // Unicode-4.0 additions
	     SCRIPT_LIMBU,
	     SCRIPT_TAI_LE,
	     // Unicode-4.1 additions
	     SCRIPT_BUGINESE,
	     SCRIPT_KHAROSHTHI,
	     SCRIPT_SYLOTI_NAGRI,
	     SCRIPT_TIFINAGH,
	     // Unicode-5.0 additions
	     SCRIPT_BALINESE,
	     SCRIPT_NKO,
	     SCRIPT_PHAGS_PA,
	     // Unicode-5.1 additions
	     SCRIPT_CHAM,
	     SCRIPT_KAYAH_LI,
	     SCRIPT_LEPCHA,
	     SCRIPT_REJANG,
	     SCRIPT_SAURASHTRA,
	     SCRIPT_SUNDANESE,
	     // Unicode-5.2 additions
	     SCRIPT_EGYPTIAN_HIEROGLYPHS,
	     SCRIPT_JAVANESE,
	     SCRIPT_KAITHI,
	     SCRIPT_MEETEI_MAYEK,
	     SCRIPT_TAI_THAM,
	     SCRIPT_TAI_VIET,
	     // Unicode-6.0 additions
	     SCRIPT_BATAK,
	     SCRIPT_BRAHMI,
	     SCRIPT_MANDAIC,
	     // Unicode-6.1 additions
	     SCRIPT_CHAKMA,
	     SCRIPT_MIAO,
	     SCRIPT_SHARADA,
	     SCRIPT_TAKRI,
	     // Unicode-7.0 additions
	     SCRIPT_DUPLOYAN,
	     SCRIPT_GRANTHA,
	     SCRIPT_KHOJKI,
	     SCRIPT_KHUDAWADI,
	     SCRIPT_MAHAJANI,
	     SCRIPT_MANICHAEAN,
	     SCRIPT_MODI,
	     SCRIPT_PAHAWH_HMONG,
	     SCRIPT_PSALTER_PAHLAVI,
	     SCRIPT_SIDDHAM,
	     SCRIPT_TIRHUTA,
	     // Unicode-8.0 additions
	     SCRIPT_AHOM,
	     SCRIPT_MULTANI,
	     // Unicode-9.0 additions
	     SCRIPT_ADLAM,
	     SCRIPT_BHAIKSUKI,
	     SCRIPT_MARCHEN,
	     SCRIPT_NEWA,
	     // Unicode-10.0 additions
	     SCRIPT_MASARAM_GONDI,
	     SCRIPT_SOYOMBO,
	     SCRIPT_ZANABAZAR_SQUARE,
	     // Unicode-11.0 additions
	     SCRIPT_DOGRA,
	     SCRIPT_GUNJALA_GONDI,
	     SCRIPT_HANIFI_ROHINGYA,
	     SCRIPT_MAKASAR,
	     SCRIPT_MEDEFAIDRIN,
	     SCRIPT_OLD_SOGDIAN,
	     SCRIPT_SOGDIAN,
	     // Unicode-12.0 additions
	     SCRIPT_ELYMAIC,
	     SCRIPT_NANDINAGARI,
	     SCRIPT_NYIAKENG_PUACHUE_HMONG,
	     SCRIPT_WANCHO,
	     // Unicode-13.0 additions
	     SCRIPT_CHORASMIAN,
	     SCRIPT_DIVES_AKURU,
	     SCRIPT_KHITAN_SMALL_SCRIPT,
	     SCRIPT_YEZIDI,
	     // Unicode-14.0 additions
	     SCRIPT_CYPRO_MINOAN,
	     SCRIPT_OLD_UYGHUR,
	     SCRIPT_TANGSA,
	     SCRIPT_TOTO,
	     SCRIPT_VITHKUQI,
	     // Unicode-15.0 additions
	     SCRIPT_KAWI,
	     SCRIPT_NAG_MUNDARI,
	     // Unicode-16.0 additions
	     SCRIPT_GARAY,
	     SCRIPT_GURUNG_KHEMA,
	     SCRIPT_KIRAT_RAI,
	     SCRIPT_OL_ONAL,
	     SCRIPT_SUNUWAR,
	     SCRIPT_TODHRI,
	     SCRIPT_TULU_TIGALARI,
	     // Unicode-17.0 additions
	     SCRIPT_BERIA_ERFE,
	     SCRIPT_SIDETIC,
	     SCRIPT_TAI_YO,
	     SCRIPT_TOLONG_SIKI,
	     // Unicode-18.0 additions
	     SCRIPT_JURCHEN,
	     SCRIPT_PROTO_CUNEIFORM,
	     SCRIPT_SEAL:
		// If the designer designed the font for the 'DFLT' script,
		// (or we ended up arbitrarily pick 'latn'), use the default shaper.
		// Otherwise, use the specific shaper.
		// Note that for some simple scripts, there may not be *any*
		// GSUB/GPOS needed, so there may be no scripts found!
		tag, ok := gsub_script.?
		if ok && (tag == TAG_DEFAULT_SCRIPT || tag == {'l', 'a', 't', 'n'}) {
			return &default_shaper
		}
		return &universal_shaper
	}
	return &default_shaper
}
