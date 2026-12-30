package mln_third_party_harfrust

// The types and constants of the Unicode properties, and `unicode_script`. The
// other property procs are in unicode_2.odin.

@(private)
Codepoint :: u32

// One step of canonical decomposition.
Decomposed :: union #no_nil {
	// A single resulting code point.
	u32,
	// Two resulting code points.
	Decomposed_Pair,
}

// Two resulting code points.
Decomposed_Pair :: struct {
	a: u32,
	b: u32,
}

// The Unicode script of a code point, using the same data as shaping.
//
// Values outside the Unicode range have the unknown script.
unicode_script :: proc(codepoint: u32) -> Script {
	if codepoint > 0x10_FFFF {
		return SCRIPT_UNKNOWN
	}
	return script_for(codepoint)
}

// How wide a space is that the font has no glyph for: `SPACE_EM_<n>` is 1/n em;
// a figure, a punctuation and a narrow space go by the font's digits, its full
// stop and its space.
@(private)
Space_Fallback_Space_Code :: u8
@(private)
SPACE_FALLBACK_NOT_SPACE :: u8(0)
@(private)
SPACE_FALLBACK_SPACE_EM :: u8(1)
@(private)
SPACE_FALLBACK_SPACE_EM_2 :: u8(2)
@(private)
SPACE_FALLBACK_SPACE_EM_3 :: u8(3)
@(private)
SPACE_FALLBACK_SPACE_EM_4 :: u8(4)
@(private)
SPACE_FALLBACK_SPACE_EM_5 :: u8(5)
@(private)
SPACE_FALLBACK_SPACE_EM_6 :: u8(6)
@(private)
SPACE_FALLBACK_SPACE_EM_16 :: u8(16)
@(private)
SPACE_FALLBACK_SPACE_4_EM_18 :: u8(17) // 4/18th of an EM!
@(private)
SPACE_FALLBACK_SPACE :: u8(18)
@(private)
SPACE_FALLBACK_SPACE_FIGURE :: u8(19)
@(private)
SPACE_FALLBACK_SPACE_PUNCTUATION :: u8(20)
@(private)
SPACE_FALLBACK_SPACE_NARROW :: u8(21)

// Data type for the "General_Category" (gc) property from the Unicode
// Character Database.
@(private)
General_Category :: distinct u8

// Control (`Cc`).
@(private)
GENERAL_CATEGORY_CONTROL :: General_Category(0)
// Format (`Cf`).
@(private)
GENERAL_CATEGORY_FORMAT :: General_Category(1)
// Unassigned (`Cn`).
@(private)
GENERAL_CATEGORY_UNASSIGNED :: General_Category(2)
// Private Use (`Co`).
@(private)
GENERAL_CATEGORY_PRIVATE_USE :: General_Category(3)
// Surrogate (`Cs`).
@(private)
GENERAL_CATEGORY_SURROGATE :: General_Category(4)
// Lowercase Letter (`Ll`).
@(private)
GENERAL_CATEGORY_LOWERCASE_LETTER :: General_Category(5)
// Modifier Letter (`Lm`).
@(private)
GENERAL_CATEGORY_MODIFIER_LETTER :: General_Category(6)
// Other Letter (`Lo`).
@(private)
GENERAL_CATEGORY_OTHER_LETTER :: General_Category(7)
// Titlecase Letter (`Lt`).
@(private)
GENERAL_CATEGORY_TITLECASE_LETTER :: General_Category(8)
// Uppercase Letter (`Lu`).
@(private)
GENERAL_CATEGORY_UPPERCASE_LETTER :: General_Category(9)
// Spacing Mark (`Mc`).
@(private)
GENERAL_CATEGORY_SPACING_MARK :: General_Category(10)
// Enclosing Mark (`Me`).
@(private)
GENERAL_CATEGORY_ENCLOSING_MARK :: General_Category(11)
// Nonspacing Mark (`Mn`).
@(private)
GENERAL_CATEGORY_NON_SPACING_MARK :: General_Category(12)
// Decimal Number (`Nd`).
@(private)
GENERAL_CATEGORY_DECIMAL_NUMBER :: General_Category(13)
// Letter Number (`Nl`).
@(private)
GENERAL_CATEGORY_LETTER_NUMBER :: General_Category(14)
// Other Number (`No`).
@(private)
GENERAL_CATEGORY_OTHER_NUMBER :: General_Category(15)
// Connector Punctuation (`Pc`).
@(private)
GENERAL_CATEGORY_CONNECT_PUNCTUATION :: General_Category(16)
// Dash Punctuation (`Pd`).
@(private)
GENERAL_CATEGORY_DASH_PUNCTUATION :: General_Category(17)
// Close Punctuation (`Pe`).
@(private)
GENERAL_CATEGORY_CLOSE_PUNCTUATION :: General_Category(18)
// Final Punctuation (`Pf`).
@(private)
GENERAL_CATEGORY_FINAL_PUNCTUATION :: General_Category(19)
// Initial Punctuation (`Pi`).
@(private)
GENERAL_CATEGORY_INITIAL_PUNCTUATION :: General_Category(20)
// Other Punctuation (`Po`).
@(private)
GENERAL_CATEGORY_OTHER_PUNCTUATION :: General_Category(21)
// Open Punctuation (`Ps`).
@(private)
GENERAL_CATEGORY_OPEN_PUNCTUATION :: General_Category(22)
// Currency Symbol (`Sc`).
@(private)
GENERAL_CATEGORY_CURRENCY_SYMBOL :: General_Category(23)
// Modifier Symbol (`Sk`).
@(private)
GENERAL_CATEGORY_MODIFIER_SYMBOL :: General_Category(24)
// Math Symbol (`Sm`).
@(private)
GENERAL_CATEGORY_MATH_SYMBOL :: General_Category(25)
// Other Symbol (`So`).
@(private)
GENERAL_CATEGORY_OTHER_SYMBOL :: General_Category(26)
// Line Separator (`Zl`).
@(private)
GENERAL_CATEGORY_LINE_SEPARATOR :: General_Category(27)
// Paragraph Separator (`Zp`).
@(private)
GENERAL_CATEGORY_PARAGRAPH_SEPARATOR :: General_Category(28)
// Space Separator (`Zs`).
@(private)
GENERAL_CATEGORY_SPACE_SEPARATOR :: General_Category(29)

