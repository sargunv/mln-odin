#+test
#+private file
package mln_third_party_harfrust

// The tests of tag.odin that harfrust has, and golden tests of tag.odin and
// tag_table.odin against testdata/tag-01/ (README.md there).

import "core:container/small_array"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// ---- harfrust's tests ----

@(test)
port__tag__tests__language_matches :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, lang_matches("pl", "pl"))
	testing.expect(t, lang_matches("pl-pl", "pl"))
	testing.expect(t, !lang_matches("pl", "pl-pl"))
	testing.expect(t, !lang_matches("plx", "pl"))
	testing.expect(t, !lang_matches("en", "pl"))
}

new_tag_to_script :: proc(tag: font_types.Tag) -> Script {
	bytes := ([4]u8)(tag)
	switch string(bytes[:]) {
	case "bng2":
		return SCRIPT_BENGALI
	case "dev2":
		return SCRIPT_DEVANAGARI
	case "gjr2":
		return SCRIPT_GUJARATI
	case "gur2":
		return SCRIPT_GURMUKHI
	case "knd2":
		return SCRIPT_KANNADA
	case "mlm2":
		return SCRIPT_MALAYALAM
	case "ory2":
		return SCRIPT_ORIYA
	case "tml2":
		return SCRIPT_TAMIL
	case "tel2":
		return SCRIPT_TELUGU
	case "mym2":
		return SCRIPT_MYANMAR
	case:
		return SCRIPT_UNKNOWN
	}
}

old_tag_to_script :: proc(tag: font_types.Tag) -> Maybe(Script) {
	if tag == TAG_DEFAULT_SCRIPT {
		return nil
	}

	bytes := ([4]u8)(tag)

	// This side of the conversion is fully algorithmic.

	// Any spaces at the end of the tag are replaced by repeating the last
	// letter.  Eg 'nko ' -> 'Nkoo'
	if bytes[2] == ' ' {
		bytes[2] = bytes[1]
	}
	if bytes[3] == ' ' {
		bytes[3] = bytes[2]
	}

	// Change first char to uppercase.
	if bytes[0] >= 'a' && bytes[0] <= 'z' {
		bytes[0] -= 'a' - 'A'
	}

	return Script(font_types.Tag(bytes))
}

tag_to_script :: proc(tag: font_types.Tag) -> Maybe(Script) {
	bytes := ([4]u8)(tag)
	if bytes[3] == '2' || bytes[3] == '3' {
		bytes[3] = '2'
		return new_tag_to_script(font_types.Tag(bytes))
	}

	return old_tag_to_script(tag)
}

// The script of an ISO 15924 tag, nil if it is none.
test_script :: proc(tag: string) -> Maybe(Script) {
	bytes: [4]u8
	copy(bytes[:], tag)
	script, ok := script_from_iso15924_tag(font_types.Tag(bytes))
	return script if ok else nil
}

// The tags for a script and a language, without the language if `language` is
// not one.
test_tags_for_language :: proc(script: Maybe(Script), language: string) -> (scripts, languages: Three_Tags) {
	made, ok := language_make(language)
	defer language_destroy(&made)
	return script_tags_for_language(script, &made if ok else nil)
}

expect_tags :: proc(
	t: ^testing.T,
	tags: ^Three_Tags,
	expected: []font_types.Tag,
	message := "",
	loc := #caller_location,
) {
	got := small_array.slice(tags)
	testing.expectf(t, slice.equal(got, expected), "%s: got %q, want %q", message, got, expected, loc = loc)
}

// `tag_from_bytes_lossy` of each. In the temp allocator.
lossy_tags :: proc(names: []string) -> []font_types.Tag {
	tags := make([]font_types.Tag, len(names), context.temp_allocator)
	for name, i in names {
		tags[i] = tag_from_bytes_lossy(name)
	}
	return tags
}

test_simple_tags :: proc(t: ^testing.T, tag: string, script: Maybe(Script), loc := #caller_location) {
	tag := tag_from_bytes_lossy(tag)

	scripts, _ := script_tags_for_language(script, nil)
	if small_array.len(scripts) != 0 {
		testing.expect_value(t, small_array.get(scripts, 0), tag, loc = loc)
	} else {
		testing.expect_value(t, TAG_DEFAULT_SCRIPT, tag, loc = loc)
	}

	testing.expect_value(t, tag_to_script(tag), script, loc = loc)
}

@(test)
port__tag__tests__tag_to_uppercase :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, tag_to_uppercase({'a', 'b', 'c', 'd'}), font_types.Tag{'A', 'B', 'C', 'D'})
	testing.expect_value(t, tag_to_uppercase({'a', 'b', 'c', ' '}), font_types.Tag{'A', 'B', 'C', ' '})
	testing.expect_value(t, tag_to_uppercase({'A', 'B', 'C', 'D'}), font_types.Tag{'A', 'B', 'C', 'D'})
}

tag_to_lowercase :: proc(self: font_types.Tag) -> font_types.Tag {
	b := ([4]u8)(self)
	for &c in b {
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
	}
	return font_types.Tag(b)
}

