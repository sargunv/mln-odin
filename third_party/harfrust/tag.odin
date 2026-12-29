package mln_third_party_harfrust

import "core:container/small_array"
import "core:slice"
import "core:strings"
import "mln:support"
import font_types "mln:third_party/font_types"

// Languages, subtags and specs are byte strings: every proc compares bytes,
// and letter tests are ASCII only.

// At most three OpenType tags, from most to least preferred. Read them with
// `small_array.slice(&tags)`.
//
// Pushing into a full array does nothing.
@(private)
Three_Tags :: small_array.Small_Array(3, font_types.Tag)

// Converts an optional script and language (nil for none) to preferred
// OpenType script and language-system tags.
@(private)
script_tags_for_language :: proc(script: Maybe(Script), language: ^Language) -> (scripts, languages: Three_Tags) {
	needs_script := true

	private_use_subtag: Maybe(string)
	prefix := ""
	if language != nil {
		// Not empty: `language_make` refuses that.
		language := string(language^)
		if strings.has_prefix(language, "x-") {
			private_use_subtag = language
		} else {
			i := 1
			for i < len(language) {
				if language[i - 1] == '-' && i + 1 < len(language) && language[i + 1] == '-' {
					if language[i] == 'x' {
						private_use_subtag = language[i:]
						if len(prefix) == 0 {
							prefix = language[:i - 1]
						}

						break
					}
					prefix = language[:i - 1]
				}

				i += 1
			}

			if len(prefix) == 0 {
				prefix = language[:i]
			}
		}

		needs_script = !parse_private_use_subtag(private_use_subtag, "-hbsc", u8_to_ascii_lowercase, &scripts)

		needs_language := !parse_private_use_subtag(private_use_subtag, "-hbot", u8_to_ascii_uppercase, &languages)

		if needs_language && len(prefix) != 0 {
			tags_from_language(prefix, &languages)
		}
	}

	if needs_script {
		all_tags_from_script(script, &scripts)
	}

	return scripts, languages
}

// Adds the tag that follows `prefix` in the private-use subtag (nil for
// none) to `tags`; false if there is none.
@(private = "file")
parse_private_use_subtag :: proc(
	private_use_subtag: Maybe(string),
	prefix: string,
	normalize: proc(char: u8) -> u8,
	tags: ^Three_Tags,
) -> bool {
	private_use_subtag := private_use_subtag.? or_return

	idx := strings.index(private_use_subtag, prefix)
	if idx < 0 {
		return false
	}
	private_use_subtag = private_use_subtag[idx + len(prefix):]

	tag: font_types.Tag
	if strings.has_prefix(private_use_subtag, "-") {
		// Hexadecimal tags encode four bytes without case normalization.
		hex := private_use_subtag[1:]
		if len(hex) < 8 {
			return false
		}
		value: u32
		for i in 0 ..< 8 {
			digit := u8_hex_digit(hex[i]) or_return
			value = (value << 4) | digit
		}
		tag = font_types.tag_from_u32(value)
	} else {
		letters: small_array.Small_Array(4, u8)
		for i in 0 ..< min(len(private_use_subtag), 4) {
			c := private_use_subtag[i]
			if !support.is_ascii_alphanumeric(c) {
				break
			}
			small_array.push(&letters, normalize(c))
		}

		if small_array.len(letters) == 0 {
			return false
		}

		tag = tag_from_bytes_lossy(string(small_array.slice(&letters)))
	}

	// Some bits magic from HarfBuzz...
	if tag_as_u32(tag) & 0xDFDF_DFDF == tag_as_u32(TAG_DEFAULT_SCRIPT) {
		tag = font_types.tag_from_u32(tag_as_u32(tag) ~ ~u32(0xDFDF_DFDF))
	}

	small_array.push(tags, tag)

	return true
}

// Orders the first subtags of `s1` and `s2`; a zero byte ends one too, as in
// `open_type_languages`.
@(private = "file")
lang_cmp :: proc(s1, s2: string) -> slice.Ordering {
	first_subtag_len :: proc(s: string) -> int {
		for i in 0 ..< len(s) {
			if s[i] == '-' || s[i] == 0 {
				return i
			}
		}
		return len(s)
	}

	da := first_subtag_len(s1)
	db := first_subtag_len(s2)
	n := max(da, db)
	ea := min(n, len(s1))
	eb := min(n, len(s2))
	return slice.cmp(s1[:ea], s2[:eb])
}

// Whether `language` holds `subtag` (which starts with `-`) where a subtag
// ends.
@(private)
subtag_matches :: proc(language, subtag: string) -> bool {
	for i in 0 ..= len(language) - len(subtag) {
		end := i + len(subtag)
		if language[i:end] != subtag {
			continue
		}
		if end == len(language) || !support.is_ascii_alphanumeric(language[end]) {
			return true
		}
	}

	return false
}

// Whether `language` is `spec`, or `spec` and more subtags.
@(private)
lang_matches :: proc(language, spec: string) -> bool {
	return strings.has_prefix(language, spec) && (len(language) == len(spec) || language[len(spec)] == '-')
}

// Whether the first `n` bytes (or all, of a shorter string) are equal.
@(private)
strncmp :: proc(s1, s2: string, n: int) -> bool {
	n1 := min(n, len(s1))
	n2 := min(n, len(s2))
	return s1[:n1] == s2[:n2]
}

