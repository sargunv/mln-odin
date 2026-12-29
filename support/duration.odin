package mln_support

import "core:time"

// `seconds` as the nearest whole nanosecond, a tie to the even one; not ok for
// a negative number, NaN, and 2^64 seconds or more. A duration past
// `max(time.Duration)`, 292 years, is that maximum. `time.Duration(seconds *
// 1e9)` truncates, and its product is rounded already.
@(require_results)
duration_try_from_secs_f64 :: proc "contextless" (seconds: f64) -> (duration: time.Duration, ok: bool) {
	MANTISSA_BITS :: 52
	MANTISSA_MASK :: u64(1) << MANTISSA_BITS - 1
	NANOS_PER_SEC :: 1_000_000_000

	if !(seconds >= 0) || seconds >= 1 << 64 {
		return
	}
	if seconds >= f64(max(time.Duration) / time.Second + 1) {
		return max(time.Duration), true
	}
	bits := transmute(u64)seconds
	mantissa := bits & MANTISSA_MASK | (MANTISSA_MASK + 1)
	exponent := int(bits >> MANTISSA_BITS & 0x7ff) - 1023
	if exponent < -31 {
		return 0, true // less than half a nanosecond
	}
	// The whole seconds, and the rest as `fraction / 2^offset`. The exponent is
	// below 34 here, so a fraction can always stand.
	whole: u64
	fraction: u128
	offset: uint
	if exponent < 0 {
		SHIFT :: 44
		fraction = u128(mantissa) << uint(SHIFT + exponent)
		offset = MANTISSA_BITS + SHIFT
	} else {
		whole = mantissa >> uint(MANTISSA_BITS - exponent)
		fraction = u128(mantissa << uint(exponent) & MANTISSA_MASK)
		offset = MANTISSA_BITS
	}
	scaled := fraction * NANOS_PER_SEC
	nanos := u64(scaled >> offset)
	rest := scaled & (u128(1) << offset - 1)
	half := u128(1) << (offset - 1)
	if rest > half || (rest == half && nanos & 1 == 1) {
		nanos += 1
	}
	return time.Duration(min(whole * NANOS_PER_SEC + nanos, u64(max(time.Duration)))), true
}

// The seconds of a duration that is not negative: the whole seconds and the
// rest, each rounded to an `f32` by itself (`f32(time.duration_seconds(d))`
// rounds once, and can differ in the last bit).
@(require_results)
duration_as_secs_f32 :: proc "contextless" (duration: time.Duration) -> f32 {
	return f32(duration / time.Second) + f32(duration % time.Second) / 1e9
}