@(test)
port__tag__tests__tag_to_lowercase :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, tag_to_lowercase({'a', 'b', 'c', 'd'}), font_types.Tag{'a', 'b', 'c', 'd'})
	testing.expect_value(t, tag_to_lowercase({'a', 'b', 'c', ' '}), font_types.Tag{'a', 'b', 'c', ' '})
	testing.expect_value(t, tag_to_lowercase({'A', 'B', 'C', 'D'}), font_types.Tag{'a', 'b', 'c', 'd'})
}

@(test)
port__tag__tests__script_degenerate :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, TAG_DEFAULT_SCRIPT, font_types.Tag{'D', 'F', 'L', 'T'})

	// Hiragana and Katakana both map to 'kana'.
	test_simple_tags(t, "kana", SCRIPT_KATAKANA)

	scripts, _ := script_tags_for_language(SCRIPT_HIRAGANA, nil)
	expect_tags(t, &scripts, {{'k', 'a', 'n', 'a'}})

	katakana_or_hiragana := test_script("Hrkt")
	testing.expect(t, katakana_or_hiragana != nil)
	scripts, _ = script_tags_for_language(katakana_or_hiragana, nil)
	expect_tags(t, &scripts, {{'h', 'r', 'k', 't'}})

	// Spaces are replaced
	testing.expect_value(t, tag_to_script({'b', 'e', ' ', ' '}), test_script("Beee"))
}

@(test)
port__tag__tests__script_tags_for_language :: proc(t: ^testing.T) {
	testkit.begin(t)
	scripts, languages := test_tags_for_language(SCRIPT_DEVANAGARI, "zh-Hant")
	expect_tags(t, &scripts, {{'d', 'e', 'v', '3'}, {'d', 'e', 'v', '2'}, {'d', 'e', 'v', 'a'}})
	expect_tags(t, &languages, {{'Z', 'H', 'T', ' '}})
}

@(test)
port__tag__tests__script_simple :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Arbitrary non-existent script.
	test_simple_tags(t, "wwyz", test_script("wWyZ"))

	// These we don't really care about.
	test_simple_tags(t, "zyyy", SCRIPT_COMMON)
	test_simple_tags(t, "zinh", SCRIPT_INHERITED)
	test_simple_tags(t, "zzzz", SCRIPT_UNKNOWN)

	test_simple_tags(t, "arab", SCRIPT_ARABIC)
	test_simple_tags(t, "copt", SCRIPT_COPTIC)
	test_simple_tags(t, "kana", SCRIPT_KATAKANA)
	test_simple_tags(t, "latn", SCRIPT_LATIN)

	// These are trickier since their OT script tags have space.
	test_simple_tags(t, "lao ", SCRIPT_LAO)
	test_simple_tags(t, "yi  ", SCRIPT_YI)
	// Unicode-5.0 additions.
	test_simple_tags(t, "nko ", SCRIPT_NKO)
	// Unicode-5.1 additions.
	test_simple_tags(t, "vai ", SCRIPT_VAI)

	// https://docs.microsoft.com/en-us/typography/opentype/spec/scripttags

	// Unicode-5.2 additions.
	test_simple_tags(t, "mtei", SCRIPT_MEETEI_MAYEK)
	// Unicode-6.0 additions.
	test_simple_tags(t, "mand", SCRIPT_MANDAIC)
}

// Expects `tag` to be the only script tag, if there is any.
script_from_language :: proc(
	t: ^testing.T,
	tag: string,
	lang: string,
	script: Maybe(Script),
	loc := #caller_location,
) {
	tag := tag_from_bytes_lossy(tag)
	scripts, _ := test_tags_for_language(script, lang)
	if small_array.len(scripts) != 0 {
		expect_tags(t, &scripts, {tag}, lang, loc = loc)
	}
}

@(test)
port__tag__tests__script_from_language_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "", "", nil)
}

@(test)
port__tag__tests__script_from_language_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "", "en", nil)
}

@(test)
port__tag__tests__script_from_language_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "copt", "en", SCRIPT_COPTIC)
}

@(test)
port__tag__tests__script_from_language_04 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "", "x-hbsc", nil)
}

@(test)
port__tag__tests__script_from_language_05 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "copt", "x-hbsc", SCRIPT_COPTIC)
}

@(test)
port__tag__tests__script_from_language_06 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "abc ", "x-hbscabc", nil)
}

@(test)
port__tag__tests__script_from_language_07 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "deva", "x-hbscdeva", nil)
}

@(test)
port__tag__tests__script_from_language_08 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "dev2", "x-hbscdev2", nil)
}

@(test)
port__tag__tests__script_from_language_09 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "dev3", "x-hbscdev3", nil)
}

@(test)
port__tag__tests__script_from_language_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "copt", "x-hbotpap0-hbsccopt", nil)
}

@(test)
port__tag__tests__script_from_language_11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "", "en-x-hbsc", nil)
}

@(test)
port__tag__tests__script_from_language_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "copt", "en-x-hbsc", SCRIPT_COPTIC)
}

