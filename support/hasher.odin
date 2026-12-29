package mln_support

import "core:crypto/siphash"

// SipHash-1-3 with zero keys, for hashes that are kept or compared (filter
// grouping, plugin image ids). The hash of a value depends on how it is
// written: integers go in as their little-endian bytes, a string as its bytes
// and a 0xff, a list's length as a `u64` before its items, and a union's
// variant as its index, a `u64`. The zero value is a fresh hasher. Not shared
// between threads.
Hasher :: struct {
	state: siphash.Context,
}

@(require_results)
hasher_make :: proc() -> (h: Hasher) {
	keys: [siphash.KEY_SIZE]u8
	siphash.init(&h.state, keys[:], 1, 3)
	return
}

// Adds the bytes as they are, without their number.
hasher_write_bytes :: proc(h: ^Hasher, b: []u8) {
	if !h.state.is_initialized {
		h^ = hasher_make()
	}
	siphash.update(&h.state, b)
}

// Also for a `bool`.
hasher_write_u8 :: proc(h: ^Hasher, v: u8) {
	v := v
	hasher_write_bytes(h, ([^]u8)(&v)[:1])
}

// Also for a `rune` and an `i32`, as bits.
hasher_write_u32 :: proc(h: ^Hasher, v: u32) {
	v := u32le(v)
	hasher_write_bytes(h, ([^]u8)(&v)[:size_of(v)])
}

// Also for an `int` and an `i64`, as bits, a length and the index of a variant.
hasher_write_u64 :: proc(h: ^Hasher, v: u64) {
	v := u64le(v)
	hasher_write_bytes(h, ([^]u8)(&v)[:size_of(v)])
}

// Adds the bytes, then a 0xff that ends them.
hasher_write_string :: proc(h: ^Hasher, s: string) {
	hasher_write_bytes(h, transmute([]u8)s)
	hasher_write_u8(h, 0xff)
}

// The hash of everything written so far. Writing may go on after it.
@(require_results)
hasher_finish :: proc(h: ^Hasher) -> u64 {
	if !h.state.is_initialized {
		h^ = hasher_make()
	}
	state := h.state
	hash: u64
	siphash.final(&state, &hash)
	return hash
}
