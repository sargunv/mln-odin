package mln_third_party_regex

import "base:intrinsics"
import "core:strings"
import "mln:support"

// Routines for interpolating capture group references.
//
// That is, if a replacement string contains references like `$foo` or
// `${foo1}`, then they are replaced with the corresponding capture values for
// the groups named `foo` and `foo1`, respectively. Similarly, syntax like `$1`
// and `${1}` is supported as well, with `1` corresponding to a capture group
// index and not a name.
//
// # Format
//
// These routines support two different kinds of capture references: unbraced
// and braced.
//
// For the unbraced format, the format supported is `$ref` where `name` can be
// any character in the class `[0-9A-Za-z_]`. `ref` is always the longest
// possible parse. So for example, `$1a` corresponds to the capture group named
// `1a` and not the capture group at index `1`. If `ref` matches `^[0-9]+$`,
// then it is treated as a capture group index itself and not a name.
//
// For the braced format, the format supported is `${ref}` where `ref` can be
// any sequence of bytes except for `}`. If no closing brace occurs, then it is
// not considered a capture reference. As with the unbraced format, if `ref`
// matches `^[0-9]+$`, then it is treated as a capture group index and not a
// name.
//
// If a capture group reference is found and it does not refer to a valid
// capture group, then it will be replaced with the empty string.
//
// To write a literal `$`, use `$$`.
//
// It is impossible for a replacement string to be invalid. A replacement
// string may not have the intended semantics, but the interpolation procedure
// itself can never fail.

// Accepts a replacement string and interpolates capture references with their
// corresponding values.
//
// `append` should be a function that appends the string value of a capture
// group at a particular index to the string given. If the capture group
// index is invalid, then nothing should be appended.
//
// `name_to_index` should be a function that maps a capture group name to a
// capture group index. If the given name doesn't exist, then it returns false.
//
// Both get `data`.
//
// `replacement` is the "template" string that is interpolated into `dst`.
// See the file comment for the format of the replacement string.
string_ :: proc(
	replacement: string,
	dst: ^strings.Builder,
	append_: proc(index: int, dst: ^strings.Builder, data: $D),
	name_to_index: proc(name: string, data: D) -> (index: int, ok: bool),
	data: D,
) {
	replacement := replacement
	for len(replacement) != 0 {
		dollar := strings.index_byte(replacement, '$')
		if dollar < 0 {
			break
		}
		strings.write_string(dst, replacement[:dollar])
		replacement = replacement[dollar:]
		// Handle escaping of '$'.
		if len(replacement) > 1 && replacement[1] == '$' {
			strings.write_string(dst, "$")
			replacement = replacement[2:]
			continue
		}
		// `replacement` starts at the `$` found above.
		assert(len(replacement) != 0)
		cap_ref, found := find_cap_ref(replacement)
		if !found {
			strings.write_string(dst, "$")
			replacement = replacement[1:]
			continue
		}
		replacement = replacement[cap_ref.end:]
		switch cap_ in cap_ref.cap {
		case Ref_Number:
			append_(int(cap_), dst, data)
		case Ref_Named:
			if i, ok := name_to_index(string(cap_), data); ok {
				append_(i, dst, data)
			}
		}
	}
	strings.write_string(dst, replacement)
}

// `Capture_Ref` represents a reference to a capture group inside some text.
// The reference is either a capture group name or a number.
//
// It is also tagged with the position in the text following the capture
// reference.
@(private)
Capture_Ref :: struct {
	cap: Ref,
	end: int,
}

// A reference to a capture group in some text.
//
// e.g., `$2`, `$foo`, `${foo}`.
@(private)
Ref :: union #no_nil {
	Ref_Named,
	Ref_Number,
}

// A capture group name; borrows the replacement text.
@(private)
Ref_Named :: distinct string

// A capture group index. One of 2^63 or more reads as a negative `int`, which
// names no group either.
@(private)
Ref_Number :: distinct int

// Parses a possible reference to a capture group name in the given text,
// starting at the beginning of `replacement`.
//
// If no such valid reference could be found, false is returned.
//
// Note that this returns a "possible" reference because this routine doesn't
// know whether the reference is to a valid group or not. If it winds up not
// being a valid reference, then it should be replaced with the empty string.
@(private)
find_cap_ref :: proc(replacement: string) -> (cap_ref: Capture_Ref, ok: bool) {
	if len(replacement) <= 1 || replacement[0] != '$' {
		return {}, false
	}
	if replacement[1] == '{' {
		return find_cap_ref_braced(replacement, 2)
	}
	cap_end := 1
	for cap_end < len(replacement) && is_valid_cap_letter(replacement[cap_end]) {
		cap_end += 1
	}
	if cap_end == 1 {
		return {}, false
	}
	// The name is ASCII, so it is valid UTF-8.
	return {cap = ref_parse(replacement[1:cap_end]), end = cap_end}, true
}

// Looks for a braced reference, e.g., `${foo1}`. This assumes that an opening
// brace has been found at `i-1` in `rep`. This then looks for a closing
// brace and returns the capture reference within the brace.
@(private = "file")
find_cap_ref_braced :: proc(rep: string, i: int) -> (cap_ref: Capture_Ref, ok: bool) {
	i := i
	if i < 1 || i > len(rep) || rep[i - 1] != '{' {
		return {}, false
	}
	start := i
	for i < len(rep) && rep[i] != '}' {
		i += 1
	}
	if i == len(rep) {
		return {}, false
	}
	// When looking at braced names, we don't put any restrictions on the name,
	// so it's possible it could be invalid UTF-8. But a capture group name can
	// never be invalid UTF-8, so if we have invalid UTF-8, then we can safely
	// return false.
	cap_ := rep[start:i]
	if !utf8_valid(cap_) {
		return {}, false
	}
	return {cap = ref_parse(cap_), end = i + 1}, true
}

// Returns true if and only if the given byte is allowed in a capture name
// written in non-brace form.
@(private = "file")
is_valid_cap_letter :: proc "contextless" (b: u8) -> bool {
	return b == '_' || support.is_ascii_alphanumeric(b)
}

// A number is ASCII digits after at most one `+`, and fits in a `u64`; anything
// else is a name.
@(private = "file")
ref_parse :: proc "contextless" (cap_: string) -> Ref {
	digits := cap_
	if len(digits) > 1 && digits[0] == '+' {
		digits = digits[1:]
	}
	if len(digits) == 0 {
		return Ref_Named(cap_)
	}
	value: u64
	for i in 0 ..< len(digits) {
		c := digits[i]
		if !support.is_ascii_digit(c) {
			return Ref_Named(cap_)
		}
		hi, mul_overflow := intrinsics.overflow_mul(value, 10)
		if mul_overflow {
			return Ref_Named(cap_)
		}
		sum, add_overflow := intrinsics.overflow_add(hi, u64(c - '0'))
		if add_overflow {
			return Ref_Named(cap_)
		}
		value = sum
	}
	return Ref_Number(int(value)) // Past max(int) it wraps to a negative index.
}

// Whether `s` is valid UTF-8, as the decoder that the search uses sees it.
@(private = "file")
utf8_valid :: proc "contextless" (s: string) -> bool {
	rest := s
	for len(rest) > 0 {
		if _, invalid := utf8_decode(rest).(u8); invalid {
			return false
		}
		n, _ := utf8_len(rest[0])
		rest = rest[n:]
	}
	return true
}