// The general categories of the ASCII characters, which never change, for
// resolving them with one load.
@(private, rodata)
general_category_ascii := [128]General_Category {
	0x00 ..= 0x1F     = GENERAL_CATEGORY_CONTROL,
	0x20 = GENERAL_CATEGORY_SPACE_SEPARATOR,
	0x21 ..= 0x23     = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x24 = GENERAL_CATEGORY_CURRENCY_SYMBOL,
	0x25 ..= 0x27     = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x28 = GENERAL_CATEGORY_OPEN_PUNCTUATION,
	0x29 = GENERAL_CATEGORY_CLOSE_PUNCTUATION,
	0x2A = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x2B = GENERAL_CATEGORY_MATH_SYMBOL,
	0x2C = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x2D = GENERAL_CATEGORY_DASH_PUNCTUATION,
	0x2E ..= 0x2F     = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x30 ..= 0x39     = GENERAL_CATEGORY_DECIMAL_NUMBER,
	0x3A ..= 0x3B     = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x3C ..= 0x3E     = GENERAL_CATEGORY_MATH_SYMBOL,
	0x3F ..= 0x40     = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x41 ..= 0x5A     = GENERAL_CATEGORY_UPPERCASE_LETTER,
	0x5B = GENERAL_CATEGORY_OPEN_PUNCTUATION,
	0x5C = GENERAL_CATEGORY_OTHER_PUNCTUATION,
	0x5D = GENERAL_CATEGORY_CLOSE_PUNCTUATION,
	0x5E = GENERAL_CATEGORY_MODIFIER_SYMBOL,
	0x5F = GENERAL_CATEGORY_CONNECT_PUNCTUATION,
	0x60 = GENERAL_CATEGORY_MODIFIER_SYMBOL,
	0x61 ..= 0x7A     = GENERAL_CATEGORY_LOWERCASE_LETTER,
	0x7B = GENERAL_CATEGORY_OPEN_PUNCTUATION,
	0x7C = GENERAL_CATEGORY_MATH_SYMBOL,
	0x7D = GENERAL_CATEGORY_CLOSE_PUNCTUATION,
	0x7E = GENERAL_CATEGORY_MATH_SYMBOL,
	0x7F = GENERAL_CATEGORY_CONTROL,
}

// Canonical combining classes.

@(private)
COMBINING_CLASS_NOT_REORDERED :: u8(0)
@(private)
COMBINING_CLASS_OVERLAY :: u8(1)
@(private)
COMBINING_CLASS_NUKTA :: u8(7)
@(private)
COMBINING_CLASS_KANA_VOICING :: u8(8)
@(private)
COMBINING_CLASS_VIRAMA :: u8(9)

