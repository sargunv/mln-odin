package mln_third_party_mlt_core

// Zigzag coding, after the zigzag crate 0.1.0: signed integers as unsigned ones of
// the same width, small for a small magnitude (0, -1, 1, -2 are 0, 1, 2, 3).
// `zig_zag_encode` and `zig_zag_decode` are generated groups of the procs below.

// impl(ZigZag)
i16_encode :: #force_inline proc(value: i16) -> u16 {
	return u16((value << 1) ~ (value >> 15))
}

// impl(ZigZag)
i16_decode :: #force_inline proc($T: typeid, value: u16) -> i16 where T == i16 {
	return i16((value >> 1) ~ u16(-i16(value & 1)))
}

// impl(ZigZag)
i32_encode :: #force_inline proc(value: i32) -> u32 {
	return u32((value << 1) ~ (value >> 31))
}

// impl(ZigZag)
i32_decode :: #force_inline proc($T: typeid, value: u32) -> i32 where T == i32 {
	return i32((value >> 1) ~ u32(-i32(value & 1)))
}

// impl(ZigZag)
i64_encode :: #force_inline proc(value: i64) -> u64 {
	return u64((value << 1) ~ (value >> 63))
}

// impl(ZigZag)
i64_decode :: #force_inline proc($T: typeid, value: u64) -> i64 where T == i64 {
	return i64((value >> 1) ~ u64(-i64(value & 1)))
}