@(test)
port__tag__tests__script_from_language_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "abc ", "en-x-hbscabc", nil)
}

@(test)
port__tag__tests__script_from_language_14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "deva", "en-x-hbscdeva", nil)
}

@(test)
port__tag__tests__script_from_language_15 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "dev2", "en-x-hbscdev2", nil)
}

@(test)
port__tag__tests__script_from_language_16 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "dev3", "en-x-hbscdev3", nil)
}

@(test)
port__tag__tests__script_from_language_17 :: proc(t: ^testing.T) {
	testkit.begin(t)
	script_from_language(t, "copt", "en-x-hbotpap0-hbsccopt", nil)
}

@(test)
port__tag__tests__script_indic :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, tag1, tag2, tag3: string, script: Script, loc := #caller_location) {
		tag1 := tag_from_bytes_lossy(tag1)
		tag2 := tag_from_bytes_lossy(tag2)
		tag3 := tag_from_bytes_lossy(tag3)

		scripts, _ := script_tags_for_language(script, nil)
		expect_tags(t, &scripts, {tag1, tag2, tag3}, loc = loc)
		testing.expect_value(t, tag_to_script(tag1), Maybe(Script)(script), loc = loc)
		testing.expect_value(t, tag_to_script(tag2), Maybe(Script)(script), loc = loc)
		testing.expect_value(t, tag_to_script(tag3), Maybe(Script)(script), loc = loc)
	}

	check(t, "bng3", "bng2", "beng", SCRIPT_BENGALI)
	check(t, "dev3", "dev2", "deva", SCRIPT_DEVANAGARI)
	check(t, "gjr3", "gjr2", "gujr", SCRIPT_GUJARATI)
	check(t, "gur3", "gur2", "guru", SCRIPT_GURMUKHI)
	check(t, "knd3", "knd2", "knda", SCRIPT_KANNADA)
	check(t, "mlm3", "mlm2", "mlym", SCRIPT_MALAYALAM)
	check(t, "ory3", "ory2", "orya", SCRIPT_ORIYA)
	check(t, "tml3", "tml2", "taml", SCRIPT_TAMIL)
	check(t, "tel3", "tel2", "telu", SCRIPT_TELUGU)
}

// TODO: swap tag and lang
// Expects `tag` to be the first language tag, if there is any.
tag_from_language :: proc(t: ^testing.T, tag: string, lang: string, loc := #caller_location) {
	tag := tag_from_bytes_lossy(tag)
	_, languages := test_tags_for_language(nil, strings.to_lower(lang, context.temp_allocator))
	if small_array.len(languages) != 0 {
		testing.expect_value(t, small_array.get(languages, 0), tag, loc = loc)
	}
}

@(test)
port__tag__tests__tag_from_language_dflt :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "dflt", "")
}

@(test)
port__tag__tests__tag_from_language_ALT :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ALT", "alt")
}

@(test)
port__tag__tests__tag_from_language_ARA :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ARA", "ar")
}

@(test)
port__tag__tests__tag_from_language_AZE :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "AZE", "az")
}

@(test)
port__tag__tests__tag_from_language_az_ir :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "AZE", "az-ir")
}

@(test)
port__tag__tests__tag_from_language_az_az :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "AZE", "az-az")
}

@(test)
port__tag__tests__tag_from_language_ENG :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ENG", "en")
}

@(test)
port__tag__tests__tag_from_language_en_US :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ENG", "en_US")
}

// Western Cham
@(test)
port__tag__tests__tag_from_language_CJA :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "CJA", "cja")
}

// Eastern Cham
@(test)
port__tag__tests__tag_from_language_CJM :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "CJM", "cjm")
}

@(test)
port__tag__tests__tag_from_language_ENV :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "EVN", "eve")
}

// BCP47 and current ISO639-3 code for Halam/Falam Chin
@(test)
port__tag__tests__tag_from_language_HAL :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "HAL", "cfm")
}

// Retired ISO639-3 code for Halam/Falam Chin
@(test)
port__tag__tests__tag_from_language_flm :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "HAL", "flm")
}

@(test)
port__tag__tests__tag_from_language_hy :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "HYE0", "hy")
}

@(test)
port__tag__tests__tag_from_language_hyw :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "HYE", "hyw")
}

// Bawm Chin
@(test)
port__tag__tests__tag_from_language_bgr :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "bgr")
}

// Bualkhaw Chin
@(test)
port__tag__tests__tag_from_language_cbl :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "cbl")
}

// Khumi Awa Chin
@(test)
port__tag__tests__tag_from_language_cka :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "cka")
}

// Mro-Khimi Chin
@(test)
port__tag__tests__tag_from_language_cmr :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "cmr")
}

// Chinbon Chin
@(test)
port__tag__tests__tag_from_language_cnb :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "cnb")
}

// Hakha Chin
@(test)
port__tag__tests__tag_from_language_cnh :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "cnh")
}

// Khumi Chin
@(test)
port__tag__tests__tag_from_language_cnk :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "cnk")
}

