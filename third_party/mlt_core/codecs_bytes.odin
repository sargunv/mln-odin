package mln_third_party_mlt_core

// Pack bools into bytes where each byte represents 8 booleans.
//
// `target` is cleared first; returns its contents.
encode_bools_to_bytes :: proc(bools: []bool, target: ^[dynamic]u8) -> []u8 {
	num_bytes := (len(bools) + 7) / 8
	clear(target)
	resize(target, num_bytes)
	for bit, i in bools {
		if bit {
			target[i / 8] |= 1 << uint(i % 8)
		}
	}
	return target[:]
}

// The word types a stream is decoded into, `u32` and `u64`: the groups
// `physical_word_from_le_word` and `physical_word_decode_fastpfor` pick the
// procs below.

// Read one little-endian word from exactly `size_of(u32)` bytes.
// impl(PhysicalWord)
u32_from_le_word :: #force_inline proc($T: typeid, bytes_: []u8) -> u32 where T == u32 {
	return u32(bytes_[0]) | u32(bytes_[1]) << 8 | u32(bytes_[2]) << 16 | u32(bytes_[3]) << 24
}

// Physically decode a `FastPFOR`-compressed stream into `[dynamic]u32`.
//
// Returns memory from `allocator`; free with `delete`.
// impl(PhysicalWord)
u32_decode_fastpfor :: proc(
	$T: typeid,
	data: []u8,
	num_values: u32,
	kind: Fast_PFor_Kind,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	words: [dynamic]u32,
	err: Mlt_Error,
) where T ==
	u32 {
	return decode_fastpfor(data, num_values, kind, dec, allocator)
}

// Read one little-endian word from exactly `size_of(u64)` bytes.
// impl(PhysicalWord)
u64_from_le_word :: #force_inline proc($T: typeid, bytes_: []u8) -> u64 where T == u64 {
	lo := u64(u32_from_le_word(u32, bytes_[0:4]))
	hi := u64(u32_from_le_word(u32, bytes_[4:8]))
	return lo | hi << 32
}

// Physically decode a `FastPFOR`-compressed stream into `[dynamic]u64`. v1 has none, so its
// kind is an `Unsupported_Physical_Encoding`.
//
// Returns memory from `allocator`; free with `delete`.
// impl(PhysicalWord)
u64_decode_fastpfor :: proc(
	$T: typeid,
	data: []u8,
	num_values: u32,
	kind: Fast_PFor_Kind,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	words: [dynamic]u64,
	err: Mlt_Error,
) where T ==
	u64 {
	switch kind {
	case .Block128_Le:
		return decode_fastpfor_u64(data, num_values, dec, allocator)
	case .Block256_Be:
	}
	return nil, Mlt_Error_Unsupported_Physical_Encoding("v1 FastPFOR of u64")
}

// Decode a slice of exactly `num_values` little-endian words into a `[dynamic]T`, charging `dec` for the allocation.
//
// Returns memory from `allocator`; free with `delete`.
decode_bytes_to_words :: proc(
	$T: typeid,
	input: []u8,
	num_values: u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	values: [dynamic]T,
	err: Mlt_Error,
) {
	width := size_of(T)
	// A u32 count times a word width of 4 or 8 cannot overflow an int.
	expected_bytes := int(num_values) * width
	fail_if_invalid_stream_size(len(input), expected_bytes) or_return

	alloc_size := int(num_values)
	values = decoder_alloc(T, dec, alloc_size, allocator) or_return
	for i := 0; i + width <= len(input); i += width {
		append(&values, physical_word_from_le_word(T, input[i:i + width]))
	}

	debug_assert_length(values[:], alloc_size)
	return values, nil
}

debug_assert_length :: #force_inline proc(buffer: []$T, expected_len: int) {
	assert(len(buffer) == expected_len, "Expected buffer to have exact length")
}
