package mln_style

import "core:strings"
import "mln:support"

// Compares strings in a locale's order, with the sensitivity to case and
// diacritics the expression asks for.
//
// `locale_collator_clone` shares the platform collator; free each copy with
// `locale_collator_destroy`. Crosses threads.
Locale_Collator :: struct {
	collator:            ^Platform_Collator, // Strong.
	case_sensitive:      bool,
	diacritic_sensitive: bool,
}

// A collator for a BCP 47 language tag, or for the platform's default
// locale when the tag is absent, malformed or its language unsupported.
// The tag's `co` (collation type), `kf` (case first) and `kn` (numeric)
// Unicode extensions apply where the platform supports them.
//
// Errors: when the platform has no collation for the locale. The error text
// lives in temp memory. Returns memory from `allocator`; free with
// `locale_collator_destroy`.
@(private)
locale_collator_make :: proc(
	case_sensitive, diacritic_sensitive: bool,
	locale: Maybe(string),
	allocator := context.allocator,
) -> (
	collator: Locale_Collator,
	err: Maybe(string),
) {
	sensitivity := Sensitivity {
		case_      = case_sensitive,
		diacritics = diacritic_sensitive,
	}
	inner := platform_collator_make(locale.? or_else "", sensitivity, allocator) or_return
	shared := support.arc_create(inner, platform_collator_destroy, allocator)
	return Locale_Collator {
			collator = shared,
			case_sensitive = case_sensitive,
			diacritic_sensitive = diacritic_sensitive,
		},
		nil
}

// Whether both have the same resolved locale and sensitivity.
locale_collator_equal :: proc(a, b: ^Locale_Collator) -> bool {
	return(
		a.collator.resolved_locale == b.collator.resolved_locale &&
		a.case_sensitive == b.case_sensitive &&
		a.diacritic_sensitive == b.diacritic_sensitive \
	)
}

// Writes `Collator { resolved_locale: "..", case_sensitive: ..,
// diacritic_sensitive: .., .. }`.
locale_collator_debug_format :: proc(b: ^strings.Builder, self: ^Locale_Collator) {
	strings.write_string(b, "Collator { resolved_locale: ")
	support.write_rust_debug_str(b, self.collator.resolved_locale)
	strings.write_string(b, ", case_sensitive: ")
	strings.write_string(b, "true" if self.case_sensitive else "false")
	strings.write_string(b, ", diacritic_sensitive: ")
	strings.write_string(b, "true" if self.diacritic_sensitive else "false")
	strings.write_string(b, ", .. }")
}

// A copy, with its own reference to the platform collator.
locale_collator_clone :: proc(self: ^Locale_Collator) -> Locale_Collator {
	return Locale_Collator {
		collator = support.arc_clone(self.collator),
		case_sensitive = self.case_sensitive,
		diacritic_sensitive = self.diacritic_sensitive,
	}
}

locale_collator_destroy :: proc(self: ^Locale_Collator) {
	support.arc_release(self.collator)
	self^ = {}
}