// Ngawn Chin
@(test)
port__tag__tests__tag_from_language_cnw :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "cnw")
}

// Asho Chin
@(test)
port__tag__tests__tag_from_language_csh :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "csh")
}

// Siyin Chin
@(test)
port__tag__tests__tag_from_language_csy :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "csy")
}

// Tedim Chin
@(test)
port__tag__tests__tag_from_language_ctd :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "ctd")
}

// Zotung Chin
@(test)
port__tag__tests__tag_from_language_czt :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "czt")
}

// Daai Chin
@(test)
port__tag__tests__tag_from_language_dao :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "dao")
}

// Matu Chin
@(test)
port__tag__tests__tag_from_language_htl :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "hlt")
}

// Mara Chin
@(test)
port__tag__tests__tag_from_language_mrh :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "mrh")
}

// Paite Chin
@(test)
port__tag__tests__tag_from_language_pck :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "pck")
}

// Senthang Chin
@(test)
port__tag__tests__tag_from_language_sez :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "sez")
}

// Tawr Chin
@(test)
port__tag__tests__tag_from_language_tcp :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "tcp")
}

// Thado Chin
@(test)
port__tag__tests__tag_from_language_tcz :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "tcz")
}

// Yos, deprecated by IANA in favor of Zou [zom]
@(test)
port__tag__tests__tag_from_language_yos :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "yos")
}

// Zou
@(test)
port__tag__tests__tag_from_language_zom :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "QIN", "zom")
}

@(test)
port__tag__tests__tag_from_language_FAR :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "FAR", "fa")
}

@(test)
port__tag__tests__tag_from_language_fa_IR :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "FAR", "fa_IR")
}

@(test)
port__tag__tests__tag_from_language_man :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "MNK", "man")
}

// Swadaya Aramaic
@(test)
port__tag__tests__tag_from_language_SWA :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SWA", "aii")
}

// Syriac [macrolanguage]
@(test)
port__tag__tests__tag_from_language_SYR :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYR", "syr")
}

// Western Neo-Aramaic
@(test)
port__tag__tests__tag_from_language_amw :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYR", "amw")
}

// Chaldean Neo-Aramaic
@(test)
port__tag__tests__tag_from_language_cld :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYR", "cld")
}

// Classical Syriac
@(test)
port__tag__tests__tag_from_language_syc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYR", "syc")
}

// Turoyo Aramaic
@(test)
port__tag__tests__tag_from_language_TUA :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "TUA", "tru")
}

// Chinese
@(test)
port__tag__tests__tag_from_language_zh :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh")
}

// Chinese (China)
@(test)
port__tag__tests__tag_from_language_zh_cn :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-cn")
}

// Chinese (Singapore)
@(test)
port__tag__tests__tag_from_language_zh_sg :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-sg")
}

// Chinese (Macao)
@(test)
port__tag__tests__tag_from_language_zh_mo :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHTM", "zh-mo")
}

// Chinese (Macao)
@(test)
port__tag__tests__tag_from_language_zh_hant_mo :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHTM", "zh-hant-mo")
}

// Chinese (Simplified, Macao)
@(test)
port__tag__tests__tag_from_language_zh_hans_mo :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-hans-mo")
}

// Chinese (Hong Kong)
@(test)
port__tag__tests__tag_from_language_ZHH :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHH", "zh-HK")
}

// Chinese (Hong Kong)
@(test)
port__tag__tests__tag_from_language_zh_HanT_hK :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHH", "zH-HanT-hK")
}

// Chinese (Simplified, Hong Kong)
@(test)
port__tag__tests__tag_from_language_zh_HanS_hK :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zH-HanS-hK")
}

// Chinese (Taiwan)
@(test)
port__tag__tests__tag_from_language_zh_tw :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHT", "zh-tw")
}

// Chinese (Simplified)
@(test)
port__tag__tests__tag_from_language_ZHS :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-Hans")
}

// Chinese (Traditional)
@(test)
port__tag__tests__tag_from_language_ZHT :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHT", "zh-Hant")
}

// Chinese (Other)
@(test)
port__tag__tests__tag_from_language_zh_xx :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-xx")
}

@(test)
port__tag__tests__tag_from_language_zh_Hans_TW :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-Hans-TW")
}

@(test)
port__tag__tests__tag_from_language_yue :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHH", "yue")
}

@(test)
port__tag__tests__tag_from_language_yue_Hant :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHH", "yue-Hant")
}

@(test)
port__tag__tests__tag_from_language_yue_Hans :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "yue-Hans")
}

@(test)
port__tag__tests__tag_from_language_ABC :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "abc")
}

@(test)
port__tag__tests__tag_from_language_ABCD :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABCD", "x-hbotabcd")
}

@(test)
port__tag__tests__tag_from_language_asdf_asdf_wer_x_hbotabc_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "asdf-asdf-wer-x-hbotabc-zxc")
}

@(test)
port__tag__tests__tag_from_language_asdf_asdf_wer_x_hbotabc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "asdf-asdf-wer-x-hbotabc")
}