// Hebrew
@(private)
COMBINING_CLASS_CCC10 :: u8(10)
@(private)
COMBINING_CLASS_CCC11 :: u8(11)
@(private)
COMBINING_CLASS_CCC12 :: u8(12)
@(private)
COMBINING_CLASS_CCC13 :: u8(13)
@(private)
COMBINING_CLASS_CCC14 :: u8(14)
@(private)
COMBINING_CLASS_CCC15 :: u8(15)
@(private)
COMBINING_CLASS_CCC16 :: u8(16)
@(private)
COMBINING_CLASS_CCC17 :: u8(17)
@(private)
COMBINING_CLASS_CCC18 :: u8(18)
@(private)
COMBINING_CLASS_CCC19 :: u8(19)
@(private)
COMBINING_CLASS_CCC20 :: u8(20)
@(private)
COMBINING_CLASS_CCC21 :: u8(21)
@(private)
COMBINING_CLASS_CCC22 :: u8(22)
@(private)
COMBINING_CLASS_CCC23 :: u8(23)
@(private)
COMBINING_CLASS_CCC24 :: u8(24)
@(private)
COMBINING_CLASS_CCC25 :: u8(25)
@(private)
COMBINING_CLASS_CCC26 :: u8(26)

// Arabic
@(private)
COMBINING_CLASS_CCC27 :: u8(27)
@(private)
COMBINING_CLASS_CCC28 :: u8(28)
@(private)
COMBINING_CLASS_CCC29 :: u8(29)
@(private)
COMBINING_CLASS_CCC30 :: u8(30)
@(private)
COMBINING_CLASS_CCC31 :: u8(31)
@(private)
COMBINING_CLASS_CCC32 :: u8(32)
@(private)
COMBINING_CLASS_CCC33 :: u8(33)
@(private)
COMBINING_CLASS_CCC34 :: u8(34)
@(private)
COMBINING_CLASS_CCC35 :: u8(35)

// Syriac
@(private)
COMBINING_CLASS_CCC36 :: u8(36)

// Telugu
@(private)
COMBINING_CLASS_CCC84 :: u8(84)
@(private)
COMBINING_CLASS_CCC91 :: u8(91)

// Thai
@(private)
COMBINING_CLASS_CCC103 :: u8(103)
@(private)
COMBINING_CLASS_CCC107 :: u8(107)

// Lao
@(private)
COMBINING_CLASS_CCC118 :: u8(118)
@(private)
COMBINING_CLASS_CCC122 :: u8(122)

// Tibetan
@(private)
COMBINING_CLASS_CCC129 :: u8(129)
@(private)
COMBINING_CLASS_CCC130 :: u8(130)
@(private)
COMBINING_CLASS_CCC132 :: u8(132)

@(private)
COMBINING_CLASS_ATTACHED_BELOW_LEFT :: u8(200)
@(private)
COMBINING_CLASS_ATTACHED_BELOW :: u8(202)
@(private)
COMBINING_CLASS_ATTACHED_ABOVE :: u8(214)
@(private)
COMBINING_CLASS_ATTACHED_ABOVE_RIGHT :: u8(216)
@(private)
COMBINING_CLASS_BELOW_LEFT :: u8(218)
@(private)
COMBINING_CLASS_BELOW :: u8(220)
@(private)
COMBINING_CLASS_BELOW_RIGHT :: u8(222)
@(private)
COMBINING_CLASS_LEFT :: u8(224)
@(private)
COMBINING_CLASS_RIGHT :: u8(226)
@(private)
COMBINING_CLASS_ABOVE_LEFT :: u8(228)
@(private)
COMBINING_CLASS_ABOVE :: u8(230)
@(private)
COMBINING_CLASS_ABOVE_RIGHT :: u8(232)
@(private)
COMBINING_CLASS_DOUBLE_BELOW :: u8(233)
@(private)
COMBINING_CLASS_DOUBLE_ABOVE :: u8(234)

@(private)
COMBINING_CLASS_IOTA_SUBSCRIPT :: u8(240)

@(private)
COMBINING_CLASS_INVALID :: u8(255)

// What `modified_combining_class` puts in the place of canonical combining
// classes, which changes the order of the marks.

