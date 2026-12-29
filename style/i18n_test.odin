#+test
#+private file
package mln_style

import "core:slice"
import "core:testing"
import "core:unicode/utf8"
import "mln:support/testkit"

@(test)
i18n__tests__vertical_punctuation_maps_through_a_sorted_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := &vertical_punctuation
	sorted := true
	for i in 0 ..< len(table) - 1 {
		if !(table[i].horizontal < table[i + 1].horizontal) {
			sorted = false
			break
		}
	}
	testing.expect(t, sorted)
	testing.expect_value(t, verticalize_punctuation('(') or_else 0, '\ufe35')
	testing.expect_value(t, verticalize_punctuation('\uff63') or_else 0, '\ufe42')
	_, has_form := verticalize_punctuation('a')
	testing.expect(t, !has_form)
}

@(test)
i18n__tests__general_categories_cover_every_plane :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_digit('7'))
	testing.expect(t, is_digit('٣'))
	testing.expect(t, !is_digit('A'))
	testing.expect(t, is_uppercase('A'))
	testing.expect(t, is_uppercase('М'))
	testing.expect(t, !is_uppercase('a'))
	testing.expect(t, is_punctuation_or_symbol('-'))
	testing.expect(t, is_punctuation_or_symbol('$'))
	testing.expect(t, !is_punctuation_or_symbol('a'))
	testing.expect(t, !is_punctuation_or_symbol('\uffff'))
	// Characters beyond the BMP have categories too.
	testing.expect(t, is_digit('\U0001d7ce')) // MATHEMATICAL BOLD DIGIT ZERO
	testing.expect(t, is_uppercase('\U00010400')) // DESERET CAPITAL LETTER LONG I
	testing.expect(t, is_punctuation_or_symbol('\U0001f600'))
}

// The characters of `s`, from `context.allocator`.
chars :: proc(s: string) -> []rune {
	return utf8.string_to_runes(s)
}

@(test)
i18n__tests__verticalizes_punctuation_between_upright_neighbors :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := chars("中(中)")
	defer delete(input)
	got := verticalize_punctuation_str(input)
	defer delete(got, context.allocator)
	want := chars("中\ufe35中\ufe36")
	defer delete(want)
	testing.expect(t, slice.equal(got, want))
	// A rotated neighbor keeps it horizontal.
	rotated := chars("a(b")
	defer delete(rotated)
	got_rotated := verticalize_punctuation_str(rotated)
	defer delete(got_rotated, context.allocator)
	testing.expect(t, slice.equal(got_rotated, rotated))
	alone := chars("(")
	defer delete(alone)
	got_alone := verticalize_punctuation_str(alone)
	defer delete(got_alone, context.allocator)
	want_alone := chars("\ufe35")
	defer delete(want_alone)
	testing.expect(t, slice.equal(got_alone, want_alone))
}

@(test)
i18n__tests__supported_script_allowlists_pbf_safe_scripts_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Scripts and common characters glyph PBFs render one code point at a time.
	testing.expect(t, char_in_supported_script('A'))
	testing.expect(t, char_in_supported_script('é'))
	testing.expect(t, char_in_supported_script('ệ')) // Vietnamese precomposed (Latin Extended Additional)
	testing.expect(t, char_in_supported_script('Ω'))
	testing.expect(t, char_in_supported_script('Ж'))
	testing.expect(t, char_in_supported_script('Ա')) // Armenian
	testing.expect(t, char_in_supported_script('א')) // Hebrew (unpointed)
	testing.expect(t, char_in_supported_script('ع')) // Arabic (unpointed)
	testing.expect(t, char_in_supported_script('ა')) // Georgian
	testing.expect(t, char_in_supported_script('Ა')) // Georgian Extended
	testing.expect(t, char_in_supported_script('ሀ')) // Ethiopic
	testing.expect(t, char_in_supported_script('Ꭰ')) // Cherokee
	testing.expect(t, char_in_supported_script('ⴰ')) // Tifinagh
	testing.expect(t, char_in_supported_script('中')) // Han
	testing.expect(t, char_in_supported_script('あ')) // Hiragana
	testing.expect(t, char_in_supported_script('한')) // Hangul Syllable
	testing.expect(t, char_in_supported_script(' '))
	testing.expect(t, char_in_supported_script('\u200b')) // ZWSP
	testing.expect(t, char_in_supported_script('\u200d')) // ZWJ

	// Scripts requiring OpenType shaping.
	testing.expect(t, !char_in_supported_script('\u0915')) // Devanagari
	testing.expect(t, !char_in_supported_script('\u0d9a')) // Sinhala
	testing.expect(t, !char_in_supported_script('ก')) // Thai
	testing.expect(t, !char_in_supported_script('ກ')) // Lao
	testing.expect(t, !char_in_supported_script('\u0f40')) // Tibetan
	testing.expect(t, !char_in_supported_script('\u1000')) // Myanmar
	testing.expect(t, !char_in_supported_script('\u1780')) // Khmer
	testing.expect(t, !char_in_supported_script('\u0710')) // Syriac
	testing.expect(t, !char_in_supported_script('\u0780')) // Thaana
	testing.expect(t, !char_in_supported_script('\u1820')) // Mongolian
	testing.expect(t, !char_in_supported_script('\ua984')) // Javanese
	testing.expect(t, !char_in_supported_script('\u1100')) // Conjoining Hangul Jamo

	// Combining marks and non-BMP characters cannot be shaped by PBFs.
	testing.expect(t, !char_in_supported_script('\u0301')) // Latin combining acute
	testing.expect(t, !char_in_supported_script('\u05b8')) // Hebrew qamats
	testing.expect(t, !char_in_supported_script('\u064e')) // Arabic fatha
	testing.expect(t, !char_in_supported_script('\u0e31')) // Thai mai han-akat
	testing.expect(t, !char_in_supported_script('\U0001f600')) // Non-BMP emoji
	testing.expect(t, !char_in_supported_script('\U00020000')) // CJK Extension B
}

