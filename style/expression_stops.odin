package mln_style

import "core:math"
import "core:slice"
import "mln:support"

// The stops of an `interpolate` or a `step`, plus the stops that cover a
// zoom range.
//
// Keys are ordered with `<`: equivalent keys (-0 and +0) are one key.

// The stops of a curve: outputs by input key, in key order. The keys are
// kept apart from the outputs, so that finding a stop reads only keys.
//
// Part of an expression tree, and in the tree's memory.
// derive(Wire)
Stops :: struct {
	keys:    [dynamic]f64,
	outputs: [dynamic]Expr,
}

// A copy of the stops, their outputs as `expr_clone` makes them.
@(require_results)
stops_clone :: proc(s: ^Stops, allocator := context.allocator) -> Stops {
	copy_ := stops_make(allocator)
	reserve(&copy_.keys, len(s.keys))
	append(&copy_.keys, ..s.keys[:])
	reserve(&copy_.outputs, len(s.outputs))
	for &output in s.outputs {
		append(&copy_.outputs, expr_clone(&output, allocator))
	}
	return copy_
}

@(require_results)
stops_equal :: proc(a, b: ^Stops) -> bool {
	return slice.equal(a.keys[:], b.keys[:]) && exprs_equal(a.outputs[:], b.outputs[:])
}

// No stops, with arrays from `allocator`.
@(require_results)
stops_make :: proc(allocator := context.allocator) -> Stops {
	return Stops{keys = make([dynamic]f64, allocator), outputs = make([dynamic]Expr, allocator)}
}

// The first index whose key is not less than `key`.
@(private)
@(require_results)
stops_lower_bound :: proc(s: ^Stops, key: f64) -> int {
	i, _ := support.binary_search_by(s.keys[:], key, proc(k, key: f64) -> slice.Ordering {
		return .Less if k < key else .Greater
	})
	return i
}

// The first index whose key is greater than `key`.
@(private)
@(require_results)
stops_upper_bound :: proc(s: ^Stops, key: f64) -> int {
	i, _ := support.binary_search_by(s.keys[:], key, proc(k, key: f64) -> slice.Ordering {
		return .Less if !(key < k) else .Greater
	})
	return i
}

// Inserts `value` at `key` unless `key` is already present; returns
// whether it inserted. The stops borrow `value`.
stops_emplace :: proc(s: ^Stops, key: f64, value: Expr) -> bool {
	i := stops_lower_bound(s, key)
	if i < len(s.keys) && !(key < s.keys[i]) {
		return false
	}
	inject_at(&s.keys, i, key)
	inject_at(&s.outputs, i, value)
	return true
}

when ODIN_TEST || FEATURE_DSL {
	// Inserts `value` at `key`, or replaces the output there. The stops borrow
	// `value`.
	@(private)
	stops_insert_or_assign :: proc(s: ^Stops, key: f64, value: Expr) {
		i := stops_lower_bound(s, key)
		if i < len(s.keys) && !(key < s.keys[i]) {
			s.outputs[i] = value
		} else {
			inject_at(&s.keys, i, key)
			inject_at(&s.outputs, i, value)
		}
	}
}

// Each key with its output, in key order: iterate with `stops_iter_next`.
@(private)
Stops_Iter :: struct {
	stops: ^Stops, // Borrowed: valid until the iteration ends.
	index: int,
}

// The stops' keys with their outputs, in key order: iterate with
// `stops_iter_next`.
@(private)
@(require_results)
stops_iter :: proc(s: ^Stops) -> Stops_Iter {
	return Stops_Iter{stops = s}
}

// The next key and its output (borrowed), or `ok = false` after the last.
@(private)
stops_iter_next :: proc(it: ^Stops_Iter) -> (key: f64, output: ^Expr, ok: bool) {
	i := it.index
	if i >= len(it.stops.keys) {
		return 0, nil, false
	}
	it.index += 1
	return it.stops.keys[i], &it.stops.outputs[i], true
}

// The smallest range of stops that covers the interval from `lower` to
// `upper`.
@(private)
@(require_results)
covering_stops :: proc(stops: ^Stops, lower: f64, upper: f64) -> Range(f64) {
	// A parsed curve has stops; one read from the wire can have none.
	if len(stops.keys) == 0 {
		return Range(f64){min = math.nan_f64(), max = math.nan_f64()}
	}

	min_it := stops_lower_bound(stops, lower)
	max_it := stops_lower_bound(stops, upper)
	end := len(stops.keys)

	// lower_bound yields the first stop >= `lower`, but we want the *last*
	// stop <= `lower`, so if we found a stop > `lower`, back up by one.
	if min_it != 0 && min_it != end && stops.keys[min_it] > lower {
		min_it -= 1
	}
	last := stops.keys[end - 1]
	return Range(f64) {
		min = last if min_it == end else stops.keys[min_it],
		max = last if max_it == end else stops.keys[max_it],
	}
}