@(test)
port__tag__tests__tag_from_language_asdf_asdf_wer_x_hbotabcd :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABCD", "asdf-asdf-wer-x-hbotabcd")
}

@(test)
port__tag__tests__tag_from_language_asdf_asdf_wer_x_hbot_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "dflt", "asdf-asdf-wer-x-hbot-zxc")
}

@(test)
port__tag__tests__tag_from_language_xy :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "dflt", "xy")
}

// Unknown ISO 639-3
@(test)
port__tag__tests__tag_from_language_xyz :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "XYZ", "xyz")
}

// Unknown ISO 639-3
@(test)
port__tag__tests__tag_from_language_xyz_qw :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "XYZ", "xyz-qw")
}

// Invalid input. The precise answer does not matter, as long as it
// does not crash or get into an infinite loop.

@(test)
port__tag__tests__tag_from_language__fonipa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "IPPH", "-fonipa")
}

// Tags that contain "-fonipa" as a substring but which do not contain
// the subtag "fonipa".

@(test)
port__tag__tests__tag_from_language_en_fonipax :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ENG", "en-fonipax")
}

@(test)
port__tag__tests__tag_from_language_en_x_fonipa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ENG", "en-x-fonipa")
}

@(test)
port__tag__tests__tag_from_language_en_a_fonipa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ENG", "en-a-fonipa")
}

@(test)
port__tag__tests__tag_from_language_en_a_qwe_b_fonipa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ENG", "en-a-qwe-b-fonipa")
}

// International Phonetic Alphabet

@(test)
port__tag__tests__tag_from_language_en_fonipa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "IPPH", "en-fonipa")
}

@(test)
port__tag__tests__tag_from_language_en_fonipax_fonipa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "IPPH", "en-fonipax-fonipa")
}

@(test)
port__tag__tests__tag_from_language_rm_ch_fonipa_sursilv_x_foobar :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "IPPH", "rm-CH-fonipa-sursilv-x-foobar")
}

@(test)
port__tag__tests__tag_from_language_IPPH :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "IPPH", "und-fonipa")
}

@(test)
port__tag__tests__tag_from_language_zh_fonipa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "IPPH", "zh-fonipa")
}

// North American Phonetic Alphabet (Americanist Phonetic Notation)

@(test)
port__tag__tests__tag_from_language_en_fonnapa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "APPH", "en-fonnapa")
}

@(test)
port__tag__tests__tag_from_language_chr_fonnapa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "APPH", "chr-fonnapa")
}

@(test)
port__tag__tests__tag_from_language_APPH :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "APPH", "und-fonnapa")
}

// Uralic Phonetic Alphabet

@(test)
port__tag__tests__tag_from_language_fi_fonupa :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "UPPH", "fi-fonupa")
}

@(test)
port__tag__tests__tag_from_language_UPPH :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "UPPH", "und-fonupa")
}

// Khutsuri Georgian

@(test)
port__tag__tests__tag_from_language_ka_geok :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "KGE", "ka-Geok")
}

@(test)
port__tag__tests__tag_from_language_KGE :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "KGE", "und-Geok")
}

// Irish Traditional

@(test)
port__tag__tests__tag_from_language_IRT :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "IRT", "ga-Latg")
}

// Moldavian

@(test)
port__tag__tests__tag_from_language_MOL :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "MOL", "ro-MD")
}

// Polytonic Greek

@(test)
port__tag__tests__tag_from_language_PGR :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "PGR", "el-polyton")
}

@(test)
port__tag__tests__tag_from_language_el_CY_polyton :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "PGR", "el-CY-polyton")
}

// Estrangela Syriac

@(test)
port__tag__tests__tag_from_language_aii_Syre :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRE", "aii-Syre")
}

@(test)
port__tag__tests__tag_from_language_de_Syre :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRE", "de-Syre")
}

@(test)
port__tag__tests__tag_from_language_syr_Syre :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRE", "syr-Syre")
}

@(test)
port__tag__tests__tag_from_language_und_Syre :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRE", "und-Syre")
}

// Western Syriac

@(test)
port__tag__tests__tag_from_language_aii_Syrj :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRJ", "aii-Syrj")
}

@(test)
port__tag__tests__tag_from_language_de_Syrj :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRJ", "de-Syrj")
}

@(test)
port__tag__tests__tag_from_language_syr_Syrj :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRJ", "syr-Syrj")
}

@(test)
port__tag__tests__tag_from_language_SYRJ :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRJ", "und-Syrj")
}

// Eastern Syriac

@(test)
port__tag__tests__tag_from_language_aii_Syrn :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRN", "aii-Syrn")
}

@(test)
port__tag__tests__tag_from_language_de_Syrn :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRN", "de-Syrn")
}

@(test)
port__tag__tests__tag_from_language_syr_Syrn :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRN", "syr-Syrn")
}

@(test)
port__tag__tests__tag_from_language_SYRN :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SYRN", "und-Syrn")
}

// Test that x-hbot overrides the base language