@(private = "file")
tags_from_language :: proc(language: string, tags: ^Three_Tags) {
	// Check for matches of multiple subtags.
	if _, ok := support.utf8_validate(transmute([]u8)language); ok && tags_from_complex_language(language, tags) {
		return
	}

	sublang := language

	// Find a language matching in the first component.
	if i := strings.index_byte(language, '-'); i >= 0 && len(language) >= 6 {
		// If there is an extended language tag, use it.
		rest := language[i + 1:]
		extlang_len := strings.index_byte(rest, '-')
		if extlang_len < 0 {
			extlang_len = len(rest)
		}
		if extlang_len == 3 && support.is_ascii_alphabetic(rest[0]) {
			sublang = rest
		}
	}

	languages := &open_type_languages

	idx, found := support.binary_search_by(
		languages[:],
		sublang,
		proc(v: Lang_Tag, sublang: string) -> slice.Ordering {
			v := v
			return lang_cmp(string(v.language[:]), sublang)
		},
	)
	if found {
		for idx != 0 && languages[idx].language == languages[idx - 1].language {
			idx -= 1
		}

		// This never reaches the table's last entry, so `zzj` has no tag.
		count := min(small_array.space(tags^), len(languages) - idx - 1)
		for i in 0 ..< count {
			entry := languages[idx + i]
			if entry.language != languages[idx].language || tag_is_null(entry.tag) {
				break
			}
			small_array.push(tags, entry.tag)
		}

		return
	}

	if len(language) == 3 {
		small_array.push(tags, tag_to_uppercase(tag_from_bytes_lossy(language)))
	}
}

@(private = "file")
all_tags_from_script :: proc(script: Maybe(Script), tags: ^Three_Tags) {
	script, has_script := script.?
	if !has_script {
		return
	}
	if tag, ok := new_tag_from_script(script); ok {
		// `SCRIPT_MYANMAR` maps to 'mym2', but there is no 'mym3'.
		if tag != {'m', 'y', 'm', '2'} {
			tag3 := tag
			tag3[3] = '3'
			small_array.push(tags, tag3)
		}
		small_array.push(tags, tag)
	}
	small_array.push(tags, old_tag_from_script(script))
}

@(private = "file")
new_tag_from_script :: proc(script: Script) -> (tag: font_types.Tag, ok: bool) {
	switch script {
	case SCRIPT_BENGALI:
		return {'b', 'n', 'g', '2'}, true
	case SCRIPT_DEVANAGARI:
		return {'d', 'e', 'v', '2'}, true
	case SCRIPT_GUJARATI:
		return {'g', 'j', 'r', '2'}, true
	case SCRIPT_GURMUKHI:
		return {'g', 'u', 'r', '2'}, true
	case SCRIPT_KANNADA:
		return {'k', 'n', 'd', '2'}, true
	case SCRIPT_MALAYALAM:
		return {'m', 'l', 'm', '2'}, true
	case SCRIPT_ORIYA:
		return {'o', 'r', 'y', '2'}, true
	case SCRIPT_TAMIL:
		return {'t', 'm', 'l', '2'}, true
	case SCRIPT_TELUGU:
		return {'t', 'e', 'l', '2'}, true
	case SCRIPT_MYANMAR:
		return {'m', 'y', 'm', '2'}, true
	case:
		return {}, false
	}
}

@(private = "file")
old_tag_from_script :: proc(script: Script) -> font_types.Tag {
	// This seems to be accurate as of end of 2012.
	switch script {
	case SCRIPT_MATH:
		return {'m', 'a', 't', 'h'}

	// Hiragana and Katakana both map to 'kana'.
	case SCRIPT_HIRAGANA:
		return {'k', 'a', 'n', 'a'}

	// Spaces at the end are preserved, unlike ISO 15924.
	case SCRIPT_LAO:
		return {'l', 'a', 'o', ' '}
	case SCRIPT_YI:
		return {'y', 'i', ' ', ' '}
	// Unicode-5.0 additions.
	case SCRIPT_NKO:
		return {'n', 'k', 'o', ' '}
	// Unicode-5.1 additions.
	case SCRIPT_VAI:
		return {'v', 'a', 'i', ' '}

	// Else, just change first char to lowercase and return.
	case:
		return font_types.tag_from_u32(tag_as_u32(script_tag(script)) | 0x2000_0000)
	}
}

// Tags

// The first four bytes of `text`, padded with spaces, without validation.
@(private)
tag_from_bytes_lossy :: proc(text: string) -> font_types.Tag {
	tag := font_types.Tag{' ', ' ', ' ', ' '}
	copy(tag[:], text)
	return tag
}

@(private)
tag_as_u32 :: proc(self: font_types.Tag) -> u32 {
	return u32(transmute(u32be)([4]u8)(self))
}

@(private)
tag_is_null :: proc(self: font_types.Tag) -> bool {
	return self == {}
}

@(private)
TAG_DEFAULT_SCRIPT :: font_types.Tag{'D', 'F', 'L', 'T'}

@(private)
TAG_DEFAULT_LANGUAGE :: font_types.Tag{'d', 'f', 'l', 't'}

// Converts tag to uppercase.
@(private)
tag_to_uppercase :: proc(self: font_types.Tag) -> font_types.Tag {
	tag := self
	for &c in tag {
		c = u8_to_ascii_uppercase(c)
	}
	return tag
}

// ASCII characters

@(private = "file")
u8_to_ascii_lowercase :: proc(char: u8) -> u8 {
	return char + ('a' - 'A') if char >= 'A' && char <= 'Z' else char
}

@(private = "file")
u8_to_ascii_uppercase :: proc(char: u8) -> u8 {
	return char - ('a' - 'A') if char >= 'a' && char <= 'z' else char
}

// The value of a hexadecimal digit; `ok` is false for any other character.
@(private = "file")
u8_hex_digit :: proc(char: u8) -> (digit: u32, ok: bool) {
	switch char {
	case '0' ..= '9':
		return u32(char - '0'), true
	case 'a' ..= 'f':
		return u32(char - 'a') + 10, true
	case 'A' ..= 'F':
		return u32(char - 'A') + 10, true
	}
	return 0, false
}
