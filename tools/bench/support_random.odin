package mln_tools_bench

// Data that an application would supply, generated from a fixed seed so
// that every run and every machine gets the same.

// `SplitMix64`: a small generator whose sequence is fixed by its seed.
@(private)
Random :: distinct u64

@(private)
random_next_u64 :: proc(self: ^Random) -> u64 {
	self^ += 0x9e37_79b9_7f4a_7c15
	z := u64(self^)
	z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

// A number in `[low, high)`.
@(private)
random_range :: proc(self: ^Random, low, high: f64) -> f64 {
	// The top 53 bits, as a fraction of 1.
	fraction := f64(random_next_u64(self) >> 11) / f64(u64(1) << 53)
	return low + fraction * (high - low)
}

// An index below `len_`, which must not be 0.
@(private)
random_below :: proc(self: ^Random, len_: int) -> int {
	ensure(len_ > 0, "an index of nothing")
	return int(random_next_u64(self) % u64(len_))
}