@(test)
port__tag__tests__tag_from_language_fa_x_hbotabc_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "fa-x-hbotabc-zxc")
}

@(test)
port__tag__tests__tag_from_language_fa_ir_x_hbotabc_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "fa-ir-x-hbotabc-zxc")
}

@(test)
port__tag__tests__tag_from_language_zh_x_hbotabc_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "zh-x-hbotabc-zxc")
}

@(test)
port__tag__tests__tag_from_language_zh_cn_x_hbotabc_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "zh-cn-x-hbotabc-zxc")
}

@(test)
port__tag__tests__tag_from_language_zh_xy_x_hbotabc_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "zh-xy-x-hbotabc-zxc")
}

@(test)
port__tag__tests__tag_from_language_xyz_xy_x_hbotabc_zxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ABC", "xyz-xy-x-hbotabc-zxc")
}

// Unnormalized BCP 47 tags

@(test)
port__tag__tests__tag_from_language_ar_aao :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ARA", "ar-aao")
}

@(test)
port__tag__tests__tag_from_language_art_lojban :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "JBO", "art-lojban")
}

@(test)
port__tag__tests__tag_from_language_kok_gom :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "KOK", "kok-gom")
}

@(test)
port__tag__tests__tag_from_language_i_lux :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "LTZ", "i-lux")
}

@(test)
port__tag__tests__tag_from_language_drh :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "MNG", "drh")
}

@(test)
port__tag__tests__tag_from_language_ar_ary1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "MOR", "ar-ary")
}

@(test)
port__tag__tests__tag_from_language_ar_ary_DZ :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "MOR", "ar-ary-DZ")
}

@(test)
port__tag__tests__tag_from_language_no_bok :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "NOR", "no-bok")
}

@(test)
port__tag__tests__tag_from_language_no_nyn :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "NYN", "no-nyn")
}

@(test)
port__tag__tests__tag_from_language_i_hak :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "i-hak")
}

@(test)
port__tag__tests__tag_from_language_zh_guoyu :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-guoyu")
}

@(test)
port__tag__tests__tag_from_language_zh_min :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-min")
}

@(test)
port__tag__tests__tag_from_language_zh_min_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-min-nan")
}

@(test)
port__tag__tests__tag_from_language_zh_xiang :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ZHS", "zh-xiang")
}

// BCP 47 tags that look similar to unrelated language system tags

@(test)
port__tag__tests__tag_from_language_als :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "SQI", "als")
}

@(test)
port__tag__tests__tag_from_language_far :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "dflt", "far")
}

// A UN M.49 region code, not an extended language subtag

@(test)
port__tag__tests__tag_from_language_ar_001 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "ARA", "ar-001")
}

// An invalid tag

@(test)
port__tag__tests__tag_from_language_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag_from_language(t, "TRK", "tr@foo=bar")
}

test_tags :: proc(
	t: ^testing.T,
	script: Maybe(Script),
	lang: string,
	exp_scripts: []string,
	exp_langs: []string,
	loc := #caller_location,
) {
	scripts, languages := test_tags_for_language(script, lang)

	exp_scripts := lossy_tags(exp_scripts)
	exp_langs := lossy_tags(exp_langs)

	expect_tags(t, &scripts, exp_scripts, loc = loc)
	expect_tags(t, &languages, exp_langs, loc = loc)
}

@(test)
port__tag__tests__tag_full_en :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "en", {}, {"ENG"})
}

@(test)
port__tag__tests__tag_full_en_x_hbscdflt :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "en-x-hbscdflt", {"DFLT"}, {"ENG"})
}

@(test)
port__tag__tests__tag_full_en_latin :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, SCRIPT_LATIN, "en", {"latn"}, {"ENG"})
}

@(test)
port__tag__tests__tag_full_und_fonnapa :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "und-fonnapa", {}, {"APPH"})
}

@(test)
port__tag__tests__tag_full_en_fonnapa :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "en-fonnapa", {}, {"APPH"})
}

@(test)
port__tag__tests__tag_full_und_fonupa :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "und-fonupa", {}, {"UPPH"})
}

@(test)
port__tag__tests__tag_full_fi_fonupa :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "fi-fonupa", {}, {"UPPH"})
}

@(test)
port__tag__tests__tag_full_x_hbot1234_hbsc5678 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot1234-hbsc5678", {"5678"}, {"1234"})
}

@(test)
port__tag__tests__tag_full_x_hbsc5678_hbot1234 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbsc5678-hbot1234", {"5678"}, {"1234"})
}

@(test)
port__tag__tests__tag_hex_mont :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, SCRIPT_MYANMAR, "x-hbot-4d4f4e54", {"mym2", "mymr"}, {"MONT"})
}

@(test)
port__tag__tests__tag_hex_uppercase :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "X-HBOT-4D4F4E54", {}, {"MONT"})
}

@(test)
port__tag__tests__tag_hex_language_override :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "my-x-hbot-4d4f4e54-zxc", {}, {"MONT"})
}

@(test)
port__tag__tests__tag_hex_script_override :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, SCRIPT_LATIN, "en-x-hbsc-64657633", {"dev3"}, {"ENG"})
}

