package mln_third_party_i_key_sort

// The least and greatest key of a non-empty slice.
@(private)
min_max :: proc(s: []$T, $key: proc(x: ^T) -> $K) -> (K, K) {
	assert(len(s) > 0)
	min_key := key(&s[0])
	max_key := min_key

	for &val in s[1:] {
		k := key(&val)
		min_key = min(min_key, k)
		max_key = max(max_key, k)
	}

	return min_key, max_key
}
