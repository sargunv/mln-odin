package mln_support

// `start ..< end`.
Range :: struct($T: typeid) {
	start: T,
	end:   T,
}

// The number of values, 0 when `end <= start`.
@(require_results)
range_len :: proc "contextless" (r: Range($T)) -> T {
	return r.end - r.start if r.end > r.start else 0
}

// Whether no value lies in the range, also when either end is NaN.
@(require_results)
range_is_empty :: proc "contextless" (r: Range($T)) -> bool {
	return !(r.start < r.end)
}

// `start ..= end`.
Range_Inclusive :: struct($T: typeid) {
	start: T,
	end:   T,
}

// Whether `start <= x <= end`.
@(require_results)
range_inclusive_contains :: proc "contextless" (r: Range_Inclusive($T), x: T) -> bool {
	return r.start <= x && x <= r.end
}
