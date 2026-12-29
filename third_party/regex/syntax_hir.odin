package mln_third_party_regex

// The high-level intermediate representation (HIR) of regular expressions.
//
// An `Hir` is built by translation from an `Ast` (syntax_hir_translate.odin) or
// with the smart constructors here, `hir_literal`, `hir_concat` and so on,
// which simplify and "optimize" as they build, and which the translation uses
// too.
//
// Most regex engines construct an HIR directly from the concrete syntax. This
// package first parses the concrete syntax into an `Ast`, for better error
// reporting and to have a structured representation that faithfully represents
// the concrete syntax. An `Hir` value can be converted back to an equivalent
// pattern, but it is unlikely to look like the original due to its simplified
// structure.
//
// An `Hir` tree is built from one allocator, which its constructors and
// `hir_destroy` take. The smart constructors take ownership of the values they
// are given, which must come from that allocator. `hir_destroy` frees a tree of
// any depth in constant stack space.
//
// Lengths that overflow saturate at `max(int)`, which no regex that compiles
// comes near.

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "mln:support"

// An error that can occur while translating an `Ast` to a `Hir`.
//
// nil is no error. The data lives in temp memory; keepers clone.
@(private)
Hir_Error :: distinct ^Hir_Error_Data

// The data of a `Hir_Error`.
@(private)
Hir_Error_Data :: struct {
	// The kind of error.
	kind:    Hir_Error_Kind,
	// The original pattern that the translator's Ast was parsed from. Every
	// span in an error is a valid range into this string.
	pattern: string, // Borrowed: valid until the error's temp memory is freed.
	// The span of this error, derived from the Ast given to the translator.
	span:    Ast_Span,
}

// The type of an error that occurred while building an `Hir`.
//
// derive(Debug)
@(private)
Hir_Error_Kind :: enum u8 {
	// This error occurs when a Unicode feature is used when Unicode
	// support is disabled. For example `(?-u:\pL)` would trigger this error.
	Unicode_Not_Allowed,
	// This error occurs when translating a pattern that could match a byte
	// sequence that isn't UTF-8 and `utf8` was enabled.
	Invalid_Utf8,
	// This error occurs when one uses a non-ASCII byte for a line terminator,
	// but where Unicode mode is enabled and UTF-8 mode is disabled.
	Invalid_Line_Terminator,
	// This occurs when an unrecognized Unicode property name could not
	// be found.
	Unicode_Property_Not_Found,
	// This occurs when an unrecognized Unicode property value could not
	// be found.
	Unicode_Property_Value_Not_Found,
	// This occurs when a Unicode-aware Perl character class (`\w`, `\s` or
	// `\d`) could not be found.
	Unicode_Perl_Class_Not_Found,
	// This occurs when the Unicode simple case mapping tables are not
	// available, and the regular expression required Unicode aware case
	// insensitivity.
	Unicode_Case_Unavailable,
}

// Writes the message that a user sees.
@(private)
hir_error_kind_format :: proc(b: ^strings.Builder, self: Hir_Error_Kind) {
	strings.write_string(b, hir_error_kind_messages[self])
}

@(private = "file", rodata)
hir_error_kind_messages := [Hir_Error_Kind]string {
	.Unicode_Not_Allowed              = "Unicode not allowed here",
	.Invalid_Utf8                     = "pattern can match invalid UTF-8",
	.Invalid_Line_Terminator          = "invalid line terminator, must be ASCII",
	.Unicode_Property_Not_Found       = "Unicode property not found",
	.Unicode_Property_Value_Not_Found = "Unicode property value not found",
	.Unicode_Perl_Class_Not_Found     = "Unicode-aware Perl class not found (make sure the unicode-perl feature is enabled)",
	.Unicode_Case_Unavailable         = "Unicode-aware case insensitivity matching is not available (make sure the unicode-case feature is enabled)",
}

// A high-level intermediate representation (HIR) for a regular expression.
//
// An HIR value is a combination of a `Hir_Kind` and a set of `Properties`.
// An `Hir_Kind` indicates what kind of regular expression it is (a literal,
// a repetition, a look-around assertion, etc.), where as a `Properties`
// describes various facts about the regular expression. For example, whether
// it matches UTF-8 or if it matches the empty string.
//
// The HIR of a regular expression represents an intermediate step between
// its abstract syntax (a structured description of the concrete syntax) and
// an actual regex matcher. The purpose of HIR is to make regular expressions
// easier to analyze. In particular, the AST is much more complex than the
// HIR. For example, while an AST supports arbitrarily nested character
// classes, the HIR will flatten all nested classes into a single set. The HIR
// will also "compile away" every flag present in the concrete syntax. For
// example, users of HIR expressions never need to worry about case folding;
// it is handled automatically by the translator (e.g., by translating
// `(?i:A)` to `[aA]`).
//
// The specific type of an HIR expression is its `kind`. This extra level of
// indirection exists for two reasons:
//
// 1. Construction of an HIR expression *must* use the smart constructors
// instead of building the `Hir_Kind` values directly. This permits
// construction to enforce invariants like "concatenations always consist of
// two or more sub-expressions."
// 2. Every HIR expression contains attributes that are defined inductively,
// and can be computed cheaply during the construction process. For example,
// one such attribute is whether the expression must match at the beginning of
// the haystack.
//
// In particular, if you have an `Hir_Kind` value, then there is intentionally
// no way to build an `Hir` value from it. You instead need to do case
// analysis on the `Hir_Kind` value and build the `Hir` value using its smart
// constructors.
//
// # UTF-8
//
// If the HIR was produced by a translator with `utf8` enabled, then the HIR
// is guaranteed to match UTF-8 exclusively for all non-empty matches.
//
// For empty matches, those can occur at any position. It is the
// responsibility of the regex engine to determine whether empty matches are
// permitted between the code units of a single codepoint.
//
// # Stack space
//
// `hir_destroy` uses constant stack space and heap space proportional to the
// size of the HIR. `hir_equal` and `hir_clone` recurse.
@(private)
Hir :: struct {
	// The underlying HIR kind.
	kind:  Hir_Kind,
	// Analysis info about this HIR, computed during construction.
	props: Properties,
}

// Returns an empty HIR expression.
//
// An empty HIR expression always matches, including the empty string.
//
// Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_empty :: proc(allocator := context.allocator) -> Hir {
	return {kind = Hir_Kind_Empty{}, props = properties_empty(allocator)}
}

// Returns an HIR expression that can never match anything. That is,
// the size of the set of strings in the language described by the HIR
// returned is `0`.
//
// This is distinct from `hir_empty` in that the empty string matches
// the HIR returned by `hir_empty`. That is, the set of strings in the
// language describe described by `hir_empty` is non-empty.
//
// Note that currently, the HIR returned uses an empty character class to
// indicate that nothing can match. An equivalent expression that cannot
// match is an empty alternation, but all such "fail" expressions are
// normalized (via smart constructors) to empty character classes. This is
// because empty character classes can be spelled in the concrete syntax
// of a regex (e.g., `\P{any}` or `(?-u:[^\x00-\xFF])` or `[a&&b]`), but
// empty alternations cannot.
//
// Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_fail :: proc(allocator := context.allocator) -> Hir {
	class := Class(class_bytes_empty(allocator))
	props := properties_class(&class, allocator)
	// We can't just call hir_class here because it defers to hir_fail
	// in order to canonicalize the Hir value used to represent "cannot
	// match."
	return {kind = class, props = props}
}

// Creates a literal HIR expression.
//
// Takes ownership of `lit`, which must come from `allocator`.
//
// Note that there is no mechanism for storing a `rune` or a string in an HIR.
// Everything is "just bytes." Whether a `Hir_Literal` (or any HIR node) matches
// valid UTF-8 exclusively is `props.utf8`.
//
// Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_literal :: proc(lit: []u8, allocator := context.allocator) -> Hir {
	if len(lit) == 0 {
		delete(lit, allocator)
		return hir_empty(allocator)
	}
	return {kind = Hir_Literal(lit), props = properties_literal(lit, allocator)}
}

// Creates a class HIR expression. The class may either be defined over
// ranges of Unicode codepoints or ranges of raw byte values.
//
// Note that an empty class is permitted. An empty class is equivalent to
// `hir_fail()`.
//
// Takes ownership of `class`. Returns memory from `allocator`; free with
// `hir_destroy`.
@(private)
hir_class :: proc(class: Class, allocator := context.allocator) -> Hir {
	class := class
	if class_is_empty(&class) {
		class_destroy(&class)
		return hir_fail(allocator)
	}
	if bytes, ok := class_literal(&class, allocator); ok {
		class_destroy(&class)
		return hir_literal(bytes, allocator)
	}
	props := properties_class(&class, allocator)
	return {kind = class, props = props}
}

// Creates a look-around assertion HIR expression.
//
// Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_look :: proc(look: Look, allocator := context.allocator) -> Hir {
	return {kind = look, props = properties_look(look, allocator)}
}

