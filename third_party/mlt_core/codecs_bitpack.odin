package mln_third_party_mlt_core

// Fixed-width bit packing, the physical layout v2 dictionary code streams compete with.
//
// The payload is `[u8 width][ceil(count * width / 8) bytes]`, the values laid
// LSB-first end to end, so value `i` occupies bits `i * width ..` of the byte run.

// Largest width the codec packs, which is what keeps the shift accumulator in range.
@(private = "file")
MAX_WIDTH :: 32

// Read `count` values back out of a packed payload.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
bitpack_unpack :: proc(
	$T: typeid,
	data: []u8,
	count: u32,
	allocator := context.allocator,
) -> (
	values: [dynamic]T,
	err: Mlt_Error,
) where T == u32 ||
	T == u64 {
	if len(data) == 0 {
		return nil, Mlt_Error_Invalid_Decoding_Stream_Size{0, 1}
	}
	width, packed := u32(data[0]), data[1:]
	if width < 1 || width > MAX_WIDTH {
		return nil, Mlt_Error_Parsing_Bit_Width(width)
	}
	fail_if_invalid_stream_size(len(packed), (int(count) * int(width) + 7) / 8) or_return
	mask := u64(1) << width - 1
	values = make([dynamic]T, 0, int(count), allocator)
	acc := u64(0)
	bits := u32(0)
	at := 0
	for _ in 0 ..< count {
		// The length check above leaves a byte for every bit the values take.
		for bits < width {
			acc |= u64(packed[at]) << bits
			bits += 8
			at += 1
		}
		append(&values, T(acc & mask))
		acc >>= width
		bits -= width
	}
	return values, nil
}
