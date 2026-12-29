package mln_support_testkit

// Comparing with golden files whose floats were recorded on macOS, on arm64.
//
// Another C library rounds the last bit of a sine or a logarithm the other way,
// and x86 gives the NaN of an undefined operation the other sign, so elsewhere
// such a float matches when it is close, and any NaN matches any NaN. What was
// recorded as a hash can only be compared on macOS.

import "base:intrinsics"
@(require) import "core:log"
@(require) import "core:math"
import "core:strconv"
import "core:strings"

// Whether this system computes the recorded bits. `MLN_GOLDEN_BITS` is for a run
// over files that were recorded on this system.
GOLDEN_BITS :: #config(MLN_GOLDEN_BITS, ODIN_OS == .Darwin)

// How far a float may be from the recorded one where the bits differ, relative
// to the larger of the two and 1.
GOLDEN_TOLERANCE_F64 :: 1e-9
GOLDEN_TOLERANCE_F32 :: 2e-5

// A smaller float than this is no rounding error of a common number: it matches
// only by its bits, as a count or a hash that reads as a float does.
@(private = "file")
IMPLAUSIBLE :: 1e-40

// Whether `got` is the float that a golden file has: the same bits, or off macOS
// two NaNs or a float within `tolerance`, which is relative to the larger of the
// two and 1. 0 is the type's own tolerance above.
golden_float :: proc(got, want: $F, tolerance: f64 = 0) -> bool where intrinsics.type_is_float(F) {
	when F == f64 {
		same := transmute(u64)got == transmute(u64)want
	} else {
		same := transmute(u32)got == transmute(u32)want
	}
	when GOLDEN_BITS {
		return same
	} else {
		if got != got || want != want {
			return got != got && want != want
		}
		if math.is_inf(got) || math.is_inf(want) {
			return got == want
		}
		a, b := math.abs(f64(got)), math.abs(f64(want))
		if (a != 0 && a < IMPLAUSIBLE) || (b != 0 && b < IMPLAUSIBLE) {
			return same
		}
		DEFAULT :: GOLDEN_TOLERANCE_F64 when F == f64 else GOLDEN_TOLERANCE_F32
		allowed := tolerance if tolerance != 0 else DEFAULT
		return same || math.abs(f64(got) - f64(want)) <= allowed * max(a, b, 1)
	}
}

// Whether `got` is the text that a golden file has. Off macOS the numbers in it
// need only match as `golden_float` says: those written with a point or an
// exponent, and an f64's or f32's bits in 16 or 8 lowercase hex digits. All else, the
// spaces and the count of words included, is the same.
//
// With `hashes`, 16 hex digits are a hash of floats and not an f64. Off macOS
// they can differ, and a log line says that they weren't compared.
golden_text :: proc(got, want: string, tolerance: f64 = 0, hashes := false, loc := #caller_location) -> bool {
	if got == want {
		return true
	}
	when GOLDEN_BITS {
		return false
	} else {
		got, want := got, want
		skipped := false
		for got != "" && want != "" {
			a, b := next_word(&got), next_word(&want)
			if a == b {
				continue
			}
			if hashes && is_hash(a) && is_hash(b) {
				skipped = true
			} else if !golden_word(a, b, tolerance) {
				return false
			}
		}
		if got != want {
			return false
		}
		if skipped {
			log.info(NOT_COMPARED, location = loc)
		}
		return true
	}
}

@(private = "file")
NOT_COMPARED :: "skipping the comparison of hashes over the last bits of macOS's floats"

// Whether `got` is the hash that a golden file has. Off macOS, where the floats
// that it was made from differ, it logs that it can't be compared.
golden_hash :: proc(got, want: $H, loc := #caller_location) -> bool where intrinsics.type_is_integer(H) {
	when GOLDEN_BITS {
		return got == want
	} else {
		if got != want {
			log.info(NOT_COMPARED, location = loc)
		}
		return true
	}
}

// Takes the next word off `text`: a run of letters, digits and `+-._`, or one
// other byte.
@(private = "file")
next_word :: proc(text: ^string) -> string {
	n := 0
	word: for n < len(text) {
		switch text[n] {
		case '0' ..= '9', 'a' ..= 'z', 'A' ..= 'Z', '+', '-', '.', '_':
			n += 1
		case:
			break word
		}
	}
	n = max(n, 1)
	defer text^ = text[n:]
	return text[:n]
}

@(private = "file")
is_hash :: proc(word: string) -> bool {
	_, ok := strconv.parse_u64_of_base(word, 16)
	return ok && len(word) == 16
}

@(private = "file")
golden_word :: proc(got, want: string, tolerance: f64) -> bool {
	if strings.has_prefix(got, "0x") && strings.has_prefix(want, "0x") {
		return golden_word(got[2:], want[2:], tolerance)
	}
	// The letter of a path's command stands before its first coordinate.
	if len(got) == 9 && len(want) == 9 && got[0] == want[0] && 'A' <= got[0] && got[0] <= 'Z' {
		return golden_word(got[1:], want[1:], tolerance)
	}
	if len(got) == 16 && len(want) == 16 {
		a, a_ok := strconv.parse_u64_of_base(got, 16)
		b, b_ok := strconv.parse_u64_of_base(want, 16)
		return a_ok && b_ok && golden_float(transmute(f64)a, transmute(f64)b, tolerance)
	}
	if len(got) == 8 && len(want) == 8 {
		a, a_ok := strconv.parse_u64_of_base(got, 16)
		b, b_ok := strconv.parse_u64_of_base(want, 16)
		if a_ok && b_ok {
			return golden_float(transmute(f32)u32(a), transmute(f32)u32(b), tolerance)
		}
	}
	if !is_decimal(got) && !is_decimal(want) {
		return false
	}
	a, a_ok := strconv.parse_f64(got)
	b, b_ok := strconv.parse_f64(want)
	return a_ok && b_ok && golden_float(a, b, tolerance)
}

// Whether the word is a number with a point or an exponent, not a count.
@(private = "file")
is_decimal :: proc(word: string) -> bool {
	for c in transmute([]u8)word {
		if c == '.' || c == 'e' {
			return true
		}
	}
	return false
}