// Creates a repetition HIR expression.
//
// Takes ownership of `rep` (its `sub` must come from `allocator`). Returns
// memory from `allocator`; free with `hir_destroy`.
@(private)
hir_repetition :: proc(rep: Hir_Repetition, allocator := context.allocator) -> Hir {
	rep := rep
	// If the sub-expression of a repetition can only match the empty
	// string, then we force its maximum to be at most 1.
	if max_len, ok := rep.sub.props.maximum_len.?; ok && max_len == 0 {
		rep.min = min(rep.min, 1)
		rep.max = min(rep.max.? or_else 1, 1)
	}
	// The regex 'a{0}' is always equivalent to the empty regex. This is
	// true even when 'a' is an expression that never matches anything
	// (like '\P{any}').
	//
	// Additionally, the regex 'a{1}' is always equivalent to 'a'.
	if rep.min == 0 && rep.max == u32(0) {
		hir_repetition_destroy(&rep, allocator)
		return hir_empty(allocator)
	}
	if rep.min == 1 && rep.max == u32(1) {
		sub := rep.sub^
		free(rep.sub, allocator)
		return sub
	}
	props := properties_repetition(&rep, allocator)
	return {kind = rep, props = props}
}

// Creates a capture HIR expression.
//
// Note that there is no explicit HIR value for a non-capturing group.
// Since a non-capturing group only exists to override precedence in the
// concrete syntax and since an HIR already does its own grouping based on
// what is parsed, there is no need to explicitly represent non-capturing
// groups in the HIR.
//
// Takes ownership of `capture` (its `name` and `sub` must come from
// `allocator`). Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_capture :: proc(capture: Capture, allocator := context.allocator) -> Hir {
	capture := capture
	props := properties_capture(&capture, allocator)
	return {kind = capture, props = props}
}

// Returns the concatenation of the given expressions.
//
// This attempts to flatten and simplify the concatenation as appropriate.
//
// Takes ownership of `subs` and its elements, which must come from
// `allocator`. Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_concat :: proc(subs: [dynamic]Hir, allocator := context.allocator) -> Hir {
	// We rebuild the concatenation by simplifying it. Would be nice to do
	// it in place, but that seems a little tricky?
	flat := make([dynamic]Hir, allocator)
	// This gobbles up any adjacent literals in a concatenation and smushes
	// them together. Basically, when we see a literal, we add its bytes
	// to 'prior_lit', and whenever we see anything else, we first take
	// any bytes in 'prior_lit' and add it to 'flat'. A literal is never
	// empty, so an empty 'prior_lit' means that there is none.
	prior_lit: [dynamic]u8
	for &sub in subs {
		switch &k in sub.kind {
		case Hir_Literal:
			prior_lit_append(&prior_lit, k, allocator)
			hir_destroy_shallow(&sub, allocator)
		// We also flatten concats that are direct children of another
		// concat. We only need to do this one level deep since
		// hir_concat is the only way to build concatenations, and so
		// flattening happens inductively.
		case Hir_Kind_Concat:
			for &sub2 in k {
				if lit, ok := sub2.kind.(Hir_Literal); ok {
					prior_lit_append(&prior_lit, lit, allocator)
					hir_destroy_shallow(&sub2, allocator)
				} else {
					prior_lit_flush(&prior_lit, &flat, allocator)
					append(&flat, sub2)
				}
			}
			hir_destroy_shallow(&sub, allocator)
		// We can just skip empty HIRs.
		case Hir_Kind_Empty:
			hir_destroy_shallow(&sub, allocator)
		case Class, Look, Hir_Repetition, Capture, Hir_Kind_Alternation:
			prior_lit_flush(&prior_lit, &flat, allocator)
			append(&flat, sub)
		}
	}
	delete(subs)
	prior_lit_flush(&prior_lit, &flat, allocator)
	if len(flat) == 0 {
		delete(flat)
		return hir_empty(allocator)
	}
	if len(flat) == 1 {
		hir := pop(&flat)
		delete(flat)
		return hir
	}
	return {kind = Hir_Kind_Concat(flat), props = properties_concat(flat[:], allocator)}
}

// Adds the bytes of `lit` to those that `hir_concat` has gathered.
@(private = "file")
prior_lit_append :: proc(prior_lit: ^[dynamic]u8, lit: Hir_Literal, allocator: runtime.Allocator) {
	if len(prior_lit) == 0 {
		prior_lit^ = make([dynamic]u8, 0, len(lit), allocator)
	}
	append(prior_lit, ..([]u8)(lit))
}

// Moves the bytes that `hir_concat` has gathered, if any, to the end of `out`
// as a literal.
@(private = "file")
prior_lit_flush :: proc(prior_lit: ^[dynamic]u8, out: ^[dynamic]Hir, allocator: runtime.Allocator) {
	if len(prior_lit) == 0 {
		return
	}
	shrink(prior_lit)
	append(out, hir_literal(prior_lit[:], allocator))
	prior_lit^ = nil
}

// Returns the alternation of the given expressions.
//
// This flattens and simplifies the alternation as appropriate. This may
// include factoring out common prefixes or even rewriting the alternation
// as a character class.
//
// Note that an empty alternation is equivalent to `hir_fail()`. (It
// is not possible for one to write an empty alternation, or even an
// alternation with a single sub-expression, in the concrete syntax of a
// regex.)
//
// Note that these sorts of simplifications are not guaranteed.
//
// Takes ownership of `subs` and its elements, which must come from
// `allocator`. Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_alternation :: proc(subs: [dynamic]Hir, allocator := context.allocator) -> Hir {
	// We rebuild the alternation by simplifying it. We proceed similarly
	// as the concatenation case. But in this case, there's no literal
	// simplification happening. We're just flattening alternations.
	flat := make([dynamic]Hir, 0, len(subs), allocator)
	for &sub in subs {
		if alternation, ok := sub.kind.(Hir_Kind_Alternation); ok {
			append(&flat, ..alternation[:])
			hir_destroy_shallow(&sub, allocator)
		} else {
			append(&flat, sub)
		}
	}
	delete(subs)
	if len(flat) == 0 {
		delete(flat)
		return hir_fail(allocator)
	}
	if len(flat) == 1 {
		hir := pop(&flat)
		delete(flat)
		return hir
	}
	// Now that it's completely flattened, look for the special case of
	// 'char1|char2|...|charN' and collapse that into a class. Note that
	// we look for 'char' first and then bytes. The issue here is that if
	// we find both non-ASCII codepoints and non-ASCII singleton bytes,
	// then it isn't actually possible to smush them into a single class.
	// (Because classes are either "all codepoints" or "all bytes." You
	// can have a class that both matches non-ASCII but valid UTF-8 and
	// invalid UTF-8.) So we look for all chars and then all bytes, and
	// don't handle anything else.
	if singletons, ok := singleton_chars(flat[:], allocator); ok {
		ranges := make([]Class_Unicode_Range, len(singletons), allocator)
		for ch, i in singletons {
			ranges[i] = {ch, ch}
		}
		delete(singletons, allocator)
		cls := hir_class_unicode_make(ranges, allocator)
		delete(ranges, allocator)
		hirs_destroy(&flat, allocator)
		return hir_class(cls, allocator)
	}
	if singletons, ok := singleton_bytes(flat[:], allocator); ok {
		ranges := make([]Class_Bytes_Range, len(singletons), allocator)
		for b, i in singletons {
			ranges[i] = {b, b}
		}
		delete(singletons, allocator)
		cls := class_bytes_make(ranges, allocator)
		delete(ranges, allocator)
		hirs_destroy(&flat, allocator)
		return hir_class(cls, allocator)
	}
	// Similar to singleton chars, we can also look for alternations of
	// classes. Those can be smushed into a single class.
	if cls, ok := class_chars(flat[:], allocator); ok {
		hirs_destroy(&flat, allocator)
		return hir_class(cls, allocator)
	}
	if cls, ok := class_bytes(flat[:], allocator); ok {
		hirs_destroy(&flat, allocator)
		return hir_class(cls, allocator)
	}
	// Factor out a common prefix if we can, which might potentially
	// simplify the expression and unlock other optimizations downstream.
	// It also might generally make NFA matching and DFA construction
	// faster by reducing the scope of branching in the regex.
	hir, unchanged, lifted := lift_common_prefix(flat, allocator)
	if lifted {
		return hir
	}
	return {kind = Hir_Kind_Alternation(unchanged), props = properties_alternation(unchanged[:], allocator)}
}

// Returns an HIR expression for `.`.
//
// * `Dot_Any_Char` maps to `(?su-R:.)`.
// * `Dot_Any_Byte` maps to `(?s-Ru:.)`.
// * `Dot_Any_Char_Except_LF` maps to `(?u-Rs:.)`.
// * `Dot_Any_Char_Except_CRLF` maps to `(?Ru-s:.)`.
// * `Dot_Any_Byte_Except_LF` maps to `(?-Rsu:.)`.
// * `Dot_Any_Byte_Except_CRLF` maps to `(?R-su:.)`.
//
// Note that this is a convenience routine for constructing the correct
// character class based on the value of `Dot`. There is no explicit "dot"
// HIR value. It is just an abbreviation for a common character class.
//
// Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_dot :: proc(dot: Dot, allocator := context.allocator) -> Hir {
	switch d in dot {
	case Dot_Any_Char:
		return hir_class(hir_class_unicode_make({{0x00, 0x10FFFF}}, allocator), allocator)
	case Dot_Any_Byte:
		return hir_class(class_bytes_make({{0x00, 0xFF}}, allocator), allocator)
	case rune:
		cls := hir_class_unicode_make({{d, d}}, allocator)
		hir_class_unicode_negate(&cls)
		return hir_class(cls, allocator)
	case Dot_Any_Char_Except_LF:
		return hir_class(hir_class_unicode_make({{0x00, 0x09}, {0x0B, 0x10FFFF}}, allocator), allocator)
	case Dot_Any_Char_Except_CRLF:
		return hir_class(hir_class_unicode_make({{0x00, 0x09}, {0x0B, 0x0C}, {0x0E, 0x10FFFF}}, allocator), allocator)
	case u8:
		cls := class_bytes_make({{d, d}}, allocator)
		class_bytes_negate(&cls)
		return hir_class(cls, allocator)
	case Dot_Any_Byte_Except_LF:
		return hir_class(class_bytes_make({{0x00, 0x09}, {0x0B, 0xFF}}, allocator), allocator)
	case Dot_Any_Byte_Except_CRLF:
		return hir_class(class_bytes_make({{0x00, 0x09}, {0x0B, 0x0C}, {0x0E, 0xFF}}, allocator), allocator)
	}
	return {}
}

