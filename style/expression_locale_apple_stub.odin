#+build !darwin
package mln_style

import "core:slice"
import "mln:support"

// There are no locale services off Apple platforms, so making a collator and
// formatting a number fail.

// Whether this system's locale data makes collators and formats numbers.
HAS_LOCALE_SERVICES :: false

// The error the stub returns.
@(private = "file")
UNSUPPORTED :: "locale services are unsupported on this platform"

// A collator that is never made: `apple_collator_make` fails.
@(private)
Apple_Collator :: struct {
	using arc:       support.Arc,
	resolved_locale: string, // Owned by `arc.allocator`.
}

// Fails: the platform has no locale services.
@(private)
apple_collator_make :: proc(
	tag: string,
	sensitivity: Sensitivity,
	allocator := context.allocator,
) -> (
	collator: Apple_Collator,
	err: Maybe(string),
) {
	return {}, UNSUPPORTED
}

// Every string is equal: no collator is ever made.
@(private)
apple_collator_compare :: proc(self: ^Apple_Collator, lhs, rhs: string) -> slice.Ordering {
	return .Equal
}

@(private)
apple_collator_destroy :: proc(self: ^Apple_Collator) {
	delete(self.resolved_locale, self.allocator)
}

// Fails: the platform has no locale services.
@(private)
apple_format_number :: proc(
	number: f64,
	tag: string,
	style: Locale_Style,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	return "", UNSUPPORTED
}