// The FNV-1a hash of the characters `predicate` holds for, in order, and how
// many they are.
hash_chars :: proc(predicate: proc(chr: rune) -> bool) -> (count: int, hash_: u64) {
	hash_ = FNV_OFFSET
	for c in u32(0) ..= 0x10FFFF {
		if 0xD800 <= c && c <= 0xDFFF {
			continue
		}
		if predicate(rune(c)) {
			hash_ = fnv_u64(hash_, u64(c))
			count += 1
		}
	}
	return
}

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_u64 :: proc(hash_: u64, value: u64) -> u64 {
	hash_ := hash_
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		hash_ = (hash_ ~ u64(b)) * 0x100000001b3
	}
	return hash_
}

// Every predicate over every character. The counts and hashes come from the
// oracle.
@(test)
port__i18n__every_char_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name:      string,
		predicate: proc(chr: rune) -> bool,
		count:     int,
		hash:      u64,
	}
	spaced :: proc(chr: rune) -> bool {return allows_letter_spacing([]rune{'a', chr})}
	supported :: proc(chr: rune) -> bool {
		bytes_, n := utf8.encode_rune(chr)
		text := [5]u8{'a', bytes_[0], bytes_[1], bytes_[2], bytes_[3]}
		return is_string_in_supported_script(string(text[:1 + n]))
	}
	cases := [?]Case {
		{"allows_letter_spacing", spaced, 1110832, 0x4983eaad63a823a5},
		{"allows_fixed_width_glyph_generation", allows_fixed_width_glyph_generation, 42460, 0xe5d8f40ddb07e518},
		{"has_upright_vertical_orientation", has_upright_vertical_orientation, 43183, 0x41a04f14acfd6f70},
		{"char_in_supported_script", char_in_supported_script, 58120, 0x69eecceabb300bcb},
		{"is_string_in_supported_script", supported, 58120, 0x69eecceabb300bcb},
		{"is_char_in_complex_shaping_script", is_char_in_complex_shaping_script, 1232, 0x07f103a8bc3e2fa5},
		{"is_whitespace", is_whitespace, 6, 0xc2ec0dd3c0c1120c},
		{"is_digit", is_digit, 770, 0x48c5e78bc31c53e6},
		{"is_uppercase", is_uppercase, 1906, 0xeb1bcf9ad91cfeba},
		{"is_punctuation_or_symbol", is_punctuation_or_symbol, 9620, 0x0d47d1840fcdb2e9},
		{"is_variation_selector", is_variation_selector, 260, 0xc157ec5e280e4df0},
		{"is_breaking_whitespace", is_breaking_whitespace, 22, 0xc867ff305dd5072d},
		{"breaks_or_stands_upright", breaks_or_stands_upright, 43040, 0xb4bc06a1f4c75854},
		{"is_mark", is_mark, 2580, 0x48dc57ce768fc490},
		{"extends_previous", extends_previous, 2582, 0xd29caf03106c3995},
	}
	for c in cases {
		count, hash_ := hash_chars(c.predicate)
		testing.expectf(t, count == c.count && hash_ == c.hash, "%s: %d, 0x%x", c.name, count, hash_)
	}

	// Each character's vertical form, and that of the parentheses around it,
	// which depends on its orientation.
	hash_ := FNV_OFFSET
	for c in u32(0) ..= 0x10FFFF {
		if 0xD800 <= c && c <= 0xDFFF {
			continue
		}
		hash_ = fnv_u64(hash_, u64(verticalize_punctuation(rune(c)) or_else 0))
		vertical := verticalize_punctuation_str([]rune{'(', rune(c), ')'})
		defer delete(vertical, context.allocator)
		for v in vertical {
			hash_ = fnv_u64(hash_, u64(v))
		}
	}
	testing.expect_value(t, hash_, 0xae8341d16ccc04fd)

	hash_ = FNV_OFFSET
	for start in u32(0) ..= 0xFFFF {
		if glyph_range_is_entirely_locally_generated(u16(start)) {
			hash_ = fnv_u64(hash_, u64(start))
		}
	}
	testing.expect_value(t, hash_, 0xfcadb0b9cf8eec89)
}