// The underlying kind of an arbitrary `Hir` expression.
//
// An `Hir_Kind` is principally useful for doing case analysis on the type
// of a regular expression. If you're looking to build new `Hir` values,
// then you _must_ use the smart constructors defined on `Hir`, like
// `hir_repetition`, to build new `Hir` values. The API intentionally does
// not expose any way of building an `Hir` directly from an `Hir_Kind`.
@(private)
Hir_Kind :: union #no_nil {
	// The empty regular expression, which matches everything, including the
	// empty string.
	Hir_Kind_Empty,
	// A literal string that matches exactly these bytes.
	Hir_Literal,
	// A single character class that matches any of the characters in the
	// class. A class can either consist of Unicode scalar values as
	// characters, or it can use bytes.
	//
	// A class may be empty. In which case, it matches nothing.
	Class,
	// A look-around assertion. A look-around match always has zero length.
	Look,
	// A repetition operation applied to a sub-expression.
	Hir_Repetition,
	// A capturing group, which contains a sub-expression.
	Capture,
	// A concatenation of expressions.
	//
	// A concatenation matches only if each of its sub-expressions match one
	// after the other.
	//
	// Concatenations are guaranteed by `Hir`'s smart constructors to always
	// have at least two sub-expressions.
	Hir_Kind_Concat,
	// An alternation of expressions.
	//
	// An alternation matches only if at least one of its sub-expressions
	// match. If multiple sub-expressions match, then the leftmost is
	// preferred.
	//
	// Alternations are guaranteed by `Hir`'s smart constructors to always
	// have at least two sub-expressions.
	Hir_Kind_Alternation,
}

@(private)
Hir_Kind_Empty :: struct {}

@(private)
Hir_Kind_Concat :: distinct [dynamic]Hir // Owned, the elements too.

@(private)
Hir_Kind_Alternation :: distinct [dynamic]Hir // Owned, the elements too.

// Returns a slice of this kind's sub-expressions, if any.
@(private)
hir_kind_subs :: proc(self: ^Hir_Kind) -> []Hir {
	switch &k in self {
	case Hir_Kind_Empty, Hir_Literal, Class, Look:
		return nil
	case Hir_Repetition:
		return slice.from_ptr(k.sub, 1)
	case Capture:
		return slice.from_ptr(k.sub, 1)
	case Hir_Kind_Concat:
		return k[:]
	case Hir_Kind_Alternation:
		return k[:]
	}
	return nil
}

// The high-level intermediate representation of a literal.
//
// A literal corresponds to `0` or more bytes that should be matched
// literally. The smart constructors defined on `Hir` will automatically
// concatenate adjacent literals into one literal, and will even automatically
// replace empty literals with `hir_empty()`.
@(private)
Hir_Literal :: distinct []u8 // Owned.

// The high-level intermediate representation of a character class.
//
// A character class corresponds to a set of characters. A character is either
// defined by a Unicode scalar value or a byte.
//
// A character class, regardless of its character type, is represented by a
// sequence of non-overlapping non-adjacent ranges of characters.
//
// There are no guarantees about which class variant is used. Generally
// speaking, the Unicode variant is used whenever a class needs to contain
// non-ASCII Unicode scalar values. But the Unicode variant can be used even
// when Unicode mode is disabled. For example, at the time of writing, the
// regex `(?-u:a|\xc2\xa0)` will compile down to HIR for the Unicode class
// `[a\u00A0]` due to optimizations.
//
// Note that `Bytes` variant may be produced even when it exclusively matches
// valid UTF-8. This is because a `Bytes` variant represents an intention by
// the author of the regular expression to disable Unicode mode, which in turn
// impacts the semantics of case insensitive matching. For example, `(?i)k`
// and `(?i-u)k` will not match the same set of strings.
@(private)
Class :: union #no_nil {
	// A set of characters represented by Unicode scalar values.
	Hir_Class_Unicode,
	// A set of characters represented by arbitrary bytes (one byte per
	// character).
	Class_Bytes,
}

// Frees the class's ranges.
@(private)
class_destroy :: proc(self: ^Class) {
	switch &x in self {
	case Hir_Class_Unicode:
		hir_class_unicode_destroy(&x)
	case Class_Bytes:
		class_bytes_destroy(&x)
	}
	self^ = {}
}

// Returns memory from `allocator`; free with `class_destroy`.
@(private)
class_clone :: proc(self: ^Class, allocator := context.allocator) -> Class {
	switch &x in self {
	case Hir_Class_Unicode:
		return hir_class_unicode_clone(&x, allocator)
	case Class_Bytes:
		return class_bytes_clone(&x, allocator)
	}
	return {}
}

@(private)
class_equal :: proc(self, other: ^Class) -> bool {
	switch &x in self {
	case Hir_Class_Unicode:
		y, ok := &other.(Hir_Class_Unicode)
		return ok && hir_class_unicode_equal(&x, y)
	case Class_Bytes:
		y, ok := &other.(Class_Bytes)
		return ok && class_bytes_equal(&x, y)
	}
	return false
}

// Returns true if and only if this character class will only ever match
// valid UTF-8.
//
// A character class can match invalid UTF-8 only when the following
// conditions are met:
//
// 1. The translator was configured to permit generating an expression
//    that can match invalid UTF-8. (By default, this is disabled.)
// 2. Unicode mode (via the `u` flag) was disabled either in the concrete
//    syntax or in the parser builder. By default, Unicode mode is
//    enabled.
@(private)
class_is_utf8 :: proc(self: ^Class) -> bool {
	switch &x in self {
	case Hir_Class_Unicode:
		return true
	case Class_Bytes:
		return class_bytes_is_ascii(&x)
	}
	return false
}

// Returns the length, in bytes, of the smallest string matched by this
// character class.
//
// For non-empty byte oriented classes, this always returns `1`. For
// non-empty Unicode oriented classes, this can return `1`, `2`, `3` or
// `4`. For empty classes, `nil` is returned. It is impossible for `0` to
// be returned.
@(private)
class_minimum_len :: proc(self: ^Class) -> Maybe(int) {
	switch &x in self {
	case Hir_Class_Unicode:
		return hir_class_unicode_minimum_len(&x)
	case Class_Bytes:
		return class_bytes_minimum_len(&x)
	}
	return nil
}

// Returns the length, in bytes, of the longest string matched by this
// character class.
//
// For non-empty byte oriented classes, this always returns `1`. For
// non-empty Unicode oriented classes, this can return `1`, `2`, `3` or
// `4`. For empty classes, `nil` is returned. It is impossible for `0` to
// be returned.
@(private)
class_maximum_len :: proc(self: ^Class) -> Maybe(int) {
	switch &x in self {
	case Hir_Class_Unicode:
		return hir_class_unicode_maximum_len(&x)
	case Class_Bytes:
		return class_bytes_maximum_len(&x)
	}
	return nil
}

// Returns true if and only if this character class is empty. That is,
// it has no elements.
//
// An empty character can never match anything, including an empty string.
@(private)
class_is_empty :: proc(self: ^Class) -> bool {
	switch &x in self {
	case Hir_Class_Unicode:
		return len(hir_class_unicode_ranges(&x)) == 0
	case Class_Bytes:
		return len(class_bytes_ranges(&x)) == 0
	}
	return true
}

// If this class consists of exactly one element (whether a codepoint or a
// byte), then return it as a literal byte string.
//
// `ok` is false if this class is empty or contains more than one element.
//
// Returns memory from `allocator`.
@(private)
class_literal :: proc(self: ^Class, allocator := context.allocator) -> (literal: []u8, ok: bool) {
	switch &x in self {
	case Hir_Class_Unicode:
		return hir_class_unicode_literal(&x, allocator)
	case Class_Bytes:
		return class_bytes_literal(&x, allocator)
	}
	return
}

// A set of characters represented by Unicode scalar values.
@(private)
Hir_Class_Unicode :: struct {
	set: Interval_Set(Class_Unicode_Range),
}

// Create a new class from a sequence of ranges.
//
// The given ranges do not need to be in any specific order, and ranges
// may overlap. Ranges will automatically be sorted into a canonical
// non-overlapping order.
//
// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
hir_class_unicode_make :: proc(ranges: []Class_Unicode_Range, allocator := context.allocator) -> Hir_Class_Unicode {
	return {set = interval_set_make(Class_Unicode_Range, ranges, allocator)}
}

// Create a new class with no ranges.
//
// An empty class matches nothing. That is, it is equivalent to
// `hir_fail`.
@(private)
hir_class_unicode_empty :: proc(allocator := context.allocator) -> Hir_Class_Unicode {
	return hir_class_unicode_make(nil, allocator)
}

