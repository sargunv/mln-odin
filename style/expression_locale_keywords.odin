package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// The collation keywords of a language tag's Unicode extension (`-u-`), for
// the platforms that take them as collator options.

// A collator's `kf` Unicode extension: which case sorts first.
@(private)
Case_First :: enum {
	Upper,
	Lower,
	Off,
}

// The keyword value: `upper`, `lower` or `false`.
@(private)
case_first_as_str :: proc(self: Case_First) -> string {
	switch self {
	case .Upper:
		return "upper"
	case .Lower:
		return "lower"
	case .Off:
		return "false"
	}
	return ""
}

// The collation keywords of a BCP 47 language tag's Unicode extension, for
// the platforms that take them as options rather than in the tag. A keyword
// whose value isn't valid for it is left out.
//
// Free it with `collation_keywords_destroy`.
@(private)
Collation_Keywords :: struct {
	// `co`, such as `phonebk`. Owned.
	collation:  Maybe(string),
	// `kf`.
	case_first: Maybe(Case_First),
	// `kn`.
	numeric:    Maybe(bool),
	// The allocator of `collation`.
	allocator:  runtime.Allocator,
}

// The keywords of `tag`. Returns memory from `allocator`; free with
// `collation_keywords_destroy`.
@(private)
collation_keywords_parse :: proc(tag: string, allocator := context.allocator) -> Collation_Keywords {
	// `tag` with its ASCII letters in lower case.
	lower := make([]u8, len(tag), context.temp_allocator)
	for i in 0 ..< len(tag) {
		lower[i] = tag[i] | 0x20 if tag[i] >= 'A' && tag[i] <= 'Z' else tag[i]
	}
	keywords := Collation_Keywords {
		allocator = allocator,
	}
	in_unicode_extension := false
	// The key being read, and the subtags of its `value`.
	keyword: Maybe(string)
	value := make([dynamic]string, context.temp_allocator)
	// An empty subtag ends the tag.
	subtags := make([dynamic]string, context.temp_allocator)
	rest := string(lower)
	for at := strings.index_any(rest, "-_"); at >= 0; at = strings.index_any(rest, "-_") {
		append(&subtags, rest[:at])
		rest = rest[at + 1:]
	}
	append(&subtags, rest, "")
	for subtag in subtags {
		if len(subtag) == 2 && in_unicode_extension {
			if key, ok := keyword.?; ok {
				collation_keywords_set(&keywords, key, value[:])
			}
			keyword = subtag
			clear(&value)
		} else if len(subtag) > 2 {
			if keyword != nil {
				append(&value, subtag)
			}
		} else {
			// A singleton, which starts an extension, or the end.
			if key, ok := keyword.?; ok {
				collation_keywords_set(&keywords, key, value[:])
				keyword = nil
				clear(&value)
			}
			if subtag == "x" {
				break
			}
			in_unicode_extension = subtag == "u"
		}
	}
	return keywords
}

// Sets a keyword from its value's subtags, unless it's set already.
@(private = "file")
collation_keywords_set :: proc(self: ^Collation_Keywords, key: string, value: []string) {
	switch key {
	case "co":
		if len(value) == 0 || self.collation != nil {
			return
		}
		for subtag in value {
			if len(subtag) > 8 {
				return
			}
			for i in 0 ..< len(subtag) {
				switch subtag[i] {
				case '0' ..= '9', 'a' ..= 'z', 'A' ..= 'Z':
				case:
					return
				}
			}
		}
		self.collation = strings.join(value, "-", self.allocator)
	case "kf":
		if len(value) != 1 || self.case_first != nil {
			return
		}
		switch value[0] {
		case "upper":
			self.case_first = .Upper
		case "lower":
			self.case_first = .Lower
		case "false":
			self.case_first = .Off
		}
	case "kn":
		if self.numeric != nil {
			return
		}
		if len(value) == 0 || len(value) == 1 && value[0] == "true" {
			self.numeric = true
		} else if len(value) == 1 && value[0] == "false" {
			self.numeric = false
		}
	}
}

// `base`, a language tag without extensions, with these keywords in
// canonical order. Returns memory from `allocator`.
@(private)
collation_keywords_append_to :: proc(
	self: ^Collation_Keywords,
	base: string,
	allocator := context.allocator,
) -> string {
	if self.collation == nil && self.case_first == nil && self.numeric == nil {
		return strings.clone(base, allocator)
	}
	tag := strings.builder_make(allocator)
	strings.write_string(&tag, base)
	strings.write_string(&tag, "-u")
	if collation, ok := self.collation.?; ok {
		strings.write_string(&tag, "-co-")
		strings.write_string(&tag, collation)
	}
	if case_first, ok := self.case_first.?; ok {
		strings.write_string(&tag, "-kf-")
		strings.write_string(&tag, case_first_as_str(case_first))
	}
	if numeric, ok := self.numeric.?; ok {
		strings.write_string(&tag, "-kn" if numeric else "-kn-false")
	}
	return strings.to_string(tag)
}

// Returns memory from `allocator`; free with `collation_keywords_destroy`.
@(private)
collation_keywords_clone :: proc(self: ^Collation_Keywords, allocator := context.allocator) -> Collation_Keywords {
	clone := Collation_Keywords {
		case_first = self.case_first,
		numeric    = self.numeric,
		allocator  = allocator,
	}
	if collation, ok := self.collation.?; ok {
		clone.collation = strings.clone(collation, allocator)
	}
	return clone
}

// Compares the keywords, not the allocator.
@(private)
collation_keywords_equal :: proc(a, b: ^Collation_Keywords) -> bool {
	return a.collation == b.collation && a.case_first == b.case_first && a.numeric == b.numeric
}

@(private)
collation_keywords_hash :: proc(self: ^Collation_Keywords, h: ^support.Hasher) {
	// Whether each keyword is there, then its value.
	collation, has_collation := self.collation.?
	support.hasher_write_u64(h, u64(has_collation))
	if has_collation {
		support.hasher_write_string(h, collation)
	}
	case_first, has_case_first := self.case_first.?
	support.hasher_write_u64(h, u64(has_case_first))
	if has_case_first {
		support.hasher_write_u64(h, u64(case_first))
	}
	numeric, has_numeric := self.numeric.?
	support.hasher_write_u64(h, u64(has_numeric))
	if has_numeric {
		support.hasher_write_u8(h, u8(numeric))
	}
}

@(private)
collation_keywords_destroy :: proc(self: ^Collation_Keywords) {
	if collation, ok := self.collation.?; ok {
		delete(collation, self.allocator)
	}
	self^ = {}
}