// Hebrew
//
// We permute the "fixed-position" classes 10-26 into the order
// described in the SBL Hebrew manual:
//
// https://www.sbl-site.org/Fonts/SBLHebrewUserManual1.5x.pdf
//
// (as recommended by:
//  https://forum.fontlab.com/archive-old-microsoft-volt-group/vista-and-diacritic-ordering/msg22823/)
//
// More details here:
// https://bugzilla.mozilla.org/show_bug.cgi?id=662055
@(private)
MODIFIED_COMBINING_CLASS_CCC10 :: u8(22) // sheva
@(private)
MODIFIED_COMBINING_CLASS_CCC11 :: u8(15) // hataf segol
@(private)
MODIFIED_COMBINING_CLASS_CCC12 :: u8(16) // hataf patah
@(private)
MODIFIED_COMBINING_CLASS_CCC13 :: u8(17) // hataf qamats
@(private)
MODIFIED_COMBINING_CLASS_CCC14 :: u8(23) // hiriq
@(private)
MODIFIED_COMBINING_CLASS_CCC15 :: u8(18) // tsere
@(private)
MODIFIED_COMBINING_CLASS_CCC16 :: u8(19) // segol
@(private)
MODIFIED_COMBINING_CLASS_CCC17 :: u8(20) // patah
@(private)
MODIFIED_COMBINING_CLASS_CCC18 :: u8(21) // qamats & qamats qatan
@(private)
MODIFIED_COMBINING_CLASS_CCC19 :: u8(14) // holam & holam haser for vav
@(private)
MODIFIED_COMBINING_CLASS_CCC20 :: u8(24) // qubuts
@(private)
MODIFIED_COMBINING_CLASS_CCC21 :: u8(12) // dagesh
@(private)
MODIFIED_COMBINING_CLASS_CCC22 :: u8(25) // meteg
@(private)
MODIFIED_COMBINING_CLASS_CCC23 :: u8(13) // rafe
@(private)
MODIFIED_COMBINING_CLASS_CCC24 :: u8(10) // shin dot
@(private)
MODIFIED_COMBINING_CLASS_CCC25 :: u8(11) // sin dot
@(private)
MODIFIED_COMBINING_CLASS_CCC26 :: u8(26) // point varika

// Arabic
//
// Modify to move Shadda (ccc=33) before other marks.  See:
// https://unicode.org/faq/normalization.html#8
// https://unicode.org/faq/normalization.html#9
@(private)
MODIFIED_COMBINING_CLASS_CCC27 :: u8(28) // fathatan
@(private)
MODIFIED_COMBINING_CLASS_CCC28 :: u8(29) // dammatan
@(private)
MODIFIED_COMBINING_CLASS_CCC29 :: u8(30) // kasratan
@(private)
MODIFIED_COMBINING_CLASS_CCC30 :: u8(31) // fatha
@(private)
MODIFIED_COMBINING_CLASS_CCC31 :: u8(32) // damma
@(private)
MODIFIED_COMBINING_CLASS_CCC32 :: u8(33) // kasra
@(private)
MODIFIED_COMBINING_CLASS_CCC33 :: u8(27) // shadda
@(private)
MODIFIED_COMBINING_CLASS_CCC34 :: u8(34) // sukun
@(private)
MODIFIED_COMBINING_CLASS_CCC35 :: u8(35) // superscript alef

// Syriac
@(private)
MODIFIED_COMBINING_CLASS_CCC36 :: u8(36) // superscript alaph

// Telugu
//
// Modify Telugu length marks (ccc=84, ccc=91).
// These are the only matras in the main Indic scripts range that have
// a non-zero ccc.  That makes them reorder with the Halant that is
// ccc=9. Assign 4 and 5, which are otherwise unassigned.
@(private)
MODIFIED_COMBINING_CLASS_CCC84 :: u8(4) // length mark
@(private)
MODIFIED_COMBINING_CLASS_CCC91 :: u8(5) // ai length mark

// Thai
//
// Modify U+0E38 and U+0E39 (ccc=103) to be reordered before U+0E3A (ccc=9).
// Assign 3, which is unassigned otherwise.
// Uniscribe does this reordering too.
@(private)
MODIFIED_COMBINING_CLASS_CCC103 :: u8(3) // sara u / sara uu
@(private)
MODIFIED_COMBINING_CLASS_CCC107 :: u8(107) // mai *

// Lao
@(private)
MODIFIED_COMBINING_CLASS_CCC118 :: u8(118) // sign u / sign uu
@(private)
MODIFIED_COMBINING_CLASS_CCC122 :: u8(122) // mai *

// Tibetan
//
// In case of multiple vowel-signs, use u first (but after achung)
// this allows Dzongkha multi-vowel shortcuts to render correctly
@(private)
MODIFIED_COMBINING_CLASS_CCC129 :: u8(129) // sign aa
@(private)
MODIFIED_COMBINING_CLASS_CCC130 :: u8(132) // sign i
@(private)
MODIFIED_COMBINING_CLASS_CCC132 :: u8(131) // sign u