@(test)
port__tag__tests__tag_hex_language_and_script :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-4d4f4e54-hbsc-6d796d32", {"mym2"}, {"MONT"})
}

@(test)
port__tag__tests__tag_hex_script_and_language :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbsc-6d796d32-hbot-4d4f4e54", {"mym2"}, {"MONT"})
}

@(test)
port__tag__tests__tag_hex_preserves_case_and_punctuation :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-41686121-hbsc-41686121", {"Aha!"}, {"Aha!"})
}

@(test)
port__tag__tests__tag_hex_preserves_spaces :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-41424320-hbsc-79692020", {"yi  "}, {"ABC "})
}

@(test)
port__tag__tests__tag_hex_preserves_arbitrary_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-00ff80ab-hbsc-00ff80ab", {"\x00\xff\x80\xab"}, {"\x00\xff\x80\xab"})
}

@(test)
port__tag__tests__tag_hex_preserves_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-00000000-hbsc-00000000", {"\x00\x00\x00\x00"}, {"\x00\x00\x00\x00"})
}

@(test)
port__tag__tests__tag_hex_default_uppercase :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-44464c54-hbsc-44464c54", {"dflt"}, {"dflt"})
}

@(test)
port__tag__tests__tag_hex_default_lowercase :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-64666c74-hbsc-64666c74", {"DFLT"}, {"DFLT"})
}

@(test)
port__tag__tests__tag_hex_ignores_trailing_digits :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbot-326c6f6e67-hbsc-326c6f6e67", {"2lon"}, {"2lon"})
}

@(test)
port__tag__tests__tag_hex_first_override :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "fa-x-hbot-41686121-hbotabc-zxc", {}, {"Aha!"})
}

@(test)
port__tag__tests__tag_text_first_override :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "fa-x-hbotabc-hbot-41686121-zxc", {}, {"ABC"})
}

@(test)
port__tag__tests__tag_text_mont :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "x-hbotmont", {}, {"MONT"})
}

@(test)
port__tag__tests__tag_hex_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	hexes := [?]string {
		"",
		"1",
		"1a",
		"414243",
		"4142432",
		"1a2b3c4x",
		"4d4f-4e54",
		"+d4f4e54",
		"-d4f4e54",
		"4d4f4e5\u00e9",
	}
	for hex in hexes {
		language := fmt.tprintf("en-x-hbot-%s-hbsc-%s", hex, hex)
		scripts, languages := test_tags_for_language(SCRIPT_LATIN, language)
		expect_tags(t, &scripts, {{'l', 'a', 't', 'n'}}, language)
		expect_tags(t, &languages, {{'E', 'N', 'G', ' '}}, language)

		language = fmt.tprintf("x-hbot-%s-hbsc-%s", hex, hex)
		scripts, languages = test_tags_for_language(nil, language)
		testing.expectf(t, small_array.len(scripts) == 0, "%s", language)
		testing.expectf(t, small_array.len(languages) == 0, "%s", language)
	}
}

@(test)
port__tag__tests__tag_full_ml :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, SCRIPT_MALAYALAM, "ml", {"mlm3", "mlm2", "mlym"}, {"MAL", "MLR"})
}

@(test)
port__tag__tests__tag_full_xyz :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "xyz", {}, {"XYZ"})
}

@(test)
port__tag__tests__tag_full_xy :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_tags(t, nil, "xy", {}, {})
}

// ---- Golden tests (testdata/tag-01/README.md) ----

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)
FNV_PRIME :: u64(0x0000_0100_0000_01b3)

// The oracle's hash of one result: its script tags, then its language tags,
// each list followed by a 0xff byte.
hash_result :: proc(hash_: ^u64, scripts, languages: ^Three_Tags) {
	for list in ([2]^Three_Tags{scripts, languages}) {
		for tag in small_array.slice(list) {
			for byte_ in tag {
				hash_^ = (hash_^ ~ u64(byte_)) * FNV_PRIME
			}
		}
		hash_^ = (hash_^ ~ 0xff) * FNV_PRIME
	}
}

// The rows of tags.tsv whose first field is `kind`, without it. On the temp
// allocator, over `data`, which the caller deletes.
tag_rows :: proc(t: ^testing.T, kind: string, columns: int, data: ^[]u8) -> [][]string {
	path := testkit.package_file("testdata/tag-01/tags.tsv")
	err: os.Error
	data^, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return nil
	}
	rows := make([dynamic][]string, context.temp_allocator)
	text := string(data^)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if fields[0] != kind {
			continue
		}
		if testing.expectf(t, len(fields) == columns + 1, "tags.tsv: %q", line) {
			append(&rows, fields[1:])
		}
	}
	testing.expectf(t, len(rows) > 0, "tags.tsv has no %s rows", kind)
	return rows[:]
}