// Frees the class.
@(private)
hir_class_unicode_destroy :: proc(self: ^Hir_Class_Unicode) {
	interval_set_destroy(&self.set)
}

// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
hir_class_unicode_clone :: proc(self: ^Hir_Class_Unicode, allocator := context.allocator) -> Hir_Class_Unicode {
	return {set = interval_set_clone(&self.set, allocator)}
}

@(private)
hir_class_unicode_equal :: proc(self, other: ^Hir_Class_Unicode) -> bool {
	return interval_set_equal(&self.set, &other.set)
}

// Add a new range to this set.
@(private)
hir_class_unicode_push :: proc(self: ^Hir_Class_Unicode, range: Class_Unicode_Range) {
	interval_set_push(&self.set, range)
}

// The ranges in this class, in ascending order.
@(private)
hir_class_unicode_iter :: proc(self: ^Hir_Class_Unicode) -> []Class_Unicode_Range {
	return self.set.ranges[:]
}

// The ranges in this class, in ascending order.
@(private)
hir_class_unicode_ranges :: proc(self: ^Hir_Class_Unicode) -> []Class_Unicode_Range {
	return self.set.ranges[:]
}

// Expand this character class such that it contains all case folded characters,
// according to Unicode's "simple" mapping. For example, if this class consists
// of the range `a-z`, then applying case folding will result in the class
// containing both the ranges `a-z` and `A-Z`.
@(private)
hir_class_unicode_case_fold_simple :: proc(self: ^Hir_Class_Unicode) {
	_ = interval_set_case_fold_simple(&self.set) // never fails: unicode-case is on
}

// Like `hir_class_unicode_case_fold_simple`, but returns an error when the case
// mapping data is unavailable.
@(private)
hir_class_unicode_try_case_fold_simple :: proc(self: ^Hir_Class_Unicode) -> (err: Case_Fold_Error) {
	return interval_set_case_fold_simple(&self.set)
}

// Negate this character class.
//
// For all `c` where `c` is a Unicode scalar value, if `c` was in this
// set, then it will not be in this set after negation.
@(private)
hir_class_unicode_negate :: proc(self: ^Hir_Class_Unicode) {
	interval_set_negate(&self.set)
}

// Union this character class with the given character class, in place.
@(private)
hir_class_unicode_union :: proc(self: ^Hir_Class_Unicode, other: ^Hir_Class_Unicode) {
	interval_set_union(&self.set, &other.set)
}

// Intersect this character class with the given character class, in
// place.
@(private)
hir_class_unicode_intersect :: proc(self: ^Hir_Class_Unicode, other: ^Hir_Class_Unicode) {
	interval_set_intersect(&self.set, &other.set)
}

// Subtract the given character class from this character class, in place.
@(private)
hir_class_unicode_difference :: proc(self: ^Hir_Class_Unicode, other: ^Hir_Class_Unicode) {
	interval_set_difference(&self.set, &other.set)
}

// Compute the symmetric difference of the given character classes, in
// place.
//
// This computes the symmetric difference of two character classes. This
// removes all elements in this class that are also in the given class,
// but all adds all elements from the given class that aren't in this
// class. That is, the class will contain all elements in either class,
// but will not contain any elements that are in both classes.
@(private)
hir_class_unicode_symmetric_difference :: proc(self: ^Hir_Class_Unicode, other: ^Hir_Class_Unicode) {
	interval_set_symmetric_difference(&self.set, &other.set)
}

// Returns true if and only if this character class will either match
// nothing or only ASCII bytes. Stated differently, this returns false
// if and only if this class contains a non-ASCII codepoint.
@(private)
hir_class_unicode_is_ascii :: proc(self: ^Hir_Class_Unicode) -> bool {
	ranges := self.set.ranges[:]
	if len(ranges) == 0 {
		return true
	}
	return ranges[len(ranges) - 1].end <= 0x7F
}

// Returns the length, in bytes, of the smallest string matched by this
// character class.
//
// Returns `nil` when the class is empty.
@(private)
hir_class_unicode_minimum_len :: proc(self: ^Hir_Class_Unicode) -> Maybe(int) {
	ranges := hir_class_unicode_ranges(self)
	if len(ranges) == 0 {
		return nil
	}
	// Correct because a smaller codepoint never encodes to more bytes.
	return utf8.rune_size(ranges[0].start)
}

// Returns the length, in bytes, of the longest string matched by this
// character class.
//
// Returns `nil` when the class is empty.
@(private)
hir_class_unicode_maximum_len :: proc(self: ^Hir_Class_Unicode) -> Maybe(int) {
	ranges := hir_class_unicode_ranges(self)
	if len(ranges) == 0 {
		return nil
	}
	// Correct because a smaller codepoint never encodes to more bytes.
	return utf8.rune_size(ranges[len(ranges) - 1].end)
}

// If this class consists of exactly one codepoint, then return it as
// a literal byte string.
//
// `ok` is false if this class is empty or contains more than one codepoint.
//
// Returns memory from `allocator`.
@(private)
hir_class_unicode_literal :: proc(
	self: ^Hir_Class_Unicode,
	allocator := context.allocator,
) -> (
	literal: []u8,
	ok: bool,
) {
	rs := hir_class_unicode_ranges(self)
	if len(rs) == 1 && rs[0].start == rs[0].end {
		bytes, n := utf8.encode_rune(rs[0].start)
		return slice.clone(bytes[:n], allocator), true
	}
	return
}

// If this class consists of only ASCII ranges, then return its
// corresponding and equivalent byte class.
//
// Returns memory from `allocator`; free with `class_bytes_destroy`.
@(private)
hir_class_unicode_to_byte_class :: proc(
	self: ^Hir_Class_Unicode,
	allocator := context.allocator,
) -> (
	Class_Bytes,
	bool,
) {
	if !hir_class_unicode_is_ascii(self) {
		return {}, false
	}
	ranges := hir_class_unicode_ranges(self)
	byte_ranges := make([]Class_Bytes_Range, len(ranges), allocator)
	defer delete(byte_ranges, allocator)
	for r, i in ranges {
		// Since we are guaranteed that our codepoint range is ASCII, the
		// 'u8' conversions below are guaranteed to be correct.
		byte_ranges[i] = {u8(r.start), u8(r.end)}
	}
	return class_bytes_make(byte_ranges, allocator), true
}

// A single range of characters represented by Unicode scalar values.
//
// The range is closed. That is, the start and end of the range are included
// in the range.
@(private)
Class_Unicode_Range :: struct {
	start: rune,
	end:   rune,
}

// Orders by `start`, then `end`.
//
// impl(Ord)
@(private)
class_unicode_range_cmp :: proc(a, b: Class_Unicode_Range) -> slice.Ordering {
	if c := slice.cmp(a.start, b.start); c != .Equal {
		return c
	}
	return slice.cmp(a.end, b.end)
}

// Appends the ranges that simple case folding of this Unicode scalar value
// range adds. Canonical ordering is *not* maintained in `ranges`.
//
// impl(Interval)
@(private)
class_unicode_range_case_fold_simple :: proc(
	self: Class_Unicode_Range,
	ranges: ^[dynamic]Class_Unicode_Range,
) -> (
	err: Case_Fold_Error,
) {
	folder := simple_case_folder_make() or_return
	if !simple_case_folder_overlaps(&folder, self.start, self.end) {
		return .None
	}
	for cp in self.start ..= self.end {
		if !utf8.valid_rune(cp) {
			continue // a surrogate
		}
		for folded in simple_case_folder_mapping(&folder, cp) {
			append(ranges, Class_Unicode_Range{folded, folded})
		}
	}
	return .None
}

// Create a new Unicode scalar value range for a character class.
//
// The returned range is always in a canonical form. That is, the range
// returned always satisfies the invariant that `start <= end`.
@(private)
class_unicode_range_make :: proc(start, end: rune) -> Class_Unicode_Range {
	return interval_make(Class_Unicode_Range, start, end)
}

// A set of characters represented by arbitrary bytes.
//
// Each byte corresponds to one character.
@(private)
Class_Bytes :: struct {
	set: Interval_Set(Class_Bytes_Range),
}

// Create a new class from a sequence of ranges.
//
// The given ranges do not need to be in any specific order, and ranges
// may overlap. Ranges will automatically be sorted into a canonical
// non-overlapping order.
//
// Returns memory from `allocator`; free with `class_bytes_destroy`.
@(private)
class_bytes_make :: proc(ranges: []Class_Bytes_Range, allocator := context.allocator) -> Class_Bytes {
	return {set = interval_set_make(Class_Bytes_Range, ranges, allocator)}
}

// Create a new class with no ranges.
//
// An empty class matches nothing. That is, it is equivalent to
// `hir_fail`.
@(private)
class_bytes_empty :: proc(allocator := context.allocator) -> Class_Bytes {
	return class_bytes_make(nil, allocator)
}

// Frees the class.
@(private)
class_bytes_destroy :: proc(self: ^Class_Bytes) {
	interval_set_destroy(&self.set)
}

// Returns memory from `allocator`; free with `class_bytes_destroy`.
@(private)
class_bytes_clone :: proc(self: ^Class_Bytes, allocator := context.allocator) -> Class_Bytes {
	return {set = interval_set_clone(&self.set, allocator)}
}

@(private)
class_bytes_equal :: proc(self, other: ^Class_Bytes) -> bool {
	return interval_set_equal(&self.set, &other.set)
}

