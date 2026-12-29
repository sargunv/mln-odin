package mln_third_party_i_key_sort

import "base:intrinsics"

// Below this many elements the sorts fall back to `support.sort_unstable_by`.
@(private)
BIN_SORT_MIN :: 64
@(private)
MAX_BINS_POWER :: 8
@(private)
MAX_BINS_COUNT :: 1 << MAX_BINS_POWER

// How keys from `min_key` to `max_key` map to bins: a key's bin is its
// distance from `min_key` shifted right by `power`.
@(private)
Bin_Layout :: struct($K: typeid) {
	min_key:          K,
	max_key:          K,
	power:            int,
	bin_width_is_one: bool,
}

@(private)
Layout_Constraints :: struct {
	max_split_count: int,
}

@(private)
LAYOUT_CONSTRAINTS_DEFAULT :: Layout_Constraints {
	max_split_count = MAX_BINS_COUNT,
}

// The bin of `value`, which must not be below `min_key`.
@(private)
bin_layout_index :: proc(layout: ^Bin_Layout($K), value: K) -> int {
	assert(value >= layout.min_key, "value must be >= min_key")
	return sort_key_shifted_distance(value, layout.min_key, layout.power)
}

// The number of bins.
@(private)
bin_layout_count :: proc(layout: ^Bin_Layout($K)) -> int {
	return bin_layout_index(layout, layout.max_key) + 1
}

@(private)
bin_layout_with_constraints :: proc(min_key, max_key: $K, constraints: Layout_Constraints) -> Bin_Layout(K) {
	// `max_split_count` is a sizing hint.
	max_split_count := clamp(constraints.max_split_count, 1, max(int))
	distance := sort_key_shifted_distance(max_key, min_key, 0)
	power: int
	if distance >= max_split_count {
		ilog2 := size_of(int) * 8 - 1 - int(intrinsics.count_leading_zeros(max_split_count))
		bits := sort_key_distance_bits(max_key, min_key)
		power = max(bits - ilog2, 0)
	}

	return {min_key = min_key, max_key = max_key, power = power, bin_width_is_one = power == 0}
}

// The layout of `array`'s keys. `ok` is false when `array` is empty or all its
// keys are equal, as one bin would hold everything.
@(private)
bin_layout_with_keys :: proc(array: []$T, $key: proc(x: ^T) -> $K) -> (layout: Bin_Layout(K), ok: bool) {
	if len(array) == 0 {
		return
	}

	min_key, max_key := min_max(array, key)

	if min_key == max_key {
		return
	}

	return bin_layout_with_constraints(min_key, max_key, LAYOUT_CONSTRAINTS_DEFAULT), true
}
