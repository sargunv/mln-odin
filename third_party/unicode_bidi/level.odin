package mln_third_party_unicode_bidi

import "base:intrinsics"

// Embedding Level
//
// Embedding Levels are numbers between 0 and 126 (inclusive), where even values denote a
// left-to-right (LTR) direction and odd values a right-to-left (RTL) direction.
//
// This type maintains a *valid* status for level numbers, meaning that creating a new level, or
// mutating an existing level, with the value smaller than `0` (before conversion to `u8`) or
// larger than 125 results in an `Error`.
//
// Levels compare and order by their numbers.
//
// <http://www.unicode.org/reports/tr9/#BD2>
Level :: distinct u8

@(private)
LTR_LEVEL :: Level(0)
@(private)
RTL_LEVEL :: Level(1)

@(private = "file")
MAX_DEPTH :: u8(125)
// During explicit level resolution, embedding level can go as high as `max_depth`.
@(private)
MAX_EXPLICIT_DEPTH :: MAX_DEPTH
// During implicit level resolution, embedding level can go as high as `max_depth + 1`.
@(private)
MAX_IMPLICIT_DEPTH :: MAX_DEPTH + 1

// Errors that can occur on Level creation or mutation. `.None` is success.
@(private)
Error :: enum u8 {
	None,
	// Out-of-range (invalid) embedding level number.
	Out_Of_Range_Number,
}

// == Inquiries ==

// Create new level, fail if number is larger than `max_depth + 1`.
@(private)
level_make :: proc(number: u8) -> (level: Level, err: Error) {
	if number <= MAX_IMPLICIT_DEPTH {
		return Level(number), .None
	}
	return {}, .Out_Of_Range_Number
}

// Create new level, fail if number is larger than `max_depth`.
@(private)
level_make_explicit :: proc(number: u8) -> (level: Level, err: Error) {
	if number <= MAX_EXPLICIT_DEPTH {
		return Level(number), .None
	}
	return {}, .Out_Of_Range_Number
}

// == Inquiries ==

// If this level is left-to-right.
@(private)
level_is_ltr :: proc(self: Level) -> bool {
	return u8(self) % 2 == 0
}

// If this level is right-to-left.
level_is_rtl :: proc(self: Level) -> bool {
	return u8(self) % 2 == 1
}

// == Mutators ==

// Raise level by `amount`, fail if number is larger than `max_depth + 1`.
@(private)
level_raise :: proc(self: ^Level, amount: u8) -> Error {
	number, overflow := intrinsics.overflow_add(u8(self^), amount)
	if overflow || number > MAX_IMPLICIT_DEPTH {
		return .Out_Of_Range_Number
	}
	self^ = Level(number)
	return .None
}

// Raise level by `amount`, fail if number is larger than `max_depth`.
@(private)
level_raise_explicit :: proc(self: ^Level, amount: u8) -> Error {
	number, overflow := intrinsics.overflow_add(u8(self^), amount)
	if overflow || number > MAX_EXPLICIT_DEPTH {
		return .Out_Of_Range_Number
	}
	self^ = Level(number)
	return .None
}

// Lower level by `amount`, fail if number goes below zero.
@(private)
level_lower :: proc(self: ^Level, amount: u8) -> Error {
	number, overflow := intrinsics.overflow_sub(u8(self^), amount)
	if overflow {
		return .Out_Of_Range_Number
	}
	self^ = Level(number)
	return .None
}

// == Helpers ==

// The next LTR (even) level greater than this, or fail if number is larger than `max_depth`.
@(private)
level_explicit_next_ltr :: proc(self: Level) -> (level: Level, err: Error) {
	return level_make_explicit((u8(self) + 2) & ~u8(1))
}

// The next RTL (odd) level greater than this, or fail if number is larger than `max_depth`.
@(private)
level_explicit_next_rtl :: proc(self: Level) -> (level: Level, err: Error) {
	return level_make_explicit((u8(self) + 1) | 1)
}

// The lowest RTL (odd) level greater than or equal to this, or fail if number is larger than
// `max_depth + 1`.
@(private)
level_lowest_ge_rtl :: proc(self: Level) -> (level: Level, err: Error) {
	return level_make(u8(self) | 1)
}

// Generate a character type based on a level (as specified in steps X10 and N2).
@(private)
level_bidi_class :: proc(self: Level) -> Bidi_Class {
	return .R if level_is_rtl(self) else .L
}