// Add a new range to this set.
@(private)
class_bytes_push :: proc(self: ^Class_Bytes, range: Class_Bytes_Range) {
	interval_set_push(&self.set, range)
}

// The ranges in this class, in ascending order.
@(private)
class_bytes_iter :: proc(self: ^Class_Bytes) -> []Class_Bytes_Range {
	return self.set.ranges[:]
}

// The ranges in this class, in ascending order.
@(private)
class_bytes_ranges :: proc(self: ^Class_Bytes) -> []Class_Bytes_Range {
	return self.set.ranges[:]
}

// Expand this character class such that it contains all case folded
// characters. For example, if this class consists of the range `a-z`,
// then applying case folding will result in the class containing both the
// ranges `a-z` and `A-Z`.
//
// Note that this only applies ASCII case folding, which is limited to the
// characters `a-z` and `A-Z`.
@(private)
class_bytes_case_fold_simple :: proc(self: ^Class_Bytes) {
	_ = interval_set_case_fold_simple(&self.set) // ASCII case folding never fails
}

// Negate this byte class.
//
// For all `b` where `b` is a any byte, if `b` was in this set, then it
// will not be in this set after negation.
@(private)
class_bytes_negate :: proc(self: ^Class_Bytes) {
	interval_set_negate(&self.set)
}

// Union this byte class with the given byte class, in place.
@(private)
class_bytes_union :: proc(self: ^Class_Bytes, other: ^Class_Bytes) {
	interval_set_union(&self.set, &other.set)
}

// Intersect this byte class with the given byte class, in place.
@(private)
class_bytes_intersect :: proc(self: ^Class_Bytes, other: ^Class_Bytes) {
	interval_set_intersect(&self.set, &other.set)
}

// Subtract the given byte class from this byte class, in place.
@(private)
class_bytes_difference :: proc(self: ^Class_Bytes, other: ^Class_Bytes) {
	interval_set_difference(&self.set, &other.set)
}

// Compute the symmetric difference of the given byte classes, in place.
//
// This computes the symmetric difference of two byte classes. This
// removes all elements in this class that are also in the given class,
// but all adds all elements from the given class that aren't in this
// class. That is, the class will contain all elements in either class,
// but will not contain any elements that are in both classes.
@(private)
class_bytes_symmetric_difference :: proc(self: ^Class_Bytes, other: ^Class_Bytes) {
	interval_set_symmetric_difference(&self.set, &other.set)
}

// Returns true if and only if this character class will either match
// nothing or only ASCII bytes. Stated differently, this returns false
// if and only if this class contains a non-ASCII byte.
@(private)
class_bytes_is_ascii :: proc(self: ^Class_Bytes) -> bool {
	ranges := self.set.ranges[:]
	if len(ranges) == 0 {
		return true
	}
	return ranges[len(ranges) - 1].end <= 0x7F
}

// Returns the length, in bytes, of the smallest string matched by this
// character class.
//
// Returns `nil` when the class is empty.
@(private)
class_bytes_minimum_len :: proc(self: ^Class_Bytes) -> Maybe(int) {
	if len(class_bytes_ranges(self)) == 0 {
		return nil
	}
	return 1
}

// Returns the length, in bytes, of the longest string matched by this
// character class.
//
// Returns `nil` when the class is empty.
@(private)
class_bytes_maximum_len :: proc(self: ^Class_Bytes) -> Maybe(int) {
	if len(class_bytes_ranges(self)) == 0 {
		return nil
	}
	return 1
}

// If this class consists of exactly one byte, then return it as
// a literal byte string.
//
// `ok` is false if this class is empty or contains more than one byte.
//
// Returns memory from `allocator`.
@(private)
class_bytes_literal :: proc(self: ^Class_Bytes, allocator := context.allocator) -> (literal: []u8, ok: bool) {
	rs := class_bytes_ranges(self)
	if len(rs) == 1 && rs[0].start == rs[0].end {
		return slice.clone([]u8{rs[0].start}, allocator), true
	}
	return
}

// If this class consists of only ASCII ranges, then return its
// corresponding and equivalent Unicode class.
//
// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
class_bytes_to_unicode_class :: proc(self: ^Class_Bytes, allocator := context.allocator) -> (Hir_Class_Unicode, bool) {
	if !class_bytes_is_ascii(self) {
		return {}, false
	}
	ranges := class_bytes_ranges(self)
	unicode_ranges := make([]Class_Unicode_Range, len(ranges), allocator)
	defer delete(unicode_ranges, allocator)
	for r, i in ranges {
		// Since we are guaranteed that our byte range is ASCII, the
		// 'rune' conversions below are correct and will not erroneously
		// convert a raw byte value into its corresponding codepoint.
		unicode_ranges[i] = {rune(r.start), rune(r.end)}
	}
	return hir_class_unicode_make(unicode_ranges, allocator), true
}

// A single range of characters represented by arbitrary bytes.
//
// The range is closed. That is, the start and end of the range are included
// in the range.
@(private)
Class_Bytes_Range :: struct {
	start: u8,
	end:   u8,
}

// Orders by `start`, then `end`.
//
// impl(Ord)
@(private)
class_bytes_range_cmp :: proc(a, b: Class_Bytes_Range) -> slice.Ordering {
	if c := slice.cmp(a.start, b.start); c != .Equal {
		return c
	}
	return slice.cmp(a.end, b.end)
}

// Appends the ranges that case folding of this byte range adds. Only ASCII case
// mappings (for a-z) are applied. Canonical ordering is *not* maintained in
// `ranges`.
//
// impl(Interval)
@(private)
class_bytes_range_case_fold_simple :: proc(
	self: Class_Bytes_Range,
	ranges: ^[dynamic]Class_Bytes_Range,
) -> (
	err: Case_Fold_Error,
) {
	if !interval_is_intersection_empty(class_bytes_range_make('a', 'z'), self) {
		lower := max(self.start, 'a')
		upper := min(self.end, 'z')
		append(ranges, class_bytes_range_make(lower - 32, upper - 32))
	}
	if !interval_is_intersection_empty(class_bytes_range_make('A', 'Z'), self) {
		lower := max(self.start, 'A')
		upper := min(self.end, 'Z')
		append(ranges, class_bytes_range_make(lower + 32, upper + 32))
	}
	return .None
}

// Create a new byte range for a character class.
//
// The returned range is always in a canonical form. That is, the range
// returned always satisfies the invariant that `start <= end`.
@(private)
class_bytes_range_make :: proc(start, end: u8) -> Class_Bytes_Range {
	return interval_make(Class_Bytes_Range, start, end)
}

// The high-level intermediate representation for a capturing group.
//
// A capturing group always has an index and a child expression. It may
// also have a name associated with it (e.g., `(?P<foo>\w)`), but it's not
// necessary.
//
// Note that there is no explicit representation of a non-capturing group
// in a `Hir`. Instead, non-capturing grouping is handled automatically by
// the recursive structure of the `Hir` itself.
@(private)
Capture :: struct {
	// The capture index of the capture.
	index: u32,
	// The name of the capture, if it exists.
	name:  Maybe(string), // Owned.
	// The expression inside the capturing group, which may be empty.
	sub:   ^Hir, // Owned.
}

// The high-level intermediate representation of a repetition operator.
//
// A repetition operator permits the repetition of an arbitrary
// sub-expression.
@(private)
Hir_Repetition :: struct {
	// The minimum range of the repetition.
	//
	// Note that special cases like `?`, `+` and `*` all get translated into
	// the ranges `{0,1}`, `{1,}` and `{0,}`, respectively.
	//
	// When `min` is zero, this expression can match the empty string
	// regardless of what its sub-expression is.
	min:    u32,
	// The maximum range of the repetition.
	//
	// Note that when `max` is `nil`, `min` acts as a lower bound but where
	// there is no upper bound. For something like `x{5}` where the min and
	// max are equivalent, `min` will be set to `5` and `max` will be set to
	// `5`.
	max:    Maybe(u32),
	// Whether this repetition operator is greedy or not. A greedy operator
	// will match as much as it can. A non-greedy operator will match as
	// little as it can.
	//
	// Typically, operators are greedy by default and are only non-greedy when
	// a `?` suffix is used, e.g., `(expr)*` is greedy while `(expr)*?` is
	// not. However, this can be inverted via the `U` "ungreedy" flag.
	greedy: bool,
	// The expression being repeated.
	sub:    ^Hir, // Owned.
}

// Frees the sub-expression.
@(private = "file")
hir_repetition_destroy :: proc(self: ^Hir_Repetition, allocator: runtime.Allocator) {
	hir_destroy(self.sub, allocator)
	free(self.sub, allocator)
	self^ = {}
}

