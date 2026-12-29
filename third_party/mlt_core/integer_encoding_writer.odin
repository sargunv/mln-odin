package mln_third_party_mlt_core

// Appends `n` as a varint and returns the number of bytes written.
dynamic_write_varint :: proc(self: ^[dynamic]u8, n: $VI) -> int {
	buf: [10]u8
	used := var_int_encode_var(n, buf[:])
	append(self, ..buf[:used])
	return used
}
