package mln_third_party_harfrust

// Limits on work and allocations while deriving cached OpenType layout data.
//
// These are independent of the buffer's shaping limits. They only run while
// building caches, including lazy builds shared across shaping calls. Once an
// allowance is insufficient, the affected lookup is discarded and stays
// skipped. Beyond the limits, the retained lookups can depend on use order.

import "base:intrinsics"
import "core:sync"
import "mln:support"

// A font's preprocessing allowance, shared by lazy cache initializers.
//
// Repeated visits to aliased data consume work again. Allocations consume
// their requested capacity, even if the resulting cache is later discarded.
// Neither allowance is replenished between lookup builds or shaping calls.
// Crosses threads.
@(private)
Budget :: struct {
	work:  int, // atomic
	bytes: int, // atomic
}

// The error of a budget that cannot cover a request; `.None` is success.
@(private)
Exhausted :: enum u8 {
	None,
	Exhausted,
}

// Calibrated against all lookups in 3716 Google Fonts and the HarfBuzz
// performance/monster font collections. The highest measured work and
// allocation use were below 5% of these allowances, including Gulzar's
// 3625-subtable lookup. Ceilings also bound padding with unused data.
@(private)
budget_for_table_bytes :: proc "contextless" (bytes_: int) -> Budget {
	scaled := support.saturating_mul(bytes_, 256)
	allowance := clamp(scaled, 4 << 20, 128 << 20)
	return budget_make(allowance, allowance)
}

@(private)
budget_make :: proc "contextless" (work: int, bytes_: int) -> Budget {
	return Budget{work = work, bytes = bytes_}
}

@(private)
budget_work :: proc "contextless" (self: ^Budget, visits: int) -> Exhausted {
	return budget_take(&self.work, visits)
}

@(private)
budget_alloc :: proc "contextless" (self: ^Budget, $T: typeid, count: int) -> Exhausted {
	bytes_, overflow := intrinsics.overflow_mul(uint(count), uint(size_of(T)))
	if overflow || bytes_ > uint(max(int)) {
		return .Exhausted
	}
	return budget_take(&self.bytes, int(bytes_))
}

@(private = "file")
budget_take :: proc "contextless" (counter: ^int, amount: int) -> Exhausted {
	if amount == 0 {
		return .None
	}
	remaining := sync.atomic_load_explicit(counter, .Relaxed)
	for remaining >= amount {
		actual, ok := sync.atomic_compare_exchange_weak_explicit(
			counter,
			remaining,
			remaining - amount,
			.Relaxed,
			.Relaxed,
		)
		if ok {
			return .None
		}
		remaining = actual
	}
	return .Exhausted
}

when ODIN_TEST {
	@(private)
	budget_remaining :: proc "contextless" (self: ^Budget) -> (work: int, bytes_: int) {
		return sync.atomic_load_explicit(&self.work, .Relaxed), sync.atomic_load_explicit(&self.bytes, .Relaxed)
	}
}
