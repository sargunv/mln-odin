package mln_third_party_harfrust

import "core:strings"
import "mln:support"

// A language tag used to select shaping rules: ASCII lowercase, with `-` for
// `_`. Owned: free it with `language_destroy` and the allocator that made it.
// Two languages are equal when their bytes are, so a `Language` keys a map by
// content.
Language :: distinct string

// Creates a language from nonempty bytes.
//
// ASCII letters are lowercased and underscores become hyphens. `ok` is false
// for empty input. Returns memory from `allocator`; free it with
// `language_destroy`.
language_make :: proc(bytes_: string, allocator := context.allocator) -> (language: Language, ok: bool) {
	if len(bytes_) == 0 {
		return "", false
	}
	buf := make([]u8, len(bytes_), allocator)
	copy(buf, bytes_)

	// Convert uppercase to lowercase and replace '_' with '-'.
	for &b in buf {
		b = canonical_byte(b)
	}
	return Language(string(buf)), true
}

// Whether a language tag as a font stores it is `specific` or a less specific
// form of it. An empty tag matches only the text without a language, for which
// `specific` is nil. Borrows both.
@(private)
language_matches_raw :: proc "contextless" (raw: []u8, specific: ^Language) -> bool {
	if len(raw) == 0 || raw[0] == 0 {
		return specific == nil
	}
	if specific == nil {
		return false
	}
	specific := language_as_bytes(specific^)
	len_ := 0
	// Match hb_language_from_string(raw, length) without allocating.
	for byte_ in raw[:min(len(raw), 63)] {
		b := canonical_byte(byte_)
		if !(b >= 'a' && b <= 'z') && !(b >= '0' && b <= '9') && b != '-' {
			break
		}
		if len_ >= len(specific) || specific[len_] != b {
			return false
		}
		len_ += 1
	}
	return len(specific) == len_ || specific[len_] == '-'
}

@(private = "file")
canonical_byte :: proc "contextless" (b: u8) -> u8 {
	switch b {
	case 'A' ..= 'Z':
		return b + ('a' - 'A')
	case '_':
		return '-'
	}
	return b
}

// Returns the language as bytes.
language_as_bytes :: #force_inline proc "contextless" (self: Language) -> []u8 {
	return transmute([]u8)string(self)
}

// Returns the language as UTF-8, or an empty string for invalid UTF-8.
language_as_str :: proc(self: Language) -> string {
	if _, ok := support.utf8_validate(language_as_bytes(self)); !ok {
		return ""
	}
	return string(self)
}

// A copy of `self` from `allocator`.
language_clone :: proc(self: Language, allocator := context.allocator) -> Language {
	return Language(strings.clone(string(self), allocator))
}

// Frees the language's bytes (made with `allocator`) and leaves it empty.
language_destroy :: proc(self: ^Language, allocator := context.allocator) {
	if len(self^) == 0 {
		return
	}
	delete(string(self^), allocator)
	self^ = ""
}