// A type describing the different flavors of `.`.
//
// This type is meant to be used with `hir_dot`, which is a convenience
// routine for building HIR values derived from the `.` regex.
@(private)
Dot :: union #no_nil {
	// Matches the UTF-8 encoding of any Unicode scalar value.
	//
	// This is equivalent to `(?su:.)` and also `\p{any}`.
	Dot_Any_Char,
	// Matches any byte value.
	//
	// This is equivalent to `(?s-u:.)` and also `(?-u:[\x00-\xFF])`.
	Dot_Any_Byte,
	// Matches the UTF-8 encoding of any Unicode scalar value except for the
	// `rune` given.
	//
	// This is equivalent to using `(?u-s:.)` with the line terminator set to a
	// particular ASCII byte. (Because of peculiarities in the regex engines, a
	// line terminator must be a single byte. It follows that when UTF-8 mode is
	// enabled, this single byte must also be a Unicode scalar value. That is,
	// it must be ASCII.)
	rune,
	// Matches the UTF-8 encoding of any Unicode scalar value except for `\n`.
	//
	// This is equivalent to `(?u-s:.)` and also `[\p{any}--\n]`.
	Dot_Any_Char_Except_LF,
	// Matches the UTF-8 encoding of any Unicode scalar value except for `\r`
	// and `\n`.
	//
	// This is equivalent to `(?uR-s:.)` and also `[\p{any}--\r\n]`.
	Dot_Any_Char_Except_CRLF,
	// Matches any byte value except for the `u8` given.
	//
	// This is equivalent to using `(?-us:.)` with the line terminator set to a
	// particular ASCII byte. (Because of peculiarities in the regex engines, a
	// line terminator must be a single byte. It follows that when UTF-8 mode is
	// enabled, this single byte must also be a Unicode scalar value. That is,
	// it must be ASCII.)
	u8,
	// Matches any byte value except for `\n`.
	//
	// This is equivalent to `(?-su:.)` and also `(?-u:[[\x00-\xFF]--\n])`.
	Dot_Any_Byte_Except_LF,
	// Matches any byte value except for `\r` and `\n`.
	//
	// This is equivalent to `(?R-su:.)` and also `(?-u:[[\x00-\xFF]--\r\n])`.
	Dot_Any_Byte_Except_CRLF,
}

@(private)
Dot_Any_Char :: struct {}

@(private)
Dot_Any_Byte :: struct {}

@(private)
Dot_Any_Char_Except_LF :: struct {}

@(private)
Dot_Any_Char_Except_CRLF :: struct {}

@(private)
Dot_Any_Byte_Except_LF :: struct {}

@(private)
Dot_Any_Byte_Except_CRLF :: struct {}

// Frees an `Hir` and every sub-expression, and leaves the zero value (which is
// safe to destroy again).
//
// Uses constant stack space, and heap space proportional to the depth of the
// `Hir`. Nil is allowed.
@(private)
hir_destroy :: proc(self: ^Hir, allocator: runtime.Allocator) {
	if self == nil {
		return
	}
	switch &x in self.kind {
	case Hir_Kind_Empty, Hir_Literal, Class, Look:
		hir_destroy_shallow(self, allocator)
		return
	case Capture:
		if len(hir_kind_subs(&x.sub.kind)) == 0 {
			hir_destroy_shallow(x.sub, allocator)
			hir_destroy_shallow(self, allocator)
			return
		}
	case Hir_Repetition:
		if len(hir_kind_subs(&x.sub.kind)) == 0 {
			hir_destroy_shallow(x.sub, allocator)
			hir_destroy_shallow(self, allocator)
			return
		}
	case Hir_Kind_Concat:
		if len(x) == 0 {
			hir_destroy_shallow(self, allocator)
			return
		}
	case Hir_Kind_Alternation:
		if len(x) == 0 {
			hir_destroy_shallow(self, allocator)
			return
		}
	}

	stack := make([dynamic]Hir, allocator)
	defer delete(stack)
	append(&stack, self^)
	self^ = {}
	for len(stack) > 0 {
		expr := pop(&stack)
		switch &x in expr.kind {
		case Hir_Kind_Empty, Hir_Literal, Class, Look:
		case Capture:
			append(&stack, x.sub^)
			x.sub^ = {}
		case Hir_Repetition:
			append(&stack, x.sub^)
			x.sub^ = {}
		case Hir_Kind_Concat:
			append(&stack, ..x[:])
			clear(&x)
		case Hir_Kind_Alternation:
			append(&stack, ..x[:])
			clear(&x)
		}
		hir_destroy_shallow(&expr, allocator)
	}
}

// Frees what `self` itself owns: its literal bytes, class ranges, capture name,
// the memory that holds its sub-expressions (which must already be emptied or
// zeroed, or have nothing to free) and its properties; leaves the zero value.
@(private = "file")
hir_destroy_shallow :: proc(self: ^Hir, allocator: runtime.Allocator) {
	switch &x in self.kind {
	case Hir_Kind_Empty, Look:
	case Hir_Literal:
		delete(x, allocator)
	case Class:
		class_destroy(&x)
	case Capture:
		if name, ok := x.name.?; ok {
			delete(name, allocator)
		}
		properties_destroy(&x.sub.props, allocator)
		free(x.sub, allocator)
	case Hir_Repetition:
		properties_destroy(&x.sub.props, allocator)
		free(x.sub, allocator)
	case Hir_Kind_Concat:
		delete(x)
	case Hir_Kind_Alternation:
		delete(x)
	}
	properties_destroy(&self.props, allocator)
	self^ = {}
}

// Destroys every element of `hirs` and the array itself.
@(private = "file")
hirs_destroy :: proc(hirs: ^[dynamic]Hir, allocator: runtime.Allocator) {
	support.destroy_all(hirs[:], hir_destroy, allocator)
	delete(hirs^)
	hirs^ = nil
}

// True if the kinds and the properties are equal. Recurses.
@(private)
hir_equal :: proc(self, other: ^Hir) -> bool {
	return hir_kind_equal(&self.kind, &other.kind) && properties_equal(&self.props, &other.props)
}

@(private)
hir_kind_equal :: proc(self, other: ^Hir_Kind) -> bool {
	switch &x in self {
	case Hir_Kind_Empty:
		_, ok := other.(Hir_Kind_Empty)
		return ok
	case Hir_Literal:
		y, ok := other.(Hir_Literal)
		return ok && slice.equal(x, y)
	case Class:
		y, ok := &other.(Class)
		return ok && class_equal(&x, y)
	case Look:
		y, ok := other.(Look)
		return ok && x == y
	case Hir_Repetition:
		y, ok := &other.(Hir_Repetition)
		return ok && x.min == y.min && x.max == y.max && x.greedy == y.greedy && hir_equal(x.sub, y.sub)
	case Capture:
		y, ok := &other.(Capture)
		return ok && x.index == y.index && x.name == y.name && hir_equal(x.sub, y.sub)
	case Hir_Kind_Concat:
		y, ok := &other.(Hir_Kind_Concat)
		return ok && hirs_equal(x[:], y[:])
	case Hir_Kind_Alternation:
		y, ok := &other.(Hir_Kind_Alternation)
		return ok && hirs_equal(x[:], y[:])
	}
	return false
}

@(private = "file")
hirs_equal :: proc(xs, ys: []Hir) -> bool {
	if len(xs) != len(ys) {
		return false
	}
	for &x, i in xs {
		if !hir_equal(&x, &ys[i]) {
			return false
		}
	}
	return true
}

// Recurses. Returns memory from `allocator`; free with `hir_destroy`.
@(private)
hir_clone :: proc(self: ^Hir, allocator := context.allocator) -> Hir {
	kind: Hir_Kind
	switch &x in self.kind {
	case Hir_Kind_Empty:
		kind = x
	case Hir_Literal:
		kind = Hir_Literal(slice.clone(([]u8)(x), allocator))
	case Class:
		kind = class_clone(&x, allocator)
	case Look:
		kind = x
	case Hir_Repetition:
		kind = Hir_Repetition {
			min    = x.min,
			max    = x.max,
			greedy = x.greedy,
			sub    = new_clone(hir_clone(x.sub, allocator), allocator),
		}
	case Capture:
		name: Maybe(string)
		if n, ok := x.name.?; ok {
			name = strings.clone(n, allocator)
		}
		kind = Capture {
			index = x.index,
			name  = name,
			sub   = new_clone(hir_clone(x.sub, allocator), allocator),
		}
	case Hir_Kind_Concat:
		kind = Hir_Kind_Concat(hirs_clone(x[:], allocator))
	case Hir_Kind_Alternation:
		kind = Hir_Kind_Alternation(hirs_clone(x[:], allocator))
	}
	return {kind = kind, props = properties_clone(&self.props, allocator)}
}

@(private = "file")
hirs_clone :: proc(xs: []Hir, allocator: runtime.Allocator) -> [dynamic]Hir {
	out := make([dynamic]Hir, 0, len(xs), allocator)
	for &x in xs {
		append(&out, hir_clone(&x, allocator))
	}
	return out
}

// A type that collects various properties of an HIR value.
//
// Properties are always scalar values and represent meta data that is computed
// inductively on an HIR value. Properties are defined for all HIR values.
@(private)
Properties :: distinct ^Properties_I // Owned.

// The properties, apart from the `Hir`, which every HIR value has, so that it
// uses less stack space.
//
// This does have the unfortunate consequence that creating any HIR value always
// leads to at least one alloc for properties, but this is generally true anyway
// (for pretty much all HIR kinds except for look-arounds).
@(private)
Properties_I :: struct {
	minimum_len:                  Maybe(int),
	maximum_len:                  Maybe(int),
	look_set:                     Look_Set,
	look_set_prefix:              Look_Set,
	look_set_suffix:              Look_Set,
	look_set_prefix_any:          Look_Set,
	look_set_suffix_any:          Look_Set,
	utf8:                         bool,
	explicit_captures_len:        int,
	static_explicit_captures_len: Maybe(int),
	literal:                      bool,
	alternation_literal:          bool,
}