// A field's bytes: `%xx` is the byte xx. In the temp allocator.
golden_bytes :: proc(t: ^testing.T, field: string) -> string {
	bytes := make([dynamic]u8, 0, len(field), context.temp_allocator)
	for i := 0; i < len(field); i += 1 {
		if field[i] != '%' {
			append(&bytes, field[i])
			continue
		}
		value, ok := strconv.parse_u64_of_base(field[i + 1:][:2], 16)
		testing.expectf(t, ok, "field %q", field)
		append(&bytes, u8(value))
		i += 2
	}
	return string(bytes[:])
}

// The script of an ISO 15924 tag; none for `-`.
golden_script :: proc(t: ^testing.T, field: string) -> Maybe(Script) {
	if field == "-" {
		return nil
	}
	bytes := golden_bytes(t, field)
	tag: [4]u8
	testing.expectf(t, len(bytes) == 4, "script %q", field)
	copy(tag[:], bytes)
	return Script(font_types.Tag(tag))
}

// Tags as the oracle writes them: eight hex digits each, `-` for none.
golden_tags_text :: proc(tags: ^Three_Tags) -> string {
	if small_array.len(tags^) == 0 {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	for tag, i in small_array.slice(tags) {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		for byte_ in tag {
			fmt.sbprintf(&b, "%02x", byte_)
		}
	}
	return strings.to_string(b)
}

// Every `Script` constant, and none, without a language.
@(test)
port__tag__golden_scripts :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: []u8
	defer delete(data)
	for row in tag_rows(t, "script", 2, &data) {
		scripts, languages := script_tags_for_language(golden_script(t, row[0]), nil)
		got := golden_tags_text(&scripts)
		testing.expectf(t, got == row[1], "script %s: got %s, want %s", row[0], got, row[1])
		testing.expectf(t, small_array.len(languages) == 0, "script %s has languages", row[0])
	}
}

// Every language of the corpus, with and without a script.
@(test)
port__tag__golden_languages :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: []u8
	defer delete(data)
	for row in tag_rows(t, "language", 4, &data) {
		language := golden_bytes(t, row[0])
		script := golden_script(t, row[1])
		scripts, languages := test_tags_for_language(script, language)
		got := golden_tags_text(&scripts)
		testing.expectf(t, got == row[2], "%s for %s: scripts %s, want %s", row[0], row[1], got, row[2])
		got = golden_tags_text(&languages)
		testing.expectf(t, got == row[3], "%s for %s: languages %s, want %s", row[0], row[1], got, row[3])
	}
}

// Every script of the corpus crossed with the languages of its
// `cross_language` rows: one hash per script.
@(test)
port__tag__golden_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	language_data: []u8
	defer delete(language_data)
	languages := make([dynamic]Language, context.temp_allocator)
	for row in tag_rows(t, "cross_language", 1, &language_data) {
		language, ok := language_make(golden_bytes(t, row[0]), context.temp_allocator)
		testing.expectf(t, ok, "language %q", row[0])
		append(&languages, language)
	}
	data: []u8
	defer delete(data)
	for row in tag_rows(t, "cross", 2, &data) {
		script := golden_script(t, row[0])
		hash := FNV_OFFSET
		for &language in languages {
			script_tags, language_tags := script_tags_for_language(script, &language)
			hash_result(&hash, &script_tags, &language_tags)
		}
		got := fmt.tprintf("%016x", hash)
		testing.expectf(t, got == row[1], "script %s: hash %s, want %s", row[0], got, row[1])
	}
}

// `lang_matches`, `subtag_matches` and `strncmp` on two strings.
@(test)
port__tag__golden_matches :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: []u8
	defer delete(data)
	for row in tag_rows(t, "matches", 4, &data) {
		a := golden_bytes(t, row[0])
		b := golden_bytes(t, row[1])
		n, ok := strconv.parse_int(row[2], 10)
		testing.expectf(t, ok, "number %q", row[2])
		got := fmt.tprintf("%d%d%d", int(lang_matches(a, b)), int(subtag_matches(a, b)), int(strncmp(a, b, n)))
		testing.expectf(t, got == row[3], "%s %s %d: got %s, want %s", row[0], row[1], n, got, row[3])
	}
}

// The tag procs that harfrust's tests do not reach: any bytes, packed and
// tested, without validation.
@(test)
port__tag__golden_tag_ext :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: []u8
	defer delete(data)
	for row in tag_rows(t, "tag", 5, &data) {
		tag := tag_from_bytes_lossy(golden_bytes(t, row[0]))
		got := fmt.tprintf("%08x", tag_as_u32(tag))
		testing.expectf(t, got == row[1], "%s: %s, want %s", row[0], got, row[1])
		testing.expectf(t, fmt.tprint(tag_is_null(tag)) == row[2], "%s: null", row[0])
		got = fmt.tprintf("%08x", tag_as_u32(tag_to_uppercase(tag)))
		testing.expectf(t, got == row[3], "%s: uppercase %s, want %s", row[0], got, row[3])
		got = fmt.tprintf("%08x", tag_as_u32(TAG_DEFAULT_LANGUAGE))
		testing.expectf(t, got == row[4], "default language %s, want %s", got, row[4])
	}
}
