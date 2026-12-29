package mln_third_party_mlt_core

import "base:intrinsics"

// Stores `value`, of which it takes ownership, and returns
// `Mlt_Error_Duplicate_Value` when `self` already held one, which it frees with
// `destroy_value` (nil when `T` owns nothing).
maybe_set_once :: proc(self: ^Maybe($T), value: T, destroy_value: proc(_: ^T) = nil) -> Mlt_Error {
	old := self^
	self^ = value
	old_value, had := old.?
	if !had {
		return nil
	}
	if destroy_value != nil {
		destroy_value(&old_value)
	}
	return Mlt_Error_Duplicate_Value{}
}

// Perform checked addition of two values, returning an error if any overflow occurs.
checked_sum2 :: proc(v1, v2: $T) -> (sum: T, err: Mlt_Error) where intrinsics.type_is_integer(T) {
	s, overflow := intrinsics.overflow_add(v1, v2)
	return maybe_or_overflow(s, !overflow)
}

// Perform checked addition of three values, returning an error if any overflow occurs.
checked_sum3 :: proc(v1, v2, v3: $T) -> (sum: T, err: Mlt_Error) where intrinsics.type_is_integer(T) {
	s := checked_sum2(v1, v2) or_return
	return checked_sum2(s, v3)
}