// What `properties_memory_usage` counts for the properties (see
// `COUNTED_SIZE_OF_INNER`; testdata/syntax_hir/lib.tsv pins it).
@(private)
COUNTED_SIZE_OF_PROPERTIES :: 80

// Frees the boxed properties.
@(private)
properties_destroy :: proc(self: ^Properties, allocator: runtime.Allocator) {
	free(self^, allocator)
	self^ = {}
}

// Returns memory from `allocator`; free with `properties_destroy`.
@(private)
properties_clone :: proc(self: ^Properties, allocator := context.allocator) -> Properties {
	return Properties(new_clone(self^^, allocator))
}

@(private)
properties_equal :: proc(self, other: ^Properties) -> bool {
	return self^^ == other^^
}

// Returns the total amount of heap memory usage, in bytes, that counts for this
// `Properties` value.
@(private)
properties_memory_usage :: proc(self: ^Properties) -> int {
	return COUNTED_SIZE_OF_PROPERTIES
}

// Returns a new set of properties that corresponds to the union of the
// properties given.
//
// This is useful when one has multiple `Hir` expressions and wants
// to combine them into a single alternation without constructing the
// corresponding `Hir`. This routine provides a way of combining the
// properties of each `Hir` expression into one set of properties
// representing the union of those expressions.
//
// Unioning properties together with one that represents a regex that never
// matches will "poison" certain attributes, like the minimum and maximum
// lengths. The maximum length can also be "poisoned" by a pattern that has
// no upper bound on the length of a match. The minimum length remains
// unaffected.
//
// Returns memory from `allocator`; free with `properties_destroy`.
@(private)
properties_union :: proc(props: []^Properties, allocator := context.allocator) -> Properties {
	// While empty alternations aren't possible, we still behave as if they
	// are. When we have an empty alternate, then clearly the look-around
	// prefix and suffix is empty. Otherwise, it is the intersection of all
	// prefixes and suffixes (respectively) of the branches.
	fix := Look_Set{} if len(props) == 0 else LOOK_SET_FULL
	// And also, an empty alternate means we have 0 static capture groups,
	// but we otherwise start with the number corresponding to the first
	// alternate. If any subsequent alternate has a different number of
	// static capture groups, then we overall have a variation and not a
	// static number of groups.
	static_explicit_captures_len: Maybe(int)
	if len(props) > 0 {
		static_explicit_captures_len = props[0]^.static_explicit_captures_len
	}
	// The base case is an empty alternation, which matches nothing.
	// Note though that empty alternations aren't possible, because the
	// hir_alternation smart constructor rewrites those as empty character
	// classes.
	p := Properties_I {
		look_set_prefix              = fix,
		look_set_suffix              = fix,
		utf8                         = true,
		static_explicit_captures_len = static_explicit_captures_len,
		alternation_literal          = true,
	}
	min_poisoned, max_poisoned := false, false
	// Handle properties that need to visit every child hir.
	for prop in props {
		p.look_set += prop^.look_set
		p.look_set_prefix &= prop^.look_set_prefix
		p.look_set_suffix &= prop^.look_set_suffix
		p.look_set_prefix_any += prop^.look_set_prefix_any
		p.look_set_suffix_any += prop^.look_set_suffix_any
		p.utf8 = p.utf8 && prop^.utf8
		p.explicit_captures_len = intrinsics.saturating_add(p.explicit_captures_len, prop^.explicit_captures_len)
		if p.static_explicit_captures_len != prop^.static_explicit_captures_len {
			p.static_explicit_captures_len = nil
		}
		p.alternation_literal = p.alternation_literal && prop^.literal
		if !min_poisoned {
			if xmin, ok := prop^.minimum_len.?; ok {
				p.minimum_len = min(xmin, p.minimum_len.? or_else xmin)
			} else {
				p.minimum_len = nil
				min_poisoned = true
			}
		}
		if !max_poisoned {
			if xmax, ok := prop^.maximum_len.?; ok {
				p.maximum_len = max(xmax, p.maximum_len.? or_else xmax)
			} else {
				p.maximum_len = nil
				max_poisoned = true
			}
		}
	}
	return Properties(new_clone(p, allocator))
}

// Create a new set of HIR properties for an empty regex.
@(private)
properties_empty :: proc(allocator: runtime.Allocator) -> Properties {
	inner := Properties_I {
		minimum_len                  = 0,
		maximum_len                  = 0,
		// It is debatable whether an empty regex always matches at valid
		// UTF-8 boundaries. Strictly speaking, at a byte oriented view,
		// it is clearly false. There are, for example, many empty strings
		// between the bytes encoding a '☃'.
		//
		// However, when Unicode mode is enabled, the fundamental atom
		// of matching is really a codepoint. And in that scenario, an
		// empty regex is defined to only match at valid UTF-8 boundaries
		// and to never split a codepoint. It just so happens that this
		// enforcement is somewhat tricky to do for regexes that match
		// the empty string inside regex engines themselves. It usually
		// requires some layer above the regex engine to filter out such
		// matches.
		//
		// In any case, 'true' is really the only coherent option. If it
		// were false, for example, then 'a*' would also need to be false
		// since it too can match the empty string.
		utf8                         = true,
		static_explicit_captures_len = 0,
	}
	return Properties(new_clone(inner, allocator))
}

// Create a new set of HIR properties for a literal regex.
@(private = "file")
properties_literal :: proc(lit: []u8, allocator: runtime.Allocator) -> Properties {
	inner := Properties_I {
		minimum_len                  = len(lit),
		maximum_len                  = len(lit),
		utf8                         = utf8.valid_string(string(lit)),
		static_explicit_captures_len = 0,
		literal                      = true,
		alternation_literal          = true,
	}
	return Properties(new_clone(inner, allocator))
}

// Create a new set of HIR properties for a character class.
@(private = "file")
properties_class :: proc(class: ^Class, allocator: runtime.Allocator) -> Properties {
	inner := Properties_I {
		minimum_len                  = class_minimum_len(class),
		maximum_len                  = class_maximum_len(class),
		utf8                         = class_is_utf8(class),
		static_explicit_captures_len = 0,
	}
	return Properties(new_clone(inner, allocator))
}

// Create a new set of HIR properties for a look-around assertion.
@(private = "file")
properties_look :: proc(look: Look, allocator: runtime.Allocator) -> Properties {
	inner := Properties_I {
		minimum_len                  = 0,
		maximum_len                  = 0,
		look_set                     = {look},
		look_set_prefix              = {look},
		look_set_suffix              = {look},
		look_set_prefix_any          = {look},
		look_set_suffix_any          = {look},
		// This requires a little explanation. Basically, we don't consider
		// matching an empty string to be equivalent to matching invalid
		// UTF-8, even though technically matching every empty string will
		// split the UTF-8 encoding of a single codepoint when treating a
		// UTF-8 encoded string as a sequence of bytes. Our defense here is
		// that in such a case, a codepoint should logically be treated as
		// the fundamental atom for matching, and thus the only valid match
		// points are between codepoints and not bytes.
		//
		// More practically, this is true here because it's also true
		// for 'hir_empty()', otherwise something like 'a*' would be
		// considered to match invalid UTF-8. That in turn makes this
		// property borderline useless.
		utf8                         = true,
		static_explicit_captures_len = 0,
	}
	return Properties(new_clone(inner, allocator))
}

// Create a new set of HIR properties for a repetition.
@(private = "file")
properties_repetition :: proc(rep: ^Hir_Repetition, allocator: runtime.Allocator) -> Properties {
	p := &rep.sub.props
	minimum_len: Maybe(int)
	if child_min, ok := p^.minimum_len.?; ok {
		product, overflow := intrinsics.overflow_mul(child_min, int(rep.min))
		minimum_len = max(int) if overflow else product
	}
	maximum_len: Maybe(int)
	child_max, has_child_max := p^.maximum_len.?
	rep_max, has_rep_max := rep.max.?
	if has_child_max && has_rep_max {
		if product, overflow := intrinsics.overflow_mul(child_max, int(rep_max)); !overflow {
			maximum_len = product
		}
	}

	inner := Properties_I {
		minimum_len                  = minimum_len,
		maximum_len                  = maximum_len,
		look_set                     = p^.look_set,
		look_set_prefix_any          = p^.look_set_prefix_any,
		look_set_suffix_any          = p^.look_set_suffix_any,
		utf8                         = p^.utf8,
		explicit_captures_len        = p^.explicit_captures_len,
		static_explicit_captures_len = p^.static_explicit_captures_len,
	}
	// If the repetition operator can match the empty string, then its
	// lookset prefix and suffixes themselves remain empty since they are
	// no longer required to match.
	if rep.min > 0 {
		inner.look_set_prefix = p^.look_set_prefix
		inner.look_set_suffix = p^.look_set_suffix
	}
	// If the static captures len of the sub-expression is not known or
	// is greater than zero, then it automatically propagates to the
	// repetition, regardless of the repetition. Otherwise, it might
	// change, but only when the repetition can match 0 times.
	if static_len, ok := inner.static_explicit_captures_len.?; rep.min == 0 && ok && static_len > 0 {
		// If we require a match 0 times, then our captures len is
		// guaranteed to be zero. Otherwise, if we *can* match the empty
		// string, then it's impossible to know how many captures will be
		// in the resulting match.
		if rep.max == u32(0) {
			inner.static_explicit_captures_len = 0
		} else {
			inner.static_explicit_captures_len = nil
		}
	}
	return Properties(new_clone(inner, allocator))
}

