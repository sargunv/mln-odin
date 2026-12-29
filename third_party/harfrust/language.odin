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
		if b >= 'A' && b <= 'Z' {
			b += 'a' - 'A'
		} else if b == '_' {
			b = '-'
		}
	}
	return Language(string(buf)), true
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
