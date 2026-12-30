package mln_third_party_mlt_core

// Framed, Exception-Free ALP: floats stored as decimal integers of one scale.

// Powers of ten, indexed by exponent.
@(private = "file", rodata)
POW10 := [ALP_MAX_EXPONENT + 1]f64 {
	1e0,
	1e1,
	1e2,
	1e3,
	1e4,
	1e5,
	1e6,
	1e7,
	1e8,
	1e9,
	1e10,
	1e11,
	1e12,
	1e13,
	1e14,
	1e15,
	1e16,
	1e17,
	1e18,
}

// Rounded reciprocals of `POW10`.
@(private = "file", rodata)
FRAC10 := [ALP_MAX_EXPONENT + 1]f64 {
	1e0,
	1e-1,
	1e-2,
	1e-3,
	1e-4,
	1e-5,
	1e-6,
	1e-7,
	1e-8,
	1e-9,
	1e-10,
	1e-11,
	1e-12,
	1e-13,
	1e-14,
	1e-15,
	1e-16,
	1e-17,
	1e-18,
}

// Decode a whole stream of scaled integers to `f32` or `f64` values.
//
// Deliberately scales by two factors rather than by one `10^(f - e)`: scaling up then down rounds
// twice, and some values return bit for bit from those two roundings alone.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
alp_decode :: proc($T: typeid, codes: []i64, scale: Alp_Scale, allocator := context.allocator) -> [dynamic]T {
	down, up_recip := POW10[scale.f], FRAC10[scale.e]
	out := make([dynamic]T, 0, len(codes), allocator)
	for code in codes {
		append(&out, T(f64(code) * down * up_recip))
	}
	return out
}