// Create a new set of HIR properties for a capture.
@(private = "file")
properties_capture :: proc(capture: ^Capture, allocator: runtime.Allocator) -> Properties {
	inner := capture.sub.props^
	inner.explicit_captures_len = intrinsics.saturating_add(inner.explicit_captures_len, 1)
	if n, ok := inner.static_explicit_captures_len.?; ok {
		inner.static_explicit_captures_len = intrinsics.saturating_add(n, 1)
	}
	inner.literal = false
	inner.alternation_literal = false
	return Properties(new_clone(inner, allocator))
}

@(private = "file")
properties_concat :: proc(concat: []Hir, allocator: runtime.Allocator) -> Properties {
	// The base case is an empty concatenation, which matches the empty
	// string. Note though that empty concatenations aren't possible,
	// because the hir_concat smart constructor rewrites those as
	// hir_empty.
	props := Properties_I {
		minimum_len                  = 0,
		maximum_len                  = 0,
		utf8                         = true,
		static_explicit_captures_len = 0,
		literal                      = true,
		alternation_literal          = true,
	}
	// Handle properties that need to visit every child hir.
	for &x in concat {
		p := &x.props
		props.look_set += p^.look_set
		props.utf8 = props.utf8 && p^.utf8
		props.explicit_captures_len = intrinsics.saturating_add(props.explicit_captures_len, p^.explicit_captures_len)
		len1, has1 := p^.static_explicit_captures_len.?
		len2, has2 := props.static_explicit_captures_len.?
		if has1 && has2 {
			props.static_explicit_captures_len = intrinsics.saturating_add(len1, len2)
		} else {
			props.static_explicit_captures_len = nil
		}
		props.literal = props.literal && p^.literal
		props.alternation_literal = props.alternation_literal && p^.alternation_literal
		if minimum_len, ok := props.minimum_len.?; ok {
			if n, has := p^.minimum_len.?; has {
				// We use saturating arithmetic here because the
				// minimum is just a lower bound. We can't go any
				// higher than what our number types permit.
				props.minimum_len = intrinsics.saturating_add(minimum_len, n)
			} else {
				props.minimum_len = nil
			}
		}
		if maximum_len, ok := props.maximum_len.?; ok {
			props.maximum_len = nil
			if n, has := p^.maximum_len.?; has {
				if sum, overflow := intrinsics.overflow_add(maximum_len, n); !overflow {
					props.maximum_len = sum
				}
			}
		}
	}
	// Handle the prefix properties, which only requires visiting
	// child exprs until one matches more than the empty string.
	for &x in concat {
		props.look_set_prefix += x.props.look_set_prefix
		props.look_set_prefix_any += x.props.look_set_prefix_any
		if max_len, ok := x.props.maximum_len.?; !ok || max_len > 0 {
			break
		}
	}
	// Same thing for the suffix properties, but in reverse.
	#reverse for &x in concat {
		props.look_set_suffix += x.props.look_set_suffix
		props.look_set_suffix_any += x.props.look_set_suffix_any
		if max_len, ok := x.props.maximum_len.?; !ok || max_len > 0 {
			break
		}
	}
	return Properties(new_clone(props, allocator))
}

@(private = "file")
properties_alternation :: proc(alts: []Hir, allocator: runtime.Allocator) -> Properties {
	props := make([]^Properties, len(alts), allocator)
	defer delete(props, allocator)
	for &hir, i in alts {
		props[i] = &hir.props
	}
	return properties_union(props, allocator)
}

// Given a sequence of HIR values where each value corresponds to a Unicode
// class (or an all-ASCII byte class), return a single Unicode class
// corresponding to the union of the classes found.
//
// Returns memory from `allocator`.
@(private = "file")
class_chars :: proc(hirs: []Hir, allocator: runtime.Allocator) -> (union_: Class, ok: bool) {
	cls := hir_class_unicode_empty(allocator)
	defer if !ok {
		hir_class_unicode_destroy(&cls)
	}
	for &hir in hirs {
		sub := (&hir.kind.(Class)) or_return
		switch &x in sub {
		case Hir_Class_Unicode:
			hir_class_unicode_union(&cls, &x)
		case Class_Bytes:
			converted := class_bytes_to_unicode_class(&x, allocator) or_return
			hir_class_unicode_union(&cls, &converted)
			hir_class_unicode_destroy(&converted)
		}
	}
	return cls, true
}

// Given a sequence of HIR values where each value corresponds to a byte class
// (or an all-ASCII Unicode class), return a single byte class corresponding
// to the union of the classes found.
//
// Returns memory from `allocator`.
@(private = "file")
class_bytes :: proc(hirs: []Hir, allocator: runtime.Allocator) -> (union_: Class, ok: bool) {
	cls := class_bytes_empty(allocator)
	defer if !ok {
		class_bytes_destroy(&cls)
	}
	for &hir in hirs {
		sub := (&hir.kind.(Class)) or_return
		switch &x in sub {
		case Hir_Class_Unicode:
			converted := hir_class_unicode_to_byte_class(&x, allocator) or_return
			class_bytes_union(&cls, &converted)
			class_bytes_destroy(&converted)
		case Class_Bytes:
			class_bytes_union(&cls, &x)
		}
	}
	return cls, true
}

// Given a sequence of HIR values where each value corresponds to a literal that
// is a single codepoint, return that sequence of codepoints. Otherwise `ok` is
// false. No deduplication is done.
//
// Returns memory from `allocator`.
@(private = "file")
singleton_chars :: proc(hirs: []Hir, allocator: runtime.Allocator) -> (singletons: []rune, ok: bool) {
	list := make([dynamic]rune, allocator)
	defer if !ok {
		delete(list)
	}
	for hir in hirs {
		literal := hir.kind.(Hir_Literal) or_return
		ch := utf8_decode(string(literal)).(rune) or_return
		if len(literal) != utf8.rune_size(ch) {
			return nil, false
		}
		append(&list, ch)
	}
	return list[:], true
}

// Given a sequence of HIR values where each value corresponds to a literal
// that is a single byte, return that sequence of bytes. Otherwise `ok` is
// false. No deduplication is done.
//
// Returns memory from `allocator`.
@(private = "file")
singleton_bytes :: proc(hirs: []Hir, allocator: runtime.Allocator) -> (singletons: []u8, ok: bool) {
	list := make([dynamic]u8, allocator)
	defer if !ok {
		delete(list)
	}
	for hir in hirs {
		literal := hir.kind.(Hir_Literal) or_return
		if len(literal) != 1 {
			return nil, false
		}
		append(&list, literal[0])
	}
	return list[:], true
}

// Looks for a common prefix in the list of alternation branches given. If one
// is found, then an equivalent but (hopefully) simplified Hir is returned
// with `ok` set. Otherwise, the original given list of branches is returned
// unmodified as `unchanged`.
//
// The prefix only includes literals, classes and look-around assertions, since
// each of those can match at most one way. Lifting anything else, such as a
// repetition, changes which branch is preferred under leftmost-first semantics:
// 'ab*b|ab*c' matches 'abb' in 'abbc', but 'ab*(?:b|c)' matches 'abbc'.
//
// This is not quite as good as it could be. Right now, it requires that
// all branches are 'Concat' expressions. It also doesn't do well with
// literals. For example, given 'foofoo|foobar', it will not refactor it to
// 'foo(?:foo|bar)' because literals are flattened into their own special
// concatenation. (One wonders if perhaps 'Literal' should be a single atom
// instead of a string of bytes because of this. Otherwise, handling the
// current representation in this routine will be pretty gnarly. Sigh.)
//
// Takes ownership of `hirs`.
@(private = "file")
lift_common_prefix :: proc(
	hirs: [dynamic]Hir,
	allocator: runtime.Allocator,
) -> (
	hir: Hir,
	unchanged: [dynamic]Hir,
	ok: bool,
) {
	unchanged = hirs
	if len(hirs) <= 1 {
		return
	}
	first := hirs[0].kind.(Hir_Kind_Concat) or_return
	prefix := first[:]
	for &h, i in prefix {
		#partial switch _ in h.kind {
		case Hir_Literal, Class, Look:
			continue
		}
		prefix = prefix[:i]
		break
	}
	for h in hirs[1:] {
		concat := h.kind.(Hir_Kind_Concat) or_return
		common_len := 0
		for common_len < min(len(prefix), len(concat)) && hir_equal(&prefix[common_len], &concat[common_len]) {
			common_len += 1
		}
		prefix = prefix[:common_len]
	}
	if len(prefix) == 0 {
		return
	}
	prefix_len := len(prefix)
	prefix_concat: [dynamic]Hir
	suffix_alts := make([dynamic]Hir, allocator)
	for &h in hirs {
		// The loop above has checked that every branch is a concat.
		concat, _ := h.kind.(Hir_Kind_Concat)
		tail := make([dynamic]Hir, 0, len(concat) - prefix_len, allocator)
		append(&tail, ..concat[prefix_len:])
		resize(&concat, prefix_len)
		append(&suffix_alts, hir_concat(tail, allocator))
		if len(prefix_concat) == 0 {
			prefix_concat = ([dynamic]Hir)(concat)
			properties_destroy(&h.props, allocator)
		} else {
			h.kind = concat
			hir_destroy(&h, allocator)
		}
	}
	delete(hirs)
	append(&prefix_concat, hir_alternation(suffix_alts, allocator))
	return hir_concat(prefix_concat, allocator), nil, true
}
